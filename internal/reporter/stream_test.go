package reporter

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/results"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestConsumeRunStreamFailsClosedOnMissingTerminalAndBounds(t *testing.T) {
	t.Parallel()

	t.Run("empty stream is incomplete never success", func(t *testing.T) {
		t.Parallel()
		report := ConsumeRunStream(strings.NewReader(""), StreamConsumerOptions{})
		assert.Equal(t, StreamStateIncomplete, report.State)
		assert.False(t, report.Completed)
		require.Len(t, report.Diagnostics, 1)
		assert.Equal(t, "stream.missing_terminal", report.Diagnostics[0].Code)
	})

	t.Run("run_finished without terminal summary is incomplete", func(t *testing.T) {
		t.Parallel()
		stream := strings.Join([]string{
			`{"protocol_version":6,"type":"run_started","request_id":"req-1","run_id":"run-1","generation":1}`,
			`{"protocol_version":6,"type":"run_finished","request_id":"req-1","run_id":"run-1","status":"pass","generation":1}`,
		}, "\n") + "\n"
		report := ConsumeRunStream(strings.NewReader(stream), StreamConsumerOptions{ExpectedRequestID: "req-1"})
		assert.Equal(t, StreamStateIncomplete, report.State)
		assert.False(t, report.Completed)
		require.Len(t, report.Diagnostics, 1)
		assert.Equal(t, "stream.missing_terminal", report.Diagnostics[0].Code)
	})

	t.Run("stale_retry without follow-up summary is incomplete", func(t *testing.T) {
		t.Parallel()
		stream := strings.Join([]string{
			`{"protocol_version":6,"type":"run_started","request_id":"req-1","run_id":"run-1","generation":1}`,
			`{"type":"stale_retry","protocol_version":6,"request_id":"req-1","run_id":"run-1","generation":1,"attempt":1,"max_retries":3,"message":"sources changed"}`,
		}, "\n") + "\n"
		report := ConsumeRunStream(strings.NewReader(stream), StreamConsumerOptions{ExpectedRequestID: "req-1"})
		assert.Equal(t, StreamStateIncomplete, report.State)
		assert.False(t, report.Completed)
		require.Len(t, report.StaleRetries, 1)
	})

	t.Run("oversized record fails closed", func(t *testing.T) {
		t.Parallel()
		huge := `{"type":"run_started","message":"` + strings.Repeat("a", 512) + `"}` + "\n"
		report := ConsumeRunStream(strings.NewReader(huge), StreamConsumerOptions{MaxRecordBytes: 128})
		assert.Equal(t, StreamStateError, report.State)
		assert.False(t, report.Completed)
		require.Len(t, report.Diagnostics, 1)
		assert.Equal(t, "stream.record_too_large", report.Diagnostics[0].Code)
	})

	t.Run("excessive JSON nesting fails closed", func(t *testing.T) {
		t.Parallel()
		nested := strings.Repeat(`{"a":`, 12) + `1` + strings.Repeat(`}`, 12) + "\n"
		report := ConsumeRunStream(strings.NewReader(nested), StreamConsumerOptions{MaxNesting: 8})
		assert.Equal(t, StreamStateError, report.State)
		assert.False(t, report.Completed)
		require.Len(t, report.Diagnostics, 1)
		assert.Equal(t, "stream.nesting_exceeded", report.Diagnostics[0].Code)
	})

	t.Run("contradictory terminal summary fails closed", func(t *testing.T) {
		t.Parallel()
		cases := []struct {
			name string
			line string
		}{
			{
				name: "completed false",
				line: `{"type":"summary","completed":false,"status":"pass","exit_code":0,"summary":{"cases":[]}}`,
			},
			{
				name: "pass with exit 1",
				line: `{"type":"summary","completed":true,"status":"pass","exit_code":1,"summary":{"cases":[]}}`,
			},
			{
				name: "pass with failed count",
				line: `{"type":"summary","completed":true,"status":"pass","exit_code":0,"summary":{"cases":[],"failed":1}}`,
			},
			{
				name: "strict_fail without violations",
				line: `{"type":"summary","completed":true,"status":"strict_fail","exit_code":1,"summary":{"cases":[]}}`,
			},
		}
		for _, testCase := range cases {
			t.Run(testCase.name, func(t *testing.T) {
				t.Parallel()
				report := ConsumeRunStream(strings.NewReader(testCase.line+"\n"), StreamConsumerOptions{})
				assert.Equal(t, StreamStateError, report.State)
				assert.False(t, report.Completed)
				require.NotEmpty(t, report.Diagnostics)
				assert.Equal(t, "stream.inconsistent_terminal", report.Diagnostics[len(report.Diagnostics)-1].Code)
			})
		}
	})
}

func TestConsumeWatchStreamPreservesCompletedCyclesOnTruncation(t *testing.T) {
	t.Parallel()

	stream := strings.Join([]string{
		`{"type":"watch_cycle_started","protocol_version":6,"request_id":"req-w","cycle":1,"generation":1}`,
		`{"protocol_version":6,"type":"run_started","request_id":"req-w","run_id":"run-1","generation":1}`,
		`{"protocol_version":6,"type":"case_finished","request_id":"req-w","run_id":"run-1","test_id":"a.test.gd::test_ok","status":"pass","generation":1}`,
		`{"type":"summary","protocol_version":6,"completed":true,"status":"pass","exit_code":0,"request_id":"req-w","run_id":"run-1","generation":1,"cycle":1,"summary":{"cases":[{"id":"a.test.gd::test_ok","status":"pass"}],"passed":1,"selected":1,"executed":1}}`,
		`{"type":"watch_cycle_finished","protocol_version":6,"request_id":"req-w","cycle":1,"generation":1,"completed":true,"status":"pass","exit_code":0,"run_id":"run-1"}`,
		`{"type":"watch_cycle_started","protocol_version":6,"request_id":"req-w","cycle":2,"generation":2}`,
	}, "\n") + "\n"

	report := ConsumeWatchStream(strings.NewReader(stream), StreamConsumerOptions{ExpectedRequestID: "req-w"})
	assert.Equal(t, StreamStateIncomplete, report.State)
	assert.False(t, report.Completed)
	require.Len(t, report.Cycles, 1, "already-completed cycle must be preserved on later truncation")
	assert.True(t, report.Cycles[0].Completed)
	assert.Equal(t, 0, report.Cycles[0].ExitCode)
	require.NotEmpty(t, report.Diagnostics)
	assert.Equal(t, "stream.missing_terminal", report.Diagnostics[len(report.Diagnostics)-1].Code)
}

func TestConsumeWatchStreamIgnoresLateRecordsAfterWatchFinished(t *testing.T) {
	t.Parallel()

	stream := strings.Join([]string{
		`{"type":"watch_cycle_started","protocol_version":6,"request_id":"req-w","cycle":1,"generation":1}`,
		`{"protocol_version":6,"type":"run_started","request_id":"req-w","run_id":"run-1","generation":1}`,
		`{"protocol_version":6,"type":"case_finished","request_id":"req-w","run_id":"run-1","test_id":"a.test.gd::test_ok","status":"pass","generation":1}`,
		`{"type":"summary","protocol_version":6,"completed":true,"status":"pass","exit_code":0,"request_id":"req-w","run_id":"run-1","generation":1,"cycle":1,"summary":{"cases":[{"id":"a.test.gd::test_ok","status":"pass"}],"passed":1,"selected":1,"executed":1}}`,
		`{"type":"timings","request_id":"req-w","run_id":"run-1","cycle":1,"timings_ns":{"client_total":1000}}`,
		`{"type":"watch_cycle_finished","protocol_version":6,"request_id":"req-w","cycle":1,"generation":1,"completed":true,"status":"pass","exit_code":0,"run_id":"run-1"}`,
		`{"type":"watch_finished","protocol_version":6,"request_id":"req-w","completed":true,"status":"canceled","exit_code":130,"cycles":1,"generation":1}`,
		`{"type":"watch_cycle_started","protocol_version":6,"request_id":"req-w","cycle":2,"generation":2}`,
		`{"type":"stale_retry","protocol_version":6,"request_id":"req-w","run_id":"run-2","generation":2,"cycle":2,"attempt":1,"max_retries":3,"message":"late retry"}`,
		`{"type":"summary","protocol_version":6,"completed":true,"status":"fail","exit_code":1,"request_id":"req-w","run_id":"run-2","generation":2,"cycle":2,"summary":{"cases":[],"failed":1}}`,
		`{"type":"watch_cycle_finished","protocol_version":6,"request_id":"req-w","cycle":2,"generation":2,"completed":true,"status":"fail","exit_code":1,"run_id":"run-2"}`,
		`{"type":"timings","request_id":"req-w","run_id":"run-2","cycle":2,"timings_ns":{"client_total":9999}}`,
		`{"type":"watch_finished","protocol_version":6,"request_id":"req-w","completed":true,"status":"error","exit_code":2,"cycles":2,"generation":2}`,
	}, "\n") + "\n"

	report := ConsumeWatchStream(strings.NewReader(stream), StreamConsumerOptions{ExpectedRequestID: "req-w"})
	assert.Equal(t, StreamStateCanceled, report.State)
	assert.True(t, report.Completed)
	assert.Equal(t, 130, report.ExitCode)
	require.NotNil(t, report.Finished)
	assert.Equal(t, 1, report.Finished.Cycles)
	require.Len(t, report.Cycles, 1, "post-watch_finished records must not mutate completed cycles")
	assert.Equal(t, int64(1000), report.Cycles[0].TimingsNS["client_total"])

	require.Len(t, report.Diagnostics, 6)
	expectedTypes := []string{
		StreamRecordWatchCycleStarted,
		StreamRecordStaleRetry,
		StreamRecordSummary,
		StreamRecordWatchCycleFinished,
		StreamRecordTimings,
		StreamRecordWatchFinished,
	}
	for index, expectedType := range expectedTypes {
		assert.Equal(t, "stream.late_event", report.Diagnostics[index].Code)
		assert.Equal(t, expectedType, report.Diagnostics[index].RecordType)
	}
}

func TestConsumeWatchStreamClearsAbandonedReasonsOnStaleRetryAndEmptyScope(t *testing.T) {
	t.Parallel()

	stream := strings.Join([]string{
		`{"type":"watch_cycle_started","protocol_version":6,"request_id":"req-w","cycle":2,"watch_mode":"affected","scope":"widened","previous_generation":1,"generation":2,"changed_paths":["gdtest.json"],"widened":true,"widening_reason":"selected because gdtest.json is a project-wide input","reasons":[{"file":"tests/math.test.gd","kind":"global_input","changed":"gdtest.json","message":"selected because gdtest.json is a project-wide input"}]}`,
		`{"protocol_version":6,"type":"run_started","request_id":"req-w","run_id":"run-old","generation":2}`,
		`{"type":"stale_retry","protocol_version":6,"request_id":"req-w","run_id":"run-old","generation":2,"cycle":2,"attempt":1,"max_retries":3,"message":"project sources changed during the run; re-planning against the current generation"}`,
		`{"type":"summary","protocol_version":6,"completed":true,"status":"empty","exit_code":0,"empty":true,"request_id":"req-w","generation":3,"cycle":2,"message":"no tests were affected","summary":{"cases":[]}}`,
		`{"type":"watch_cycle_finished","protocol_version":6,"request_id":"req-w","cycle":2,"watch_mode":"affected","scope":"empty","previous_generation":1,"generation":3,"changed_paths":["src/unused.gd"],"completed":true,"status":"empty","exit_code":0,"message":"no tests were affected"}`,
		`{"type":"watch_cycle_started","protocol_version":6,"request_id":"req-w","cycle":3,"watch_mode":"affected","scope":"affected","previous_generation":3,"generation":4,"changed_paths":["src/math.gd"],"reasons":[{"file":"tests/math.test.gd","kind":"direct_dependency","changed":"src/math.gd","message":"selected because tests/math.test.gd depends on src/math.gd"}]}`,
		`{"type":"summary","protocol_version":6,"completed":true,"status":"empty","exit_code":0,"empty":true,"request_id":"req-w","generation":4,"cycle":3,"message":"no tests were affected","summary":{"cases":[]}}`,
		`{"type":"watch_cycle_finished","protocol_version":6,"request_id":"req-w","cycle":3,"watch_mode":"affected","scope":"empty","previous_generation":3,"generation":4,"changed_paths":["src/math.gd"],"completed":true,"status":"empty","exit_code":0,"message":"no tests were affected"}`,
		`{"type":"watch_finished","protocol_version":6,"request_id":"req-w","completed":true,"status":"canceled","exit_code":130,"cycles":3,"generation":4}`,
	}, "\n") + "\n"

	report := ConsumeWatchStream(strings.NewReader(stream), StreamConsumerOptions{ExpectedRequestID: "req-w"})
	assert.Equal(t, StreamStateCanceled, report.State)
	assert.True(t, report.Completed)
	require.Len(t, report.Cycles, 2)

	retriedEmpty := report.Cycles[0]
	assert.Equal(t, WatchScopeEmpty, retriedEmpty.Scope)
	assert.False(t, retriedEmpty.Widened)
	assert.Empty(t, retriedEmpty.WideningReason)
	assert.Empty(t, retriedEmpty.Reasons)
	assert.Len(t, retriedEmpty.StaleRetries, 1)

	finishedEmpty := report.Cycles[1]
	assert.Equal(t, WatchScopeEmpty, finishedEmpty.Scope)
	assert.False(t, finishedEmpty.Widened)
	assert.Empty(t, finishedEmpty.WideningReason)
	assert.Empty(t, finishedEmpty.Reasons)
}

func TestConsumeBenchmarkStreamDiscardsSupersededSamplesAndRejectsMissingTerminal(t *testing.T) {
	t.Parallel()

	t.Run("stale retry clears obsolete benchmark samples", func(t *testing.T) {
		t.Parallel()
		stream := strings.Join([]string{
			`{"protocol_version":6,"type":"benchmark_run_started","request_id":"req-b","run_id":"run-old","generation":1}`,
			`{"protocol_version":6,"type":"benchmark_sample","request_id":"req-b","run_id":"run-old","benchmark_id":"b.bench.gd::benchmark_a","sample_index":1,"duration_ns":99999,"iterations":1,"generation":1}`,
			`{"type":"stale_retry","protocol_version":6,"request_id":"req-b","run_id":"run-old","generation":1,"attempt":1,"max_retries":3,"message":"stale"}`,
			`{"protocol_version":6,"type":"benchmark_sample","request_id":"req-b","run_id":"run-old","benchmark_id":"b.bench.gd::benchmark_a","sample_index":2,"duration_ns":88888,"iterations":1,"generation":1}`,
			`{"protocol_version":6,"type":"benchmark_run_started","request_id":"req-b","run_id":"run-new","generation":2}`,
			`{"protocol_version":6,"type":"benchmark_sample","request_id":"req-b","run_id":"run-new","benchmark_id":"b.bench.gd::benchmark_a","sample_index":1,"duration_ns":1000,"iterations":1,"generation":2}`,
			`{"type":"benchmark_results","protocol_version":6,"completed":true,"status":"pass","exit_code":0,"request_id":"req-b","run_id":"run-new","generation":2,"results":{"schema_version":1,"environment":{"logical_cpu_count":4,"dirty_worktree":false},"benchmarks":[{"id":"b.bench.gd::benchmark_a","generation":2,"content_fingerprint":"fp2","sample_count":1,"iterations":1,"samples":{"min_ns":1000,"median_ns":1000,"p95_ns":1000,"max_ns":1000,"raw_samples_ns":[1000]}}]}}`,
		}, "\n") + "\n"

		report := ConsumeBenchmarkStream(strings.NewReader(stream), StreamConsumerOptions{ExpectedRequestID: "req-b"})
		assert.Equal(t, StreamStateSuccess, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, "run-new", report.RunID)
		require.Len(t, report.Events, 2)
		for _, event := range report.Events {
			assert.Equal(t, "run-new", event.RunID)
		}
		require.Len(t, report.Diagnostics, 2)
		assert.Equal(t, "stream.stale_retry", report.Diagnostics[0].Code)
		assert.Equal(t, "stream.late_event", report.Diagnostics[1].Code)
	})

	t.Run("missing benchmark_results resolves incomplete", func(t *testing.T) {
		t.Parallel()
		stream := `{"protocol_version":6,"type":"benchmark_run_started","request_id":"req-b","run_id":"run-1","generation":1}` + "\n"
		report := ConsumeBenchmarkStream(strings.NewReader(stream), StreamConsumerOptions{ExpectedRequestID: "req-b"})
		assert.Equal(t, StreamStateIncomplete, report.State)
		assert.False(t, report.Completed)
	})
}

func TestJSONLCompleteEncodesUniformSummaryWithNonNilCases(t *testing.T) {
	t.Parallel()

	var output bytes.Buffer
	machine := NewJSONL(&output)
	require.NoError(t, machine.Complete(BuildStreamSummary(
		results.Summary{
			Todo:           1,
			PolicyFailures: []results.PolicyFailure{{Status: "todo", Count: 1}},
		},
		1,
		"req-42",
		"run-42",
		3,
		0,
		nil,
	)))

	var decoded StreamSummary
	require.NoError(t, json.Unmarshal(output.Bytes(), &decoded))
	assert.Equal(t, StreamRecordSummary, decoded.Type)
	assert.Equal(t, model.ProtocolVersion, decoded.ProtocolVersion)
	assert.True(t, decoded.Completed)
	assert.Equal(t, StreamStatusStrictFail, decoded.Status)
	assert.Equal(t, 1, decoded.ExitCode)
	assert.Equal(t, "req-42", decoded.RequestID)
	assert.Equal(t, "run-42", decoded.RunID)
	assert.Equal(t, uint64(3), decoded.Generation)
	assert.NotNil(t, decoded.Summary.Cases)
	require.Len(t, decoded.StrictViolations, 1)
	assert.Equal(t, "todo", decoded.StrictViolations[0].Status)
}
