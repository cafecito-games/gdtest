package integration_test

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestConfigPrecedenceMatchesRealGodotRunIncludingJobsZero(t *testing.T) {
	requireGodot(t, "config precedence integration test")
	godotPath, err := exec.LookPath("godot")
	require.NoError(t, err)

	home := testhome.Isolate(t)
	userConfigPath, err := config.UserPath()
	require.NoError(t, err)
	require.NoError(t, os.MkdirAll(filepath.Dir(userConfigPath), 0o700))

	root := t.TempDir()
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n\n[application]\nconfig/name=\"config-precedence\"\n")
	require.NoError(t, gdtest.InstallRuntime(root))
	timeoutWrite(t, filepath.Join(root, "tests/focus.test.gd"), `extends GDTest

func suite() -> void:
	test_only("focused", func() -> void:
		expect_true(true)
	)
	test("regular", func() -> void:
		expect_true(true)
	)
`)

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()

	// Layer 1 + 2: User config supplies godot; absent gdtest.json inherits user godot and default jobs=0 / only_mode=auto.
	userConfigBytes, err := json.Marshal(map[string]any{"godot": godotPath, "max_workers": 2})
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(userConfigPath, userConfigBytes, 0o600))

	var stdout, stderr bytes.Buffer
	exitCode := app.Run(ctx, []string{"config", "show", "--project", root, "--json"}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitOK, exitCode, "stderr=%q", stderr.String())
	assert.NotContains(t, stdout.String(), root)
	assert.NotContains(t, stdout.String(), home)
	showUser, err := model.DecodeConfigShow(stdout.Bytes())
	require.NoError(t, err)
	assert.False(t, showUser.ProjectFile.Exists)
	assert.Equal(t, godotPath, showUser.Effective.Godot)
	assert.Equal(t, model.ConfigSourceUser, showUser.Sources["godot"])
	assert.Equal(t, 0, showUser.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceDefault, showUser.Sources["jobs"])
	assert.Equal(t, "auto", showUser.Effective.OnlyMode)
	assert.Equal(t, model.ConfigSourceDefault, showUser.Sources["only_mode"])

	// Real run executes focused case under inherited user godot and default only_mode=auto.
	stdout.Reset()
	stderr.Reset()
	exitCode = app.Run(ctx, []string{"run", "--no-daemon", "--project", root}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitOK, exitCode, "stdout=%q stderr=%q", stdout.String(), stderr.String())
	assert.Contains(t, stdout.String(), "1 passed, 0 failed")

	// Layer 3: Project overrides bogus user godot, sets explicit jobs=0, only_mode=forbid, and partition=suite.
	require.NoError(t, os.WriteFile(userConfigPath, []byte(`{"godot": "nonexistent-user-godot-binary"}`), 0o600))
	projectBytes, err := json.MarshalIndent(map[string]any{
		"godot":     godotPath,
		"jobs":      0,
		"only_mode": "forbid",
		"partition": "suite",
	}, "", "  ")
	require.NoError(t, err)
	projectBytes = append(projectBytes, '\n')
	require.NoError(t, os.WriteFile(filepath.Join(root, config.Filename), projectBytes, 0o600))

	stdout.Reset()
	stderr.Reset()
	exitCode = app.Run(ctx, []string{"config", "show", "--project", root, "--json"}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitOK, exitCode, "stderr=%q", stderr.String())
	showProject, err := model.DecodeConfigShow(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, godotPath, showProject.Effective.Godot)
	assert.Equal(t, model.ConfigSourceProject, showProject.Sources["godot"])
	assert.Equal(t, 0, showProject.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceProject, showProject.Sources["jobs"], "explicit jobs=0 in gdtest.json must show project provenance")
	assert.Equal(t, "forbid", showProject.Effective.OnlyMode)
	assert.Equal(t, model.ConfigSourceProject, showProject.Sources["only_mode"])
	assert.Equal(t, "suite", showProject.Effective.Partition)
	assert.Equal(t, model.ConfigSourceProject, showProject.Sources["partition"])

	// Real run uses project godot (beating bogus user godot) and enforces project only_mode=forbid (exit 2).
	stdout.Reset()
	stderr.Reset()
	exitCode = app.Run(ctx, []string{"run", "--no-daemon", "--project", root}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitError, exitCode, "stdout=%q stderr=%q", stdout.String(), stderr.String())
	assert.Contains(t, stdout.String(), "focused tests are forbidden")

	// Layer 4: Invocation overrides bogus project godot, jobs=4 -> --jobs 0, only_mode=forbid -> --only ignore, partition -> case.
	brokenGodotProject := `{
  "godot": "nonexistent-project-godot-binary",
  "jobs": 4,
  "only_mode": "forbid",
  "partition": "file"
}
`
	require.NoError(t, os.WriteFile(filepath.Join(root, config.Filename), []byte(brokenGodotProject), 0o600))

	stdout.Reset()
	stderr.Reset()
	exitCode = app.Run(ctx, []string{
		"config", "show", "--project", root, "--json",
		"--godot", godotPath, "--jobs", "0", "--only", "ignore", "--partition", "case",
	}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitOK, exitCode, "stderr=%q", stderr.String())
	showInvocation, err := model.DecodeConfigShow(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, godotPath, showInvocation.Effective.Godot)
	assert.Equal(t, model.ConfigSourceInvocation, showInvocation.Sources["godot"])
	assert.Equal(t, 0, showInvocation.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceInvocation, showInvocation.Sources["jobs"])
	assert.Equal(t, json.RawMessage(`4`), (*showInvocation.ProjectOverrides)["jobs"])
	assert.Equal(t, "ignore", showInvocation.Effective.OnlyMode)
	assert.Equal(t, model.ConfigSourceInvocation, showInvocation.Sources["only_mode"])
	assert.Equal(t, "case", showInvocation.Effective.Partition)
	assert.Equal(t, model.ConfigSourceInvocation, showInvocation.Sources["partition"])

	// Real run with identical invocation flags beats bogus project godot, ignores focus, runs both cases, and exits 0.
	stdout.Reset()
	stderr.Reset()
	exitCode = app.Run(ctx, []string{
		"run", "--no-daemon", "--project", root,
		"--godot", godotPath, "--jobs", "0", "--only", "ignore", "--partition", "case",
	}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitOK, exitCode, "stdout=%q stderr=%q", stdout.String(), stderr.String())
	assert.Contains(t, stdout.String(), "2 passed, 0 failed")
}

func TestConfigPatchDryRunApplyResetPreservationAndFailureRecoveryEndToEnd(t *testing.T) {
	requireGodot(t, "config patch end-to-end test")

	root := t.TempDir()
	linkedTarget := t.TempDir()
	timeoutWrite(t, filepath.Join(linkedTarget, "linked.test.gd"), `extends GDTest
func test_linked() -> void:
	expect_true(true)
`)
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n\n[application]\nconfig/name=\"config-patch\"\n")
	require.NoError(t, gdtest.InstallRuntime(root))
	require.NoError(t, os.Symlink(linkedTarget, filepath.Join(root, "shared")))
	timeoutWrite(t, filepath.Join(root, "src/inventory.gd"), "extends RefCounted\nfunc size() -> int:\n\treturn 1\n")
	timeoutWrite(t, filepath.Join(root, "tests/smoke.test.gd"), `# @tags: smoke
extends GDTest
func test_smoke() -> void:
	expect_true(true)
`)

	initialConfig := `{
  "linked_roots": ["shared"],
  "godot": "godot",
  "jobs": 2,
  "case_timeout": "25s",
  "leak_check": {
    "policy": "fail",
    "ignore": ["Timer"]
  },
  "test_doubles": [
    {
      "source": "src/inventory.gd",
      "output": "doubles/inventory_double.gd",
      "class_name": "InventoryDouble"
    }
  ],
  "profiles": {
    "Quick checks": {
      "description": "Fast smoke checks",
      "tags": ["smoke"]
    }
  }
}
`
	configPath := filepath.Join(root, config.Filename)
	timeoutWrite(t, configPath, initialConfig)

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()

	// Cross-worktree path neutrality: an identical gdtest.json in a second directory produces identical revision and fingerprint.
	otherRoot := t.TempDir()
	timeoutWrite(t, filepath.Join(otherRoot, "project.godot"), "config_version=5\n")
	timeoutWrite(t, filepath.Join(otherRoot, config.Filename), initialConfig)

	var stdoutA, stderrA, stdoutB, stderrB bytes.Buffer
	require.Equal(t, app.ExitOK, app.Run(ctx, []string{"config", "show", "--project", root, "--json"}, app.IO{Out: &stdoutA, Err: &stderrA}))
	require.Equal(t, app.ExitOK, app.Run(ctx, []string{"config", "show", "--project", otherRoot, "--json"}, app.IO{Out: &stdoutB, Err: &stderrB}))
	assert.NotContains(t, stdoutA.String(), root)
	assert.NotContains(t, stdoutB.String(), otherRoot)
	docA, err := model.DecodeConfigShow(stdoutA.Bytes())
	require.NoError(t, err)
	docB, err := model.DecodeConfigShow(stdoutB.Bytes())
	require.NoError(t, err)
	assert.Equal(t, docA.ProjectFile.Revision, docB.ProjectFile.Revision)
	assert.Equal(t, docA.ConfigFingerprint, docB.ConfigFingerprint)

	// Dry run leaves gdtest.json byte-identical.
	patch1 := `{"expected_revision":"` + docA.ProjectFile.Revision + `","set":{"jobs":0,"case_timeout":"45s","leak_check.policy":"warn"}}`
	var stdout, stderr bytes.Buffer
	require.Equal(t, app.ExitOK, app.Run(ctx, []string{"config", "apply", "--dry-run", "--project", root, "--patch", patch1, "--json"}, app.IO{Out: &stdout, Err: &stderr}))
	dryDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, dryDoc.DryRun)
	assert.False(t, dryDoc.Applied)
	assert.True(t, dryDoc.Changed)
	onDisk, err := os.ReadFile(configPath)
	require.NoError(t, err)
	assert.Equal(t, initialConfig, string(onDisk))

	// Apply updates requested fields and preserves profiles, test_doubles, and linked_roots.
	stdout.Reset()
	stderr.Reset()
	require.Equal(t, app.ExitOK, app.Run(ctx, []string{"config", "apply", "--project", root, "--patch", patch1, "--json"}, app.IO{Out: &stdout, Err: &stderr}))
	appliedDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, appliedDoc.Applied)
	assert.True(t, appliedDoc.Changed)
	assert.Equal(t, 0, appliedDoc.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceProject, appliedDoc.Sources["jobs"])
	assert.Equal(t, "45s", appliedDoc.Effective.CaseTimeout)
	assert.Equal(t, "warn", appliedDoc.Effective.LeakCheck.Policy)
	assert.Equal(t, []string{"Timer"}, appliedDoc.Effective.LeakCheck.Ignore)
	assert.Equal(t, []string{"shared"}, appliedDoc.Effective.LinkedRoots)
	require.Len(t, appliedDoc.Effective.TestDoubles, 1)
	assert.Equal(t, "InventoryDouble", appliedDoc.Effective.TestDoubles[0].ClassName)
	require.Len(t, appliedDoc.Profiles, 1)
	assert.Equal(t, "Quick checks", appliedDoc.Profiles[0].Name)

	// Reapplying the exact desired state with updated revision is idempotent.
	reapplyPatch := `{"expected_revision":"` + appliedDoc.NextRevision + `","set":{"jobs":0,"case_timeout":"45s","leak_check.policy":"warn"}}`
	stdout.Reset()
	stderr.Reset()
	require.Equal(t, app.ExitOK, app.Run(ctx, []string{"config", "apply", "--project", root, "--patch", reapplyPatch, "--json"}, app.IO{Out: &stdout, Err: &stderr}))
	reapplyDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, reapplyDoc.Applied)
	assert.False(t, reapplyDoc.Changed)
	assert.Equal(t, appliedDoc.NextRevision, reapplyDoc.NextRevision)

	// Failure matrix: stale revision, invalid JSON, unknown key, invalid timeout, and write failure leave bytes intact.
	savedValidBytes, err := os.ReadFile(configPath)
	require.NoError(t, err)

	for _, failure := range []struct {
		name     string
		patch    string
		wantCode string
	}{
		{
			name:     "concurrent edit / stale revision",
			patch:    `{"expected_revision":"` + docA.ProjectFile.Revision + `","set":{"jobs":1}}`,
			wantCode: "config.revision_mismatch",
		},
		{
			name:     "invalid JSON patch",
			patch:    `{"expected_revision":"` + appliedDoc.NextRevision + `", broken`,
			wantCode: "config.invalid",
		},
		{
			name:     "unknown key",
			patch:    `{"expected_revision":"` + appliedDoc.NextRevision + `","set":{"mystery_option":true}}`,
			wantCode: "config.invalid",
		},
		{
			name:     "invalid timeout",
			patch:    `{"expected_revision":"` + appliedDoc.NextRevision + `","set":{"case_timeout":"0s"}}`,
			wantCode: "config.invalid",
		},
	} {
		stdout.Reset()
		stderr.Reset()
		code := app.Run(ctx, []string{"config", "apply", "--project", root, "--patch", failure.patch, "--json"}, app.IO{Out: &stdout, Err: &stderr})
		require.Equal(t, app.ExitError, code, failure.name)
		errDoc, decodeErr := model.DecodeConfigApply(stdout.Bytes())
		require.NoError(t, decodeErr, failure.name)
		assert.Equal(t, failure.wantCode, errDoc.Diagnostics[0].Code, failure.name)
		currentBytes, readErr := os.ReadFile(configPath)
		require.NoError(t, readErr)
		assert.Equal(t, savedValidBytes, currentBytes, "%s must preserve original bytes", failure.name)
	}

	if runtime.GOOS != "windows" && os.Geteuid() != 0 {
		require.NoError(t, os.Chmod(root, 0o500))
		stdout.Reset()
		stderr.Reset()
		code := app.Run(ctx, []string{
			"config", "apply", "--project", root,
			"--patch", `{"expected_revision":"` + appliedDoc.NextRevision + `","set":{"jobs":3}}`,
			"--json",
		}, app.IO{Out: &stdout, Err: &stderr})
		require.NoError(t, os.Chmod(root, 0o700))
		require.Equal(t, app.ExitError, code)
		errDoc, decodeErr := model.DecodeConfigApply(stdout.Bytes())
		require.NoError(t, decodeErr)
		assert.Equal(t, "config.write_failed", errDoc.Diagnostics[0].Code)
		currentBytes, readErr := os.ReadFile(configPath)
		require.NoError(t, readErr)
		assert.Equal(t, savedValidBytes, currentBytes, "write failure must preserve original bytes")
	}

	// Resetting case_timeout and leak_check.policy preserves profiles, test_doubles, linked_roots, and real profile run still works.
	resetPatch := `{"expected_revision":"` + appliedDoc.NextRevision + `","reset":["case_timeout","leak_check.policy"]}`
	stdout.Reset()
	stderr.Reset()
	require.Equal(t, app.ExitOK, app.Run(ctx, []string{"config", "apply", "--project", root, "--patch", resetPatch, "--json"}, app.IO{Out: &stdout, Err: &stderr}))
	resetDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, resetDoc.Applied)
	assert.Equal(t, model.ConfigSourceDefault, resetDoc.Sources["case_timeout"])
	assert.Equal(t, model.ConfigSourceDefault, resetDoc.Sources["leak_check.policy"])
	assert.Equal(t, model.ConfigSourceProject, resetDoc.Sources["leak_check.ignore"])
	assert.Equal(t, []string{"shared"}, resetDoc.Effective.LinkedRoots)
	require.Len(t, resetDoc.Effective.TestDoubles, 1)
	require.Len(t, resetDoc.Profiles, 1)

	// Real profile run succeeds against the patched gdtest.json.
	stdout.Reset()
	stderr.Reset()
	exitCode := app.Run(ctx, []string{"run", "--no-daemon", "--project", root, "--profile", "Quick checks"}, app.IO{Out: &stdout, Err: &stderr})
	require.Equal(t, app.ExitOK, exitCode, "stdout=%q stderr=%q", stdout.String(), stderr.String())
	assert.Contains(t, stdout.String(), "1 passed, 0 failed")

	// Validate confirms the final gdtest.json is valid and has no path leaks.
	stdout.Reset()
	stderr.Reset()
	require.Equal(t, app.ExitOK, app.Run(ctx, []string{"config", "validate", "--project", root, "--json"}, app.IO{Out: &stdout, Err: &stderr}))
	assert.NotContains(t, stdout.String(), root)
	assert.False(t, strings.Contains(stdout.String(), isolatedHome))
	validated, err := model.DecodeConfigValidate(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, validated.Valid)
}
