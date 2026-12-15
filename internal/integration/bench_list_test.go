package integration_test

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	"github.com/cafecito-games/gdtest/internal/app"
	benchmarking "github.com/cafecito-games/gdtest/internal/benchmark"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/reporter"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestBenchListExecuteCompareAndFailClosedBaseline(t *testing.T) {
	if _, err := exec.LookPath("godot"); err != nil {
		t.Skip("Godot benchmark integration test skipped: godot is not on PATH")
	}

	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte(
		"config_version=5\n\n[application]\nconfig/name=\"bench_integration\"\n\n[rendering]\nrenderer/rendering_method=\"gl_compatibility\"\n",
	), 0o600))
	require.NoError(t, gdtest.InstallRuntime(root))
	require.NoError(t, os.MkdirAll(filepath.Join(root, "bench"), 0o750))
	require.NoError(t, os.WriteFile(filepath.Join(root, "bench", "math.bench.gd"), []byte(
		"extends GDTestBenchmark\n\n\nfunc benchmark_sum_numbers() -> void:\n\tvar total: int = 0\n\tfor index: int in range(25):\n\t\ttotal += index\n\n\nfunc benchmark_sort_values() -> void:\n\tvar values: Array[int] = [5, 1, 4, 2, 3]\n\tvalues.sort()\n",
	), 0o600))

	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()

	// 1. Discover benchmarks before execution via `gdtest bench --list --json`.
	var stdout, stderr bytes.Buffer
	exitCode := app.Run(ctx, []string{
		"bench", "--list", "--json", "--project", root,
	}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitOK, exitCode, "stderr: %s", stderr.String())
	var listDocument model.BenchmarkListDocument
	require.NoError(t, json.Unmarshal(stdout.Bytes(), &listDocument))
	assert.Equal(t, model.ListStatusOK, listDocument.Status)
	require.Len(t, listDocument.Files, 1)
	require.Len(t, listDocument.Files[0].Benchmarks, 2)
	assert.Equal(t, "bench/math.bench.gd::benchmark_sum_numbers", listDocument.Files[0].Benchmarks[0].ID)

	// 2. Write a trusted baseline atomically.
	baselinePath := filepath.Join(root, "gdtest-benchmarks.json")
	stdout.Reset()
	stderr.Reset()
	exitCode = app.Run(ctx, []string{
		"bench", "--no-daemon", "--json", "--project", root,
		"--warmup", "1", "--samples", "4", "--iterations", "2",
		"--write-baseline", baselinePath,
	}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitOK, exitCode, "stdout:\n%s\nstderr:\n%s", stdout.String(), stderr.String())
	baselineBytes, err := os.ReadFile(baselinePath)
	require.NoError(t, err)
	baselineDocument, err := benchmarking.Decode(baselineBytes)
	require.NoError(t, err)
	require.Len(t, baselineDocument.Benchmarks, 2)

	// 3. Compare with different sample settings and narrowed scope to exercise
	//    comparability warnings and explicit removed ID reporting.
	stdout.Reset()
	stderr.Reset()
	exitCode = app.Run(ctx, []string{
		"bench", "--no-daemon", "--json", "--project", root,
		"--warmup", "2", "--samples", "5", "--iterations", "2",
		"--compare", baselinePath,
		"--", "bench/math.bench.gd::benchmark_sum_numbers",
	}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitOK, exitCode, "stdout:\n%s\nstderr:\n%s", stdout.String(), stderr.String())

	var comparisonRecord *reporter.StreamBenchmarkComparison
	for _, line := range strings.Split(strings.TrimSpace(stdout.String()), "\n") {
		if !strings.Contains(line, `"type":"benchmark_comparison"`) {
			continue
		}
		var parsed reporter.StreamBenchmarkComparison
		require.NoError(t, json.Unmarshal([]byte(line), &parsed))
		comparisonRecord = &parsed
	}
	require.NotNil(t, comparisonRecord, "expected benchmark_comparison JSONL record")
	require.Len(t, comparisonRecord.Comparison.Matched, 1)
	assert.Equal(t, []string{"bench/math.bench.gd::benchmark_sort_values"}, comparisonRecord.Comparison.Removed)
	require.NotNil(t, comparisonRecord.Comparison.BaselineEnvironment)
	warningCodes := make([]string, 0, len(comparisonRecord.Comparison.ComparabilityWarnings))
	for _, warning := range comparisonRecord.Comparison.ComparabilityWarnings {
		warningCodes = append(warningCodes, warning.Code)
	}
	assert.Contains(t, warningCodes, "settings.warmup")
	assert.Contains(t, warningCodes, "settings.sample_count")

	// 4. Malformed baseline fails closed and preserves valid baseline on disk.
	malformedPath := filepath.Join(root, "malformed-baseline.json")
	require.NoError(t, os.WriteFile(malformedPath, []byte(`{"schema_version":99,"benchmarks":[]}`), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = app.Run(ctx, []string{
		"bench", "--no-daemon", "--json", "--project", root,
		"--compare", malformedPath,
	}, app.IO{Out: &stdout, Err: &stderr})
	assert.Equal(t, app.ExitError, exitCode)
	var errorTerminal reporter.StreamBenchmarkResults
	require.NoError(t, json.Unmarshal(bytes.TrimSpace(stdout.Bytes()), &errorTerminal))
	assert.Equal(t, reporter.StreamStatusError, errorTerminal.Status)
	require.NotNil(t, errorTerminal.Error)
	assert.Equal(t, "benchmark.baseline_invalid", errorTerminal.Error.Code)

	preservedBytes, err := os.ReadFile(baselinePath)
	require.NoError(t, err)
	assert.Equal(t, baselineBytes, preservedBytes)
}
