package app

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"time"

	"github.com/cafecito-games/gdtest/internal/executor"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/reporter"
	"github.com/cafecito-games/gdtest/internal/results"
)

type streamCorrelation struct {
	requestID  string
	runID      string
	generation uint64
	cycle      int
}

type reportConfig struct {
	stdoutFormat string
	fileFormat   string
	filePath     string
	verbose      bool
}

func resolveReportConfig(options runOptions) (reportConfig, error) {
	if options.json && options.reportFormat != "" {
		return reportConfig{}, errors.New("--json and --report-format are mutually exclusive")
	}
	requestedFormat := options.reportFormat
	if options.json {
		requestedFormat = reporter.FormatJSONL
	}
	if requestedFormat != "" {
		if err := reporter.ValidateFormat(requestedFormat); err != nil {
			return reportConfig{}, err
		}
	}
	if options.reportFile != "" {
		if requestedFormat == "" {
			return reportConfig{}, errors.New("--report-file requires --report-format")
		}
		if info, err := os.Stat(options.reportFile); err == nil && info.IsDir() {
			return reportConfig{}, fmt.Errorf("report file %q is a directory", options.reportFile)
		}
		return reportConfig{
			stdoutFormat: reporter.FormatTerminal,
			fileFormat:   requestedFormat,
			filePath:     options.reportFile,
			verbose:      options.verbose,
		}, nil
	}
	stdoutFormat := requestedFormat
	if stdoutFormat == "" {
		stdoutFormat = reporter.FormatTerminal
	}
	return reportConfig{
		stdoutFormat: stdoutFormat,
		verbose:      options.verbose,
	}, nil
}

func (c reportConfig) isStdoutJSONL() bool {
	return c.stdoutFormat == reporter.FormatJSONL
}

func (c reportConfig) writeEmptySelection(out io.Writer, message string, correlation streamCorrelation) error {
	if err := renderEmptySelection(out, c.stdoutFormat, message, correlation); err != nil {
		return err
	}
	if c.filePath == "" {
		return nil
	}
	var buffer bytes.Buffer
	if err := renderEmptySelection(&buffer, c.fileFormat, message, correlation); err != nil {
		return err
	}
	return writeReportFileAtomic(c.filePath, buffer.Bytes())
}

func renderEmptySelection(writer io.Writer, format string, message string, correlation streamCorrelation) error {
	switch format {
	case reporter.FormatJSONL:
		return reporter.NewJSONL(writer).Complete(
			reporter.BuildEmptyStreamSummary(message, correlation.requestID, correlation.generation, correlation.cycle),
		)
	case reporter.FormatJUnit:
		return reporter.NewJUnit(writer).Summary(results.Summary{})
	default:
		_, err := fmt.Fprintln(writer, message)
		return err
	}
}

func (c reportConfig) writeManifestErrors(out io.Writer, findings *manifestErrors, correlation streamCorrelation) error {
	generation := correlation.generation
	if findings.generation > 0 {
		generation = findings.generation
	}
	events := make([]model.Event, 0, len(findings.errors))
	for _, finding := range findings.errors {
		events = append(events, model.Event{
			ProtocolVersion: model.ProtocolVersion,
			Type:            model.EventWorkerError,
			RequestID:       correlation.requestID,
			Generation:      generation,
			Name:            finding.Code,
			Message:         finding.Message,
			Location:        finding.Location,
		})
	}
	summary := results.Summary{
		Cases:          []results.CaseResult{},
		Infrastructure: events,
		Errored:        len(events),
	}
	streamError := &reporter.StreamError{
		Code:    "worker.discovery",
		Message: "discovery failed",
	}
	if len(findings.errors) > 0 {
		if findings.errors[0].Code != "" {
			streamError.Code = findings.errors[0].Code
		}
		if findings.errors[0].Message != "" {
			streamError.Message = findings.errors[0].Message
		}
	}
	completedCorrelation := correlation
	completedCorrelation.generation = generation
	if err := renderManifestErrors(out, c.stdoutFormat, findings, events, summary, completedCorrelation, streamError); err != nil {
		return err
	}
	if c.filePath == "" {
		return nil
	}
	var buffer bytes.Buffer
	if err := renderManifestErrors(&buffer, c.fileFormat, findings, events, summary, completedCorrelation, streamError); err != nil {
		return err
	}
	return writeReportFileAtomic(c.filePath, buffer.Bytes())
}

func renderManifestErrors(
	writer io.Writer,
	format string,
	findings *manifestErrors,
	events []model.Event,
	summary results.Summary,
	correlation streamCorrelation,
	streamError *reporter.StreamError,
) error {
	switch format {
	case reporter.FormatJSONL:
		machine := reporter.NewJSONL(writer)
		for _, event := range events {
			if err := machine.Emit(event); err != nil {
				return err
			}
		}
		return machine.Complete(reporter.BuildStreamSummary(
			summary, ExitError, correlation.requestID, correlation.runID, correlation.generation, correlation.cycle, streamError,
		))
	case reporter.FormatJUnit:
		return reporter.NewJUnit(writer).Summary(summary)
	default:
		return findings.writeTo(writer)
	}
}

func (c reportConfig) writeStreamError(
	out io.Writer,
	code string,
	message string,
	stale bool,
	correlation streamCorrelation,
) error {
	if !c.isStdoutJSONL() {
		return nil
	}
	summary := results.Summary{
		Cases:   []results.CaseResult{},
		Errored: 1,
		Stale:   stale,
	}
	return reporter.NewJSONL(out).Complete(reporter.BuildStreamSummary(
		summary,
		ExitError,
		correlation.requestID,
		correlation.runID,
		correlation.generation,
		correlation.cycle,
		&reporter.StreamError{Code: code, Message: message},
	))
}

func (c reportConfig) writeStreamCanceled(
	out io.Writer,
	summary results.Summary,
	correlation streamCorrelation,
) error {
	if !c.isStdoutJSONL() {
		return nil
	}
	if summary.Cases == nil {
		summary.Cases = []results.CaseResult{}
	}
	if summary.Canceled == 0 {
		summary.Canceled = 1
	}
	return reporter.NewJSONL(out).Complete(reporter.BuildStreamSummary(
		summary,
		ExitCanceled,
		correlation.requestID,
		correlation.runID,
		correlation.generation,
		correlation.cycle,
		nil,
	))
}

func (c reportConfig) writeStaleRetry(
	out io.Writer,
	attempt int,
	maxRetries int,
	message string,
	correlation streamCorrelation,
) error {
	if !c.isStdoutJSONL() {
		return nil
	}
	return reporter.NewJSONL(out).EmitRecord(reporter.StreamStaleRetry{
		Type:            reporter.StreamRecordStaleRetry,
		ProtocolVersion: model.ProtocolVersion,
		RequestID:       correlation.requestID,
		RunID:           correlation.runID,
		Generation:      correlation.generation,
		Cycle:           correlation.cycle,
		Attempt:         attempt,
		MaxRetries:      maxRetries,
		Message:         message,
	})
}

func (c reportConfig) writeWatchRecord(out io.Writer, record any) error {
	if !c.isStdoutJSONL() {
		return nil
	}
	return reporter.NewJSONL(out).EmitRecord(record)
}

type summaryReporter interface {
	executor.EventSink
	Summary(results.Summary) error
}

type reportSession struct {
	config         reportConfig
	correlation    streamCorrelation
	stdoutReporter summaryReporter
	fileBuffer     bytes.Buffer
	fileReporter   summaryReporter
}

func (c reportConfig) newSession(out io.Writer) *reportSession {
	return c.newSessionWithCorrelation(out, streamCorrelation{})
}

func (c reportConfig) newSessionWithCorrelation(out io.Writer, correlation streamCorrelation) *reportSession {
	session := &reportSession{
		config:         c,
		correlation:    correlation,
		stdoutReporter: buildReporter(out, c.stdoutFormat, c.verbose),
	}
	if c.filePath != "" {
		session.fileReporter = buildReporter(&session.fileBuffer, c.fileFormat, c.verbose)
	}
	return session
}

func buildReporter(writer io.Writer, format string, verbose bool) summaryReporter {
	switch format {
	case reporter.FormatJSONL:
		return reporter.NewJSONL(writer)
	case reporter.FormatJUnit:
		return reporter.NewJUnit(writer)
	default:
		return reporter.NewTerminalWithOptions(writer, verbose)
	}
}

func (s *reportSession) Emit(event model.Event) error {
	if s.correlation.requestID != "" && event.RequestID == "" {
		event.RequestID = s.correlation.requestID
	}
	if err := s.stdoutReporter.Emit(event); err != nil {
		return err
	}
	if s.fileReporter != nil {
		return s.fileReporter.Emit(event)
	}
	return nil
}

func (s *reportSession) Summary(summary results.Summary) error {
	if err := s.stdoutReporter.Summary(summary); err != nil {
		return err
	}
	if s.fileReporter != nil {
		return s.fileReporter.Summary(summary)
	}
	return nil
}

func (s *reportSession) CompleteSummary(
	summary results.Summary,
	exitCode int,
	streamError *reporter.StreamError,
) error {
	completed := reporter.BuildStreamSummary(
		summary,
		exitCode,
		s.correlation.requestID,
		s.correlation.runID,
		s.correlation.generation,
		s.correlation.cycle,
		streamError,
	)
	if machine, ok := s.stdoutReporter.(*reporter.JSONL); ok {
		if err := machine.Complete(completed); err != nil {
			return err
		}
	} else if err := s.stdoutReporter.Summary(summary); err != nil {
		return err
	}
	if s.fileReporter != nil {
		if machine, ok := s.fileReporter.(*reporter.JSONL); ok {
			return machine.Complete(completed)
		}
		return s.fileReporter.Summary(summary)
	}
	return nil
}

func (s *reportSession) CompleteTimingsAndPublish(streams IO, timings map[string]time.Duration) error {
	if s.config.stdoutFormat == reporter.FormatJSONL {
		if err := writeTimingsWithCorrelation(streams, timings, true, s.correlation); err != nil {
			return fmt.Errorf("timings: %w", err)
		}
	} else if s.config.verbose {
		if err := writeTimingsWithCorrelation(streams, timings, false, s.correlation); err != nil {
			return fmt.Errorf("timings: %w", err)
		}
	}
	if s.config.filePath == "" {
		return nil
	}
	if s.config.fileFormat == reporter.FormatJSONL {
		if err := writeTimingsWithCorrelation(IO{Out: &s.fileBuffer}, timings, true, s.correlation); err != nil {
			return fmt.Errorf("timings: %w", err)
		}
	}
	return writeReportFileAtomic(s.config.filePath, s.fileBuffer.Bytes())
}

func writeTimings(streams IO, timings map[string]time.Duration, machine bool) error {
	return writeTimingsWithCorrelation(streams, timings, machine, streamCorrelation{})
}

func writeTimingsWithCorrelation(
	streams IO,
	timings map[string]time.Duration,
	machine bool,
	correlation streamCorrelation,
) error {
	if machine {
		return encodeJSONTimingsWithCorrelation(streams.Out, timings, correlation)
	}
	return writeHumanTimings(streams.Err, timings)
}

func sortedTimingNames(timings map[string]time.Duration) []string {
	names := make([]string, 0, len(timings))
	for name := range timings {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

func encodeJSONTimingsWithCorrelation(
	writer io.Writer,
	timings map[string]time.Duration,
	correlation streamCorrelation,
) error {
	names := sortedTimingNames(timings)
	values := make(map[string]int64, len(timings))
	for _, name := range names {
		values[name] = timings[name].Nanoseconds()
	}
	encoder := json.NewEncoder(writer)
	encoder.SetEscapeHTML(false)
	return encoder.Encode(reporter.StreamTimings{
		Type:      reporter.StreamRecordTimings,
		RequestID: correlation.requestID,
		RunID:     correlation.runID,
		Cycle:     correlation.cycle,
		TimingsNS: values,
	})
}

func writeHumanTimings(writer io.Writer, timings map[string]time.Duration) error {
	for _, name := range sortedTimingNames(timings) {
		if _, err := fmt.Fprintf(writer, "gdtest: timing %s=%s\n", name, timings[name]); err != nil {
			return err
		}
	}
	return nil
}

func writeReportFileAtomic(filename string, content []byte) error {
	directory := filepath.Dir(filename)
	if err := os.MkdirAll(directory, 0o755); err != nil {
		return fmt.Errorf("create report directory: %w", err)
	}
	temporary, err := os.CreateTemp(directory, ".gdtest-report-*")
	if err != nil {
		return fmt.Errorf("create temporary report file: %w", err)
	}
	temporaryName := temporary.Name()
	defer func() { _ = os.Remove(temporaryName) }()
	if err := temporary.Chmod(0o644); err != nil {
		_ = temporary.Close()
		return fmt.Errorf("set report file permissions: %w", err)
	}
	if _, err := temporary.Write(content); err != nil {
		_ = temporary.Close()
		return fmt.Errorf("write report file: %w", err)
	}
	if err := temporary.Sync(); err != nil {
		_ = temporary.Close()
		return fmt.Errorf("sync report file: %w", err)
	}
	if err := temporary.Close(); err != nil {
		return fmt.Errorf("close report file: %w", err)
	}
	if err := os.Rename(temporaryName, filename); err != nil {
		return fmt.Errorf("publish report file: %w", err)
	}
	return nil
}
