package cache

import (
	"context"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// A publisher creates its fanout directory before its temporary file. A sweep
// that prunes the directory in that window turns a successful run into a CLI
// error, so an empty directory inside a surviving namespace must be left alone.
func TestSweepLeavesAnEmptyFanoutDirectoryForAPublisher(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	policy := Policy{
		Classes:          map[string]Retention{ClassAST: {MaxAge: 24 * time.Hour}},
		CurrentNamespace: "current",
	}
	writeAgedEntry(t, root, "current", ClassAST, "live", time.Minute)
	pending := filepath.Join(root, "current", ClassAST, "ab")
	require.NoError(t, os.MkdirAll(pending, 0o700))

	_, err := Sweep(context.Background(), root, policy, time.Now())
	require.NoError(t, err)

	assert.DirExists(t, pending, "a publisher between MkdirAll and CreateTemp owns this directory")
}

// Publication must survive a concurrent sweep. Losing a cached entry costs a
// recomputation, but a failed Put fails the caller's run. The adversary here is
// the real one: the daemon sweeping the same root a run is publishing into.
func TestPutSurvivesConcurrentSweep(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	store, err := Open(filepath.Join(root, "build1"), 1<<20)
	require.NoError(t, err)
	section, err := store.Section(ClassAST)
	require.NoError(t, err)
	// Every entry is immediately expired, so each sweep tries to reclaim the
	// namespace while the publisher is still writing into it.
	policy := Policy{Default: Retention{MaxAge: time.Nanosecond}}

	var stop atomic.Bool
	var sweeper sync.WaitGroup
	sweeper.Add(1)
	go func() {
		defer sweeper.Done()
		for !stop.Load() {
			_, _ = Sweep(context.Background(), root, policy, time.Now())
		}
	}()

	var failures []error
	for index := range 400 {
		key := Key("tool", "parser", []byte(ClassAST), []byte{byte(index), byte(index >> 8)})
		if putErr := section.Put(context.Background(), key, []byte("artifact")); putErr != nil {
			failures = append(failures, putErr)
		}
	}
	stop.Store(true)
	sweeper.Wait()

	assert.Empty(t, failures, "a concurrent sweep must not fail a publication")
}

// The recency grace must stay well below the shortest configured age, or a hit
// never refreshes the entry and the age stops meaning time since last use.
func TestHitRefreshesRecencyWithinAShortConfiguredAge(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	store, err := Open(filepath.Join(root, "build1"), 1<<20)
	require.NoError(t, err)
	section, err := store.Section(ClassManifest)
	require.NoError(t, err)
	key := Key("tool", "parser", []byte(ClassManifest), []byte("manifest"))
	require.NoError(t, section.Put(context.Background(), key, []byte("artifact")))

	entry := filepath.Join(root, "build1", ClassManifest, key[:2], key+".json")
	used := time.Now().Add(-31 * time.Minute)
	require.NoError(t, os.Chtimes(entry, used, used))

	// A hit now stands for a run 31 minutes after the entry was written.
	_, hit, err := section.Get(context.Background(), key)
	require.NoError(t, err)
	require.True(t, hit)

	_, err = Sweep(context.Background(), root, Policy{
		Classes:          map[string]Retention{ClassManifest: {MaxAge: 30 * time.Minute}},
		CurrentNamespace: "build1",
	}, time.Now())
	require.NoError(t, err)

	assert.FileExists(t, entry, "a 30m age must not evict an entry used moments ago")
}

// Reclaiming a full disk is the motivating case, so a sweep that cannot record
// when it ran must still free space.
func TestSweepReclaimsWhenTheMarkerCannotBeWritten(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	stale := writeAgedEntry(t, root, "build1", ClassAST, "stale", 72*time.Hour)
	// A directory at the marker path makes every marker write fail, standing in
	// for a filesystem with no free space or inodes.
	require.NoError(t, os.MkdirAll(filepath.Join(root, sweepMarkerName), 0o700))

	report, err := Sweep(context.Background(), root, Policy{
		Default: Retention{MaxAge: 24 * time.Hour},
	}, time.Now())
	require.NoError(t, err)

	assert.NoFileExists(t, stale)
	assert.Equal(t, 1, report.RemovedEntries)
}

// A namespace holding an in-flight publication is live even when every entry
// the scan found has expired, so it must survive with its temporary intact.
func TestSweepKeepsANamespaceWithAnInFlightPublication(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	writeAgedEntry(t, root, "build1", ClassAST, "stale", 72*time.Hour)
	temporary := filepath.Join(root, "build1", ClassAST, "ab", ".publish-123456")
	require.NoError(t, os.MkdirAll(filepath.Dir(temporary), 0o700))
	require.NoError(t, os.WriteFile(temporary, []byte("partial"), 0o600))

	report, err := Sweep(context.Background(), root, Policy{
		Default: Retention{MaxAge: 24 * time.Hour},
	}, time.Now())
	require.NoError(t, err)

	assert.FileExists(t, temporary, "an in-flight publication must not be unlinked")
	assert.DirExists(t, filepath.Join(root, "build1"))
	assert.Equal(t, 0, report.RemovedNamespaces)
	assert.Equal(t, 1, report.RemovedEntries, "the expired entry still goes")
}

// Reclamation must refuse a namespace that is not empty, which is what keeps a
// publication that began after the scan from being unlinked.
func TestReclaimNamespaceRefusesANonEmptyNamespace(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	namespace := filepath.Join(root, "build1")
	appeared := filepath.Join(namespace, ClassAST, "ab", ".publish-999")
	require.NoError(t, os.MkdirAll(filepath.Dir(appeared), 0o700))
	require.NoError(t, os.WriteFile(appeared, []byte("partial"), 0o600))

	// The scan observed this fanout, so reclamation is allowed to try it.
	observed := map[string]bool{
		filepath.Dir(appeared):               true,
		filepath.Dir(filepath.Dir(appeared)): true,
	}

	assert.False(t, reclaimNamespace(namespace, observed))
	assert.FileExists(t, appeared)

	require.NoError(t, os.Remove(appeared))
	assert.True(t, reclaimNamespace(namespace, observed))
	assert.NoDirExists(t, namespace)
}

// A scan's decision is stale by the time the entry is unlinked. If another
// process replaced the entry in between, the replacement is not what the policy
// condemned and must survive.
func TestExpiredRemovalSkipsAnEntryReplacedAfterTheScan(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	entry := writeAgedEntry(t, root, "build1", ClassAST, "replaced", 72*time.Hour)
	info, err := os.Stat(entry)
	require.NoError(t, err)
	condemned := entryRecord{
		path: entry, class: ClassAST, size: info.Size(), modified: info.ModTime(),
	}

	// Stand in for a run that republished this key after the scan.
	fresh := time.Now()
	require.NoError(t, os.Chtimes(entry, fresh, fresh))

	assert.False(t, removeExpiredEntry(condemned))
	assert.FileExists(t, entry, "a freshly published replacement must not be unlinked")
}

// An entry the sweep could not remove is still on disk, so it has to keep
// counting toward the report and the size cap.
func TestSweepCountsAnEntryItCouldNotRemove(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	stale := writeAgedEntry(t, root, "build1", ClassAST, "stale", 72*time.Hour)
	fanout := filepath.Dir(stale)
	require.NoError(t, os.Chmod(fanout, 0o500))
	t.Cleanup(func() { _ = os.Chmod(fanout, 0o700) })

	report, err := Sweep(context.Background(), root, Policy{
		Default: Retention{MaxAge: 24 * time.Hour},
	}, time.Now())
	require.NoError(t, err)

	assert.FileExists(t, stale)
	assert.Equal(t, 0, report.RemovedEntries)
	assert.Equal(t, 1, report.RemainingEntries, "the entry is still occupying disk")
	assert.Positive(t, report.RemainingBytes)
}

func TestClearCountsAnEntryItCouldNotRemove(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	stale := writeAgedEntry(t, root, "build1", ClassAST, "stale", 72*time.Hour)
	fanout := filepath.Dir(stale)
	require.NoError(t, os.Chmod(fanout, 0o500))
	t.Cleanup(func() { _ = os.Chmod(fanout, 0o700) })

	report, err := Clear(
		context.Background(), root,
		ClearOptions{OlderThan: 24 * time.Hour}, time.Now(),
	)
	require.NoError(t, err)

	assert.FileExists(t, stale)
	assert.Equal(t, 0, report.RemovedEntries)
	assert.Equal(t, 1, report.RemainingEntries)
}

// The size pass runs after the age pass, so its records may already be stale.
// It must verify an entry's identity before unlinking it, exactly as the age
// pass does, or a just-used artifact is evicted ahead of an older one.
func TestSizeEvictionSkipsAnEntryRefreshedAfterTheScan(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	refreshed := writeAgedEntry(t, root, "build1", ClassAST, "refreshed", 48*time.Hour)
	older := writeAgedEntry(t, root, "build1", ClassAST, "older", 24*time.Hour)

	records := make([]entryRecord, 0, 2)
	for _, path := range []string{refreshed, older} {
		info, err := os.Stat(path)
		require.NoError(t, err)
		records = append(records, entryRecord{
			path: path, class: ClassAST, size: info.Size(), modified: info.ModTime(),
		})
	}
	// A run hits the oldest scanned entry after the scan recorded it.
	now := time.Now()
	require.NoError(t, os.Chtimes(refreshed, now, now))

	budget := records[0].size
	var report SweepReport
	kept := enforceTotalSize(budget, records, &report)

	assert.FileExists(t, refreshed, "an entry used since the scan must not be evicted")
	assert.NoFileExists(t, older)
	assert.Equal(t, 1, report.RemovedEntries)
	require.Len(t, kept, 1)
	assert.Equal(t, refreshed, kept[0].path)
}

// An already-empty namespace is most likely one a publisher just created, and
// older builds predate Put's retry, so reclaiming it would fail their run. An
// empty directory tree costs almost nothing, so it is left for a later sweep
// that finds entries in it.
func TestSweepLeavesAnAlreadyEmptyNamespaceAlone(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	starting := filepath.Join(root, "otherbuild", ClassAST, "ab")
	require.NoError(t, os.MkdirAll(starting, 0o700))

	report, err := Sweep(context.Background(), root, Policy{
		Default:          Retention{MaxAge: time.Nanosecond},
		CurrentNamespace: "current",
	}, time.Now())
	require.NoError(t, err)

	assert.DirExists(t, starting, "a publisher may own this tree")
	assert.Equal(t, 0, report.RemovedNamespaces)
}

// A namespace whose entries the sweep just expired is genuinely dead and is
// still reclaimed, which is what sheds retired builds.
func TestSweepStillReclaimsANamespaceItEmptied(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	writeAgedEntry(t, root, "retired", ClassAST, "stale", 72*time.Hour)

	report, err := Sweep(context.Background(), root, Policy{
		Default:          Retention{MaxAge: 24 * time.Hour},
		CurrentNamespace: "current",
	}, time.Now())
	require.NoError(t, err)

	assert.NoDirExists(t, filepath.Join(root, "retired"))
	assert.Equal(t, 1, report.RemovedNamespaces)
}

// Reclamation may only remove directories it emptied. A fanout another build
// created after the scan is empty too, so removing it by emptiness alone would
// fail that build's publication.
func TestReclaimNamespaceLeavesADirectoryItDidNotEmpty(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	// An old namespace holding one expired entry, which this sweep removes.
	stale := writeAgedEntry(t, root, "retired", ClassAST, "stale", 72*time.Hour)
	appeared := filepath.Join(root, "retired", ClassAST, "fe")
	require.NoError(t, os.MkdirAll(appeared, 0o700))

	report, err := Sweep(context.Background(), root, Policy{
		Default:          Retention{MaxAge: 24 * time.Hour},
		CurrentNamespace: "current",
	}, time.Now())
	require.NoError(t, err)

	assert.NoFileExists(t, stale, "the expired entry still goes")
	assert.DirExists(t, appeared, "another build may be publishing into this fanout")
	assert.DirExists(t, filepath.Join(root, "retired"))
	assert.Equal(t, 0, report.RemovedNamespaces)
}

// Clearing by age must take the same care as a sweep: a namespace the scan
// found empty may belong to a publisher.
func TestClearByAgeLeavesAnAlreadyEmptyNamespaceAlone(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	starting := filepath.Join(root, "otherbuild", ClassAST, "ab")
	require.NoError(t, os.MkdirAll(starting, 0o700))

	report, err := Clear(
		context.Background(), root,
		ClearOptions{OlderThan: 24 * time.Hour}, time.Now(),
	)
	require.NoError(t, err)

	assert.DirExists(t, starting, "a publisher may own this tree")
	assert.Equal(t, 0, report.RemovedNamespaces)
}

// The size pass sums records gathered across a whole walk. If another process
// removed one in the meantime, that sum describes a cache state that never
// existed, and acting on it evicts a live entry needlessly.
func TestSizeEvictionIgnoresRecordsRemovedDuringTheWalk(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	kept := writeAgedEntry(t, root, "build1", ClassAST, "kept", 48*time.Hour)
	vanished := writeAgedEntry(t, root, "build2", ClassAST, "vanished", 24*time.Hour)

	records := make([]entryRecord, 0, 2)
	for _, path := range []string{kept, vanished} {
		info, err := os.Stat(path)
		require.NoError(t, err)
		records = append(records, entryRecord{
			path: path, class: ClassAST, size: info.Size(), modified: info.ModTime(),
		})
	}
	// Another command cleared that namespace after the walk recorded it.
	require.NoError(t, os.Remove(vanished))

	// A budget both entries together would exceed, but which one alone fits.
	budget := records[0].size + records[1].size - 1
	var report SweepReport
	survivors := enforceTotalSize(budget, records, &report)

	assert.FileExists(t, kept, "the cache never exceeded its budget, so nothing may be evicted")
	assert.Equal(t, 0, report.RemovedEntries)
	require.Len(t, survivors, 1)
	assert.Equal(t, kept, survivors[0].path)
}
