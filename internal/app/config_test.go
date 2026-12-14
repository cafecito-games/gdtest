package app

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestConfigHelpDescribesSubcommandsAndFlags(t *testing.T) {
	t.Parallel()

	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{"config", "--help"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode)
	assert.Empty(t, stderr.String())
	for _, subcommand := range []string{"show", "validate", "apply"} {
		assert.Contains(t, stdout.String(), subcommand)
	}

	stdout.Reset()
	exitCode = Run(context.Background(), []string{"config", "show", "--help"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode)
	for _, flag := range []string{"--project", "--json", "--godot", "--jobs", "--only", "--partition"} {
		assert.Contains(t, stdout.String(), flag)
	}

	stdout.Reset()
	exitCode = Run(context.Background(), []string{"config", "validate", "--help"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode)
	for _, flag := range []string{"--project", "--json", "--stdin", "--input", "--patch", "--patch-file"} {
		assert.Contains(t, stdout.String(), flag)
	}

	stdout.Reset()
	exitCode = Run(context.Background(), []string{"config", "apply", "--help"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode)
	for _, flag := range []string{"--project", "--json", "--dry-run", "--stdin", "--patch", "--patch-file"} {
		assert.Contains(t, stdout.String(), flag)
	}
}

func TestConfigShowProvenancePrecedenceAndPathNeutrality(t *testing.T) {
	home := testhome.Isolate(t)
	userConfigPath, err := config.UserPath()
	require.NoError(t, err)
	require.NoError(t, os.MkdirAll(filepath.Dir(userConfigPath), 0o700))
	require.NoError(t, os.WriteFile(userConfigPath, []byte(`{
  "godot": "godot-from-user",
  "max_workers": 6,
  "log_level": "debug"
}`), 0o600))

	root := newTestProject(t)
	configPath := filepath.Join(root, config.Filename)

	// Without gdtest.json, godot inherits from user config and jobs inherits from default.
	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{"config", "show", "--project", root, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	assert.Empty(t, stderr.String())
	assert.NotContains(t, stdout.String(), root, "must not leak project worktree path")
	assert.NotContains(t, stdout.String(), home, "must not leak user home path")

	absentDoc, err := model.DecodeConfigShow(stdout.Bytes())
	require.NoError(t, err)
	assert.False(t, absentDoc.ProjectFile.Exists)
	assert.Equal(t, model.ConfigRevisionAbsent, absentDoc.ProjectFile.Revision)
	assert.Equal(t, "godot-from-user", absentDoc.Effective.Godot)
	assert.Equal(t, model.ConfigSourceUser, absentDoc.Sources["godot"])
	assert.Equal(t, 0, absentDoc.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceDefault, absentDoc.Sources["jobs"])
	require.NotNil(t, absentDoc.ProjectOverrides)
	assert.Empty(t, *absentDoc.ProjectOverrides)
	assert.True(t, absentDoc.User.Exists)
	assert.Equal(t, 6, absentDoc.User.Effective.MaxWorkers)
	assert.Equal(t, model.ConfigSourceUser, absentDoc.User.Sources["max_workers"])
	assert.Equal(t, model.ConfigSourceDefault, absentDoc.User.Sources["memory_budget_mb"])
	require.NotNil(t, absentDoc.Schema)
	assert.Equal(t, []string{"auto", "ignore", "require", "forbid"}, absentDoc.Schema.Constraints["only_mode"].Values)

	// Explicit jobs=0 in gdtest.json reports project source, distinct from omitted jobs.
	projectJSON := `{
  "jobs": 0,
  "partition": "suite",
  "leak_check": {
    "ignore": ["Timer"]
  },
  "profiles": {
    "Quick checks": {
      "tags": ["smoke"]
    }
  }
}`
	require.NoError(t, os.WriteFile(configPath, []byte(projectJSON), 0o600))

	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"config", "show", "--project", root, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	projectDoc, err := model.DecodeConfigShow(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, projectDoc.ProjectFile.Exists)
	assert.Equal(t, config.Revision([]byte(projectJSON)), projectDoc.ProjectFile.Revision)
	assert.Equal(t, model.ConfigSourceUser, projectDoc.Sources["godot"])
	assert.Equal(t, 0, projectDoc.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceProject, projectDoc.Sources["jobs"])
	assert.Equal(t, json.RawMessage(`0`), (*projectDoc.ProjectOverrides)["jobs"])
	assert.NotContains(t, *projectDoc.ProjectOverrides, "godot")
	assert.Equal(t, model.ConfigSourceDefault, projectDoc.Sources["leak_check.policy"])
	assert.Equal(t, model.ConfigSourceProject, projectDoc.Sources["leak_check.ignore"])
	require.Len(t, projectDoc.Profiles, 1)
	assert.Equal(t, "Quick checks", projectDoc.Profiles[0].Name)

	// Invocation overrides win over project and user settings, including explicit --jobs 0 over project jobs=4.
	require.NoError(t, os.WriteFile(configPath, []byte(`{"godot": "godot-from-project", "jobs": 4, "only_mode": "require", "partition": "case"}`), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"config", "show", "--project", root, "--json",
		"--godot", "godot-from-cli", "--jobs", "0", "--only", "forbid", "--partition", "file",
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	invokedDoc, err := model.DecodeConfigShow(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, "godot-from-cli", invokedDoc.Effective.Godot)
	assert.Equal(t, model.ConfigSourceInvocation, invokedDoc.Sources["godot"])
	assert.Equal(t, 0, invokedDoc.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceInvocation, invokedDoc.Sources["jobs"])
	assert.Equal(t, "forbid", invokedDoc.Effective.OnlyMode)
	assert.Equal(t, model.ConfigSourceInvocation, invokedDoc.Sources["only_mode"])
	assert.Equal(t, "file", invokedDoc.Effective.Partition)
	assert.Equal(t, model.ConfigSourceInvocation, invokedDoc.Sources["partition"])
	assert.Equal(t, json.RawMessage(`4`), (*invokedDoc.ProjectOverrides)["jobs"])

	// Plain output also shows effective values and provenance without leaking paths.
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"config", "show", "--project", root, "--jobs", "0"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	assert.Contains(t, stdout.String(), "jobs = 0 (invocation)")
	assert.Contains(t, stdout.String(), "godot = \"godot-from-project\" (project)")
	assert.Contains(t, stdout.String(), "user.max_workers = 6 (user)")
	assert.NotContains(t, stdout.String(), root)
	assert.NotContains(t, stdout.String(), home)

	// Invalid user config fails closed with scrubbed error JSON.
	require.NoError(t, os.WriteFile(userConfigPath, []byte(`{"max_workers": 0}`), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"config", "show", "--project", root, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitError, exitCode)
	assert.Empty(t, stderr.String())
	assert.NotContains(t, stdout.String(), home, "user config errors must not leak home directory")
	assert.NotContains(t, stdout.String(), root)
	errorDoc, err := model.DecodeConfigShow(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, model.ConfigStatusError, errorDoc.Status)
	require.Len(t, errorDoc.Diagnostics, 1)
	assert.Equal(t, "config.invalid", errorDoc.Diagnostics[0].Code)
	assert.Equal(t, "max_workers", errorDoc.Diagnostics[0].Field)
}

func TestConfigValidateProjectCandidateAndPatchModes(t *testing.T) {
	testhome.Isolate(t)

	root := newTestProject(t)
	configPath := filepath.Join(root, config.Filename)
	validOnDisk := "{\n  \"jobs\": 2\n}\n"
	require.NoError(t, os.WriteFile(configPath, []byte(validOnDisk), 0o600))

	// Validate on-disk project configuration.
	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{"config", "validate", "--project", root, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	doc, err := model.DecodeConfigValidate(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, doc.Valid)
	assert.Equal(t, model.ConfigValidateModeProject, doc.Mode)
	assert.Equal(t, config.Revision([]byte(validOnDisk)), doc.CandidateRevision)

	// Validate candidate via stdin (including case where on-disk gdtest.json is currently broken).
	brokenOnDisk := `{"jobs": broken`
	require.NoError(t, os.WriteFile(configPath, []byte(brokenOnDisk), 0o600))

	stdout.Reset()
	stderr.Reset()
	candidate := `{"jobs": 3, "case_timeout": "45s"}`
	exitCode = Run(context.Background(), []string{"config", "validate", "--project", root, "--stdin", "--json"}, IO{
		In:  strings.NewReader(candidate),
		Out: &stdout,
		Err: &stderr,
	})
	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	candidateDoc, err := model.DecodeConfigValidate(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, candidateDoc.Valid)
	assert.Equal(t, model.ConfigValidateModeCandidate, candidateDoc.Mode)
	assert.Equal(t, 3, candidateDoc.Effective.Jobs)
	assert.Equal(t, "45s", candidateDoc.Effective.CaseTimeout)
	// On-disk file must remain untouched.
	diskBytes, err := os.ReadFile(configPath)
	require.NoError(t, err)
	assert.Equal(t, brokenOnDisk, string(diskBytes))

	// Validate rejects invalid candidate via --input (duplicate keys, case-variant, invalid timeout, run-only flag).
	for _, invalid := range []struct {
		name     string
		body     string
		wantCode string
		field    string
	}{
		{name: "duplicate key", body: `{"jobs": 1, "jobs": 2}`, wantCode: "config.invalid", field: "jobs"},
		{name: "case variant", body: `{"Jobs": 2}`, wantCode: "config.invalid", field: "Jobs"},
		{name: "run-only flag", body: `{"no_daemon": true}`, wantCode: "config.invalid", field: "no_daemon"},
		{name: "invalid timeout", body: `{"case_timeout": "-5s"}`, wantCode: "config.invalid", field: "case_timeout"},
	} {
		inputFile := filepath.Join(t.TempDir(), "candidate.json")
		require.NoError(t, os.WriteFile(inputFile, []byte(invalid.body), 0o600))
		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), []string{
			"config", "validate", "--project", root, "--input", inputFile, "--json",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitError, exitCode, invalid.name)
		errDoc, decodeErr := model.DecodeConfigValidate(stdout.Bytes())
		require.NoError(t, decodeErr, invalid.name)
		assert.False(t, errDoc.Valid)
		require.Len(t, errDoc.Diagnostics, 1)
		assert.Equal(t, invalid.wantCode, errDoc.Diagnostics[0].Code)
		assert.Equal(t, invalid.field, errDoc.Diagnostics[0].Field)
	}

	// Oversized stdin input fails closed with config.read_failed.
	stdout.Reset()
	stderr.Reset()
	oversized := `{"godot":"` + strings.Repeat("x", model.ConfigMaxInputBytes+10) + `"}`
	exitCode = Run(context.Background(), []string{"config", "validate", "--project", root, "--stdin", "--json"}, IO{
		In:  strings.NewReader(oversized),
		Out: &stdout,
		Err: &stderr,
	})
	require.Equal(t, ExitError, exitCode)
	oversizedDoc, err := model.DecodeConfigValidate(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, "config.read_failed", oversizedDoc.Diagnostics[0].Code)

	// Restore valid on-disk file and validate a patch via --patch without writing.
	require.NoError(t, os.WriteFile(configPath, []byte(validOnDisk), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"config", "validate", "--project", root, "--patch", `{"set":{"partition":"case"}}`, "--json",
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	patchDoc, err := model.DecodeConfigValidate(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, patchDoc.Valid)
	assert.Equal(t, model.ConfigValidateModePatch, patchDoc.Mode)
	assert.Equal(t, "case", patchDoc.Effective.Partition)
	assert.Contains(t, patchDoc.ProjectJSON, `"partition": "case"`)
	diskBytes, err = os.ReadFile(configPath)
	require.NoError(t, err)
	assert.Equal(t, validOnDisk, string(diskBytes), "config validate --patch must never modify disk")

	// Explicit empty source flags must fail closed instead of falling back to project mode.
	for _, emptyCase := range []struct {
		name      string
		arguments []string
		wantMode  string
		wantCode  string
	}{
		{
			name:      "empty --patch",
			arguments: []string{"config", "validate", "--project", root, "--patch", "", "--json"},
			wantMode:  model.ConfigValidateModePatch,
			wantCode:  "config.invalid",
		},
		{
			name:      "empty --input",
			arguments: []string{"config", "validate", "--project", root, "--input", "", "--json"},
			wantMode:  model.ConfigValidateModeCandidate,
			wantCode:  "config.read_failed",
		},
		{
			name:      "empty --patch-file",
			arguments: []string{"config", "validate", "--project", root, "--patch-file", "", "--json"},
			wantMode:  model.ConfigValidateModePatch,
			wantCode:  "config.read_failed",
		},
		{
			name:      "conflicting --stdin and empty --patch",
			arguments: []string{"config", "validate", "--project", root, "--stdin", "--patch", "", "--json"},
			wantMode:  model.ConfigValidateModeProject,
			wantCode:  "config.usage",
		},
	} {
		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), emptyCase.arguments, IO{
			In:  strings.NewReader(`{"jobs": 2}`),
			Out: &stdout,
			Err: &stderr,
		})
		require.Equal(t, ExitError, exitCode, "%s: stderr=%q stdout=%q", emptyCase.name, stderr.String(), stdout.String())
		assert.Empty(t, stderr.String(), emptyCase.name)
		errorDocument, decodeErr := model.DecodeConfigValidate(stdout.Bytes())
		require.NoError(t, decodeErr, "%s: stdout=%q", emptyCase.name, stdout.String())
		assert.Equal(t, model.ConfigStatusError, errorDocument.Status, emptyCase.name)
		assert.False(t, errorDocument.Valid, emptyCase.name)
		assert.Equal(t, emptyCase.wantMode, errorDocument.Mode, emptyCase.name)
		require.Len(t, errorDocument.Diagnostics, 1, emptyCase.name)
		assert.Equal(t, emptyCase.wantCode, errorDocument.Diagnostics[0].Code, emptyCase.name)
	}

	// Missing external --input and --patch-file errors must not leak raw host directory paths.
	externalDirectory := t.TempDir()
	missingExternal := filepath.Join(externalDirectory, "missing-config.json")
	for _, flag := range []string{"--input", "--patch-file"} {
		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), []string{
			"config", "validate", "--project", root, flag, missingExternal, "--json",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitError, exitCode, flag)
		assert.NotContains(t, stdout.String(), externalDirectory, "%s must not leak external host directory", flag)
		errorDocument, decodeErr := model.DecodeConfigValidate(stdout.Bytes())
		require.NoError(t, decodeErr, flag)
		require.Len(t, errorDocument.Diagnostics, 1, flag)
		assert.Equal(t, "config.read_failed", errorDocument.Diagnostics[0].Code, flag)
	}
}

func TestConfigApplyDryRunWriteResetConcurrencyAndFailurePaths(t *testing.T) {
	testhome.Isolate(t)

	root := newTestProject(t)
	configPath := filepath.Join(root, config.Filename)

	// Missing patch source fails closed with config.usage.
	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{"config", "apply", "--project", root, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitError, exitCode)
	usageDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, "config.usage", usageDoc.Diagnostics[0].Code)

	// Explicit empty or conflicting patch sources fail closed with exact diagnostics.
	for _, applySourceCase := range []struct {
		name      string
		arguments []string
		wantCode  string
	}{
		{
			name:      "empty --patch",
			arguments: []string{"config", "apply", "--project", root, "--patch", "", "--json"},
			wantCode:  "config.invalid",
		},
		{
			name:      "empty --patch-file",
			arguments: []string{"config", "apply", "--project", root, "--patch-file", "", "--json"},
			wantCode:  "config.read_failed",
		},
		{
			name:      "conflicting --stdin and empty --patch",
			arguments: []string{"config", "apply", "--project", root, "--stdin", "--patch", "", "--json"},
			wantCode:  "config.usage",
		},
	} {
		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), applySourceCase.arguments, IO{
			In:  strings.NewReader(`{"expected_revision": "absent", "set": {"jobs": 2}}`),
			Out: &stdout,
			Err: &stderr,
		})
		require.Equal(t, ExitError, exitCode, "%s: stderr=%q stdout=%q", applySourceCase.name, stderr.String(), stdout.String())
		assert.Empty(t, stderr.String(), applySourceCase.name)
		errorDocument, decodeErr := model.DecodeConfigApply(stdout.Bytes())
		require.NoError(t, decodeErr, "%s: stdout=%q", applySourceCase.name, stdout.String())
		assert.Equal(t, model.ConfigStatusError, errorDocument.Status, applySourceCase.name)
		assert.False(t, errorDocument.Applied, applySourceCase.name)
		require.Len(t, errorDocument.Diagnostics, 1, applySourceCase.name)
		assert.Equal(t, applySourceCase.wantCode, errorDocument.Diagnostics[0].Code, applySourceCase.name)
	}

	// Create gdtest.json from absent using --stdin.
	createPatch := `{
  "expected_revision": "absent",
  "set": {
    "linked_roots": ["shared"],
    "jobs": 4,
    "test_doubles": [
      {"source": "src/inventory.gd", "output": "doubles/inventory_double.gd"}
    ],
    "profiles": {
      "Quick checks": {
        "tags": ["smoke"]
      }
    }
  }
}`
	// First dry-run makes no changes.
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"config", "apply", "--project", root, "--dry-run", "--stdin", "--json"}, IO{
		In:  strings.NewReader(createPatch),
		Out: &stdout,
		Err: &stderr,
	})
	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	dryDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, dryDoc.DryRun)
	assert.False(t, dryDoc.Applied)
	assert.True(t, dryDoc.Changed)
	assert.False(t, dryDoc.ProjectFile.Exists)
	assert.Equal(t, model.ConfigRevisionAbsent, dryDoc.PreviousRevision)
	assert.NotEqual(t, model.ConfigRevisionAbsent, dryDoc.NextRevision)
	_, statErr := os.Stat(configPath)
	assert.ErrorIs(t, statErr, os.ErrNotExist)

	// Real apply creates gdtest.json atomically.
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"config", "apply", "--project", root, "--stdin", "--json"}, IO{
		In:  strings.NewReader(createPatch),
		Out: &stdout,
		Err: &stderr,
	})
	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	createdDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.False(t, createdDoc.DryRun)
	assert.True(t, createdDoc.Applied)
	assert.True(t, createdDoc.Changed)
	assert.True(t, createdDoc.ProjectFile.Exists)
	assert.Equal(t, createdDoc.NextRevision, createdDoc.ProjectFile.Revision)

	// Missing expected_revision on apply fails closed and leaves file intact.
	beforeFail, err := os.ReadFile(configPath)
	require.NoError(t, err)
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"config", "apply", "--project", root, "--patch", `{"set":{"jobs":2}}`, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitError, exitCode)
	missingRevDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, "config.invalid", missingRevDoc.Diagnostics[0].Code)
	assert.Equal(t, "expected_revision", missingRevDoc.Diagnostics[0].Field)
	afterFail, err := os.ReadFile(configPath)
	require.NoError(t, err)
	assert.Equal(t, beforeFail, afterFail)

	// Concurrent edit causes revision_mismatch, returns current revision in project_file, and preserves bytes.
	concurrentBytes := strings.Replace(string(beforeFail), `"jobs": 4`, `"jobs": 3`, 1)
	require.NoError(t, os.WriteFile(configPath, []byte(concurrentBytes), 0o644))

	stalePatch := `{"expected_revision": "` + createdDoc.NextRevision + `", "set": {"jobs": 0}}`
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"config", "apply", "--project", root, "--patch", stalePatch, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitError, exitCode)
	assert.NotContains(t, stdout.String(), root)
	mismatchDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, "config.revision_mismatch", mismatchDoc.Diagnostics[0].Code)
	assert.Equal(t, "expected_revision", mismatchDoc.Diagnostics[0].Field)
	require.NotNil(t, mismatchDoc.ProjectFile)
	assert.Equal(t, config.Revision([]byte(concurrentBytes)), mismatchDoc.ProjectFile.Revision)
	diskNow, err := os.ReadFile(configPath)
	require.NoError(t, err)
	assert.Equal(t, concurrentBytes, string(diskNow))

	// Retrying with the reloaded revision succeeds, preserves unrelated keys, and resets jobs cleanly.
	patchFile := filepath.Join(t.TempDir(), "patch.json")
	require.NoError(t, os.WriteFile(patchFile, []byte(`{
		"expected_revision": "`+mismatchDoc.ProjectFile.Revision+`",
		"set": {"case_timeout": "45s"},
		"reset": ["jobs"]
	}`), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"config", "apply", "--project", root, "--patch-file", patchFile, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	updatedDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.True(t, updatedDoc.Applied)
	assert.True(t, updatedDoc.Changed)
	assert.Equal(t, model.ConfigSourceDefault, updatedDoc.Sources["jobs"])
	assert.Equal(t, model.ConfigSourceProject, updatedDoc.Sources["case_timeout"])
	assert.Equal(t, []string{"shared"}, updatedDoc.Effective.LinkedRoots)
	require.Len(t, updatedDoc.Effective.TestDoubles, 1)
	require.Len(t, updatedDoc.Profiles, 1)
	assert.Equal(t, "Quick checks", updatedDoc.Profiles[0].Name)

	// Symlink target fails closed with config.unsafe_target.
	symlinkProject := newTestProject(t)
	outside := filepath.Join(t.TempDir(), "outside.json")
	require.NoError(t, os.WriteFile(outside, []byte(`{"jobs": 2}`), 0o600))
	require.NoError(t, os.Symlink(outside, filepath.Join(symlinkProject, config.Filename)))

	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"config", "apply", "--project", symlinkProject,
		"--patch", `{"expected_revision":"absent","set":{"jobs":1}}`, "--json",
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitError, exitCode)
	unsafeDoc, err := model.DecodeConfigApply(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, "config.unsafe_target", unsafeDoc.Diagnostics[0].Code)
	outsideBytes, err := os.ReadFile(outside)
	require.NoError(t, err)
	assert.Equal(t, `{"jobs": 2}`, string(outsideBytes))

	// Unreadable original and write failure on non-Windows non-root hosts fail closed.
	if runtime.GOOS != "windows" && os.Geteuid() != 0 {
		unreadableProject := newTestProject(t)
		unreadablePath := filepath.Join(unreadableProject, config.Filename)
		require.NoError(t, os.WriteFile(unreadablePath, []byte(`{"jobs": 2}`), 0o600))
		require.NoError(t, os.Chmod(unreadablePath, 0o000))
		t.Cleanup(func() { _ = os.Chmod(unreadablePath, 0o600) })

		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), []string{
			"config", "validate", "--project", unreadableProject, "--json",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitError, exitCode)
		readFailDoc, err := model.DecodeConfigValidate(stdout.Bytes())
		require.NoError(t, err)
		assert.Equal(t, "config.read_failed", readFailDoc.Diagnostics[0].Code)

		// Verify unreadable original was never overwritten with defaults.
		require.NoError(t, os.Chmod(unreadablePath, 0o600))
		preserved, err := os.ReadFile(unreadablePath)
		require.NoError(t, err)
		assert.Equal(t, `{"jobs": 2}`, string(preserved))

		// Read-only project directory fails atomic stage with config.write_failed and leaves original bytes intact.
		readOnlyProject := newTestProject(t)
		readOnlyConfig := filepath.Join(readOnlyProject, config.Filename)
		original := "{\n  \"jobs\": 2\n}\n"
		require.NoError(t, os.WriteFile(readOnlyConfig, []byte(original), 0o600))
		require.NoError(t, os.Chmod(readOnlyProject, 0o500))
		t.Cleanup(func() { _ = os.Chmod(readOnlyProject, 0o700) })

		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), []string{
			"config", "apply", "--project", readOnlyProject,
			"--patch", `{"expected_revision":"` + config.Revision([]byte(original)) + `","set":{"jobs":3}}`,
			"--json",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitError, exitCode)
		writeFailDoc, err := model.DecodeConfigApply(stdout.Bytes())
		require.NoError(t, err)
		assert.Equal(t, "config.write_failed", writeFailDoc.Diagnostics[0].Code)
		preserved, err = os.ReadFile(readOnlyConfig)
		require.NoError(t, err)
		assert.Equal(t, original, string(preserved))
	}
}
