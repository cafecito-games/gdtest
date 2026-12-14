package integration_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	"github.com/cafecito-games/gdtest/internal/app"
	"github.com/cafecito-games/gdtest/internal/daemon"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/service"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// Two Godot applications can mount one shared source tree at the same res://
// path through a relative directory link. The engine reads such a tree, so a
// run that walks past it reports success over a suite it never executed. The
// orchestration therefore has to carry the trusted link end to end: discovery,
// selectors, content identity and execution, in the foreground and through the
// daemon alike.
func TestCLIRunsTestsMountedThroughATrustedDirectoryLink(t *testing.T) {
	requireGodot(t, "linked directory test")

	workspace := t.TempDir()
	root := filepath.Join(workspace, "game")
	shared := filepath.Join(workspace, "core")
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n")
	timeoutWrite(t, filepath.Join(root, "gdtest.json"),
		`{"godot":"godot","linked_roots":["shared"]}`+"\n")
	require.NoError(t, gdtest.InstallRuntime(root))
	timeoutWrite(t, filepath.Join(root, "local.test.gd"), `extends GDTest

func test_local() -> void:
	expect_true(true)
`)
	timeoutWrite(t, filepath.Join(shared, "linked.test.gd"), `extends GDTest

func test_linked() -> void:
	expect_true(true)
`)
	// The link is relative, as a shared tree mounted by several projects is.
	require.NoError(t, os.Symlink(filepath.Join("..", "core"), filepath.Join(root, "shared")))

	t.Run("list reports the linked suite at its logical path", func(t *testing.T) {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		var output, diagnostics bytes.Buffer
		code := app.Run(ctx, []string{"list", "--no-daemon", "--project", root},
			app.IO{Out: &output, Err: &diagnostics})

		require.Equal(t, app.ExitOK, code, "%s\n%s", output.String(), diagnostics.String())
		assert.Contains(t, output.String(), "shared/linked.test.gd::test_linked")
		assert.Contains(t, output.String(), "local.test.gd::test_local")
	})

	t.Run("an explicit selector resolves a linked file", func(t *testing.T) {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		var output, diagnostics bytes.Buffer
		code := app.Run(ctx,
			[]string{"run", "--no-daemon", "--project", root, "shared/linked.test.gd"},
			app.IO{Out: &output, Err: &diagnostics})

		require.Equal(t, app.ExitOK, code, "%s\n%s", output.String(), diagnostics.String())
		assert.Contains(t, output.String(), "1 passed")
	})

	t.Run("the foreground run executes every mounted case", func(t *testing.T) {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
		defer cancel()
		var output, diagnostics bytes.Buffer
		code := app.Run(ctx, []string{"run", "--no-daemon", "--project", root},
			app.IO{Out: &output, Err: &diagnostics})

		require.Equal(t, app.ExitOK, code, "%s\n%s", output.String(), diagnostics.String())
		assert.Contains(t, output.String(), "2 passed",
			"a linked suite must run beside the project's own")
	})

	// The daemon reconciles the project itself, so a plan it accepts proves
	// that its own view of the tree reaches behind the link: a generation
	// computed without the linked sources would reject this plan, and a worker
	// leased against it would execute a file the session does not track.
	t.Run("the daemon reconciles and runs a mounted case", func(t *testing.T) {
		sessions := service.NewSessionServiceWithOptions(service.ServiceOptions{MaxWorkers: 1})
		defer func() {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			assert.NoError(t, sessions.Close(ctx))
		}()

		const testID = "shared/linked.test.gd::test_linked"
		payload, err := json.Marshal(service.RunRequest{
			SessionID: "linked-root-session",
			Project:   root,
			Godot:     "godot",
			Plan: model.TestPlan{
				ProtocolVersion: model.ProtocolVersion,
				RunID:           "linked-root-run",
				Generation:      1,
				Files: []model.FilePlan{{
					Path: "shared/linked.test.gd",
					Cases: []model.CasePlan{{
						ID: testID, Name: "Linked", MethodName: "test_linked", Line: 3,
					}},
				}},
			},
			WorkerMaxRuns: 100,
		})
		require.NoError(t, err)

		ctx, cancel := context.WithTimeout(t.Context(), 3*time.Minute)
		defer cancel()
		var finished []model.Event
		_, err = sessions.Handle(ctx, daemon.Request{
			ID: "linked-root-request", Method: "session.run", Payload: payload,
		}, func(value any) error {
			event, ok := value.(model.Event)
			if !ok {
				return fmt.Errorf("daemon event has type %T, want model.Event", value)
			}
			if event.Type == model.EventCaseFinished {
				finished = append(finished, event)
			}
			return nil
		})
		require.NoError(t, err)
		require.Len(t, finished, 1)
		assert.Equal(t, testID, finished[0].TestID)
		assert.Equal(t, "pass", finished[0].Status)

		// Editing the mounted source has to move the session's generation on.
		// A session that cannot see behind the link would still report the
		// generation this plan was built against and lease a worker holding the
		// superseded script.
		timeoutWrite(t, filepath.Join(shared, "linked.test.gd"), `extends GDTest

func test_linked() -> void:
	expect_true(false)
`)
		_, err = sessions.Handle(ctx, daemon.Request{
			ID: "linked-root-stale-request", Method: "session.run", Payload: payload,
		}, func(any) error { return nil })
		require.Error(t, err)
		assert.ErrorContains(t, err, "source generation changed from 1 to 2")
	})
}

// A project that mounts a tree without trusting it keeps the old behaviour of
// leaving it out, but it can no longer do so quietly: the omission is the whole
// defect, so the run says which link it walked past. Adding a link changes no
// file content, so the warning cannot come from a discovery result reused on
// content identity; this runs the project before the link exists precisely to
// leave such a result behind.
func TestCLIWarnsAboutADirectoryLinkItDidNotFollow(t *testing.T) {
	requireGodot(t, "unfollowed directory link test")

	workspace := t.TempDir()
	root := filepath.Join(workspace, "game")
	shared := filepath.Join(workspace, "core")
	timeoutWrite(t, filepath.Join(root, "project.godot"), "config_version=5\n")
	timeoutWrite(t, filepath.Join(root, "gdtest.json"), `{"godot":"godot"}`+"\n")
	require.NoError(t, gdtest.InstallRuntime(root))
	timeoutWrite(t, filepath.Join(root, "local.test.gd"), `extends GDTest

func test_local() -> void:
	expect_true(true)
`)
	timeoutWrite(t, filepath.Join(shared, "linked.test.gd"), `extends GDTest

func test_linked() -> void:
	expect_true(true)
`)
	warmCtx, cancelWarm := context.WithTimeout(context.Background(), 3*time.Minute)
	var warmOutput, warmDiagnostics bytes.Buffer
	warmCode := app.Run(warmCtx, []string{"run", "--no-daemon", "--project", root},
		app.IO{Out: &warmOutput, Err: &warmDiagnostics})
	cancelWarm()
	require.Equal(t, app.ExitOK, warmCode, "%s\n%s", warmOutput.String(), warmDiagnostics.String())
	require.NotContains(t, warmDiagnostics.String(), "directory link",
		"there is no link to report yet")

	require.NoError(t, os.Symlink(filepath.Join("..", "core"), filepath.Join(root, "shared")))

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	var output, diagnostics bytes.Buffer
	code := app.Run(ctx, []string{"run", "--no-daemon", "--project", root},
		app.IO{Out: &output, Err: &diagnostics})

	require.Equal(t, app.ExitOK, code, "%s\n%s", output.String(), diagnostics.String())
	assert.Contains(t, output.String(), "1 passed")
	assert.Contains(t, diagnostics.String(), `"shared" is a directory link that was not followed`)
	assert.Contains(t, diagnostics.String(), "linked_roots")

	var benchOutput, benchDiagnostics bytes.Buffer
	benchCtx, cancelBench := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancelBench()
	app.Run(benchCtx, []string{"bench", "--no-daemon", "--allow-empty", "--project", root},
		app.IO{Out: &benchOutput, Err: &benchDiagnostics})
	assert.Contains(t, benchDiagnostics.String(), `"shared" is a directory link that was not followed`,
		"benchmark discovery walks the same tree and must report the same omission")
}
