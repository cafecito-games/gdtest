package config

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestDecodeProjectRejectsCaseMismatchesNullsDuplicatesAndBadNumbers(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name     string
		document string
		field    string
		fragment string
	}{
		{
			name:     "top level uppercase Jobs",
			document: `{"Jobs": 2}`,
			field:    "Jobs",
			fragment: `unknown field "Jobs"`,
		},
		{
			name:     "top level mixed case Only_Mode",
			document: `{"Only_Mode": "forbid"}`,
			field:    "Only_Mode",
			fragment: `unknown field "Only_Mode"`,
		},
		{
			name:     "top level case variant alongside lowercase",
			document: `{"jobs": 2, "Jobs": 4}`,
			field:    "Jobs",
			fragment: `unknown field "Jobs"`,
		},
		{
			name:     "top level duplicate key",
			document: `{"jobs": 2, "jobs": 4}`,
			field:    "jobs",
			fragment: `duplicate key "jobs"`,
		},
		{
			name:     "leak_check uppercase Policy",
			document: `{"leak_check": {"Policy": "warn"}}`,
			field:    "leak_check.Policy",
			fragment: `unknown field "Policy"`,
		},
		{
			name:     "test_doubles uppercase Source",
			document: `{"test_doubles": [{"Source": "a.gd", "output": "b.gd"}]}`,
			field:    "test_doubles[0].Source",
			fragment: `unknown field "Source"`,
		},
		{
			name:     "null jobs",
			document: `{"jobs": null}`,
			field:    "jobs",
			fragment: "jobs must be an integer",
		},
		{
			name:     "fractional jobs",
			document: `{"jobs": 1.5}`,
			field:    "jobs",
			fragment: "jobs must be an integer",
		},
		{
			name:     "null tests element",
			document: `{"tests": ["**/*.test.gd", null]}`,
			field:    "tests",
			fragment: "tests[1]: must be a string",
		},
		{
			name:     "null exclude",
			document: `{"exclude": null}`,
			field:    "exclude",
			fragment: "exclude must be an array",
		},
		{
			name:     "run-only affected key rejected",
			document: `{"affected": ["src/a.gd"]}`,
			field:    "affected",
			fragment: `unknown field "affected"`,
		},
		{
			name:     "user-only max_workers key rejected",
			document: `{"max_workers": 8}`,
			field:    "max_workers",
			fragment: `unknown field "max_workers"`,
		},
		{
			name:     "invalid duration string",
			document: `{"case_timeout": "forever"}`,
			field:    "case_timeout",
			fragment: "invalid duration",
		},
		{
			name:     "oversized configuration",
			document: `{"godot":"` + strings.Repeat("a", MaxConfigBytes) + `"}`,
			fragment: "exceeds maximum",
		},
	}

	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			_, err := DecodeProjectBytes([]byte(testCase.document), Defaults())
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.fragment)
			if testCase.field != "" {
				var fieldErr *FieldError
				require.ErrorAs(t, err, &fieldErr)
				assert.Equal(t, testCase.field, fieldErr.Field)
			}
		})
	}
}

func TestUserConfigRejectsCaseMismatchesDuplicatesAndSymlinks(t *testing.T) {
	t.Parallel()

	directory := t.TempDir()
	filename := filepath.Join(directory, UserFilename)

	require.NoError(t, os.WriteFile(filename, []byte(`{"Godot": "custom"}`), 0o600))
	_, err := loadUserFileSnapshot(filename)
	require.ErrorContains(t, err, `unknown field "Godot"`)

	require.NoError(t, os.WriteFile(filename, []byte(`{"godot": "a", "godot": "b"}`), 0o600))
	_, err = loadUserFileSnapshot(filename)
	require.ErrorContains(t, err, `duplicate key "godot"`)

	target := filepath.Join(directory, "real.json")
	require.NoError(t, os.WriteFile(target, []byte(`{"godot": "custom"}`), 0o600))
	link := filepath.Join(directory, "link.json")
	require.NoError(t, os.Symlink(target, link))
	_, err = loadUserFileSnapshot(link)
	var unsafeErr *UnsafeTargetError
	require.ErrorAs(t, err, &unsafeErr)
}

func TestInspectProjectProvenanceAndPrecedenceIncludingExplicitZeroJobs(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	userDirectory := t.TempDir()
	userFile := filepath.Join(userDirectory, UserFilename)
	require.NoError(t, os.WriteFile(userFile, []byte(`{"godot": "user-godot", "max_workers": 6}`), 0o600))
	userSnapshot, err := loadUserFileSnapshot(userFile)
	require.NoError(t, err)
	assert.True(t, userSnapshot.Exists)
	assert.True(t, userSnapshot.Present["godot"])
	assert.True(t, userSnapshot.Present["max_workers"])
	assert.False(t, userSnapshot.Present["log_level"])

	// Absent gdtest.json inherits user godot and built-in defaults.
	absentInspection, err := InspectProject(root, userSnapshot, InvocationOverrides{})
	require.NoError(t, err)
	assert.False(t, absentInspection.File.Exists)
	assert.Equal(t, RevisionAbsent, absentInspection.File.Revision)
	assert.Equal(t, "user-godot", absentInspection.Effective.Godot)
	assert.Equal(t, model.ConfigSourceUser, absentInspection.Sources["godot"])
	assert.Equal(t, 0, absentInspection.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceDefault, absentInspection.Sources["jobs"])
	assert.Empty(t, absentInspection.RawOverrides)
	assert.Equal(t, model.ConfigSourceUser, absentInspection.UserSources["max_workers"])
	assert.Equal(t, model.ConfigSourceDefault, absentInspection.UserSources["log_level"])

	// Explicit jobs=0 and partial leak_check in gdtest.json distinguish presence from defaults.
	projectBytes := []byte(`{
  "jobs": 0,
  "partition": "suite",
  "leak_check": {
    "ignore": ["Timer"]
  }
}`)
	require.NoError(t, os.WriteFile(filepath.Join(root, Filename), projectBytes, 0o600))
	projectInspection, err := InspectProject(root, userSnapshot, InvocationOverrides{})
	require.NoError(t, err)
	assert.True(t, projectInspection.File.Exists)
	assert.Equal(t, Revision(projectBytes), projectInspection.File.Revision)
	assert.Equal(t, "user-godot", projectInspection.Effective.Godot)
	assert.Equal(t, model.ConfigSourceUser, projectInspection.Sources["godot"])
	assert.Equal(t, 0, projectInspection.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceProject, projectInspection.Sources["jobs"], "explicit jobs=0 in gdtest.json must report project provenance")
	assert.Equal(t, json.RawMessage(`0`), projectInspection.RawOverrides["jobs"])
	assert.Equal(t, "suite", projectInspection.Effective.Partition)
	assert.Equal(t, model.ConfigSourceProject, projectInspection.Sources["partition"])
	assert.Equal(t, model.ConfigSourceProject, projectInspection.Sources["leak_check"])
	assert.Equal(t, model.ConfigSourceDefault, projectInspection.Sources["leak_check.policy"])
	assert.Equal(t, model.ConfigSourceProject, projectInspection.Sources["leak_check.ignore"])

	// Project godot overrides user godot; invocation overrides project including --jobs 0.
	projectWithGodot := []byte(`{"godot": "project-godot", "jobs": 4, "only_mode": "require", "partition": "case"}`)
	require.NoError(t, os.WriteFile(filepath.Join(root, Filename), projectWithGodot, 0o600))
	projectOnly, err := InspectProject(root, userSnapshot, InvocationOverrides{})
	require.NoError(t, err)
	assert.Equal(t, "project-godot", projectOnly.Effective.Godot)
	assert.Equal(t, model.ConfigSourceProject, projectOnly.Sources["godot"])
	assert.Equal(t, 4, projectOnly.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceProject, projectOnly.Sources["jobs"])

	invoked, err := InspectProject(root, userSnapshot, InvocationOverrides{
		Godot:        "cli-godot",
		Jobs:         0,
		JobsSet:      true,
		OnlyMode:     "forbid",
		Partition:    "file",
		PartitionSet: true,
	})
	require.NoError(t, err)
	assert.Equal(t, "cli-godot", invoked.Effective.Godot)
	assert.Equal(t, model.ConfigSourceInvocation, invoked.Sources["godot"])
	assert.Equal(t, 0, invoked.Effective.Jobs)
	assert.Equal(t, model.ConfigSourceInvocation, invoked.Sources["jobs"])
	assert.Equal(t, "forbid", invoked.Effective.OnlyMode)
	assert.Equal(t, model.ConfigSourceInvocation, invoked.Sources["only_mode"])
	assert.Equal(t, "file", invoked.Effective.Partition)
	assert.Equal(t, model.ConfigSourceInvocation, invoked.Sources["partition"])
	assert.Equal(t, json.RawMessage(`4`), invoked.RawOverrides["jobs"])
}

func TestSchemaMetadataCoversEveryCanonicalKey(t *testing.T) {
	t.Parallel()

	schema := SchemaMetadata()
	assert.Equal(t, CanonicalProjectKeys, schema.ProjectKeys)
	assert.Equal(t, CanonicalUserKeys, schema.UserKeys)
	for _, key := range CanonicalProjectKeys {
		if key == "leak_check" {
			assert.Contains(t, schema.Constraints, "leak_check.policy")
			assert.Contains(t, schema.Constraints, "leak_check.ignore")
			continue
		}
		constraint, exists := schema.Constraints[key]
		require.True(t, exists, "missing schema constraint for project key %q", key)
		assert.True(t, constraint.EditableInProject, "project key %q must be editable", key)
	}
	for _, key := range CanonicalUserKeys {
		if key == "godot" {
			continue
		}
		constraint, exists := schema.Constraints[key]
		require.True(t, exists, "missing schema constraint for user key %q", key)
		assert.False(t, constraint.EditableInProject, "user key %q must be read-only in project config", key)
	}
	assert.Equal(t, []string{"auto", "ignore", "require", "forbid"}, schema.Constraints["only_mode"].Values)
	assert.Equal(t, []string{"file", "suite", "case"}, schema.Constraints["partition"].Values)
	assert.Equal(t, []string{"fail", "warn", "off"}, schema.Constraints["leak_check.policy"].Values)
	assert.Equal(t, []string{"any", "all"}, schema.Constraints["profiles.*.tag_match"].Values)
	assert.Equal(t, []string{"debug", "info", "warn", "error"}, schema.Constraints["log_level"].Values)
}
