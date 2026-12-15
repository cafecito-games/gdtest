package discovery

import (
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/cafecito-games/gdparser"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestParsePreservesMethodSourceOrderAndStableIDs(t *testing.T) {
	t.Parallel()

	source := []byte(`extends GDTest

func test_second_name() -> void:
	pass

func helper() -> void:
	pass

func test_first_alphabetically__only() -> void:
	pass
`)
	manifest, err := Parse("tests/example.test.gd", source)
	require.NoError(t, err)
	require.Len(t, manifest.Cases, 2)
	assert.Equal(t, "tests/example.test.gd::test_second_name", manifest.Cases[0].ID)
	assert.Equal(t, "tests/example.test.gd::test_first_alphabetically", manifest.Cases[1].ID)
	assert.True(t, manifest.Cases[1].IsOnly)
}

func TestParseRejectsArgumentsWithoutProvider(t *testing.T) {
	t.Parallel()

	_, err := Parse("bad.test.gd", []byte("func test_bad(value: int) -> void:\n\tpass\n"))
	require.Error(t, err)
	assert.ErrorContains(t, err, "test_bad__cases")
}

func TestSelectUnknownSelector(t *testing.T) {
	t.Parallel()

	file, err := Parse("one.test.gd", []byte("func test_one() -> void:\n\tpass\n"))
	require.NoError(t, err)
	_, err = Select(Manifest{Files: []model.FilePlan{file}}, []string{"missing"}, false)
	require.Error(t, err)
}

func TestSelectDirectoryBoundaryAndOverlappingSelectors(t *testing.T) {
	t.Parallel()

	itemsFile, err := Parse("tests/items/sword.test.gd", []byte("func test_alpha() -> void:\n\tpass\nfunc test_beta() -> void:\n\tpass\n"))
	require.NoError(t, err)
	oldItemsFile, err := Parse("tests/items_old/sword.test.gd", []byte("func test_legacy() -> void:\n\tpass\n"))
	require.NoError(t, err)
	manifest := Manifest{Files: []model.FilePlan{itemsFile, oldItemsFile}}

	selected, err := Select(manifest, []string{"tests/items/"}, false)
	require.NoError(t, err)
	require.Len(t, selected.Files, 1)
	assert.Equal(t, "tests/items/sword.test.gd", selected.Files[0].Path)

	// Trailing slash on an exact file path must not match the file itself.
	_, err = Select(manifest, []string{"tests/items/sword.test.gd/"}, false)
	require.Error(t, err)

	// Overlapping directory, file, and repeated stable case IDs emit each case once.
	overlapped, err := Select(manifest, []string{
		"tests/items/",
		"tests/items/sword.test.gd",
		"tests/items/sword.test.gd::test_beta",
		"tests/items/sword.test.gd::test_beta",
	}, false)
	require.NoError(t, err)
	require.Len(t, overlapped.Files, 1)
	require.Len(t, overlapped.Files[0].Cases, 2)
	assert.Equal(t, "tests/items/sword.test.gd::test_alpha", overlapped.Files[0].Cases[0].ID)
	assert.Equal(t, "tests/items/sword.test.gd::test_beta", overlapped.Files[0].Cases[1].ID)

	// Project root selector "." matches all files.
	all, err := Select(manifest, []string{"."}, false)
	require.NoError(t, err)
	require.Len(t, all.Files, 2)
}

func TestDiscoverResolvesTransitiveGDTestAndMetadata(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	writeFixture(t, root, "framework/base.gd", `class_name ProjectTest
extends GDTest
`)
	writeFixture(t, root, "tests/example.test.gd", `class_name ExampleTest extends ProjectTest

signal completed(value: int)

func before_case(case: GDTestCaseInfo) -> void:
	pass

func test_default_argument(value: int = 1) -> void:
	pass

func test_rows__only(value: int) -> void:
	pass

func test_rows__cases() -> Array[Variant]:
	return [[1]]

var helper = preload("res://src/helper.gd")
`)
	writeFixture(t, root, "src/helper.gd", "extends RefCounted\n")
	writeFixture(t, root, "tests/not_a_test.test.gd", "extends Node\nfunc test_ignored():\n\tpass\n")

	manifest, err := Discover(root, Options{})
	require.NoError(t, err)
	require.Len(t, manifest.Files, 1)
	assert.Equal(t, "tests/example.test.gd", manifest.Files[0].Path)
	require.Len(t, manifest.Files[0].Cases, 2)
	assert.Equal(t, "tests/example.test.gd::test_rows", manifest.Files[0].Cases[1].ID)
	metadata := scriptByPath(t, manifest, "tests/example.test.gd")
	assert.True(t, metadata.ExtendsGDTest)
	assert.Equal(t, "ExampleTest", metadata.ClassName)
	assert.Equal(t, "ProjectTest", metadata.BaseClass)
	assert.True(t, metadata.HasFocus)
	require.Len(t, metadata.Hooks, 1)
	assert.Equal(t, "before_case", metadata.Hooks[0].Name)
	require.Len(t, metadata.Providers, 1)
	assert.Equal(t, "test_rows", metadata.Providers[0].TestMethod)
	assert.Equal(t, []string{"framework/base.gd", "src/helper.gd"}, metadata.Dependencies)
	assert.False(t, metadata.HasDynamicDependency)
	assert.NotEmpty(t, metadata.StructuralFingerprint)
	assert.NotEmpty(t, metadata.ContentFingerprint)
	assert.NotEmpty(t, manifest.ContentFingerprint)
}

func TestDiscoverResolvesPathBasedInheritance(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	writeFixture(t, root, "base.gd", "extends GDTest\n")
	writeFixture(t, root, "path.test.gd", "extends \"res://base.gd\"\nfunc test_path():\n\tpass\n")
	manifest, err := Discover(root, Options{})
	require.NoError(t, err)
	require.Len(t, manifest.Files, 1)
	require.Len(t, manifest.Files[0].Cases, 1)
	assert.Equal(t, "path.test.gd::test_path", manifest.Files[0].Cases[0].ID)
}

func TestDiscoverManifestIsDeterministicAcrossWorktrees(t *testing.T) {
	t.Parallel()

	first := t.TempDir()
	second := t.TempDir()
	for _, root := range []string{first, second} {
		writeFixture(t, root, "tests/stable.test.gd", "extends GDTest\nfunc test_stable():\n\tpass\n")
		writeFixture(t, root, "src/value.gd", "class_name Value\nextends RefCounted\n")
	}
	one, err := Discover(first, Options{})
	require.NoError(t, err)
	two, err := Discover(second, Options{})
	require.NoError(t, err)
	assert.Equal(t, one, two)
}

func TestStructuralFingerprintIgnoresFunctionBodies(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	filename := filepath.Join(root, "example.test.gd")
	writeFixture(t, root, "example.test.gd", "extends GDTest\nfunc test_value() -> void:\n\tvar value := 1\n")
	first, err := Discover(root, Options{})
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filename, []byte("extends GDTest\nfunc test_value() -> void:\n\tvar value := 2\n"), 0o600))
	second, err := Discover(root, Options{})
	require.NoError(t, err)
	assert.Equal(t, first.StructuralFingerprint, second.StructuralFingerprint)
	assert.NotEqual(t, first.ContentFingerprint, second.ContentFingerprint)
}

func TestStructuralFingerprintTracksClassBaseAndSignals(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name   string
		before string
		after  string
	}{
		{
			"class name",
			"class_name First extends GDTest\nfunc test_value():\n\tpass\n",
			"class_name Second extends GDTest\nfunc test_value():\n\tpass\n",
		},
		{
			"base class",
			"class_name Example extends GDTest\nfunc test_value():\n\tpass\n",
			"class_name Example extends OtherTestBase\nfunc test_value():\n\tpass\n",
		},
		{
			"signal",
			"extends GDTest\nsignal changed(value: int)\nfunc test_value():\n\tpass\n",
			"extends GDTest\nsignal changed(value: String)\nfunc test_value():\n\tpass\n",
		},
	}
	for _, testCase := range tests {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			beforeTree, err := gdparser.ParseString(testCase.before)
			require.NoError(t, err)
			afterTree, err := gdparser.ParseString(testCase.after)
			require.NoError(t, err)
			before, err := inspectScript("example.test.gd", []byte(testCase.before), beforeTree, true)
			require.NoError(t, err)
			after, err := inspectScript("example.test.gd", []byte(testCase.after), afterTree, true)
			require.NoError(t, err)
			assert.NotEqual(t, before.metadata.StructuralFingerprint, after.metadata.StructuralFingerprint)
		})
	}
}

func TestDiscoverReportsSourceLocatedParseFailure(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	writeFixture(t, root, "broken.test.gd", "extends GDTest\nfunc test_broken( -> void:\n\tpass\n")
	_, err := Discover(root, Options{})
	require.Error(t, err)
	assert.ErrorContains(t, err, "broken.test.gd:2:")
}

func TestDiscoverDoesNotApplyGDTestContractsToProductionScripts(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	writeFixture(t, root, "tests/example.test.gd", "extends GDTest\nfunc test_ok():\n\tpass\n")
	writeFixture(t, root, "src/domain.gd", `extends Node
func before_all(value: int) -> int:
	return value
func test_business_rule() -> int:
	return 1
func rows__cases(value: int) -> String:
	return str(value)
`)
	manifest, err := Discover(root, Options{})
	require.NoError(t, err)
	require.Len(t, manifest.Files, 1)
	assert.Equal(t, "tests/example.test.gd", manifest.Files[0].Path)
}

func TestParseValidatesProviders(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name   string
		source string
		want   string
	}{
		{"arguments", "func test_x__cases(value: int) -> Array:\n\treturn []\n", "must take no arguments"},
		{"return type", "func test_x__cases() -> String:\n\treturn \"bad\"\n", "must return Array or Dictionary"},
		{"await", "func test_x__cases() -> Array:\n\treturn await rows()\n", "must be synchronous"},
	}
	for _, testCase := range tests {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			_, err := Parse("provider.test.gd", []byte(testCase.source))
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.want)
		})
	}
}

func TestParseRecognizesTimeoutProvidersWithoutDiscoveringThemAsTests(t *testing.T) {
	t.Parallel()

	file, err := Parse("timeout.test.gd", []byte(`func get_case_timeout() -> float:
	return 2.0

func test_slow() -> void:
	pass

func test_slow__timeout() -> float:
	return 0.25
`))
	require.NoError(t, err)
	require.Len(t, file.Cases, 1)
	assert.Equal(t, "test_slow", file.Cases[0].MethodName)
}

func TestParseValidatesTimeoutProviders(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name   string
		source string
		want   string
	}{
		{"arguments", "func test_x__timeout(value: int) -> float:\n\treturn 1.0\n", "must take no arguments"},
		{"return type", "func test_x__timeout() -> int:\n\treturn 1\n", "must return float"},
		{"missing return type", "func get_case_timeout():\n\treturn 1.0\n", "must return float"},
		{"await", "func test_x__timeout() -> float:\n\treturn await timeout_value()\n", "must be synchronous"},
	}
	for _, testCase := range tests {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			_, err := Parse("timeout.test.gd", []byte(testCase.source))
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.want)
		})
	}
}

func TestParseValidatesTestAndHookContracts(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name   string
		source string
		want   string
	}{
		{"test return", "func test_value() -> int:\n\treturn 1\n", "must return void"},
		{"suite arguments", "func suite(value: int) -> void:\n\tpass\n", "suite must take no arguments"},
		{"suite return", "func suite() -> int:\n\treturn 1\n", "suite must return void"},
		{"hook arguments", "func before_all(case) -> void:\n\tpass\n", "must take 0 argument"},
		{"hook return", "func after_case(case) -> bool:\n\treturn true\n", "must return void"},
		{
			"hook aliases",
			"func before_case(case) -> void:\n\tpass\nfunc before_each(case) -> void:\n\tpass\n",
			"cannot both be defined",
		},
	}
	for _, testCase := range tests {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			_, err := Parse("contract.test.gd", []byte(testCase.source))
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.want)
		})
	}
}

func writeFixture(t *testing.T, root, relative, contents string) {
	t.Helper()
	filename := filepath.Join(root, filepath.FromSlash(relative))
	require.NoError(t, os.MkdirAll(filepath.Dir(filename), 0o700))
	require.NoError(t, os.WriteFile(filename, []byte(contents), 0o600))
}

func scriptByPath(t *testing.T, manifest Manifest, filename string) ScriptMetadata {
	t.Helper()
	for _, script := range manifest.Scripts {
		if script.Path == filename {
			return script
		}
	}
	require.FailNowf(t, "script not found", "script %q not found", filename)
	return ScriptMetadata{}
}

func TestDiscoverIncludesTestsUnderATrustedDirectoryLink(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	shared := t.TempDir()
	writeFixture(t, root, "local.test.gd", "extends GDTest\n\nfunc test_local() -> void:\n\tpass\n")
	writeFixture(t, shared, "linked.test.gd", "extends GDTest\n\nfunc test_linked() -> void:\n\tpass\n")
	linkFixture(t, shared, filepath.Join(root, "shared"))

	manifest, err := Discover(root, Options{
		Patterns: []string{"**/*.test.gd"}, LinkedRoots: []string{"shared"},
	})
	require.NoError(t, err)
	require.Len(t, manifest.Files, 2)
	assert.Equal(t, "local.test.gd", manifest.Files[0].Path)
	assert.Equal(t, "shared/linked.test.gd", manifest.Files[1].Path,
		"a linked test keeps the project's logical path")
	assert.Equal(t, "shared/linked.test.gd::test_linked", manifest.Files[1].Cases[0].ID)

	selected, err := Select(manifest, []string{"shared/linked.test.gd"}, false)
	require.NoError(t, err)
	require.Len(t, selected.Files, 1)
	assert.Equal(t, "shared/linked.test.gd", selected.Files[0].Path)
}

func TestDiscoverLeavesOutAnUntrustedDirectoryLink(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	shared := t.TempDir()
	writeFixture(t, shared, "linked.test.gd", "extends GDTest\n\nfunc test_linked() -> void:\n\tpass\n")
	linkFixture(t, shared, filepath.Join(root, "shared"))

	manifest, err := Discover(root, Options{Patterns: []string{"**/*.test.gd"}})
	require.NoError(t, err)
	assert.Empty(t, manifest.Files, "an untrusted link contributes no tests")
}

func TestDiscoverRejectsAnUnusableTrustedLink(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	_, err := Discover(root, Options{Patterns: []string{"**/*.test.gd"}, LinkedRoots: []string{"absent"}})
	require.Error(t, err)
	assert.ErrorContains(t, err, `linked_roots: resolve "absent"`)
}

func TestDiscoverSkipsALinkedScriptThatLeavesItsAuthorizedRoot(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	elsewhere := t.TempDir()
	writeFixture(t, elsewhere, "stray.test.gd", "extends GDTest\n\nfunc test_stray() -> void:\n\tpass\n")
	linkFixture(t, filepath.Join(elsewhere, "stray.test.gd"), filepath.Join(root, "stray.test.gd"))

	manifest, err := Discover(root, Options{Patterns: []string{"**/*.test.gd"}})
	require.NoError(t, err)
	assert.Empty(t, manifest.Files,
		"discovery must not read a source outside the root that authorizes its path")
}

func TestDiscoverReadsAScriptReachedThroughALinkedFile(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	writeFixture(t, root, "sources/real.test.gd", "extends GDTest\n\nfunc test_real() -> void:\n\tpass\n")
	linkFixture(t, filepath.Join(root, "sources", "real.test.gd"), filepath.Join(root, "alias.test.gd"))

	manifest, err := Discover(root, Options{Patterns: []string{"**/*.test.gd"}})
	require.NoError(t, err)
	require.Len(t, manifest.Files, 2)
	assert.Equal(t, "alias.test.gd", manifest.Files[0].Path)
	assert.Equal(t, "sources/real.test.gd", manifest.Files[1].Path)
}

func linkFixture(t *testing.T, target string, name string) {
	t.Helper()
	if err := os.Symlink(target, name); err != nil {
		t.Skipf("symbolic links are unavailable: %v", err)
	}
}

func TestDiscoverDiagnosticErrorsCarryStructuredLocations(t *testing.T) {
	t.Parallel()

	t.Run("syntax parse error", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		writeFixture(t, root, "tests/broken.test.gd", "extends GDTest\nfunc test_broken( -> void:\n\tpass\n")
		_, err := Discover(root, Options{})
		require.Error(t, err)
		var diagnostic *DiagnosticError
		require.ErrorAs(t, err, &diagnostic)
		assert.Equal(t, "discovery.parse", diagnostic.Code)
		assert.NotEmpty(t, diagnostic.Message)
		require.NotNil(t, diagnostic.Location)
		assert.Equal(t, "tests/broken.test.gd", diagnostic.Location.Path)
		assert.Equal(t, 2, diagnostic.Location.Line)
		assert.Positive(t, diagnostic.Location.Column)
		assert.Equal(t, 2, diagnostic.Location.EndLine)
		assert.GreaterOrEqual(t, diagnostic.Location.EndColumn, diagnostic.Location.Column)
		assert.NotContains(t, diagnostic.Message, root)
		assert.True(t, errors.Unwrap(diagnostic) != nil)
	})

	t.Run("lexer error", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		writeFixture(t, root, "tests/unterminated.test.gd", "extends GDTest\nfunc test_bad() -> void:\n\tvar text := \"unterminated\n")
		_, err := Discover(root, Options{})
		require.Error(t, err)
		var diagnostic *DiagnosticError
		require.ErrorAs(t, err, &diagnostic)
		assert.Equal(t, "discovery.parse", diagnostic.Code)
		require.NotNil(t, diagnostic.Location)
		assert.Equal(t, "tests/unterminated.test.gd", diagnostic.Location.Path)
		assert.Equal(t, 3, diagnostic.Location.Line)
		assert.Positive(t, diagnostic.Location.Column)
	})

	t.Run("static contract error", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		writeFixture(t, root, "tests/contract.test.gd", "extends GDTest\nfunc test_missing(value: int) -> void:\n\tpass\n")
		_, err := Discover(root, Options{})
		require.Error(t, err)
		var diagnostic *DiagnosticError
		require.ErrorAs(t, err, &diagnostic)
		assert.Equal(t, "discovery.static", diagnostic.Code)
		assert.Contains(t, diagnostic.Message, "test_missing__cases")
		require.NotNil(t, diagnostic.Location)
		assert.Equal(t, "tests/contract.test.gd", diagnostic.Location.Path)
		assert.Equal(t, 2, diagnostic.Location.Line)
		assert.Equal(t, 6, diagnostic.Location.Column)
		assert.Equal(t, 2, diagnostic.Location.EndLine)
		assert.Equal(t, 18, diagnostic.Location.EndColumn)
	})

	t.Run("method metadata records half-open identifier spans", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		writeFixture(t, root, "tests/spans.test.gd", "extends GDTest\n\nfunc test_span() -> void:\n\tpass\n")
		manifest, err := Discover(root, Options{})
		require.NoError(t, err)
		script := scriptByPath(t, manifest, "tests/spans.test.gd")
		require.Len(t, script.Methods, 1)
		assert.Equal(t, Location{
			Path:      "tests/spans.test.gd",
			Line:      3,
			Column:    6,
			EndLine:   3,
			EndColumn: 15,
		}, script.Methods[0].Location)
		require.NotNil(t, script.Methods[0].DeclarationSpan)
		assert.Equal(t, 3, script.Methods[0].DeclarationSpan.Line)
		assert.Equal(t, 4, script.Methods[0].DeclarationSpan.EndLine)
	})

	t.Run("method declaration span covers full body without bleeding into trailing lines", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		writeFixture(t, root, "tests/multiline.test.gd", ""+
			"extends GDTest\n"+
			"\n"+
			"func test_first() -> void:\n"+
			"\tvar value := 1\n"+
			"\tif value == 1:\n"+
			"\t\texpect_equal(value, 1)\n"+
			"\n"+
			"func _helper() -> int:\n"+
			"\treturn 2\n"+
			"\n"+
			"func test_second() -> void:\n"+
			"\texpect_equal(_helper(), 2)\n")
		manifest, err := Discover(root, Options{})
		require.NoError(t, err)
		script := scriptByPath(t, manifest, "tests/multiline.test.gd")
		require.Len(t, script.Methods, 3)

		require.NotNil(t, script.Methods[0].DeclarationSpan)
		assert.Equal(t, 3, script.Methods[0].DeclarationSpan.Line)
		assert.Equal(t, 6, script.Methods[0].DeclarationSpan.EndLine)

		require.NotNil(t, script.Methods[2].DeclarationSpan)
		assert.Equal(t, 11, script.Methods[2].DeclarationSpan.Line)
		assert.Equal(t, 12, script.Methods[2].DeclarationSpan.EndLine)
	})

	t.Run("method declaration span handles trailing lambdas, decorators, multiline headers, inline bodies, and nested blocks", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		writeFixture(t, root, "tests/edge_spans.test.gd", ""+
			"extends GDTest\n"+ // 1
			"\n"+ // 2
			"func test_trailing_lambda() -> void:\n"+ // 3
			"\tvar callback := func() -> void:\n"+ // 4
			"\t\texpect_true(true)\n"+ // 5
			"\n"+ // 6
			"\n"+ // 7
			"@warning_ignore(\"unused_variable\")\n"+ // 8
			"func test_decorated(\n"+ // 9
			"\t\tvalue: int = 1,\n"+ // 10
			") -> void:\n"+ // 11
			"\tvar unused := value\n"+ // 12
			"\texpect_equal(value, 1)\n"+ // 13
			"\n"+ // 14
			"func test_inline() -> void: expect_true(true)\n"+ // 15
			"\n"+ // 16
			"func test_nested_blocks() -> void:\n"+ // 17
			"\tfor item in [1, 2]:\n"+ // 18
			"\t\twhile item > 0:\n"+ // 19
			"\t\t\tmatch item:\n"+ // 20
			"\t\t\t\t1:\n"+ // 21
			"\t\t\t\t\tbreak\n"+ // 22
			"\t\t\t\t_:\n"+ // 23
			"\t\t\t\t\tbreak\n"+ // 24
			"\n"+ // 25
			"# trailing comment outside test_nested_blocks\n"+ // 26
			"\n"+ // 27
			"func test_lambda_expressions() -> void:\n"+ // 28
			"\tvar chosen := (func() -> int:\n"+ // 29
			"\t\treturn 1) if true else func() -> int:\n"+ // 30
			"\t\treturn 2\n"+ // 31
			"\n"+ // 32
			"func test_call_with_lambda() -> void:\n"+ // 33
			"\tcall_later(func() -> void:\n"+ // 34
			"\t\texpect_true(true)\n"+ // 35
			"\t)\n"+ // 36
			"\n"+ // 37
			"func test_after_all() -> void:\n"+ // 38
			"\tpass\n") // 39
		manifest, err := Discover(root, Options{})
		require.NoError(t, err)
		script := scriptByPath(t, manifest, "tests/edge_spans.test.gd")
		byName := make(map[string]Symbol, len(script.Methods))
		for _, method := range script.Methods {
			byName[method.Name] = method
		}

		require.NotNil(t, byName["test_trailing_lambda"].DeclarationSpan)
		assert.Equal(t, 3, byName["test_trailing_lambda"].DeclarationSpan.Line)
		assert.Equal(t, 5, byName["test_trailing_lambda"].DeclarationSpan.EndLine,
			"trailing multiline lambda dedent must not bleed across blank lines onto the next method")

		require.NotNil(t, byName["test_decorated"].DeclarationSpan)
		assert.Equal(t, 8, byName["test_decorated"].DeclarationSpan.Line,
			"decorator line above func must be included in declaration span")
		assert.Equal(t, 13, byName["test_decorated"].DeclarationSpan.EndLine)

		require.NotNil(t, byName["test_inline"].DeclarationSpan)
		assert.Equal(t, 15, byName["test_inline"].DeclarationSpan.Line)
		assert.Equal(t, 15, byName["test_inline"].DeclarationSpan.EndLine)

		require.NotNil(t, byName["test_nested_blocks"].DeclarationSpan)
		assert.Equal(t, 17, byName["test_nested_blocks"].DeclarationSpan.Line)
		assert.Equal(t, 24, byName["test_nested_blocks"].DeclarationSpan.EndLine,
			"nested for/while/match blocks must end at the last body line without absorbing trailing comments")

		require.NotNil(t, byName["test_lambda_expressions"].DeclarationSpan)
		assert.Equal(t, 28, byName["test_lambda_expressions"].DeclarationSpan.Line)
		assert.Equal(t, 31, byName["test_lambda_expressions"].DeclarationSpan.EndLine)

		require.NotNil(t, byName["test_call_with_lambda"].DeclarationSpan)
		assert.Equal(t, 33, byName["test_call_with_lambda"].DeclarationSpan.Line)
		assert.Equal(t, 36, byName["test_call_with_lambda"].DeclarationSpan.EndLine)

		require.NotNil(t, byName["test_after_all"].DeclarationSpan)
		assert.Equal(t, 38, byName["test_after_all"].DeclarationSpan.Line)
		assert.Equal(t, 39, byName["test_after_all"].DeclarationSpan.EndLine)
	})

	t.Run("empty-body multiline function header covers full parameter and return-type span", func(t *testing.T) {
		t.Parallel()
		source := "" +
			"extends RefCounted\n" + // 1
			"\n" + // 2
			"@abstract\n" + // 3
			"func compute(\n" + // 4
			"\tfirst: int,\n" + // 5
			"\tsecond: String = \"ok\",\n" + // 6
			") -> Dictionary\n" // 7
		tree, err := gdparser.ParseString(source)
		require.NoError(t, err)
		parsed, err := inspectScript("src/abstract_header.gd", []byte(source), tree, false)
		require.NoError(t, err)
		require.Len(t, parsed.metadata.Methods, 1)
		require.NotNil(t, parsed.metadata.Methods[0].DeclarationSpan)
		assert.Equal(t, 3, parsed.metadata.Methods[0].DeclarationSpan.Line)
		assert.Equal(t, 7, parsed.metadata.Methods[0].DeclarationSpan.EndLine)
	})
}
