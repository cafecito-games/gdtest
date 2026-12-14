package watch

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestReconcileTransitionsAndOverflow(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	write(t, root, "project.godot", "[application]\n")
	write(t, root, "tests/example.gd", "extends Node\nfunc test_value():\n\tassert(true)\n")
	reconciler := New(root)

	initial, err := reconciler.Reconcile(context.Background(), Initial)
	require.NoError(t, err)
	assert.Equal(t, uint64(1), initial.Update.Generation)
	assert.True(t, initial.FullRescan)
	assert.Len(t, initial.Paths, 2)

	write(t, root, "tests/example.gd", "extends Node\nfunc test_value():\n\tassert(false)\n")
	body, err := reconciler.Reconcile(context.Background(), Filesystem)
	require.NoError(t, err)
	assert.Equal(t, uint64(2), body.Update.Generation)
	assert.False(t, body.Update.Structural)
	assert.Len(t, body.Update.Changes, 1)
	stamp := reconciler.Stamp(1)
	assert.True(t, stamp.Stale)
	assert.Equal(t, uint64(2), stamp.Current)

	require.NoError(t, os.Remove(filepath.Join(root, "tests", "example.gd")))
	overflow, err := reconciler.Reconcile(context.Background(), Overflow)
	require.NoError(t, err)
	assert.Equal(t, Overflow, overflow.Trigger)
	assert.True(t, overflow.FullRescan)
	assert.Equal(t, uint64(3), overflow.Update.Generation)
	assert.True(t, overflow.Update.Structural)
}

func TestReconcileSnapshotAndChangedPathsAcrossAccountedBaseline(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	write(t, root, "project.godot", "[application]\n")
	write(t, root, "src/math.gd", "func add(a: int, b: int) -> int:\n\treturn a + b\n")
	write(t, root, "src/old.gd", "func old() -> int:\n\treturn 1\n")
	reconciler := New(root)

	initial, err := reconciler.Reconcile(context.Background(), Initial)
	require.NoError(t, err)
	accounted := initial.Snapshot
	assert.Equal(t, accounted, reconciler.Snapshot())
	assert.Empty(t, reconciler.ChangedPaths(accounted))

	// Modify one file, rename another (delete + add), and add a third across multiple reconciles.
	write(t, root, "src/math.gd", "func add(a: int, b: int) -> int:\n\treturn a + b + 1\n")
	_, err = reconciler.Reconcile(context.Background(), Periodic)
	require.NoError(t, err)

	require.NoError(t, os.Rename(
		filepath.Join(root, "src", "old.gd"),
		filepath.Join(root, "src", "renamed.gd"),
	))
	write(t, root, "tests/extra.test.gd", "extends GDTest\nfunc test_ok() -> void:\n\texpect_true(true)\n")
	latest, err := reconciler.Reconcile(context.Background(), Periodic)
	require.NoError(t, err)
	assert.Equal(t, uint64(3), latest.Update.Generation)

	// Diffing against the earlier accounted baseline retains every edit across generations 1->3.
	assert.Equal(t, []string{
		"src/math.gd",
		"src/old.gd",
		"src/renamed.gd",
		"tests/extra.test.gd",
	}, reconciler.ChangedPaths(accounted))
}

func TestReconcileDisappearanceDoesNotAdvanceGeneration(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	write(t, root, "subject.gd", "func f():\n\tpass\n")
	reconciler := New(root)
	_, err := reconciler.Reconcile(context.Background(), Initial)
	require.NoError(t, err)
	require.NoError(t, os.RemoveAll(root))
	_, err = reconciler.Reconcile(context.Background(), Periodic)
	require.ErrorIs(t, err, ErrProjectMissing)
	assert.Equal(t, uint64(1), reconciler.Generation())
}

func TestReconcileRetriesFilesThatDisappearDuringScan(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	reconciler := New(root)
	reconciler.discover = func(context.Context, string) ([]string, error) {
		return []string{"gone.gd"}, nil
	}
	_, err := reconciler.Reconcile(context.Background(), Filesystem)
	require.ErrorIs(t, err, ErrUnstableScan)
	assert.Zero(t, reconciler.Generation())
}

func TestRelevantPathsAreDeterministicAndIgnoreMutableState(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	write(t, root, "z.tscn", "[gd_scene]\n")
	write(t, root, "a.gd", "pass\n")
	write(t, root, "README.md", "not runtime input\n")
	write(t, root, ".git/ignored.gd", "pass\n")
	write(t, root, ".godot/imported.gd", "pass\n")
	write(t, root, ".gdtest/state.json", "{}\n")
	paths, err := RelevantPaths(context.Background(), root)
	require.NoError(t, err)
	want := []string{"a.gd", "z.tscn"}
	assert.Equal(t, want, paths)
}

func write(t *testing.T, root, name, content string) {
	t.Helper()
	filename := filepath.Join(root, filepath.FromSlash(name))
	require.NoError(t, os.MkdirAll(filepath.Dir(filename), 0o755))
	require.NoError(t, os.WriteFile(filename, []byte(content), 0o600))
}

func TestReconcileTracksSourcesUnderATrustedDirectoryLink(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	shared := t.TempDir()
	write(t, root, "project.godot", "[application]\n")
	write(t, root, "gdtest.json", `{"linked_roots":["shared"]}`)
	write(t, shared, "linked.gd", "extends Node\nfunc test_value():\n\tassert(true)\n")
	linkDirectory(t, shared, filepath.Join(root, "shared"))
	reconciler := New(root)

	initial, err := reconciler.Reconcile(context.Background(), Initial)
	require.NoError(t, err)
	assert.Contains(t, initial.Paths, "shared/linked.gd")

	write(t, shared, "linked.gd", "extends Node\nfunc test_value():\n\tassert(false)\n")
	changed, err := reconciler.Reconcile(context.Background(), Filesystem)
	require.NoError(t, err)
	assert.Equal(t, uint64(2), changed.Update.Generation,
		"a change behind a trusted link is a change to the project")
	require.Len(t, changed.Update.Changes, 1)
	assert.Equal(t, "shared/linked.gd", changed.Update.Changes[0].Path)
}

func TestRelevantPathsIgnoresAnUntrustedDirectoryLink(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	shared := t.TempDir()
	write(t, root, "project.godot", "[application]\n")
	write(t, shared, "linked.gd", "extends Node\n")
	linkDirectory(t, shared, filepath.Join(root, "shared"))

	paths, err := RelevantPaths(context.Background(), root)
	require.NoError(t, err)
	assert.Equal(t, []string{"project.godot"}, paths)
}

func linkDirectory(t *testing.T, target string, name string) {
	t.Helper()
	if err := os.Symlink(target, name); err != nil {
		t.Skipf("symbolic links are unavailable: %v", err)
	}
}
