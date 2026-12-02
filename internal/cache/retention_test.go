package cache

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestSectionIsolatesEntriesByClass(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	store, err := Open(root, 1024)
	require.NoError(t, err)
	trees, err := store.Section("ast")
	require.NoError(t, err)
	manifests, err := store.Section("manifest")
	require.NoError(t, err)

	key := Key("tool", "parser", []byte("config"), []byte("source"))
	require.NoError(t, trees.Put(context.Background(), key, []byte("tree")))

	_, hit, err := manifests.Get(context.Background(), key)
	require.NoError(t, err)
	assert.False(t, hit, "a section must not read another section's entry")

	data, hit, err := trees.Get(context.Background(), key)
	require.NoError(t, err)
	require.True(t, hit)
	assert.Equal(t, []byte("tree"), data)
	assert.FileExists(t, filepath.Join(root, "ast", key[:2], key+".json"))
}

func TestSectionRejectsUnsafeNames(t *testing.T) {
	t.Parallel()
	store, err := Open(t.TempDir(), 1024)
	require.NoError(t, err)
	for _, name := range []string{"", ".", "..", "../escape", "a/b", `a\b`, "daemons"} {
		_, err := store.Section(name)
		assert.Error(t, err, "section name %q must be rejected", name)
	}
}

func TestGetRefreshesStaleEntryRecency(t *testing.T) {
	t.Parallel()
	store, err := Open(t.TempDir(), 1024)
	require.NoError(t, err)
	key := Key("tool", "parser", []byte("config"), []byte("source"))
	require.NoError(t, store.Put(context.Background(), key, []byte("artifact")))

	name := store.entryPath(key)
	stale := time.Now().Add(-72 * time.Hour)
	require.NoError(t, os.Chtimes(name, stale, stale))

	_, hit, err := store.Get(context.Background(), key)
	require.NoError(t, err)
	require.True(t, hit)

	info, err := os.Stat(name)
	require.NoError(t, err)
	assert.WithinDuration(t, time.Now(), info.ModTime(), time.Minute,
		"a hit must refresh recency so an age sweep does not evict entries still in use")
}

func TestGetLeavesFreshEntryRecencyAlone(t *testing.T) {
	t.Parallel()
	store, err := Open(t.TempDir(), 1024)
	require.NoError(t, err)
	key := Key("tool", "parser", []byte("config"), []byte("source"))
	require.NoError(t, store.Put(context.Background(), key, []byte("artifact")))

	name := store.entryPath(key)
	before, err := os.Stat(name)
	require.NoError(t, err)

	_, hit, err := store.Get(context.Background(), key)
	require.NoError(t, err)
	require.True(t, hit)

	after, err := os.Stat(name)
	require.NoError(t, err)
	assert.True(t, before.ModTime().Equal(after.ModTime()),
		"a recently written entry must not be rewritten on every read")
}

func writeAgedEntry(t *testing.T, root, namespace, class, seed string, age time.Duration) string {
	t.Helper()
	store, err := Open(filepath.Join(root, namespace), 1<<20)
	require.NoError(t, err)
	section, err := store.Section(class)
	require.NoError(t, err)
	key := Key("tool", "parser", []byte(class), []byte(seed))
	require.NoError(t, section.Put(context.Background(), key, []byte(seed)))
	name := section.entryPath(key)
	stamp := time.Now().Add(-age)
	require.NoError(t, os.Chtimes(name, stamp, stamp))
	return name
}

func TestSweepRemovesEntriesPastTheirClassAge(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	policy := Policy{Classes: map[string]Retention{
		"ast":      {MaxAge: 7 * 24 * time.Hour},
		"manifest": {MaxAge: 24 * time.Hour},
	}}
	freshTree := writeAgedEntry(t, root, "build1", "ast", "fresh-tree", time.Hour)
	staleTree := writeAgedEntry(t, root, "build1", "ast", "stale-tree", 8*24*time.Hour)
	freshManifest := writeAgedEntry(t, root, "build1", "manifest", "fresh-manifest", time.Hour)
	// Two days is well inside the AST age but past the manifest age, so only a
	// per-class bound can tell these two apart.
	staleManifest := writeAgedEntry(t, root, "build1", "manifest", "stale-manifest", 48*time.Hour)

	report, err := Sweep(context.Background(), root, policy, time.Now())
	require.NoError(t, err)

	assert.FileExists(t, freshTree)
	assert.FileExists(t, freshManifest)
	assert.NoFileExists(t, staleTree)
	assert.NoFileExists(t, staleManifest)
	assert.Equal(t, 2, report.RemovedEntries)
	assert.Equal(t, 2, report.RemainingEntries)
}

func entrySize(t *testing.T, name string) int64 {
	t.Helper()
	info, err := os.Stat(name)
	require.NoError(t, err)
	return info.Size()
}

func TestSweepEnforcesTotalSizeCapOldestFirst(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	// The oldest entry sits in a different namespace from the other two, so
	// only a cap applied across the whole root can evict it.
	oldest := writeAgedEntry(t, root, "build1", "ast", "oldest", 96*time.Hour)
	middle := writeAgedEntry(t, root, "build2", "ast", "middle", 48*time.Hour)
	newest := writeAgedEntry(t, root, "build2", "ast", "newest", time.Hour)

	budget := entrySize(t, middle) + entrySize(t, newest)
	// Every entry is well inside its age bound, so the cap is the only lever.
	policy := Policy{
		Classes:  map[string]Retention{"ast": {MaxAge: 7 * 24 * time.Hour}},
		MaxBytes: budget,
	}

	report, err := Sweep(context.Background(), root, policy, time.Now())
	require.NoError(t, err)

	assert.NoFileExists(t, oldest)
	assert.FileExists(t, middle)
	assert.FileExists(t, newest)
	assert.Equal(t, 1, report.RemovedEntries)
	assert.Equal(t, 2, report.RemainingEntries)
	assert.LessOrEqual(t, report.RemainingBytes, budget)
}

func TestSweepRemovesNamespaceLeftByAnOlderBuild(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	policy := Policy{
		Classes:          map[string]Retention{"ast": {MaxAge: 24 * time.Hour}},
		CurrentNamespace: "current",
	}
	writeAgedEntry(t, root, "current", "ast", "live", time.Hour)
	writeAgedEntry(t, root, "retired", "ast", "stale", 48*time.Hour)

	report, err := Sweep(context.Background(), root, policy, time.Now())
	require.NoError(t, err)

	assert.NoDirExists(t, filepath.Join(root, "retired"))
	assert.DirExists(t, filepath.Join(root, "current"))
	assert.Equal(t, 1, report.RemovedNamespaces)
}

func TestSweepKeepsTheCurrentNamespaceWhenItEmpties(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	policy := Policy{
		Classes:          map[string]Retention{"ast": {MaxAge: 24 * time.Hour}},
		CurrentNamespace: "current",
	}
	writeAgedEntry(t, root, "current", "ast", "stale", 48*time.Hour)

	report, err := Sweep(context.Background(), root, policy, time.Now())
	require.NoError(t, err)

	assert.DirExists(t, filepath.Join(root, "current"))
	assert.Equal(t, 1, report.RemovedEntries)
	assert.Equal(t, 0, report.RemovedNamespaces)
}

func TestSweepLeavesDaemonStateAlone(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	metadata := filepath.Join(root, reservedDaemonDirectory, "5", "build", "metadata.json")
	require.NoError(t, os.MkdirAll(filepath.Dir(metadata), 0o700))
	require.NoError(t, os.WriteFile(metadata, []byte("{}"), 0o600))
	stale := time.Now().Add(-90 * 24 * time.Hour)
	require.NoError(t, os.Chtimes(metadata, stale, stale))

	report, err := Sweep(
		context.Background(), root,
		Policy{Default: Retention{MaxAge: time.Hour}, MaxBytes: 1}, time.Now(),
	)
	require.NoError(t, err)

	assert.FileExists(t, metadata, "the daemon owns its namespace; a cache sweep must not touch it")
	assert.Equal(t, 0, report.RemovedNamespaces)
	assert.Equal(t, 0, report.RemovedEntries)
}

func TestUsageReportsEachNamespaceLargestFirst(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	writeAgedEntry(t, root, "small", "ast", "a", time.Hour)
	writeAgedEntry(t, root, "big", "ast", strings.Repeat("payload", 200), time.Hour)
	writeAgedEntry(t, root, "big", "manifest", "b", time.Hour)
	metadata := filepath.Join(root, reservedDaemonDirectory, "5", "metadata.json")
	require.NoError(t, os.MkdirAll(filepath.Dir(metadata), 0o700))
	require.NoError(t, os.WriteFile(metadata, []byte("{}"), 0o600))

	footprint, err := Usage(context.Background(), root)
	require.NoError(t, err)

	assert.Equal(t, root, footprint.Root)
	require.Len(t, footprint.Namespaces, 2)
	assert.Equal(t, "big", footprint.Namespaces[0].Namespace)
	assert.Equal(t, 2, footprint.Namespaces[0].Entries)
	assert.Equal(t, "small", footprint.Namespaces[1].Namespace)
	assert.Equal(t, 1, footprint.Namespaces[1].Entries)
	assert.Greater(t, footprint.Namespaces[0].Bytes, footprint.Namespaces[1].Bytes)
	// Daemon state shares the directory but is not a cache entry.
	assert.Equal(t, int64(2), footprint.DaemonBytes)
}

func TestUsageOnMissingRootIsEmpty(t *testing.T) {
	t.Parallel()
	footprint, err := Usage(context.Background(), filepath.Join(t.TempDir(), "absent"))
	require.NoError(t, err)
	assert.Empty(t, footprint.Namespaces)
	assert.Zero(t, footprint.DaemonBytes)
}

func TestClearRemovesEveryNamespaceButKeepsDaemonState(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	writeAgedEntry(t, root, "build1", "ast", "one", time.Minute)
	writeAgedEntry(t, root, "build2", "manifest", "two", time.Minute)
	metadata := filepath.Join(root, reservedDaemonDirectory, "5", "metadata.json")
	require.NoError(t, os.MkdirAll(filepath.Dir(metadata), 0o700))
	require.NoError(t, os.WriteFile(metadata, []byte("{}"), 0o600))

	report, err := Clear(context.Background(), root, ClearOptions{}, time.Now())
	require.NoError(t, err)

	assert.NoDirExists(t, filepath.Join(root, "build1"))
	assert.NoDirExists(t, filepath.Join(root, "build2"))
	assert.FileExists(t, metadata, "clearing analysis artifacts must not stop a running daemon")
	assert.Equal(t, 2, report.RemovedEntries)
	assert.Equal(t, 2, report.RemovedNamespaces)
	assert.Positive(t, report.RemovedBytes)
}

func TestClearOlderThanKeepsRecentEntries(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	recent := writeAgedEntry(t, root, "build1", "ast", "recent", time.Hour)
	stale := writeAgedEntry(t, root, "build1", "ast", "stale", 72*time.Hour)

	report, err := Clear(
		context.Background(), root,
		ClearOptions{OlderThan: 48 * time.Hour}, time.Now(),
	)
	require.NoError(t, err)

	assert.FileExists(t, recent)
	assert.NoFileExists(t, stale)
	assert.Equal(t, 1, report.RemovedEntries)
}

func TestClearNamespaceLeavesOtherNamespacesAlone(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	target := writeAgedEntry(t, root, "build1", "ast", "target", time.Minute)
	other := writeAgedEntry(t, root, "build2", "ast", "other", time.Minute)

	report, err := Clear(
		context.Background(), root,
		ClearOptions{Namespace: "build1"}, time.Now(),
	)
	require.NoError(t, err)

	assert.NoFileExists(t, target)
	assert.FileExists(t, other)
	assert.Equal(t, 1, report.RemovedEntries)
	assert.Equal(t, 1, report.RemovedNamespaces)
}

func TestClearRejectsUnsafeNamespace(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	for _, namespace := range []string{".", "..", "../escape", "a/b", reservedDaemonDirectory} {
		_, err := Clear(context.Background(), root, ClearOptions{Namespace: namespace}, time.Now())
		assert.Error(t, err, "namespace %q must be rejected", namespace)
	}
}

func TestDefaultStoreLivesBelowDefaultRoot(t *testing.T) {
	t.Parallel()
	root, err := DefaultRoot()
	require.NoError(t, err)
	store, err := Default("build-identity")
	require.NoError(t, err)
	// Retention sweeps the root, so it has to be the directory the stores
	// actually publish into.
	assert.Equal(t, filepath.Join(root, "build-identity"), store.Root())
}

func TestSweepIfDueRunsAtMostOncePerInterval(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	policy := Policy{Default: Retention{MaxAge: 24 * time.Hour}, CurrentNamespace: "build1"}
	now := time.Now()
	stale := writeAgedEntry(t, root, "build1", "ast", "stale", 72*time.Hour)

	report, swept, err := SweepIfDue(context.Background(), root, policy, time.Hour, now)
	require.NoError(t, err)
	assert.True(t, swept)
	assert.NoFileExists(t, stale)
	assert.Equal(t, 1, report.RemovedEntries)

	// Inside the interval the tree must not be walked again, so a run pays no
	// retention cost on every invocation.
	another := writeAgedEntry(t, root, "build1", "ast", "another", 72*time.Hour)
	_, swept, err = SweepIfDue(context.Background(), root, policy, time.Hour, now.Add(time.Minute))
	require.NoError(t, err)
	assert.False(t, swept)
	assert.FileExists(t, another)

	_, swept, err = SweepIfDue(context.Background(), root, policy, time.Hour, now.Add(2*time.Hour))
	require.NoError(t, err)
	assert.True(t, swept)
	assert.NoFileExists(t, another)
}

func TestSweepIfDueOnMissingRootDoesNothing(t *testing.T) {
	t.Parallel()
	_, swept, err := SweepIfDue(
		context.Background(), filepath.Join(t.TempDir(), "absent"),
		Policy{Default: Retention{MaxAge: time.Hour}}, time.Hour, time.Now(),
	)
	require.NoError(t, err)
	assert.False(t, swept)
}
