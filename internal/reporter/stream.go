package reporter

import (
	"fmt"
	"strings"

	"github.com/cafecito-games/gdtest/internal/benchmark"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/protocol"
	"github.com/cafecito-games/gdtest/internal/results"
)

// Machine JSONL stream record types emitted alongside execution events.
const (
	StreamRecordSummary             = "summary"
	StreamRecordTimings             = "timings"
	StreamRecordStaleRetry          = "stale_retry"
	StreamRecordWatchCycleStarted   = "watch_cycle_started"
	StreamRecordWatchCycleFinished  = "watch_cycle_finished"
	StreamRecordWatchFinished       = "watch_finished"
	StreamRecordBenchmarkResults    = "benchmark_results"
	StreamRecordBenchmarkComparison = "benchmark_comparison"
)

// Machine stream completion statuses distinguish passing, empty, failed,
// strict-policy-only failed, errored, and canceled outcomes.
const (
	StreamStatusPass       = "pass"
	StreamStatusEmpty      = "empty"
	StreamStatusFail       = "fail"
	StreamStatusStrictFail = "strict_fail"
	StreamStatusError      = "error"
	StreamStatusCanceled   = "canceled"
)

// Watch modes and per-cycle selection scopes emitted on watch stream records.
const (
	WatchModeFull     = "full"
	WatchModeAffected = "affected"

	WatchScopeInitial  = "initial"
	WatchScopeFull     = "full"
	WatchScopeAffected = "affected"
	WatchScopeWidened  = "widened"
	WatchScopeEmpty    = "empty"
)

// Machine stream bounds align with the bounded local JSONL protocol limits.
const (
	StreamMaxRecordBytes = protocol.DefaultMaxMessageSize
	StreamMaxJSONNesting = protocol.DefaultMaxNesting
)

// StreamError describes a path-neutral terminal error on a machine JSONL stream.
type StreamError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

// StreamSummary is the authoritative terminal JSONL record for a test run or
// watch cycle. It preserves the nested "summary" object and adds explicit
// completion, correlation, and strict-policy metadata.
type StreamSummary struct {
	Type             string                  `json:"type"`
	ProtocolVersion  int                     `json:"protocol_version,omitempty"`
	Completed        bool                    `json:"completed"`
	Status           string                  `json:"status"`
	ExitCode         int                     `json:"exit_code"`
	RequestID        string                  `json:"request_id,omitempty"`
	RunID            string                  `json:"run_id,omitempty"`
	Generation       uint64                  `json:"generation,omitempty"`
	Cycle            int                     `json:"cycle,omitempty"`
	Stale            bool                    `json:"stale,omitempty"`
	Empty            bool                    `json:"empty,omitempty"`
	Passed           *int                    `json:"passed,omitempty"`
	Message          string                  `json:"message,omitempty"`
	StrictViolations []results.PolicyFailure `json:"strict_violations,omitempty"`
	Error            *StreamError            `json:"error,omitempty"`
	Summary          results.Summary         `json:"summary"`
}

// StreamTimings carries phase timing telemetry emitted after a run summary.
type StreamTimings struct {
	Type      string           `json:"type"`
	RequestID string           `json:"request_id,omitempty"`
	RunID     string           `json:"run_id,omitempty"`
	Cycle     int              `json:"cycle,omitempty"`
	TimingsNS map[string]int64 `json:"timings_ns"`
}

// StreamStaleRetry announces that an attempt was superseded because project
// sources changed during discovery or execution and a fresh attempt will start.
type StreamStaleRetry struct {
	Type            string `json:"type"`
	ProtocolVersion int    `json:"protocol_version,omitempty"`
	RequestID       string `json:"request_id,omitempty"`
	RunID           string `json:"run_id,omitempty"`
	Generation      uint64 `json:"generation,omitempty"`
	Cycle           int    `json:"cycle,omitempty"`
	Attempt         int    `json:"attempt"`
	MaxRetries      int    `json:"max_retries"`
	Message         string `json:"message,omitempty"`
}

// StreamSelectionReason explains why one test file was selected in a watch cycle.
type StreamSelectionReason struct {
	TestID  string   `json:"test_id,omitempty"`
	File    string   `json:"file"`
	Kind    string   `json:"kind"`
	Changed string   `json:"changed,omitempty"`
	Chain   []string `json:"chain,omitempty"`
	Message string   `json:"message"`
}

// StreamWatchCycle marks the start or completion of one watch cycle.
type StreamWatchCycle struct {
	Type               string                  `json:"type"`
	ProtocolVersion    int                     `json:"protocol_version,omitempty"`
	RequestID          string                  `json:"request_id,omitempty"`
	Cycle              int                     `json:"cycle"`
	WatchMode          string                  `json:"watch_mode,omitempty"`
	Scope              string                  `json:"scope,omitempty"`
	PreviousGeneration uint64                  `json:"previous_generation,omitempty"`
	Generation         uint64                  `json:"generation,omitempty"`
	ChangedPaths       []string                `json:"changed_paths,omitempty"`
	Widened            bool                    `json:"widened,omitempty"`
	WideningReason     string                  `json:"widening_reason,omitempty"`
	Reasons            []StreamSelectionReason `json:"reasons,omitempty"`
	Completed          bool                    `json:"completed,omitempty"`
	Status             string                  `json:"status,omitempty"`
	ExitCode           *int                    `json:"exit_code,omitempty"`
	RunID              string                  `json:"run_id,omitempty"`
	Message            string                  `json:"message,omitempty"`
}

// StreamWatchFinished is the authoritative terminal record of a watch session.
type StreamWatchFinished struct {
	Type            string       `json:"type"`
	ProtocolVersion int          `json:"protocol_version,omitempty"`
	RequestID       string       `json:"request_id,omitempty"`
	Completed       bool         `json:"completed"`
	Status          string       `json:"status"`
	ExitCode        int          `json:"exit_code"`
	Cycles          int          `json:"cycles"`
	Generation      uint64       `json:"generation,omitempty"`
	Message         string       `json:"message,omitempty"`
	Error           *StreamError `json:"error,omitempty"`
}

// StreamBenchmarkResults is the authoritative terminal record of `gdtest bench --json`.
type StreamBenchmarkResults struct {
	Type            string              `json:"type"`
	ProtocolVersion int                 `json:"protocol_version,omitempty"`
	Completed       bool                `json:"completed"`
	Status          string              `json:"status"`
	ExitCode        int                 `json:"exit_code"`
	RequestID       string              `json:"request_id,omitempty"`
	RunID           string              `json:"run_id,omitempty"`
	Generation      uint64              `json:"generation,omitempty"`
	Stale           bool                `json:"stale,omitempty"`
	Empty           bool                `json:"empty,omitempty"`
	Message         string              `json:"message,omitempty"`
	Error           *StreamError        `json:"error,omitempty"`
	Results         benchmark.ResultSet `json:"results"`
}

// StreamBenchmarkComparison carries optional baseline comparison telemetry
// emitted after benchmark_results.
type StreamBenchmarkComparison struct {
	Type       string               `json:"type"`
	RequestID  string               `json:"request_id,omitempty"`
	RunID      string               `json:"run_id,omitempty"`
	Comparison benchmark.Comparison `json:"comparison"`
}

// FormatStrictPolicyMessage returns a deterministic summary string for enabled
// strict outcome violations.
func FormatStrictPolicyMessage(violations []results.PolicyFailure) string {
	if len(violations) == 0 {
		return ""
	}
	parts := make([]string, 0, len(violations))
	for _, failure := range violations {
		parts = append(parts, fmt.Sprintf("%d %s", failure.Count, failure.Status))
	}
	return "strict policy failed: " + strings.Join(parts, ", ")
}

// ClassifyRunSummary determines the machine completion status and optional
// human-readable reason for a completed run summary and CLI exit code.
func ClassifyRunSummary(summary results.Summary, exitCode int) (string, string) {
	switch exitCode {
	case 0:
		return StreamStatusPass, ""
	case 130:
		return StreamStatusCanceled, "run canceled"
	case 2:
		return StreamStatusError, ""
	case 1:
		if summary.Failed == 0 && summary.Errored == 0 && len(summary.NotExecuted) == 0 && len(summary.PolicyFailures) > 0 {
			return StreamStatusStrictFail, FormatStrictPolicyMessage(summary.PolicyFailures)
		}
		if len(summary.PolicyFailures) > 0 {
			return StreamStatusFail, FormatStrictPolicyMessage(summary.PolicyFailures)
		}
		return StreamStatusFail, ""
	default:
		return StreamStatusError, ""
	}
}

// BuildStreamSummary constructs an authoritative terminal StreamSummary from a
// folded run summary and correlation metadata.
func BuildStreamSummary(
	summary results.Summary,
	exitCode int,
	requestID string,
	runID string,
	generation uint64,
	cycle int,
	streamError *StreamError,
) StreamSummary {
	if summary.Cases == nil {
		summary.Cases = []results.CaseResult{}
	}
	status, message := ClassifyRunSummary(summary, exitCode)
	if streamError != nil && message == "" {
		message = streamError.Message
	}
	var strictViolations []results.PolicyFailure
	if len(summary.PolicyFailures) > 0 {
		strictViolations = append([]results.PolicyFailure(nil), summary.PolicyFailures...)
	}
	return StreamSummary{
		Type:             StreamRecordSummary,
		ProtocolVersion:  model.ProtocolVersion,
		Completed:        true,
		Status:           status,
		ExitCode:         exitCode,
		RequestID:        requestID,
		RunID:            runID,
		Generation:       generation,
		Cycle:            cycle,
		Stale:            summary.Stale,
		Message:          message,
		StrictViolations: strictViolations,
		Error:            streamError,
		Summary:          summary,
	}
}

// BuildEmptyStreamSummary constructs a backward-compatible terminal
// StreamSummary for an allowed empty selection (`--allow-empty` or empty
// `--affected`). It retains top-level passed=0 and message alongside the
// uniform nested summary object and completion metadata.
func BuildEmptyStreamSummary(
	message string,
	requestID string,
	generation uint64,
	cycle int,
) StreamSummary {
	zero := 0
	return StreamSummary{
		Type:            StreamRecordSummary,
		ProtocolVersion: model.ProtocolVersion,
		Completed:       true,
		Status:          StreamStatusEmpty,
		ExitCode:        0,
		RequestID:       requestID,
		Generation:      generation,
		Cycle:           cycle,
		Empty:           true,
		Passed:          &zero,
		Message:         message,
		Summary: results.Summary{
			Cases: []results.CaseResult{},
		},
	}
}
