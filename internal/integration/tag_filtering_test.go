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
	"github.com/cafecito-games/gdtest/internal/results"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func summaryCaseIDs(t *testing.T, data []byte) [][]string {
	t.Helper()
	var runs [][]string
	for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		var envelope struct {
			Type    string          `json:"type"`
			Summary results.Summary `json:"summary"`
		}
		require.NoError(t, json.Unmarshal([]byte(line), &envelope), "line=%q", line)
		if envelope.Type != "summary" {
			continue
		}
		ids := make([]string, 0, len(envelope.Summary.Cases))
		for _, testCase := range envelope.Summary.Cases {
			ids = append(ids, testCase.ID)
		}
		runs = append(runs, ids)
	}
	return runs
}

func TestTagFilteringParityAcrossListRunWatchDaemonAndForeground(t *testing.T) {
	requireGodot(t, "tag filtering integration test")

	root := t.TempDir()
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n\n[application]\nconfig/name=\"tag-filtering\"\n")
	timeoutWrite(t, filepath.Join(root, "gdtest.json"), `{"godot":"godot"}`+"\n")
	require.NoError(t, gdtest.InstallRuntime(root))

	timeoutWrite(t, filepath.Join(root, "src/weapons.gd"), "extends RefCounted\nfunc power() -> int:\n\treturn 7\n")
	timeoutWrite(t, filepath.Join(root, "README.md"), "documentation only\n")

	timeoutWrite(t, filepath.Join(root, "framework/base.gd"), `# @tags: shared-base
class_name TaggedFilterBase
extends GDTest
`)

	timeoutWrite(t, filepath.Join(root, "tests/items/inventory.test.gd"), `# @tags: smoke, unit
extends TaggedFilterBase

const WEAPONS = preload("res://src/weapons.gd")

func get_suite_name() -> String:
	return "Inventory"

func suite() -> void:
	define("Weapons", func() -> void:
		test("sword", func() -> void:
			expect_equal(WEAPONS.new().power(), 7)
		, false, 0.0, ["fast"])
		define("Melee", func() -> void:
			test_only("dagger", func() -> void:
				expect_true(true)
			, 0.0, ["slow"])
			test_each("combo rows", {"light": [1], "heavy": [2]}, func(value: int) -> void:
				expect_equal(value, value)
			, false, 0.0, ["combo"])
		, false, 0.0, ["combat/melee"])
	, false, 0.0, ["combat"])
	define("Armor", func() -> void:
		test("shield", func() -> void:
			expect_true(true)
		, false, 0.0, ["flaky"])
	, false, 0.0, ["defense"])

# @tags: table/static
func test_stack_rows(value: int) -> void:
	expect_equal(value, value)

func test_stack_rows__cases() -> Dictionary[String, Variant]:
	return {"small": [1], "large": [2]}

func test_root_weight() -> void:
	expect_true(true)
`)

	timeoutWrite(t, filepath.Join(root, "tests/items/dynamic_only.test.gd"), `extends GDTest

func get_suite_name() -> String:
	return "DynamicOnly"

func suite() -> void:
	define("Generated", func() -> void:
		test("fast generated", func() -> void:
			expect_true(true)
		, false, 0.0, ["smoke"])
		test("heavy generated", func() -> void:
			expect_true(true)
		, false, 0.0, ["slow", "gpu:vulkan"])
	, false, 0.0, ["generated"])
`)

	timeoutWrite(t, filepath.Join(root, "tests/items_old/legacy.test.gd"), `# @tags: unit
extends GDTest

func get_suite_name() -> String:
	return "Legacy"

func test_legacy_only_unit() -> void:
	expect_true(true)
`)

	timeoutWrite(t, filepath.Join(root, "tests/untagged.test.gd"), `extends GDTest

func test_plain_untagged() -> void:
	expect_true(true)
`)

	bootstrapWorktree(t, root)

	testhome.Isolate(t)
	daemonContext, cancelDaemon := context.WithCancel(context.Background())
	served := make(chan int, 1)
	go func() {
		var daemonStdout, daemonStderr bytes.Buffer
		served <- app.Run(daemonContext, []string{"daemon", "serve"}, app.IO{Out: &daemonStdout, Err: &daemonStderr})
	}()
	t.Cleanup(func() {
		cancelDaemon()
		select {
		case <-served:
		case <-time.After(30 * time.Second):
			t.Error("daemon did not stop after cancellation")
		}
	})

	runCLI := func(arguments ...string) (int, string, string) {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		var stdout, stderr bytes.Buffer
		code := app.Run(ctx, arguments, app.IO{Out: &stdout, Err: &stderr})
		return code, stdout.String(), stderr.String()
	}

	listIDs := func(noDaemon bool, arguments ...string) (int, []string, string) {
		full := []string{"list", "--project", root}
		if noDaemon {
			full = append(full, "--no-daemon")
		}
		full = append(full, arguments...)
		code, stdout, stderr := runCLI(full...)
		return code, splitNonEmptyLines(stdout), stderr
	}

	listJSONDoc := func(noDaemon bool, arguments ...string) (int, model.ListDocument, string) {
		full := []string{"list", "--json", "--project", root}
		if noDaemon {
			full = append(full, "--no-daemon")
		}
		full = append(full, arguments...)
		code, stdout, stderr := runCLI(full...)
		assert.NotContains(t, stdout, root)
		document, err := model.DecodeList([]byte(stdout))
		require.NoError(t, err, "stdout=%q stderr=%q", stdout, stderr)
		return code, document, stderr
	}

	runJSONIDs := func(noDaemon bool, arguments ...string) (int, []string, string) {
		full := []string{"run", "--json", "--project", root}
		if noDaemon {
			full = append(full, "--no-daemon")
		}
		full = append(full, arguments...)
		code, stdout, stderr := runCLI(full...)
		if code != app.ExitOK {
			return code, nil, stderr
		}
		runs := summaryCaseIDs(t, []byte(stdout))
		require.Len(t, runs, 1, "expected one summary event")
		return code, runs[0], stderr
	}

	watchOnceIDs := func(noDaemon bool, arguments ...string) (int, []string, string) {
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
		full := []string{"watch", "--json", "--project", root}
		if noDaemon {
			full = append(full, "--no-daemon")
		}
		full = append(full, arguments...)
		code := app.Run(ctx, full, app.IO{Out: &stdout, Err: stderr})
		if code != app.ExitCanceled {
			return code, nil, stderr.String()
		}
		runs := summaryCaseIDs(t, stdout.Bytes())
		require.Len(t, runs, 1, "expected one watch summary event")
		return code, runs[0], stderr.String()
	}

	assertFullParity := func(t *testing.T, query []string, expectedLen int) []string {
		t.Helper()
		daemonListCode, daemonListIDs, daemonListErr := listIDs(false, query...)
		require.Equal(t, app.ExitOK, daemonListCode, "stderr=%q", daemonListErr)
		require.Len(t, daemonListIDs, expectedLen, "ids=%v", daemonListIDs)

		foregroundListCode, foregroundListIDs, foregroundListErr := listIDs(true, query...)
		require.Equal(t, app.ExitOK, foregroundListCode, "stderr=%q", foregroundListErr)
		assert.Equal(t, daemonListIDs, foregroundListIDs)

		daemonJSONCode, daemonDocument, daemonJSONErr := listJSONDoc(false, query...)
		require.Equal(t, app.ExitOK, daemonJSONCode, "stderr=%q", daemonJSONErr)
		assert.Empty(t, daemonJSONErr)
		assert.Equal(t, daemonListIDs, daemonDocument.CaseIDs())

		foregroundJSONCode, foregroundDocument, foregroundJSONErr := listJSONDoc(true, query...)
		require.Equal(t, app.ExitOK, foregroundJSONCode, "stderr=%q", foregroundJSONErr)
		assert.Equal(t, daemonDocument.Files, foregroundDocument.Files)

		daemonRunCode, daemonRunIDs, daemonRunErr := runJSONIDs(false, query...)
		require.Equal(t, app.ExitOK, daemonRunCode, "stderr=%q", daemonRunErr)
		assert.Equal(t, daemonListIDs, daemonRunIDs)

		foregroundRunCode, foregroundRunIDs, foregroundRunErr := runJSONIDs(true, query...)
		require.Equal(t, app.ExitOK, foregroundRunCode, "stderr=%q", foregroundRunErr)
		assert.Equal(t, daemonListIDs, foregroundRunIDs)

		daemonWatchCode, daemonWatchIDs, daemonWatchErr := watchOnceIDs(false, query...)
		require.Equal(t, app.ExitCanceled, daemonWatchCode, "stderr=%q", daemonWatchErr)
		assert.Equal(t, daemonListIDs, daemonWatchIDs)

		foregroundWatchCode, foregroundWatchIDs, foregroundWatchErr := watchOnceIDs(true, query...)
		require.Equal(t, app.ExitCanceled, foregroundWatchCode, "stderr=%q", foregroundWatchErr)
		assert.Equal(t, daemonListIDs, foregroundWatchIDs)

		return daemonListIDs
	}

	t.Run("directory plus suite plus inherited tags yields exact IDs with daemon and foreground parity", func(t *testing.T) {
		// Directory tests/items/ + --suite Inventory::Weapons + inherited shared-base + combat, excluding slow (removes focused dagger).
		ids := assertFullParity(t, []string{
			"tests/items/",
			"--suite", "Inventory::Weapons",
			"--tag", "shared-base",
			"--tag", "combat",
			"--tag-match", "all",
			"--exclude-tag", "slow",
		}, 3)
		assert.Contains(t, ids[0], "sword")
		assert.Contains(t, ids[1], "combo")
		assert.Contains(t, ids[2], "combo")
		for _, id := range ids {
			assert.NotContains(t, id, "dagger")
			assert.NotContains(t, id, "Armor")
			assert.NotContains(t, id, "tests/items_old/")
		}
	})

	t.Run("flags before and after selectors and repeated tokens match identically", func(t *testing.T) {
		beforeCode, beforeIDs, beforeErr := listIDs(
			false,
			"--tag", "smoke", "--tag", "smoke", "--exclude-tag", "slow", "--exclude-tag", "slow",
			"tests/items/",
		)
		require.Equal(t, app.ExitOK, beforeCode, "stderr=%q", beforeErr)

		afterCode, afterIDs, afterErr := listIDs(
			false,
			"tests/items/",
			"--tag", "smoke", "--exclude-tag", "slow",
		)
		require.Equal(t, app.ExitOK, afterCode, "stderr=%q", afterErr)
		assert.Equal(t, beforeIDs, afterIDs)
		// Inventory has 7 non-slow cases (sword, combo light, combo heavy, shield, stack small, stack large, root weight)
		// plus DynamicOnly has 1 non-slow smoke case (fast generated) => 8 total.
		assert.Len(t, beforeIDs, 8)
		for _, id := range beforeIDs {
			assert.True(t, strings.HasPrefix(id, "tests/items/"))
			assert.NotContains(t, id, "dagger")
			assert.NotContains(t, id, "heavy")
		}
	})

	t.Run("exclusion only keeps untagged cases and partial contradiction keeps non-excluded include matches", func(t *testing.T) {
		// Exclusion-only keeps untagged.test.gd and excludes both slow cases (dagger and heavy generated).
		// With --only ignore so focus doesn't alter parity.
		excludedIDs := assertFullParity(t, []string{"--only", "ignore", "--exclude-tag", "slow"}, 10)
		assert.Contains(t, excludedIDs, "tests/untagged.test.gd::test_plain_untagged")
		assert.Contains(t, excludedIDs, "tests/items_old/legacy.test.gd::test_legacy_only_unit")
		for _, id := range excludedIDs {
			assert.NotContains(t, id, "dagger")
			assert.NotContains(t, id, "heavy")
		}

		// Partial contradiction under any: --tag smoke --tag unit --exclude-tag smoke leaves only legacy.test.gd.
		partialIDs := assertFullParity(t, []string{"--tag", "smoke", "--tag", "unit", "--exclude-tag", "smoke"}, 1)
		assert.Equal(t, []string{"tests/items_old/legacy.test.gd::test_legacy_only_unit"}, partialIDs)
	})

	t.Run("filtered dynamic suites drop non-matching cases and empty files cleanly", func(t *testing.T) {
		code, document, stderr := listJSONDoc(false, "--tag", "generated", "--exclude-tag", "slow")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		require.Len(t, document.Files, 1)
		assert.Equal(t, "tests/items/dynamic_only.test.gd", document.Files[0].Path)
		require.Len(t, document.Files[0].Cases, 1)
		assert.Equal(t, "fast generated", document.Files[0].Cases[0].Name)
		require.Len(t, document.Files[0].Cases[0].Suites, 1)
		assert.Equal(t, "Generated", document.Files[0].Cases[0].Suites[0].Name)
		assert.Equal(t, []string{"generated", "smoke"}, document.Files[0].Cases[0].Tags)
	})

	t.Run("focus policy evaluates over tag-filtered set", func(t *testing.T) {
		// Excluding slow removes focused dagger, so --only forbid succeeds across list, run, watch.
		assertFullParity(t, []string{"--only", "forbid", "--suite", "Inventory", "--tag", "smoke", "--exclude-tag", "slow"}, 7)

		// Including combat without excluding slow retains focused dagger, so --only auto runs only dagger.
		focusedIDs := assertFullParity(t, []string{"--only", "auto", "--suite", "Inventory::Weapons", "--tag", "combat"}, 1)
		assert.Contains(t, focusedIDs[0], "dagger")
	})

	t.Run("affected intersection succeeds on empty affected and unaffected tags while invalid flags fail closed", func(t *testing.T) {
		// Affected weapons.gd + smoke excluding slow => only Inventory's 7 cases.
		affectedIDs := assertFullParity(t, []string{
			"--tag", "smoke", "--exclude-tag", "slow", "--affected", "src/weapons.gd",
		}, 7)
		for _, id := range affectedIDs {
			assert.True(t, strings.HasPrefix(id, "tests/items/inventory.test.gd::"), "id=%s", id)
		}

		// Valid tag matching only unaffected DynamicOnly file intersected with src/weapons.gd => empty affected success.
		code, document, stderr := listJSONDoc(false, "--tag", "gpu:vulkan", "--affected", "src/weapons.gd")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		assert.Equal(t, model.ListStatusOK, document.Status)
		assert.Empty(t, document.Files)

		runCode, runOut, runErr := runCLI("run", "--project", root, "--tag", "gpu:vulkan", "--affected", "src/weapons.gd")
		require.Equal(t, app.ExitOK, runCode, "stdout=%q stderr=%q", runOut, runErr)
		assert.Contains(t, runOut, "no tests were affected")

		// Empty affected set with valid tags succeeds.
		code, document, stderr = listJSONDoc(false, "--tag", "smoke", "--affected", "README.md")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		assert.Equal(t, model.ListStatusOK, document.Status)
		assert.Empty(t, document.Files)

		// Malformed tag or match mode fails closed BEFORE empty affected short-circuit.
		code, errorDocument, _ := listJSONDoc(false, "--tag", "BadUpper", "--affected", "README.md")
		require.Equal(t, app.ExitError, code)
		assert.Equal(t, model.ListStatusError, errorDocument.Status)
		assert.Empty(t, errorDocument.Files)
		require.Len(t, errorDocument.Diagnostics, 1)
		assert.Equal(t, "selection.invalid", errorDocument.Diagnostics[0].Code)

		badRunCode, _, badRunErr := runCLI("run", "--project", root, "--tag-match", "bogus", "--affected", "README.md")
		require.Equal(t, app.ExitError, badRunCode)
		assert.Contains(t, badRunErr, "invalid tag match mode")
	})

	t.Run("fail-closed empty and contradictory queries never broaden and recover idempotently", func(t *testing.T) {
		for _, emptyQuery := range [][]string{
			{"--tag", "nonexistent"},
			{"--tag", "smoke", "--exclude-tag", "smoke"},
			{"--tag", "smoke", "--tag", "unit", "--tag-match", "all", "--exclude-tag", "smoke"},
		} {
			code, errorDocument, _ := listJSONDoc(false, emptyQuery...)
			require.Equal(t, app.ExitError, code, "query=%v", emptyQuery)
			assert.Equal(t, model.ListStatusError, errorDocument.Status)
			assert.Empty(t, errorDocument.Files)
			require.Len(t, errorDocument.Diagnostics, 1)
			assert.Equal(t, "selection.invalid", errorDocument.Diagnostics[0].Code)

			runCode, _, runErr := runCLI(append([]string{"run", "--project", root}, emptyQuery...)...)
			require.Equal(t, app.ExitError, runCode, "query=%v stderr=%q", emptyQuery, runErr)
			assert.Contains(t, runErr, "matched no tests")

			// With --allow-empty, both list --json and run succeed with zero cases.
			allowCode, allowDocument, allowErr := listJSONDoc(false, append([]string{"--allow-empty"}, emptyQuery...)...)
			require.Equal(t, app.ExitOK, allowCode, "query=%v stderr=%q", emptyQuery, allowErr)
			assert.Equal(t, model.ListStatusOK, allowDocument.Status)
			assert.Empty(t, allowDocument.Files)

			allowRunCode, allowRunOut, allowRunErr := runCLI(append([]string{"run", "--project", root, "--allow-empty"}, emptyQuery...)...)
			require.Equal(t, app.ExitOK, allowRunCode, "query=%v stderr=%q", emptyQuery, allowRunErr)
			assert.Contains(t, allowRunOut, "No tests selected")
		}

		// Retry with corrected input twice through the daemon: identical results, no duplicates.
		firstCode, firstIDs, firstErr := runJSONIDs(false, "--tag", "fast", "--tag", "table/static", "--tag-match", "any")
		require.Equal(t, app.ExitOK, firstCode, "stderr=%q", firstErr)
		require.Len(t, firstIDs, 3)

		secondCode, secondIDs, secondErr := runJSONIDs(false, "--tag", "fast", "--tag", "table/static", "--tag-match", "any")
		require.Equal(t, app.ExitOK, secondCode, "stderr=%q", secondErr)
		assert.Equal(t, firstIDs, secondIDs)
	})

	t.Run("watch reruns exact tag-filtered selection across generations", func(t *testing.T) {
		watchCtx, cancelWatch := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancelWatch()
		var watchStdout bytes.Buffer
		var edited sync.Once
		watchStderr := &watchHookBuffer{
			onLine: func(line string) {
				if strings.Contains(line, "watching generation 1") {
					edited.Do(func() {
						testPath := filepath.Join(root, "tests/items/dynamic_only.test.gd")
						data, readErr := os.ReadFile(testPath)
						if readErr == nil {
							_ = os.WriteFile(testPath, append(data, []byte("\n# watch touch\n")...), 0o600)
						}
					})
				}
				if strings.Contains(line, "watching generation 2") {
					cancelWatch()
				}
			},
		}
		watchCode := app.Run(watchCtx, []string{
			"watch", "--json", "--project", root,
			"tests/items/", "--tag", "generated", "--exclude-tag", "slow",
		}, app.IO{Out: &watchStdout, Err: watchStderr})
		require.Equal(t, app.ExitCanceled, watchCode, "stderr=%q", watchStderr.String())

		finishedIDs := caseFinishOrder(t, decodeJSONLines(t, watchStdout.Bytes()))
		listCode, expectedIDs, listErr := listIDs(false, "tests/items/", "--tag", "generated", "--exclude-tag", "slow")
		require.Equal(t, app.ExitOK, listCode, "stderr=%q", listErr)
		require.Len(t, expectedIDs, 1)
		expectedTwice := append(append([]string(nil), expectedIDs...), expectedIDs...)
		assert.Equal(t, expectedTwice, finishedIDs, "watch must re-run the exact same tag-filtered subset on generation 2")
	})
}
