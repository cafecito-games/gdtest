package integration_test

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestListJSONStaticInheritedDynamicParameterizedDuplicateNamesAndNoSideEffects(t *testing.T) {
	requireGodot(t, "list --json integration test")

	root := t.TempDir()
	marker := filepath.Join(root, "side_effect.marker")
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n\n[application]\nconfig/name=\"list-json\"\n")
	timeoutWrite(t, filepath.Join(root, "gdtest.json"), `{"godot":"godot"}`+"\n")
	require.NoError(t, gdtest.InstallRuntime(root))

	timeoutWrite(t, filepath.Join(root, "framework/base.gd"), `class_name SharedSuiteBase
extends GDTest

const MARKER_PATH: String = `+`"`+filepath.ToSlash(marker)+`"`+`

func _touch_marker(source: String) -> void:
	var file: FileAccess = FileAccess.open(MARKER_PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(source)
		file.close()

func before_all() -> void:
	_touch_marker("before_all")

func after_all() -> void:
	_touch_marker("after_all")

func before_suite(_suite: GDTestSuiteInfo) -> void:
	_touch_marker("before_suite")

func after_suite(_suite: GDTestSuiteInfo) -> void:
	_touch_marker("after_suite")

func before_case(_case: GDTestCaseInfo) -> void:
	_touch_marker("before_case")

func after_case(_case: GDTestCaseInfo) -> void:
	_touch_marker("after_case")

func suite() -> void:
	define("shared group", func() -> void:
		test("repeated case", func() -> void:
			_touch_marker("inherited_dynamic")
			expect_true(true)
		)
	)

func test_base_only() -> void:
	_touch_marker("base_method")
	expect_true(true)
`)

	timeoutWrite(t, filepath.Join(root, "tests/comprehensive.test.gd"), `extends SharedSuiteBase

func get_suite_name() -> String:
	return "Comprehensive Suite"

func suite() -> void:
	super()
	define_only("focused outer", func() -> void:
		define("inner", func() -> void:
			test("repeated case", func() -> void:
				_touch_marker("child_dynamic_1")
				expect_true(true)
			)
			test("repeated case", func() -> void:
				_touch_marker("child_dynamic_2")
				expect_true(true)
			)
			test_each("repeated rows", {"alpha": [1], "beta": [2]}, func(value: int) -> void:
				_touch_marker("child_dynamic_row")
				expect_equal(value, value)
			)
		)
	)

func test_plain() -> void:
	_touch_marker("test_plain")
	expect_true(true)

func test_focused__only() -> void:
	_touch_marker("test_focused")
	expect_true(true)

func test_named_rows(value: int) -> void:
	_touch_marker("test_named_rows")
	expect_equal(value, value)

func test_named_rows__cases() -> Dictionary[String, Variant]:
	return {"z_last": [2], "a_first": [1]}

func test_indexed_rows(value: int) -> void:
	_touch_marker("test_indexed_rows")
	expect_equal(value, value)

func test_indexed_rows__cases() -> Array[Variant]:
	return [[10], [20]]
`)

	bootstrapWorktree(t, root)

	runForeground := func(arguments ...string) (int, string, string) {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()
		var stdout, stderr bytes.Buffer
		full := append([]string{"list", "--no-daemon", "--project", root}, arguments...)
		code := app.Run(ctx, full, app.IO{Out: &stdout, Err: &stderr})
		return code, stdout.String(), stderr.String()
	}

	// Foreground cold and warm runs.
	code, coldJSON, coldStderr := runForeground("--json")
	require.Equal(t, app.ExitOK, code, "stdout=%q stderr=%q", coldJSON, coldStderr)
	assert.Empty(t, coldStderr)
	assert.NotContains(t, coldJSON, root)
	coldDocument, err := model.DecodeList([]byte(coldJSON))
	require.NoError(t, err)

	code, warmJSON, warmStderr := runForeground("--json")
	require.Equal(t, app.ExitOK, code, "stdout=%q stderr=%q", warmJSON, warmStderr)
	assert.Empty(t, warmStderr)
	assert.Equal(t, coldJSON, warmJSON, "cold and warm foreground JSON must be identical")
	warmDocument, err := model.DecodeList([]byte(warmJSON))
	require.NoError(t, err)
	assert.Equal(t, coldDocument, warmDocument)

	code, plainForeground, plainStderr := runForeground()
	require.Equal(t, app.ExitOK, code, "stderr=%q", plainStderr)
	assert.Equal(t, splitNonEmptyLines(plainForeground), coldDocument.CaseIDs(), "plain and JSON lists must select identical ordered IDs")

	// Verify rich structure of discovered cases.
	require.Len(t, coldDocument.Files, 1)
	file := coldDocument.Files[0]
	assert.Equal(t, "tests/comprehensive.test.gd", file.Path)
	assert.Equal(t, "Comprehensive Suite", file.Suite.Name)
	require.NotNil(t, file.Suite.Location)
	require.NotNil(t, file.Suite.Location.Line)
	assert.Equal(t, 1, *file.Suite.Location.Line)
	require.Len(t, file.Cases, 11)

	// Inherited dynamic case from framework/base.gd.
	inherited := file.Cases[0]
	assert.Equal(t, "repeated case", inherited.Name)
	assert.Empty(t, inherited.MethodName)
	assert.False(t, inherited.IsOnly)
	require.NotNil(t, inherited.Location)
	assert.Equal(t, "framework/base.gd", inherited.Location.File)
	require.NotNil(t, inherited.Location.Line)
	assert.Positive(t, *inherited.Location.Line)
	require.Len(t, inherited.Suites, 1)
	assert.Equal(t, "shared%20group@0", inherited.Suites[0].ID)
	assert.Equal(t, "shared group", inherited.Suites[0].Name)
	require.NotNil(t, inherited.Suites[0].Location)
	assert.Equal(t, "framework/base.gd", inherited.Suites[0].Location.File)

	// Duplicate display names in nested focused suites have distinct IDs and ordered suite chains.
	duplicateFirst := file.Cases[1]
	duplicateSecond := file.Cases[2]
	assert.Equal(t, "repeated case", duplicateFirst.Name)
	assert.Equal(t, "repeated case", duplicateSecond.Name)
	assert.NotEqual(t, duplicateFirst.ID, duplicateSecond.ID)
	assert.True(t, duplicateFirst.IsOnly)
	assert.True(t, duplicateSecond.IsOnly)
	require.Len(t, duplicateFirst.Suites, 2)
	assert.Equal(t, "focused%20outer@0", duplicateFirst.Suites[0].ID)
	assert.Equal(t, "focused outer", duplicateFirst.Suites[0].Name)
	assert.True(t, duplicateFirst.Suites[0].IsOnly)
	assert.Equal(t, "focused%20outer@0/inner@0", duplicateFirst.Suites[1].ID)
	assert.Equal(t, "inner", duplicateFirst.Suites[1].Name)
	assert.False(t, duplicateFirst.Suites[1].IsOnly)

	// Dynamic test_each rows.
	assert.Equal(t, "alpha", file.Cases[3].ParameterName)
	assert.Equal(t, "beta", file.Cases[4].ParameterName)
	assert.True(t, file.Cases[3].IsOnly)

	// Static, focused, named-parameterized, and indexed-parameterized methods (never repeating base test_base_only).
	assert.Equal(t, "tests/comprehensive.test.gd::test_plain", file.Cases[5].ID)
	assert.Equal(t, "test_plain", file.Cases[5].MethodName)
	assert.False(t, file.Cases[5].IsOnly)
	require.NotNil(t, file.Cases[5].Location)
	require.NotNil(t, file.Cases[5].Location.Column)
	require.NotNil(t, file.Cases[5].Location.EndColumn)

	assert.Equal(t, "tests/comprehensive.test.gd::test_focused", file.Cases[6].ID)
	assert.Equal(t, "test_focused__only", file.Cases[6].MethodName)
	assert.True(t, file.Cases[6].IsOnly)

	assert.Equal(t, "tests/comprehensive.test.gd::test_named_rows[a_first]", file.Cases[7].ID)
	assert.Equal(t, "a_first", file.Cases[7].ParameterName)
	assert.Equal(t, "tests/comprehensive.test.gd::test_named_rows[z_last]", file.Cases[8].ID)
	assert.Equal(t, "z_last", file.Cases[8].ParameterName)

	assert.Equal(t, "tests/comprehensive.test.gd::test_indexed_rows[0]", file.Cases[9].ID)
	assert.Equal(t, "0", file.Cases[9].ParameterName)
	assert.Equal(t, "tests/comprehensive.test.gd::test_indexed_rows[1]", file.Cases[10].ID)
	assert.Equal(t, "1", file.Cases[10].ParameterName)

	// Filtered list parity between plain and JSON.
	code, filteredPlain, filteredPlainStderr := runForeground("--name", "repeated")
	require.Equal(t, app.ExitOK, code, "stderr=%q", filteredPlainStderr)
	code, filteredJSON, filteredJSONStderr := runForeground("--json", "--name", "repeated")
	require.Equal(t, app.ExitOK, code, "stderr=%q", filteredJSONStderr)
	filteredDocument, err := model.DecodeList([]byte(filteredJSON))
	require.NoError(t, err)
	assert.Equal(t, splitNonEmptyLines(filteredPlain), filteredDocument.CaseIDs())
	assert.Len(t, filteredDocument.CaseIDs(), 5)

	// Empty allowed selection via --name.
	code, emptyJSON, emptyStderr := runForeground("--json", "--allow-empty", "--name", "matches_nothing_at_all")
	require.Equal(t, app.ExitOK, code, "stderr=%q", emptyStderr)
	emptyDocument, err := model.DecodeList([]byte(emptyJSON))
	require.NoError(t, err)
	assert.Equal(t, model.ListStatusOK, emptyDocument.Status)
	assert.Empty(t, emptyDocument.Files)

	// Daemon cold and warm runs in a fresh isolated cache and daemon namespace
	// agree with foreground and plain mode.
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
	require.Eventually(t, func() bool {
		statusContext, cancelStatus := context.WithTimeout(daemonContext, 5*time.Second)
		defer cancelStatus()
		var statusStdout, statusStderr bytes.Buffer
		return app.Run(statusContext, []string{"daemon", "status"}, app.IO{Out: &statusStdout, Err: &statusStderr}) == app.ExitOK
	}, 30*time.Second, 50*time.Millisecond, "daemon must become ready on its isolated socket")

	runDaemonCLI := func(arguments ...string) (int, string, string) {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()
		var stdout, stderr bytes.Buffer
		code := app.Run(ctx, arguments, app.IO{Out: &stdout, Err: &stderr})
		return code, stdout.String(), stderr.String()
	}

	daemonCode, daemonColdJSON, daemonColdStderr := runDaemonCLI("list", "--project", root, "--json")
	require.Equal(t, app.ExitOK, daemonCode, "stdout=%q stderr=%q", daemonColdJSON, daemonColdStderr)
	assert.Empty(t, daemonColdStderr)
	assert.NotContains(t, daemonColdJSON, root)
	daemonColdDocument, err := model.DecodeList([]byte(daemonColdJSON))
	require.NoError(t, err)

	daemonCode, daemonWarmJSON, daemonWarmStderr := runDaemonCLI("list", "--project", root, "--json")
	require.Equal(t, app.ExitOK, daemonCode, "stdout=%q stderr=%q", daemonWarmJSON, daemonWarmStderr)
	assert.Empty(t, daemonWarmStderr)
	assert.Equal(t, daemonColdJSON, daemonWarmJSON, "cold and warm daemon JSON must match")
	daemonWarmDocument, err := model.DecodeList([]byte(daemonWarmJSON))
	require.NoError(t, err)

	daemonCode, daemonPlain, daemonPlainStderr := runDaemonCLI("list", "--project", root)
	require.Equal(t, app.ExitOK, daemonCode, "stderr=%q", daemonPlainStderr)
	assert.Equal(t, splitNonEmptyLines(daemonPlain), daemonWarmDocument.CaseIDs())

	// Foreground and daemon agree on IDs, order, files, and content fingerprint.
	assert.Equal(t, coldDocument.CaseIDs(), daemonColdDocument.CaseIDs())
	assert.Equal(t, coldDocument.Files, daemonColdDocument.Files)
	assert.Equal(t, coldDocument.ContentFingerprint, daemonColdDocument.ContentFingerprint)
	assert.Equal(t, daemonColdDocument, daemonWarmDocument)

	// Discovery must never execute test bodies or lifecycle hooks.
	_, statError := os.Stat(marker)
	assert.ErrorIs(t, statError, os.ErrNotExist, "discovery executed a hook or case body")
}

func TestListJSONParseAndRegistrationErrorsFailClosedAndRecover(t *testing.T) {
	requireGodot(t, "list --json error and recovery test")

	root := t.TempDir()
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n\n[application]\nconfig/name=\"list-json-errors\"\n")
	timeoutWrite(t, filepath.Join(root, "gdtest.json"), `{"godot":"godot"}`+"\n")
	require.NoError(t, gdtest.InstallRuntime(root))
	timeoutWrite(t, filepath.Join(root, "tests/good.test.gd"), `extends GDTest

func test_good() -> void:
	expect_true(true)
`)
	flawedPath := filepath.Join(root, "tests/flawed.test.gd")

	runJSON := func(arguments ...string) (int, string, string) {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()
		var stdout, stderr bytes.Buffer
		full := append([]string{"list", "--no-daemon", "--project", root, "--json"}, arguments...)
		code := app.Run(ctx, full, app.IO{Out: &stdout, Err: &stderr})
		return code, stdout.String(), stderr.String()
	}

	// 1. Parse error: fail closed with location and no partial tree.
	timeoutWrite(t, flawedPath, "extends GDTest\nfunc test_broken( -> void:\n\tpass\n")
	code, stdoutOutput, stderrOutput := runJSON()
	require.Equal(t, app.ExitError, code)
	assert.Empty(t, stderrOutput)
	assert.NotContains(t, stdoutOutput, root)
	parseDocument, err := model.DecodeList([]byte(stdoutOutput))
	require.NoError(t, err, "stdout=%q", stdoutOutput)
	assert.Equal(t, model.ListStatusError, parseDocument.Status)
	assert.Empty(t, parseDocument.Files)
	require.Len(t, parseDocument.Diagnostics, 1)
	assert.Equal(t, "discovery.parse", parseDocument.Diagnostics[0].Code)
	require.NotNil(t, parseDocument.Diagnostics[0].Location)
	assert.Equal(t, "tests/flawed.test.gd", parseDocument.Diagnostics[0].Location.File)
	require.NotNil(t, parseDocument.Diagnostics[0].Location.Line)
	assert.Equal(t, 2, *parseDocument.Diagnostics[0].Location.Line)
	require.NotNil(t, parseDocument.Diagnostics[0].Location.Column)
	assert.Positive(t, *parseDocument.Diagnostics[0].Location.Column)

	// 2. Dynamic registration error: fail closed with locations and no partial tree.
	timeoutWrite(t, flawedPath, `extends GDTest

func get_suite_name() -> Variant:
	return 42

func test_bad_provider(value: int) -> void:
	expect_equal(value, 1)

func test_bad_provider__cases() -> Array[Variant]:
	expect_true(true)
	return [[1]]
`)
	code, stdoutOutput, stderrOutput = runJSON()
	require.Equal(t, app.ExitError, code)
	assert.Empty(t, stderrOutput)
	assert.NotContains(t, stdoutOutput, root)
	registrationDocument, err := model.DecodeList([]byte(stdoutOutput))
	require.NoError(t, err, "stdout=%q", stdoutOutput)
	assert.Equal(t, model.ListStatusError, registrationDocument.Status)
	assert.Empty(t, registrationDocument.Files, "registration error must not publish partial tree from good.test.gd")
	require.Len(t, registrationDocument.Diagnostics, 2)
	sawLineLocated := false
	sawLineOmitted := false
	for _, diagnostic := range registrationDocument.Diagnostics {
		assert.Equal(t, "worker.discovery", diagnostic.Code)
		require.NotNil(t, diagnostic.Location)
		assert.Equal(t, "tests/flawed.test.gd", diagnostic.Location.File)
		if diagnostic.Location.Line != nil {
			assert.Equal(t, 10, *diagnostic.Location.Line)
			sawLineLocated = true
		} else {
			sawLineOmitted = true
		}
	}
	assert.True(t, sawLineLocated, "assertion during discovery must expose 1-based line")
	assert.True(t, sawLineOmitted, "unknown line from Godot must be omitted rather than invented")

	// 3. Fix flawed.test.gd and repeat twice: recovers cleanly with no duplicates or cached errors.
	timeoutWrite(t, flawedPath, `extends GDTest

func test_recovered() -> void:
	expect_true(true)
`)
	code, firstOutput, firstStderr := runJSON()
	require.Equal(t, app.ExitOK, code, "stdout=%q stderr=%q", firstOutput, firstStderr)
	assert.Empty(t, firstStderr)
	assert.NotContains(t, firstOutput, root)
	recoveredFirst, err := model.DecodeList([]byte(firstOutput))
	require.NoError(t, err)
	assert.Equal(t, []string{
		"tests/flawed.test.gd::test_recovered",
		"tests/good.test.gd::test_good",
	}, recoveredFirst.CaseIDs())

	code, secondOutput, secondStderr := runJSON()
	require.Equal(t, app.ExitOK, code, "stdout=%q stderr=%q", secondOutput, secondStderr)
	assert.Equal(t, firstOutput, secondOutput, "repeated discovery after recovery must be idempotent")

	// 4. Invalid selector fails closed, then valid selector succeeds.
	code, badSelectorOutput, badSelectorStderr := runJSON("tests/does_not_exist.test.gd")
	require.Equal(t, app.ExitError, code)
	assert.Empty(t, badSelectorStderr)
	badSelectorDocument, err := model.DecodeList([]byte(badSelectorOutput))
	require.NoError(t, err)
	assert.Equal(t, model.ListStatusError, badSelectorDocument.Status)
	assert.Empty(t, badSelectorDocument.Files)
	require.Len(t, badSelectorDocument.Diagnostics, 1)
	assert.Equal(t, "selection.invalid", badSelectorDocument.Diagnostics[0].Code)

	code, goodSelectorOutput, goodSelectorStderr := runJSON("tests/good.test.gd")
	require.Equal(t, app.ExitOK, code, "stdout=%q stderr=%q", goodSelectorOutput, goodSelectorStderr)
	goodSelectorDocument, err := model.DecodeList([]byte(goodSelectorOutput))
	require.NoError(t, err)
	assert.Equal(t, []string{"tests/good.test.gd::test_good"}, goodSelectorDocument.CaseIDs())
}

func splitNonEmptyLines(value string) []string {
	trimmed := strings.TrimSpace(value)
	if trimmed == "" {
		return nil
	}
	return strings.Split(trimmed, "\n")
}
