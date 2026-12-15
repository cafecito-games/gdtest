package app

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestBenchListJSONDiscoversStructuredMetadataAndSelectors(t *testing.T) {
	testhome.Isolate(t)

	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("config_version=5\n"), 0o600))
	require.NoError(t, os.MkdirAll(filepath.Join(root, "bench"), 0o750))
	require.NoError(t, os.MkdirAll(filepath.Join(root, "tests"), 0o750))
	require.NoError(t, os.WriteFile(filepath.Join(root, "tests", "unit.test.gd"), []byte(
		"extends GDTest\nfunc test_not_a_benchmark() -> void:\n\texpect_true(true)\n",
	), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(root, "bench", "pathfinding.bench.gd"), []byte(
		"extends GDTestBenchmark\n\nfunc benchmark_find_shortest_path() -> void:\n\tpass\n\nfunc benchmark_build_grid() -> void:\n\tpass\n",
	), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(root, "bench", "inventory.bench.gd"), []byte(
		"extends GDTestBenchmark\n\nfunc benchmark_merge_stacks() -> void:\n\tpass\n",
	), 0o600))

	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{
		"bench", "--list", "--json", "--project", root,
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr: %s", stderr.String())
	assert.NotContains(t, stdout.String(), root, "stdout must remain path-neutral")

	var document model.BenchmarkListDocument
	require.NoError(t, json.Unmarshal(stdout.Bytes(), &document))
	assert.Equal(t, model.BenchmarkListSchemaVersion, document.SchemaVersion)
	assert.Equal(t, model.ListStatusOK, document.Status)
	assert.Equal(t, uint64(1), document.Generation)
	assert.NotEmpty(t, document.ContentFingerprint)
	assert.Equal(t, model.BenchmarkListDefaults{Warmup: 3, Samples: 30, Iterations: 1}, document.Defaults)
	require.Len(t, document.Files, 2)

	assert.Equal(t, "bench/inventory.bench.gd", document.Files[0].Path)
	assert.Equal(t, "bench", document.Files[0].Directory)
	require.Len(t, document.Files[0].Benchmarks, 1)
	assert.Equal(t, "bench/inventory.bench.gd::benchmark_merge_stacks", document.Files[0].Benchmarks[0].ID)
	assert.Equal(t, "Merge stacks", document.Files[0].Benchmarks[0].Name)
	assert.Equal(t, "benchmark_merge_stacks", document.Files[0].Benchmarks[0].MethodName)
	assert.Equal(t, 3, document.Files[0].Benchmarks[0].Line)
	assert.GreaterOrEqual(t, document.Files[0].Benchmarks[0].Column, 1)
	require.NotNil(t, document.Files[0].Benchmarks[0].Location)
	assert.Equal(t, "bench/inventory.bench.gd", document.Files[0].Benchmarks[0].Location.File)

	assert.Equal(t, "bench/pathfinding.bench.gd", document.Files[1].Path)
	require.Len(t, document.Files[1].Benchmarks, 2)
	assert.Equal(t, "bench/pathfinding.bench.gd::benchmark_find_shortest_path", document.Files[1].Benchmarks[0].ID)

	// Selector filtering by exact stable ID works identically to execution.
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"bench", "--list", "--json", "--project", root, "--",
		"bench/pathfinding.bench.gd::benchmark_build_grid",
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode)
	var filtered model.BenchmarkListDocument
	require.NoError(t, json.Unmarshal(stdout.Bytes(), &filtered))
	require.Len(t, filtered.Files, 1)
	require.Len(t, filtered.Files[0].Benchmarks, 1)
	assert.Equal(t, "bench/pathfinding.bench.gd::benchmark_build_grid", filtered.Files[0].Benchmarks[0].ID)

	// Text mode prints stable IDs one per line.
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"bench", "--list", "--project", root, "--", "bench/inventory.bench.gd",
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode)
	assert.Equal(t, "bench/inventory.bench.gd::benchmark_merge_stacks\n", stdout.String())
}

func TestBenchListEmptyAndErrorContracts(t *testing.T) {
	testhome.Isolate(t)

	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("config_version=5\n"), 0o600))

	// Empty without --allow-empty fails closed with structured JSON error document.
	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{
		"bench", "--list", "--json", "--project", root,
	}, IO{Out: &stdout, Err: &stderr})
	assert.Equal(t, ExitError, exitCode)
	var errorDocument model.BenchmarkListDocument
	require.NoError(t, json.Unmarshal(stdout.Bytes(), &errorDocument))
	assert.Equal(t, model.ListStatusError, errorDocument.Status)
	assert.Empty(t, errorDocument.Files)
	require.NotEmpty(t, errorDocument.Diagnostics)
	assert.Equal(t, "selection.invalid", errorDocument.Diagnostics[0].Code)

	// Empty with --allow-empty succeeds with explicit empty files array.
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"bench", "--list", "--json", "--allow-empty", "--project", root,
	}, IO{Out: &stdout, Err: &stderr})
	assert.Equal(t, ExitOK, exitCode)
	var emptyDocument model.BenchmarkListDocument
	require.NoError(t, json.Unmarshal(stdout.Bytes(), &emptyDocument))
	assert.Equal(t, model.ListStatusOK, emptyDocument.Status)
	assert.NotNil(t, emptyDocument.Files)
	assert.Empty(t, emptyDocument.Files)

	// Combining --list with --compare or --write-baseline fails closed.
	for _, flag := range []string{"--compare", "--write-baseline"} {
		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), []string{
			"bench", "--list", "--json", "--project", root, flag, filepath.Join(root, "baseline.json"),
		}, IO{Out: &stdout, Err: &stderr})
		assert.Equal(t, ExitError, exitCode)
		var conflictDocument model.BenchmarkListDocument
		require.NoError(t, json.Unmarshal(stdout.Bytes(), &conflictDocument))
		assert.Equal(t, model.ListStatusError, conflictDocument.Status)
		require.NotEmpty(t, conflictDocument.Diagnostics)
		assert.Equal(t, "config.invalid", conflictDocument.Diagnostics[0].Code)
	}

	// Contract violation emits path-neutral discovery error document.
	require.NoError(t, os.WriteFile(filepath.Join(root, "bad.bench.gd"), []byte(
		"extends GDTestBenchmark\nfunc benchmark_invalid(count: int) -> void:\n\tpass\n",
	), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"bench", "--list", "--json", "--project", root,
	}, IO{Out: &stdout, Err: &stderr})
	assert.Equal(t, ExitError, exitCode)
	assert.NotContains(t, stdout.String(), root)
	var invalidDocument model.BenchmarkListDocument
	require.NoError(t, json.Unmarshal(stdout.Bytes(), &invalidDocument))
	assert.Equal(t, model.ListStatusError, invalidDocument.Status)
	require.NotEmpty(t, invalidDocument.Diagnostics)
	assert.Equal(t, "discovery.static", invalidDocument.Diagnostics[0].Code)
}

func TestBenchListControlStdinCancel(t *testing.T) {
	testhome.Isolate(t)

	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("config_version=5\n"), 0o600))

	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	var stdout, stderr bytes.Buffer
	exitCode := Run(ctx, []string{
		"bench", "--list", "--json", "--project", root, "--control-stdin", "--request-id", "req-bench-list-cancel",
	}, IO{Out: &stdout, Err: &stderr})
	assert.Equal(t, ExitCanceled, exitCode)
}
