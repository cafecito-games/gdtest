// Package watch reconciles relevant project files into source generations.
//
// Reconciliation is the source of truth: callers may invoke it after a native
// notification, periodically, or after notification overflow. This keeps the
// correctness boundary independent of lossy platform watcher queues.
package watch

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	"github.com/cafecito-games/gdtest/internal/generation"
	"github.com/cafecito-games/gdtest/internal/projectlayout"
)

// Trigger records why a reconciliation was requested.
type Trigger string

const (
	Initial    Trigger = "initial"
	Filesystem Trigger = "filesystem"
	Periodic   Trigger = "periodic"
	Overflow   Trigger = "overflow"
)

var (
	// ErrProjectMissing means the worktree vanished. Its last generation stays
	// intact so in-flight work can still be labelled accurately.
	ErrProjectMissing = errors.New("project root disappeared")
	// ErrUnstableScan means files repeatedly disappeared between enumeration and
	// reading. A subsequent reconciliation is required.
	ErrUnstableScan = errors.New("project changed during reconciliation")
)

// Result is the proof produced by a complete reconciliation scan.
type Result struct {
	Trigger    Trigger             `json:"trigger"`
	FullRescan bool                `json:"full_rescan"`
	Paths      []string            `json:"paths"`
	Update     generation.Update   `json:"update"`
	Snapshot   generation.Snapshot `json:"-"`
}

// Reconciler owns the live generation state of exactly one project root.
type Reconciler struct {
	root     string
	tracker  generation.Tracker
	discover func(context.Context, string) ([]string, error)
	mu       sync.Mutex
}

// New creates a reconciler. It performs no I/O before Reconcile.
func New(root string) *Reconciler {
	return &Reconciler{root: root, discover: RelevantPaths}
}

// Reconcile performs a full authoritative scan for every trigger. Full scans
// make overflow recovery explicit and also heal lost/coalesced notifications.
func (r *Reconciler) Reconcile(ctx context.Context, trigger Trigger) (Result, error) {
	r.mu.Lock()
	defer r.mu.Unlock()

	if trigger == "" {
		trigger = Periodic
	}
	for attempt := 0; attempt < 3; attempt++ {
		paths, err := r.discover(ctx, r.root)
		if err != nil {
			if errors.Is(err, ErrProjectMissing) {
				return Result{}, ErrProjectMissing
			}
			if errors.Is(err, os.ErrNotExist) {
				if _, statErr := os.Stat(r.root); errors.Is(statErr, os.ErrNotExist) {
					return Result{}, ErrProjectMissing
				}
				continue
			}
			return Result{}, err
		}
		snapshot, err := generation.BuildIncremental(ctx, r.root, paths, r.tracker.Snapshot())
		if err == nil {
			update := r.tracker.Apply(snapshot)
			return Result{
				Trigger:    trigger,
				FullRescan: true,
				Paths:      append([]string(nil), paths...),
				Update:     update,
				Snapshot:   r.tracker.Snapshot(),
			}, nil
		}
		if errors.Is(err, os.ErrNotExist) {
			if _, statErr := os.Stat(r.root); errors.Is(statErr, os.ErrNotExist) {
				return Result{}, ErrProjectMissing
			}
			continue
		}
		return Result{}, err
	}
	return Result{}, ErrUnstableScan
}

// Generation returns the latest successfully reconciled generation.
func (r *Reconciler) Generation() uint64 { return r.tracker.Generation() }

// Snapshot returns a defensive copy of the latest reconciled source snapshot.
func (r *Reconciler) Snapshot() generation.Snapshot { return r.tracker.Snapshot() }

// ChangedPaths returns the sorted project-relative paths that changed between
// previous and the latest successfully reconciled snapshot.
func (r *Reconciler) ChangedPaths(previous generation.Snapshot) []string {
	return generation.ChangedPaths(previous, r.tracker.Snapshot())
}

// Stamp labels a result requested against an earlier project generation.
func (r *Reconciler) Stamp(requested uint64) generation.Stamp {
	return r.tracker.Stamp(requested)
}

// RelevantPaths returns a deterministic list of source/config/resource files.
// The project's trusted directory links are part of that tree, so the paths it
// returns and the paths discovery analyses always describe the same project.
func RelevantPaths(ctx context.Context, root string) ([]string, error) {
	absolute, err := filepath.Abs(root)
	if err != nil {
		return nil, fmt.Errorf("absolute project root: %w", err)
	}
	info, err := os.Stat(absolute)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, ErrProjectMissing
		}
		return nil, err
	}
	if !info.IsDir() {
		return nil, fmt.Errorf("project root is not a directory")
	}
	layout, err := projectlayout.Load(absolute)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, ErrProjectMissing
		}
		return nil, err
	}

	paths := make([]string, 0)
	err = layout.Walk(func(relative string, entry fs.DirEntry) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		if entry.IsDir() {
			if ignoredDirectory(entry.Name()) {
				return filepath.SkipDir
			}
			return nil
		}
		if !entry.Type().IsRegular() && entry.Type()&fs.ModeSymlink == 0 {
			return nil
		}
		if projectlayout.UnfollowedLink(entry) {
			return nil
		}
		if relevant(relative) {
			paths = append(paths, relative)
		}
		return nil
	})
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			if _, statErr := os.Stat(absolute); errors.Is(statErr, os.ErrNotExist) {
				return nil, ErrProjectMissing
			}
		}
		return nil, err
	}
	sort.Strings(paths)
	return paths, nil
}

func relevant(name string) bool {
	normalized := strings.ToLower(filepath.ToSlash(name))
	if strings.HasPrefix(normalized, "addons/gdtest/") {
		return true
	}
	base := strings.ToLower(filepath.Base(name))
	if base == "project.godot" || base == "gdtest.json" || base == "addons.toml" || base == "addons.lock" {
		return true
	}
	switch strings.ToLower(filepath.Ext(base)) {
	case ".gd", ".gdextension", ".gdshader", ".shader", ".tscn", ".tres", ".res",
		".cfg", ".json", ".uid", ".cs", ".csproj", ".sln", ".so", ".dylib", ".dll":
		return true
	default:
		return false
	}
}

func ignoredDirectory(name string) bool {
	switch strings.ToLower(name) {
	case ".git", ".godot", ".gdtest", ".gpm", "node_modules":
		return true
	default:
		return false
	}
}
