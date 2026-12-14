package discovery

import (
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestParseExtractsFileAndMethodTagsAndIgnoresStringLiterals(t *testing.T) {
	t.Parallel()

	source := `# License header

# @tags: smoke, unit
## Suite doc comment.
class_name TaggedSuite
# @tags: core/math
extends GDTest

const INLINE_FAKE: String = "# @tags: fake_inline"
const SINGLE_FAKE: String = '# @tags: fake_single'
const MULTILINE_FAKE: String = """
# @tags: fake_multiline
"""
# This comment mentions @tags in prose and must be ignored.
# @tags_helper is not a directive.

## Plain method inheriting file tags only.
func test_inherits_only() -> void:
	expect_true(true)

## Method with doc comment before tag and warning ignore.
# @tags: fast, combat/melee
@warning_ignore("unused_parameter")
func test_method_tagged(value: int = 1) -> void:
	expect_equal(value, 1)

# @tags: slow
# @tags: gpu:vulkan
## Multiple tag lines before doc comment.
func test_focused_tagged__only() -> void:
	expect_true(true)

# @tags: smoke, row-tag
func test_rows(value: int) -> void:
	expect_equal(value, value)

func test_rows__cases() -> Array[Variant]:
	return [[1], [2]]
`
	plan, err := Parse("tests/tagged.test.gd", []byte(source))
	require.NoError(t, err)
	assert.Equal(t, []string{"smoke", "unit", "core/math"}, plan.Tags)
	require.Len(t, plan.Cases, 4)

	assert.Equal(t, "tests/tagged.test.gd::test_inherits_only", plan.Cases[0].ID)
	assert.Equal(t, []string{"smoke", "unit", "core/math"}, plan.Cases[0].Tags)

	assert.Equal(t, "tests/tagged.test.gd::test_method_tagged", plan.Cases[1].ID)
	assert.Equal(t, []string{"smoke", "unit", "core/math", "fast", "combat/melee"}, plan.Cases[1].Tags)

	assert.Equal(t, "tests/tagged.test.gd::test_focused_tagged", plan.Cases[2].ID)
	assert.True(t, plan.Cases[2].IsOnly)
	assert.Equal(t, []string{"smoke", "unit", "core/math", "slow", "gpu:vulkan"}, plan.Cases[2].Tags)

	// Repeating an inherited file tag ("smoke") on a method deduplicates deterministically.
	assert.Equal(t, "tests/tagged.test.gd::test_rows", plan.Cases[3].ID)
	assert.Equal(t, []string{"smoke", "unit", "core/math", "row-tag"}, plan.Cases[3].Tags)
}

func TestDiscoverPropagatesAncestorFileTagsAndRefreshesFingerprints(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	writeFile := func(relative, content string) {
		t.Helper()
		full := filepath.Join(root, filepath.FromSlash(relative))
		require.NoError(t, os.MkdirAll(filepath.Dir(full), 0o750))
		require.NoError(t, os.WriteFile(full, []byte(content), 0o600))
	}

	writeFile("framework/base.gd", `# @tags: integration, shared
class_name SharedTaggedBase
extends GDTest
`)
	writeFile("gameplay/helper.gd", `# @tags: not_a_test_script_so_not_enforced
extends RefCounted
`)
	writeFile("tests/child.test.gd", `# @tags: shared, combat
extends SharedTaggedBase

# @tags: melee
func test_strike() -> void:
	expect_true(true)
`)

	first, err := Discover(root, Options{Patterns: []string{"**/*.test.gd"}})
	require.NoError(t, err)
	require.Len(t, first.Files, 1)
	assert.Equal(t, []string{"integration", "shared", "combat"}, first.Files[0].Tags)
	require.Len(t, first.Files[0].Cases, 1)
	assert.Equal(t, "tests/child.test.gd::test_strike", first.Files[0].Cases[0].ID)
	assert.Equal(t, []string{"integration", "shared", "combat", "melee"}, first.Files[0].Cases[0].Tags)

	// Select must preserve FilePlan.Tags.
	selected, err := Select(first, []string{"tests/child.test.gd"}, false)
	require.NoError(t, err)
	require.Len(t, selected.Files, 1)
	assert.Equal(t, first.Files[0].Tags, selected.Files[0].Tags)

	// Renaming only a method tag must refresh both fingerprints without changing IDs.
	writeFile("tests/child.test.gd", `# @tags: shared, combat
extends SharedTaggedBase

# @tags: ranged
func test_strike() -> void:
	expect_true(true)
`)
	second, err := Discover(root, Options{Patterns: []string{"**/*.test.gd"}})
	require.NoError(t, err)
	require.Len(t, second.Files, 1)
	assert.Equal(t, first.Files[0].Cases[0].ID, second.Files[0].Cases[0].ID)
	assert.Equal(t, []string{"integration", "shared", "combat", "ranged"}, second.Files[0].Cases[0].Tags)
	assert.NotEqual(t, first.StructuralFingerprint, second.StructuralFingerprint)
	assert.NotEqual(t, first.ContentFingerprint, second.ContentFingerprint)

	// Renaming only an ancestor base tag must also propagate and refresh fingerprints.
	writeFile("framework/base.gd", `# @tags: e2e, shared
class_name SharedTaggedBase
extends GDTest
`)
	third, err := Discover(root, Options{Patterns: []string{"**/*.test.gd"}})
	require.NoError(t, err)
	require.Len(t, third.Files, 1)
	assert.Equal(t, []string{"e2e", "shared", "combat"}, third.Files[0].Tags)
	assert.Equal(t, []string{"e2e", "shared", "combat", "ranged"}, third.Files[0].Cases[0].Tags)
	assert.NotEqual(t, second.StructuralFingerprint, third.StructuralFingerprint)
	assert.NotEqual(t, second.ContentFingerprint, third.ContentFingerprint)
}

func TestParseRejectsInvalidAndMisplacedStaticTagDirectives(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name     string
		source   string
		wantLine int
		wantText string
	}{
		{
			name:     "doc comment directive",
			source:   "## @tags: smoke\nextends GDTest\n",
			wantLine: 1,
			wantText: "documentation comment",
		},
		{
			name:     "missing colon",
			source:   "# @tags smoke\nextends GDTest\n",
			wantLine: 1,
			wantText: "malformed @tags directive",
		},
		{
			name:     "empty directive",
			source:   "# @tags:   \nextends GDTest\n",
			wantLine: 1,
			wantText: "at least one tag",
		},
		{
			name:     "trailing comma",
			source:   "# @tags: smoke,\nextends GDTest\n",
			wantLine: 1,
			wantText: "empty tag",
		},
		{
			name:     "uppercase tag",
			source:   "# @tags: Smoke\nextends GDTest\n",
			wantLine: 1,
			wantText: "lowercase ASCII",
		},
		{
			name:     "whitespace inside tag",
			source:   "# @tags: smoke unit\nextends GDTest\n",
			wantLine: 1,
			wantText: "whitespace",
		},
		{
			name:     "leading delimiter",
			source:   "# @tags: -smoke\nextends GDTest\n",
			wantLine: 1,
			wantText: "begin and end",
		},
		{
			name:     "duplicate in single directive",
			source:   "# @tags: smoke, smoke\nextends GDTest\n",
			wantLine: 1,
			wantText: "duplicate tag",
		},
		{
			name:     "duplicate across adjacent directives",
			source:   "# @tags: smoke\n# @tags: unit, smoke\nextends GDTest\n",
			wantLine: 2,
			wantText: "duplicate tag",
		},
		{
			name:     "detached before extends",
			source:   "# @tags: smoke\n\nextends GDTest\n",
			wantLine: 1,
			wantText: "detached @tags directive",
		},
		{
			name:     "detached before test method",
			source:   "extends GDTest\n\n# @tags: smoke\n\nfunc test_a() -> void:\n\tpass\n",
			wantLine: 3,
			wantText: "detached @tags directive",
		},
		{
			name:     "attached to non-test helper",
			source:   "extends GDTest\n\n# @tags: smoke\nfunc helper() -> void:\n\tpass\n",
			wantLine: 3,
			wantText: "only precede class_name, extends, or a test_* method",
		},
		{
			name:     "attached to suite method",
			source:   "extends GDTest\n\n# @tags: smoke\nfunc suite() -> void:\n\tpass\n",
			wantLine: 3,
			wantText: "only precede class_name, extends, or a test_* method",
		},
		{
			name:     "attached to provider method",
			source:   "extends GDTest\n\n# @tags: smoke\nfunc test_a__cases() -> Array[Variant]:\n\treturn []\n",
			wantLine: 3,
			wantText: "only precede class_name, extends, or a test_* method",
		},
		{
			name:     "attached to variable",
			source:   "extends GDTest\n\n# @tags: smoke\nvar count: int = 0\n",
			wantLine: 3,
			wantText: "only precede class_name, extends, or a test_* method",
		},
		{
			name:     "dangling at end of file",
			source:   "extends GDTest\n\nfunc test_a() -> void:\n\tpass\n\n# @tags: smoke\n",
			wantLine: 6,
			wantText: "must immediately precede",
		},
		{
			name:     "trailing comment on extends",
			source:   "extends GDTest # @tags: smoke\n",
			wantLine: 1,
			wantText: "misplaced @tags directive",
		},
		{
			name:     "inside function body",
			source:   "extends GDTest\n\nfunc test_a() -> void:\n\t# @tags: smoke\n\tpass\n",
			wantLine: 4,
			wantText: "misplaced @tags directive",
		},
		{
			name:     "inside inner class",
			source:   "extends GDTest\n\nclass Helper:\n\t# @tags: smoke\n\tfunc test_inner() -> void:\n\t\tpass\n",
			wantLine: 4,
			wantText: "misplaced @tags directive",
		},
		{
			name:     "inside array literal",
			source:   "extends GDTest\n\nconst ITEMS: Array[int] = [\n\t# @tags: smoke\n\t1,\n]\n",
			wantLine: 4,
			wantText: "misplaced @tags directive",
		},
	}

	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			_, err := Parse("tests/invalid_tags.test.gd", []byte(testCase.source))
			require.Error(t, err)
			var diagnostic *DiagnosticError
			require.True(t, errors.As(err, &diagnostic), "expected DiagnosticError, got %T: %v", err, err)
			assert.Equal(t, "discovery.static", diagnostic.Code)
			require.NotNil(t, diagnostic.Location)
			assert.Equal(t, "tests/invalid_tags.test.gd", diagnostic.Location.Path)
			assert.Equal(t, testCase.wantLine, diagnostic.Location.Line)
			assert.Positive(t, diagnostic.Location.Column)
			assert.Contains(t, diagnostic.Message, testCase.wantText)
		})
	}
}
