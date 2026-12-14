package model

import (
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestValidateProfileNameAcceptsSpacesAndRejectsInvalidValues(t *testing.T) {
	t.Parallel()

	for _, valid := range []string{
		"smoke",
		"Quick checks",
		"Full verification",
		"combat / melee (v2)",
		strings.Repeat("a", MaxProfileNameLength),
	} {
		assert.NoError(t, ValidateProfileName(valid), "name=%q", valid)
	}

	for _, invalid := range []struct {
		name     string
		value    string
		fragment string
	}{
		{name: "empty", value: "", fragment: "must not be empty"},
		{name: "spaces only", value: "   ", fragment: "must not begin or end with whitespace"},
		{name: "leading space", value: " smoke", fragment: "must not begin or end with whitespace"},
		{name: "trailing space", value: "smoke ", fragment: "must not begin or end with whitespace"},
		{name: "tab inside", value: "Quick\tchecks", fragment: "control characters or non-space whitespace"},
		{name: "newline inside", value: "Quick\nchecks", fragment: "control characters or non-space whitespace"},
		{name: "null byte", value: "Quick\x00checks", fragment: "control characters or non-space whitespace"},
		{name: "del byte", value: "Quick\x7fchecks", fragment: "control characters or non-space whitespace"},
		{name: "non-breaking space", value: "Quick\u00a0checks", fragment: "control characters or non-space whitespace"},
		{name: "too long", value: strings.Repeat("a", MaxProfileNameLength+1), fragment: "exceeds maximum"},
	} {
		t.Run(invalid.name, func(t *testing.T) {
			t.Parallel()
			err := ValidateProfileName(invalid.value)
			require.Error(t, err)
			assert.ErrorContains(t, err, invalid.fragment)
		})
	}
}

func TestParseSelectorRejectsBareResAndControlCharacters(t *testing.T) {
	t.Parallel()

	for _, invalid := range []string{
		"",
		"res://",
		"res:///tests/a.test.gd",
		"res://C:/tests/a.test.gd",
		"/abs/tests/a.test.gd",
		`C:\abs\tests\a.test.gd`,
		"../outside.test.gd",
		"tests/a.test.gd\n",
		"tests/[.gd",
		"tests/a.test.gd::",
	} {
		_, err := ParseSelector(invalid)
		require.Error(t, err, "selector=%q", invalid)
	}

	parsed, err := ParseSelector("tests/items/")
	require.NoError(t, err)
	assert.Equal(t, "tests/items", parsed.Path)
	assert.True(t, parsed.DirectoryOnly)
	assert.False(t, parsed.Glob)
}

func TestEncodeAndDecodeProfilesDocumentRoundTripAndValidation(t *testing.T) {
	t.Parallel()

	document := ProfilesDocument{
		SchemaVersion:     ProfilesSchemaVersion,
		Status:            ProfilesStatusOK,
		ConfigFingerprint: "abcdef0123456789",
		Profiles: []ProfileSummary{
			{
				Name:        "Full verification",
				Description: "Run every test",
				Selection:   ProfileSelection{},
			},
			{
				Name:        "Quick checks",
				Description: "Fast pre-commit checks",
				Selection: ProfileSelection{
					Selectors:   []string{"tests/items/"},
					Suites:      []string{"Inventory::Weapons"},
					SuiteIDs:    []string{"tests/items/inventory.test.gd::Weapons@0"},
					Name:        "sword",
					Tags:        []string{"smoke"},
					ExcludeTags: []string{"slow"},
					TagMatch:    string(TagMatchAll),
				},
			},
		},
	}

	encoded, err := EncodeProfiles(document)
	require.NoError(t, err)
	assert.True(t, strings.HasSuffix(string(encoded), "\n"))

	decoded, err := DecodeProfiles(encoded)
	require.NoError(t, err)
	require.Len(t, decoded.Profiles, 2)
	assert.Equal(t, "Full verification", decoded.Profiles[0].Name)
	assert.Equal(t, string(TagMatchAny), decoded.Profiles[0].Selection.TagMatch)
	assert.Equal(t, "Quick checks", decoded.Profiles[1].Name)
	assert.Equal(t, string(TagMatchAll), decoded.Profiles[1].Selection.TagMatch)
	assert.Equal(t, []string{"tests/items/"}, decoded.Profiles[1].Selection.Selectors)
}

func TestDecodeProfilesRejectsInvalidDocuments(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name     string
		payload  string
		fragment string
	}{
		{
			name:     "unsupported schema version",
			payload:  `{"schema_version":2,"status":"ok","config_fingerprint":"abc","profiles":[]}`,
			fragment: "unsupported",
		},
		{
			name:     "unknown field rejected",
			payload:  `{"schema_version":1,"status":"ok","config_fingerprint":"abc","profiles":[],"extra":true}`,
			fragment: "unknown field",
		},
		{
			name:     "missing profiles array",
			payload:  `{"schema_version":1,"status":"ok","config_fingerprint":"abc"}`,
			fragment: "must include a profiles array",
		},
		{
			name:     "error status with profiles rejected",
			payload:  `{"schema_version":1,"status":"error","profiles":[{"name":"smoke","selection":{"tag_match":"any"}}],"diagnostics":[{"code":"config.invalid","message":"bad"}]}`,
			fragment: "must not publish profiles",
		},
		{
			name:     "unsorted profiles rejected",
			payload:  `{"schema_version":1,"status":"ok","config_fingerprint":"abc","profiles":[{"name":"smoke","selection":{"tag_match":"any"}},{"name":"combat","selection":{"tag_match":"any"}}]}`,
			fragment: "out of sorted order",
		},
		{
			name:     "duplicate profile name rejected",
			payload:  `{"schema_version":1,"status":"ok","config_fingerprint":"abc","profiles":[{"name":"smoke","selection":{"tag_match":"any"}},{"name":"smoke","selection":{"tag_match":"any"}}]}`,
			fragment: "duplicate profile name",
		},
		{
			name:     "missing tag_match rejected",
			payload:  `{"schema_version":1,"status":"ok","config_fingerprint":"abc","profiles":[{"name":"smoke","selection":{}}]}`,
			fragment: "tag_match",
		},
		{
			name:     "invalid selector inside profile rejected",
			payload:  `{"schema_version":1,"status":"ok","config_fingerprint":"abc","profiles":[{"name":"smoke","selection":{"selectors":["../escape.gd"],"tag_match":"any"}}]}`,
			fragment: "escapes the project root",
		},
	}

	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			_, err := DecodeProfiles([]byte(testCase.payload))
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.fragment)
		})
	}
}
