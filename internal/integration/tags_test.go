package integration_test

import (
	"bytes"
	"context"
	"path/filepath"
	"testing"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestTagsInheritRefreshWarmDiscoveryAndFailClosedOnInvalidDeclarations(t *testing.T) {
	requireGodot(t, "tags integration test")

	root := t.TempDir()
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n\n[application]\nconfig/name=\"tags-integration\"\n")
	timeoutWrite(t, filepath.Join(root, "gdtest.json"), `{"godot":"godot"}`+"\n")
	require.NoError(t, gdtest.InstallRuntime(root))

	timeoutWrite(t, filepath.Join(root, "framework/base.gd"), `# @tags: shared-base
class_name TaggedBaseSuite
extends GDTest
`)

	validTaggedSource := func(methodTag string, dynamicTag string) string {
		return `# @tags: smoke, unit
extends TaggedBaseSuite

const FAKE_STRING_TAG: String = "# @tags: ignored-inline"
const FAKE_MULTILINE_TAG: String = """
# @tags: ignored-multiline
"""
# Normal comment mentioning @tags in prose.

func suite() -> void:
	define("outer", func() -> void:
		define("inner", func() -> void:
			test("leaf", func() -> void:
				expect_true(true)
			, false, 0.0, ["` + dynamicTag + `", "smoke"])
			test_each("rows", {"a": [1], "b": [2]}, func(value: int) -> void:
				expect_equal(value, value)
			, false, 0.0, ["generated/dynamic"])
		, false, 0.0, ["inner-suite"])
		test("outer sibling", func() -> void:
			expect_true(true)
		)
	, false, 0.0, ["outer-suite"])
	test("root sibling", func() -> void:
		expect_true(true)
	)

# @tags: ` + methodTag + `
func test_parameterized(value: int) -> void:
	expect_equal(value, value)

func test_parameterized__cases() -> Dictionary[String, Variant]:
	return {"one": [1], "two": [2]}

func test_plain() -> void:
	expect_true(true)
`
	}

	untaggedSource := `extends GDTest

func test_untagged() -> void:
	expect_true(true)
`

	taggedPath := filepath.Join(root, "tests/tagged.test.gd")
	untaggedPath := filepath.Join(root, "tests/untagged.test.gd")
	timeoutWrite(t, taggedPath, validTaggedSource("method-v1", "case-v1"))
	timeoutWrite(t, untaggedPath, untaggedSource)
	bootstrapWorktree(t, root)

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
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()
		var stdout, stderr bytes.Buffer
		code := app.Run(ctx, arguments, app.IO{Out: &stdout, Err: &stderr})
		return code, stdout.String(), stderr.String()
	}

	listJSON := func(noDaemon bool) (int, model.ListDocument, string) {
		args := []string{"list", "--json", "--project", root}
		if noDaemon {
			args = append(args, "--no-daemon")
		}
		code, stdout, stderr := runCLI(args...)
		document, err := model.DecodeList([]byte(stdout))
		require.NoError(t, err, "stdout=%q stderr=%q", stdout, stderr)
		assert.NotContains(t, stdout, root)
		return code, document, stderr
	}

	// Cold and warm daemon discovery.
	code, firstDocument, stderr := listJSON(false)
	require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
	assert.Empty(t, stderr)
	code, warmDocument, stderr := listJSON(false)
	require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
	assert.Equal(t, firstDocument.Files, warmDocument.Files)

	// Foreground agrees with daemon.
	code, foregroundDocument, stderr := listJSON(true)
	require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
	assert.Equal(t, firstDocument.Files, foregroundDocument.Files)

	require.Len(t, firstDocument.Files, 2)
	taggedFile := firstDocument.Files[0]
	assert.Equal(t, "tests/tagged.test.gd", taggedFile.Path)
	assert.Equal(t, []string{"shared-base", "smoke", "unit"}, taggedFile.Suite.Tags)
	byName := make(map[string]model.ListCase, len(taggedFile.Cases))
	for _, testCase := range taggedFile.Cases {
		byName[testCase.Name] = testCase
	}
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "outer-suite", "inner-suite", "case-v1"}, byName["leaf"].Tags)
	require.Len(t, byName["leaf"].Suites, 2)
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "outer-suite"}, byName["leaf"].Suites[0].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "outer-suite", "inner-suite"}, byName["leaf"].Suites[1].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "outer-suite", "inner-suite", "generated/dynamic"}, byName["rows [a]"].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "outer-suite", "inner-suite", "generated/dynamic"}, byName["rows [b]"].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "outer-suite"}, byName["outer sibling"].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit"}, byName["root sibling"].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "method-v1"}, byName["Parameterized [one]"].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "method-v1"}, byName["Parameterized [two]"].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit"}, byName["Plain"].Tags)

	untaggedFile := firstDocument.Files[1]
	assert.Equal(t, "tests/untagged.test.gd", untaggedFile.Path)
	assert.Empty(t, untaggedFile.Suite.Tags)
	require.Len(t, untaggedFile.Cases, 1)
	assert.Empty(t, untaggedFile.Cases[0].Tags)

	// Rename ONLY a static tag and a dynamic tag: warm daemon discovery must refresh without changing IDs.
	originalIDs := firstDocument.CaseIDs()
	timeoutWrite(t, taggedPath, validTaggedSource("method-v2", "case-v2"))
	code, renamedDocument, stderr := listJSON(false)
	require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
	assert.Equal(t, originalIDs, renamedDocument.CaseIDs(), "renaming tags must not change stable IDs")
	renamedByName := make(map[string]model.ListCase, len(renamedDocument.Files[0].Cases))
	for _, testCase := range renamedDocument.Files[0].Cases {
		renamedByName[testCase.Name] = testCase
	}
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "outer-suite", "inner-suite", "case-v2"}, renamedByName["leaf"].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "method-v2"}, renamedByName["Parameterized [one]"].Tags)
	assert.Equal(t, []string{"shared-base", "smoke", "unit", "method-v2"}, renamedByName["Parameterized [two]"].Tags)

	// Fail closed on malformed static tag declaration (source-located error, exit 2, empty files).
	timeoutWrite(t, taggedPath, `# @tags: BadUpper
extends TaggedBaseSuite

func test_plain() -> void:
	expect_true(true)
`)
	code, invalidStaticDoc, _ := listJSON(false)
	require.Equal(t, app.ExitError, code)
	assert.Equal(t, model.ListStatusError, invalidStaticDoc.Status)
	assert.Empty(t, invalidStaticDoc.Files)
	require.NotEmpty(t, invalidStaticDoc.Diagnostics)
	assert.Equal(t, "discovery.static", invalidStaticDoc.Diagnostics[0].Code)
	require.NotNil(t, invalidStaticDoc.Diagnostics[0].Location)
	assert.Equal(t, "tests/tagged.test.gd", invalidStaticDoc.Diagnostics[0].Location.File)
	require.NotNil(t, invalidStaticDoc.Diagnostics[0].Location.Line)
	assert.Equal(t, 1, *invalidStaticDoc.Diagnostics[0].Location.Line)

	// Fail closed on malformed dynamic tag declaration (source-located worker error, exit 2, empty files).
	timeoutWrite(t, taggedPath, `extends TaggedBaseSuite

func suite() -> void:
	test("bad dynamic tag", func() -> void:
		expect_true(true)
	, false, 0.0, ["BadDynamic"])
`)
	code, invalidDynamicDoc, _ := listJSON(false)
	require.Equal(t, app.ExitError, code)
	assert.Equal(t, model.ListStatusError, invalidDynamicDoc.Status)
	assert.Empty(t, invalidDynamicDoc.Files)
	require.NotEmpty(t, invalidDynamicDoc.Diagnostics)
	assert.Equal(t, "worker.discovery", invalidDynamicDoc.Diagnostics[0].Code)
	require.NotNil(t, invalidDynamicDoc.Diagnostics[0].Location)
	assert.Equal(t, "tests/tagged.test.gd", invalidDynamicDoc.Diagnostics[0].Location.File)
	require.NotNil(t, invalidDynamicDoc.Diagnostics[0].Location.Line)
	assert.Positive(t, *invalidDynamicDoc.Diagnostics[0].Location.Line)

	// Restore valid source and confirm clean idempotent recovery with no duplicate results.
	timeoutWrite(t, taggedPath, validTaggedSource("method-v2", "case-v2"))
	code, recoveredDocument, stderr := listJSON(false)
	require.Equal(t, app.ExitOK, code, "stderr=%q", stderr)
	assert.Equal(t, originalIDs, recoveredDocument.CaseIDs())
	assert.Equal(t, renamedDocument.Files, recoveredDocument.Files)

	// Run the suite end-to-end through the daemon and verify all cases pass.
	runCode, runOut, runErr := runCLI("run", "--project", root)
	require.Equal(t, app.ExitOK, runCode, "stdout=%q stderr=%q", runOut, runErr)
	assert.Contains(t, runOut, "9 passed")

	// Path neutrality: an identical checkout in another directory produces identical Files and IDs.
	cloneRoot := t.TempDir()
	timeoutWrite(t, filepath.Join(cloneRoot, "project.godot"), "config_version=5\n\n[application]\nconfig/name=\"tags-integration\"\n")
	timeoutWrite(t, filepath.Join(cloneRoot, "gdtest.json"), `{"godot":"godot"}`+"\n")
	require.NoError(t, gdtest.InstallRuntime(cloneRoot))
	timeoutWrite(t, filepath.Join(cloneRoot, "framework/base.gd"), `# @tags: shared-base
class_name TaggedBaseSuite
extends GDTest
`)
	timeoutWrite(t, filepath.Join(cloneRoot, "tests/tagged.test.gd"), validTaggedSource("method-v2", "case-v2"))
	timeoutWrite(t, filepath.Join(cloneRoot, "tests/untagged.test.gd"), untaggedSource)
	bootstrapWorktree(t, cloneRoot)
	cloneCode, cloneStdout, cloneStderr := runCLI("list", "--no-daemon", "--json", "--project", cloneRoot)
	require.Equal(t, app.ExitOK, cloneCode, "stderr=%q", cloneStderr)
	assert.NotContains(t, cloneStdout, cloneRoot)
	cloneDocument, err := model.DecodeList([]byte(cloneStdout))
	require.NoError(t, err)
	assert.Equal(t, recoveredDocument.Files, cloneDocument.Files)
}
