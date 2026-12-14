package model

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestConfigShowDocumentEncodeDecodeAndValidation(t *testing.T) {
	t.Parallel()

	sampleRevision := strings.Repeat("a", 64)
	overrides := RawOverridesPointer(map[string]json.RawMessage{
		"jobs": json.RawMessage(`0`),
	})
	document := ConfigShowDocument{
		SchemaVersion:     ConfigSchemaVersion,
		Status:            ConfigStatusOK,
		ProjectFile:       &ConfigFileState{Exists: true, Revision: sampleRevision},
		ConfigFingerprint: strings.Repeat("b", 64),
		Effective: &ConfigEffectiveProject{
			Tests:             []string{"**/*.test.gd"},
			Benchmarks:        []string{"**/*.bench.gd"},
			Exclude:           []string{".godot/**"},
			Godot:             "godot",
			Jobs:              0,
			WarmWorkers:       1,
			WorkerIdleTimeout: "2m0s",
			WorkerMaxRuns:     100,
			CaseTimeout:       "30s",
			OnlyMode:          "auto",
			Partition:         "file",
			LeakCheck:         ConfigLeakCheck{Policy: "fail"},
		},
		Sources: map[string]string{
			"godot": "user",
			"jobs":  "project",
		},
		ProjectOverrides: overrides,
		User: &ConfigUserSection{
			Exists: true,
			Effective: ConfigEffectiveUser{
				MaxWorkers:          4,
				MemoryBudgetMB:      0,
				WorkerMaxAge:        "30m0s",
				LogLevel:            "info",
				Godot:               "godot",
				CacheMaxAge:         "168h0m0s",
				CacheManifestMaxAge: "24h0m0s",
				CacheMaxBytes:       2 << 30,
			},
			Sources: map[string]string{
				"godot":       "user",
				"max_workers": "default",
			},
		},
		Profiles: []ProfileSummary{
			{Name: "smoke", Selection: ProfileSelection{Tags: []string{"smoke"}, TagMatch: "any"}},
		},
		Schema: &ConfigSchemaMetadata{
			ProjectKeys: []string{"godot", "jobs"},
			UserKeys:    []string{"godot", "max_workers"},
			Constraints: map[string]ConfigFieldConstraint{
				"jobs": {Type: "integer", EditableInProject: true, InvocationFlag: "--jobs"},
			},
		},
	}

	encoded, err := EncodeConfigShow(document)
	require.NoError(t, err)
	assert.Contains(t, string(encoded), `"linked_roots":[]`)
	assert.Contains(t, string(encoded), `"test_doubles":[]`)
	assert.Contains(t, string(encoded), `"project_overrides":{"jobs":0}`)

	decoded, err := DecodeConfigShow(encoded)
	require.NoError(t, err)
	assert.Equal(t, ConfigStatusOK, decoded.Status)
	assert.Equal(t, sampleRevision, decoded.ProjectFile.Revision)
	assert.Equal(t, "project", decoded.Sources["jobs"])
	require.NotNil(t, decoded.ProjectOverrides)
	assert.Equal(t, json.RawMessage(`0`), (*decoded.ProjectOverrides)["jobs"])

	errorDocument := NewConfigShowErrorDocument([]ConfigDiagnostic{{
		Code:    "config.invalid",
		Field:   "case_timeout",
		Message: "case_timeout must be positive",
	}})
	encodedError, err := EncodeConfigShow(errorDocument)
	require.NoError(t, err)
	decodedError, err := DecodeConfigShow(encodedError)
	require.NoError(t, err)
	assert.Equal(t, ConfigStatusError, decodedError.Status)
	require.Len(t, decodedError.Diagnostics, 1)
	assert.Equal(t, "case_timeout", decodedError.Diagnostics[0].Field)
}

func TestConfigDocumentRejectsInvalidStateAndRevisions(t *testing.T) {
	t.Parallel()

	assert.True(t, IsValidConfigRevision(ConfigRevisionAbsent))
	assert.True(t, IsValidConfigRevision(strings.Repeat("0123456789abcdef", 4)))
	assert.False(t, IsValidConfigRevision(""))
	assert.False(t, IsValidConfigRevision("not-a-hash"))
	assert.False(t, IsValidConfigRevision(strings.Repeat("A", 64)))

	badShow := ConfigShowDocument{
		SchemaVersion: 99,
		Status:        ConfigStatusError,
		Profiles:      []ProfileSummary{},
		Diagnostics:   []ConfigDiagnostic{{Code: "config.invalid", Message: "bad"}},
	}
	assert.ErrorContains(t, badShow.Validate(), "schema version")

	badFileState := ConfigValidateDocument{
		SchemaVersion: ConfigSchemaVersion,
		Status:        ConfigStatusError,
		Valid:         false,
		Mode:          ConfigValidateModeProject,
		ProjectFile:   &ConfigFileState{Exists: true, Revision: ConfigRevisionAbsent},
		Profiles:      []ProfileSummary{},
		Diagnostics:   []ConfigDiagnostic{{Code: "config.invalid", Message: "bad"}},
	}
	assert.ErrorContains(t, badFileState.Validate(), "SHA-256")

	badApplyDryRun := ConfigApplyDocument{
		SchemaVersion:    ConfigSchemaVersion,
		Status:           ConfigStatusOK,
		DryRun:           true,
		Applied:          true,
		ProjectFile:      &ConfigFileState{Exists: false, Revision: ConfigRevisionAbsent},
		PreviousRevision: ConfigRevisionAbsent,
		NextRevision:     ConfigRevisionAbsent,
		Effective:        &ConfigEffectiveProject{},
		Sources:          map[string]string{"jobs": "default"},
		ProjectOverrides: RawOverridesPointer(nil),
		Profiles:         []ProfileSummary{},
	}
	assert.ErrorContains(t, badApplyDryRun.Validate(), "applied=false")

	_, err := DecodeConfigApply([]byte(`{"schema_version":1,"status":"ok","unknown_field":true}`))
	assert.ErrorContains(t, err, "unknown field")
}
