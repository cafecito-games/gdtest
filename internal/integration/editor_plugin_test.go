package integration_test

import (
	"bytes"
	"context"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestEditorPluginHeadlessIndependence(t *testing.T) {
	if _, err := exec.LookPath("godot"); err != nil {
		t.Skip("Godot editor independence test skipped: godot is not on PATH")
	}
	repository := repositoryRoot(t)

	cases := []struct {
		name              string
		copyEditorAddon   bool
		projectConfigBody string
	}{
		{
			name:            "without_editor_addon",
			copyEditorAddon: false,
			projectConfigBody: "config_version=5\n\n[application]\nconfig/name=\"headless_no_editor\"\n\n" +
				"[rendering]\nrenderer/rendering_method=\"gl_compatibility\"\n",
		},
		{
			name:            "with_editor_addon_disabled",
			copyEditorAddon: true,
			projectConfigBody: "config_version=5\n\n[application]\nconfig/name=\"headless_disabled_editor\"\n\n" +
				"[rendering]\nrenderer/rendering_method=\"gl_compatibility\"\n\n" +
				"[editor_plugins]\nenabled=PackedStringArray()\n",
		},
	}

	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			projectRoot := t.TempDir()
			require.NoError(t, os.WriteFile(
				filepath.Join(projectRoot, "project.godot"),
				[]byte(testCase.projectConfigBody),
				0o600,
			))
			require.NoError(t, gdtest.InstallRuntime(projectRoot))
			if testCase.copyEditorAddon {
				copyDirectoryTree(
					t,
					filepath.Join(repository, "addons", "gdtest_editor"),
					filepath.Join(projectRoot, "addons", "gdtest_editor"),
				)
			}
			testsDirectory := filepath.Join(projectRoot, "tests")
			require.NoError(t, os.MkdirAll(testsDirectory, 0o750))
			testScript := "extends GDTest\n\n\nfunc test_headless_worker_runs() -> void:\n\texpect_equal(3 * 7, 21)\n"
			require.NoError(t, os.WriteFile(
				filepath.Join(testsDirectory, "headless.test.gd"),
				[]byte(testScript),
				0o600,
			))

			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			defer cancel()
			var output, diagnostics bytes.Buffer
			exitCode := app.Run(ctx, []string{
				"run", "--no-daemon", "--project", projectRoot,
			}, app.IO{Out: &output, Err: &diagnostics})
			require.Equal(
				t,
				app.ExitOK,
				exitCode,
				"output:\n%s\ndiagnostics:\n%s",
				output.String(),
				diagnostics.String(),
			)
			assert.Contains(t, output.String(), "1 passed")
		})
	}
}

func TestEditorPluginSmokeHarness(t *testing.T) {
	if os.Getenv("GDTEST_CHECK_RUNS_EDITOR_HARNESS") == "1" {
		t.Skip("Godot editor smoke harness skipped: scripts/check runs scripts/test-editor directly")
	}
	if _, err := exec.LookPath("godot"); err != nil {
		t.Skip("Godot editor smoke harness skipped: godot is not on PATH")
	}
	repository := repositoryRoot(t)
	ctx, cancel := context.WithTimeout(context.Background(), 120*time.Second)
	defer cancel()

	command := exec.CommandContext(ctx, filepath.Join(repository, "scripts", "test-editor"))
	command.Dir = repository
	command.Env = originalEnvironment
	combinedOutput, err := command.CombinedOutput()
	require.NoError(t, err, "scripts/test-editor failed:\n%s", string(combinedOutput))
	assert.Contains(t, string(combinedOutput), "editor plugin smoke harness passed")
}

func repositoryRoot(t *testing.T) string {
	t.Helper()
	_, filename, _, ok := runtime.Caller(0)
	require.True(t, ok)
	return filepath.Clean(filepath.Join(filepath.Dir(filename), "..", ".."))
}

func copyDirectoryTree(t *testing.T, source string, destination string) {
	t.Helper()
	err := filepath.WalkDir(source, func(path string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		relative, err := filepath.Rel(source, path)
		if err != nil {
			return err
		}
		target := filepath.Join(destination, relative)
		if entry.IsDir() {
			return os.MkdirAll(target, 0o750)
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		return os.WriteFile(target, data, 0o600)
	})
	require.NoError(t, err)
}
