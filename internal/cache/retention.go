package cache

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

// temporaryGrace is how long an abandoned publication temporary is left alone.
// It must exceed the longest plausible Put, because removing a live temporary
// would fail a concurrent publication.
const temporaryGrace = time.Hour

// sweepMarkerName records when retention last ran. It sits beside the
// namespaces, which only ever hold directories, so it is never an entry.
const sweepMarkerName = "last-sweep"

var (
	entryName         = regexp.MustCompile(`\A[0-9a-f]{64}\.json\z`)
	safeNamespaceName = regexp.MustCompile(`\A[A-Za-z0-9][A-Za-z0-9._-]*\z`)
)

// Retention bounds one artifact class. A zero MaxAge leaves the class
// unbounded by age.
type Retention struct {
	MaxAge time.Duration
}

// Policy bounds a whole cache root.
type Policy struct {
	// Classes holds the age bound for each artifact class.
	Classes map[string]Retention
	// Default applies to a class with no entry in Classes, including entries
	// left by an older cache layout.
	Default Retention
	// MaxBytes caps the total size of every namespace below the root. Zero
	// leaves the total unbounded.
	MaxBytes int64
	// CurrentNamespace is never removed wholesale, even when it holds nothing.
	CurrentNamespace string
}

func (p Policy) retention(class string) Retention {
	if bound, ok := p.Classes[class]; ok {
		return bound
	}
	return p.Default
}

// SweepReport describes what one sweep reclaimed.
type SweepReport struct {
	RemovedEntries    int
	RemovedBytes      int64
	RemovedNamespaces int
	RemainingEntries  int
	RemainingBytes    int64
}

// namespaceScan is one namespace's contents as the sweep understands them.
type namespaceScan struct {
	records      []entryRecord
	reclaimed    int64
	unrecognized int
	// directories holds every directory the scan found an entry in. Only these
	// may be reclaimed, because a directory that appeared afterwards may belong
	// to a publisher that is about to write into it.
	directories map[string]bool
}

type entryRecord struct {
	path     string
	class    string
	size     int64
	modified time.Time
}

// Sweep enforces policy over every namespace below root. It is safe to run
// while other processes read and publish entries: removing a live entry only
// costs a recomputation, and publication is atomic.
func Sweep(ctx context.Context, root string, policy Policy, now time.Time) (SweepReport, error) {
	absolute, err := sweepRoot(root)
	if err != nil {
		return SweepReport{}, err
	}
	namespaces, err := os.ReadDir(absolute)
	if errors.Is(err, os.ErrNotExist) {
		return SweepReport{}, nil
	}
	if err != nil {
		return SweepReport{}, fmt.Errorf("read cache root: %w", err)
	}

	// Stamp before walking so every caller, daemon or foreground, observes one
	// shared cadence through SweepIfDue, and a crash mid-sweep does not make
	// each later run repeat the walk. Reclaiming a full disk is the motivating
	// case, and on a full disk creating the marker is exactly what fails, so a
	// marker that cannot be written must never stop the sweep.
	marker := filepath.Join(absolute, sweepMarkerName)
	claimed := claimSweep(marker, now) == nil

	var report SweepReport
	var survivors []entryRecord
	for _, namespace := range namespaces {
		if err := ctx.Err(); err != nil {
			return report, err
		}
		if !namespace.IsDir() || namespace.Name() == reservedDaemonDirectory {
			continue
		}
		namespacePath := filepath.Join(absolute, namespace.Name())
		scan, collectErr := collectNamespace(ctx, namespacePath, now)
		if collectErr != nil {
			return report, collectErr
		}
		report.RemovedBytes += scan.reclaimed
		survived := 0
		for _, record := range scan.records {
			bound := policy.retention(record.class)
			if bound.MaxAge > 0 && now.Sub(record.modified) >= bound.MaxAge {
				if removeExpiredEntry(record) {
					report.RemovedEntries++
					report.RemovedBytes += record.size
					continue
				}
				// The entry was used or replaced since the scan, or could not be
				// unlinked. Re-read it so the size pass ranks and verifies what
				// is actually on disk rather than the stale scan record.
				current, present := restatEntry(record)
				if !present {
					continue
				}
				record = current
			}
			// An entry that could not be removed is still occupying disk, so it
			// keeps counting toward the report and the total size cap.
			survivors = append(survivors, record)
			survived++
		}
		// A namespace is one exact executable build. Once its last entry
		// expires the build is gone and the directory is dead weight, which is
		// what lets a long-lived machine shed retired builds. Anything the
		// sweep does not recognize keeps the directory, because unexplained
		// bytes are safer kept than deleted. A namespace that held no entries
		// at all is most likely one another build just created and is about to
		// publish into, and builds older than this retention cannot retry a
		// vanished directory, so an empty tree is left for a later sweep that
		// finds entries in it. Empty directories cost almost nothing.
		if len(scan.records) > 0 && survived == 0 && scan.unrecognized == 0 &&
			namespace.Name() != policy.CurrentNamespace {
			if reclaimNamespace(namespacePath, scan.directories) {
				report.RemovedNamespaces++
			}
			continue
		}
	}

	survivors = enforceTotalSize(policy.MaxBytes, survivors, &report)
	for _, record := range survivors {
		report.RemainingEntries++
		report.RemainingBytes += record.size
	}
	if !claimed {
		// The sweep may have freed the space the marker needs.
		_ = claimSweep(marker, now)
	}
	return report, nil
}

// enforceTotalSize evicts least-recently-used entries across every namespace
// until the surviving total fits the budget. Recency comes from the
// modification time, which Get refreshes on a hit.
func enforceTotalSize(budget int64, survivors []entryRecord, report *SweepReport) []entryRecord {
	if budget <= 0 {
		return survivors
	}
	// Records were gathered across a whole walk, so another process may have
	// removed one since. Re-read them, or the budget is compared against a
	// cache state that never existed and a live entry is evicted needlessly.
	current := survivors[:0]
	for _, record := range survivors {
		if refreshed, present := restatEntry(record); present {
			current = append(current, refreshed)
		}
	}
	survivors = current

	var total int64
	for _, record := range survivors {
		total += record.size
	}
	if total <= budget {
		return survivors
	}
	sort.SliceStable(survivors, func(first, second int) bool {
		return survivors[first].modified.Before(survivors[second].modified)
	})
	kept := survivors[:0]
	for index, record := range survivors {
		if total <= budget {
			kept = append(kept, survivors[index:]...)
			break
		}
		if !removeExpiredEntry(record) {
			// Either the unlink failed or the entry was used since the scan.
			// Keeping it may leave the total over budget, which the next sweep
			// corrects; evicting a just-used artifact would not be corrected.
			kept = append(kept, record)
			continue
		}
		total -= record.size
		report.RemovedEntries++
		report.RemovedBytes += record.size
	}
	return kept
}

func sweepRoot(root string) (string, error) {
	if strings.TrimSpace(root) == "" {
		return "", errors.New("cache root is empty")
	}
	absolute, err := filepath.Abs(root)
	if err != nil {
		return "", fmt.Errorf("absolute cache root: %w", err)
	}
	return filepath.Clean(absolute), nil
}

// collectNamespace lists every entry below one namespace and reclaims
// abandoned publication temporaries. The class is the first path segment, so
// entries written by an older layout fall to the policy default.
func collectNamespace(
	ctx context.Context,
	namespace string,
	now time.Time,
) (namespaceScan, error) {
	var scan namespaceScan
	walkErr := filepath.WalkDir(namespace, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			// A concurrent publisher or sweeper may remove a directory mid-walk.
			if errors.Is(err, os.ErrNotExist) {
				return nil
			}
			return err
		}
		if ctxErr := ctx.Err(); ctxErr != nil {
			return ctxErr
		}
		if entry.IsDir() {
			return nil
		}
		info, infoErr := entry.Info()
		if infoErr != nil {
			return nil
		}
		if strings.HasPrefix(entry.Name(), temporaryPrefix) {
			if now.Sub(info.ModTime()) >= temporaryGrace {
				if removeEntry(path) {
					scan.reclaimed += info.Size()
				}
				return nil
			}
			// A publication is in progress, so the namespace is live.
			scan.unrecognized++
			return nil
		}
		if !entryName.MatchString(entry.Name()) {
			scan.unrecognized++
			return nil
		}
		relative, relativeErr := filepath.Rel(namespace, path)
		if relativeErr != nil {
			return nil
		}
		scan.records = append(scan.records, entryRecord{
			path: path, class: firstSegment(relative),
			size: info.Size(), modified: info.ModTime(),
		})
		if scan.directories == nil {
			scan.directories = make(map[string]bool)
		}
		for directory := filepath.Dir(path); len(directory) > len(namespace); directory = filepath.Dir(directory) {
			scan.directories[directory] = true
		}
		return nil
	})
	if walkErr != nil {
		if errors.Is(walkErr, os.ErrNotExist) {
			return scan, nil
		}
		return namespaceScan{}, fmt.Errorf("scan cache namespace: %w", walkErr)
	}
	return scan, nil
}

// reclaimNamespace removes a dead namespace's directories from the deepest up,
// using rmdir, which refuses a non-empty directory. A publisher that created a
// directory or temporary since the scan therefore keeps its namespace and its
// in-flight work, and the next sweep reclaims it instead. This is why retention
// never recursively deletes a namespace: losing a cached entry costs a
// recomputation, but unlinking a live publication would fail someone's run.
// Reports whether the namespace itself is gone.
func reclaimNamespace(namespace string, observed map[string]bool) bool {
	directories := make([]string, 0, len(observed)+1)
	for directory := range observed {
		directories = append(directories, directory)
	}
	sort.SliceStable(directories, func(first, second int) bool {
		return len(directories[first]) > len(directories[second])
	})
	for _, directory := range directories {
		_ = os.Remove(directory)
	}
	// The namespace itself goes only once nothing is left in it, so a fanout
	// that appeared after the scan keeps the whole namespace.
	_ = os.Remove(namespace)
	_, err := os.Stat(namespace)
	return errors.Is(err, os.ErrNotExist)
}

func firstSegment(relative string) string {
	cleaned := filepath.ToSlash(relative)
	if index := strings.Index(cleaned, "/"); index >= 0 {
		return cleaned[:index]
	}
	return ""
}

// removeExpiredEntry unlinks an entry the policy condemned, unless it has been
// replaced since the scan. A sweep decides from a stat taken earlier, and
// another process may have republished the same key in between; that
// replacement is not what the policy condemned. POSIX offers no atomic compare
// and unlink, so this narrows the window rather than closing it. Losing a fresh
// entry would only cost a recomputation, which is why narrowing is enough.
func removeExpiredEntry(record entryRecord) bool {
	info, err := os.Stat(record.path)
	if errors.Is(err, os.ErrNotExist) {
		return true
	}
	if err != nil {
		return false
	}
	if !info.ModTime().Equal(record.modified) || info.Size() != record.size {
		return false
	}
	return removeEntry(record.path)
}

// restatEntry re-reads an entry's current size and recency, reporting false
// when it is gone. A scan record goes stale as soon as it is taken, and the
// size pass must rank the file that is on disk now.
func restatEntry(record entryRecord) (entryRecord, bool) {
	info, err := os.Stat(record.path)
	if err != nil {
		return entryRecord{}, false
	}
	record.size = info.Size()
	record.modified = info.ModTime()
	return record, true
}

// removeEntry reports whether the entry is gone. A concurrent sweep may have
// removed it already, which is the desired state either way.
func removeEntry(path string) bool {
	err := os.Remove(path)
	return err == nil || errors.Is(err, os.ErrNotExist)
}

// NamespaceUsage is one namespace's footprint.
type NamespaceUsage struct {
	Namespace string
	Entries   int
	Bytes     int64
}

// Footprint is everything gdtest stores below one cache root.
type Footprint struct {
	Root        string
	Namespaces  []NamespaceUsage
	DaemonBytes int64
}

// Usage measures the cache root without changing it, largest namespace first.
func Usage(ctx context.Context, root string) (Footprint, error) {
	absolute, err := sweepRoot(root)
	if err != nil {
		return Footprint{}, err
	}
	footprint := Footprint{Root: absolute}
	children, err := os.ReadDir(absolute)
	if errors.Is(err, os.ErrNotExist) {
		return footprint, nil
	}
	if err != nil {
		return Footprint{}, fmt.Errorf("read cache root: %w", err)
	}
	for _, child := range children {
		if err := ctx.Err(); err != nil {
			return Footprint{}, err
		}
		if !child.IsDir() {
			continue
		}
		path := filepath.Join(absolute, child.Name())
		if child.Name() == reservedDaemonDirectory {
			bytes, measureErr := directorySize(ctx, path)
			if measureErr != nil {
				return Footprint{}, measureErr
			}
			footprint.DaemonBytes = bytes
			continue
		}
		scan, scanErr := collectNamespace(ctx, path, time.Time{})
		if scanErr != nil {
			return Footprint{}, scanErr
		}
		usage := NamespaceUsage{Namespace: child.Name()}
		for _, record := range scan.records {
			usage.Entries++
			usage.Bytes += record.size
		}
		footprint.Namespaces = append(footprint.Namespaces, usage)
	}
	sort.SliceStable(footprint.Namespaces, func(first, second int) bool {
		return footprint.Namespaces[first].Bytes > footprint.Namespaces[second].Bytes
	})
	return footprint, nil
}

func directorySize(ctx context.Context, root string) (int64, error) {
	var total int64
	err := filepath.WalkDir(root, func(_ string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			if errors.Is(walkErr, os.ErrNotExist) {
				return nil
			}
			return walkErr
		}
		if ctxErr := ctx.Err(); ctxErr != nil {
			return ctxErr
		}
		if entry.IsDir() {
			return nil
		}
		info, infoErr := entry.Info()
		if infoErr != nil {
			return nil
		}
		total += info.Size()
		return nil
	})
	if err != nil {
		return 0, fmt.Errorf("measure %s: %w", root, err)
	}
	return total, nil
}

// Artifact classes name the retention groups gdtest stores. They are a shared
// vocabulary between the packages that write entries and the policy that
// bounds them.
const (
	// ClassAST holds parsed GDScript syntax trees, which stay reusable across
	// edits and across worktrees that share content.
	ClassAST = "ast"
	// ClassManifest holds aggregate discovery manifests, which cover a whole
	// project and are superseded by any source change.
	ClassManifest = "manifest"
)

// ClearOptions selects what Clear removes. The zero value removes every
// analysis artifact below the root.
type ClearOptions struct {
	// Namespace restricts the removal to one executable build's namespace.
	Namespace string
	// OlderThan keeps entries used more recently than this. Zero removes
	// every entry regardless of age.
	OlderThan time.Duration
}

// Clear removes analysis artifacts on request. Daemon state is never touched,
// so clearing the cache cannot interrupt a running daemon.
func Clear(
	ctx context.Context,
	root string,
	options ClearOptions,
	now time.Time,
) (SweepReport, error) {
	if options.Namespace != "" && !safeNamespaceName.MatchString(options.Namespace) {
		return SweepReport{}, fmt.Errorf("invalid cache namespace %q", options.Namespace)
	}
	if options.Namespace == reservedDaemonDirectory {
		return SweepReport{}, fmt.Errorf("%q holds daemon state, not cache entries", options.Namespace)
	}
	absolute, err := sweepRoot(root)
	if err != nil {
		return SweepReport{}, err
	}
	namespaces, err := os.ReadDir(absolute)
	if errors.Is(err, os.ErrNotExist) {
		return SweepReport{}, nil
	}
	if err != nil {
		return SweepReport{}, fmt.Errorf("read cache root: %w", err)
	}

	var report SweepReport
	for _, namespace := range namespaces {
		if err := ctx.Err(); err != nil {
			return report, err
		}
		if !namespace.IsDir() || namespace.Name() == reservedDaemonDirectory {
			continue
		}
		if options.Namespace != "" && namespace.Name() != options.Namespace {
			continue
		}
		path := filepath.Join(absolute, namespace.Name())
		scan, scanErr := collectNamespace(ctx, path, now)
		if scanErr != nil {
			return report, scanErr
		}
		if options.OlderThan <= 0 {
			for _, record := range scan.records {
				report.RemovedEntries++
				report.RemovedBytes += record.size
			}
			if removeErr := os.RemoveAll(path); removeErr != nil {
				return report, fmt.Errorf("remove cache namespace: %w", removeErr)
			}
			report.RemovedNamespaces++
			continue
		}
		survived := 0
		for _, record := range scan.records {
			if now.Sub(record.modified) >= options.OlderThan && removeExpiredEntry(record) {
				report.RemovedEntries++
				report.RemovedBytes += record.size
				continue
			}
			survived++
			report.RemainingEntries++
			report.RemainingBytes += record.size
		}
		if len(scan.records) > 0 && survived == 0 && scan.unrecognized == 0 {
			if reclaimNamespace(path, scan.directories) {
				report.RemovedNamespaces++
			}
			continue
		}
	}
	return report, nil
}

// DefaultRoot returns the directory holding every gdtest cache namespace and
// the daemon state, which is what retention and clearing operate on.
func DefaultRoot() (string, error) {
	root, err := os.UserCacheDir()
	if err != nil {
		return "", fmt.Errorf("locate user cache: %w", err)
	}
	return filepath.Join(root, "gdtest"), nil
}

// SweepIfDue enforces policy only when the previous sweep is older than
// interval, so a short-lived process can keep the cache bounded without paying
// for a full walk on every invocation. It reports whether a sweep ran.
func SweepIfDue(
	ctx context.Context,
	root string,
	policy Policy,
	interval time.Duration,
	now time.Time,
) (SweepReport, bool, error) {
	absolute, err := sweepRoot(root)
	if err != nil {
		return SweepReport{}, false, err
	}
	if _, err := os.Stat(absolute); errors.Is(err, os.ErrNotExist) {
		return SweepReport{}, false, nil
	}
	marker := filepath.Join(absolute, sweepMarkerName)
	if info, err := os.Stat(marker); err == nil && now.Sub(info.ModTime()) < interval {
		return SweepReport{}, false, nil
	}
	report, err := Sweep(ctx, absolute, policy, now)
	if err != nil {
		return report, true, err
	}
	return report, true, nil
}

func claimSweep(marker string, now time.Time) error {
	if err := os.WriteFile(marker, nil, 0o600); err != nil {
		return fmt.Errorf("record cache sweep: %w", err)
	}
	if err := os.Chtimes(marker, now, now); err != nil {
		return fmt.Errorf("stamp cache sweep: %w", err)
	}
	return nil
}
