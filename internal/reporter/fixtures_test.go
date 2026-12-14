package reporter

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func streamFixturePath(t *testing.T, name string) string {
	t.Helper()
	_, filename, _, ok := runtime.Caller(0)
	require.True(t, ok)
	return filepath.Clean(filepath.Join(filepath.Dir(filename), "..", "..", "fixtures", "stream", name))
}

func readStreamFixture(t *testing.T, name string) string {
	t.Helper()
	data, err := os.ReadFile(streamFixturePath(t, name))
	require.NoError(t, err)
	return string(data)
}

func TestStreamFixturesArePathNeutralAndExhaustivelyVerified(t *testing.T) {
	t.Parallel()

	directory := streamFixturePath(t, "")
	entries, err := os.ReadDir(directory)
	require.NoError(t, err)
	require.NotEmpty(t, entries)

	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		content := readStreamFixture(t, entry.Name())
		assert.NotContains(t, content, "/Users/", "fixture %s must be path-neutral", entry.Name())
		assert.NotContains(t, content, "/home/", "fixture %s must be path-neutral", entry.Name())
		assert.NotContains(t, content, `C:\`, "fixture %s must be path-neutral", entry.Name())
	}
}

func TestRunStreamFixturesVerifyEveryRequiredOutcome(t *testing.T) {
	t.Parallel()

	t.Run("exit 0 pass", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "exit-0-pass.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-pass-1",
		})
		assert.Equal(t, StreamStateSuccess, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 0, report.ExitCode)
		assert.Equal(t, "req-pass-1", report.RequestID)
		assert.Equal(t, "run-pass-1", report.RunID)
		assert.Equal(t, uint64(1), report.Generation)
		assert.False(t, report.StrictPolicyFailure)
		assert.False(t, report.Empty)
		require.NotNil(t, report.Summary)
		assert.Equal(t, 1, report.Summary.Summary.Passed)
		assert.Equal(t, int64(4000000), report.TimingsNS["client_total"])
		assert.Empty(t, report.Diagnostics)
	})

	t.Run("exit 1 test fail", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "exit-1-fail.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-fail-1",
		})
		assert.Equal(t, StreamStateFailed, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 1, report.ExitCode)
		assert.False(t, report.StrictPolicyFailure)
		require.NotNil(t, report.Summary)
		assert.Equal(t, 1, report.Summary.Summary.Failed)
		assert.Empty(t, report.Diagnostics)
	})

	t.Run("exit 1 strict failure without failed cases", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "exit-1-strict-without-failures.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-strict-1",
		})
		assert.Equal(t, StreamStateFailed, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 1, report.ExitCode)
		assert.True(t, report.StrictPolicyFailure)
		require.NotNil(t, report.Summary)
		assert.Equal(t, StreamStatusStrictFail, report.Summary.Status)
		assert.Equal(t, 0, report.Summary.Summary.Failed)
		assert.Equal(t, 1, report.Summary.Summary.Todo)
		assert.Equal(t, 1, report.Summary.Summary.Void)
		require.Len(t, report.Summary.StrictViolations, 2)
		assert.Contains(t, report.Summary.Message, "strict policy failed")
	})

	t.Run("exit 2 error", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "exit-2-error.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-error-1",
		})
		assert.Equal(t, StreamStateError, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 2, report.ExitCode)
		require.NotNil(t, report.Summary)
		require.NotNil(t, report.Summary.Error)
		assert.Equal(t, "worker.discovery", report.Summary.Error.Code)
	})

	t.Run("exit 130 canceled", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "exit-130-canceled.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-cancel-1",
		})
		assert.Equal(t, StreamStateCanceled, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 130, report.ExitCode)
		require.NotNil(t, report.Summary)
		assert.Equal(t, StreamStatusCanceled, report.Summary.Status)
		assert.Equal(t, 1, report.Summary.Summary.Canceled)
	})

	t.Run("empty allow-empty", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "empty-allow-empty.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-empty-allow-1",
		})
		assert.Equal(t, StreamStateSuccess, report.State)
		assert.True(t, report.Completed)
		assert.True(t, report.Empty)
		assert.Equal(t, 0, report.ExitCode)
		require.NotNil(t, report.Summary)
		require.NotNil(t, report.Summary.Passed)
		assert.Equal(t, 0, *report.Summary.Passed)
		assert.Equal(t, "No tests selected.", report.Summary.Message)
		assert.NotNil(t, report.Summary.Summary.Cases)
		assert.Empty(t, report.Summary.Summary.Cases)
	})

	t.Run("empty affected", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "empty-affected.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-empty-affected-1",
		})
		assert.Equal(t, StreamStateSuccess, report.State)
		assert.True(t, report.Completed)
		assert.True(t, report.Empty)
		assert.Equal(t, 0, report.ExitCode)
		require.NotNil(t, report.Summary)
		assert.Equal(t, "no tests were affected", report.Summary.Message)
	})

	t.Run("malformed record fails closed despite later summary", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "malformed-record.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-malformed-1",
		})
		assert.Equal(t, StreamStateError, report.State)
		assert.False(t, report.Completed)
		require.NotEmpty(t, report.Diagnostics)
		assert.Equal(t, "stream.malformed_record", report.Diagnostics[len(report.Diagnostics)-1].Code)
		assert.Equal(t, 2, report.Diagnostics[len(report.Diagnostics)-1].Line)
	})

	t.Run("truncated stream resolves incomplete never success", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "truncated-stream.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-truncated-1",
		})
		assert.Equal(t, StreamStateIncomplete, report.State)
		assert.False(t, report.Completed)
		require.NotEmpty(t, report.Diagnostics)
		assert.Equal(t, "stream.truncated_record", report.Diagnostics[len(report.Diagnostics)-1].Code)
	})

	t.Run("stale generation retry supersedes obsolete attempt without duplicate results", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "stale-generation-retry.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-stale-1",
		})
		assert.Equal(t, StreamStateSuccess, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, "run-gen-2", report.RunID)
		assert.Equal(t, uint64(2), report.Generation)
		require.Len(t, report.StaleRetries, 1)
		assert.Equal(t, "run-gen-1", report.StaleRetries[0].RunID)
		require.Len(t, report.Events, 4, "abandoned attempt events must not duplicate into active events")
		for _, event := range report.Events {
			assert.Equal(t, "run-gen-2", event.RunID)
		}
	})

	t.Run("stale generation exhausted yields terminal error with stale flag", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "stale-generation-exhausted.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-stale-exhausted",
		})
		assert.Equal(t, StreamStateError, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 2, report.ExitCode)
		assert.True(t, report.Stale)
		require.NotNil(t, report.Summary)
		require.NotNil(t, report.Summary.Error)
		assert.Equal(t, "generation.stale", report.Summary.Error.Code)
	})

	t.Run("late events from obsolete request are ignored for results and retained in diagnostics", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(readStreamFixture(t, "late-event-obsolete-request.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-current",
		})
		assert.Equal(t, StreamStateSuccess, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, "req-current", report.RequestID)
		require.Len(t, report.Events, 4)
		for _, event := range report.Events {
			assert.Equal(t, "req-current", event.RequestID)
		}
		require.Len(t, report.Diagnostics, 2)
		for _, diagnostic := range report.Diagnostics {
			assert.Equal(t, "stream.late_event", diagnostic.Code)
			assert.Equal(t, "req-obsolete", diagnostic.RequestID)
		}
	})
}

func TestWatchAndBenchmarkStreamFixtures(t *testing.T) {
	t.Parallel()

	t.Run("watch multi-cycle stream preserves cycle boundaries and terminal cancellation", func(t *testing.T) {
		t.Parallel()
		report := ConsumeWatchStream(strings.NewReader(readStreamFixture(t, "watch-cycles.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-watch-1",
		})
		assert.Equal(t, StreamStateCanceled, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 130, report.ExitCode)
		require.Len(t, report.Cycles, 2)
		assert.Equal(t, 1, report.Cycles[0].Cycle)
		assert.Equal(t, uint64(1), report.Cycles[0].Generation)
		assert.Equal(t, 1, report.Cycles[0].ExitCode)
		assert.Equal(t, StreamStatusFail, report.Cycles[0].Status)
		assert.True(t, report.Cycles[0].Completed)
		assert.Equal(t, 2, report.Cycles[1].Cycle)
		assert.Equal(t, uint64(2), report.Cycles[1].Generation)
		assert.Equal(t, 0, report.Cycles[1].ExitCode)
		assert.Equal(t, StreamStatusPass, report.Cycles[1].Status)
		assert.True(t, report.Cycles[1].Completed)
		require.NotNil(t, report.Finished)
		assert.Equal(t, 2, report.Finished.Cycles)
	})

	t.Run("watch affected cycles preserve scope, reasons, widening, empty, error, and recovery", func(t *testing.T) {
		t.Parallel()
		report := ConsumeWatchStream(strings.NewReader(readStreamFixture(t, "watch-affected-cycles.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-watch-aff",
		})
		assert.Equal(t, StreamStateCanceled, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 130, report.ExitCode)
		assert.Empty(t, report.Diagnostics)
		require.Len(t, report.Cycles, 6)

		assert.Equal(t, WatchModeAffected, report.Cycles[0].WatchMode)
		assert.Equal(t, WatchScopeInitial, report.Cycles[0].Scope)
		assert.Equal(t, uint64(0), report.Cycles[0].PreviousGeneration)
		assert.Equal(t, uint64(1), report.Cycles[0].Generation)
		assert.Equal(t, StreamStatusPass, report.Cycles[0].Status)
		assert.True(t, report.Cycles[0].Completed)

		assert.Equal(t, WatchScopeAffected, report.Cycles[1].Scope)
		assert.Equal(t, uint64(1), report.Cycles[1].PreviousGeneration)
		assert.Equal(t, uint64(2), report.Cycles[1].Generation)
		assert.Equal(t, []string{"src/math.gd"}, report.Cycles[1].ChangedPaths)
		assert.False(t, report.Cycles[1].Widened)
		require.Len(t, report.Cycles[1].Reasons, 1)
		assert.Equal(t, "tests/math.test.gd", report.Cycles[1].Reasons[0].File)
		assert.Equal(t, "direct_dependency", report.Cycles[1].Reasons[0].Kind)
		assert.Equal(t, "src/math.gd", report.Cycles[1].Reasons[0].Changed)

		assert.Equal(t, WatchScopeEmpty, report.Cycles[2].Scope)
		assert.Equal(t, StreamStatusEmpty, report.Cycles[2].Status)
		assert.Equal(t, 0, report.Cycles[2].ExitCode)
		assert.Equal(t, "no tests were affected", report.Cycles[2].Message)
		assert.True(t, report.Cycles[2].Completed)

		assert.Equal(t, WatchScopeWidened, report.Cycles[3].Scope)
		assert.True(t, report.Cycles[3].Widened)
		assert.Contains(t, report.Cycles[3].WideningReason, "gdtest.json")
		assert.Equal(t, []string{"gdtest.json"}, report.Cycles[3].ChangedPaths)
		require.Len(t, report.Cycles[3].Reasons, 2)

		assert.Equal(t, StreamStatusError, report.Cycles[4].Status)
		assert.Equal(t, 2, report.Cycles[4].ExitCode)
		assert.True(t, report.Cycles[4].Completed)
		require.NotNil(t, report.Cycles[4].Summary)
		require.NotNil(t, report.Cycles[4].Summary.Error)
		assert.Equal(t, "config.invalid", report.Cycles[4].Summary.Error.Code)

		assert.Equal(t, WatchScopeWidened, report.Cycles[5].Scope)
		assert.True(t, report.Cycles[5].Widened)
		assert.Equal(t, StreamStatusPass, report.Cycles[5].Status)
		assert.Equal(t, uint64(4), report.Cycles[5].PreviousGeneration)
		assert.Equal(t, uint64(5), report.Cycles[5].Generation)
		assert.True(t, report.Cycles[5].Completed)

		require.NotNil(t, report.Finished)
		assert.Equal(t, 6, report.Finished.Cycles)
	})

	t.Run("bench success with comparison", func(t *testing.T) {
		t.Parallel()
		report := ConsumeBenchmarkStream(strings.NewReader(readStreamFixture(t, "bench-success.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-bench-1",
		})
		assert.Equal(t, StreamStateSuccess, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 0, report.ExitCode)
		assert.Equal(t, "run-bench-1", report.RunID)
		require.NotNil(t, report.Results)
		require.Len(t, report.Results.Results.Benchmarks, 1)
		require.NotNil(t, report.Comparison)
		require.Len(t, report.Comparison.Matched, 1)
		assert.Equal(t, int64(-500), report.Comparison.Matched[0].DeltaNS)
	})

	t.Run("bench canceled", func(t *testing.T) {
		t.Parallel()
		report := ConsumeBenchmarkStream(strings.NewReader(readStreamFixture(t, "bench-canceled.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-bench-cancel-1",
		})
		assert.Equal(t, StreamStateCanceled, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 130, report.ExitCode)
		require.NotNil(t, report.Results)
		assert.Empty(t, report.Results.Results.Benchmarks)
	})

	t.Run("bench error", func(t *testing.T) {
		t.Parallel()
		report := ConsumeBenchmarkStream(strings.NewReader(readStreamFixture(t, "bench-error.jsonl")), StreamConsumerOptions{
			ExpectedRequestID: "req-bench-error-1",
		})
		assert.Equal(t, StreamStateError, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, 2, report.ExitCode)
		require.NotNil(t, report.Results)
		require.NotNil(t, report.Results.Error)
		assert.Equal(t, "discovery.static", report.Results.Error.Code)
	})
}
