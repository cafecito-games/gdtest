package integration_test

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/reporter"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

type watchSubprocess struct {
	t        *testing.T
	command  *exec.Cmd
	stdin    io.WriteCloser
	stderr   *lockedBuffer
	captured *lockedBuffer
	cycles   chan reporter.StreamWatchCycle
	events   chan model.Event
	done     chan error
}

func startWatchSubprocess(
	t *testing.T,
	ctx context.Context,
	binaryPath string,
	env []string,
	arguments ...string,
) *watchSubprocess {
	t.Helper()
	command := exec.CommandContext(ctx, binaryPath, arguments...)
	command.Env = env
	stdin, err := command.StdinPipe()
	require.NoError(t, err)
	stdout, err := command.StdoutPipe()
	require.NoError(t, err)
	stderr := &lockedBuffer{}
	command.Stderr = stderr
	require.NoError(t, command.Start())

	handle := &watchSubprocess{
		t:        t,
		command:  command,
		stdin:    stdin,
		stderr:   stderr,
		captured: &lockedBuffer{},
		cycles:   make(chan reporter.StreamWatchCycle, 64),
		events:   make(chan model.Event, 256),
		done:     make(chan error, 1),
	}

	go func() {
		scanner := bufio.NewScanner(stdout)
		scanner.Buffer(make([]byte, 0, 64*1024), 4<<20)
		for scanner.Scan() {
			line := scanner.Text()
			_, _ = handle.captured.Write([]byte(line + "\n"))
			var probe struct {
				Type string `json:"type"`
			}
			if json.Unmarshal([]byte(line), &probe) != nil {
				continue
			}
			switch probe.Type {
			case reporter.StreamRecordWatchCycleFinished:
				var cycle reporter.StreamWatchCycle
				if json.Unmarshal([]byte(line), &cycle) == nil {
					handle.cycles <- cycle
				}
			case string(model.EventCaseStarted), string(model.EventCaseFinished):
				var event model.Event
				if json.Unmarshal([]byte(line), &event) == nil {
					handle.events <- event
				}
			}
		}
		scanErr := scanner.Err()
		waitErr := command.Wait()
		if scanErr != nil && waitErr == nil {
			handle.done <- scanErr
			return
		}
		handle.done <- waitErr
	}()

	return handle
}

func (handle *watchSubprocess) waitCycle(ctx context.Context, expectedCycle int) reporter.StreamWatchCycle {
	handle.t.Helper()
	for {
		select {
		case cycle := <-handle.cycles:
			if cycle.Cycle == expectedCycle {
				return cycle
			}
		case waitErr := <-handle.done:
			handle.done <- waitErr
			handle.t.Fatalf("watch exited before cycle %d (err=%v)\nstdout=%s\nstderr=%s",
				expectedCycle, waitErr, handle.captured.String(), handle.stderr.String())
		case <-ctx.Done():
			handle.t.Fatalf("timed out waiting for watch cycle %d\nstdout=%s\nstderr=%s",
				expectedCycle, handle.captured.String(), handle.stderr.String())
		}
	}
}

func (handle *watchSubprocess) waitCaseStarted(ctx context.Context, testID string, excludeRunID string) {
	handle.t.Helper()
	for {
		select {
		case event := <-handle.events:
			if event.Type == model.EventCaseStarted && event.TestID == testID &&
				(excludeRunID == "" || event.RunID != excludeRunID) {
				return
			}
		case waitErr := <-handle.done:
			handle.done <- waitErr
			handle.t.Fatalf("watch exited before case_started %s (err=%v)\nstdout=%s\nstderr=%s",
				testID, waitErr, handle.captured.String(), handle.stderr.String())
		case <-ctx.Done():
			handle.t.Fatalf("timed out waiting for case_started %s\nstdout=%s\nstderr=%s",
				testID, handle.captured.String(), handle.stderr.String())
		}
	}
}

func (handle *watchSubprocess) cancelAndWait(ctx context.Context, requestID string) int {
	handle.t.Helper()
	_, err := io.WriteString(handle.stdin, `{"type":"cancel","request_id":"`+requestID+`"}`+"\n")
	require.NoError(handle.t, err)
	return handle.waitExit(ctx)
}

func (handle *watchSubprocess) waitExit(ctx context.Context) int {
	handle.t.Helper()
	select {
	case waitErr := <-handle.done:
		_ = handle.stdin.Close()
		return exitCodeFromWait(handle.t, waitErr)
	case <-ctx.Done():
		_ = handle.stdin.Close()
		handle.t.Fatalf("timed out waiting for watch exit\nstdout=%s\nstderr=%s",
			handle.captured.String(), handle.stderr.String())
		return -1
	}
}

func cycleCaseIDs(cycle reporter.WatchCycleReport) []string {
	if cycle.Summary == nil {
		return nil
	}
	ids := make([]string, 0, len(cycle.Summary.Summary.Cases))
	for _, item := range cycle.Summary.Summary.Cases {
		ids = append(ids, item.ID)
	}
	return ids
}

func TestAffectedWatchCycles(t *testing.T) {
	requireGodot(t, "affected watch cycles integration test")

	binaryPath := buildGDTestSubprocessBinary(t)
	env := testhome.Environment(t)
	t.Cleanup(func() { stopIsolatedDaemon(binaryPath, env) })

	t.Run("leaf narrowing, empty cycle, global widening, rename, delete, config and discovery recovery", func(t *testing.T) {
		root := setupStreamTestProject(t, "affected-watch-core", map[string]string{
			"src/math.gd": `extends RefCounted

static func add(a: int, b: int) -> int:
	return a + b
`,
			"src/inventory.gd": `extends RefCounted

static func capacity() -> int:
	return 10
`,
			"src/unused.gd": `extends RefCounted

static func noop() -> int:
	return 1
`,
			"tests/math.test.gd": `extends GDTest

const MathHelper := preload("res://src/math.gd")

func test_add() -> void:
	expect_equal(MathHelper.add(2, 3), 5)
`,
			"tests/inventory.test.gd": `extends GDTest

const InventoryHelper := preload("res://src/inventory.gd")

func test_pack() -> void:
	expect_equal(InventoryHelper.capacity(), 10)
`,
			"tests/extra.test.gd": `extends GDTest

func test_extra() -> void:
	expect_true(true)
`,
		})

		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
		defer cancel()

		watch := startWatchSubprocess(
			t, ctx, binaryPath, env,
			"watch", "--watch-mode", "affected", "--json", "--control-stdin",
			"--request-id", "req-aff-core", "--project", root,
		)

		// Cycle 1: initial run covers all three test files.
		cycle1 := watch.waitCycle(ctx, 1)
		assert.Equal(t, reporter.WatchModeAffected, cycle1.WatchMode)
		assert.Equal(t, reporter.WatchScopeInitial, cycle1.Scope)
		assert.Equal(t, reporter.StreamStatusPass, cycle1.Status)

		// Cycle 2: leaf helper edit narrows strictly to tests/math.test.gd.
		timeoutWrite(t, filepath.Join(root, "src", "math.gd"), `extends RefCounted

static func add(a: int, b: int) -> int:
	return a + b + 0
`)
		cycle2 := watch.waitCycle(ctx, 2)
		assert.Equal(t, reporter.WatchScopeAffected, cycle2.Scope)
		assert.False(t, cycle2.Widened)
		assert.Equal(t, []string{"src/math.gd"}, cycle2.ChangedPaths)
		assert.Equal(t, reporter.StreamStatusPass, cycle2.Status)

		// Cycle 3: unrelated script edit produces a proven empty cycle and watch stays live.
		timeoutWrite(t, filepath.Join(root, "src", "unused.gd"), `extends RefCounted

static func noop() -> int:
	return 2
`)
		cycle3 := watch.waitCycle(ctx, 3)
		assert.Equal(t, reporter.WatchScopeEmpty, cycle3.Scope)
		assert.Equal(t, reporter.StreamStatusEmpty, cycle3.Status)
		assert.Equal(t, []string{"src/unused.gd"}, cycle3.ChangedPaths)

		// Cycle 4: gdtest.json edit widens conservatively across all tests.
		timeoutWrite(t, filepath.Join(root, "gdtest.json"), "{\"godot\":\"godot\",\"case_timeout\":\"45s\"}\n")
		cycle4 := watch.waitCycle(ctx, 4)
		assert.Equal(t, reporter.WatchScopeWidened, cycle4.Scope)
		assert.True(t, cycle4.Widened)
		assert.Contains(t, cycle4.WideningReason, "gdtest.json")
		assert.Equal(t, reporter.StreamStatusPass, cycle4.Status)

		// Cycle 5: renaming tests/extra.test.gd -> tests/renamed.test.gd converges cleanly.
		require.NoError(t, os.Rename(
			filepath.Join(root, "tests", "extra.test.gd"),
			filepath.Join(root, "tests", "renamed.test.gd"),
		))
		cycle5 := watch.waitCycle(ctx, 5)
		assert.Equal(t, reporter.StreamStatusPass, cycle5.Status)

		// Cycle 6: deleting tests/renamed.test.gd converges cleanly without error.
		require.NoError(t, os.Remove(filepath.Join(root, "tests", "renamed.test.gd")))
		cycle6 := watch.waitCycle(ctx, 6)
		assert.Equal(t, reporter.StreamStatusPass, cycle6.Status)

		// Cycle 7: invalid gdtest.json emits explicit error cycle (never false green) and stays live.
		timeoutWrite(t, filepath.Join(root, "gdtest.json"), "{broken json\n")
		cycle7 := watch.waitCycle(ctx, 7)
		assert.Equal(t, reporter.StreamStatusError, cycle7.Status)
		require.NotNil(t, cycle7.ExitCode)
		assert.Equal(t, app.ExitError, *cycle7.ExitCode)

		// Cycle 8: fixing gdtest.json recovers with conservative widening.
		timeoutWrite(t, filepath.Join(root, "gdtest.json"), "{\"godot\":\"godot\",\"case_timeout\":\"35s\"}\n")
		cycle8 := watch.waitCycle(ctx, 8)
		assert.Equal(t, reporter.WatchScopeWidened, cycle8.Scope)
		assert.True(t, cycle8.Widened)
		assert.Equal(t, reporter.StreamStatusPass, cycle8.Status)

		// Cycle 9: syntax error in tests/math.test.gd PLUS an edit to src/inventory.gd.
		// The broken cycle must fail with exit 2 and preserve the prior accounted snapshot.
		timeoutWrite(t, filepath.Join(root, "src", "inventory.gd"), `extends RefCounted

static func capacity() -> int:
	return 10 + 0
`)
		timeoutWrite(t, filepath.Join(root, "tests", "math.test.gd"), `extends GDTest

func test_broken(
`)
		cycle9 := watch.waitCycle(ctx, 9)
		assert.Equal(t, reporter.StreamStatusError, cycle9.Status)
		require.NotNil(t, cycle9.ExitCode)
		assert.Equal(t, app.ExitError, *cycle9.ExitCode)

		// Cycle 10: fixing tests/math.test.gd must test BOTH math.test.gd AND inventory.test.gd
		// (the edit made while broken was never dropped).
		timeoutWrite(t, filepath.Join(root, "tests", "math.test.gd"), `extends GDTest

const MathHelper := preload("res://src/math.gd")

func test_add() -> void:
	expect_equal(MathHelper.add(2, 3), 5)
`)
		cycle10 := watch.waitCycle(ctx, 10)
		assert.Equal(t, reporter.StreamStatusPass, cycle10.Status)

		// Clean stop via --control-stdin.
		exitCode := watch.cancelAndWait(ctx, "req-aff-core")
		require.Equal(t, app.ExitCanceled, exitCode, "stderr=%s", watch.stderr.String())
		assert.NotContains(t, watch.captured.String(), root, "machine stream must remain path-neutral")

		report := reporter.ConsumeWatchStream(strings.NewReader(watch.captured.String()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-aff-core",
		})
		assert.Equal(t, reporter.StreamStateCanceled, report.State, "diagnostics=%+v", report.Diagnostics)
		assert.True(t, report.Completed)
		assert.Equal(t, app.ExitCanceled, report.ExitCode)
		require.GreaterOrEqual(t, len(report.Cycles), 10)

		// Verify strictly monotonic watch generation reporting across daemon sessions,
		// empty cycles, config edits, broken config/syntax cycles, and watch_finished.
		for index, cycle := range report.Cycles {
			assert.Positive(t, cycle.Generation, "cycle %d must report a positive generation", cycle.Cycle)
			assert.LessOrEqual(t, cycle.PreviousGeneration, cycle.Generation,
				"cycle %d previous_generation (%d) must not exceed generation (%d)",
				cycle.Cycle, cycle.PreviousGeneration, cycle.Generation)
			if index > 0 {
				assert.GreaterOrEqual(t, cycle.Generation, report.Cycles[index-1].Generation,
					"cycle %d generation (%d) must not regress below cycle %d (%d)",
					cycle.Cycle, cycle.Generation, report.Cycles[index-1].Cycle, report.Cycles[index-1].Generation)
			}
			require.NotNil(t, cycle.Summary, "cycle %d missing summary", cycle.Cycle)
			assert.Equal(t, cycle.Generation, cycle.Summary.Generation, "cycle %d summary generation mismatch", cycle.Cycle)
			for _, event := range cycle.Events {
				if event.Generation > 0 {
					assert.Equal(t, cycle.Generation, event.Generation, "cycle %d event %s generation mismatch", cycle.Cycle, event.Type)
				}
			}
		}
		assert.Equal(t, uint64(0), report.Cycles[0].PreviousGeneration, "cycle 1 previous generation")
		assert.Equal(t, uint64(1), report.Cycles[0].Generation, "cycle 1 initial generation")
		assert.Equal(t, report.Cycles[0].Generation, report.Cycles[1].PreviousGeneration, "cycle 2 previous generation")
		assert.Greater(t, report.Cycles[1].Generation, report.Cycles[0].Generation, "cycle 2 leaf edit advances generation")
		assert.Equal(t, report.Cycles[1].Generation, report.Cycles[2].PreviousGeneration, "cycle 3 previous generation")
		assert.Greater(t, report.Cycles[2].Generation, report.Cycles[1].Generation, "cycle 3 empty cycle advances generation")
		assert.Equal(t, report.Cycles[2].Generation, report.Cycles[3].PreviousGeneration, "cycle 4 previous generation")
		assert.Greater(t, report.Cycles[3].Generation, report.Cycles[2].Generation, "cycle 4 gdtest.json edit must stay monotonic across daemon session change")
		assert.Equal(t, report.Cycles[3].Generation, report.Cycles[4].PreviousGeneration, "cycle 5 previous generation")
		assert.Greater(t, report.Cycles[4].Generation, report.Cycles[3].Generation, "cycle 5 rename advances generation")
		assert.Equal(t, report.Cycles[4].Generation, report.Cycles[5].PreviousGeneration, "cycle 6 previous generation")
		assert.Greater(t, report.Cycles[5].Generation, report.Cycles[4].Generation, "cycle 6 delete advances generation")
		assert.Equal(t, report.Cycles[5].Generation, report.Cycles[6].PreviousGeneration, "cycle 7 broken config previous generation")
		assert.Equal(t, report.Cycles[5].Generation, report.Cycles[6].Generation, "cycle 7 broken config generation")
		assert.Equal(t, report.Cycles[5].Generation, report.Cycles[7].PreviousGeneration, "cycle 8 config recovery preserves last accounted generation")
		assert.Greater(t, report.Cycles[7].Generation, report.Cycles[6].Generation, "cycle 8 config recovery advances generation")
		assert.Equal(t, report.Cycles[7].Generation, report.Cycles[8].PreviousGeneration, "cycle 9 syntax error previous generation")
		assert.Greater(t, report.Cycles[8].Generation, report.Cycles[7].Generation, "cycle 9 syntax error advances generation")
		assert.Equal(t, report.Cycles[7].Generation, report.Cycles[9].PreviousGeneration, "cycle 10 recovery preserves last accounted generation")
		assert.Greater(t, report.Cycles[9].Generation, report.Cycles[8].Generation, "cycle 10 recovery advances generation")
		require.NotNil(t, report.Finished)
		assert.Equal(t, report.Cycles[len(report.Cycles)-1].Generation, report.Finished.Generation, "watch_finished generation must match latest cycle")

		// Verify exact cases executed in each key cycle.
		assert.Equal(t, []string{
			"tests/extra.test.gd::test_extra",
			"tests/inventory.test.gd::test_pack",
			"tests/math.test.gd::test_add",
		}, cycleCaseIDs(report.Cycles[0]), "cycle 1 initial")

		assert.Equal(t, []string{"tests/math.test.gd::test_add"}, cycleCaseIDs(report.Cycles[1]), "cycle 2 leaf narrowed")
		require.Len(t, report.Cycles[1].Reasons, 1)
		assert.Equal(t, "tests/math.test.gd", report.Cycles[1].Reasons[0].File)
		assert.Equal(t, "direct_dependency", report.Cycles[1].Reasons[0].Kind)
		assert.Equal(t, "src/math.gd", report.Cycles[1].Reasons[0].Changed)

		assert.Empty(t, cycleCaseIDs(report.Cycles[2]), "cycle 3 empty affected")
		assert.True(t, report.Cycles[2].Summary.Empty)

		assert.Equal(t, []string{
			"tests/extra.test.gd::test_extra",
			"tests/inventory.test.gd::test_pack",
			"tests/math.test.gd::test_add",
		}, cycleCaseIDs(report.Cycles[3]), "cycle 4 global config widening")

		assert.Contains(t, cycleCaseIDs(report.Cycles[4]), "tests/renamed.test.gd::test_extra", "cycle 5 rename")
		assert.NotContains(t, cycleCaseIDs(report.Cycles[4]), "tests/extra.test.gd::test_extra")

		assert.Equal(t, []string{
			"tests/inventory.test.gd::test_pack",
			"tests/math.test.gd::test_add",
		}, cycleCaseIDs(report.Cycles[5]), "cycle 6 delete")

		assert.Equal(t, reporter.StreamStatusError, report.Cycles[6].Status, "cycle 7 broken config")
		require.NotNil(t, report.Cycles[6].Summary.Error)
		assert.Equal(t, "config.invalid", report.Cycles[6].Summary.Error.Code)

		assert.Equal(t, []string{
			"tests/inventory.test.gd::test_pack",
			"tests/math.test.gd::test_add",
		}, cycleCaseIDs(report.Cycles[7]), "cycle 8 config recovery")

		assert.Equal(t, reporter.StreamStatusError, report.Cycles[8].Status, "cycle 9 syntax error")

		cycle10IDs := cycleCaseIDs(report.Cycles[9])
		assert.Contains(t, cycle10IDs, "tests/math.test.gd::test_add", "cycle 10 recovery tests fixed file")
		assert.Contains(t, cycle10IDs, "tests/inventory.test.gd::test_pack", "cycle 10 recovery retains edit made while broken")
	})

	t.Run("unknown dynamic load and global changes widen conservatively only within explicit scope", func(t *testing.T) {
		root := setupStreamTestProject(t, "affected-watch-scope", map[string]string{
			"src/math.gd": `extends RefCounted

static func double(value: int) -> int:
	return value * 2
`,
			"src/other.gd": `extends RefCounted

static func label() -> String:
	return "other"
`,
			"tests/unit/math.test.gd": `# @tags: unit
extends GDTest

const MathHelper := preload("res://src/math.gd")

func test_double() -> void:
	expect_equal(MathHelper.double(4), 8)
`,
			"tests/unit/dynamic.test.gd": `# @tags: unit
extends GDTest

func test_dynamic_load() -> void:
	var script_path := "res://src/" + "math.gd"
	var loaded := load(script_path)
	expect_not_null(loaded)
`,
			"tests/other/unrelated.test.gd": `# @tags: other
extends GDTest

const OtherHelper := preload("res://src/other.gd")

func test_other() -> void:
	expect_equal(OtherHelper.label(), "other")
`,
		})

		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()

		watch := startWatchSubprocess(
			t, ctx, binaryPath, env,
			"watch", "--watch-mode", "affected", "--json", "--control-stdin",
			"--request-id", "req-aff-scope", "--project", root, "--tag", "unit",
		)

		cycle1 := watch.waitCycle(ctx, 1)
		assert.Equal(t, reporter.WatchScopeInitial, cycle1.Scope)
		assert.Equal(t, reporter.StreamStatusPass, cycle1.Status)

		// Editing src/math.gd selects math.test.gd directly and widens to dynamic.test.gd,
		// while never escaping the explicit --tag unit scope into tests/other/unrelated.test.gd.
		timeoutWrite(t, filepath.Join(root, "src", "math.gd"), `extends RefCounted

static func double(value: int) -> int:
	return value + value
`)
		cycle2 := watch.waitCycle(ctx, 2)
		assert.Equal(t, reporter.WatchScopeWidened, cycle2.Scope)
		assert.True(t, cycle2.Widened)
		assert.Contains(t, cycle2.WideningReason, "unresolved dynamic load")
		assert.Equal(t, reporter.StreamStatusPass, cycle2.Status)

		// Global gdtest.json change also widens strictly within --tag unit.
		timeoutWrite(t, filepath.Join(root, "gdtest.json"), "{\"godot\":\"godot\",\"case_timeout\":\"40s\"}\n")
		cycle3 := watch.waitCycle(ctx, 3)
		assert.Equal(t, reporter.WatchScopeWidened, cycle3.Scope)
		assert.True(t, cycle3.Widened)
		assert.Equal(t, reporter.StreamStatusPass, cycle3.Status)

		exitCode := watch.cancelAndWait(ctx, "req-aff-scope")
		require.Equal(t, app.ExitCanceled, exitCode, "stderr=%s", watch.stderr.String())

		report := reporter.ConsumeWatchStream(strings.NewReader(watch.captured.String()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-aff-scope",
		})
		assert.Equal(t, reporter.StreamStateCanceled, report.State, "diagnostics=%+v", report.Diagnostics)
		require.Len(t, report.Cycles, 3)
		expectedUnit := []string{
			"tests/unit/dynamic.test.gd::test_dynamic_load",
			"tests/unit/math.test.gd::test_double",
		}
		for index, cycle := range report.Cycles {
			assert.Equal(t, expectedUnit, cycleCaseIDs(cycle), "cycle %d must never escape --tag unit scope", index+1)
		}
	})

	t.Run("rapid edits during execution converge to newest state without losing changes", func(t *testing.T) {
		root := setupStreamTestProject(t, "affected-watch-rapid", map[string]string{
			"src/gate.gd": `extends RefCounted

static func version() -> String:
	return "v1"
`,
			"src/follow.gd": `extends RefCounted

static func value() -> int:
	return 1
`,
			"tests/gate.test.gd": `extends GDTest

const Gate := preload("res://src/gate.gd")

func test_gate() -> void:
	var sentinel_path := ProjectSettings.globalize_path("res://gate_release.txt")
	var wait_error := await until(func() -> bool:
		return FileAccess.file_exists(sentinel_path)
	, 20.0, 0.02)
	expect_equal(wait_error, OK)
	expect_true(Gate.version().begins_with("v"))
`,
			"tests/follow.test.gd": `extends GDTest

const Follow := preload("res://src/follow.gd")

func test_follow() -> void:
	expect_equal(Follow.value(), 1)
`,
		})
		sentinelPath := filepath.Join(root, "gate_release.txt")
		timeoutWrite(t, sentinelPath, "open\n")

		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()

		// Use --no-daemon to prove post-cycle reconciliation converges edits made
		// mid-execution even without daemon-side stale rejection.
		watch := startWatchSubprocess(
			t, ctx, binaryPath, env,
			"watch", "--no-daemon", "--watch-mode", "affected", "--json", "--control-stdin",
			"--request-id", "req-aff-rapid", "--project", root,
		)

		cycle1 := watch.waitCycle(ctx, 1)
		assert.Equal(t, reporter.StreamStatusPass, cycle1.Status)

		// Hold Cycle 2 inside tests/gate.test.gd::test_gate.
		require.NoError(t, os.Remove(sentinelPath))
		timeoutWrite(t, filepath.Join(root, "src", "gate.gd"), `extends RefCounted

static func version() -> String:
	return "v2"
`)
		watch.waitCaseStarted(ctx, "tests/gate.test.gd::test_gate", cycle1.RunID)

		// While Cycle 2 is mid-execution, make a rapid burst of edits to follow.gd and follow.test.gd.
		timeoutWrite(t, filepath.Join(root, "src", "follow.gd"), `extends RefCounted

static func value() -> int:
	return 2
`)
		timeoutWrite(t, filepath.Join(root, "src", "follow.gd"), `extends RefCounted

static func value() -> int:
	return 3
`)
		timeoutWrite(t, filepath.Join(root, "tests", "follow.test.gd"), `extends GDTest

const Follow := preload("res://src/follow.gd")

func test_follow() -> void:
	expect_equal(Follow.value(), 3)
`)

		// Release Cycle 2; watch must immediately reconcile and run Cycle 3 for follow.
		timeoutWrite(t, sentinelPath, "release\n")
		cycle2 := watch.waitCycle(ctx, 2)
		assert.Equal(t, reporter.StreamStatusPass, cycle2.Status)

		cycle3 := watch.waitCycle(ctx, 3)
		assert.Equal(t, reporter.StreamStatusPass, cycle3.Status)

		exitCode := watch.cancelAndWait(ctx, "req-aff-rapid")
		require.Equal(t, app.ExitCanceled, exitCode, "stderr=%s", watch.stderr.String())

		report := reporter.ConsumeWatchStream(strings.NewReader(watch.captured.String()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-aff-rapid",
		})
		assert.Equal(t, reporter.StreamStateCanceled, report.State, "diagnostics=%+v", report.Diagnostics)
		require.GreaterOrEqual(t, len(report.Cycles), 3)
		assert.Equal(t, []string{"tests/gate.test.gd::test_gate"}, cycleCaseIDs(report.Cycles[1]))
		assert.Equal(t, []string{"tests/follow.test.gd::test_follow"}, cycleCaseIDs(report.Cycles[2]))
		assert.True(t, slices.Contains(report.Cycles[2].ChangedPaths, "src/follow.gd"))
		assert.True(t, slices.Contains(report.Cycles[2].ChangedPaths, "tests/follow.test.gd"))
	})

	t.Run("disappeared project emits explicit error cycle and exits 2", func(t *testing.T) {
		root := setupStreamTestProject(t, "affected-watch-missing", map[string]string{
			"tests/simple.test.gd": `extends GDTest

func test_simple() -> void:
	expect_true(true)
`,
		})

		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()

		watch := startWatchSubprocess(
			t, ctx, binaryPath, env,
			"watch", "--watch-mode", "affected", "--json", "--control-stdin",
			"--request-id", "req-aff-missing", "--project", root,
		)

		cycle1 := watch.waitCycle(ctx, 1)
		assert.Equal(t, reporter.StreamStatusPass, cycle1.Status)

		require.NoError(t, os.RemoveAll(root))
		exitCode := watch.waitExit(ctx)
		require.Equal(t, app.ExitError, exitCode, "stdout=%s\nstderr=%s", watch.captured.String(), watch.stderr.String())
		assert.NotContains(t, watch.captured.String(), root)

		report := reporter.ConsumeWatchStream(strings.NewReader(watch.captured.String()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-aff-missing",
		})
		assert.Equal(t, reporter.StreamStateError, report.State, "diagnostics=%+v", report.Diagnostics)
		assert.True(t, report.Completed)
		assert.Equal(t, app.ExitError, report.ExitCode)
		require.Len(t, report.Cycles, 2)
		assert.Equal(t, reporter.StreamStatusError, report.Cycles[1].Status)
		require.NotNil(t, report.Cycles[1].Summary.Error)
		assert.Equal(t, "watch.project_missing", report.Cycles[1].Summary.Error.Code)
		require.NotNil(t, report.Finished)
		require.NotNil(t, report.Finished.Error)
		assert.Equal(t, "watch.project_missing", report.Finished.Error.Code)
	})

	t.Run("name filter emits proven empty cycle when unrelated test dependency changes", func(t *testing.T) {
		root := setupStreamTestProject(t, "affected-watch-name", map[string]string{
			"src/math.gd": `extends RefCounted

static func add(a: int, b: int) -> int:
	return a + b
`,
			"src/other.gd": `extends RefCounted

static func value() -> int:
	return 7
`,
			"tests/math.test.gd": `extends GDTest

const MathHelper := preload("res://src/math.gd")

func test_math() -> void:
	expect_equal(MathHelper.add(1, 2), 3)
`,
			"tests/other.test.gd": `extends GDTest

const OtherHelper := preload("res://src/other.gd")

func test_other() -> void:
	expect_equal(OtherHelper.value(), 7)
`,
		})

		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()

		// Confirm `list --affected --name` stays consistent with watch/run for an unrelated dependency.
		listCommand := exec.CommandContext(ctx, binaryPath, "list", "--json", "--project", root, "--affected", "src/math.gd", "--name", "test_other")
		listCommand.Env = env
		var listStdout, listStderr bytes.Buffer
		listCommand.Stdout = &listStdout
		listCommand.Stderr = &listStderr
		require.Equal(t, app.ExitOK, exitCodeFromWait(t, listCommand.Run()), "stderr=%s", listStderr.String())
		listDocument, err := model.DecodeList(listStdout.Bytes())
		require.NoError(t, err)
		assert.Equal(t, model.ListStatusOK, listDocument.Status)
		assert.Empty(t, listDocument.Files)

		watch := startWatchSubprocess(
			t, ctx, binaryPath, env,
			"watch", "--watch-mode", "affected", "--name", "test_other", "--json", "--control-stdin",
			"--request-id", "req-aff-name", "--project", root,
		)

		// Cycle 1: initial run executes only test_other.
		cycle1 := watch.waitCycle(ctx, 1)
		assert.Equal(t, reporter.WatchScopeInitial, cycle1.Scope)
		assert.Equal(t, reporter.StreamStatusPass, cycle1.Status)
		assert.Equal(t, uint64(1), cycle1.Generation)

		// Cycle 2: editing src/math.gd only affects tests/math.test.gd, which does not match
		// --name test_other; watch must emit a proven empty cycle (exit 0) and stay live.
		timeoutWrite(t, filepath.Join(root, "src", "math.gd"), `extends RefCounted

static func add(a: int, b: int) -> int:
	return a + b + 0
`)
		cycle2 := watch.waitCycle(ctx, 2)
		assert.Equal(t, reporter.WatchScopeEmpty, cycle2.Scope)
		assert.Equal(t, reporter.StreamStatusEmpty, cycle2.Status)
		require.NotNil(t, cycle2.ExitCode)
		assert.Equal(t, app.ExitOK, *cycle2.ExitCode)
		assert.Equal(t, []string{"src/math.gd"}, cycle2.ChangedPaths)
		assert.Equal(t, cycle1.Generation, cycle2.PreviousGeneration)
		assert.Greater(t, cycle2.Generation, cycle1.Generation)

		// Cycle 3: editing src/other.gd runs test_other with accounted generation advanced from Cycle 2.
		timeoutWrite(t, filepath.Join(root, "src", "other.gd"), `extends RefCounted

static func value() -> int:
	return 7 + 0
`)
		cycle3 := watch.waitCycle(ctx, 3)
		assert.Equal(t, reporter.WatchScopeAffected, cycle3.Scope)
		assert.Equal(t, reporter.StreamStatusPass, cycle3.Status)
		assert.Equal(t, []string{"src/other.gd"}, cycle3.ChangedPaths)
		assert.Equal(t, cycle2.Generation, cycle3.PreviousGeneration)
		assert.Greater(t, cycle3.Generation, cycle2.Generation)

		exitCode := watch.cancelAndWait(ctx, "req-aff-name")
		require.Equal(t, app.ExitCanceled, exitCode, "stderr=%s", watch.stderr.String())

		report := reporter.ConsumeWatchStream(strings.NewReader(watch.captured.String()), reporter.StreamConsumerOptions{
			ExpectedRequestID: "req-aff-name",
		})
		assert.Equal(t, reporter.StreamStateCanceled, report.State, "diagnostics=%+v", report.Diagnostics)
		assert.True(t, report.Completed)
		require.Len(t, report.Cycles, 3)
		assert.Equal(t, []string{"tests/other.test.gd::test_other"}, cycleCaseIDs(report.Cycles[0]))
		assert.Empty(t, cycleCaseIDs(report.Cycles[1]))
		assert.True(t, report.Cycles[1].Summary.Empty)
		assert.Equal(t, []string{"tests/other.test.gd::test_other"}, cycleCaseIDs(report.Cycles[2]))
		require.NotNil(t, report.Finished)
		assert.Equal(t, cycle3.Generation, report.Finished.Generation)
	})
}

func TestEditor1CLIContractsEndToEnd(t *testing.T) {
	requireGodot(t, "Editor 1 CLI contracts end-to-end verification")

	binaryPath := buildGDTestSubprocessBinary(t)
	env := testhome.Environment(t)
	t.Cleanup(func() { stopIsolatedDaemon(binaryPath, env) })

	root := setupStreamTestProject(t, "editor1-contract-sample", map[string]string{
		"gdtest.json": `{
  "godot": "godot",
  "case_timeout": "30s",
  "profiles": {
    "Quick checks": {
      "description": "Fast smoke tests excluding slow cases",
      "tags": ["smoke"],
      "exclude_tags": ["slow"],
      "tag_match": "any"
    },
    "Combat suite": {
      "description": "Inventory weapons melee coverage",
      "suites": ["Inventory::Weapons"]
    }
  }
}
`,
		"src/weapons.gd": `extends RefCounted

static func sword_damage() -> int:
	return 15
`,
		"src/armor.gd": `extends RefCounted

static func shield_block() -> int:
	return 8
`,
		"tests/items/inventory.test.gd": `# @tags: items
extends GDTest

const Weapons := preload("res://src/weapons.gd")
const Armor := preload("res://src/armor.gd")

func get_suite_name() -> String:
	return "Inventory"

func suite() -> void:
	define("Weapons", func() -> void:
		test("sword deals damage", func() -> void:
			expect_equal(Weapons.sword_damage(), 15)
		, false, 0.0, ["smoke", "combat"])
		test("heavy axe is slow", func() -> void:
			expect_equal(Weapons.sword_damage() * 2, 30)
		, false, 0.0, ["smoke", "slow"])
	, false, 0.0, ["weapons"])
	define("Armor", func() -> void:
		test("shield blocks", func() -> void:
			expect_equal(Armor.shield_block(), 8)
		, false, 0.0, ["defense"])
	)
`,
	})

	runCLI := func(stdinText string, arguments ...string) (int, []byte, string) {
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		defer cancel()
		command := exec.CommandContext(ctx, binaryPath, arguments...)
		command.Env = env
		if stdinText != "" {
			command.Stdin = strings.NewReader(stdinText)
		}
		var stdout, stderr bytes.Buffer
		command.Stdout = &stdout
		command.Stderr = &stderr
		code := exitCodeFromWait(t, command.Run())
		return code, stdout.Bytes(), stderr.String()
	}

	// 1. Versioned machine-readable discovery (`gdtest list --json`).
	code, listBytes, listErr := runCLI("", "list", "--json", "--project", root)
	require.Equal(t, app.ExitOK, code, "stderr=%s", listErr)
	listDoc, err := model.DecodeList(listBytes)
	require.NoError(t, err)
	assert.Equal(t, model.ListSchemaVersion, listDoc.SchemaVersion)
	assert.Equal(t, model.ListStatusOK, listDoc.Status)
	assert.NotEmpty(t, listDoc.ContentFingerprint)
	require.Len(t, listDoc.Files, 1)
	assert.Equal(t, "Inventory", listDoc.Files[0].Suite.Name)
	assert.Equal(t, []string{"items"}, listDoc.Files[0].Suite.Tags)
	require.Len(t, listDoc.Files[0].Cases, 3)

	var weaponsSuiteID string
	for _, testCase := range listDoc.Files[0].Cases {
		if testCase.Name == "sword deals damage" {
			assert.Equal(t, []string{"items", "weapons", "smoke", "combat"}, testCase.Tags)
			require.Len(t, testCase.Suites, 1)
			weaponsSuiteID = listDoc.Files[0].Path + "::" + testCase.Suites[0].ID
		}
	}
	require.NotEmpty(t, weaponsSuiteID)

	// 2. Suite selection (`--suite`, `--suite-id`) + tag filtering (`--tag`, `--exclude-tag`, `--tag-match all`).
	code, runBytes, runErr := runCLI(
		"", "run", "--json", "--request-id", "req-e1-suite-tag", "--project", root,
		"--suite-id", weaponsSuiteID, "--tag", "smoke", "--tag", "combat", "--tag-match", "all", "--exclude-tag", "slow",
	)
	require.Equal(t, app.ExitOK, code, "stderr=%s", runErr)
	runReport := reporter.ConsumeRunStream(bytes.NewReader(runBytes), reporter.StreamConsumerOptions{
		ExpectedRequestID: "req-e1-suite-tag",
	})
	assert.Equal(t, reporter.StreamStateSuccess, runReport.State, "diagnostics=%+v", runReport.Diagnostics)
	require.Equal(t, 1, runReport.Summary.Summary.Passed)
	assert.Equal(t, "sword deals damage", runReport.Summary.Summary.Cases[0].Name)

	// 3. Profiles enumeration (`gdtest profiles --json`) and execution (`--profile "Quick checks"`).
	code, profilesBytes, profilesErr := runCLI("", "profiles", "--json", "--project", root)
	require.Equal(t, app.ExitOK, code, "stderr=%s", profilesErr)
	var profilesDoc struct {
		SchemaVersion int    `json:"schema_version"`
		Status        string `json:"status"`
		Profiles      []struct {
			Name string `json:"name"`
		} `json:"profiles"`
	}
	require.NoError(t, json.Unmarshal(profilesBytes, &profilesDoc))
	assert.Equal(t, 1, profilesDoc.SchemaVersion)
	assert.Equal(t, "ok", profilesDoc.Status)
	require.Len(t, profilesDoc.Profiles, 2)

	code, profileRunBytes, profileRunErr := runCLI(
		"", "run", "--json", "--request-id", "req-e1-profile", "--project", root,
		"--profile", "Quick checks",
	)
	require.Equal(t, app.ExitOK, code, "stderr=%s", profileRunErr)
	profileRunReport := reporter.ConsumeRunStream(bytes.NewReader(profileRunBytes), reporter.StreamConsumerOptions{
		ExpectedRequestID: "req-e1-profile",
	})
	assert.Equal(t, reporter.StreamStateSuccess, profileRunReport.State)
	require.Equal(t, 1, profileRunReport.Summary.Summary.Passed)
	assert.Equal(t, "sword deals damage", profileRunReport.Summary.Summary.Cases[0].Name)

	// 4. Config inspection, validation, and atomic optimistic-concurrency patching (`gdtest config`).
	code, showBytes, showErr := runCLI("", "config", "show", "--json", "--project", root)
	require.Equal(t, app.ExitOK, code, "stderr=%s", showErr)
	var showDoc struct {
		Status      string `json:"status"`
		ProjectFile struct {
			Exists   bool   `json:"exists"`
			Revision string `json:"revision"`
		} `json:"project_file"`
		Effective struct {
			CaseTimeout string `json:"case_timeout"`
		} `json:"effective"`
		Sources map[string]string `json:"sources"`
	}
	require.NoError(t, json.Unmarshal(showBytes, &showDoc))
	assert.Equal(t, "ok", showDoc.Status)
	assert.True(t, showDoc.ProjectFile.Exists)
	assert.Equal(t, "30s", showDoc.Effective.CaseTimeout)
	assert.Equal(t, "project", showDoc.Sources["case_timeout"])

	// Validate invalid candidate via --stdin fails closed with exit 2.
	code, invalidValidateBytes, _ := runCLI(`{"unknown_setting":true}`, "config", "validate", "--stdin", "--json", "--project", root)
	require.Equal(t, app.ExitError, code, "stdout=%s", string(invalidValidateBytes))

	// Dry-run and real apply with expected_revision, plus idempotent re-apply.
	patch := `{"expected_revision":"` + showDoc.ProjectFile.Revision + `","set":{"case_timeout":"45s"}}`
	code, dryBytes, dryErr := runCLI("", "config", "apply", "--dry-run", "--json", "--project", root, "--patch", patch)
	require.Equal(t, app.ExitOK, code, "stderr=%s", dryErr)
	var applyDoc struct {
		Status       string `json:"status"`
		DryRun       bool   `json:"dry_run"`
		Applied      bool   `json:"applied"`
		Changed      bool   `json:"changed"`
		NextRevision string `json:"next_revision"`
	}
	require.NoError(t, json.Unmarshal(dryBytes, &applyDoc))
	assert.True(t, applyDoc.DryRun)
	assert.False(t, applyDoc.Applied)
	assert.True(t, applyDoc.Changed)

	code, applyBytes, applyErr := runCLI("", "config", "apply", "--json", "--project", root, "--patch", patch)
	require.Equal(t, app.ExitOK, code, "stderr=%s", applyErr)
	require.NoError(t, json.Unmarshal(applyBytes, &applyDoc))
	assert.True(t, applyDoc.Applied)
	assert.True(t, applyDoc.Changed)

	// Re-applying with stale revision fails closed; re-applying with current revision is an idempotent no-op.
	code, _, _ = runCLI("", "config", "apply", "--json", "--project", root, "--patch", patch)
	require.Equal(t, app.ExitError, code)

	idempotentPatch := `{"expected_revision":"` + applyDoc.NextRevision + `","set":{"case_timeout":"45s"}}`
	code, idempotentBytes, idempotentErr := runCLI("", "config", "apply", "--json", "--project", root, "--patch", idempotentPatch)
	require.Equal(t, app.ExitOK, code, "stderr=%s", idempotentErr)
	require.NoError(t, json.Unmarshal(idempotentBytes, &applyDoc))
	assert.True(t, applyDoc.Applied)
	assert.False(t, applyDoc.Changed)

	// 5. Reconciled affected watch with --profile and --control-stdin clean stop.
	watchCtx, watchCancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer watchCancel()
	watch := startWatchSubprocess(
		t, watchCtx, binaryPath, env,
		"watch", "--watch-mode", "affected", "--json", "--control-stdin",
		"--request-id", "req-e1-watch", "--project", root, "--profile", "Quick checks",
	)
	cycle1 := watch.waitCycle(watchCtx, 1)
	assert.Equal(t, reporter.WatchScopeInitial, cycle1.Scope)
	assert.Equal(t, reporter.StreamStatusPass, cycle1.Status)

	timeoutWrite(t, filepath.Join(root, "src", "weapons.gd"), `extends RefCounted

static func sword_damage() -> int:
	return 15 + 0
`)
	cycle2 := watch.waitCycle(watchCtx, 2)
	assert.Equal(t, reporter.WatchScopeAffected, cycle2.Scope)
	assert.Equal(t, []string{"src/weapons.gd"}, cycle2.ChangedPaths)
	assert.Equal(t, reporter.StreamStatusPass, cycle2.Status)

	// Stop cleanly via --control-stdin.
	watchExit := watch.cancelAndWait(watchCtx, "req-e1-watch")
	require.Equal(t, app.ExitCanceled, watchExit, "stderr=%s", watch.stderr.String())
	watchReport := reporter.ConsumeWatchStream(strings.NewReader(watch.captured.String()), reporter.StreamConsumerOptions{
		ExpectedRequestID: "req-e1-watch",
	})
	assert.Equal(t, reporter.StreamStateCanceled, watchReport.State, "diagnostics=%+v", watchReport.Diagnostics)
	require.Len(t, watchReport.Cycles, 2)
	assert.Equal(t, 1, watchReport.Cycles[1].Summary.Summary.Passed)
}
