package integration_test

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/cafecito-games/gdtest/internal/reporter"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func buildGDTestSubprocessBinary(t *testing.T) string {
	t.Helper()
	_, filename, _, ok := runtime.Caller(0)
	require.True(t, ok)
	repoRoot := filepath.Clean(filepath.Join(filepath.Dir(filename), "..", ".."))
	binaryName := "gdtest"
	if runtime.GOOS == "windows" {
		binaryName += ".exe"
	}
	binaryPath := filepath.Join(t.TempDir(), binaryName)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	command := exec.CommandContext(ctx, "go", "build", "-o", binaryPath, "./cmd/gdtest")
	command.Dir = repoRoot
	if len(originalEnvironment) > 0 {
		command.Env = originalEnvironment
	}
	output, err := command.CombinedOutput()
	require.NoErrorf(t, err, "build gdtest binary:\n%s", output)
	return binaryPath
}

func setupStreamTestProject(t *testing.T, name string, files map[string]string) string {
	t.Helper()
	root := t.TempDir()
	timeoutWrite(t, filepath.Join(root, "project.godot"),
		"config_version=5\n\n[application]\nconfig/name=\""+name+"\"\n",
	)
	timeoutWrite(t, filepath.Join(root, "gdtest.json"),
		"{\"godot\":\"godot\",\"case_timeout\":\"30s\"}\n",
	)
	require.NoError(t, gdtest.InstallRuntime(root))
	for relative, content := range files {
		timeoutWrite(t, filepath.Join(root, filepath.FromSlash(relative)), content)
	}
	bootstrapCtx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	bootstrap := exec.CommandContext(
		bootstrapCtx, "godot", "--headless", "--editor", "--path", root, "--quit-after", "2",
	)
	bootstrapOutput, err := bootstrap.CombinedOutput()
	require.NoErrorf(t, err, "bootstrap %s:\n%s", name, bootstrapOutput)
	return root
}

func stopIsolatedDaemon(binaryPath string, env []string) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	command := exec.CommandContext(ctx, binaryPath, "daemon", "stop")
	command.Env = env
	_ = command.Run()
}

func queryDaemonPID(t *testing.T, binaryPath string, env []string) int {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	command := exec.CommandContext(ctx, binaryPath, "daemon", "status")
	command.Env = env
	output, err := command.CombinedOutput()
	require.NoErrorf(t, err, "daemon status:\n%s", output)
	var status struct {
		PID int `json:"pid"`
	}
	require.NoError(t, json.Unmarshal(output, &status), "status=%q", string(output))
	require.Positive(t, status.PID)
	return status.PID
}

func exitCodeFromWait(t *testing.T, err error) int {
	t.Helper()
	if err == nil {
		return 0
	}
	var exitErr *exec.ExitError
	require.ErrorAs(t, err, &exitErr, "unexpected wait error: %v", err)
	return exitErr.ExitCode()
}

type lockedBuffer struct {
	mutex  sync.Mutex
	buffer bytes.Buffer
}

func (b *lockedBuffer) Write(data []byte) (int, error) {
	b.mutex.Lock()
	defer b.mutex.Unlock()
	return b.buffer.Write(data)
}

func (b *lockedBuffer) String() string {
	b.mutex.Lock()
	defer b.mutex.Unlock()
	return b.buffer.String()
}

func TestStreamLiveIncrementalDeliveryBeforeUnblockingCase(t *testing.T) {
	requireGodot(t, "live incremental stream test")

	binaryPath := buildGDTestSubprocessBinary(t)
	env := testhome.Environment(t)
	t.Cleanup(func() { stopIsolatedDaemon(binaryPath, env) })

	root := setupStreamTestProject(t, "live-stream-fixture", map[string]string{
		"tests/live.test.gd": `extends GDTest

func test_first_emits_immediately() -> void:
	expect_true(true)

func test_second_waits_for_sentinel() -> void:
	var sentinel_path := ProjectSettings.globalize_path("res://sentinel.txt")
	var wait_error := await until(func() -> bool:
		return FileAccess.file_exists(sentinel_path)
	, 25.0, 0.02)
	expect_equal(wait_error, OK)
	expect_true(FileAccess.file_exists(sentinel_path))
`,
	})
	sentinelPath := filepath.Join(root, "sentinel.txt")

	for _, mode := range []struct {
		name      string
		extraArgs []string
	}{
		{name: "foreground", extraArgs: []string{"--no-daemon"}},
		{name: "daemon", extraArgs: nil},
	} {
		t.Run(mode.name, func(t *testing.T) {
			_ = os.Remove(sentinelPath)
			requestID := "live-stream-" + mode.name
			arguments := []string{
				"run", "--json", "--control-stdin", "--request-id", requestID, "--project", root,
			}
			arguments = append(arguments, mode.extraArgs...)
			arguments = append(arguments, "tests/live.test.gd")

			ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
			defer cancel()
			command := exec.CommandContext(ctx, binaryPath, arguments...)
			command.Env = env
			stdin, err := command.StdinPipe()
			require.NoError(t, err)
			defer func() { _ = stdin.Close() }()
			stdout, err := command.StdoutPipe()
			require.NoError(t, err)
			var stderr bytes.Buffer
			command.Stderr = &stderr

			require.NoError(t, command.Start())

			var fullStdout bytes.Buffer
			scanner := bufio.NewScanner(stdout)
			scanner.Buffer(make([]byte, 0, 64*1024), 4<<20)

			sawFirstFinished := false
			sawSecondStarted := false
			releasedSentinel := false

			for scanner.Scan() {
				line := scanner.Text()
				fullStdout.WriteString(line)
				fullStdout.WriteByte('\n')

				var record struct {
					Type      string `json:"type"`
					RequestID string `json:"request_id"`
					TestID    string `json:"test_id"`
					Status    string `json:"status"`
				}
				require.NoError(t, json.Unmarshal([]byte(line), &record), "line=%q", line)
				assert.Equal(t, requestID, record.RequestID)

				if record.Type == "case_finished" && record.TestID == "tests/live.test.gd::test_first_emits_immediately" {
					assert.Equal(t, "pass", record.Status)
					sawFirstFinished = true
				}
				if record.Type == "case_started" && record.TestID == "tests/live.test.gd::test_second_waits_for_sentinel" {
					sawSecondStarted = true
				}
				if sawFirstFinished && sawSecondStarted && !releasedSentinel {
					_, statErr := os.Stat(sentinelPath)
					require.True(t, errors.Is(statErr, os.ErrNotExist), "sentinel must not exist before incremental events arrive")
					require.NoError(t, os.WriteFile(sentinelPath, []byte("release\n"), 0o600))
					releasedSentinel = true
				}
			}
			require.NoError(t, scanner.Err())
			waitErr := command.Wait()
			require.Equal(t, app.ExitOK, exitCodeFromWait(t, waitErr), "stdout=%s\nstderr=%s", fullStdout.String(), stderr.String())
			require.True(t, releasedSentinel, "must receive incremental events before releasing blocked case")

			report := reporter.ConsumeRunStream(bytes.NewReader(fullStdout.Bytes()), reporter.StreamConsumerOptions{
				ExpectedRequestID: requestID,
			})
			assert.Equal(t, reporter.StreamStateSuccess, report.State, "diagnostics=%+v", report.Diagnostics)
			assert.True(t, report.Completed)
			assert.Equal(t, app.ExitOK, report.ExitCode)
			require.NotNil(t, report.Summary)
			assert.Equal(t, 2, report.Summary.Summary.Passed)
			assert.Empty(t, report.Diagnostics)
		})
	}
}

func TestControlStdinRequestScopedCancellationLeavesConcurrentClientAndDaemonHealthy(t *testing.T) {
	requireGodot(t, "request-scoped cancellation integration test")

	binaryPath := buildGDTestSubprocessBinary(t)
	env := testhome.Environment(t)
	t.Cleanup(func() { stopIsolatedDaemon(binaryPath, env) })

	projectA := setupStreamTestProject(t, "cancel-project-a", map[string]string{
		"tests/blocked.test.gd": `extends GDTest

func test_never_unblocked() -> void:
	var sentinel_path := ProjectSettings.globalize_path("res://never_created.txt")
	await until(func() -> bool:
		return FileAccess.file_exists(sentinel_path)
	, 25.0, 0.05)
	expect_true(true)
`,
		"tests/fast.test.gd": `extends GDTest

func test_fast_pass() -> void:
	expect_equal(2 + 2, 4)
`,
		"benchmarks/slow.bench.gd": `extends GDTestBenchmark

func benchmark_busy_work() -> void:
	var total := 0
	for index in range(25000):
		total += index
`,
	})
	projectB := setupStreamTestProject(t, "cancel-project-b", map[string]string{
		"tests/concurrent.test.gd": `extends GDTest

func test_concurrent_client_passes() -> void:
	var sentinel_path := ProjectSettings.globalize_path("res://concurrent_sentinel.txt")
	var wait_error := await until(func() -> bool:
		return FileAccess.file_exists(sentinel_path)
	, 25.0, 0.02)
	expect_equal(wait_error, OK)
	expect_true(FileAccess.file_exists(sentinel_path))
`,
	})
	sentinelBPath := filepath.Join(projectB, "concurrent_sentinel.txt")

	// Warm the shared daemon and record its PID.
	warmCtx, warmCancel := context.WithTimeout(context.Background(), 45*time.Second)
	warmCommand := exec.CommandContext(warmCtx, binaryPath, "warm", "--project", projectA)
	warmCommand.Env = env
	warmOutput, err := warmCommand.CombinedOutput()
	warmCancel()
	require.NoErrorf(t, err, "warm daemon:\n%s", warmOutput)
	daemonPID := queryDaemonPID(t, binaryPath, env)

	assertFastFollowUpRunSucceeds := func(t *testing.T, requestID string) {
		t.Helper()
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		defer cancel()
		command := exec.CommandContext(ctx, binaryPath, "run", "--json", "--request-id", requestID, "--project", projectA, "tests/fast.test.gd")
		command.Env = env
		var stdout, stderr bytes.Buffer
		command.Stdout = &stdout
		command.Stderr = &stderr
		waitErr := command.Run()
		require.Equal(t, app.ExitOK, exitCodeFromWait(t, waitErr), "stdout=%s\nstderr=%s", stdout.String(), stderr.String())
		report := reporter.ConsumeRunStream(bytes.NewReader(stdout.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: requestID,
		})
		assert.Equal(t, reporter.StreamStateSuccess, report.State)
		assert.Equal(t, 1, report.Summary.Summary.Passed)
		assert.Equal(t, daemonPID, queryDaemonPID(t, binaryPath, env), "shared daemon must stay alive with the same PID")
	}

	t.Run("json cancel command cancels only target request while concurrent client succeeds", func(t *testing.T) {
		_ = os.Remove(sentinelBPath)
		t.Cleanup(func() { _ = os.Remove(sentinelBPath) })

		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()

		type processResult struct {
			scanErr error
			waitErr error
		}

		clientA := exec.CommandContext(
			ctx, binaryPath, "run", "--json", "--control-stdin", "--request-id", "req-cancel-a",
			"--project", projectA, "tests/blocked.test.gd",
		)
		clientA.Env = env
		stdinA, err := clientA.StdinPipe()
		require.NoError(t, err)
		defer func() { _ = stdinA.Close() }()
		stdoutA, err := clientA.StdoutPipe()
		require.NoError(t, err)
		var stderrA lockedBuffer
		clientA.Stderr = &stderrA

		clientB := exec.CommandContext(
			ctx, binaryPath, "run", "--json", "--control-stdin", "--request-id", "req-concurrent-b",
			"--project", projectB, "tests/concurrent.test.gd",
		)
		clientB.Env = env
		stdinB, err := clientB.StdinPipe()
		require.NoError(t, err)
		defer func() { _ = stdinB.Close() }()
		stdoutB, err := clientB.StdoutPipe()
		require.NoError(t, err)
		var stderrB lockedBuffer
		clientB.Stderr = &stderrB

		require.NoError(t, clientA.Start())
		require.NoError(t, clientB.Start())

		var capturedA bytes.Buffer
		scannerA := bufio.NewScanner(stdoutA)
		scannerA.Buffer(make([]byte, 0, 64*1024), 4<<20)
		startedA := make(chan struct{})
		doneA := make(chan processResult, 1)
		go func() {
			announced := false
			for scannerA.Scan() {
				line := scannerA.Text()
				capturedA.WriteString(line)
				capturedA.WriteByte('\n')
				if !announced && strings.Contains(line, `"type":"case_started"`) {
					announced = true
					close(startedA)
				}
			}
			scanErr := scannerA.Err()
			waitErr := clientA.Wait()
			doneA <- processResult{scanErr: scanErr, waitErr: waitErr}
		}()

		var capturedB bytes.Buffer
		scannerB := bufio.NewScanner(stdoutB)
		scannerB.Buffer(make([]byte, 0, 64*1024), 4<<20)
		startedB := make(chan struct{})
		doneB := make(chan processResult, 1)
		go func() {
			announced := false
			for scannerB.Scan() {
				line := scannerB.Text()
				capturedB.WriteString(line)
				capturedB.WriteByte('\n')
				if !announced && strings.Contains(line, `"type":"case_started"`) {
					announced = true
					close(startedB)
				}
			}
			scanErr := scannerB.Err()
			waitErr := clientB.Wait()
			doneB <- processResult{scanErr: scanErr, waitErr: waitErr}
		}()

		// Wait causally until BOTH Client A and Client B are actively executing on the shared daemon.
		select {
		case <-startedA:
		case resultA := <-doneA:
			t.Fatalf("client A exited before case_started (scanErr=%v waitErr=%v)\nstdout=%s\nstderr=%s",
				resultA.scanErr, resultA.waitErr, capturedA.String(), stderrA.String())
		case <-ctx.Done():
			t.Fatalf("timed out waiting for Client A case_started; stderr=%s", stderrA.String())
		}
		select {
		case <-startedB:
		case resultB := <-doneB:
			t.Fatalf("client B exited before case_started (scanErr=%v waitErr=%v)\nstdout=%s\nstderr=%s",
				resultB.scanErr, resultB.waitErr, capturedB.String(), stderrB.String())
		case <-ctx.Done():
			t.Fatalf("timed out waiting for Client B case_started; stderr=%s", stderrB.String())
		}

		// Send a malformed line and a mismatched request_id cancel before the matching cancel to Client A.
		_, err = io.WriteString(stdinA, "{malformed\n")
		require.NoError(t, err)
		_, err = io.WriteString(stdinA, `{"type":"cancel","request_id":"req-wrong"}`+"\n")
		require.NoError(t, err)
		_, err = io.WriteString(stdinA, `{"type":"cancel","request_id":"req-cancel-a"}`+"\n")
		require.NoError(t, err)

		var resultA processResult
		select {
		case resultA = <-doneA:
		case <-ctx.Done():
			t.Fatalf("timed out waiting for Client A cancellation; stderr=%s", stderrA.String())
		}
		require.NoError(t, resultA.scanErr)
		require.Equal(t, app.ExitCanceled, exitCodeFromWait(t, resultA.waitErr), "stdout=%s\nstderr=%s", capturedA.String(), stderrA.String())

		reportA := reporter.ConsumeRunStream(bytes.NewReader(capturedA.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-cancel-a",
		})
		assert.Equal(t, reporter.StreamStateCanceled, reportA.State, "diagnostics=%+v", reportA.Diagnostics)
		assert.True(t, reportA.Completed)
		assert.Equal(t, app.ExitCanceled, reportA.ExitCode)

		// Verify Client B is still in flight after Client A has already exited 130, then release its sentinel.
		select {
		case resultB := <-doneB:
			t.Fatalf("client B exited prematurely when Client A was canceled (scanErr=%v waitErr=%v)\nstdout=%s\nstderr=%s",
				resultB.scanErr, resultB.waitErr, capturedB.String(), stderrB.String())
		default:
		}
		_, statErr := os.Stat(sentinelBPath)
		require.True(t, errors.Is(statErr, os.ErrNotExist), "client B sentinel must not exist before release")
		require.NoError(t, os.WriteFile(sentinelBPath, []byte("release\n"), 0o600))

		var resultB processResult
		select {
		case resultB = <-doneB:
		case <-ctx.Done():
			t.Fatalf("timed out waiting for Client B completion; stderr=%s", stderrB.String())
		}
		require.NoError(t, resultB.scanErr)
		require.Equal(t, app.ExitOK, exitCodeFromWait(t, resultB.waitErr), "client B stdout=%s\nstderr=%s", capturedB.String(), stderrB.String())

		reportB := reporter.ConsumeRunStream(bytes.NewReader(capturedB.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-concurrent-b",
		})
		assert.Equal(t, reporter.StreamStateSuccess, reportB.State, "diagnostics=%+v", reportB.Diagnostics)
		assert.True(t, reportB.Completed)
		assert.Equal(t, app.ExitOK, reportB.ExitCode)
		require.NotNil(t, reportB.Summary)
		assert.Equal(t, 1, reportB.Summary.Summary.Passed)
		assert.Empty(t, reportB.Diagnostics)

		assertFastFollowUpRunSucceeds(t, "req-followup-after-json-cancel")
	})

	t.Run("stdin EOF cancels only target request and permits follow-up runs", func(t *testing.T) {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()

		command := exec.CommandContext(
			ctx, binaryPath, "run", "--json", "--control-stdin", "--request-id", "req-cancel-eof",
			"--project", projectA, "tests/blocked.test.gd",
		)
		command.Env = env
		stdin, err := command.StdinPipe()
		require.NoError(t, err)
		stdout, err := command.StdoutPipe()
		require.NoError(t, err)
		var stderr bytes.Buffer
		command.Stderr = &stderr
		require.NoError(t, command.Start())

		var captured bytes.Buffer
		scanner := bufio.NewScanner(stdout)
		scanner.Buffer(make([]byte, 0, 64*1024), 4<<20)
		closed := false
		for scanner.Scan() {
			line := scanner.Text()
			captured.WriteString(line)
			captured.WriteByte('\n')
			if !closed && strings.Contains(line, `"type":"case_started"`) {
				closed = true
				require.NoError(t, stdin.Close())
			}
		}
		require.NoError(t, scanner.Err())
		require.True(t, closed, "must observe case_started before closing stdin")
		require.Equal(t, app.ExitCanceled, exitCodeFromWait(t, command.Wait()), "stdout=%s\nstderr=%s", captured.String(), stderr.String())

		report := reporter.ConsumeRunStream(bytes.NewReader(captured.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-cancel-eof",
		})
		assert.Equal(t, reporter.StreamStateCanceled, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, app.ExitCanceled, report.ExitCode)

		assertFastFollowUpRunSucceeds(t, "req-followup-after-eof-cancel")
	})

	t.Run("SIGTERM cancels cleanly with 130 and leaves shared daemon healthy", func(t *testing.T) {
		if runtime.GOOS == "windows" {
			t.Skip("SIGTERM is Unix-specific")
		}
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()

		command := exec.CommandContext(
			ctx, binaryPath, "run", "--json", "--request-id", "req-cancel-sigterm",
			"--project", projectA, "tests/blocked.test.gd",
		)
		command.Env = env
		stdout, err := command.StdoutPipe()
		require.NoError(t, err)
		var stderr bytes.Buffer
		command.Stderr = &stderr
		require.NoError(t, command.Start())

		var captured bytes.Buffer
		scanner := bufio.NewScanner(stdout)
		scanner.Buffer(make([]byte, 0, 64*1024), 4<<20)
		signaled := false
		for scanner.Scan() {
			line := scanner.Text()
			captured.WriteString(line)
			captured.WriteByte('\n')
			if !signaled && strings.Contains(line, `"type":"case_started"`) {
				signaled = true
				require.NoError(t, command.Process.Signal(syscall.SIGTERM))
			}
		}
		require.NoError(t, scanner.Err())
		require.True(t, signaled)
		require.Equal(t, app.ExitCanceled, exitCodeFromWait(t, command.Wait()), "stdout=%s\nstderr=%s", captured.String(), stderr.String())

		report := reporter.ConsumeRunStream(bytes.NewReader(captured.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-cancel-sigterm",
		})
		assert.Equal(t, reporter.StreamStateCanceled, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, app.ExitCanceled, report.ExitCode)

		assertFastFollowUpRunSucceeds(t, "req-followup-after-sigterm")
	})

	t.Run("control-stdin cancels watch, bench, and list cleanly without harming daemon", func(t *testing.T) {
		ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()

		// 1. Watch cancel via --control-stdin after cycle 1 completes.
		watchCommand := exec.CommandContext(
			ctx, binaryPath, "watch", "--json", "--control-stdin", "--request-id", "req-watch-cancel",
			"--project", projectA, "tests/fast.test.gd",
		)
		watchCommand.Env = env
		watchStdin, err := watchCommand.StdinPipe()
		require.NoError(t, err)
		defer func() { _ = watchStdin.Close() }()
		watchStdout, err := watchCommand.StdoutPipe()
		require.NoError(t, err)
		var watchStderr bytes.Buffer
		watchCommand.Stderr = &watchStderr
		require.NoError(t, watchCommand.Start())

		var capturedWatch bytes.Buffer
		watchScanner := bufio.NewScanner(watchStdout)
		watchScanner.Buffer(make([]byte, 0, 64*1024), 4<<20)
		watchCanceled := false
		for watchScanner.Scan() {
			line := watchScanner.Text()
			capturedWatch.WriteString(line)
			capturedWatch.WriteByte('\n')
			if !watchCanceled && strings.Contains(line, `"type":"watch_cycle_finished"`) {
				watchCanceled = true
				_, err = io.WriteString(watchStdin, `{"type":"cancel","request_id":"req-watch-cancel"}`+"\n")
				require.NoError(t, err)
			}
		}
		require.NoError(t, watchScanner.Err())
		require.True(t, watchCanceled)
		require.Equal(t, app.ExitCanceled, exitCodeFromWait(t, watchCommand.Wait()), "stdout=%s\nstderr=%s", capturedWatch.String(), watchStderr.String())
		watchReport := reporter.ConsumeWatchStream(bytes.NewReader(capturedWatch.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-watch-cancel",
		})
		assert.Equal(t, reporter.StreamStateCanceled, watchReport.State)
		assert.True(t, watchReport.Completed)
		require.Len(t, watchReport.Cycles, 1)
		assert.True(t, watchReport.Cycles[0].Completed)
		assert.Equal(t, app.ExitOK, watchReport.Cycles[0].ExitCode)

		// 2. Bench cancel via --control-stdin preserves existing baseline file.
		baselinePath := filepath.Join(t.TempDir(), "preserved-baseline.json")
		require.NoError(t, os.WriteFile(baselinePath, []byte("preserved-baseline"), 0o600))
		benchCommand := exec.CommandContext(
			ctx, binaryPath, "bench", "--json", "--control-stdin", "--request-id", "req-bench-cancel",
			"--project", projectA, "--warmup", "0", "--samples", "200", "--iterations", "5",
			"--write-baseline", baselinePath,
		)
		benchCommand.Env = env
		benchStdin, err := benchCommand.StdinPipe()
		require.NoError(t, err)
		defer func() { _ = benchStdin.Close() }()
		benchStdout, err := benchCommand.StdoutPipe()
		require.NoError(t, err)
		var benchStderr bytes.Buffer
		benchCommand.Stderr = &benchStderr
		require.NoError(t, benchCommand.Start())

		var capturedBench bytes.Buffer
		benchScanner := bufio.NewScanner(benchStdout)
		benchScanner.Buffer(make([]byte, 0, 64*1024), 4<<20)
		benchCanceled := false
		for benchScanner.Scan() {
			line := benchScanner.Text()
			capturedBench.WriteString(line)
			capturedBench.WriteByte('\n')
			if !benchCanceled && strings.Contains(line, `"type":"benchmark_started"`) {
				benchCanceled = true
				_, err = io.WriteString(benchStdin, `{"type":"cancel","request_id":"req-bench-cancel"}`+"\n")
				require.NoError(t, err)
			}
		}
		require.NoError(t, benchScanner.Err())
		require.True(t, benchCanceled)
		require.Equal(t, app.ExitCanceled, exitCodeFromWait(t, benchCommand.Wait()), "stdout=%s\nstderr=%s", capturedBench.String(), benchStderr.String())
		benchReport := reporter.ConsumeBenchmarkStream(bytes.NewReader(capturedBench.Bytes()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-bench-cancel",
		})
		assert.Equal(t, reporter.StreamStateCanceled, benchReport.State)
		assert.True(t, benchReport.Completed)
		assert.Equal(t, app.ExitCanceled, benchReport.ExitCode)
		preservedBytes, err := os.ReadFile(baselinePath)
		require.NoError(t, err)
		assert.Equal(t, "preserved-baseline", string(preservedBytes))

		// 3. List cancel via --control-stdin EOF leaves daemon healthy and allows immediate follow-up list.
		listCancelCmd := exec.CommandContext(
			ctx, binaryPath, "list", "--json", "--control-stdin", "--request-id", "req-list-cancel",
			"--project", projectA,
		)
		listCancelCmd.Env = env
		listCancelCmd.Stdin = strings.NewReader("")
		listCancelWaitErr := listCancelCmd.Run()
		listCancelCode := exitCodeFromWait(t, listCancelWaitErr)
		// On very fast cached discovery, list might either exit 130 (canceled on EOF) or 0 if EOF races completion;
		// ensure it never exits 2 (error) and the daemon remains completely healthy.
		assert.Contains(t, []int{app.ExitCanceled, app.ExitOK}, listCancelCode)
		assertFastFollowUpRunSucceeds(t, "req-followup-after-watch-bench-list")
	})
}

func TestStreamRealSubprocessTerminalOutcomesAndRecovery(t *testing.T) {
	requireGodot(t, "stream terminal outcomes integration test")

	binaryPath := buildGDTestSubprocessBinary(t)
	env := testhome.Environment(t)
	t.Cleanup(func() { stopIsolatedDaemon(binaryPath, env) })

	root := setupStreamTestProject(t, "stream-outcomes-fixture", map[string]string{
		"tests/outcomes.test.gd": `extends GDTest

func test_passing() -> void:
	expect_equal(1, 1)

func test_failing() -> void:
	expect_equal(1, 2)

func test_void_only() -> void:
	var value := 1 + 1
	assert(value == 2)
`,
		"README.md": "documentation\n",
	})

	runSubprocess := func(args ...string) (int, []byte, string) {
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		defer cancel()
		command := exec.CommandContext(ctx, binaryPath, args...)
		command.Env = env
		var stdout, stderr bytes.Buffer
		command.Stdout = &stdout
		command.Stderr = &stderr
		code := exitCodeFromWait(t, command.Run())
		return code, stdout.Bytes(), stderr.String()
	}

	t.Run("exit 1 strict policy violation without failed cases", func(t *testing.T) {
		code, stdout, stderr := runSubprocess(
			"run", "--json", "--fail-on-void", "--request-id", "req-strict-void",
			"--project", root, "--name", "void_only", "tests/outcomes.test.gd",
		)
		require.Equal(t, app.ExitFailures, code, "stdout=%s\nstderr=%s", stdout, stderr)
		report := reporter.ConsumeRunStream(bytes.NewReader(stdout), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-strict-void",
		})
		assert.Equal(t, reporter.StreamStateFailed, report.State)
		assert.True(t, report.Completed)
		assert.Equal(t, app.ExitFailures, report.ExitCode)
		assert.True(t, report.StrictPolicyFailure)
		require.NotNil(t, report.Summary)
		assert.Equal(t, reporter.StreamStatusStrictFail, report.Summary.Status)
		assert.Equal(t, 0, report.Summary.Summary.Failed)
		assert.Equal(t, 1, report.Summary.Summary.Void)
		require.Len(t, report.Summary.StrictViolations, 1)
		assert.Equal(t, "void", report.Summary.StrictViolations[0].Status)
	})

	t.Run("exit 1 test failure followed by clean exit 0 recovery without duplicates", func(t *testing.T) {
		failCode, failOut, failErr := runSubprocess(
			"run", "--json", "--request-id", "req-real-fail",
			"--project", root, "--name", "failing", "tests/outcomes.test.gd",
		)
		require.Equal(t, app.ExitFailures, failCode, "stderr=%s", failErr)
		failReport := reporter.ConsumeRunStream(bytes.NewReader(failOut), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-real-fail",
		})
		assert.Equal(t, reporter.StreamStateFailed, failReport.State)
		assert.False(t, failReport.StrictPolicyFailure)
		assert.Equal(t, 1, failReport.Summary.Summary.Failed)
		require.Len(t, failReport.Summary.Summary.Cases, 1)
		require.NotEmpty(t, failReport.Summary.Summary.Cases[0].Failures)
		assert.Equal(t, "req-real-fail", failReport.Summary.Summary.Cases[0].Failures[0].RequestID)

		passCode, passOut, passErr := runSubprocess(
			"run", "--json", "--request-id", "req-real-pass",
			"--project", root, "--name", "passing", "tests/outcomes.test.gd",
		)
		require.Equal(t, app.ExitOK, passCode, "stderr=%s", passErr)
		passReport := reporter.ConsumeRunStream(bytes.NewReader(passOut), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-real-pass",
		})
		assert.Equal(t, reporter.StreamStateSuccess, passReport.State)
		assert.Equal(t, 1, passReport.Summary.Summary.Passed)
		require.Len(t, passReport.Summary.Summary.Cases, 1)
	})

	t.Run("exit 2 selection error emits path-neutral error summary and preserves report file", func(t *testing.T) {
		reportPath := filepath.Join(t.TempDir(), "last-valid.jsonl")
		require.NoError(t, os.WriteFile(reportPath, []byte("{\"preserved\":true}\n"), 0o600))

		errorCode, errorOut, _ := runSubprocess(
			"run", "--json", "--request-id", "req-sel-error",
			"--project", root, "--name", "does_not_exist",
		)
		require.Equal(t, app.ExitError, errorCode)
		assert.NotContains(t, string(errorOut), root)
		errorReport := reporter.ConsumeRunStream(bytes.NewReader(errorOut), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-sel-error",
		})
		assert.Equal(t, reporter.StreamStateError, errorReport.State)
		assert.True(t, errorReport.Completed)
		assert.Equal(t, app.ExitError, errorReport.ExitCode)
		require.NotNil(t, errorReport.Summary.Error)

		// Verify report-file preservation on error.
		rfCode, _, _ := runSubprocess(
			"run", "--report-format", "jsonl", "--report-file", reportPath,
			"--project", root, "--name", "does_not_exist",
		)
		require.Equal(t, app.ExitError, rfCode)
		preserved, err := os.ReadFile(reportPath)
		require.NoError(t, err)
		assert.Equal(t, "{\"preserved\":true}\n", string(preserved))
	})

	t.Run("empty allow-empty and empty affected emit uniform summary", func(t *testing.T) {
		for _, scenario := range []struct {
			name      string
			requestID string
			args      []string
			message   string
		}{
			{
				name:      "allow-empty",
				requestID: "req-empty-allow",
				args:      []string{"run", "--json", "--allow-empty", "--request-id", "req-empty-allow", "--project", root, "--name", "matches_nothing"},
				message:   "No tests selected.",
			},
			{
				name:      "affected-empty",
				requestID: "req-empty-affected",
				args:      []string{"run", "--json", "--request-id", "req-empty-affected", "--project", root, "--affected", "README.md"},
				message:   "no tests were affected",
			},
		} {
			t.Run(scenario.name, func(t *testing.T) {
				code, stdout, stderr := runSubprocess(scenario.args...)
				require.Equal(t, app.ExitOK, code, "stdout=%s\nstderr=%s", stdout, stderr)
				report := reporter.ConsumeRunStream(bytes.NewReader(stdout), reporter.StreamConsumerOptions{
					ExpectedRequestID: scenario.requestID,
				})
				assert.Equal(t, reporter.StreamStateSuccess, report.State)
				assert.True(t, report.Completed)
				assert.True(t, report.Empty)
				assert.Equal(t, scenario.message, report.Summary.Message)
				require.NotNil(t, report.Summary.Passed)
				assert.Equal(t, 0, *report.Summary.Passed)
			})
		}
	})
}
