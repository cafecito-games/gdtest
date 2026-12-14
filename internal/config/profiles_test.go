package config

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestLoadNamedProfilesAndDefaultsCompatibility(t *testing.T) {
	t.Parallel()

	withoutProfiles, err := Load(t.TempDir())
	require.NoError(t, err)
	assert.Nil(t, withoutProfiles.Profiles)
	assert.Empty(t, withoutProfiles.ProfileNames())
	encodedWithout, err := json.Marshal(withoutProfiles)
	require.NoError(t, err)
	assert.NotContains(t, string(encodedWithout), `"profiles"`)

	emptyProfilesDir := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(emptyProfilesDir, Filename), []byte(`{"profiles":{}}`), 0o600))
	emptyProfiles, err := Load(emptyProfilesDir)
	require.NoError(t, err)
	assert.Empty(t, emptyProfiles.Profiles)
	encodedEmpty, err := json.Marshal(emptyProfiles)
	require.NoError(t, err)
	assert.Equal(t, encodedWithout, encodedEmpty, "empty profiles object must preserve canonical config compatibility")

	root := t.TempDir()
	document := `{
  "profiles": {
    "Quick checks": {
      "description": "Fast unit and smoke checks",
      "selectors": ["tests/items/"],
      "tags": ["smoke"],
      "exclude_tags": ["slow", "flaky"],
      "tag_match": "any"
    },
    "smoke": {
      "tags": ["smoke"],
      "exclude_tags": ["slow"]
    },
    "combat": {
      "suites": ["Inventory::Weapons"],
      "suite_ids": ["tests/items/inventory.test.gd::Weapons@0"],
      "name": "sword",
      "tags": ["shared-base", "combat"],
      "tag_match": "all"
    },
    "Full verification": {
      "description": "All discovered tests"
    }
  }
}`
	require.NoError(t, os.WriteFile(filepath.Join(root, Filename), []byte(document), 0o600))

	loaded, err := Load(root)
	require.NoError(t, err)
	assert.Equal(t, []string{"Full verification", "Quick checks", "combat", "smoke"}, loaded.ProfileNames())

	quickChecks, err := loaded.ResolveProfile("Quick checks")
	require.NoError(t, err)
	assert.Equal(t, "Fast unit and smoke checks", quickChecks.Description)
	assert.Equal(t, []string{"tests/items/"}, quickChecks.Selectors)
	assert.Equal(t, []string{"smoke"}, quickChecks.Tags)
	assert.Equal(t, []string{"slow", "flaky"}, quickChecks.ExcludeTags)
	assert.Equal(t, "any", quickChecks.TagMatch)

	smoke, err := loaded.ResolveProfile("smoke")
	require.NoError(t, err)
	assert.Equal(t, string(model.TagMatchAny), smoke.TagMatch, "omitted tag_match defaults to any")

	combat, err := loaded.ResolveProfile("combat")
	require.NoError(t, err)
	assert.Equal(t, string(model.TagMatchAll), combat.TagMatch)
	assert.Equal(t, []string{"Inventory::Weapons"}, combat.Suites)
	assert.Equal(t, []string{"tests/items/inventory.test.gd::Weapons@0"}, combat.SuiteIDs)
	assert.Equal(t, "sword", combat.Name)

	full, err := loaded.ResolveProfile("Full verification")
	require.NoError(t, err)
	assert.Equal(t, string(model.TagMatchAny), full.TagMatch)
	assert.Empty(t, full.Selectors)

	summaries := loaded.ProfileSummaries()
	require.Len(t, summaries, 4)
	assert.Equal(t, "Full verification", summaries[0].Name)
	assert.Equal(t, "Quick checks", summaries[1].Name)
	assert.Equal(t, "combat", summaries[2].Name)
	assert.Equal(t, "smoke", summaries[3].Name)
}

func TestResolveProfileReportsAvailableNamesOnUnknownProfile(t *testing.T) {
	t.Parallel()

	emptyConfig := Defaults()
	_, err := emptyConfig.ResolveProfile("missing")
	require.Error(t, err)
	assert.ErrorContains(t, err, `unknown profile "missing"`)
	assert.ErrorContains(t, err, "no profiles are defined")

	_, err = emptyConfig.ResolveProfile("")
	require.Error(t, err)
	assert.ErrorContains(t, err, "must not be empty")

	populated := Defaults()
	populated.Profiles = Profiles{
		"smoke":        {Tags: []string{"smoke"}},
		"Quick checks": {Selectors: []string{"tests/unit/"}},
	}
	_, err = populated.ResolveProfile("missing")
	require.Error(t, err)
	assert.ErrorContains(t, err, `unknown profile "missing"`)
	assert.ErrorContains(t, err, `"Quick checks", "smoke"`)
}

func TestLoadRejectsDuplicateJSONKeys(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name     string
		document string
		fragment string
	}{
		{
			name:     "duplicate top-level profiles key",
			document: `{"profiles":{"smoke":{"tags":["smoke"]}},"profiles":{"unit":{"tags":["unit"]}}}`,
			fragment: `duplicate key "profiles"`,
		},
		{
			name:     "duplicate profile name",
			document: `{"profiles":{"smoke":{"tags":["smoke"]},"smoke":{"tags":["unit"]}}}`,
			fragment: `profiles: duplicate key "smoke"`,
		},
		{
			name:     "duplicate profile name with spaces",
			document: `{"profiles":{"Quick checks":{"tags":["smoke"]},"Quick checks":{"tags":["unit"]}}}`,
			fragment: `profiles: duplicate key "Quick checks"`,
		},
		{
			name:     "duplicate field inside profile",
			document: `{"profiles":{"smoke":{"tags":["smoke"],"tags":["unit"]}}}`,
			fragment: `profiles["smoke"]: duplicate key "tags"`,
		},
		{
			name:     "duplicate key inside leak_check",
			document: `{"leak_check":{"policy":"fail","policy":"warn"}}`,
			fragment: `leak_check: duplicate key "policy"`,
		},
	}

	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			require.NoError(t, os.WriteFile(filepath.Join(root, Filename), []byte(testCase.document), 0o600))
			_, err := Load(root)
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.fragment)
		})
	}
}

func TestLoadRejectsInvalidProfilesConfiguration(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name     string
		document string
		fragment string
	}{
		{
			name:     "null profiles",
			document: `{"profiles":null}`,
			fragment: "profiles must be an object",
		},
		{
			name:     "array profiles",
			document: `{"profiles":[]}`,
			fragment: "profiles must be an object",
		},
		{
			name:     "null profile value",
			document: `{"profiles":{"smoke":null}}`,
			fragment: `profiles["smoke"] must be an object`,
		},
		{
			name:     "empty profile name",
			document: `{"profiles":{"":{}}}`,
			fragment: "profile name must not be empty",
		},
		{
			name:     "leading space in profile name",
			document: `{"profiles":{" smoke":{}}}`,
			fragment: "must not begin or end with whitespace",
		},
		{
			name:     "trailing space in profile name",
			document: `{"profiles":{"smoke ":{}}}`,
			fragment: "must not begin or end with whitespace",
		},
		{
			name:     "tab in profile name",
			document: `{"profiles":{"Quick\tchecks":{}}}`,
			fragment: "control characters or non-space whitespace",
		},
		{
			name:     "overly long profile name",
			document: `{"profiles":{"` + strings.Repeat("a", model.MaxProfileNameLength+1) + `":{}}}`,
			fragment: "exceeds maximum",
		},
		{
			name:     "unknown command field",
			document: `{"profiles":{"smoke":{"command":"echo hi"}}}`,
			fragment: `profiles["smoke"]: unknown field "command"`,
		},
		{
			name:     "unknown args field",
			document: `{"profiles":{"smoke":{"args":["--tag","smoke"]}}}`,
			fragment: `profiles["smoke"]: unknown field "args"`,
		},
		{
			name:     "unknown nested profile reference",
			document: `{"profiles":{"smoke":{"extends":"base"}}}`,
			fragment: `profiles["smoke"]: unknown field "extends"`,
		},
		{
			name:     "case mismatched key rejected",
			document: `{"profiles":{"smoke":{"Tags":["smoke"]}}}`,
			fragment: `profiles["smoke"]: unknown field "Tags"`,
		},
		{
			name:     "null selectors",
			document: `{"profiles":{"smoke":{"selectors":null}}}`,
			fragment: `profiles["smoke"].selectors must be an array`,
		},
		{
			name:     "null selector element",
			document: `{"profiles":{"smoke":{"selectors":[null]}}}`,
			fragment: `profiles["smoke"].selectors[0]: must be a string`,
		},
		{
			name:     "empty selector entry",
			document: `{"profiles":{"smoke":{"selectors":[""]}}}`,
			fragment: `profiles["smoke"].selectors[0]`,
		},
		{
			name:     "absolute path selector",
			document: `{"profiles":{"smoke":{"selectors":["/abs/tests/"]}}}`,
			fragment: `profiles["smoke"].selectors[0]`,
		},
		{
			name:     "parent traversal selector",
			document: `{"profiles":{"smoke":{"selectors":["../outside.test.gd"]}}}`,
			fragment: `profiles["smoke"].selectors[0]`,
		},
		{
			name:     "triple slash res selector",
			document: `{"profiles":{"smoke":{"selectors":["res:///tests/a.test.gd"]}}}`,
			fragment: `profiles["smoke"].selectors[0]`,
		},
		{
			name:     "bare res selector",
			document: `{"profiles":{"smoke":{"selectors":["res://"]}}}`,
			fragment: `profiles["smoke"].selectors[0]`,
		},
		{
			name:     "invalid suite display path",
			document: `{"profiles":{"smoke":{"suites":["Broken::"]}}}`,
			fragment: `profiles["smoke"].suites[0]`,
		},
		{
			name:     "invalid suite id",
			document: `{"profiles":{"smoke":{"suite_ids":["tests/dir/"]}}}`,
			fragment: `profiles["smoke"].suite_ids[0]`,
		},
		{
			name:     "uppercase tag",
			document: `{"profiles":{"smoke":{"tags":["Smoke"]}}}`,
			fragment: `profiles["smoke"].tags[0]`,
		},
		{
			name:     "duplicate tag",
			document: `{"profiles":{"smoke":{"tags":["smoke","smoke"]}}}`,
			fragment: `profiles["smoke"].tags[1]`,
		},
		{
			name:     "invalid exclude tag",
			document: `{"profiles":{"smoke":{"exclude_tags":["slow,flaky"]}}}`,
			fragment: `profiles["smoke"].exclude_tags[0]`,
		},
		{
			name:     "duplicate exclude tag",
			document: `{"profiles":{"smoke":{"exclude_tags":["slow","slow"]}}}`,
			fragment: `profiles["smoke"].exclude_tags[1]`,
		},
		{
			name:     "explicit empty tag_match",
			document: `{"profiles":{"smoke":{"tag_match":""}}}`,
			fragment: `profiles["smoke"].tag_match`,
		},
		{
			name:     "uppercase tag_match",
			document: `{"profiles":{"smoke":{"tag_match":"ALL"}}}`,
			fragment: `profiles["smoke"].tag_match`,
		},
		{
			name:     "null tag_match",
			document: `{"profiles":{"smoke":{"tag_match":null}}}`,
			fragment: `profiles["smoke"].tag_match must be a string`,
		},
		{
			name:     "control char in description",
			document: `{"profiles":{"smoke":{"description":"line1\nline2"}}}`,
			fragment: `profiles["smoke"]: description`,
		},
		{
			name:     "control char in name filter",
			document: `{"profiles":{"smoke":{"name":"bad\nname"}}}`,
			fragment: `profiles["smoke"].name`,
		},
	}

	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			require.NoError(t, os.WriteFile(filepath.Join(root, Filename), []byte(testCase.document), 0o600))
			_, err := Load(root)
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.fragment)
		})
	}
}

func TestConfigFingerprintIsPathNeutralAndChangesWhenProfilesChange(t *testing.T) {
	t.Parallel()

	firstDir := t.TempDir()
	secondDir := t.TempDir()
	initial := `{"profiles":{"smoke":{"tags":["smoke"]}}}`
	require.NoError(t, os.WriteFile(filepath.Join(firstDir, Filename), []byte(initial), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(secondDir, Filename), []byte(initial), 0o600))

	firstConfig, err := Load(firstDir)
	require.NoError(t, err)
	secondConfig, err := Load(secondDir)
	require.NoError(t, err)

	firstFingerprint, err := firstConfig.ConfigFingerprint()
	require.NoError(t, err)
	secondFingerprint, err := secondConfig.ConfigFingerprint()
	require.NoError(t, err)
	assert.Equal(t, firstFingerprint, secondFingerprint)

	updated := `{"profiles":{"smoke":{"tags":["smoke"],"exclude_tags":["slow"]}}}`
	require.NoError(t, os.WriteFile(filepath.Join(firstDir, Filename), []byte(updated), 0o600))
	updatedConfig, err := Load(firstDir)
	require.NoError(t, err)
	updatedFingerprint, err := updatedConfig.ConfigFingerprint()
	require.NoError(t, err)
	assert.NotEqual(t, firstFingerprint, updatedFingerprint)
}
