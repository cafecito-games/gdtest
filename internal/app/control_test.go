package app

import (
	"bytes"
	"context"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/cafecito-games/gdtest/internal/reporter"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestValidateRequestIDRejectsUnsafeValues(t *testing.T) {
	t.Parallel()

	assert.NoError(t, validateRequestID(""))
	assert.NoError(t, validateRequestID("editor-req_123:cycle.4"))
	assert.Error(t, validateRequestID("has space"))
	assert.Error(t, validateRequestID("has\nnewline"))
	assert.Error(t, validateRequestID("dir/path"))
	assert.Error(t, validateRequestID(`dir\path`))
	assert.Error(t, validateRequestID(strings.Repeat("a", maxRequestIDBytes+1)))
}

func TestControlStdinCancelsOnMatchingJSONCommandOrEOFAndIgnoresMalformedOrMismatched(t *testing.T) {
	t.Run("mismatched and malformed lines do not cancel; matching cancel cancels", func(t *testing.T) {
		reader, writer := io.Pipe()
		defer func() { _ = writer.Close() }()

		var stderr bytes.Buffer
		ctx, _, stop := withControlStdin(context.Background(), true, "req-active", IO{In: reader, Err: &stderr})
		defer stop()

		_, err := io.WriteString(writer, "not-valid-json\n")
		require.NoError(t, err)
		_, err = io.WriteString(writer, `{"type":"unknown"}`+"\n")
		require.NoError(t, err)
		_, err = io.WriteString(writer, `{"type":"cancel","request_id":"req-other"}`+"\n")
		require.NoError(t, err)

		// Send matching cancel command.
		_, err = io.WriteString(writer, `{"type":"cancel","request_id":"req-active"}`+"\n")
		require.NoError(t, err)

		select {
		case <-ctx.Done():
		case <-time.After(2 * time.Second):
			t.Fatal("expected control-stdin cancel command to cancel context")
		}
		stop()
		assert.Contains(t, stderr.String(), "ignoring malformed control message")
		assert.Contains(t, stderr.String(), "ignoring unsupported control command")
		assert.Contains(t, stderr.String(), "ignoring cancel for request_id")
	})

	t.Run("EOF cancels derived context", func(t *testing.T) {
		reader, writer := io.Pipe()
		var stderr bytes.Buffer
		ctx, _, stop := withControlStdin(context.Background(), true, "req-eof", IO{In: reader, Err: &stderr})
		defer stop()

		require.NoError(t, writer.Close())
		select {
		case <-ctx.Done():
		case <-time.After(2 * time.Second):
			t.Fatal("expected stdin EOF to cancel context")
		}
	})

	t.Run("oversized line is rejected safely without panicking or canceling", func(t *testing.T) {
		oversized := strings.Repeat("x", maxControlMessageBytes+64) + "\n"
		var syncStderr bytes.Buffer
		safeErr := &synchronizedErrWriter{writer: &syncStderr}
		done := make(chan struct{})
		canceled := false
		readControlLoop(strings.NewReader(oversized), "req-big", func() { canceled = true }, done, safeErr)
		assert.False(t, canceled)
		assert.Contains(t, syncStderr.String(), "control message exceeds 65536 bytes")
	})

	t.Run("command finishes immediately even while stdin pipe remains open", func(t *testing.T) {
		testhome.Isolate(t)
		root := newTestProject(t)
		reader, writer := io.Pipe()
		defer func() { _ = writer.Close() }()

		var stdout bytes.Buffer
		var stderr bytes.Buffer
		done := make(chan int, 1)
		go func() {
			done <- Run(context.Background(), []string{
				"run", "--project", root, "--allow-empty", "--no-daemon", "--json",
				"--control-stdin", "--request-id", "req-open-stdin",
			}, IO{In: reader, Out: &stdout, Err: &stderr})
		}()

		select {
		case exitCode := <-done:
			require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
		case <-time.After(3 * time.Second):
			t.Fatal("gdtest run blocked waiting for open --control-stdin pipe")
		}
		report := reporter.ConsumeRunStream(bytes.NewReader(stdout.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-open-stdin",
		})
		assert.Equal(t, reporter.StreamStateSuccess, report.State)
		assert.True(t, report.Empty)
	})
}

func TestJSONLRunEarlyErrorsEmitTerminalCompletionAndPreserveReportFile(t *testing.T) {
	t.Run("invalid project configuration emits terminal error summary on json stdout", func(t *testing.T) {
		testhome.Isolate(t)
		root := newTestProject(t)
		require.NoError(t, os.WriteFile(filepath.Join(root, "gdtest.json"), []byte(`{"unknown": true}`), 0o600))
		var stdout bytes.Buffer
		var stderr bytes.Buffer

		exitCode := Run(context.Background(), []string{
			"run", "--project", root, "--no-daemon", "--json", "--request-id", "req-bad-config",
		}, IO{Out: &stdout, Err: &stderr})

		require.Equal(t, ExitError, exitCode)
		assert.NotContains(t, stdout.String(), root, "stdout stream error must stay path-neutral")
		report := reporter.ConsumeRunStream(bytes.NewReader(stdout.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-bad-config",
		})
		assert.Equal(t, reporter.StreamStateError, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, ExitError, report.ExitCode)
		require.NotNil(t, report.Summary)
		require.NotNil(t, report.Summary.Error)
		assert.Equal(t, "config.invalid", report.Summary.Error.Code)
	})

	t.Run("watch json emits watch_cycle boundaries and watch_finished on cancellation", func(t *testing.T) {
		testhome.Isolate(t)
		root := newTestProject(t)
		reader, writer := io.Pipe()
		defer func() { _ = writer.Close() }()

		var stdout bytes.Buffer
		stderr := &cancelingBuffer{
			cancel: func() {
				_, _ = io.WriteString(writer, `{"type":"cancel","request_id":"req-watch-ctl"}`+"\n")
			},
		}
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()

		exitCode := Run(ctx, []string{
			"watch", "--project", root, "--allow-empty", "--no-daemon", "--json",
			"--control-stdin", "--request-id", "req-watch-ctl",
		}, IO{In: reader, Out: &stdout, Err: stderr})

		require.Equal(t, ExitCanceled, exitCode, "stdout=%q stderr=%q", stdout.String(), stderr.String())
		report := reporter.ConsumeWatchStream(bytes.NewReader(stdout.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-watch-ctl",
		})
		assert.Equal(t, reporter.StreamStateCanceled, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, ExitCanceled, report.ExitCode)
		require.Len(t, report.Cycles, 1)
		assert.True(t, report.Cycles[0].Completed)
		assert.Equal(t, reporter.StreamStatusEmpty, report.Cycles[0].Status)
		require.NotNil(t, report.Finished)
		assert.Equal(t, 1, report.Finished.Cycles)
	})

	t.Run("bench json emits terminal completion on empty and error without mutating baseline", func(t *testing.T) {
		testhome.Isolate(t)
		root := newTestProject(t)
		var stdout bytes.Buffer
		var stderr bytes.Buffer

		exitCode := Run(context.Background(), []string{
			"bench", "--project", root, "--allow-empty", "--no-daemon", "--json", "--request-id", "req-bench-empty",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitOK, exitCode, stderr.String())
		emptyReport := reporter.ConsumeBenchmarkStream(bytes.NewReader(stdout.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-bench-empty",
		})
		assert.Equal(t, reporter.StreamStateSuccess, emptyReport.State)
		assert.True(t, emptyReport.Empty)

		stdout.Reset()
		stderr.Reset()
		baseline := filepath.Join(root, "baseline.json")
		require.NoError(t, os.WriteFile(baseline, []byte("keep-baseline"), 0o600))
		exitCode = Run(context.Background(), []string{
			"bench", "--project", root, "--no-daemon", "--json", "--request-id", "req-bench-err", "--write-baseline", baseline,
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitError, exitCode)
		errorReport := reporter.ConsumeBenchmarkStream(bytes.NewReader(stdout.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-bench-err",
		})
		assert.Equal(t, reporter.StreamStateError, errorReport.State)
		assert.True(t, errorReport.Completed)
		assert.Equal(t, ExitError, errorReport.ExitCode)
		preserved, err := os.ReadFile(baseline)
		require.NoError(t, err)
		assert.Equal(t, "keep-baseline", string(preserved))
	})

	t.Run("list control-stdin cancels cleanly when request context is canceled", func(t *testing.T) {
		testhome.Isolate(t)
		root := newTestProject(t)
		var stdout bytes.Buffer
		var stderr bytes.Buffer

		// Use an already-closed pipe and verify control-stdin transitions to canceled.
		reader, writer := io.Pipe()
		require.NoError(t, writer.Close())
		controlCtx, _, stop := withControlStdin(context.Background(), true, "req-list-cancel", IO{
			In:  reader,
			Err: &stderr,
		})
		defer stop()
		select {
		case <-controlCtx.Done():
		case <-time.After(2 * time.Second):
			t.Fatal("expected closed control-stdin pipe to cancel context")
		}
		exitCode := Run(controlCtx, []string{
			"list", "--project", root, "--no-daemon", "--json", "--request-id", "req-list-cancel",
		}, IO{Out: &stdout, Err: &stderr})
		assert.Equal(t, ExitCanceled, exitCode)
		assert.Empty(t, stdout.String())
	})
}
