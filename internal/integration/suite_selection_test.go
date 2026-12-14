package integration_test

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/selection"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

type watchHookBuffer struct {
	mu     sync.Mutex
	buffer bytes.Buffer
	onLine func(line string)
}

func (w *watchHookBuffer) Write(data []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	written, err := w.buffer.Write(data)
	if w.onLine != nil {
		for _, line := range strings.Split(string(data), "\n") {
			if strings.TrimSpace(line) != "" {
				w.onLine(line)
			}
		}
	}
	return written, err
}

func (w *watchHookBuffer) String() string {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.buffer.String()
}

func runListCommand(t *testing.T, root string, arguments ...string) (int, string, string) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	var stdout, stderr bytes.Buffer
	full := append([]string{"list", "--no-daemon", "--project", root}, arguments...)
	code := app.Run(ctx, full, app.IO{Out: &stdout, Err: &stderr})
	return code, stdout.String(), stderr.String()
}

func runWatchOnceJSON(t *testing.T, root string, arguments ...string) (int, []decodedJSONEvent, string) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	var stdout bytes.Buffer
	stderr := &watchHookBuffer{
		onLine: func(line string) {
			if strings.Contains(line, "watching generation") {
				cancel()
			}
		},
	}
	full := append([]string{"watch", "--no-daemon", "--json", "--project", root}, arguments...)
	code := app.Run(ctx, full, app.IO{Out: &stdout, Err: stderr})
	return code, decodeJSONLines(t, stdout.Bytes()), stderr.String()
}

func decodeJSONLines(t *testing.T, data []byte) []decodedJSONEvent {
	t.Helper()
	var events []decodedJSONEvent
	for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		var event decodedJSONEvent
		require.NoError(t, json.Unmarshal([]byte(line), &event), "line=%q", line)
		events = append(events, event)
	}
	return events
}

func TestSuiteSelectionRootNestedDisambiguationOverlapAndDirectoryBoundary(t *testing.T) {
	requireGodot(t, "suite selection integration test")

	workspace := t.TempDir()
	root := filepath.Join(workspace, "project")
	linkedTarget := filepath.Join(workspace, "linked_tree")
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n\n[application]\nconfig/name=\"suite-selection\"\n")
	timeoutWrite(t, filepath.Join(root, "gdtest.json"), `{"godot":"godot","linked_roots":["shared_link"]}`+"\n")
	require.NoError(t, gdtest.InstallRuntime(root))

	timeoutWrite(t, filepath.Join(root, "src/weapons.gd"), "extends RefCounted\nfunc power() -> int:\n\treturn 5\n")
	timeoutWrite(t, filepath.Join(root, "README.md"), "documentation only\n")

	timeoutWrite(t, filepath.Join(root, "tests/items/inventory.test.gd"), `extends GDTest

const WEAPONS = preload("res://src/weapons.gd")

func get_suite_name() -> String:
	return "Inventory"

func suite() -> void:
	test("root dynamic", func() -> void:
		expect_true(true)
	)
	define("Weapons", func() -> void:
		test("sword", func() -> void:
			expect_equal(WEAPONS.new().power(), 5)
		)
		define("Melee", func() -> void:
			test_only("dagger", func() -> void:
				expect_true(true)
			)
		)
	)
	define("Armor", func() -> void:
		test("shield", func() -> void:
			expect_true(true)
		)
	)

func test_root_weight() -> void:
	expect_true(true)
`)

	timeoutWrite(t, filepath.Join(root, "tests/items/shared.test.gd"), `extends GDTest

func get_suite_name() -> String:
	return "Shared"

func suite() -> void:
	define("Edge", func() -> void:
		test("first edge", func() -> void:
			expect_true(true)
		)
	)
	define("Edge", func() -> void:
		test("second edge", func() -> void:
			expect_true(true)
		)
	)
`)

	timeoutWrite(t, filepath.Join(root, "tests/items/special.test.gd"), `extends GDTest

func get_suite_name() -> String:
	return "Items, A::B\\C"

func suite() -> void:
	define("edge:case", func() -> void:
		test("escaped ok", func() -> void:
			expect_true(true)
		)
	)
`)

	timeoutWrite(t, filepath.Join(root, "tests/items/default_root.test.gd"), `extends GDTest

func suite() -> void:
	define("Subgroup", func() -> void:
		test("default path root", func() -> void:
			expect_true(true)
		)
	)

func test_default_method() -> void:
	expect_true(true)
`)

	timeoutWrite(t, filepath.Join(root, "tests/items_old/shared.test.gd"), `extends GDTest

func get_suite_name() -> String:
	return "Shared"

func test_legacy() -> void:
	expect_true(true)
`)

	timeoutWrite(t, filepath.Join(linkedTarget, "linked.test.gd"), `extends GDTest

func get_suite_name() -> String:
	return "LinkedSuite"

func suite() -> void:
	define("Nested", func() -> void:
		test("linked nested case", func() -> void:
			expect_true(true)
		)
	)

func test_linked_root() -> void:
	expect_true(true)
`)
	if err := os.Symlink(filepath.Join("..", "linked_tree"), filepath.Join(root, "shared_link")); err != nil {
		t.Skipf("symbolic links unavailable: %v", err)
	}

	bootstrapWorktree(t, root)

	// Discover full tree with `list --json` and derive exact machine suite IDs from it.
	code, fullJSON, fullStderr := runListCommand(t, root, "--json")
	require.Equal(t, app.ExitOK, code, "stdout=%q stderr=%q", fullJSON, fullStderr)
	assert.Empty(t, fullStderr)
	assert.NotContains(t, fullJSON, workspace)
	fullDoc, err := model.DecodeList([]byte(fullJSON))
	require.NoError(t, err)

	var weaponsSuiteID, meleeSuiteID, secondEdgeSuiteID, linkedNestedSuiteID string
	for _, file := range fullDoc.Files {
		for _, testCase := range file.Cases {
			for _, suite := range testCase.Suites {
				machineID := selection.FormatSuiteID(file.Path, suite.ID)
				if file.Path == "tests/items/inventory.test.gd" && suite.Name == "Weapons" {
					weaponsSuiteID = machineID
				}
				if file.Path == "tests/items/inventory.test.gd" && suite.Name == "Melee" {
					meleeSuiteID = machineID
				}
				if file.Path == "tests/items/shared.test.gd" && suite.Name == "Edge" && testCase.Name == "second edge" {
					secondEdgeSuiteID = machineID
				}
				if file.Path == "shared_link/linked.test.gd" && suite.Name == "Nested" {
					linkedNestedSuiteID = machineID
				}
			}
		}
	}
	require.NotEmpty(t, weaponsSuiteID)
	require.NotEmpty(t, meleeSuiteID)
	require.NotEmpty(t, secondEdgeSuiteID)
	require.NotEmpty(t, linkedNestedSuiteID)

	t.Run("root includes descendants and nested excludes siblings and direct parent cases", func(t *testing.T) {
		code, rootPlain, stderr := runListCommand(t, root, "--suite", "Inventory")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		rootIDs := splitNonEmptyLines(rootPlain)
		require.Len(t, rootIDs, 5)
		assert.Contains(t, rootIDs, "tests/items/inventory.test.gd::test_root_weight")

		code, weaponsPlain, stderr := runListCommand(t, root, "--suite", "Inventory::Weapons")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		weaponsIDs := splitNonEmptyLines(weaponsPlain)
		require.Len(t, weaponsIDs, 2)
		for _, id := range weaponsIDs {
			assert.Contains(t, id, "Weapons")
			assert.NotContains(t, id, "Armor")
			assert.NotContains(t, id, "test_root_weight")
			assert.NotContains(t, id, "root%20dynamic")
		}

		code, meleePlain, stderr := runListCommand(t, root, "--suite", "Inventory::Weapons::Melee")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		meleeIDs := splitNonEmptyLines(meleePlain)
		require.Len(t, meleeIDs, 1)
		assert.Contains(t, meleeIDs[0], "dagger")
	})

	t.Run("escaped display names and default file-path root names work cleanly", func(t *testing.T) {
		escaped := selection.FormatSuiteDisplayPath([]string{`Items, A::B\C`, "edge:case"})
		code, specialPlain, stderr := runListCommand(t, root, "--suite", escaped)
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		assert.Len(t, splitNonEmptyLines(specialPlain), 1)

		code, defaultNested, stderr := runListCommand(t, root, "--suite", "tests/items/default_root.test.gd::Subgroup")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		assert.Len(t, splitNonEmptyLines(defaultNested), 1)
		assert.NotContains(t, defaultNested, "test_default_method")

		code, defaultRoot, stderr := runListCommand(t, root, "--suite", "tests/items/default_root.test.gd")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		assert.Len(t, splitNonEmptyLines(defaultRoot), 2)
	})

	t.Run("directory boundary excludes items_old and overlapping selectors deduplicate in source order", func(t *testing.T) {
		code, dirPlain, stderr := runListCommand(t, root, "tests/items/")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		dirIDs := splitNonEmptyLines(dirPlain)
		require.NotEmpty(t, dirIDs)
		for _, id := range dirIDs {
			assert.True(t, strings.HasPrefix(id, "tests/items/"), "unexpected path outside tests/items/: %s", id)
			assert.NotContains(t, id, "tests/items_old/")
		}

		code, overlappedPlain, stderr := runListCommand(
			t, root,
			"tests/items/",
			"tests/items/inventory.test.gd",
			"--suite", "Inventory::Armor",
			"--suite", "Inventory::Weapons",
			"--suite-id", weaponsSuiteID,
			"--suite-id", meleeSuiteID,
		)
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		overlappedIDs := splitNonEmptyLines(overlappedPlain)
		require.Len(t, overlappedIDs, 3, "Weapons (2) union Armor (1) with overlapping selectors must emit 3 unique IDs")
		assert.Contains(t, overlappedIDs[0], "sword")
		assert.Contains(t, overlappedIDs[1], "dagger")
		assert.Contains(t, overlappedIDs[2], "shield")
	})

	t.Run("ambiguous display paths fail closed and recover cleanly with suite-id or directory scope", func(t *testing.T) {
		// Ambiguous across files fails closed in list --json and reports both candidates.
		code, ambiguousJSON, ambiguousStderr := runListCommand(t, root, "--json", "--suite", "Shared")
		require.Equal(t, app.ExitError, code)
		assert.Empty(t, ambiguousStderr)
		ambiguousDoc, decodeErr := model.DecodeList([]byte(ambiguousJSON))
		require.NoError(t, decodeErr)
		assert.Equal(t, model.ListStatusError, ambiguousDoc.Status)
		assert.Empty(t, ambiguousDoc.Files)
		require.Len(t, ambiguousDoc.Diagnostics, 1)
		assert.Equal(t, "selection.invalid", ambiguousDoc.Diagnostics[0].Code)
		assert.Contains(t, ambiguousDoc.Diagnostics[0].Message, "tests/items/shared.test.gd")
		assert.Contains(t, ambiguousDoc.Diagnostics[0].Message, "tests/items_old/shared.test.gd")

		// Narrowing to tests/items/ disambiguates root "Shared", while sibling "Shared::Edge" remains ambiguous.
		code, scopedPlain, scopedStderr := runListCommand(t, root, "tests/items/", "--suite", "Shared")
		require.Equal(t, app.ExitOK, code, "stderr=%q", scopedStderr)
		assert.Len(t, splitNonEmptyLines(scopedPlain), 2)

		code, siblingErrOut, siblingErrDiag := runCLITerminal(t, root, "tests/items/", "--suite", "Shared::Edge")
		require.Equal(t, app.ExitError, code, "stdout=%q", siblingErrOut)
		assert.Contains(t, siblingErrDiag, "tests/items/shared.test.gd::Edge@0")
		assert.Contains(t, siblingErrDiag, "tests/items/shared.test.gd::Edge@1")

		// Retry with disambiguated machine suite-id twice: succeeds idempotently with no duplicate cases.
		firstCode, firstEvents, firstDiag := runCLIJSON(t, root, "--suite-id", secondEdgeSuiteID)
		require.Equal(t, app.ExitOK, firstCode, "diag=%q", firstDiag)
		firstIDs := caseFinishOrder(t, firstEvents)
		require.Len(t, firstIDs, 1)
		assert.Contains(t, firstIDs[0], "second")

		secondCode, secondEvents, secondDiag := runCLIJSON(t, root, "--suite-id", secondEdgeSuiteID)
		require.Equal(t, app.ExitOK, secondCode, "diag=%q", secondDiag)
		assert.Equal(t, firstIDs, caseFinishOrder(t, secondEvents))
	})

	t.Run("unknown suite fails closed unless allow-empty", func(t *testing.T) {
		code, _, diag := runCLITerminal(t, root, "--suite", "DoesNotExist")
		require.Equal(t, app.ExitError, code)
		assert.Contains(t, diag, "unknown suite selector(s): DoesNotExist")

		code, output, diag := runCLITerminal(t, root, "--allow-empty", "--suite", "DoesNotExist")
		require.Equal(t, app.ExitOK, code, "diag=%q", diag)
		assert.Contains(t, output, "No tests selected")
	})

	t.Run("linked root suite selection uses logical paths across list run and watch", func(t *testing.T) {
		code, listOut, listErr := runListCommand(t, root, "--suite-id", linkedNestedSuiteID)
		require.Equal(t, app.ExitOK, code, "stderr=%q", listErr)
		listed := splitNonEmptyLines(listOut)
		require.Len(t, listed, 1)
		assert.True(t, strings.HasPrefix(listed[0], "shared_link/linked.test.gd::"))

		runCode, runEvents, runDiag := runCLIJSON(t, root, "--suite", "LinkedSuite::Nested")
		require.Equal(t, app.ExitOK, runCode, "diag=%q", runDiag)
		assert.Equal(t, listed, caseFinishOrder(t, runEvents))

		watchCode, watchEvents, watchDiag := runWatchOnceJSON(t, root, "--suite-id", linkedNestedSuiteID)
		require.Equal(t, app.ExitCanceled, watchCode, "diag=%q", watchDiag)
		assert.Equal(t, listed, caseFinishOrder(t, watchEvents))
	})

	t.Run("focus and affected parity across list run and watch", func(t *testing.T) {
		// --only auto: list, run, and watch agree on the single focused case in Inventory.
		code, listAuto, listErr := runListCommand(t, root, "--only", "auto", "--suite", "Inventory")
		require.Equal(t, app.ExitOK, code, "stderr=%q", listErr)
		autoIDs := splitNonEmptyLines(listAuto)
		require.Len(t, autoIDs, 1)
		assert.Contains(t, autoIDs[0], "dagger")

		runCode, runAutoEvents, runDiag := runCLIJSON(t, root, "--only", "auto", "--suite", "Inventory")
		require.Equal(t, app.ExitOK, runCode, "diag=%q", runDiag)
		assert.Equal(t, autoIDs, caseFinishOrder(t, runAutoEvents))

		watchCode, watchAutoEvents, watchDiag := runWatchOnceJSON(t, root, "--only", "auto", "--suite", "Inventory")
		require.Equal(t, app.ExitCanceled, watchCode, "diag=%q", watchDiag)
		assert.Equal(t, autoIDs, caseFinishOrder(t, watchAutoEvents))

		// --only ignore: list, run, and watch all include all 5 Inventory cases.
		code, listIgnore, listErr := runListCommand(t, root, "--only", "ignore", "--suite", "Inventory")
		require.Equal(t, app.ExitOK, code, "stderr=%q", listErr)
		ignoreIDs := splitNonEmptyLines(listIgnore)
		require.Len(t, ignoreIDs, 5)

		runCode, runIgnoreEvents, runDiag := runCLIJSON(t, root, "--only", "ignore", "--suite", "Inventory")
		require.Equal(t, app.ExitOK, runCode, "diag=%q", runDiag)
		assert.Equal(t, ignoreIDs, caseFinishOrder(t, runIgnoreEvents))

		watchCode, watchIgnoreEvents, watchDiag := runWatchOnceJSON(t, root, "--only", "ignore", "--suite", "Inventory")
		require.Equal(t, app.ExitCanceled, watchCode, "diag=%q", watchDiag)
		assert.Equal(t, ignoreIDs, caseFinishOrder(t, watchIgnoreEvents))

		// --only forbid fails on Inventory (which has focus) and succeeds on Inventory::Armor (no focus).
		code, forbidJSON, _ := runListCommand(t, root, "--json", "--only", "forbid", "--suite", "Inventory")
		require.Equal(t, app.ExitError, code)
		forbidDoc, decodeErr := model.DecodeList([]byte(forbidJSON))
		require.NoError(t, decodeErr)
		assert.Equal(t, model.ListStatusError, forbidDoc.Status)
		assert.Contains(t, forbidDoc.Diagnostics[0].Message, "focused tests are forbidden by only mode")

		runCode, _, _ = runCLIJSON(t, root, "--only", "forbid", "--suite", "Inventory")
		require.Equal(t, app.ExitError, runCode)

		watchCode, _, _ = runWatchOnceJSON(t, root, "--only", "forbid", "--suite", "Inventory")
		require.Equal(t, app.ExitError, watchCode)

		code, armorForbid, stderr := runListCommand(t, root, "--only", "forbid", "--suite", "Inventory::Armor")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		assert.Len(t, splitNonEmptyLines(armorForbid), 1)

		// --only require fails on Inventory::Armor (no focus) identically in list, run, and watch.
		code, _, requireStderr := runListCommand(t, root, "--only", "require", "--suite", "Inventory::Armor")
		require.Equal(t, app.ExitError, code)
		assert.Contains(t, requireStderr, "only mode requires at least one focused selected case")

		runCode, _, _ = runCLIJSON(t, root, "--only", "require", "--suite", "Inventory::Armor")
		require.Equal(t, app.ExitError, runCode)

		watchCode, _, _ = runWatchOnceJSON(t, root, "--only", "require", "--suite", "Inventory::Armor")
		require.Equal(t, app.ExitError, watchCode)

		// --affected intersection: non-empty matches Inventory::Weapons, empty succeeds everywhere.
		code, affectedList, stderr := runListCommand(
			t, root, "--only", "ignore", "--suite", "Inventory::Weapons", "--affected", "src/weapons.gd",
		)
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		affectedIDs := splitNonEmptyLines(affectedList)
		require.Len(t, affectedIDs, 2)

		runCode, affectedRunEvents, runDiag := runCLIJSON(
			t, root, "--only", "ignore", "--suite", "Inventory::Weapons", "--affected", "src/weapons.gd",
		)
		require.Equal(t, app.ExitOK, runCode, "diag=%q", runDiag)
		assert.Equal(t, affectedIDs, caseFinishOrder(t, affectedRunEvents))

		// Empty affected set (global README.md and unaffected suite LinkedSuite) succeeds cleanly.
		for _, affectedArgs := range [][]string{
			{"--suite", "Inventory::Weapons", "--affected", "README.md"},
			{"--suite", "LinkedSuite", "--affected", "src/weapons.gd"},
		} {
			code, emptyListJSON, stderr := runListCommand(t, root, append([]string{"--json"}, affectedArgs...)...)
			require.Equal(t, app.ExitOK, code, "args=%v stderr=%q", affectedArgs, stderr)
			emptyDoc, decodeErr := model.DecodeList([]byte(emptyListJSON))
			require.NoError(t, decodeErr)
			assert.Equal(t, model.ListStatusOK, emptyDoc.Status)
			assert.Empty(t, emptyDoc.Files)

			runCode, emptyRunOut, runDiag := runCLITerminal(t, root, affectedArgs...)
			require.Equal(t, app.ExitOK, runCode, "args=%v diag=%q", affectedArgs, runDiag)
			assert.Contains(t, emptyRunOut, "no tests were affected")

			watchCode, _, watchDiag := runWatchOnceJSON(t, root, affectedArgs...)
			require.Equal(t, app.ExitCanceled, watchCode, "args=%v diag=%q", affectedArgs, watchDiag)
		}
	})
}

func TestSuiteSelectionMatchesAcrossAllPartitionModesAndWatchRerun(t *testing.T) {
	requireGodot(t, "suite selection partition and watch test")

	root := setupPartitionedProject(t, "")

	// Baseline list for nested suite "Partitioning::Alpha" (30 cases, exceeding shard threshold 16).
	code, alphaList, listErr := runListCommand(t, root, "--suite", "Partitioning::Alpha")
	require.Equal(t, app.ExitOK, code, "stderr=%q", listErr)
	alphaIDs := splitNonEmptyLines(alphaList)
	require.Len(t, alphaIDs, 30)

	// Union of both suites equals all 36 cases and exercises suite-mode sharding.
	code, unionList, listErr := runListCommand(t, root, "--suite", "Partitioning::Alpha", "--suite", "Partitioning::Beta")
	require.Equal(t, app.ExitOK, code, "stderr=%q", listErr)
	unionIDs := splitNonEmptyLines(unionList)
	require.Len(t, unionIDs, 36)

	for _, partitionMode := range []string{"file", "suite", "case"} {
		t.Run("partition "+partitionMode, func(t *testing.T) {
			runCode, alphaEvents, diag := runCLIJSON(
				t, root, "--partition", partitionMode, "--jobs", "2", "--suite", "Partitioning::Alpha",
			)
			require.Equal(t, app.ExitOK, runCode, "diag=%q", diag)
			assert.Equal(t, alphaIDs, caseFinishOrder(t, alphaEvents))

			runCode, unionEvents, diag := runCLIJSON(
				t, root, "--partition", partitionMode, "--jobs", "2",
				"--suite", "Partitioning::Alpha", "--suite", "Partitioning::Beta",
			)
			require.Equal(t, app.ExitOK, runCode, "diag=%q", diag)
			assert.Equal(t, unionIDs, caseFinishOrder(t, unionEvents))
		})
	}

	// Watch executes the exact suite selection on initial run and after a source change.
	watchCtx, cancelWatch := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancelWatch()
	var watchStdout bytes.Buffer
	var edited sync.Once
	watchStderr := &watchHookBuffer{
		onLine: func(line string) {
			if strings.Contains(line, "watching generation 1") {
				edited.Do(func() {
					// Append a harmless comment to bump generation while preserving suite cases.
					testPath := filepath.Join(root, "tests/big.test.gd")
					data, readErr := os.ReadFile(testPath)
					if readErr == nil {
						_ = os.WriteFile(testPath, append(data, []byte("\n# touched\n")...), 0o600)
					}
				})
			}
			if strings.Contains(line, "watching generation 2") {
				cancelWatch()
			}
		},
	}
	watchCode := app.Run(watchCtx, []string{
		"watch", "--no-daemon", "--json", "--partition", "case", "--jobs", "2",
		"--project", root, "--suite", "Partitioning::Beta",
	}, app.IO{Out: &watchStdout, Err: watchStderr})
	require.Equal(t, app.ExitCanceled, watchCode, "stderr=%q", watchStderr.String())

	events := decodeJSONLines(t, watchStdout.Bytes())
	finishedIDs := caseFinishOrder(t, events)
	code, betaList, listErr := runListCommand(t, root, "--suite", "Partitioning::Beta")
	require.Equal(t, app.ExitOK, code, "stderr=%q", listErr)
	betaIDs := splitNonEmptyLines(betaList)
	require.Len(t, betaIDs, 6)
	expectedTwice := append(append([]string(nil), betaIDs...), betaIDs...)
	assert.Equal(t, expectedTwice, finishedIDs, "watch must re-run the exact same Beta suite on generation 2")
}
