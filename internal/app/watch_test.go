package app

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/generation"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/reporter"
	"github.com/cafecito-games/gdtest/internal/selection"
	"github.com/cafecito-games/gdtest/internal/testhome"
	sourcewatch "github.com/cafecito-games/gdtest/internal/watch"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestWatchModeValidationFailClosed(t *testing.T) {
	testhome.Isolate(t)
	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))

	cases := []struct {
		name      string
		arguments []string
		wantCode  string
		wantText  string
	}{
		{
			name:      "invalid watch mode",
			arguments: []string{"watch", "--project", root, "--no-daemon", "--json", "--request-id", "req-bad-mode", "--watch-mode", "smart"},
			wantCode:  "cli.invalid_watch_mode",
			wantText:  `watch mode "smart" must be full or affected`,
		},
		{
			name:      "affected watch mode conflicts with static affected flag",
			arguments: []string{"watch", "--project", root, "--no-daemon", "--json", "--request-id", "req-conflict", "--watch-mode", "affected", "--affected", "src/math.gd"},
			wantCode:  "cli.conflicting_flags",
			wantText:  "--watch-mode affected cannot be combined with static --affected",
		},
	}

	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			var stdout, stderr bytes.Buffer
			exitCode := Run(context.Background(), testCase.arguments, IO{Out: &stdout, Err: &stderr})
			require.Equal(t, ExitError, exitCode)
			assert.Contains(t, stderr.String(), testCase.wantText)
			assert.NotContains(t, stdout.String(), root)

			report := reporter.ConsumeWatchStream(bytes.NewReader(stdout.Bytes()), reporter.StreamConsumerOptions{})
			assert.Equal(t, reporter.StreamStateError, report.State)
			assert.True(t, report.Completed)
			assert.Equal(t, ExitError, report.ExitCode)
			require.NotNil(t, report.Finished)
			require.NotNil(t, report.Finished.Error)
			assert.Equal(t, testCase.wantCode, report.Finished.Error.Code)
			assert.Contains(t, report.Finished.Error.Message, testCase.wantText)
		})
	}
}

func TestSummarizeWatchSelectionReasonsAndWidening(t *testing.T) {
	t.Parallel()

	selectedFiles := []model.DiscoveryFile{
		{Path: "tests/math.test.gd"},
	}
	rawReasons := []selection.Reason{
		{
			TestID:  "tests/math.test.gd::test_add",
			File:    "tests/math.test.gd",
			Kind:    selection.ReasonDirectDependency,
			Changed: "src/math.gd",
			Chain:   []string{"tests/math.test.gd", "src/math.gd"},
			Message: "selected because tests/math.test.gd depends on src/math.gd",
		},
		{
			TestID:  "tests/math.test.gd::test_sub",
			File:    "tests/math.test.gd",
			Kind:    selection.ReasonDirectDependency,
			Changed: "src/math.gd",
			Chain:   []string{"tests/math.test.gd", "src/math.gd"},
			Message: "selected because tests/math.test.gd depends on src/math.gd",
		},
		{
			TestID:  "tests/dynamic.test.gd::test_dyn",
			File:    "tests/dynamic.test.gd",
			Kind:    selection.ReasonDynamicDependency,
			Changed: "src/math.gd",
			Chain:   []string{"tests/dynamic.test.gd", "tests/dynamic.test.gd"},
			Message: "selected conservatively because tests/dynamic.test.gd has an unresolved dynamic load",
		},
	}

	// Out-of-scope dynamic test must not mark an explicitly scoped leaf run as widened.
	reasons, widened, wideningReason := summarizeWatchSelectionReasons(selectedFiles, rawReasons)
	assert.False(t, widened)
	assert.Empty(t, wideningReason)
	require.Len(t, reasons, 1, "per-case duplicate reasons for one file should deduplicate")
	assert.Equal(t, "tests/math.test.gd", reasons[0].File)
	assert.Equal(t, "direct_dependency", reasons[0].Kind)
	assert.Equal(t, "src/math.gd", reasons[0].Changed)

	// When the dynamic file IS in scope, widening is reported explicitly.
	withDynamic := append(selectedFiles, model.DiscoveryFile{Path: "tests/dynamic.test.gd"})
	reasons, widened, wideningReason = summarizeWatchSelectionReasons(withDynamic, rawReasons)
	assert.True(t, widened)
	assert.Contains(t, wideningReason, "unresolved dynamic load")
	require.Len(t, reasons, 2)

	// Unproven changes widen all selected files with unproven_changes kind.
	contextState := &watchCycleContext{
		watchMode:      reporter.WatchModeAffected,
		unproven:       true,
		unprovenReason: configRecoveryMessage,
		metadata: watchCycleMetadata{
			watchMode: reporter.WatchModeAffected,
			scope:     reporter.WatchScopeWidened,
		},
	}
	resolveWatchCycleSelectionMetadata(contextState, withDynamic, nil, false, 4)
	assert.Equal(t, reporter.WatchScopeWidened, contextState.metadata.scope)
	assert.True(t, contextState.metadata.widened)
	assert.Equal(t, configRecoveryMessage, contextState.metadata.wideningReason)
	require.Len(t, contextState.metadata.reasons, 2)
	assert.Equal(t, reasonKindUnproven, contextState.metadata.reasons[0].Kind)
	assert.Equal(t, "tests/dynamic.test.gd", contextState.metadata.reasons[0].File)
	assert.Equal(t, "tests/math.test.gd", contextState.metadata.reasons[1].File)
}

func TestComputeAffectedWatchChangesPreservesEditsAcrossErrorAndRevert(t *testing.T) {
	t.Parallel()

	accounted := generation.Snapshot{Files: map[string]generation.FileState{
		"src/a.gd":        {Path: "src/a.gd", ContentDigest: "a1"},
		"tests/b.test.gd": {Path: "tests/b.test.gd", ContentDigest: "b1"},
	}}
	broken := generation.Snapshot{Files: map[string]generation.FileState{
		"src/a.gd":        {Path: "src/a.gd", ContentDigest: "a2"},
		"tests/b.test.gd": {Path: "tests/b.test.gd", ContentDigest: "b-syntax-err"},
	}}
	// User reverts tests/b.test.gd back to b1 while keeping src/a.gd at a2.
	recovered := generation.Snapshot{Files: map[string]generation.FileState{
		"src/a.gd":        {Path: "src/a.gd", ContentDigest: "a2"},
		"tests/b.test.gd": {Path: "tests/b.test.gd", ContentDigest: "b1"},
	}}

	changed := computeAffectedWatchChanges(accounted, broken, true, recovered)
	assert.Equal(t, []string{"src/a.gd", "tests/b.test.gd"}, changed)
}

type lineNotifyWriter struct {
	mutex   sync.Mutex
	buffer  bytes.Buffer
	pending bytes.Buffer
	onLine  func(string)
}

func (writer *lineNotifyWriter) Write(data []byte) (int, error) {
	writer.mutex.Lock()
	writer.buffer.Write(data)
	writer.pending.Write(data)
	var lines []string
	for {
		line, err := writer.pending.ReadString('\n')
		if err != nil {
			writer.pending.WriteString(line)
			break
		}
		lines = append(lines, strings.TrimSpace(line))
	}
	callback := writer.onLine
	writer.mutex.Unlock()
	if callback != nil {
		for _, line := range lines {
			if line != "" {
				callback(line)
			}
		}
	}
	return len(data), nil
}

func (writer *lineNotifyWriter) Bytes() []byte {
	writer.mutex.Lock()
	defer writer.mutex.Unlock()
	return append([]byte(nil), writer.buffer.Bytes()...)
}

type lockedTestBuffer struct {
	mutex  sync.Mutex
	buffer bytes.Buffer
}

func (buffer *lockedTestBuffer) Write(data []byte) (int, error) {
	buffer.mutex.Lock()
	defer buffer.mutex.Unlock()
	return buffer.buffer.Write(data)
}

func (buffer *lockedTestBuffer) String() string {
	buffer.mutex.Lock()
	defer buffer.mutex.Unlock()
	return buffer.buffer.String()
}

func TestAffectedWatchConfigErrorRecoveryAndDisappearedProject(t *testing.T) {
	testhome.Isolate(t)
	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(root, "gdtest.json"), []byte("{\"case_timeout\":\"10s\"}\n"), 0o600))
	require.NoError(t, os.MkdirAll(filepath.Join(root, "src"), 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(root, "src", "unused.gd"), []byte("func value() -> int:\n\treturn 1\n"), 0o600))

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()

	cycleFinished := make(chan reporter.StreamWatchCycle, 16)
	stdout := &lineNotifyWriter{
		onLine: func(line string) {
			var record reporter.StreamWatchCycle
			if err := json.Unmarshal([]byte(line), &record); err == nil && record.Type == reporter.StreamRecordWatchCycleFinished {
				cycleFinished <- record
			}
		},
	}
	var stderr lockedTestBuffer
	done := make(chan int, 1)
	go func() {
		done <- Run(ctx, []string{
			"watch", "--project", root, "--allow-empty", "--no-daemon", "--json",
			"--request-id", "req-watch-recovery", "--watch-mode", "affected",
		}, IO{Out: stdout, Err: &stderr})
	}()

	waitCycle := func(expectedCycle int) reporter.StreamWatchCycle {
		t.Helper()
		for {
			select {
			case record := <-cycleFinished:
				if record.Cycle == expectedCycle {
					return record
				}
			case <-ctx.Done():
				t.Fatalf("timed out waiting for watch cycle %d\nstdout=%s\nstderr=%s", expectedCycle, string(stdout.Bytes()), stderr.String())
			}
		}
	}

	// Cycle 1: initial empty project succeeds cleanly.
	cycle1 := waitCycle(1)
	assert.Equal(t, reporter.WatchModeAffected, cycle1.WatchMode)
	assert.Equal(t, reporter.WatchScopeInitial, cycle1.Scope)
	assert.Equal(t, reporter.StreamStatusEmpty, cycle1.Status)
	require.NotNil(t, cycle1.ExitCode)
	assert.Equal(t, ExitOK, *cycle1.ExitCode)

	// Cycle 2: editing an unused script triggers a proven empty affected cycle and keeps watch live.
	require.NoError(t, os.WriteFile(filepath.Join(root, "src", "unused.gd"), []byte("func value() -> int:\n\treturn 2\n"), 0o600))
	cycle2 := waitCycle(2)
	assert.Equal(t, reporter.WatchScopeEmpty, cycle2.Scope)
	assert.Equal(t, reporter.StreamStatusEmpty, cycle2.Status)
	assert.Equal(t, []string{"src/unused.gd"}, cycle2.ChangedPaths)

	// Cycle 3: invalid gdtest.json emits one explicit error cycle and keeps watch alive.
	require.NoError(t, os.WriteFile(filepath.Join(root, "gdtest.json"), []byte("{invalid json\n"), 0o600))
	cycle3 := waitCycle(3)
	assert.Equal(t, reporter.StreamStatusError, cycle3.Status)
	require.NotNil(t, cycle3.ExitCode)
	assert.Equal(t, ExitError, *cycle3.ExitCode)

	// Unchanged invalid gdtest.json must not spam duplicate error cycles across poll ticks.
	select {
	case extra := <-cycleFinished:
		t.Fatalf("unexpected duplicate cycle while invalid config was unchanged: %+v", extra)
	case <-time.After(450 * time.Millisecond):
	}

	// Cycle 4: fixing gdtest.json recovers cleanly with conservative widening.
	require.NoError(t, os.WriteFile(filepath.Join(root, "gdtest.json"), []byte("{\"case_timeout\":\"15s\"}\n"), 0o600))
	cycle4 := waitCycle(4)
	assert.Equal(t, reporter.WatchScopeWidened, cycle4.Scope)
	assert.True(t, cycle4.Widened)
	assert.Equal(t, reporter.StreamStatusEmpty, cycle4.Status)
	require.NotNil(t, cycle4.ExitCode)
	assert.Equal(t, ExitOK, *cycle4.ExitCode)

	// Cycle 5: removing the project root emits an explicit diagnostic error cycle and exits 2.
	require.NoError(t, os.RemoveAll(root))
	exitCode := <-done
	require.Equal(t, ExitError, exitCode, "stdout=%s\nstderr=%s", string(stdout.Bytes()), stderr.String())

	report := reporter.ConsumeWatchStream(bytes.NewReader(stdout.Bytes()), reporter.StreamConsumerOptions{
		ExpectedRequestID: "req-watch-recovery",
	})
	assert.Equal(t, reporter.StreamStateError, report.State, "diagnostics=%+v", report.Diagnostics)
	assert.True(t, report.Completed)
	assert.Equal(t, ExitError, report.ExitCode)
	assert.NotContains(t, string(stdout.Bytes()), root)
	require.Len(t, report.Cycles, 5)
	assert.Equal(t, reporter.StreamStatusError, report.Cycles[2].Status)
	require.NotNil(t, report.Cycles[2].Summary.Error)
	assert.Equal(t, "config.invalid", report.Cycles[2].Summary.Error.Code)
	assert.Equal(t, reporter.StreamStatusError, report.Cycles[4].Status)
	require.NotNil(t, report.Cycles[4].Summary.Error)
	assert.Equal(t, watchMissingProjectCode, report.Cycles[4].Summary.Error.Code)
	require.NotNil(t, report.Finished)
	require.NotNil(t, report.Finished.Error)
	assert.Equal(t, watchMissingProjectCode, report.Finished.Error.Code)
}

func TestAffectedWatchStopsCleanlyViaControlStdin(t *testing.T) {
	testhome.Isolate(t)
	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))

	reader, writer := io.Pipe()
	defer func() { _ = writer.Close() }()

	canceled := false
	stdout := &lineNotifyWriter{
		onLine: func(line string) {
			if !canceled && strings.Contains(line, `"type":"watch_cycle_finished"`) {
				canceled = true
				go func() {
					_, _ = io.WriteString(writer, `{"type":"cancel","request_id":"req-aff-stop"}`+"\n")
				}()
			}
		},
	}
	var stderr bytes.Buffer

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	exitCode := Run(ctx, []string{
		"watch", "--project", root, "--allow-empty", "--no-daemon", "--json",
		"--control-stdin", "--request-id", "req-aff-stop", "--watch-mode", "affected",
	}, IO{In: reader, Out: stdout, Err: &stderr})
	require.Equal(t, ExitCanceled, exitCode, "stderr=%s", stderr.String())

	scanner := bufio.NewScanner(bytes.NewReader(stdout.Bytes()))
	lineCount := 0
	for scanner.Scan() {
		lineCount++
	}
	require.NoError(t, scanner.Err())
	assert.GreaterOrEqual(t, lineCount, 4)

	report := reporter.ConsumeWatchStream(bytes.NewReader(stdout.Bytes()), reporter.StreamConsumerOptions{
		ExpectedRequestID: "req-aff-stop",
	})
	assert.Equal(t, reporter.StreamStateCanceled, report.State, "diagnostics=%+v", report.Diagnostics)
	assert.True(t, report.Completed)
	assert.Equal(t, ExitCanceled, report.ExitCode)
	require.Len(t, report.Cycles, 1)
	assert.Equal(t, reporter.WatchModeAffected, report.Cycles[0].WatchMode)
	assert.Equal(t, reporter.WatchScopeInitial, report.Cycles[0].Scope)
	assert.Equal(t, reporter.StreamStatusEmpty, report.Cycles[0].Status)
	require.NotNil(t, report.Finished)
	assert.Equal(t, 1, report.Finished.Cycles)
}

func TestWriteWatchCycleHeaderFormatsHumanReadableScope(t *testing.T) {
	t.Parallel()

	var output bytes.Buffer
	writeWatchCycleHeader(&output, 2, watchCycleMetadata{
		watchMode:    reporter.WatchModeAffected,
		scope:        reporter.WatchScopeAffected,
		generation:   2,
		changedPaths: []string{"src/math.gd"},
	})
	writeWatchCycleHeader(&output, 3, watchCycleMetadata{
		watchMode:      reporter.WatchModeAffected,
		scope:          reporter.WatchScopeWidened,
		generation:     3,
		changedPaths:   []string{"gdtest.json"},
		widened:        true,
		wideningReason: "selected because gdtest.json is a project-wide input",
	})
	writeWatchCycleHeader(&output, 4, watchCycleMetadata{
		watchMode:    reporter.WatchModeAffected,
		scope:        reporter.WatchScopeEmpty,
		generation:   4,
		changedPaths: []string{"src/unused.gd"},
		message:      noTestsAffectedMessage,
	})

	text := output.String()
	assert.Contains(t, text, "gdtest: watch cycle 2 (mode=affected, scope=affected, generation=2, changed=src/math.gd)")
	assert.Contains(t, text, "gdtest: watch cycle 3 (mode=affected, scope=widened, generation=3, changed=gdtest.json): selected because gdtest.json is a project-wide input")
	assert.Contains(t, text, "gdtest: watch cycle 4 (mode=affected, scope=empty, generation=4, changed=src/unused.gd): no tests were affected")
}

func TestCanPreNarrowAffectedDiscoveryDisablesPreNarrowingForNameFilter(t *testing.T) {
	t.Parallel()

	assert.True(t, canPreNarrowAffectedDiscovery(nil, selection.Layer{}))
	assert.True(t, canPreNarrowAffectedDiscovery(nil, selection.Layer{Selectors: []string{"tests/math.test.gd"}}))
	assert.False(t, canPreNarrowAffectedDiscovery(nil, selection.Layer{Name: "test_other"}))
	assert.False(t, canPreNarrowAffectedDiscovery(&selection.Layer{}, selection.Layer{}))
	assert.False(t, canPreNarrowAffectedDiscovery(nil, selection.Layer{Suites: []string{"Math"}}))
	assert.False(t, canPreNarrowAffectedDiscovery(nil, selection.Layer{SuiteIDs: []string{"tests/math.test.gd::s1"}}))
	assert.False(t, canPreNarrowAffectedDiscovery(nil, selection.Layer{Tags: []string{"unit"}}))
	assert.False(t, canPreNarrowAffectedDiscovery(nil, selection.Layer{ExcludeTags: []string{"slow"}}))
	assert.False(t, canPreNarrowAffectedDiscovery(nil, selection.Layer{Selectors: []string{"tests/a.test.gd", "tests/b.test.gd"}}))
}

func TestSelectCompletedManifestAffectedWithNameFilterReturnsEmptyForUnrelatedChange(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
	require.NoError(t, os.MkdirAll(filepath.Join(root, "src"), 0o755))
	require.NoError(t, os.MkdirAll(filepath.Join(root, "tests"), 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(root, "src", "math.gd"), []byte("extends RefCounted\n"), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(root, "src", "other.gd"), []byte("extends RefCounted\n"), 0o600))
	require.NoError(t, os.WriteFile(
		filepath.Join(root, "tests", "math.test.gd"),
		[]byte("extends GDTest\nconst Math := preload(\"res://src/math.gd\")\nfunc test_math() -> void:\n\tpass\n"),
		0o600,
	))
	require.NoError(t, os.WriteFile(
		filepath.Join(root, "tests", "other.test.gd"),
		[]byte("extends GDTest\nconst Other := preload(\"res://src/other.gd\")\nfunc test_other() -> void:\n\tpass\n"),
		0o600,
	))

	staticManifest, err := discovery.Discover(root, discovery.Options{})
	require.NoError(t, err)

	completedManifest := model.DiscoveryManifest{
		ProtocolVersion:    model.ProtocolVersion,
		Generation:         2,
		ContentFingerprint: staticManifest.ContentFingerprint,
		Files: []model.DiscoveryFile{
			{
				Path: "tests/math.test.gd",
				Cases: []model.DiscoveryCase{
					{ID: "tests/math.test.gd::test_math", Name: "test_math", MethodName: "test_math"},
				},
			},
			{
				Path: "tests/other.test.gd",
				Cases: []model.DiscoveryCase{
					{ID: "tests/other.test.gd::test_other", Name: "test_other", MethodName: "test_other"},
				},
			},
		},
	}

	selected, err := selectCompletedManifest(completedManifest, staticManifest, root, selectionOptions{
		name:        "test_other",
		affectedSet: true,
		affected:    []string{"src/math.gd"},
	})
	require.NoError(t, err)
	assert.Empty(t, selected.ids)
	assert.Empty(t, selected.manifest.Files)
	assert.Equal(t, noTestsAffectedMessage, selected.message)
}

func TestSettleAffectedReconcileErrorRecoversWhenConfigFixedDuringReconcile(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
	configPath := filepath.Join(root, "gdtest.json")
	require.NoError(t, os.WriteFile(configPath, []byte("{\"case_timeout\":\"10s\"}\n"), 0o600))

	reconciler := sourcewatch.New(root)
	_, err := reconciler.Reconcile(context.Background(), sourcewatch.Initial)
	require.NoError(t, err)

	require.NoError(t, os.WriteFile(configPath, []byte("{invalid json\n"), 0o600))
	brokenProbe := probeReconcile(context.Background(), root, reconciler.Reconcile)
	require.Error(t, brokenProbe.err)
	require.True(t, brokenProbe.stable)
	lastErrorKey := brokenProbe.errorKey

	// Simulate a valid config write landing right after Reconcile failed on the
	// old invalid bytes and before the post-reconcile config digest read.
	racingProbe := probeReconcile(context.Background(), root, func(ctx context.Context, trigger sourcewatch.Trigger) (sourcewatch.Result, error) {
		result, reconcileError := reconciler.Reconcile(ctx, trigger)
		require.Error(t, reconcileError)
		require.NoError(t, os.WriteFile(configPath, []byte("{\"case_timeout\":\"15s\"}\n"), 0o600))
		return result, reconcileError
	})
	require.Error(t, racingProbe.err)
	assert.False(t, racingProbe.stable)
	assert.Empty(t, racingProbe.errorKey)

	outcome := settleAffectedReconcileError(context.Background(), root, reconciler.Reconcile, racingProbe, lastErrorKey)
	assert.True(t, outcome.recovered)
	assert.NoError(t, outcome.err)
	assert.False(t, outcome.unstable)
	assert.Equal(t, uint64(2), outcome.result.Update.Generation)
}

func TestSettleAffectedReconcileErrorRecoversFromTransientTruncatedConfigWrite(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
	configPath := filepath.Join(root, "gdtest.json")
	require.NoError(t, os.WriteFile(configPath, []byte("{\"case_timeout\":\"10s\"}\n"), 0o600))

	reconciler := sourcewatch.New(root)
	_, err := reconciler.Reconcile(context.Background(), sourcewatch.Initial)
	require.NoError(t, err)

	require.NoError(t, os.WriteFile(configPath, []byte("{invalid json\n"), 0o600))
	brokenProbe := probeReconcile(context.Background(), root, reconciler.Reconcile)
	require.Error(t, brokenProbe.err)
	lastErrorKey := brokenProbe.errorKey

	// Simulate a non-atomic overwrite observed while truncated to zero bytes.
	require.NoError(t, os.WriteFile(configPath, []byte{}, 0o600))
	truncatedProbe := probeReconcile(context.Background(), root, reconciler.Reconcile)
	require.Error(t, truncatedProbe.err)
	require.True(t, truncatedProbe.stable)
	require.NotEqual(t, lastErrorKey, truncatedProbe.errorKey)

	// Once the overwrite finishes before the settle retry, reconciliation must
	// recover cleanly without emitting a spurious error cycle for the truncation.
	outcome := settleAffectedReconcileError(context.Background(), root, func(ctx context.Context, trigger sourcewatch.Trigger) (sourcewatch.Result, error) {
		require.NoError(t, os.WriteFile(configPath, []byte("{\"case_timeout\":\"15s\"}\n"), 0o600))
		return reconciler.Reconcile(ctx, trigger)
	}, truncatedProbe, lastErrorKey)
	assert.True(t, outcome.recovered)
	assert.NoError(t, outcome.err)
	assert.False(t, outcome.unstable)
	assert.Equal(t, uint64(2), outcome.result.Update.Generation)
}

func TestSettleAffectedReconcileErrorDeduplicatesAndHandlesDeleteAndNewError(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
	configPath := filepath.Join(root, "gdtest.json")
	require.NoError(t, os.WriteFile(configPath, []byte("{invalid json\n"), 0o600))

	reconciler := sourcewatch.New(root)
	initialProbe := probeReconcile(context.Background(), root, reconciler.Reconcile)
	require.Error(t, initialProbe.err)
	require.True(t, initialProbe.stable)

	// First observation settles across two matching probes and reports a new key.
	firstOutcome := settleAffectedReconcileError(context.Background(), root, reconciler.Reconcile, initialProbe, "")
	assert.False(t, firstOutcome.recovered)
	assert.False(t, firstOutcome.unstable)
	require.Error(t, firstOutcome.err)
	assert.Equal(t, initialProbe.errorKey, firstOutcome.errorKey)

	// Identical unchanged broken config returns immediately without calling reconcile again.
	retryCalled := false
	deduplicatedOutcome := settleAffectedReconcileError(context.Background(), root, func(ctx context.Context, trigger sourcewatch.Trigger) (sourcewatch.Result, error) {
		retryCalled = true
		return reconciler.Reconcile(ctx, trigger)
	}, initialProbe, firstOutcome.errorKey)
	assert.False(t, retryCalled)
	assert.False(t, deduplicatedOutcome.recovered)
	assert.Equal(t, firstOutcome.errorKey, deduplicatedOutcome.errorKey)

	// A different persistent broken config produces a new distinct settled error key.
	require.NoError(t, os.WriteFile(configPath, []byte("{\"case_timeout\":\"not-a-duration\"}\n"), 0o600))
	secondProbe := probeReconcile(context.Background(), root, reconciler.Reconcile)
	require.Error(t, secondProbe.err)
	secondOutcome := settleAffectedReconcileError(context.Background(), root, reconciler.Reconcile, secondProbe, firstOutcome.errorKey)
	assert.False(t, secondOutcome.recovered)
	assert.False(t, secondOutcome.unstable)
	require.Error(t, secondOutcome.err)
	assert.NotEqual(t, firstOutcome.errorKey, secondOutcome.errorKey)

	// Deleting broken gdtest.json mid-reconcile recovers to defaults cleanly.
	deleteRaceProbe := probeReconcile(context.Background(), root, func(ctx context.Context, trigger sourcewatch.Trigger) (sourcewatch.Result, error) {
		result, reconcileError := reconciler.Reconcile(ctx, trigger)
		require.Error(t, reconcileError)
		require.NoError(t, os.Remove(configPath))
		return result, reconcileError
	})
	assert.False(t, deleteRaceProbe.stable)
	deleteOutcome := settleAffectedReconcileError(context.Background(), root, reconciler.Reconcile, deleteRaceProbe, secondOutcome.errorKey)
	assert.True(t, deleteOutcome.recovered)
	assert.NoError(t, deleteOutcome.err)
}

func TestSettleAffectedReconcileErrorPropagatesProjectMissingAndCancel(t *testing.T) {
	t.Parallel()

	t.Run("project missing", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
		require.NoError(t, os.WriteFile(filepath.Join(root, "gdtest.json"), []byte("{invalid\n"), 0o600))

		reconciler := sourcewatch.New(root)
		initialProbe := probeReconcile(context.Background(), root, reconciler.Reconcile)
		require.Error(t, initialProbe.err)

		require.NoError(t, os.RemoveAll(root))
		outcome := settleAffectedReconcileError(context.Background(), root, reconciler.Reconcile, initialProbe, "")
		assert.False(t, outcome.recovered)
		assert.ErrorIs(t, outcome.err, sourcewatch.ErrProjectMissing)
	})

	t.Run("canceled before entry even with matching lastErrorKey", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
		require.NoError(t, os.WriteFile(filepath.Join(root, "gdtest.json"), []byte("{invalid\n"), 0o600))

		reconciler := sourcewatch.New(root)
		initialProbe := probeReconcile(context.Background(), root, reconciler.Reconcile)
		require.Error(t, initialProbe.err)

		ctx, cancel := context.WithCancel(context.Background())
		cancel()
		outcome := settleAffectedReconcileError(ctx, root, reconciler.Reconcile, initialProbe, initialProbe.errorKey)
		assert.False(t, outcome.recovered)
		assert.ErrorIs(t, outcome.err, context.Canceled)
	})

	t.Run("canceled during reconcile returns context.Canceled instead of config error", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
		require.NoError(t, os.WriteFile(filepath.Join(root, "gdtest.json"), []byte("{invalid\n"), 0o600))

		reconciler := sourcewatch.New(root)
		initialProbe := probeReconcile(context.Background(), root, reconciler.Reconcile)
		require.Error(t, initialProbe.err)

		ctx, cancel := context.WithCancel(context.Background())
		outcome := settleAffectedReconcileError(ctx, root, func(reconcileCtx context.Context, trigger sourcewatch.Trigger) (sourcewatch.Result, error) {
			cancel()
			return reconciler.Reconcile(reconcileCtx, trigger)
		}, initialProbe, "")
		assert.False(t, outcome.recovered)
		assert.ErrorIs(t, outcome.err, context.Canceled)
	})

	t.Run("deadline exceeded", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		require.NoError(t, os.WriteFile(filepath.Join(root, "project.godot"), []byte("[application]\n"), 0o600))
		require.NoError(t, os.WriteFile(filepath.Join(root, "gdtest.json"), []byte("{invalid\n"), 0o600))

		reconciler := sourcewatch.New(root)
		initialProbe := probeReconcile(context.Background(), root, reconciler.Reconcile)
		require.Error(t, initialProbe.err)

		ctx, cancel := context.WithDeadline(context.Background(), time.Now().Add(-time.Second))
		defer cancel()
		outcome := settleAffectedReconcileError(ctx, root, reconciler.Reconcile, initialProbe, initialProbe.errorKey)
		assert.False(t, outcome.recovered)
		assert.ErrorIs(t, outcome.err, context.DeadlineExceeded)
	})
}
