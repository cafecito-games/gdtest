package app

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/testhome"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestListHelpDocumentsJSONFlag(t *testing.T) {
	t.Parallel()
	var stdout bytes.Buffer
	var stderr bytes.Buffer

	exitCode := Run(context.Background(), []string{"list", "--help"}, IO{Out: &stdout, Err: &stderr})

	require.Equal(t, ExitOK, exitCode)
	assert.Empty(t, stderr.String())
	assert.Contains(t, stdout.String(), "--json")
	assert.Contains(t, stdout.String(), "--allow-empty")
	assert.Contains(t, stdout.String(), "--no-daemon")
	assert.Contains(t, stdout.String(), "--suite")
	assert.Contains(t, stdout.String(), "--suite-id")
	assert.Contains(t, stdout.String(), "--affected")
}

func TestSuiteFlagsDocumentedAcrossListRunAndWatchAndFailClosedOnMalformedInputs(t *testing.T) {
	testhome.Isolate(t)

	for _, commandName := range []string{"list", "run", "watch"} {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{commandName, "--help"}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitOK, exitCode, commandName)
		assert.Empty(t, stderr.String())
		assert.Contains(t, stdout.String(), "--suite")
		assert.Contains(t, stdout.String(), "--suite-id")
		assert.Contains(t, stdout.String(), "--affected")
		assert.Contains(t, stdout.String(), "--only")
	}

	root := newTestProject(t)

	t.Run("list json rejects malformed suite selector", func(t *testing.T) {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", "--suite", "Broken::",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitError, exitCode)
		assert.Empty(t, stderr.String())
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusError, document.Status)
		assert.Empty(t, document.Files)
		require.Len(t, document.Diagnostics, 1)
		assert.Equal(t, "selection.invalid", document.Diagnostics[0].Code)
		assert.Contains(t, document.Diagnostics[0].Message, "empty suite segment")
	})

	t.Run("list json succeeds on empty affected set even with suite selector", func(t *testing.T) {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", "--suite", "Inventory", "--affected", "README.md",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
		assert.Empty(t, stderr.String())
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusOK, document.Status)
		assert.Empty(t, document.Files)
	})

	t.Run("list json fails closed on unknown suite in empty project unless allow-empty", func(t *testing.T) {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", "--suite", "Missing",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitError, exitCode)
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusError, document.Status)
		require.Len(t, document.Diagnostics, 1)
		assert.Equal(t, "selection.invalid", document.Diagnostics[0].Code)
		assert.Contains(t, document.Diagnostics[0].Message, "unknown suite selector(s): Missing")

		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", "--allow-empty", "--suite", "Missing",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
		document, err = model.DecodeList(stdout.Bytes())
		require.NoError(t, err)
		assert.Equal(t, model.ListStatusOK, document.Status)
		assert.Empty(t, document.Files)
	})
}

func TestListJSONEmptyProjectAndAllowEmpty(t *testing.T) {
	testhome.Isolate(t)
	root := newTestProject(t)

	t.Run("empty project emits valid ok document", func(t *testing.T) {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json",
		}, IO{Out: &stdout, Err: &stderr})

		require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
		assert.Empty(t, stderr.String())
		assert.NotContains(t, stdout.String(), root)
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListSchemaVersion, document.SchemaVersion)
		assert.Equal(t, model.ListStatusOK, document.Status)
		assert.Equal(t, uint64(1), document.Generation)
		assert.NotEmpty(t, document.ContentFingerprint)
		assert.Empty(t, document.Files)
		assert.Empty(t, document.Diagnostics)
	})

	t.Run("unmatched selector with allow-empty emits unambiguous empty ok document", func(t *testing.T) {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", "--allow-empty", "missing.test.gd",
		}, IO{Out: &stdout, Err: &stderr})

		require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
		assert.Empty(t, stderr.String())
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusOK, document.Status)
		assert.Empty(t, document.Files)
		assert.Contains(t, stdout.String(), `"files":[]`)
	})

	t.Run("unknown selector without allow-empty fails closed with structured diagnostic", func(t *testing.T) {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", "missing.test.gd",
		}, IO{Out: &stdout, Err: &stderr})

		require.Equal(t, ExitError, exitCode)
		assert.Empty(t, stderr.String())
		assert.NotContains(t, stdout.String(), root)
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusError, document.Status)
		assert.Empty(t, document.Files)
		require.Len(t, document.Diagnostics, 1)
		assert.Equal(t, "selection.invalid", document.Diagnostics[0].Code)
		assert.Contains(t, document.Diagnostics[0].Message, "missing.test.gd")
		assert.Nil(t, document.Diagnostics[0].Location)
	})

	t.Run("absolute selector path is scrubbed from error diagnostic", func(t *testing.T) {
		var stdout, stderr bytes.Buffer
		absoluteSelector := filepath.Join(root, "tests", "example.test.gd")
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", absoluteSelector,
		}, IO{Out: &stdout, Err: &stderr})

		require.Equal(t, ExitError, exitCode)
		assert.NotContains(t, stdout.String(), root)
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusError, document.Status)
		require.Len(t, document.Diagnostics, 1)
		assert.Equal(t, "selection.invalid", document.Diagnostics[0].Code)
	})
}

func TestListJSONReportsParseAndStaticErrorsWithoutPartialTreeOrPathLeaks(t *testing.T) {
	testhome.Isolate(t)
	root := newTestProject(t)

	goodPath := filepath.Join(root, "tests", "good.test.gd")
	badPath := filepath.Join(root, "tests", "broken.test.gd")
	require.NoError(t, os.MkdirAll(filepath.Dir(goodPath), 0o700))
	require.NoError(t, os.WriteFile(goodPath, []byte("extends GDTest\nfunc test_ok() -> void:\n\tpass\n"), 0o600))
	require.NoError(t, os.WriteFile(badPath, []byte("extends GDTest\nfunc test_broken( -> void:\n\tpass\n"), 0o600))

	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{
		"list", "--project", root, "--no-daemon", "--json",
	}, IO{Out: &stdout, Err: &stderr})

	require.Equal(t, ExitError, exitCode)
	assert.Empty(t, stderr.String())
	assert.NotContains(t, stdout.String(), root)
	document, err := model.DecodeList(stdout.Bytes())
	require.NoError(t, err, "stdout=%q", stdout.String())
	assert.Equal(t, model.ListStatusError, document.Status)
	assert.Empty(t, document.Files, "discovery error must not publish a partial tree from good.test.gd")
	require.Len(t, document.Diagnostics, 1)
	assert.Equal(t, "discovery.parse", document.Diagnostics[0].Code)
	require.NotNil(t, document.Diagnostics[0].Location)
	assert.Equal(t, "tests/broken.test.gd", document.Diagnostics[0].Location.File)
	require.NotNil(t, document.Diagnostics[0].Location.Line)
	require.NotNil(t, document.Diagnostics[0].Location.Column)
	assert.Equal(t, 2, *document.Diagnostics[0].Location.Line)
	assert.Positive(t, *document.Diagnostics[0].Location.Column)

	// Replacing the parse error with a static contract error exposes discovery.static with exact span.
	require.NoError(t, os.WriteFile(badPath, []byte("extends GDTest\nfunc test_missing(value: int) -> void:\n\tpass\n"), 0o600))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"list", "--project", root, "--no-daemon", "--json",
	}, IO{Out: &stdout, Err: &stderr})

	require.Equal(t, ExitError, exitCode)
	assert.Empty(t, stderr.String())
	assert.NotContains(t, stdout.String(), root)
	document, err = model.DecodeList(stdout.Bytes())
	require.NoError(t, err, "stdout=%q", stdout.String())
	assert.Equal(t, model.ListStatusError, document.Status)
	assert.Empty(t, document.Files)
	require.Len(t, document.Diagnostics, 1)
	assert.Equal(t, "discovery.static", document.Diagnostics[0].Code)
	assert.Contains(t, document.Diagnostics[0].Message, "test_missing__cases")
	require.NotNil(t, document.Diagnostics[0].Location)
	assert.Equal(t, "tests/broken.test.gd", document.Diagnostics[0].Location.File)
	require.NotNil(t, document.Diagnostics[0].Location.Line)
	require.NotNil(t, document.Diagnostics[0].Location.Column)
	assert.Equal(t, 2, *document.Diagnostics[0].Location.Line)
	assert.Equal(t, 6, *document.Diagnostics[0].Location.Column)

	// Removing the broken file recovers cleanly without leaking stale errors.
	require.NoError(t, os.Remove(badPath))
	stdout.Reset()
	stderr.Reset()
	exitCode = Run(context.Background(), []string{
		"list", "--project", root, "--no-daemon", "--json", "--allow-empty", "nonexistent.test.gd",
	}, IO{Out: &stdout, Err: &stderr})

	require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
	document, err = model.DecodeList(stdout.Bytes())
	require.NoError(t, err)
	assert.Equal(t, model.ListStatusOK, document.Status)
	assert.Empty(t, document.Diagnostics)
}

func TestListJSONKeepsUnfollowedLinkWarningsOffStdout(t *testing.T) {
	testhome.Isolate(t)
	root := newTestProject(t)
	target := t.TempDir()
	if err := os.Symlink(target, filepath.Join(root, "linked_dir")); err != nil {
		t.Skipf("symbolic links unavailable: %v", err)
	}

	var stdout, stderr bytes.Buffer
	exitCode := Run(context.Background(), []string{
		"list", "--project", root, "--no-daemon", "--json",
	}, IO{Out: &stdout, Err: &stderr})

	require.Equal(t, ExitOK, exitCode, "stderr=%q", stderr.String())
	assert.Contains(t, stderr.String(), "linked_dir", "unfollowed link warning stays on stderr")
	assert.NotContains(t, stdout.String(), "warning:", "stdout must contain only valid JSON")
	document, err := model.DecodeList(stdout.Bytes())
	require.NoError(t, err, "stdout=%q", stdout.String())
	assert.Equal(t, model.ListStatusOK, document.Status)
	assert.Empty(t, document.Files)
}

func TestListJSONConfigAndProjectErrorsScrubWorktreePaths(t *testing.T) {
	testhome.Isolate(t)

	t.Run("missing project.godot", func(t *testing.T) {
		nonProject := t.TempDir()
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", nonProject, "--no-daemon", "--json",
		}, IO{Out: &stdout, Err: &stderr})

		require.Equal(t, ExitError, exitCode)
		assert.Empty(t, stderr.String())
		assert.NotContains(t, stdout.String(), nonProject)
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusError, document.Status)
		require.Len(t, document.Diagnostics, 1)
		assert.Equal(t, "config.invalid", document.Diagnostics[0].Code)
	})

	t.Run("invalid only mode", func(t *testing.T) {
		root := newTestProject(t)
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", "--only", "invalid-mode",
		}, IO{Out: &stdout, Err: &stderr})

		require.Equal(t, ExitError, exitCode)
		assert.Empty(t, stderr.String())
		assert.NotContains(t, stdout.String(), root)
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusError, document.Status)
		require.Len(t, document.Diagnostics, 1)
		assert.Equal(t, "config.invalid", document.Diagnostics[0].Code)
		assert.Contains(t, document.Diagnostics[0].Message, "invalid-mode")
	})

	t.Run("invalid gdtest.json", func(t *testing.T) {
		root := newTestProject(t)
		require.NoError(t, os.WriteFile(filepath.Join(root, "gdtest.json"), []byte(`{"unknown_key": true}`), 0o600))
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json",
		}, IO{Out: &stdout, Err: &stderr})

		require.Equal(t, ExitError, exitCode)
		assert.Empty(t, stderr.String())
		assert.NotContains(t, stdout.String(), root)
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusError, document.Status)
		require.Len(t, document.Diagnostics, 1)
		assert.Equal(t, "config.invalid", document.Diagnostics[0].Code)
	})
}

func TestListPlainModePreservesErrorOnStderr(t *testing.T) {
	testhome.Isolate(t)
	root := newTestProject(t)
	var stdout, stderr bytes.Buffer

	exitCode := Run(context.Background(), []string{
		"list", "--project", root, "--no-daemon", "missing.test.gd",
	}, IO{Out: &stdout, Err: &stderr})

	require.Equal(t, ExitError, exitCode)
	assert.Empty(t, stdout.String())
	assert.Contains(t, stderr.String(), "gdtest:")
	assert.Contains(t, stderr.String(), "missing.test.gd")
}

func TestListDiagnosticsFromErrorSanitizesManifestErrors(t *testing.T) {
	t.Parallel()
	root := "/tmp/example-worktree"
	err := &manifestErrors{
		generation:         7,
		contentFingerprint: "deadbeef",
		errors: []model.DiscoveryError{
			{
				Code:     "worker.discovery",
				Message:  "failed in " + root + "/tests/a.test.gd",
				Location: &model.Location{File: root + "/tests/a.test.gd", Line: -1},
			},
			{
				Code:     "",
				Message:  "bad registration",
				Location: &model.Location{File: "res://tests/b.test.gd", Line: 12},
			},
		},
	}

	generation, fingerprint, diagnostics := listDiagnosticsFromError(
		"worker.error", 0, "", err, sanitizeListRoots(root, ""),
	)
	assert.Equal(t, uint64(7), generation)
	assert.Equal(t, "deadbeef", fingerprint)
	require.Len(t, diagnostics, 2)

	assert.Equal(t, "worker.discovery", diagnostics[0].Code)
	assert.Equal(t, "failed in tests/a.test.gd", diagnostics[0].Message)
	require.NotNil(t, diagnostics[0].Location)
	assert.Equal(t, "tests/a.test.gd", diagnostics[0].Location.File)
	assert.Nil(t, diagnostics[0].Location.Line, "negative worker line must not be invented")

	assert.Equal(t, "worker.discovery", diagnostics[1].Code)
	require.NotNil(t, diagnostics[1].Location)
	assert.Equal(t, "tests/b.test.gd", diagnostics[1].Location.File)
	require.NotNil(t, diagnostics[1].Location.Line)
	assert.Equal(t, 12, *diagnostics[1].Location.Line)
}

func TestListJSONScrubsSymlinkedWorktreeRootWhenProjectOmitted(t *testing.T) {
	testhome.Isolate(t)
	root := newTestProject(t)
	canonicalRoot, err := filepath.EvalSymlinks(root)
	require.NoError(t, err)
	subdirectory := filepath.Join(root, "tests", "nested")
	require.NoError(t, os.MkdirAll(subdirectory, 0o700))

	linkParent := t.TempDir()
	symlinkRoot := filepath.Join(linkParent, "symlinked-worktree")
	if err := os.Symlink(root, symlinkRoot); err != nil {
		t.Skipf("symbolic links unavailable: %v", err)
	}
	symlinkSelector := filepath.Join(symlinkRoot, "tests", "example.test.gd")

	check := func(t *testing.T, workingDirectory string) {
		t.Helper()
		t.Chdir(workingDirectory)

		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--no-daemon", "--json", symlinkSelector,
		}, IO{Out: &stdout, Err: &stderr})

		require.Equal(t, ExitError, exitCode)
		assert.Empty(t, stderr.String())
		output := stdout.String()
		assert.NotContains(t, output, symlinkRoot)
		assert.NotContains(t, output, canonicalRoot)
		assert.NotContains(t, output, root)
		document, decodeErr := model.DecodeList(stdout.Bytes())
		require.NoError(t, decodeErr, "stdout=%q", output)
		assert.Equal(t, model.ListStatusError, document.Status)
		assert.Empty(t, document.Files)
		assert.Contains(t, output, `"files":[]`)
		require.Len(t, document.Diagnostics, 1)
		assert.Equal(t, "selection.invalid", document.Diagnostics[0].Code)
		assert.Contains(t, document.Diagnostics[0].Message, "tests/example.test.gd")
	}

	t.Run("from symlinked project root", func(t *testing.T) {
		check(t, symlinkRoot)
	})

	t.Run("from subdirectory of symlinked project", func(t *testing.T) {
		check(t, filepath.Join(symlinkRoot, "tests", "nested"))
	})
}

func TestTagFlagsDocumentedAndFailClosedAcrossListRunAndWatch(t *testing.T) {
	testhome.Isolate(t)

	for _, commandName := range []string{"list", "run", "watch"} {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{commandName, "--help"}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitOK, exitCode, commandName)
		assert.Empty(t, stderr.String())
		assert.Contains(t, stdout.String(), "--tag")
		assert.Contains(t, stdout.String(), "--exclude-tag")
		assert.Contains(t, stdout.String(), "--tag-match")
	}

	root := newTestProject(t)

	invalidFlagCases := []struct {
		name        string
		flags       []string
		wantMessage string
	}{
		{name: "invalid tag match mode", flags: []string{"--tag-match", "bogus"}, wantMessage: "invalid tag match mode"},
		{name: "uppercase tag match mode", flags: []string{"--tag-match", "ANY"}, wantMessage: "invalid tag match mode"},
		{name: "empty explicit tag match mode", flags: []string{"--tag-match", ""}, wantMessage: "invalid tag match mode"},
		{name: "uppercase include tag", flags: []string{"--tag", "Smoke"}, wantMessage: "invalid --tag value"},
		{name: "comma include tag", flags: []string{"--tag", "smoke,unit"}, wantMessage: "invalid --tag value"},
		{name: "empty include tag", flags: []string{"--tag", ""}, wantMessage: "invalid --tag value"},
		{name: "malformed exclude tag", flags: []string{"--exclude-tag", "-slow"}, wantMessage: "invalid --exclude-tag value"},
		{name: "invalid tag before empty affected", flags: []string{"--tag", "BadUpper", "--affected", "README.md"}, wantMessage: "invalid --tag value"},
		{name: "invalid match mode before empty affected", flags: []string{"--tag-match", "invalid", "--affected", "README.md"}, wantMessage: "invalid tag match mode"},
	}

	for _, testCase := range invalidFlagCases {
		t.Run("list json "+testCase.name, func(t *testing.T) {
			var stdout, stderr bytes.Buffer
			arguments := append([]string{"list", "--project", root, "--no-daemon", "--json"}, testCase.flags...)
			exitCode := Run(context.Background(), arguments, IO{Out: &stdout, Err: &stderr})
			require.Equal(t, ExitError, exitCode)
			assert.Empty(t, stderr.String())
			assert.NotContains(t, stdout.String(), root)
			document, err := model.DecodeList(stdout.Bytes())
			require.NoError(t, err, "stdout=%q", stdout.String())
			assert.Equal(t, model.ListStatusError, document.Status)
			assert.Empty(t, document.Files)
			assert.Contains(t, stdout.String(), `"files":[]`)
			require.Len(t, document.Diagnostics, 1)
			assert.Equal(t, "selection.invalid", document.Diagnostics[0].Code)
			assert.Contains(t, document.Diagnostics[0].Message, testCase.wantMessage)
		})

		t.Run("run "+testCase.name, func(t *testing.T) {
			var stdout, stderr bytes.Buffer
			arguments := append([]string{"run", "--project", root, "--no-daemon"}, testCase.flags...)
			exitCode := Run(context.Background(), arguments, IO{Out: &stdout, Err: &stderr})
			require.Equal(t, ExitError, exitCode)
			assert.Contains(t, stderr.String(), testCase.wantMessage)
		})

		t.Run("watch "+testCase.name, func(t *testing.T) {
			var stdout, stderr bytes.Buffer
			arguments := append([]string{"watch", "--project", root, "--no-daemon"}, testCase.flags...)
			exitCode := Run(context.Background(), arguments, IO{Out: &stdout, Err: &stderr})
			require.Equal(t, ExitError, exitCode)
			assert.Contains(t, stderr.String(), testCase.wantMessage)
		})
	}

	t.Run("valid tag filters succeed on empty affected set across list and run", func(t *testing.T) {
		var stdout, stderr bytes.Buffer
		exitCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json",
			"--tag", "smoke", "--tag", "smoke", "--exclude-tag", "slow", "--tag-match", "all",
			"--affected", "README.md",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
		assert.Empty(t, stderr.String())
		document, err := model.DecodeList(stdout.Bytes())
		require.NoError(t, err, "stdout=%q", stdout.String())
		assert.Equal(t, model.ListStatusOK, document.Status)
		assert.Empty(t, document.Files)

		stdout.Reset()
		stderr.Reset()
		exitCode = Run(context.Background(), []string{
			"run", "--project", root, "--no-daemon",
			"--tag", "smoke", "--exclude-tag", "slow", "--tag-match", "all",
			"--affected", "README.md",
		}, IO{Out: &stdout, Err: &stderr})
		require.Equal(t, ExitOK, exitCode, "stderr=%q stdout=%q", stderr.String(), stdout.String())
		assert.Contains(t, stdout.String(), "no tests were affected")
	})

	t.Run("unmatched or contradictory tag filter fails closed in empty project unless allow-empty", func(t *testing.T) {
		for _, flags := range [][]string{
			{"--tag", "smoke"},
			{"--tag", "smoke", "--exclude-tag", "smoke"},
			{"--exclude-tag", "slow"},
		} {
			var stdout, stderr bytes.Buffer
			exitCode := Run(context.Background(), append([]string{
				"list", "--project", root, "--no-daemon", "--json",
			}, flags...), IO{Out: &stdout, Err: &stderr})
			require.Equal(t, ExitError, exitCode, "flags=%v", flags)
			document, err := model.DecodeList(stdout.Bytes())
			require.NoError(t, err, "stdout=%q", stdout.String())
			assert.Equal(t, model.ListStatusError, document.Status)
			assert.Empty(t, document.Files)
			require.Len(t, document.Diagnostics, 1)
			assert.Equal(t, "selection.invalid", document.Diagnostics[0].Code)
			assert.Contains(t, document.Diagnostics[0].Message, "tag filter matched no tests")

			stdout.Reset()
			stderr.Reset()
			exitCode = Run(context.Background(), append([]string{
				"list", "--project", root, "--no-daemon", "--json", "--allow-empty",
			}, flags...), IO{Out: &stdout, Err: &stderr})
			require.Equal(t, ExitOK, exitCode, "flags=%v stderr=%q stdout=%q", flags, stderr.String(), stdout.String())
			document, err = model.DecodeList(stdout.Bytes())
			require.NoError(t, err, "stdout=%q", stdout.String())
			assert.Equal(t, model.ListStatusOK, document.Status)
			assert.Empty(t, document.Files)
		}
	})

	t.Run("flags before and after positional selectors parse identically", func(t *testing.T) {
		var beforeOut, beforeErr bytes.Buffer
		beforeCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", "--allow-empty",
			"--tag", "smoke", "--exclude-tag", "slow", "tests/items/",
		}, IO{Out: &beforeOut, Err: &beforeErr})
		require.Equal(t, ExitOK, beforeCode, "stderr=%q stdout=%q", beforeErr.String(), beforeOut.String())

		var afterOut, afterErr bytes.Buffer
		afterCode := Run(context.Background(), []string{
			"list", "--project", root, "--no-daemon", "--json", "--allow-empty",
			"tests/items/", "--tag", "smoke", "--exclude-tag", "slow",
		}, IO{Out: &afterOut, Err: &afterErr})
		require.Equal(t, ExitOK, afterCode, "stderr=%q stdout=%q", afterErr.String(), afterOut.String())
		assert.Equal(t, beforeOut.String(), afterOut.String())
	})
}
