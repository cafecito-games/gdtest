package integration_test

import (
	"bytes"
	"context"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

const documentedProfilesConfig = `{
  "godot": "godot",
  "profiles": {
    "Quick checks": {
      "description": "Fast item smoke checks for pre-commit",
      "selectors": ["tests/items/"],
      "tags": ["smoke"],
      "exclude_tags": ["slow", "flaky"],
      "tag_match": "any"
    },
    "smoke": {
      "description": "Cross-project smoke tests without slow cases",
      "tags": ["smoke"],
      "exclude_tags": ["slow"]
    },
    "combat": {
      "description": "Weapon suites requiring inherited base and combat tags",
      "suites": ["Inventory::Weapons"],
      "tags": ["shared-base", "combat"],
      "exclude_tags": ["slow"],
      "tag_match": "all"
    },
    "Full verification": {
      "description": "All discovered project tests"
    }
  }
}
`

func writeProfilesFixtureProject(t *testing.T, root string, configJSON string) {
	t.Helper()
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n\n[application]\nconfig/name=\"named-profiles\"\n")
	timeoutWrite(t, filepath.Join(root, "gdtest.json"), configJSON)
	require.NoError(t, gdtest.InstallRuntime(root))

	timeoutWrite(t, filepath.Join(root, "src/weapons.gd"), "extends RefCounted\nfunc power() -> int:\n\treturn 7\n")
	timeoutWrite(t, filepath.Join(root, "README.md"), "documentation only\n")

	timeoutWrite(t, filepath.Join(root, "framework/base.gd"), `# @tags: shared-base
class_name ProfileFixtureBase
extends GDTest
`)

	timeoutWrite(t, filepath.Join(root, "tests/items/inventory.test.gd"), `# @tags: smoke, unit
extends ProfileFixtureBase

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
		, false, 0.0, ["slow"])
	, false, 0.0, ["generated"])
`)

	timeoutWrite(t, filepath.Join(root, "tests/items_old/legacy.test.gd"), `# @tags: smoke, legacy
extends GDTest

func get_suite_name() -> String:
	return "Legacy"

func test_legacy_smoke() -> void:
	expect_true(true)
`)

	timeoutWrite(t, filepath.Join(root, "tests/untagged.test.gd"), `extends GDTest

func test_plain_untagged() -> void:
	expect_true(true)
`)

	bootstrapWorktree(t, root)
}

func TestProfileParityIntersectionInvalidationAndRecovery(t *testing.T) {
	requireGodot(t, "named profiles integration test")

	root := t.TempDir()
	writeProfilesFixtureProject(t, root, documentedProfilesConfig)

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

	listJSONDocument := func(noDaemon bool, arguments ...string) (int, model.ListDocument, string) {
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

	assertFullParity := func(t *testing.T, query []string, expectedLength int) []string {
		t.Helper()
		daemonListCode, daemonListIDs, daemonListErr := listIDs(false, query...)
		require.Equal(t, app.ExitOK, daemonListCode, "stderr=%q", daemonListErr)
		require.Len(t, daemonListIDs, expectedLength, "ids=%v", daemonListIDs)

		foregroundListCode, foregroundListIDs, foregroundListErr := listIDs(true, query...)
		require.Equal(t, app.ExitOK, foregroundListCode, "stderr=%q", foregroundListErr)
		assert.Equal(t, daemonListIDs, foregroundListIDs)

		daemonJSONCode, daemonDocument, daemonJSONErr := listJSONDocument(false, query...)
		require.Equal(t, app.ExitOK, daemonJSONCode, "stderr=%q", daemonJSONErr)
		assert.Empty(t, daemonJSONErr)
		assert.Equal(t, daemonListIDs, daemonDocument.CaseIDs())

		foregroundJSONCode, foregroundDocument, foregroundJSONErr := listJSONDocument(true, query...)
		require.Equal(t, app.ExitOK, foregroundJSONCode, "stderr=%q", foregroundJSONErr)
		assert.Equal(t, daemonDocument.Files, foregroundDocument.Files)
		assert.Equal(t, daemonDocument.ContentFingerprint, foregroundDocument.ContentFingerprint)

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

	var initialProfilesDocument model.ProfilesDocument
	t.Run("profiles enumeration round-trips names with spaces and exact documented profiles match across list run watch", func(t *testing.T) {
		code, stdout, stderr := runCLI("profiles", "--project", root, "--json")
		require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
		assert.Empty(t, stderr)
		assert.NotContains(t, stdout, root)
		document, err := model.DecodeProfiles([]byte(stdout))
		require.NoError(t, err, "stdout=%q", stdout)
		initialProfilesDocument = document
		require.Len(t, document.Profiles, 4)

		names := make([]string, len(document.Profiles))
		for index, profile := range document.Profiles {
			names[index] = profile.Name
		}
		assert.Equal(t, []string{"Full verification", "Quick checks", "combat", "smoke"}, names)

		plainCode, plainOutput, plainError := runCLI("profiles", "--project", root)
		require.Equal(t, app.ExitOK, plainCode, "stderr=%q", plainError)
		assert.Equal(t, names, splitNonEmptyLines(plainOutput))

		// "Quick checks" (round-tripped name with space): tests/items/ + smoke - {slow, flaky}
		// DynamicOnly: fast generated (1)
		// Inventory: sword, combo[light], combo[heavy], test_root_weight (4) => 5 total (excludes dagger [slow], shield [flaky], heavy generated [slow], legacy [outside dir]).
		quickIDs := assertFullParity(t, []string{"--profile", document.Profiles[1].Name}, 5)
		assert.Contains(t, quickIDs[0], "dynamic_only.test.gd")
		assert.Contains(t, quickIDs[1], "sword")
		assert.Contains(t, quickIDs[2], "combo")
		assert.Contains(t, quickIDs[3], "combo")
		assert.Equal(t, "tests/items/inventory.test.gd::test_root_weight", quickIDs[4])
		for _, id := range quickIDs {
			assert.True(t, strings.HasPrefix(id, "tests/items/"))
			assert.NotContains(t, id, "dagger")
			assert.NotContains(t, id, "shield")
			assert.NotContains(t, id, "heavy")
		}

		// "smoke": cross-project smoke - slow => DynamicOnly fast generated (1) + Inventory non-slow (5: sword, combo x2, shield, test_root_weight) + Legacy (1) => 7 total.
		smokeIDs := assertFullParity(t, []string{"--profile", document.Profiles[3].Name}, 7)
		assert.Contains(t, smokeIDs, "tests/items_old/legacy.test.gd::test_legacy_smoke")
		for _, id := range smokeIDs {
			assert.NotContains(t, id, "dagger")
			assert.NotContains(t, id, "heavy")
			assert.NotContains(t, id, "untagged")
		}

		// "combat": Inventory::Weapons + (shared-base AND combat) - slow => sword, combo light, combo heavy (3 total); focused dagger excluded so --only forbid succeeds.
		combatIDs := assertFullParity(t, []string{"--only", "forbid", "--profile", document.Profiles[2].Name}, 3)
		assert.Contains(t, combatIDs[0], "sword")
		assert.Contains(t, combatIDs[1], "combo")
		assert.Contains(t, combatIDs[2], "combo")

		// "Full verification" (round-tripped name with space): all 10 discovered tests in manifest order (with --only ignore so focused dagger doesn't narrow to 1).
		fullIDs := assertFullParity(t, []string{"--only", "ignore", "--profile", document.Profiles[0].Name}, 10)
		assert.Contains(t, fullIDs, "tests/untagged.test.gd::test_plain_untagged")
		assert.Contains(t, fullIDs, "tests/items_old/legacy.test.gd::test_legacy_smoke")

		// No-profile run remains fully compatible and produces the exact same 10 IDs as "Full verification".
		noProfileIDs := assertFullParity(t, []string{"--only", "ignore"}, 10)
		assert.Equal(t, fullIDs, noProfileIDs)
	})

	t.Run("adding a directory or filter to a profile strictly intersects and cannot broaden", func(t *testing.T) {
		// Adding tests/items_old/ to "Quick checks" (tests/items/) fails closed and never broadens.
		code, errorDocument, _ := listJSONDocument(false, "--profile", "Quick checks", "tests/items_old/")
		require.Equal(t, app.ExitError, code)
		assert.Equal(t, model.ListStatusError, errorDocument.Status)
		assert.Empty(t, errorDocument.Files)
		require.Len(t, errorDocument.Diagnostics, 1)
		assert.Equal(t, "selection.invalid", errorDocument.Diagnostics[0].Code)
		assert.Contains(t, errorDocument.Diagnostics[0].Message, `profile "Quick checks" intersected with CLI selectors matched no tests`)

		runCode, _, runErr := runCLI("run", "--project", root, "--profile", "Quick checks", "tests/items_old/")
		require.Equal(t, app.ExitError, runCode)
		assert.Contains(t, runErr, `profile "Quick checks" intersected with CLI selectors matched no tests`)

		// With --allow-empty, disjoint directory produces empty selection rather than broadening.
		allowCode, allowedDocument, allowErr := listJSONDocument(false, "--allow-empty", "--profile", "Quick checks", "tests/items_old/")
		require.Equal(t, app.ExitOK, allowCode, "stderr=%q", allowErr)
		assert.Equal(t, model.ListStatusOK, allowedDocument.Status)
		assert.Empty(t, allowedDocument.Files)

		// Broader parent directory "tests/" cannot broaden "Quick checks".
		broaderIDs := assertFullParity(t, []string{"--profile", "Quick checks", "tests/"}, 5)
		for _, id := range broaderIDs {
			assert.True(t, strings.HasPrefix(id, "tests/items/"))
		}

		// Passing both tests/items/ and tests/items_old/ intersects to tests/items/ only.
		bothDirectoriesIDs := assertFullParity(t, []string{"--profile", "Quick checks", "tests/items/", "tests/items_old/"}, 5)
		assert.Equal(t, broaderIDs, bothDirectoriesIDs)

		// Additional CLI --suite, --tag, --exclude-tag, --affected narrow the profile cleanly.
		narrowedCombat := assertFullParity(t, []string{"--profile", "combat", "--suite", "Inventory::Weapons::Melee"}, 2)
		for _, id := range narrowedCombat {
			assert.Contains(t, id, "combo")
		}

		// Passing multiple CLI --suite flags spanning files (and mixed --suite + --suite-id) narrows cleanly without unknown suite errors.
		crossFileSuites := assertFullParity(t, []string{
			"--profile", "Quick checks", "--suite", "Inventory::Weapons", "--suite", "Legacy",
		}, 3)
		for _, id := range crossFileSuites {
			assert.True(t, strings.HasPrefix(id, "tests/items/inventory.test.gd::"))
		}

		mixedSuitesAndIDs := assertFullParity(t, []string{
			"--profile", "Quick checks", "--suite", "Inventory::Weapons", "--suite-id", "tests/items_old/legacy.test.gd",
		}, 3)
		assert.Equal(t, crossFileSuites, mixedSuitesAndIDs)

		// Intersecting a valid suite profile with a disjoint CLI file reports empty intersection rather than unknown suite.
		disjointSuiteCode, disjointSuiteDocument, _ := listJSONDocument(false, "--profile", "combat", "tests/items/dynamic_only.test.gd")
		require.Equal(t, app.ExitError, disjointSuiteCode)
		assert.Equal(t, model.ListStatusError, disjointSuiteDocument.Status)
		require.Len(t, disjointSuiteDocument.Diagnostics, 1)
		assert.Contains(t, disjointSuiteDocument.Diagnostics[0].Message, `profile "combat" intersected with CLI selectors matched no tests`)
		assert.NotContains(t, disjointSuiteDocument.Diagnostics[0].Message, "unknown suite")

		allowedDisjointCode, allowedDisjointDocument, allowedDisjointErr := listJSONDocument(
			false, "--allow-empty", "--profile", "combat", "tests/items/dynamic_only.test.gd",
		)
		require.Equal(t, app.ExitOK, allowedDisjointCode, "stderr=%q", allowedDisjointErr)
		assert.Equal(t, model.ListStatusOK, allowedDisjointDocument.Status)
		assert.Empty(t, allowedDisjointDocument.Files)

		narrowedSmoke := assertFullParity(t, []string{"--profile", "smoke", "--tag", "generated"}, 1)
		assert.Contains(t, narrowedSmoke[0], "dynamic_only.test.gd")

		affectedSmoke := assertFullParity(t, []string{"--profile", "smoke", "--affected", "src/weapons.gd"}, 5)
		for _, id := range affectedSmoke {
			assert.True(t, strings.HasPrefix(id, "tests/items/inventory.test.gd::"))
		}

		emptyAffectedCode, emptyAffectedDocument, _ := listJSONDocument(false, "--profile", "smoke", "--affected", "README.md")
		require.Equal(t, app.ExitOK, emptyAffectedCode)
		assert.Equal(t, model.ListStatusOK, emptyAffectedDocument.Status)
		assert.Empty(t, emptyAffectedDocument.Files)
	})

	t.Run("narrowing multi-selector multi-suite-id and multi-suite profiles via CLI succeeds without unknown-selector errors", func(t *testing.T) {
		configPath := filepath.Join(root, "gdtest.json")
		t.Cleanup(func() {
			timeoutWrite(t, configPath, documentedProfilesConfig)
		})

		multiProfilesConfig := `{
  "godot": "godot",
  "profiles": {
    "multi-dirs": {
      "selectors": ["tests/items/", "tests/items_old/"],
      "exclude_tags": ["slow"]
    },
    "multi-suite-ids": {
      "suite_ids": ["tests/items/inventory.test.gd::Weapons@0", "tests/items_old/legacy.test.gd"],
      "exclude_tags": ["slow"]
    },
    "multi-suites": {
      "suites": ["Inventory::Weapons", "Legacy"],
      "exclude_tags": ["slow"]
    }
  }
}
`
		timeoutWrite(t, configPath, multiProfilesConfig)

		multiDirsIDs := assertFullParity(t, []string{"--profile", "multi-dirs", "tests/items/"}, 6)
		for _, id := range multiDirsIDs {
			assert.True(t, strings.HasPrefix(id, "tests/items/"))
			assert.NotContains(t, id, "dagger")
			assert.NotContains(t, id, "heavy")
		}

		multiSuiteIDsResult := assertFullParity(t, []string{"--profile", "multi-suite-ids", "tests/items/"}, 3)
		for _, id := range multiSuiteIDsResult {
			assert.True(t, strings.HasPrefix(id, "tests/items/inventory.test.gd::"))
			assert.Contains(t, id, "Weapons")
		}

		multiSuitesResult := assertFullParity(t, []string{"--profile", "multi-suites", "tests/items/"}, 3)
		assert.Equal(t, multiSuiteIDsResult, multiSuitesResult)
	})

	t.Run("config changes invalidate stale selection previews and retrigger watch", func(t *testing.T) {
		beforeCode, beforeDaemonDocument, beforeErr := listJSONDocument(false, "--profile", "Quick checks")
		require.Equal(t, app.ExitOK, beforeCode, "stderr=%q", beforeErr)
		beforeForegroundCode, beforeForegroundDocument, beforeForegroundErr := listJSONDocument(true, "--profile", "Quick checks")
		require.Equal(t, app.ExitOK, beforeForegroundCode, "stderr=%q", beforeForegroundErr)
		assert.Equal(t, beforeDaemonDocument.ContentFingerprint, beforeForegroundDocument.ContentFingerprint)
		assert.Len(t, beforeDaemonDocument.CaseIDs(), 5)

		// Edit gdtest.json to exclude "generated" from "Quick checks" (no .gd file edited).
		updatedConfig := strings.Replace(
			documentedProfilesConfig,
			`"exclude_tags": ["slow", "flaky"]`,
			`"exclude_tags": ["slow", "flaky", "generated"]`,
			1,
		)
		timeoutWrite(t, filepath.Join(root, "gdtest.json"), updatedConfig)

		profilesCode, profilesOutput, profilesError := runCLI("profiles", "--project", root, "--json")
		require.Equal(t, app.ExitOK, profilesCode, "stderr=%q", profilesError)
		updatedProfilesDocument, err := model.DecodeProfiles([]byte(profilesOutput))
		require.NoError(t, err)
		assert.NotEqual(t, initialProfilesDocument.ConfigFingerprint, updatedProfilesDocument.ConfigFingerprint)

		afterCode, afterDaemonDocument, afterErr := listJSONDocument(false, "--profile", "Quick checks")
		require.Equal(t, app.ExitOK, afterCode, "stderr=%q", afterErr)
		afterForegroundCode, afterForegroundDocument, afterForegroundErr := listJSONDocument(true, "--profile", "Quick checks")
		require.Equal(t, app.ExitOK, afterForegroundCode, "stderr=%q", afterForegroundErr)

		assert.Greater(t, afterDaemonDocument.Generation, beforeDaemonDocument.Generation, "editing gdtest.json must advance daemon generation")
		assert.NotEqual(t, beforeDaemonDocument.ContentFingerprint, afterDaemonDocument.ContentFingerprint, "editing selected profile must invalidate preview fingerprint")
		assert.Equal(t, afterDaemonDocument.ContentFingerprint, afterForegroundDocument.ContentFingerprint)
		assert.Len(t, afterDaemonDocument.CaseIDs(), 4, "dynamic_only.test.gd must now be excluded")

		// Live watch mode detects gdtest.json edits and re-runs with the updated profile selection.
		watchContext, cancelWatch := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancelWatch()
		var watchOutput bytes.Buffer
		var watchCountMutex sync.Mutex
		watchCount := 0
		watchError := &watchHookBuffer{
			onLine: func(line string) {
				if !strings.Contains(line, "watching generation") {
					return
				}
				watchCountMutex.Lock()
				watchCount++
				count := watchCount
				watchCountMutex.Unlock()
				if count == 1 {
					// Restore original config (5 cases instead of 4) to trigger second watch run.
					timeoutWrite(t, filepath.Join(root, "gdtest.json"), documentedProfilesConfig)
					return
				}
				if count >= 2 {
					cancelWatch()
				}
			},
		}
		watchCode := app.Run(
			watchContext,
			[]string{"watch", "--json", "--project", root, "--profile", "Quick checks"},
			app.IO{Out: &watchOutput, Err: watchError},
		)
		require.Equal(t, app.ExitCanceled, watchCode, "stderr=%q", watchError.String())
		runs := summaryCaseIDs(t, watchOutput.Bytes())
		require.Len(t, runs, 2, "expected initial run plus re-run after gdtest.json edit")
		assert.Len(t, runs[0], 4)
		assert.Len(t, runs[1], 5)
	})

	t.Run("fail-closed deleted suite duplicate key invalid field and idempotent recovery", func(t *testing.T) {
		configPath := filepath.Join(root, "gdtest.json")
		t.Cleanup(func() {
			timeoutWrite(t, configPath, documentedProfilesConfig)
		})

		// Deleted suite inside profile fails closed (never drops profile silently or runs all tests).
		staleSuiteConfig := `{"godot":"godot","profiles":{"broken-suite":{"suites":["Inventory::Deleted"]}}}`
		timeoutWrite(t, configPath, staleSuiteConfig)
		code, errorDocument, _ := listJSONDocument(false, "--profile", "broken-suite")
		require.Equal(t, app.ExitError, code)
		assert.Equal(t, model.ListStatusError, errorDocument.Status)
		assert.Empty(t, errorDocument.Files)
		require.Len(t, errorDocument.Diagnostics, 1)
		assert.Contains(t, errorDocument.Diagnostics[0].Message, "Inventory::Deleted")

		runCode, _, runErr := runCLI("run", "--project", root, "--profile", "broken-suite")
		require.Equal(t, app.ExitError, runCode)
		assert.Contains(t, runErr, "Inventory::Deleted")

		// Duplicate key in gdtest.json fails closed with offending key named and no path leaks.
		duplicateKeyConfig := `{"godot":"godot","profiles":{"smoke":{"tags":["smoke"]},"smoke":{"tags":["unit"]}}}`
		timeoutWrite(t, configPath, duplicateKeyConfig)
		profilesCode, profilesOutput, profilesError := runCLI("profiles", "--project", root, "--json")
		require.Equal(t, app.ExitError, profilesCode)
		assert.Empty(t, profilesError)
		assert.NotContains(t, profilesOutput, root)
		profilesErrorDocument, err := model.DecodeProfiles([]byte(profilesOutput))
		require.NoError(t, err)
		assert.Equal(t, model.ProfilesStatusError, profilesErrorDocument.Status)
		assert.Empty(t, profilesErrorDocument.Profiles)
		require.Len(t, profilesErrorDocument.Diagnostics, 1)
		assert.Contains(t, profilesErrorDocument.Diagnostics[0].Message, `duplicate key "smoke"`)

		listCode, listErrorDocument, _ := listJSONDocument(false, "--profile", "smoke")
		require.Equal(t, app.ExitError, listCode)
		assert.Equal(t, model.ListStatusError, listErrorDocument.Status)
		assert.Contains(t, listErrorDocument.Diagnostics[0].Message, `duplicate key "smoke"`)

		// Unknown field fails closed naming the offending field.
		unknownFieldConfig := `{"godot":"godot","profiles":{"smoke":{"command":"echo nope"}}}`
		timeoutWrite(t, configPath, unknownFieldConfig)
		runCode, _, runErr = runCLI("run", "--project", root, "--profile", "smoke")
		require.Equal(t, app.ExitError, runCode)
		assert.Contains(t, runErr, `unknown field "command"`)

		// Restore valid config and verify idempotent recovery with zero duplicate IDs.
		timeoutWrite(t, configPath, documentedProfilesConfig)
		recoveredIDs := assertFullParity(t, []string{"--profile", "Quick checks"}, 5)
		seen := make(map[string]struct{}, len(recoveredIDs))
		for _, id := range recoveredIDs {
			_, duplicate := seen[id]
			assert.False(t, duplicate, "duplicate case ID after recovery: %s", id)
			seen[id] = struct{}{}
		}
	})

	t.Run("profiles and previews are path-neutral across independent checkout directories", func(t *testing.T) {
		secondRoot := t.TempDir()
		writeProfilesFixtureProject(t, secondRoot, documentedProfilesConfig)

		firstCode, firstProfilesOutput, firstProfilesError := runCLI("profiles", "--project", root, "--json")
		require.Equal(t, app.ExitOK, firstCode, "stderr=%q", firstProfilesError)
		secondCode, secondProfilesOutput, secondProfilesError := runCLI("profiles", "--project", secondRoot, "--json")
		require.Equal(t, app.ExitOK, secondCode, "stderr=%q", secondProfilesError)
		assert.Equal(t, firstProfilesOutput, secondProfilesOutput)
		assert.NotContains(t, secondProfilesOutput, secondRoot)

		firstListCode, firstListOutput, firstListError := runCLI("list", "--no-daemon", "--json", "--project", root, "--profile", "Quick checks")
		require.Equal(t, app.ExitOK, firstListCode, "stderr=%q", firstListError)
		secondListCode, secondListOutput, secondListError := runCLI("list", "--no-daemon", "--json", "--project", secondRoot, "--profile", "Quick checks")
		require.Equal(t, app.ExitOK, secondListCode, "stderr=%q", secondListError)
		assert.Equal(t, firstListOutput, secondListOutput)
		assert.NotContains(t, secondListOutput, secondRoot)
	})
}
