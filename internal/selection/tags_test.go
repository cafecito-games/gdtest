package selection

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

type tagTruthTableFixture struct {
	SchemaVersion int                     `json:"schema_version"`
	Description   string                  `json:"description"`
	Manifest      model.DiscoveryManifest `json:"manifest"`
	Cases         []tagTruthTableCase     `json:"cases"`
}

type tagTruthTableCase struct {
	Name                string   `json:"name"`
	Selectors           []string `json:"selectors"`
	Suites              []string `json:"suites"`
	SuiteIDs            []string `json:"suite_ids"`
	NameFilter          string   `json:"name_filter"`
	Tags                []string `json:"tags"`
	ExcludeTags         []string `json:"exclude_tags"`
	TagMatch            string   `json:"tag_match"`
	OnlyMode            string   `json:"only_mode"`
	ApplyFocus          bool     `json:"apply_focus"`
	AllowEmpty          bool     `json:"allow_empty"`
	ExpectedCaseIDs     []string `json:"expected_case_ids"`
	ExpectedError       string   `json:"expected_error"`
	ExpectedPolicyError string   `json:"expected_policy_error"`
}

func TestTagFilterSharedTruthTableFixture(t *testing.T) {
	t.Parallel()

	fixturePath := filepath.Join("..", "..", "fixtures", "selection", "tag-filter-truth-table.json")
	rawFixture, err := os.ReadFile(fixturePath)
	require.NoError(t, err)
	assert.NotContains(t, string(rawFixture), "/Users/", "shared fixture must remain path-neutral")

	var fixture tagTruthTableFixture
	require.NoError(t, json.Unmarshal(rawFixture, &fixture))
	assert.Equal(t, 1, fixture.SchemaVersion)
	assert.Equal(t, model.ProtocolVersion, fixture.Manifest.ProtocolVersion)
	require.NotEmpty(t, fixture.Manifest.Files)
	require.NotEmpty(t, fixture.Cases)

	// Confirm the fixture manifest itself adheres to ADR 0017 tag validation and path neutrality.
	for _, file := range fixture.Manifest.Files {
		assert.False(t, strings.HasPrefix(file.Path, "/"), "manifest file path must be relative: %s", file.Path)
		require.NoError(t, model.ValidateTags(file.Tags), "file=%s", file.Path)
		for _, testCase := range file.Cases {
			require.NoError(t, model.ValidateTags(testCase.Tags), "case=%s", testCase.ID)
			for _, suite := range testCase.Suites {
				require.NoError(t, model.ValidateTags(suite.Tags), "case=%s suite=%s", testCase.ID, suite.ID)
			}
		}
	}

	for _, testCase := range fixture.Cases {
		t.Run(testCase.Name, func(t *testing.T) {
			t.Parallel()

			filter, filterErr := ParseTagFilter(testCase.Tags, testCase.ExcludeTags, testCase.TagMatch)
			if filterErr != nil {
				require.NotEmpty(t, testCase.ExpectedError, "unexpected validation error: %v", filterErr)
				var usage *UsageError
				require.ErrorAs(t, filterErr, &usage)
				assert.ErrorContains(t, filterErr, testCase.ExpectedError)
				return
			}

			result, selectErr := SelectCompleted(fixture.Manifest, CompletedOptions{
				Selectors:   testCase.Selectors,
				Suites:      testCase.Suites,
				SuiteIDs:    testCase.SuiteIDs,
				Name:        testCase.NameFilter,
				Tags:        testCase.Tags,
				ExcludeTags: testCase.ExcludeTags,
				TagMatch:    string(filter.MatchMode),
				OnlyMode:    testCase.OnlyMode,
				ApplyFocus:  testCase.ApplyFocus,
				AllowEmpty:  testCase.AllowEmpty,
			})
			if testCase.ExpectedError != "" {
				var usage *UsageError
				require.ErrorAs(t, selectErr, &usage)
				assert.ErrorContains(t, selectErr, testCase.ExpectedError)
				return
			}
			require.NoError(t, selectErr)
			assert.Equal(t, testCase.ExpectedPolicyError, result.PolicyError)
			if len(testCase.ExpectedCaseIDs) == 0 {
				assert.Empty(t, result.CaseIDs)
				assert.Empty(t, result.Manifest.Files)
			} else {
				assert.Equal(t, testCase.ExpectedCaseIDs, result.CaseIDs)
				if filter.Active() {
					for _, selectedFile := range result.Manifest.Files {
						assert.NotEmpty(t, selectedFile.Cases, "filtered manifest must drop empty files: %s", selectedFile.Path)
					}
				}
			}
		})
	}
}

func TestParseTagFilterValidationAndDeduplication(t *testing.T) {
	t.Parallel()

	t.Run("deduplicates repeated tokens while preserving first-seen order", func(t *testing.T) {
		t.Parallel()
		maxLengthTag := strings.Repeat("a", model.MaxTagLength)
		filter, err := ParseTagFilter(
			[]string{"smoke", "combat/melee", "smoke", "gpu:vulkan", maxLengthTag, "combat/melee"},
			[]string{"slow", "flaky", "slow"},
			"all",
		)
		require.NoError(t, err)
		assert.True(t, filter.Active())
		assert.Equal(t, TagMatchAll, filter.MatchMode)
		assert.Equal(t, []string{"smoke", "combat/melee", "gpu:vulkan", maxLengthTag}, filter.Include)
		assert.Equal(t, []string{"slow", "flaky"}, filter.Exclude)
	})

	t.Run("zero-value TagFilter matches any case and is inactive", func(t *testing.T) {
		t.Parallel()
		var filter TagFilter
		assert.False(t, filter.Active())
		assert.True(t, filter.Matches(nil))
		assert.True(t, filter.Matches([]string{"smoke"}))
	})

	t.Run("rejects invalid match modes and malformed tokens with UsageError", func(t *testing.T) {
		t.Parallel()
		tooLongTag := strings.Repeat("a", model.MaxTagLength+1)
		invalidInputs := []struct {
			name        string
			include     []string
			exclude     []string
			matchMode   string
			wantMessage string
		}{
			{name: "empty match mode", matchMode: "", wantMessage: "invalid tag match mode"},
			{name: "unknown match mode", matchMode: "none", wantMessage: "invalid tag match mode"},
			{name: "uppercase match mode", matchMode: "ALL", wantMessage: "invalid tag match mode"},
			{name: "empty include tag", include: []string{""}, matchMode: "any", wantMessage: "invalid --tag value"},
			{name: "uppercase include tag", include: []string{"Smoke"}, matchMode: "any", wantMessage: "invalid --tag value"},
			{name: "whitespace include tag", include: []string{"smoke test"}, matchMode: "any", wantMessage: "invalid --tag value"},
			{name: "comma include tag", include: []string{"smoke,unit"}, matchMode: "any", wantMessage: "invalid --tag value"},
			{name: "leading separator include tag", include: []string{"/smoke"}, matchMode: "any", wantMessage: "invalid --tag value"},
			{name: "trailing separator include tag", include: []string{"smoke-"}, matchMode: "any", wantMessage: "invalid --tag value"},
			{name: "overlong include tag", include: []string{tooLongTag}, matchMode: "any", wantMessage: "invalid --tag value"},
			{name: "non-ascii exclude tag", exclude: []string{"café"}, matchMode: "any", wantMessage: "invalid --exclude-tag value"},
			{name: "control byte exclude tag", exclude: []string{"slow\n"}, matchMode: "any", wantMessage: "invalid --exclude-tag value"},
		}

		for _, testCase := range invalidInputs {
			t.Run(testCase.name, func(t *testing.T) {
				t.Parallel()
				_, err := ParseTagFilter(testCase.include, testCase.exclude, testCase.matchMode)
				var usage *UsageError
				require.ErrorAs(t, err, &usage)
				assert.ErrorContains(t, err, testCase.wantMessage)
			})
		}
	})
}

func TestSelectCompletedTagEdgeCasesEmptyFilesAndAffected(t *testing.T) {
	t.Parallel()

	manifest := model.DiscoveryManifest{
		ProtocolVersion: model.ProtocolVersion,
		Generation:      1,
		Files: []model.DiscoveryFile{
			{
				Path:  "tests/empty_tagged.test.gd",
				Name:  "EmptyTagged",
				Tags:  []string{"smoke"},
				Cases: nil,
			},
			{
				Path: "tests/alpha.test.gd",
				Name: "Alpha",
				Tags: []string{"smoke"},
				Cases: []model.DiscoveryCase{
					{ID: "tests/alpha.test.gd::test_fast", Name: "fast", Tags: []string{"smoke", "fast"}},
				},
			},
			{
				Path: "tests/beta.test.gd",
				Name: "Beta",
				Tags: []string{"slow"},
				Cases: []model.DiscoveryCase{
					{ID: "tests/beta.test.gd::test_slow", Name: "slow", Tags: []string{"slow"}},
				},
			},
		},
	}

	t.Run("active tag filter drops zero-case files even when file carries the tag", func(t *testing.T) {
		t.Parallel()
		result, err := SelectCompleted(manifest, CompletedOptions{
			Tags: []string{"smoke"},
		})
		require.NoError(t, err)
		assert.Equal(t, []string{"tests/alpha.test.gd::test_fast"}, result.CaseIDs)
		require.Len(t, result.Manifest.Files, 1)
		assert.Equal(t, "tests/alpha.test.gd", result.Manifest.Files[0].Path)
	})

	t.Run("valid tag filter matching unaffected file succeeds as empty affected intersection", func(t *testing.T) {
		t.Parallel()
		result, err := SelectCompleted(manifest, CompletedOptions{
			Tags:         []string{"smoke"},
			AllowedFiles: map[string]struct{}{"tests/beta.test.gd": {}},
			OnlyMode:     "require",
			ApplyFocus:   true,
		})
		require.NoError(t, err)
		assert.Empty(t, result.CaseIDs)
		assert.Empty(t, result.Manifest.Files)
		assert.Empty(t, result.PolicyError)
	})

	t.Run("error recovery and idempotent retry return identical results without duplicates", func(t *testing.T) {
		t.Parallel()
		_, err := SelectCompleted(manifest, CompletedOptions{
			Tags:     []string{"smoke"},
			TagMatch: "bogus",
		})
		var usage *UsageError
		require.ErrorAs(t, err, &usage)

		first, err := SelectCompleted(manifest, CompletedOptions{
			Tags:     []string{"smoke", "smoke"},
			TagMatch: "all",
		})
		require.NoError(t, err)
		second, err := SelectCompleted(manifest, CompletedOptions{
			Tags:     []string{"smoke", "smoke"},
			TagMatch: "all",
		})
		require.NoError(t, err)
		assert.Equal(t, []string{"tests/alpha.test.gd::test_fast"}, first.CaseIDs)
		assert.Equal(t, first.CaseIDs, second.CaseIDs)
	})
}
