package reporter

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"slices"

	"github.com/cafecito-games/gdtest/internal/benchmark"
	"github.com/cafecito-games/gdtest/internal/model"
)

// StreamState classifies the fail-closed outcome of consuming a machine JSONL stream.
type StreamState string

const (
	StreamStateSuccess    StreamState = "success"
	StreamStateFailed     StreamState = "failed"
	StreamStateError      StreamState = "error"
	StreamStateCanceled   StreamState = "canceled"
	StreamStateIncomplete StreamState = "incomplete"
)

// StreamDiagnostic retains non-fatal anomalies such as late events from
// obsolete requests and fatal framing/protocol errors.
type StreamDiagnostic struct {
	Code       string `json:"code"`
	Message    string `json:"message"`
	Line       int    `json:"line,omitempty"`
	RecordType string `json:"record_type,omitempty"`
	RequestID  string `json:"request_id,omitempty"`
	RunID      string `json:"run_id,omitempty"`
}

// StreamConsumerOptions configures bounds and correlation for stream decoding.
type StreamConsumerOptions struct {
	ExpectedRequestID string
	MaxRecordBytes    int
	MaxNesting        int
}

// RunStreamReport is the fail-closed result of consuming one `gdtest run --json` stream.
type RunStreamReport struct {
	State               StreamState
	RequestID           string
	RunID               string
	Generation          uint64
	ExitCode            int
	Completed           bool
	StrictPolicyFailure bool
	Stale               bool
	Empty               bool
	Events              []model.Event
	Summary             *StreamSummary
	TimingsNS           map[string]int64
	StaleRetries        []StreamStaleRetry
	Diagnostics         []StreamDiagnostic
}

// WatchCycleReport is the folded result of one watch cycle inside a watch stream.
type WatchCycleReport struct {
	Cycle              int
	WatchMode          string
	Scope              string
	PreviousGeneration uint64
	Generation         uint64
	ChangedPaths       []string
	Widened            bool
	WideningReason     string
	Reasons            []StreamSelectionReason
	RunID              string
	Completed          bool
	Status             string
	ExitCode           int
	Message            string
	Events             []model.Event
	Summary            *StreamSummary
	TimingsNS          map[string]int64
	StaleRetries       []StreamStaleRetry
}

// WatchStreamReport is the fail-closed result of consuming one `gdtest watch --json` stream.
type WatchStreamReport struct {
	State       StreamState
	RequestID   string
	ExitCode    int
	Completed   bool
	Cycles      []WatchCycleReport
	Finished    *StreamWatchFinished
	Diagnostics []StreamDiagnostic
}

// BenchmarkStreamReport is the fail-closed result of consuming one `gdtest bench --json` stream.
type BenchmarkStreamReport struct {
	State        StreamState
	RequestID    string
	RunID        string
	Generation   uint64
	ExitCode     int
	Completed    bool
	Stale        bool
	Empty        bool
	Events       []model.BenchmarkEvent
	Results      *StreamBenchmarkResults
	Comparison   *benchmark.Comparison
	StaleRetries []StreamStaleRetry
	Diagnostics  []StreamDiagnostic
}

type recordProbe struct {
	Type      string `json:"type"`
	RequestID string `json:"request_id"`
	RunID     string `json:"run_id"`
	Cycle     int    `json:"cycle"`
}

type boundedStreamLine struct {
	number       int
	data         []byte
	unterminated bool
}

func resolveStreamBounds(options StreamConsumerOptions) (int, int) {
	maxBytes := options.MaxRecordBytes
	if maxBytes <= 0 {
		maxBytes = StreamMaxRecordBytes
	}
	maxNesting := options.MaxNesting
	if maxNesting <= 0 {
		maxNesting = StreamMaxJSONNesting
	}
	return maxBytes, maxNesting
}

func readBoundedStreamLines(
	reader io.Reader,
	maxBytes int,
	maxNesting int,
	handle func(boundedStreamLine) error,
) *StreamDiagnostic {
	buffered := bufio.NewReaderSize(reader, min(maxBytes+1, 64*1024))
	lineNumber := 0
	for {
		raw, unterminated, err := readOneBoundedLine(buffered, maxBytes)
		if errors.Is(err, io.EOF) {
			return nil
		}
		lineNumber++
		if err != nil {
			code := "stream.read_error"
			if errors.Is(err, errRecordTooLarge) {
				code = "stream.record_too_large"
			}
			return &StreamDiagnostic{Code: code, Message: err.Error(), Line: lineNumber}
		}
		trimmed := bytes.TrimSpace(raw)
		if len(trimmed) == 0 {
			continue
		}
		depth := measureJSONNesting(trimmed)
		if depth > maxNesting {
			return &StreamDiagnostic{
				Code:    "stream.nesting_exceeded",
				Message: fmt.Sprintf("stream record nesting %d exceeds %d", depth, maxNesting),
				Line:    lineNumber,
			}
		}
		if handleErr := handle(boundedStreamLine{
			number:       lineNumber,
			data:         trimmed,
			unterminated: unterminated,
		}); handleErr != nil {
			var diagnosticErr *streamDiagnosticError
			if errors.As(handleErr, &diagnosticErr) {
				diagnostic := diagnosticErr.diagnostic
				if diagnostic.Line == 0 {
					diagnostic.Line = lineNumber
				}
				return &diagnostic
			}
			return &StreamDiagnostic{
				Code:    "stream.malformed_record",
				Message: handleErr.Error(),
				Line:    lineNumber,
			}
		}
	}
}

var errRecordTooLarge = errors.New("stream record exceeds maximum byte limit")

type streamDiagnosticError struct {
	diagnostic StreamDiagnostic
}

func (e *streamDiagnosticError) Error() string { return e.diagnostic.Message }

func readOneBoundedLine(reader *bufio.Reader, maxBytes int) ([]byte, bool, error) {
	line := make([]byte, 0, min(maxBytes, 4096))
	for {
		fragment, err := reader.ReadSlice('\n')
		if len(line)+len(fragment) > maxBytes {
			return nil, false, fmt.Errorf("%w (%d bytes)", errRecordTooLarge, maxBytes)
		}
		line = append(line, fragment...)
		switch {
		case errors.Is(err, bufio.ErrBufferFull):
			continue
		case errors.Is(err, io.EOF) && len(line) == 0:
			return nil, false, io.EOF
		case errors.Is(err, io.EOF):
			return line, true, nil
		case err != nil:
			return nil, false, err
		default:
			return line, false, nil
		}
	}
}

func measureJSONNesting(data []byte) int {
	depth := 0
	maximum := 0
	inString := false
	escaped := false
	for _, current := range data {
		if inString {
			if escaped {
				escaped = false
				continue
			}
			if current == '\\' {
				escaped = true
				continue
			}
			if current == '"' {
				inString = false
			}
			continue
		}
		switch current {
		case '"':
			inString = true
		case '{', '[':
			depth++
			maximum = max(maximum, depth)
		case '}', ']':
			depth--
		}
	}
	return maximum
}

func decodeRecordObject(line boundedStreamLine, destination any) error {
	if err := json.Unmarshal(line.data, destination); err != nil {
		if line.unterminated {
			return &streamDiagnosticError{diagnostic: StreamDiagnostic{
				Code:    "stream.truncated_record",
				Message: fmt.Sprintf("truncated JSONL record at EOF: %v", err),
				Line:    line.number,
			}}
		}
		return &streamDiagnosticError{diagnostic: StreamDiagnostic{
			Code:    "stream.malformed_record",
			Message: fmt.Sprintf("malformed JSONL record: %v", err),
			Line:    line.number,
		}}
	}
	return nil
}

func isRunExecutionEventType(recordType string) bool {
	switch model.EventType(recordType) {
	case model.EventWorkerReady,
		model.EventRunStarted,
		model.EventSuiteStarted,
		model.EventCaseStarted,
		model.EventAssertionFail,
		model.EventCaseWarning,
		model.EventOutput,
		model.EventCaseFinished,
		model.EventSuiteFinished,
		model.EventRunFinished,
		model.EventWorkerTainted,
		model.EventWorkerError:
		return true
	default:
		return false
	}
}

func isBenchmarkEventType(recordType string) bool {
	switch model.BenchmarkEventType(recordType) {
	case model.EventBenchmarkRunStarted,
		model.EventBenchmarkStarted,
		model.EventBenchmarkSampleStarted,
		model.EventBenchmarkSample,
		model.EventBenchmarkFinished,
		model.EventBenchmarkRunFinished,
		model.EventBenchmarkWorkerError:
		return true
	default:
		return false
	}
}

func validateRunTerminalConsistency(summary StreamSummary) error {
	if !summary.Completed {
		return errors.New("terminal summary record does not assert completed=true")
	}
	switch summary.Status {
	case StreamStatusPass, StreamStatusEmpty:
		if summary.ExitCode != 0 {
			return fmt.Errorf("terminal status %q conflicts with exit_code %d", summary.Status, summary.ExitCode)
		}
		if summary.Summary.HasFailures() || summary.Summary.HasInfrastructureFailure() {
			return fmt.Errorf("terminal status %q conflicts with recorded failures or infrastructure errors", summary.Status)
		}
	case StreamStatusFail:
		if summary.ExitCode != 1 {
			return fmt.Errorf("terminal status %q conflicts with exit_code %d", summary.Status, summary.ExitCode)
		}
	case StreamStatusStrictFail:
		if summary.ExitCode != 1 {
			return fmt.Errorf("terminal status %q conflicts with exit_code %d", summary.Status, summary.ExitCode)
		}
		if len(summary.StrictViolations) == 0 && len(summary.Summary.PolicyFailures) == 0 {
			return errors.New("strict_fail terminal record must include strict policy violations")
		}
	case StreamStatusError:
		if summary.ExitCode != 2 {
			return fmt.Errorf("terminal status %q conflicts with exit_code %d", summary.Status, summary.ExitCode)
		}
	case StreamStatusCanceled:
		if summary.ExitCode != 130 {
			return fmt.Errorf("terminal status %q conflicts with exit_code %d", summary.Status, summary.ExitCode)
		}
	default:
		return fmt.Errorf("unknown terminal summary status %q", summary.Status)
	}
	return nil
}

func stateFromRunSummary(summary StreamSummary) StreamState {
	switch summary.Status {
	case StreamStatusPass, StreamStatusEmpty:
		return StreamStateSuccess
	case StreamStatusFail, StreamStatusStrictFail:
		return StreamStateFailed
	case StreamStatusCanceled:
		return StreamStateCanceled
	default:
		return StreamStateError
	}
}

func validateBenchmarkTerminalConsistency(record StreamBenchmarkResults) error {
	if !record.Completed {
		return errors.New("terminal benchmark_results record does not assert completed=true")
	}
	switch record.Status {
	case StreamStatusPass, StreamStatusEmpty:
		if record.ExitCode != 0 {
			return fmt.Errorf("benchmark terminal status %q conflicts with exit_code %d", record.Status, record.ExitCode)
		}
		if record.Results.SchemaVersion != benchmark.SchemaVersion {
			return fmt.Errorf("benchmark result schema_version %d does not match %d", record.Results.SchemaVersion, benchmark.SchemaVersion)
		}
		if record.Status == StreamStatusPass {
			if err := benchmark.Validate(record.Results); err != nil {
				return fmt.Errorf("invalid benchmark results payload: %w", err)
			}
		}
	case StreamStatusError:
		if record.ExitCode != 2 {
			return fmt.Errorf("benchmark terminal status %q conflicts with exit_code %d", record.Status, record.ExitCode)
		}
	case StreamStatusCanceled:
		if record.ExitCode != 130 {
			return fmt.Errorf("benchmark terminal status %q conflicts with exit_code %d", record.Status, record.ExitCode)
		}
	default:
		return fmt.Errorf("unknown benchmark terminal status %q", record.Status)
	}
	return nil
}

// ConsumeRunStream decodes one `gdtest run --json` stream under fail-closed rules.
// Missing terminal completion evidence, truncated lines, malformed records, or
// protocol violations never resolve to StreamStateSuccess. Late events from an
// obsolete request or superseded run attempt are ignored for current results
// while retained in Diagnostics.
func ConsumeRunStream(reader io.Reader, options StreamConsumerOptions) RunStreamReport {
	maxBytes, maxNesting := resolveStreamBounds(options)
	report := RunStreamReport{
		State:     StreamStateIncomplete,
		RequestID: options.ExpectedRequestID,
	}
	supersededRuns := make(map[string]struct{})
	activeRunID := ""

	fatal := readBoundedStreamLines(reader, maxBytes, maxNesting, func(line boundedStreamLine) error {
		var probe recordProbe
		if err := decodeRecordObject(line, &probe); err != nil {
			return err
		}
		if probe.Type == "" {
			return &streamDiagnosticError{diagnostic: StreamDiagnostic{
				Code:    "stream.malformed_record",
				Message: "stream record missing required type field",
				Line:    line.number,
			}}
		}
		if probe.RequestID != "" {
			if report.RequestID == "" {
				report.RequestID = probe.RequestID
			} else if probe.RequestID != report.RequestID {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    fmt.Sprintf("ignored record for obsolete request_id %q (active %q)", probe.RequestID, report.RequestID),
					Line:       line.number,
					RecordType: probe.Type,
					RequestID:  probe.RequestID,
					RunID:      probe.RunID,
				})
				return nil
			}
		}
		if probe.RunID != "" {
			if _, obsolete := supersededRuns[probe.RunID]; obsolete {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    fmt.Sprintf("ignored record for superseded run_id %q", probe.RunID),
					Line:       line.number,
					RecordType: probe.Type,
					RequestID:  probe.RequestID,
					RunID:      probe.RunID,
				})
				return nil
			}
		}

		switch probe.Type {
		case StreamRecordStaleRetry:
			var retry StreamStaleRetry
			if err := decodeRecordObject(line, &retry); err != nil {
				return err
			}
			if retry.RunID != "" {
				supersededRuns[retry.RunID] = struct{}{}
			}
			if activeRunID != "" {
				supersededRuns[activeRunID] = struct{}{}
			}
			activeRunID = ""
			report.Events = nil
			report.StaleRetries = append(report.StaleRetries, retry)
			report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
				Code:       "stream.stale_retry",
				Message:    retry.Message,
				Line:       line.number,
				RecordType: retry.Type,
				RequestID:  retry.RequestID,
				RunID:      retry.RunID,
			})
			return nil

		case StreamRecordSummary:
			var summary StreamSummary
			if err := decodeRecordObject(line, &summary); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    "ignored duplicate terminal summary after stream completion",
					Line:       line.number,
					RecordType: summary.Type,
					RequestID:  summary.RequestID,
					RunID:      summary.RunID,
				})
				return nil
			}
			if err := validateRunTerminalConsistency(summary); err != nil {
				return &streamDiagnosticError{diagnostic: StreamDiagnostic{
					Code:       "stream.inconsistent_terminal",
					Message:    err.Error(),
					Line:       line.number,
					RecordType: summary.Type,
					RequestID:  summary.RequestID,
					RunID:      summary.RunID,
				}}
			}
			summaryCopy := summary
			report.Summary = &summaryCopy
			report.Completed = true
			report.ExitCode = summary.ExitCode
			report.Stale = summary.Stale || summary.Summary.Stale
			report.Empty = summary.Empty
			report.StrictPolicyFailure = summary.Status == StreamStatusStrictFail ||
				(summary.ExitCode == 1 && summary.Summary.Failed == 0 && summary.Summary.Errored == 0 && len(summary.Summary.NotExecuted) == 0 &&
					(len(summary.StrictViolations) > 0 || len(summary.Summary.PolicyFailures) > 0))
			if summary.RunID != "" {
				report.RunID = summary.RunID
			}
			if summary.Generation > 0 {
				report.Generation = summary.Generation
			}
			report.State = stateFromRunSummary(summary)
			return nil

		case StreamRecordTimings:
			var timings StreamTimings
			if err := decodeRecordObject(line, &timings); err != nil {
				return err
			}
			report.TimingsNS = timings.TimingsNS
			return nil

		default:
			if !isRunExecutionEventType(probe.Type) {
				return &streamDiagnosticError{diagnostic: StreamDiagnostic{
					Code:       "stream.unknown_record",
					Message:    fmt.Sprintf("unsupported run stream record type %q", probe.Type),
					Line:       line.number,
					RecordType: probe.Type,
					RequestID:  probe.RequestID,
					RunID:      probe.RunID,
				}}
			}
			var event model.Event
			if err := decodeRecordObject(line, &event); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    fmt.Sprintf("ignored execution event %q after terminal summary", event.Type),
					Line:       line.number,
					RecordType: string(event.Type),
					RequestID:  event.RequestID,
					RunID:      event.RunID,
				})
				return nil
			}
			if event.RunID != "" {
				if activeRunID == "" {
					activeRunID = event.RunID
					report.RunID = event.RunID
				} else if event.RunID != activeRunID {
					report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
						Code:       "stream.late_event",
						Message:    fmt.Sprintf("ignored event for unexpected run_id %q (active %q)", event.RunID, activeRunID),
						Line:       line.number,
						RecordType: string(event.Type),
						RequestID:  event.RequestID,
						RunID:      event.RunID,
					})
					return nil
				}
			}
			if event.Generation > 0 {
				report.Generation = event.Generation
			}
			report.Events = append(report.Events, event)
			return nil
		}
	})

	if fatal != nil {
		report.Diagnostics = append(report.Diagnostics, *fatal)
		if fatal.Code == "stream.truncated_record" {
			report.State = StreamStateIncomplete
		} else {
			report.State = StreamStateError
		}
		report.Completed = false
		return report
	}
	if !report.Completed {
		report.State = StreamStateIncomplete
		report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
			Code:    "stream.missing_terminal",
			Message: "stream ended without an authoritative terminal summary record",
		})
	}
	return report
}

// ConsumeWatchStream decodes one `gdtest watch --json` stream under fail-closed
// rules, preserving completed watch cycles even when a later cycle or watch
// shutdown is truncated.
func ConsumeWatchStream(reader io.Reader, options StreamConsumerOptions) WatchStreamReport {
	maxBytes, maxNesting := resolveStreamBounds(options)
	report := WatchStreamReport{
		State:     StreamStateIncomplete,
		RequestID: options.ExpectedRequestID,
	}
	supersededRuns := make(map[string]struct{})
	var currentCycle *WatchCycleReport

	ensureCycle := func(cycleNumber int) *WatchCycleReport {
		if currentCycle != nil && (cycleNumber == 0 || currentCycle.Cycle == cycleNumber) {
			return currentCycle
		}
		if cycleNumber == 0 {
			cycleNumber = len(report.Cycles) + 1
		}
		currentCycle = &WatchCycleReport{Cycle: cycleNumber}
		return currentCycle
	}

	fatal := readBoundedStreamLines(reader, maxBytes, maxNesting, func(line boundedStreamLine) error {
		var probe recordProbe
		if err := decodeRecordObject(line, &probe); err != nil {
			return err
		}
		if probe.Type == "" {
			return &streamDiagnosticError{diagnostic: StreamDiagnostic{
				Code:    "stream.malformed_record",
				Message: "stream record missing required type field",
				Line:    line.number,
			}}
		}
		if probe.RequestID != "" {
			if report.RequestID == "" {
				report.RequestID = probe.RequestID
			} else if probe.RequestID != report.RequestID {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    fmt.Sprintf("ignored record for obsolete request_id %q (active %q)", probe.RequestID, report.RequestID),
					Line:       line.number,
					RecordType: probe.Type,
					RequestID:  probe.RequestID,
					RunID:      probe.RunID,
				})
				return nil
			}
		}
		if probe.RunID != "" {
			if _, obsolete := supersededRuns[probe.RunID]; obsolete {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    fmt.Sprintf("ignored record for superseded run_id %q", probe.RunID),
					Line:       line.number,
					RecordType: probe.Type,
					RequestID:  probe.RequestID,
					RunID:      probe.RunID,
				})
				return nil
			}
		}

		switch probe.Type {
		case StreamRecordWatchCycleStarted:
			var cycleRecord StreamWatchCycle
			if err := decodeRecordObject(line, &cycleRecord); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    "ignored watch_cycle_started after watch_finished",
					Line:       line.number,
					RecordType: cycleRecord.Type,
					RequestID:  cycleRecord.RequestID,
				})
				return nil
			}
			currentCycle = &WatchCycleReport{
				Cycle:              cycleRecord.Cycle,
				WatchMode:          cycleRecord.WatchMode,
				Scope:              cycleRecord.Scope,
				PreviousGeneration: cycleRecord.PreviousGeneration,
				Generation:         cycleRecord.Generation,
				ChangedPaths:       slices.Clone(cycleRecord.ChangedPaths),
				Widened:            cycleRecord.Widened,
				WideningReason:     cycleRecord.WideningReason,
				Reasons:            cloneSelectionReasons(cycleRecord.Reasons),
				Message:            cycleRecord.Message,
			}
			return nil

		case StreamRecordWatchCycleFinished:
			var cycleRecord StreamWatchCycle
			if err := decodeRecordObject(line, &cycleRecord); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    "ignored watch_cycle_finished after watch_finished",
					Line:       line.number,
					RecordType: cycleRecord.Type,
					RequestID:  cycleRecord.RequestID,
					RunID:      cycleRecord.RunID,
				})
				return nil
			}
			cycle := ensureCycle(cycleRecord.Cycle)
			if cycleRecord.WatchMode != "" {
				cycle.WatchMode = cycleRecord.WatchMode
			}
			if cycleRecord.Scope != "" {
				cycle.Scope = cycleRecord.Scope
				cycle.Widened = cycleRecord.Widened
				if !cycleRecord.Widened {
					cycle.WideningReason = ""
				}
				if cycleRecord.Scope == WatchScopeEmpty && len(cycleRecord.Reasons) == 0 {
					cycle.Reasons = nil
				}
			} else if cycleRecord.Widened {
				cycle.Widened = true
			}
			if cycleRecord.PreviousGeneration > 0 {
				cycle.PreviousGeneration = cycleRecord.PreviousGeneration
			}
			if cycleRecord.Generation > 0 {
				cycle.Generation = cycleRecord.Generation
			}
			if len(cycleRecord.ChangedPaths) > 0 {
				cycle.ChangedPaths = slices.Clone(cycleRecord.ChangedPaths)
			}
			if cycleRecord.WideningReason != "" {
				cycle.WideningReason = cycleRecord.WideningReason
			}
			if len(cycleRecord.Reasons) > 0 {
				cycle.Reasons = cloneSelectionReasons(cycleRecord.Reasons)
			}
			if cycleRecord.Message != "" {
				cycle.Message = cycleRecord.Message
			}
			if cycleRecord.RunID != "" {
				cycle.RunID = cycleRecord.RunID
			}
			if cycleRecord.Status != "" {
				cycle.Status = cycleRecord.Status
			}
			if cycleRecord.ExitCode != nil {
				cycle.ExitCode = *cycleRecord.ExitCode
			}
			cycle.Completed = cycleRecord.Completed && cycle.Summary != nil
			report.Cycles = append(report.Cycles, *cycle)
			currentCycle = nil
			return nil

		case StreamRecordWatchFinished:
			var finished StreamWatchFinished
			if err := decodeRecordObject(line, &finished); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    "ignored duplicate watch_finished after watch completion",
					Line:       line.number,
					RecordType: finished.Type,
					RequestID:  finished.RequestID,
				})
				return nil
			}
			if !finished.Completed {
				return &streamDiagnosticError{diagnostic: StreamDiagnostic{
					Code:       "stream.inconsistent_terminal",
					Message:    "watch_finished record does not assert completed=true",
					Line:       line.number,
					RecordType: finished.Type,
					RequestID:  finished.RequestID,
				}}
			}
			finishedCopy := finished
			report.Finished = &finishedCopy
			report.Completed = true
			report.ExitCode = finished.ExitCode
			switch finished.Status {
			case StreamStatusCanceled:
				if finished.ExitCode != 130 {
					return &streamDiagnosticError{diagnostic: StreamDiagnostic{
						Code:       "stream.inconsistent_terminal",
						Message:    fmt.Sprintf("watch_finished status %q conflicts with exit_code %d", finished.Status, finished.ExitCode),
						Line:       line.number,
						RecordType: finished.Type,
					}}
				}
				report.State = StreamStateCanceled
			case StreamStatusError:
				if finished.ExitCode != 2 {
					return &streamDiagnosticError{diagnostic: StreamDiagnostic{
						Code:       "stream.inconsistent_terminal",
						Message:    fmt.Sprintf("watch_finished status %q conflicts with exit_code %d", finished.Status, finished.ExitCode),
						Line:       line.number,
						RecordType: finished.Type,
					}}
				}
				report.State = StreamStateError
			default:
				return &streamDiagnosticError{diagnostic: StreamDiagnostic{
					Code:       "stream.inconsistent_terminal",
					Message:    fmt.Sprintf("unexpected watch_finished status %q", finished.Status),
					Line:       line.number,
					RecordType: finished.Type,
				}}
			}
			return nil

		case StreamRecordStaleRetry:
			var retry StreamStaleRetry
			if err := decodeRecordObject(line, &retry); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    "ignored stale_retry after watch_finished",
					Line:       line.number,
					RecordType: retry.Type,
					RequestID:  retry.RequestID,
					RunID:      retry.RunID,
				})
				return nil
			}
			cycle := ensureCycle(retry.Cycle)
			if retry.RunID != "" {
				supersededRuns[retry.RunID] = struct{}{}
			}
			if cycle.RunID != "" {
				supersededRuns[cycle.RunID] = struct{}{}
			}
			cycle.RunID = ""
			cycle.Events = nil
			cycle.Reasons = nil
			cycle.Widened = false
			cycle.WideningReason = ""
			cycle.StaleRetries = append(cycle.StaleRetries, retry)
			report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
				Code:       "stream.stale_retry",
				Message:    retry.Message,
				Line:       line.number,
				RecordType: retry.Type,
				RequestID:  retry.RequestID,
				RunID:      retry.RunID,
			})
			return nil

		case StreamRecordSummary:
			var summary StreamSummary
			if err := decodeRecordObject(line, &summary); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    "ignored summary after watch_finished",
					Line:       line.number,
					RecordType: summary.Type,
					RequestID:  summary.RequestID,
					RunID:      summary.RunID,
				})
				return nil
			}
			if err := validateRunTerminalConsistency(summary); err != nil {
				return &streamDiagnosticError{diagnostic: StreamDiagnostic{
					Code:       "stream.inconsistent_terminal",
					Message:    err.Error(),
					Line:       line.number,
					RecordType: summary.Type,
					RequestID:  summary.RequestID,
					RunID:      summary.RunID,
				}}
			}
			cycle := ensureCycle(summary.Cycle)
			summaryCopy := summary
			cycle.Summary = &summaryCopy
			cycle.Status = summary.Status
			cycle.ExitCode = summary.ExitCode
			if summary.RunID != "" {
				cycle.RunID = summary.RunID
			}
			if summary.Generation > 0 {
				cycle.Generation = summary.Generation
			}
			return nil

		case StreamRecordTimings:
			var timings StreamTimings
			if err := decodeRecordObject(line, &timings); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    "ignored timings after watch_finished",
					Line:       line.number,
					RecordType: timings.Type,
					RequestID:  timings.RequestID,
					RunID:      timings.RunID,
				})
				return nil
			}
			if currentCycle != nil {
				currentCycle.TimingsNS = timings.TimingsNS
			} else if len(report.Cycles) > 0 {
				report.Cycles[len(report.Cycles)-1].TimingsNS = timings.TimingsNS
			}
			return nil

		default:
			if !isRunExecutionEventType(probe.Type) {
				return &streamDiagnosticError{diagnostic: StreamDiagnostic{
					Code:       "stream.unknown_record",
					Message:    fmt.Sprintf("unsupported watch stream record type %q", probe.Type),
					Line:       line.number,
					RecordType: probe.Type,
					RequestID:  probe.RequestID,
					RunID:      probe.RunID,
				}}
			}
			var event model.Event
			if err := decodeRecordObject(line, &event); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    fmt.Sprintf("ignored event %q after watch_finished", event.Type),
					Line:       line.number,
					RecordType: string(event.Type),
					RequestID:  event.RequestID,
					RunID:      event.RunID,
				})
				return nil
			}
			cycle := ensureCycle(probe.Cycle)
			if event.RunID != "" {
				if cycle.RunID == "" {
					cycle.RunID = event.RunID
				} else if event.RunID != cycle.RunID {
					report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
						Code:       "stream.late_event",
						Message:    fmt.Sprintf("ignored event for unexpected run_id %q (active %q)", event.RunID, cycle.RunID),
						Line:       line.number,
						RecordType: string(event.Type),
						RequestID:  event.RequestID,
						RunID:      event.RunID,
					})
					return nil
				}
			}
			if event.Generation > 0 {
				cycle.Generation = event.Generation
			}
			cycle.Events = append(cycle.Events, event)
			return nil
		}
	})

	if fatal != nil {
		report.Diagnostics = append(report.Diagnostics, *fatal)
		if fatal.Code == "stream.truncated_record" {
			report.State = StreamStateIncomplete
		} else {
			report.State = StreamStateError
		}
		report.Completed = false
		return report
	}
	if !report.Completed {
		report.State = StreamStateIncomplete
		report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
			Code:    "stream.missing_terminal",
			Message: "watch stream ended without an authoritative watch_finished record",
		})
	}
	return report
}

// ConsumeBenchmarkStream decodes one `gdtest bench --json` stream under
// fail-closed rules, discarding samples from superseded stale-generation
// attempts and rejecting missing or malformed terminal results.
func ConsumeBenchmarkStream(reader io.Reader, options StreamConsumerOptions) BenchmarkStreamReport {
	maxBytes, maxNesting := resolveStreamBounds(options)
	report := BenchmarkStreamReport{
		State:     StreamStateIncomplete,
		RequestID: options.ExpectedRequestID,
	}
	supersededRuns := make(map[string]struct{})
	activeRunID := ""

	fatal := readBoundedStreamLines(reader, maxBytes, maxNesting, func(line boundedStreamLine) error {
		var probe recordProbe
		if err := decodeRecordObject(line, &probe); err != nil {
			return err
		}
		if probe.Type == "" {
			return &streamDiagnosticError{diagnostic: StreamDiagnostic{
				Code:    "stream.malformed_record",
				Message: "stream record missing required type field",
				Line:    line.number,
			}}
		}
		if probe.RequestID != "" {
			if report.RequestID == "" {
				report.RequestID = probe.RequestID
			} else if probe.RequestID != report.RequestID {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    fmt.Sprintf("ignored benchmark record for obsolete request_id %q (active %q)", probe.RequestID, report.RequestID),
					Line:       line.number,
					RecordType: probe.Type,
					RequestID:  probe.RequestID,
					RunID:      probe.RunID,
				})
				return nil
			}
		}
		if probe.RunID != "" {
			if _, obsolete := supersededRuns[probe.RunID]; obsolete {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    fmt.Sprintf("ignored benchmark record for superseded run_id %q", probe.RunID),
					Line:       line.number,
					RecordType: probe.Type,
					RequestID:  probe.RequestID,
					RunID:      probe.RunID,
				})
				return nil
			}
		}

		switch probe.Type {
		case StreamRecordStaleRetry:
			var retry StreamStaleRetry
			if err := decodeRecordObject(line, &retry); err != nil {
				return err
			}
			if retry.RunID != "" {
				supersededRuns[retry.RunID] = struct{}{}
			}
			if activeRunID != "" {
				supersededRuns[activeRunID] = struct{}{}
			}
			activeRunID = ""
			report.Events = nil
			report.StaleRetries = append(report.StaleRetries, retry)
			report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
				Code:       "stream.stale_retry",
				Message:    retry.Message,
				Line:       line.number,
				RecordType: retry.Type,
				RequestID:  retry.RequestID,
				RunID:      retry.RunID,
			})
			return nil

		case StreamRecordBenchmarkResults:
			var record StreamBenchmarkResults
			if err := decodeRecordObject(line, &record); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    "ignored duplicate benchmark_results record after completion",
					Line:       line.number,
					RecordType: record.Type,
					RequestID:  record.RequestID,
					RunID:      record.RunID,
				})
				return nil
			}
			if err := validateBenchmarkTerminalConsistency(record); err != nil {
				return &streamDiagnosticError{diagnostic: StreamDiagnostic{
					Code:       "stream.inconsistent_terminal",
					Message:    err.Error(),
					Line:       line.number,
					RecordType: record.Type,
					RequestID:  record.RequestID,
					RunID:      record.RunID,
				}}
			}
			recordCopy := record
			report.Results = &recordCopy
			report.Completed = true
			report.ExitCode = record.ExitCode
			report.Stale = record.Stale
			report.Empty = record.Empty
			if record.RunID != "" {
				report.RunID = record.RunID
			}
			if record.Generation > 0 {
				report.Generation = record.Generation
			}
			switch record.Status {
			case StreamStatusPass, StreamStatusEmpty:
				report.State = StreamStateSuccess
			case StreamStatusCanceled:
				report.State = StreamStateCanceled
			default:
				report.State = StreamStateError
			}
			return nil

		case StreamRecordBenchmarkComparison:
			var record StreamBenchmarkComparison
			if err := decodeRecordObject(line, &record); err != nil {
				return err
			}
			comparisonCopy := record.Comparison
			report.Comparison = &comparisonCopy
			return nil

		default:
			if !isBenchmarkEventType(probe.Type) {
				return &streamDiagnosticError{diagnostic: StreamDiagnostic{
					Code:       "stream.unknown_record",
					Message:    fmt.Sprintf("unsupported benchmark stream record type %q", probe.Type),
					Line:       line.number,
					RecordType: probe.Type,
					RequestID:  probe.RequestID,
					RunID:      probe.RunID,
				}}
			}
			var event model.BenchmarkEvent
			if err := decodeRecordObject(line, &event); err != nil {
				return err
			}
			if report.Completed {
				report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
					Code:       "stream.late_event",
					Message:    fmt.Sprintf("ignored benchmark event %q after benchmark_results", event.Type),
					Line:       line.number,
					RecordType: string(event.Type),
					RequestID:  event.RequestID,
					RunID:      event.RunID,
				})
				return nil
			}
			if event.RunID != "" {
				if activeRunID == "" {
					activeRunID = event.RunID
					report.RunID = event.RunID
				} else if event.RunID != activeRunID {
					report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
						Code:       "stream.late_event",
						Message:    fmt.Sprintf("ignored benchmark event for unexpected run_id %q (active %q)", event.RunID, activeRunID),
						Line:       line.number,
						RecordType: string(event.Type),
						RequestID:  event.RequestID,
						RunID:      event.RunID,
					})
					return nil
				}
			}
			if event.Generation > 0 {
				report.Generation = event.Generation
			}
			report.Events = append(report.Events, event)
			return nil
		}
	})

	if fatal != nil {
		report.Diagnostics = append(report.Diagnostics, *fatal)
		if fatal.Code == "stream.truncated_record" {
			report.State = StreamStateIncomplete
		} else {
			report.State = StreamStateError
		}
		report.Completed = false
		return report
	}
	if !report.Completed {
		report.State = StreamStateIncomplete
		report.Diagnostics = append(report.Diagnostics, StreamDiagnostic{
			Code:    "stream.missing_terminal",
			Message: "benchmark stream ended without an authoritative benchmark_results record",
		})
	}
	return report
}

func cloneSelectionReasons(reasons []StreamSelectionReason) []StreamSelectionReason {
	if len(reasons) == 0 {
		return nil
	}
	cloned := make([]StreamSelectionReason, len(reasons))
	for index, reason := range reasons {
		reason.Chain = slices.Clone(reason.Chain)
		cloned[index] = reason
	}
	return cloned
}
