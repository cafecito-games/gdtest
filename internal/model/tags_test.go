package model

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestValidateTagAcceptsValidCanonicalTokens(t *testing.T) {
	t.Parallel()

	valid := []string{
		"a",
		"0",
		"smoke",
		"unit",
		"combat/melee",
		"gpu:vulkan",
		"tier-1",
		"v4.7",
		"net_sync",
		strings.Repeat("a", MaxTagLength),
	}
	for _, tag := range valid {
		assert.NoError(t, ValidateTag(tag), "expected %q to be valid", tag)
	}
}

func TestValidateTagRejectsInvalidTokens(t *testing.T) {
	t.Parallel()

	invalid := []struct {
		tag     string
		wantErr string
	}{
		{"", "must not be empty"},
		{"Smoke", "lowercase ASCII"},
		{"SMOKE", "lowercase ASCII"},
		{"smoke unit", "whitespace"},
		{" smoke", "whitespace"},
		{"smoke\t", "whitespace"},
		{"smoke\n", "whitespace"},
		{"café", "non-ASCII"},
		{"-smoke", "begin and end"},
		{"smoke-", "begin and end"},
		{"_smoke", "begin and end"},
		{"smoke_", "begin and end"},
		{".smoke", "begin and end"},
		{"smoke.", "begin and end"},
		{"/smoke", "begin and end"},
		{"smoke/", "begin and end"},
		{":smoke", "begin and end"},
		{"smoke:", "begin and end"},
		{"smoke,unit", "unsupported character"},
		{"smoke@1", "unsupported character"},
		{"smoke*1", "unsupported character"},
		{strings.Repeat("a", MaxTagLength+1), "exceeds maximum"},
	}
	for _, testCase := range invalid {
		err := ValidateTag(testCase.tag)
		require.Error(t, err, "expected %q to fail", testCase.tag)
		assert.ErrorContains(t, err, testCase.wantErr)
	}
}

func TestValidateTagsRejectsDuplicatesAndExcessCount(t *testing.T) {
	t.Parallel()

	assert.NoError(t, ValidateTags(nil))
	assert.NoError(t, ValidateTags([]string{}))
	assert.NoError(t, ValidateTags([]string{"smoke", "unit", "combat/melee"}))

	err := ValidateTags([]string{"smoke", "unit", "smoke"})
	require.Error(t, err)
	assert.ErrorContains(t, err, `tags[2]: "smoke" duplicates tags[0]`)

	err = ValidateTags([]string{"smoke", "Bad"})
	require.Error(t, err)
	assert.ErrorContains(t, err, "tags[1]")

	tooMany := make([]string, MaxTagsPerScope+1)
	for index := range tooMany {
		tooMany[index] = fmt.Sprintf("tag-%d", index)
	}
	err = ValidateTags(tooMany)
	require.Error(t, err)
	assert.ErrorContains(t, err, "exceeds maximum")
}

func TestMergeTagsPreservesInheritanceOrderAndDeduplicates(t *testing.T) {
	t.Parallel()

	empty, err := MergeTags(nil, []string{})
	require.NoError(t, err)
	assert.Nil(t, empty)

	merged, err := MergeTags(
		[]string{"smoke", "unit"},
		[]string{"combat", "smoke"},
		[]string{"melee", "unit"},
		[]string{"critical", "combat"},
	)
	require.NoError(t, err)
	assert.Equal(t, []string{"smoke", "unit", "combat", "melee", "critical"}, merged)

	_, err = MergeTags([]string{"smoke"}, []string{"INVALID"})
	require.Error(t, err)
	assert.ErrorContains(t, err, "lowercase ASCII")
}

func TestFilePlanMarshalsAndOmitsTagsCleanly(t *testing.T) {
	t.Parallel()

	untagged, err := json.Marshal(FilePlan{Path: "tests/plain.test.gd"})
	require.NoError(t, err)
	assert.NotContains(t, string(untagged), "tags")

	tagged, err := json.Marshal(FilePlan{
		Path: "tests/tagged.test.gd",
		Tags: []string{"smoke", "unit"},
		Cases: []CasePlan{{
			ID:         "tests/tagged.test.gd::test_one",
			Name:       "One",
			MethodName: "test_one",
			Line:       4,
			Tags:       []string{"smoke", "unit", "fast"},
		}},
	})
	require.NoError(t, err)
	var decoded FilePlan
	require.NoError(t, json.Unmarshal(tagged, &decoded))
	assert.Equal(t, []string{"smoke", "unit"}, decoded.Tags)
	require.Len(t, decoded.Cases, 1)
	assert.Equal(t, []string{"smoke", "unit", "fast"}, decoded.Cases[0].Tags)
}
