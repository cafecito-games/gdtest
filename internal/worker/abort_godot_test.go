package worker_test

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/executor"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/worker"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

const abortProbeSource = `extends GDTest


func test_fatal_abort_surfaces_its_message() -> void:
	OS.crash("PROBE_MARKER_abort_message_should_reach_the_report")
`

// TestGodotFatalAbortReportsExitSignalAndEngineOutput covers the only
// diagnosis a fatal abort leaves behind: the aborting process's own message.
// It reaches gdtest over the output pipes, never over the torn-down transport.
func TestGodotFatalAbortReportsExitSignalAndEngineOutput(t *testing.T) {
	if _, err := exec.LookPath("godot"); err != nil {
		t.Skip("Godot fatal abort test skipped: godot is not on PATH")
	}
	root := repositoryRoot(t)
	project := copyGodotProject(t, root)
	relative := "abort_probe.test.gd"
	require.NoError(t, os.WriteFile(filepath.Join(project, relative), []byte(abortProbeSource), 0o600))
	file, err := discovery.Parse(relative, []byte(abortProbeSource))
	require.NoError(t, err)

	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	process, err := worker.Start(ctx, worker.ProcessOptions{
		Godot: "godot", Project: project, SessionID: "fatal-abort", Generation: 1,
	})
	require.NoError(t, err)

	err = process.Run(ctx, model.TestPlan{
		ProtocolVersion: model.ProtocolVersion, RunID: "fatal-abort", Generation: 1,
		Files: []model.FilePlan{file},
	}, executor.EventSinkFunc(func(model.Event) error {
		return nil
	}))
	var crash *worker.WorkerCrashError
	require.ErrorAs(t, err, &crash)
	assert.Equal(t, relative+"::test_fatal_abort_surfaces_its_message", crash.LastCase)
	assert.NotEmpty(t, crash.ExitStatus, "worker exit status")
	assert.Contains(t, crash.Output, "PROBE_MARKER_abort_message_should_reach_the_report")
	assert.Contains(t, err.Error(), "PROBE_MARKER_abort_message_should_reach_the_report")
}
