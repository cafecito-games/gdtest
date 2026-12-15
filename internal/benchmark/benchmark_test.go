package benchmark

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestSummarizeDeterministicBoundaries(t *testing.T) {
	t.Parallel()

	statistics, err := Summarize([]int64{90, 10, 50, 30})
	require.NoError(t, err)
	assert.Equal(t, int64(10), statistics.MinNS)
	assert.Equal(t, int64(40), statistics.MedianNS)
	assert.Equal(t, int64(90), statistics.P95NS)
	assert.Equal(t, int64(90), statistics.MaxNS)
	assert.Equal(t, []int64{90, 10, 50, 30}, statistics.RawSamplesNS)

	_, err = Summarize(nil)
	require.Error(t, err)
	_, err = Summarize([]int64{-1})
	require.Error(t, err)
}

func TestSummarizeP95UsesNearestRankAtBoundaryCounts(t *testing.T) {
	t.Parallel()

	for _, testCase := range []struct {
		count int
		want  int64
	}{
		{count: 1, want: 1},
		{count: 2, want: 2},
		{count: 19, want: 19},
		{count: 20, want: 19},
		{count: 21, want: 20},
	} {
		samples := make([]int64, testCase.count)
		for index := range samples {
			samples[index] = int64(index + 1)
		}
		statistics, err := Summarize(samples)
		require.NoError(t, err)
		assert.Equal(t, testCase.want, statistics.P95NS, "sample count %d", testCase.count)
	}
}

func TestBaselineRoundTripIsCanonicalAndSorted(t *testing.T) {
	t.Parallel()

	baseline := ResultSet{
		SchemaVersion: SchemaVersion,
		Environment:   Environment{GDTestVersion: "1.2.3", OS: "linux", Architecture: "amd64", LogicalCPUCount: 8},
		Benchmarks: []Result{
			{ID: "z.bench.gd::benchmark_z", Generation: 1, ContentFingerprint: "z", Samples: Statistics{RawSamplesNS: []int64{2}, MinNS: 2, MedianNS: 2, P95NS: 2, MaxNS: 2}, SampleCount: 1, Iterations: 1},
			{ID: "a.bench.gd::benchmark_a", Generation: 1, ContentFingerprint: "a", Samples: Statistics{RawSamplesNS: []int64{1}, MinNS: 1, MedianNS: 1, P95NS: 1, MaxNS: 1}, SampleCount: 1, Iterations: 1},
		},
	}
	first, err := MarshalCanonical(baseline)
	require.NoError(t, err)
	second, err := MarshalCanonical(baseline)
	require.NoError(t, err)
	assert.Equal(t, first, second)
	assert.Less(t, bytes.Index(first, []byte(`"id":"a.bench.gd`)), bytes.Index(first, []byte(`"id":"z.bench.gd`)))

	decoded, err := Decode(first)
	require.NoError(t, err)
	assert.Equal(t, "a.bench.gd::benchmark_a", decoded.Benchmarks[0].ID)
}

func TestDecodeRejectsMalformedBaseline(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name string
		data string
		want string
	}{
		{"schema", `{"schema_version":99,"environment":{"logical_cpu_count":1},"benchmarks":[]}`, "schema"},
		{"duplicate", validBaselineJSON(`[ {"id":"same","generation":1,"content_fingerprint":"x","sample_count":1,"iterations":1,"samples":{"min_ns":1,"median_ns":1,"p95_ns":1,"max_ns":1,"raw_samples_ns":[1]}}, {"id":"same","generation":1,"content_fingerprint":"x","sample_count":1,"iterations":1,"samples":{"min_ns":1,"median_ns":1,"p95_ns":1,"max_ns":1,"raw_samples_ns":[1]}} ]`), "duplicate"},
		{"negative", validBaselineJSON(`[ {"id":"bad","generation":1,"content_fingerprint":"x","sample_count":1,"iterations":1,"samples":{"min_ns":-1,"median_ns":1,"p95_ns":1,"max_ns":1,"raw_samples_ns":[1]}} ]`), "negative"},
		{"unknown", `{"schema_version":1,"environment":{"logical_cpu_count":1},"benchmarks":[],"unknown":true}`, "unknown"},
	}
	for _, testCase := range tests {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			_, err := Decode([]byte(testCase.data))
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.want)
		})
	}
}

func TestCompareReportsMatchedAddedAndRemoved(t *testing.T) {
	t.Parallel()

	baseline := ResultSet{SchemaVersion: SchemaVersion, Benchmarks: []Result{
		{ID: "kept", Samples: Statistics{MedianNS: 100}},
		{ID: "removed", Samples: Statistics{MedianNS: 50}},
	}}
	current := ResultSet{SchemaVersion: SchemaVersion, Benchmarks: []Result{
		{ID: "added", Samples: Statistics{MedianNS: 10}},
		{ID: "kept", Samples: Statistics{MedianNS: 125}},
	}}
	comparison := Compare(current, baseline)
	require.Len(t, comparison.Matched, 1)
	assert.Equal(t, int64(25), comparison.Matched[0].DeltaNS)
	assert.Equal(t, 25.0, comparison.Matched[0].DeltaPercent)
	assert.Equal(t, []string{"added"}, comparison.Added)
	assert.Equal(t, []string{"removed"}, comparison.Removed)
}

func TestAtomicWritePreservesExistingBaselineOnFailure(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	target := filepath.Join(root, "baseline.json")
	require.NoError(t, os.WriteFile(target, []byte("original"), 0o600))
	bad := ResultSet{SchemaVersion: SchemaVersion, Benchmarks: []Result{{
		ID: "bad", SampleCount: 1, Iterations: 1,
		Samples: Statistics{MinNS: 1, MedianNS: 1, P95NS: 1, MaxNS: 1},
	}}}
	err := WriteAtomic(target, bad)
	require.Error(t, err)
	data, readErr := os.ReadFile(target)
	require.NoError(t, readErr)
	assert.Equal(t, "original", string(data))
}

func TestDecodeRejectsIncompleteSamples(t *testing.T) {
	t.Parallel()

	payload := validBaselineJSON(`[ {"id":"bench/a.bench.gd::benchmark_fast","generation":1,"content_fingerprint":"x","sample_count":3,"iterations":1,"samples":{"min_ns":10,"median_ns":10,"p95_ns":10,"max_ns":10,"raw_samples_ns":[10]}} ]`)
	_, err := Decode([]byte(payload))
	require.Error(t, err)
	assert.ErrorContains(t, err, "incomplete")
}

func TestCompareFixtureDeltasAndPolarity(t *testing.T) {
	t.Parallel()

	environment := Environment{
		GDTestVersion: "0.9.0", GodotVersion: "4.7.stable", OS: "darwin",
		Architecture: "arm64", CPUModel: "Apple M3", LogicalCPUCount: 8,
	}
	baseline := ResultSet{
		SchemaVersion: SchemaVersion,
		Environment:   environment,
		Benchmarks: []Result{
			{ID: "bench/pathfinding.bench.gd::benchmark_find_shortest_path", Warmup: 3, SampleCount: 30, Iterations: 1, Samples: Statistics{MedianNS: 750_000}},
			{ID: "bench/inventory.bench.gd::benchmark_merge_stacks", Warmup: 3, SampleCount: 30, Iterations: 1, Samples: Statistics{MedianNS: 140_000}},
			{ID: "bench/combat.bench.gd::benchmark_resolve_damage", Warmup: 3, SampleCount: 30, Iterations: 1, Samples: Statistics{MedianNS: 32_000}},
		},
	}
	current := ResultSet{
		SchemaVersion: SchemaVersion,
		Environment:   environment,
		Benchmarks: []Result{
			{ID: "bench/pathfinding.bench.gd::benchmark_find_shortest_path", Warmup: 3, SampleCount: 30, Iterations: 1, Samples: Statistics{MedianNS: 840_000}},
			{ID: "bench/inventory.bench.gd::benchmark_merge_stacks", Warmup: 3, SampleCount: 30, Iterations: 1, Samples: Statistics{MedianNS: 126_000}},
			{ID: "bench/combat.bench.gd::benchmark_resolve_damage", Warmup: 3, SampleCount: 30, Iterations: 1, Samples: Statistics{MedianNS: 32_000}},
		},
	}
	comparison := Compare(current, baseline)
	assert.Empty(t, comparison.ComparabilityWarnings)
	require.NotNil(t, comparison.BaselineEnvironment)
	assert.Equal(t, environment, *comparison.BaselineEnvironment)
	require.Len(t, comparison.Matched, 3)

	byID := make(map[string]Delta, len(comparison.Matched))
	for _, item := range comparison.Matched {
		byID[item.ID] = item
	}
	assert.InDelta(t, 12.0, byID["bench/pathfinding.bench.gd::benchmark_find_shortest_path"].DeltaPercent, 0.001)
	assert.Equal(t, int64(90_000), byID["bench/pathfinding.bench.gd::benchmark_find_shortest_path"].DeltaNS)
	assert.InDelta(t, -10.0, byID["bench/inventory.bench.gd::benchmark_merge_stacks"].DeltaPercent, 0.001)
	assert.InDelta(t, 0.0, byID["bench/combat.bench.gd::benchmark_resolve_damage"].DeltaPercent, 0.001)
}

func TestCompareDetectsEnvironmentAndSettingComparabilityWarnings(t *testing.T) {
	t.Parallel()

	baseline := ResultSet{
		SchemaVersion: SchemaVersion,
		Environment: Environment{
			GDTestVersion:   "0.8.0",
			GodotVersion:    "4.7.0.stable",
			GodotHash:       "aaaa1111",
			OS:              "linux",
			Architecture:    "amd64",
			CPUModel:        "AMD EPYC",
			LogicalCPUCount: 16,
			DirtyWorktree:   false,
		},
		Benchmarks: []Result{
			{ID: "bench/a.bench.gd::benchmark_one", Warmup: 3, SampleCount: 30, Iterations: 1, Samples: Statistics{MedianNS: 100}},
		},
	}
	current := ResultSet{
		SchemaVersion: SchemaVersion,
		Environment: Environment{
			GDTestVersion:   "0.9.0",
			GodotVersion:    "4.7.1.stable",
			GodotHash:       "bbbb2222",
			OS:              "darwin",
			Architecture:    "arm64",
			CPUModel:        "Apple M3",
			LogicalCPUCount: 8,
			DirtyWorktree:   true,
		},
		Benchmarks: []Result{
			{ID: "bench/a.bench.gd::benchmark_one", Warmup: 1, SampleCount: 10, Iterations: 5, Samples: Statistics{MedianNS: 120}},
		},
	}
	comparison := Compare(current, baseline)
	codes := make([]string, 0, len(comparison.ComparabilityWarnings))
	for _, warning := range comparison.ComparabilityWarnings {
		codes = append(codes, warning.Code)
	}
	assert.Contains(t, codes, "environment.godot_version")
	assert.Contains(t, codes, "environment.godot_hash")
	assert.Contains(t, codes, "environment.os")
	assert.Contains(t, codes, "environment.architecture")
	assert.Contains(t, codes, "environment.cpu_model")
	assert.Contains(t, codes, "environment.logical_cpu_count")
	assert.Contains(t, codes, "environment.dirty_worktree")
	assert.Contains(t, codes, "environment.gdtest_version")
	assert.Contains(t, codes, "settings.warmup")
	assert.Contains(t, codes, "settings.sample_count")
	assert.Contains(t, codes, "settings.iterations")
	require.Len(t, comparison.Matched, 1)
	assert.Equal(t, 3, comparison.Matched[0].BaselineWarmup)
	assert.Equal(t, 30, comparison.Matched[0].BaselineSampleCount)
	assert.Equal(t, 1, comparison.Matched[0].BaselineIterations)
}

func validBaselineJSON(benchmarks string) string {
	return `{"schema_version":1,"environment":{"logical_cpu_count":1},"benchmarks":` + benchmarks + `}`
}
