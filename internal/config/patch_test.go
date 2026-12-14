package config

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"testing"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func defaultUserSnapshot() UserSnapshot {
	return UserSnapshot{
		Exists:  false,
		User:    UserDefaults(),
		Present: map[string]bool{},
	}
}

func TestDecodePatchRejectsUnknownRunOnlyUserOnlyAndConflictingKeys(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name     string
		payload  string
		field    string
		fragment string
	}{
		{
			name:     "unknown top level key",
			payload:  `{"unset": ["jobs"]}`,
			field:    "unset",
			fragment: `unknown field "unset"`,
		},
		{
			name:     "case mismatched expected_revision",
			payload:  `{"Expected_Revision": "absent"}`,
			field:    "Expected_Revision",
			fragment: `unknown field "Expected_Revision"`,
		},
		{
			name:     "invalid expected_revision format",
			payload:  `{"expected_revision": "not-a-sha256"}`,
			field:    "expected_revision",
			fragment: "expected_revision",
		},
		{
			name:     "run-only flag affected in set",
			payload:  `{"set": {"affected": ["src/a.gd"]}}`,
			field:    "affected",
			fragment: "unknown or non-project field",
		},
		{
			name:     "run-only flag no_daemon in set",
			payload:  `{"set": {"no_daemon": true}}`,
			field:    "no_daemon",
			fragment: "unknown or non-project field",
		},
		{
			name:     "user-only key max_workers in set",
			payload:  `{"set": {"max_workers": 8}}`,
			field:    "max_workers",
			fragment: "unknown or non-project field",
		},
		{
			name:     "case mismatched key in set",
			payload:  `{"set": {"Jobs": 2}}`,
			field:    "Jobs",
			fragment: "unknown or non-project field",
		},
		{
			name:     "unknown key in reset",
			payload:  `{"reset": ["strict_todo"]}`,
			field:    "strict_todo",
			fragment: "unknown or non-project field",
		},
		{
			name:     "duplicate key in reset",
			payload:  `{"reset": ["jobs", "jobs"]}`,
			field:    "jobs",
			fragment: `duplicate key "jobs"`,
		},
		{
			name:     "conflict between set and reset",
			payload:  `{"set": {"jobs": 2}, "reset": ["jobs"]}`,
			field:    "jobs",
			fragment: `cannot both set and reset "jobs"`,
		},
		{
			name:     "conflict between leak_check and leak_check.policy in set",
			payload:  `{"set": {"leak_check": {"policy": "warn"}, "leak_check.policy": "off"}}`,
			field:    "leak_check",
			fragment: "cannot set both leak_check",
		},
		{
			name:     "conflict between leak_check in set and leak_check.ignore in reset",
			payload:  `{"set": {"leak_check": {"policy": "warn"}}, "reset": ["leak_check.ignore"]}`,
			field:    "leak_check",
			fragment: "cannot set leak_check while resetting",
		},
		{
			name:     "duplicate key inside set JSON",
			payload:  `{"set": {"jobs": 1, "jobs": 2}}`,
			field:    "set.jobs",
			fragment: `duplicate key "jobs"`,
		},
	}

	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			_, err := DecodePatchBytes([]byte(testCase.payload))
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.fragment)
			var fieldErr *FieldError
			require.ErrorAs(t, err, &fieldErr)
			assert.Equal(t, testCase.field, fieldErr.Field)
		})
	}
}

func TestPatchDryRunApplyResetPreservesUnrelatedKeysAndIsIdempotent(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	configPath := filepath.Join(root, Filename)
	initial := `{
  "linked_roots": [
    "shared"
  ],
  "jobs": 4,
  "case_timeout": "20s",
  "leak_check": {
    "policy": "warn",
    "ignore": [
      "Timer"
    ]
  },
  "test_doubles": [
    {
      "source": "src/inventory.gd",
      "output": "doubles/inventory_double.gd"
    }
  ],
  "profiles": {
    "Quick checks": {
      "description": "Fast smoke checks",
      "tags": [
        "smoke"
      ]
    }
  }
}
`
	require.NoError(t, os.WriteFile(configPath, []byte(initial), 0o600))
	initialRevision := Revision([]byte(initial))

	// Dry run previews changes without modifying disk.
	patch, err := DecodePatchBytes([]byte(`{
		"expected_revision": "` + initialRevision + `",
		"set": {"jobs": 0, "partition": "suite", "leak_check.policy": "off"},
		"reset": ["case_timeout", "leak_check.ignore"]
	}`))
	require.NoError(t, err)
	plan, err := PlanPatch(root, defaultUserSnapshot(), patch, false)
	require.NoError(t, err)
	assert.True(t, plan.Changed)
	assert.True(t, plan.ShouldWrite)
	assert.Equal(t, 0, plan.Inspection.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceProject, plan.Inspection.Sources["jobs"])
	assert.Equal(t, "suite", plan.Inspection.Effective.Partition)
	assert.Equal(t, model.ConfigSourceDefault, plan.Inspection.Sources["case_timeout"])
	assert.Equal(t, "off", plan.Inspection.Effective.LeakCheck.Policy)
	assert.Equal(t, model.ConfigSourceProject, plan.Inspection.Sources["leak_check.policy"])
	assert.Equal(t, model.ConfigSourceDefault, plan.Inspection.Sources["leak_check.ignore"])

	diskAfterDryRun, err := os.ReadFile(configPath)
	require.NoError(t, err)
	assert.Equal(t, initial, string(diskAfterDryRun), "dry run must make zero filesystem changes")

	// Apply writes atomically and preserves file mode and unrelated keys verbatim.
	result, err := ApplyPatch(root, defaultUserSnapshot(), patch)
	require.NoError(t, err)
	assert.True(t, result.Applied)
	assert.True(t, result.Plan.Changed)
	info, err := os.Stat(configPath)
	require.NoError(t, err)
	assert.Equal(t, fs.FileMode(0o600), info.Mode().Perm(), "existing file mode must be preserved")

	appliedBytes, err := os.ReadFile(configPath)
	require.NoError(t, err)
	assert.Equal(t, string(result.Plan.CandidateBytes), string(appliedBytes))
	// Unrelated keys remain intact without injecting omitted defaults like tag_match or class_name.
	assert.Contains(t, string(appliedBytes), `"linked_roots"`)
	assert.Contains(t, string(appliedBytes), `"shared"`)
	assert.Contains(t, string(appliedBytes), `"test_doubles"`)
	assert.Contains(t, string(appliedBytes), `"doubles/inventory_double.gd"`)
	assert.NotContains(t, string(appliedBytes), `"class_name"`)
	assert.Contains(t, string(appliedBytes), `"Quick checks"`)
	assert.NotContains(t, string(appliedBytes), `"tag_match"`)

	// Reapplying the exact desired state is idempotent and writes nothing.
	reapplyPatch, err := DecodePatchBytes([]byte(`{
		"expected_revision": "` + result.Plan.NextRevision + `",
		"set": {"jobs": 0, "partition": "suite", "leak_check.policy": "off"},
		"reset": ["case_timeout", "leak_check.ignore"]
	}`))
	require.NoError(t, err)
	reapplyResult, err := ApplyPatch(root, defaultUserSnapshot(), reapplyPatch)
	require.NoError(t, err)
	assert.True(t, reapplyResult.Applied)
	assert.False(t, reapplyResult.Plan.Changed)
	assert.Equal(t, result.Plan.NextRevision, reapplyResult.Plan.NextRevision)

	// Resetting the last leak_check subkey removes the empty leak_check object cleanly.
	resetLeakPatch, err := DecodePatchBytes([]byte(`{
		"expected_revision": "` + reapplyResult.Plan.NextRevision + `",
		"reset": ["leak_check.policy"]
	}`))
	require.NoError(t, err)
	resetLeakResult, err := ApplyPatch(root, defaultUserSnapshot(), resetLeakPatch)
	require.NoError(t, err)
	assert.Equal(t, model.ConfigSourceDefault, resetLeakResult.Plan.Inspection.Sources["leak_check"])
	assert.Equal(t, model.ConfigSourceDefault, resetLeakResult.Plan.Inspection.Sources["leak_check.policy"])
	assert.NotContains(t, string(resetLeakResult.Plan.CandidateBytes), `"leak_check"`)
}

func TestPatchNewFileAndEmptyResetBehavior(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	configPath := filepath.Join(root, Filename)

	// Resetting when gdtest.json is absent is a clean no-op that does not create a spurious file.
	resetAbsent, err := DecodePatchBytes([]byte(`{"expected_revision": "absent", "reset": ["jobs"]}`))
	require.NoError(t, err)
	noopResult, err := ApplyPatch(root, defaultUserSnapshot(), resetAbsent)
	require.NoError(t, err)
	assert.True(t, noopResult.Applied)
	assert.False(t, noopResult.Plan.Changed)
	assert.False(t, noopResult.Plan.NextExists)
	assert.Equal(t, RevisionAbsent, noopResult.Plan.NextRevision)
	_, statErr := os.Stat(configPath)
	assert.ErrorIs(t, statErr, fs.ErrNotExist)

	// Creating gdtest.json when absent uses mode 0644 and canonical 2-space formatting + newline.
	createPatch, err := DecodePatchBytes([]byte(`{"expected_revision": "absent", "set": {"jobs": 2}}`))
	require.NoError(t, err)
	created, err := ApplyPatch(root, defaultUserSnapshot(), createPatch)
	require.NoError(t, err)
	assert.True(t, created.Applied)
	assert.True(t, created.Plan.Changed)
	assert.True(t, created.Plan.NextExists)
	info, err := os.Stat(configPath)
	require.NoError(t, err)
	assert.Equal(t, fs.FileMode(0o644), info.Mode().Perm())
	written, err := os.ReadFile(configPath)
	require.NoError(t, err)
	assert.Equal(t, "{\n  \"jobs\": 2\n}\n", string(written))

	// Resetting all keys in an existing gdtest.json leaves "{}\n" instead of deleting the file.
	clearPatch, err := DecodePatchBytes([]byte(`{"expected_revision": "` + created.Plan.NextRevision + `", "reset": ["jobs"]}`))
	require.NoError(t, err)
	cleared, err := ApplyPatch(root, defaultUserSnapshot(), clearPatch)
	require.NoError(t, err)
	assert.True(t, cleared.Applied)
	assert.True(t, cleared.Plan.Changed)
	written, err = os.ReadFile(configPath)
	require.NoError(t, err)
	assert.Equal(t, "{}\n", string(written))
}

type failingRenameFileSystem struct {
	osPatchFileSystem
	failStage  error
	failRename error
}

func (f failingRenameFileSystem) stage(directory string, content []byte, mode fs.FileMode) (string, error) {
	if f.failStage != nil {
		return "", f.failStage
	}
	return f.osPatchFileSystem.stage(directory, content, mode)
}

func (f failingRenameFileSystem) rename(from string, to string) error {
	if f.failRename != nil {
		return f.failRename
	}
	return f.osPatchFileSystem.rename(from, to)
}

func TestApplyPatchFailClosedPreservesOriginalBytesAcrossAllFailurePaths(t *testing.T) {
	t.Parallel()

	t.Run("mid-apply concurrent edit is rejected and temp file removed", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		configPath := filepath.Join(root, Filename)
		original := "{\n  \"jobs\": 2\n}\n"
		concurrent := "{\n  \"jobs\": 3\n}\n"
		require.NoError(t, os.WriteFile(configPath, []byte(original), 0o600))

		patch, err := DecodePatchBytes([]byte(`{"expected_revision": "` + Revision([]byte(original)) + `", "set": {"jobs": 4}}`))
		require.NoError(t, err)
		_, err = applyPatchWithHooks(root, defaultUserSnapshot(), patch, osPatchFileSystem{}, func() error {
			return os.WriteFile(configPath, []byte(concurrent), 0o600)
		})
		var mismatchErr *RevisionMismatchError
		require.ErrorAs(t, err, &mismatchErr)
		assert.Equal(t, Revision([]byte(original)), mismatchErr.Expected)
		assert.Equal(t, Revision([]byte(concurrent)), mismatchErr.Actual)

		disk, readErr := os.ReadFile(configPath)
		require.NoError(t, readErr)
		assert.Equal(t, concurrent, string(disk), "concurrent edit must remain intact")
		entries, listErr := os.ReadDir(root)
		require.NoError(t, listErr)
		assert.Len(t, entries, 1, "staged temp file must be cleaned up")

		// Retrying with the reloaded revision succeeds cleanly.
		retryPatch, err := DecodePatchBytes([]byte(`{"expected_revision": "` + Revision([]byte(concurrent)) + `", "set": {"jobs": 4}}`))
		require.NoError(t, err)
		retried, err := ApplyPatch(root, defaultUserSnapshot(), retryPatch)
		require.NoError(t, err)
		assert.True(t, retried.Applied)
		assert.Equal(t, 4, retried.Plan.Inspection.Effective.Jobs)
	})

	t.Run("rename failure cleans up temp file and preserves original bytes", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		configPath := filepath.Join(root, Filename)
		original := "{\n  \"jobs\": 2\n}\n"
		require.NoError(t, os.WriteFile(configPath, []byte(original), 0o600))

		patch, err := DecodePatchBytes([]byte(`{"expected_revision": "` + Revision([]byte(original)) + `", "set": {"jobs": 5}}`))
		require.NoError(t, err)
		_, err = applyPatchWithHooks(root, defaultUserSnapshot(), patch, failingRenameFileSystem{
			failRename: errors.New("simulated rename failure"),
		}, nil)
		var ioErr *IOError
		require.ErrorAs(t, err, &ioErr)
		assert.Equal(t, "write", ioErr.Op)

		disk, readErr := os.ReadFile(configPath)
		require.NoError(t, readErr)
		assert.Equal(t, original, string(disk))
		entries, listErr := os.ReadDir(root)
		require.NoError(t, listErr)
		assert.Len(t, entries, 1, "staged temp file must be removed after rename failure")
	})

	t.Run("symlink and directory targets fail closed", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		outside := filepath.Join(t.TempDir(), "outside.json")
		require.NoError(t, os.WriteFile(outside, []byte(`{"jobs": 2}`), 0o600))
		require.NoError(t, os.Symlink(outside, filepath.Join(root, Filename)))

		patch, err := DecodePatchBytes([]byte(`{"expected_revision": "absent", "set": {"jobs": 3}}`))
		require.NoError(t, err)
		_, err = ApplyPatch(root, defaultUserSnapshot(), patch)
		var unsafeErr *UnsafeTargetError
		require.ErrorAs(t, err, &unsafeErr)
		outsideBytes, readErr := os.ReadFile(outside)
		require.NoError(t, readErr)
		assert.Equal(t, `{"jobs": 2}`, string(outsideBytes))

		dirRoot := t.TempDir()
		require.NoError(t, os.Mkdir(filepath.Join(dirRoot, Filename), 0o700))
		_, err = ApplyPatch(dirRoot, defaultUserSnapshot(), patch)
		require.ErrorAs(t, err, &unsafeErr)
	})

	t.Run("corrupt existing gdtest.json is never replaced with defaults", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		configPath := filepath.Join(root, Filename)
		corrupt := `{"jobs": 2, broken`
		require.NoError(t, os.WriteFile(configPath, []byte(corrupt), 0o600))

		patch, err := DecodePatchBytes([]byte(`{"expected_revision": "` + Revision([]byte(corrupt)) + `", "set": {"jobs": 3}}`))
		require.NoError(t, err)
		_, err = ApplyPatch(root, defaultUserSnapshot(), patch)
		require.Error(t, err)

		disk, readErr := os.ReadFile(configPath)
		require.NoError(t, readErr)
		assert.Equal(t, corrupt, string(disk))
	})

	t.Run("invalid patch value leaves original bytes intact", func(t *testing.T) {
		t.Parallel()
		root := t.TempDir()
		configPath := filepath.Join(root, Filename)
		original := "{\n  \"case_timeout\": \"30s\"\n}\n"
		require.NoError(t, os.WriteFile(configPath, []byte(original), 0o600))

		patch, err := DecodePatchBytes([]byte(`{"expected_revision": "` + Revision([]byte(original)) + `", "set": {"case_timeout": "0s"}}`))
		require.NoError(t, err)
		_, err = ApplyPatch(root, defaultUserSnapshot(), patch)
		var fieldErr *FieldError
		require.ErrorAs(t, err, &fieldErr)
		assert.Equal(t, "case_timeout", fieldErr.Field)

		disk, readErr := os.ReadFile(configPath)
		require.NoError(t, readErr)
		assert.Equal(t, original, string(disk))
	})
}
