package app

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/selection"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestProfileFlagsDocumentedAcrossListRunWatchAndProfilesCommand(t *testing.T) {
	t.Parallel()

	for _, commandName := range []string{"list", "run", "watch"} {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{commandName, "--help"}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitOK, exitCode, commandName)
		assert.Empty(t, stderr.String())
		assert.Contains(t, stdout.String(), "--profile")
	}

	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{"profiles", "--help"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode)
	assert.Empty(t, stderr.String())
	assert.Contains(t, stdout.String(), "--json")
	assert.Contains(t, stdout.String(), "--project")
}

func TestProfilesCommandPlainAndJSONAndConfigInvalidation(t *testing.T) {
	testhome.Isolate(t)

	root := newTestProject(t)

	// Project without gdtest.json succeeds with empty profiles list.
	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{"profiles", "--project", root}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	assert.Empty(t, stdout.String())
	assert.Empty(t, stderr.String())

	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"profiles", "--project", root, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	assert.Empty(t, stderr.String())
	assert.NotContains(t, stdout.String(), root)
	emptyDocument, err := model.DecodeProfiles(stdout.Bytes())
	require.NoError(t, err, "stdout=%q", stdout.String())
	assert.Equal(t, model.ProfilesStatusOK, emptyDocument.Status)
	assert.Empty(t, emptyDocument.Profiles)
	assert.NotEmpty(t, emptyDocument.ConfigFingerprint)

	// Add profiles including names with spaces.
	configPath := filepath.Join(root, config.Filename)
	initialConfig := `{
  "profiles": {
    "smoke": {
      "tags": ["smoke"],
      "exclude_tags": ["slow"]
    },
    "Quick checks": {
      "description": "Pre-commit checks",
      "selectors": ["tests/unit/"],
      "tags": ["smoke"],
      "exclude_tags": ["slow", "flaky"],
      "tag_match": "any"
    },
    "Full verification": {
      "description": "Complete suite"
    }
  }
}`
	require.NoError(t, os.WriteFile(configPath, []byte(initialConfig), 0o600))

	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"profiles", "--project", root}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	assert.Equal(t, []string{"Full verification", "Quick checks", "smoke"}, strings.Split(strings.TrimSpace(stdout.String()), "\n"))

	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"profiles", "--project", root, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	assert.Empty(t, stderr.String())
	assert.NotContains(t, stdout.String(), root)
	initialDocument, err := model.DecodeProfiles(stdout.Bytes())
	require.NoError(t, err, "stdout=%q", stdout.String())
	assert.NotEqual(t, emptyDocument.ConfigFingerprint, initialDocument.ConfigFingerprint)
	require.Len(t, initialDocument.Profiles, 3)
	assert.Equal(t, "Full verification", initialDocument.Profiles[0].Name)
	assert.Equal(t, "any", initialDocument.Profiles[0].Selection.TagMatch)
	assert.Equal(t, "Quick checks", initialDocument.Profiles[1].Name)
	assert.Equal(t, "Pre-commit checks", initialDocument.Profiles[1].Description)
	assert.Equal(t, []string{"tests/unit/"}, initialDocument.Profiles[1].Selection.Selectors)
	assert.Equal(t, "smoke", initialDocument.Profiles[2].Name)
	assert.Equal(t, "any", initialDocument.Profiles[2].Selection.TagMatch)

	// Invalid duplicate key fails closed with exit 2 and valid error JSON without path leaks.
	require.NoError(t, os.WriteFile(configPath, []byte(`{"profiles":{"smoke":{"tags":["smoke"]},"smoke":{"tags":["unit"]}}}`), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"profiles", "--project", root, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitError, exitCode)
	assert.Empty(t, stderr.String())
	assert.NotContains(t, stdout.String(), root)
	errorDocument, err := model.DecodeProfiles(stdout.Bytes())
	require.NoError(t, err, "stdout=%q", stdout.String())
	assert.Equal(t, model.ProfilesStatusError, errorDocument.Status)
	assert.Empty(t, errorDocument.Profiles)
	require.Len(t, errorDocument.Diagnostics, 1)
	assert.Equal(t, "config.invalid", errorDocument.Diagnostics[0].Code)
	assert.Contains(t, errorDocument.Diagnostics[0].Message, `duplicate key "smoke"`)

	// Restoring and modifying a profile recovers cleanly and changes config_fingerprint.
	updatedConfig := `{"profiles":{"Quick checks":{"selectors":["tests/unit/"],"tags":["smoke","unit"],"tag_match":"all"}}}`
	require.NoError(t, os.WriteFile(configPath, []byte(updatedConfig), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{"profiles", "--project", root, "--json"}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	updatedDocument, err := model.DecodeProfiles(stdout.Bytes())
	require.NoError(t, err)
	assert.NotEqual(t, initialDocument.ConfigFingerprint, updatedDocument.ConfigFingerprint)
	require.Len(t, updatedDocument.Profiles, 1)
	assert.Equal(t, "all", updatedDocument.Profiles[0].Selection.TagMatch)
}

func TestListRunWatchFailClosedOnUnknownOrEmptyProfileAndConfigErrors(t *testing.T) {
	testhome.Isolate(t)

	root := newTestProject(t)
	configPath := filepath.Join(root, config.Filename)
	require.NoError(t, os.WriteFile(configPath, []byte(`{"profiles":{"Quick checks":{"tags":["smoke"]}}}`), 0o600))

	// Unknown profile fails closed even with --allow-empty and --affected.
	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{
		"list", "--project", root, "--no-daemon", "--json", "--allow-empty", "--profile", "missing", "--affected", "README.md",
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitError, exitCode)
	assert.Empty(t, stderr.String())
	assert.NotContains(t, stdout.String(), root)
	errorDocument, err := model.DecodeList(stdout.Bytes())
	require.NoError(t, err, "stdout=%q", stdout.String())
	assert.Equal(t, model.ListStatusError, errorDocument.Status)
	assert.Empty(t, errorDocument.Files)
	require.Len(t, errorDocument.Diagnostics, 1)
	assert.Equal(t, "selection.invalid", errorDocument.Diagnostics[0].Code)
	assert.Contains(t, errorDocument.Diagnostics[0].Message, `unknown profile "missing"`)
	assert.Contains(t, errorDocument.Diagnostics[0].Message, `"Quick checks"`)

	// Explicit empty --profile "" fails closed instead of silently running no-profile.
	for _, commandName := range []string{"list", "run", "watch"} {
		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), []string{
			commandName, "--project", root, "--no-daemon", "--profile", "",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitError, exitCode, commandName)
		assert.Contains(t, stderr.String(), "profile name must not be empty", commandName)
	}

	// Empty project with valid profile and --allow-empty changes content_fingerprint when profile definition changes.
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"list", "--project", root, "--no-daemon", "--json", "--allow-empty", "--profile", "Quick checks",
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	firstPreview, err := model.DecodeList(stdout.Bytes())
	require.NoError(t, err)

	// No-profile fingerprint differs from profile-scoped preview fingerprint.
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"list", "--project", root, "--no-daemon", "--json",
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	noProfilePreview, err := model.DecodeList(stdout.Bytes())
	require.NoError(t, err)
	assert.NotEqual(t, noProfilePreview.ContentFingerprint, firstPreview.ContentFingerprint)

	// Editing the profile in gdtest.json changes the preview content_fingerprint even when no .gd files changed.
	require.NoError(t, os.WriteFile(configPath, []byte(`{"profiles":{"Quick checks":{"tags":["smoke"],"exclude_tags":["slow"]}}}`), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"list", "--project", root, "--no-daemon", "--json", "--allow-empty", "--profile", "Quick checks",
	}, IO{Out: &stdout, Err: &stderr})
	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	secondPreview, err := model.DecodeList(stdout.Bytes())
	require.NoError(t, err)
	assert.NotEqual(t, firstPreview.ContentFingerprint, secondPreview.ContentFingerprint)
}

func TestDiscoveryCandidatesProfileIntersectionAndPruning(t *testing.T) {
	t.Parallel()

	manifest := discovery.Manifest{Files: []model.FilePlan{
		{Path: "tests/unit/math.test.gd", Cases: []model.CasePlan{{ID: "tests/unit/math.test.gd::test_add"}}},
		{Path: "tests/combat/weapons.test.gd", Cases: []model.CasePlan{{ID: "tests/combat/weapons.test.gd::test_sword"}}},
	}}
	unitProfile := &selection.Layer{Selectors: []string{"tests/unit/"}, TagMatch: "any"}

	// Disjoint CLI directory fails closed without booting Godot.
	_, err := discoveryCandidates(manifest, unitProfile, "Quick checks", selection.Layer{
		Selectors: []string{"tests/combat/"},
		TagMatch:  "any",
	}, false)
	require.Error(t, err)
	assert.ErrorContains(t, err, `profile "Quick checks" intersected with CLI selectors matched no tests`)

	// With --allow-empty, disjoint CLI directory returns zero files cleanly.
	allowed, err := discoveryCandidates(manifest, unitProfile, "Quick checks", selection.Layer{
		Selectors: []string{"tests/combat/"},
		TagMatch:  "any",
	}, true)
	require.NoError(t, err)
	assert.Empty(t, allowed.manifest.Files)

	// Multi-directory CLI (unit + combat) intersects to unit only and prunes out-of-profile selector.
	multi, err := discoveryCandidates(manifest, unitProfile, "Quick checks", selection.Layer{
		Selectors: []string{"tests/unit/", "tests/combat/"},
		TagMatch:  "any",
	}, false)
	require.NoError(t, err)
	require.Len(t, multi.manifest.Files, 1)
	assert.Equal(t, "tests/unit/math.test.gd", multi.manifest.Files[0].Path)
	assert.Equal(t, []string{"tests/unit/"}, multi.effectiveCLILayer.Selectors)

	// Unknown CLI directory alongside valid one still fails closed.
	_, err = discoveryCandidates(manifest, unitProfile, "Quick checks", selection.Layer{
		Selectors: []string{"tests/unit/", "tests/does_not_exist/"},
		TagMatch:  "any",
	}, false)
	require.Error(t, err)
	assert.ErrorContains(t, err, "tests/does_not_exist/")
}
