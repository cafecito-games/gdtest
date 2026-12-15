package model

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestListFixturesDecodeAndRoundTrip(t *testing.T) {
	t.Parallel()

	t.Run("success fixture", func(t *testing.T) {
		t.Parallel()
		data, err := os.ReadFile(filepath.Join("..", "..", "fixtures", "list", "success.json"))
		require.NoError(t, err)
		document, err := DecodeList(data)
		require.NoError(t, err)
		assert.Equal(t, ListSchemaVersion, document.SchemaVersion)
		assert.Equal(t, ListStatusOK, document.Status)
		assert.Equal(t, uint64(3), document.Generation)
		assert.NotEmpty(t, document.ContentFingerprint)
		assert.Empty(t, document.Diagnostics)
		require.Len(t, document.Files, 1)
		file := document.Files[0]
		assert.Equal(t, "tests/child.test.gd", file.Path)
		assert.Equal(t, "Child suite", file.Suite.Name)
		require.NotNil(t, file.Suite.Location)
		require.NotNil(t, file.Suite.Location.Line)
		assert.Equal(t, 1, *file.Suite.Location.Line)
		require.Len(t, file.Cases, 6)

		assert.Equal(t, "framework/base.gd", file.Cases[0].Location.File)
		require.Len(t, file.Cases[0].Suites, 1)
		assert.Equal(t, "shared%20group@0", file.Cases[0].Suites[0].ID)
		assert.Equal(t, "shared group", file.Cases[0].Suites[0].Name)

		assert.Equal(t, file.Cases[0].Name, file.Cases[1].Name, "duplicate display names are allowed")
		assert.NotEqual(t, file.Cases[0].ID, file.Cases[1].ID)
		assert.True(t, file.Cases[1].IsOnly)
		require.Len(t, file.Cases[1].Suites, 2)
		assert.True(t, file.Cases[1].Suites[0].IsOnly)
		assert.False(t, file.Cases[1].Suites[1].IsOnly)

		require.NotNil(t, file.Cases[2].Location)
		assert.Equal(t, "tests/child.test.gd", file.Cases[2].Location.File)
		assert.Nil(t, file.Cases[2].Location.Line, "unavailable line must remain omitted")

		assert.Equal(t, "test_adds", file.Cases[3].MethodName)
		assert.Equal(t, "small", file.Cases[3].ParameterName)
		require.NotNil(t, file.Cases[3].Location.Column)
		assert.Equal(t, 6, *file.Cases[3].Location.Column)
		require.NotNil(t, file.Cases[3].Location.EndColumn)
		assert.Equal(t, 15, *file.Cases[3].Location.EndColumn)

		encoded, err := EncodeList(document)
		require.NoError(t, err)
		roundTripped, err := DecodeList(encoded)
		require.NoError(t, err)
		assert.Equal(t, document, roundTripped)
	})

	t.Run("empty fixture", func(t *testing.T) {
		t.Parallel()
		data, err := os.ReadFile(filepath.Join("..", "..", "fixtures", "list", "empty.json"))
		require.NoError(t, err)
		document, err := DecodeList(data)
		require.NoError(t, err)
		assert.Equal(t, ListSchemaVersion, document.SchemaVersion)
		assert.Equal(t, ListStatusOK, document.Status)
		assert.Empty(t, document.Files)
		assert.Empty(t, document.CaseIDs())
		assert.Empty(t, document.Diagnostics)

		encoded, err := EncodeList(document)
		require.NoError(t, err)
		assert.Contains(t, string(encoded), `"files":[]`)
		roundTripped, err := DecodeList(encoded)
		require.NoError(t, err)
		assert.Equal(t, document, roundTripped)
	})

	t.Run("error fixture", func(t *testing.T) {
		t.Parallel()
		data, err := os.ReadFile(filepath.Join("..", "..", "fixtures", "list", "error.json"))
		require.NoError(t, err)
		document, err := DecodeList(data)
		require.NoError(t, err)
		assert.Equal(t, ListSchemaVersion, document.SchemaVersion)
		assert.Equal(t, ListStatusError, document.Status)
		assert.Empty(t, document.Files)
		require.Len(t, document.Diagnostics, 4)
		assert.Equal(t, "discovery.parse", document.Diagnostics[0].Code)
		require.NotNil(t, document.Diagnostics[0].Location)
		require.NotNil(t, document.Diagnostics[0].Location.Column)
		assert.Equal(t, 19, *document.Diagnostics[0].Location.Column)
		assert.Equal(t, "worker.discovery", document.Diagnostics[1].Code)
		require.NotNil(t, document.Diagnostics[1].Location)
		require.NotNil(t, document.Diagnostics[1].Location.Line)
		assert.Nil(t, document.Diagnostics[1].Location.Column)
		assert.Equal(t, "worker.script_load", document.Diagnostics[2].Code)
		require.NotNil(t, document.Diagnostics[2].Location)
		assert.Nil(t, document.Diagnostics[2].Location.Line)
		assert.Equal(t, "selection.invalid", document.Diagnostics[3].Code)
		assert.Nil(t, document.Diagnostics[3].Location)

		encoded, err := EncodeList(document)
		require.NoError(t, err)
		roundTripped, err := DecodeList(encoded)
		require.NoError(t, err)
		assert.Equal(t, document, roundTripped)
	})
}

func TestProjectListEnrichesStaticSpansAndOmitsUnknownLines(t *testing.T) {
	t.Parallel()

	manifest := DiscoveryManifest{
		ProtocolVersion:    ProtocolVersion,
		Generation:         4,
		ContentFingerprint: "abc123",
		Files: []DiscoveryFile{
			{
				Path: "tests/sample.test.gd",
				Name: "",
				Line: -1,
				Cases: []DiscoveryCase{
					{
						ID:   "tests/sample.test.gd::dynamic@-1:0[unknown]",
						Name: "unknown",
						File: "tests/sample.test.gd",
						Line: -1,
						Suites: []DiscoverySuite{
							{ID: "outer@0", Name: "outer", File: "framework/base.gd", Line: -1, IsOnly: true},
						},
					},
					{
						ID:            "tests/sample.test.gd::test_add[small]",
						Name:          "Add [small]",
						File:          "tests/sample.test.gd",
						Line:          10,
						MethodName:    "test_add",
						ParameterName: "small",
					},
				},
			},
		},
	}
	staticSpans := map[string]ListLocation{
		ListMethodLocationKey("tests/sample.test.gd", "test_add"): *NewListLocation("tests/sample.test.gd", 10, 6, 10, 14),
	}

	document, err := ProjectList(manifest, staticSpans)
	require.NoError(t, err)
	require.Len(t, document.Files, 1)
	file := document.Files[0]
	assert.Equal(t, "tests/sample.test.gd", file.Suite.Name, "empty root suite name falls back to path")
	require.NotNil(t, file.Suite.Location)
	assert.Nil(t, file.Suite.Location.Line, "negative root line must not be invented")

	require.Len(t, file.Cases, 2)
	require.NotNil(t, file.Cases[0].Location)
	assert.Nil(t, file.Cases[0].Location.Line, "unknown case line must remain omitted")
	require.Len(t, file.Cases[0].Suites, 1)
	require.NotNil(t, file.Cases[0].Suites[0].Location)
	assert.Equal(t, "framework/base.gd", file.Cases[0].Suites[0].Location.File)
	assert.Nil(t, file.Cases[0].Suites[0].Location.Line)

	require.NotNil(t, file.Cases[1].Location)
	require.NotNil(t, file.Cases[1].Location.Line)
	require.NotNil(t, file.Cases[1].Location.Column)
	require.NotNil(t, file.Cases[1].Location.EndColumn)
	assert.Equal(t, 10, *file.Cases[1].Location.Line)
	assert.Equal(t, 6, *file.Cases[1].Location.Column)
	assert.Equal(t, 14, *file.Cases[1].Location.EndColumn)

	assert.Equal(t, []string{
		"tests/sample.test.gd::dynamic@-1:0[unknown]",
		"tests/sample.test.gd::test_add[small]",
	}, document.CaseIDs())

	declarationSpan := NewListLocation("tests/sample.test.gd", 10, 1, 14, 20)
	require.NotNil(t, declarationSpan)
	AttachDeclarationSpans(&document, map[string]ListLocation{
		ListMethodLocationKey("tests/sample.test.gd", "test_add"): *declarationSpan,
	})
	require.NotNil(t, document.Files[0].Cases[1].Metadata)
	attached, ok := document.Files[0].Cases[1].Metadata["declaration_span"].(ListLocation)
	require.True(t, ok)
	require.NotNil(t, attached.Line)
	require.NotNil(t, attached.EndLine)
	assert.Equal(t, 10, *attached.Line)
	assert.Equal(t, 14, *attached.EndLine)
	assert.Nil(t, document.Files[0].Cases[0].Metadata)
}

func TestProjectListRefusesManifestWithErrors(t *testing.T) {
	t.Parallel()

	manifest := DiscoveryManifest{
		ProtocolVersion:    ProtocolVersion,
		Generation:         1,
		ContentFingerprint: "abc123",
		Files:              []DiscoveryFile{{Path: "tests/a.test.gd", Name: "a", Line: 1}},
		Errors:             []DiscoveryError{{Code: "worker.discovery", Message: "broken"}},
	}
	_, err := ProjectList(manifest, nil)
	require.Error(t, err)
	assert.ErrorContains(t, err, "errors")
}

func TestDecodeListRejectsInvalidSchemasAndLocations(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		payload string
		want    string
	}{
		{
			name:    "unsupported schema version",
			payload: `{"schema_version":99,"status":"ok","generation":1,"content_fingerprint":"abc","files":[]}`,
			want:    "schema version 99",
		},
		{
			name:    "missing schema version",
			payload: `{"status":"ok","generation":1,"content_fingerprint":"abc","files":[]}`,
			want:    "schema version 0",
		},
		{
			name:    "unknown field",
			payload: `{"schema_version":1,"status":"ok","generation":1,"content_fingerprint":"abc","files":[],"unexpected":true}`,
			want:    "unknown field",
		},
		{
			name:    "trailing content",
			payload: `{"schema_version":1,"status":"ok","generation":1,"content_fingerprint":"abc","files":[]} {}`,
			want:    "trailing content",
		},
		{
			name:    "null files",
			payload: `{"schema_version":1,"status":"ok","generation":1,"content_fingerprint":"abc","files":null}`,
			want:    "files array",
		},
		{
			name:    "error status with partial tree",
			payload: `{"schema_version":1,"status":"error","files":[{"path":"a.test.gd","suite":{"name":"a"},"cases":[]}],"diagnostics":[{"code":"discovery.parse","message":"boom"}]}`,
			want:    "must not publish executable files",
		},
		{
			name:    "error status without diagnostics",
			payload: `{"schema_version":1,"status":"error","files":[]}`,
			want:    "at least one diagnostic",
		},
		{
			name:    "ok status with diagnostics",
			payload: `{"schema_version":1,"status":"ok","generation":1,"content_fingerprint":"abc","files":[],"diagnostics":[{"code":"x","message":"y"}]}`,
			want:    "must not include diagnostics",
		},
		{
			name:    "zero line invented",
			payload: `{"schema_version":1,"status":"error","files":[],"diagnostics":[{"code":"discovery.parse","message":"boom","location":{"file":"a.test.gd","line":0}}]}`,
			want:    "line 0 must be >= 1",
		},
		{
			name:    "negative line invented",
			payload: `{"schema_version":1,"status":"error","files":[],"diagnostics":[{"code":"discovery.parse","message":"boom","location":{"file":"a.test.gd","line":-1}}]}`,
			want:    "line -1 must be >= 1",
		},
		{
			name:    "column without line",
			payload: `{"schema_version":1,"status":"error","files":[],"diagnostics":[{"code":"discovery.parse","message":"boom","location":{"file":"a.test.gd","column":3}}]}`,
			want:    "column requires a 1-based line",
		},
		{
			name:    "reversed end column on same line",
			payload: `{"schema_version":1,"status":"error","files":[],"diagnostics":[{"code":"discovery.parse","message":"boom","location":{"file":"a.test.gd","line":2,"column":8,"end_line":2,"end_column":4}}]}`,
			want:    "end_column 4 must be >= column 8",
		},
		{
			name:    "absolute file path in diagnostic",
			payload: `{"schema_version":1,"status":"error","files":[],"diagnostics":[{"code":"discovery.parse","message":"boom","location":{"file":"/tmp/worktree/a.test.gd","line":2}}]}`,
			want:    "clean project-relative path",
		},
		{
			name:    "res prefix in file path",
			payload: `{"schema_version":1,"status":"ok","generation":1,"content_fingerprint":"abc","files":[{"path":"res://a.test.gd","suite":{"name":"a"},"cases":[]}]}`,
			want:    "clean project-relative path",
		},
		{
			name:    "duplicate case id",
			payload: `{"schema_version":1,"status":"ok","generation":1,"content_fingerprint":"abc","files":[{"path":"a.test.gd","suite":{"name":"a"},"cases":[{"id":"a.test.gd::test_one","name":"One"},{"id":"a.test.gd::test_one","name":"One"}]}]}`,
			want:    "duplicates an earlier case",
		},
		{
			name:    "uppercase root suite tag",
			payload: `{"schema_version":1,"status":"ok","generation":1,"content_fingerprint":"abc","files":[{"path":"a.test.gd","suite":{"name":"a","tags":["Smoke"]},"cases":[]}]}`,
			want:    "files[0].suite.tags[0]",
		},
		{
			name:    "duplicate case tag",
			payload: `{"schema_version":1,"status":"ok","generation":1,"content_fingerprint":"abc","files":[{"path":"a.test.gd","suite":{"name":"a"},"cases":[{"id":"a.test.gd::test_one","name":"One","tags":["smoke","smoke"]}]}]}`,
			want:    "files[0].cases[0].tags[1]",
		},
		{
			name:    "malformed nested suite tag",
			payload: `{"schema_version":1,"status":"ok","generation":1,"content_fingerprint":"abc","files":[{"path":"a.test.gd","suite":{"name":"a"},"cases":[{"id":"a.test.gd::test_one","name":"One","suites":[{"id":"s@0","name":"s","tags":["bad tag"]}]}]}]}`,
			want:    "files[0].cases[0].suites[0].tags[0]",
		},
	}

	for _, testCase := range tests {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			_, err := DecodeList([]byte(testCase.payload))
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.want)
		})
	}
}

func TestDecodeListAcceptsForwardCompatibleMetadataAndRejectsExcessiveNesting(t *testing.T) {
	t.Parallel()

	payload := `{
		"schema_version": 1,
		"status": "ok",
		"generation": 1,
		"content_fingerprint": "abc",
		"metadata": {"tags_supported": true},
		"files": [{
			"path": "a.test.gd",
			"suite": {"name": "a", "metadata": {"tags": ["unit"]}},
			"metadata": {"origin": "static"},
			"cases": [{
				"id": "a.test.gd::test_one",
				"name": "One",
				"suites": [{"id": "s@0", "name": "s", "metadata": {"tags": ["fast"]}}],
				"metadata": {"tags": ["smoke", "fast"]}
			}]
		}]
	}`
	document, err := DecodeList([]byte(payload))
	require.NoError(t, err)
	assert.Equal(t, true, document.Metadata["tags_supported"])
	assert.Equal(t, []any{"smoke", "fast"}, document.Files[0].Cases[0].Metadata["tags"])

	deep := strings.Repeat(`{"a":`, ListMaxJSONNesting+2) + `1` + strings.Repeat(`}`, ListMaxJSONNesting+2)
	_, err = DecodeList([]byte(deep))
	require.Error(t, err)
	assert.ErrorContains(t, err, "nesting")
}

func TestNewListErrorDocumentBoundsDiagnosticsAndMessages(t *testing.T) {
	t.Parallel()

	oversized := strings.Repeat("é", ListMaxDiagnosticMessageBytes)
	many := make([]ListDiagnostic, ListMaxDiagnostics+5)
	for index := range many {
		many[index] = ListDiagnostic{
			Code:    "discovery.parse",
			Message: oversized,
			Location: &ListLocation{
				File: "/abs/leaked/path.gd",
			},
		}
	}
	document := NewListErrorDocument(2, "fp", many)
	require.NoError(t, document.Validate())
	assert.Equal(t, ListStatusError, document.Status)
	assert.Empty(t, document.Files)
	require.Len(t, document.Diagnostics, ListMaxDiagnostics)
	assert.LessOrEqual(t, len(document.Diagnostics[0].Message), ListMaxDiagnosticMessageBytes)
	assert.True(t, strings.HasSuffix(document.Diagnostics[0].Message, "..."))
	assert.Nil(t, document.Diagnostics[0].Location, "absolute diagnostic paths must be dropped rather than leaked")
	assert.Equal(t, "list.diagnostics_truncated", document.Diagnostics[ListMaxDiagnostics-1].Code)

	encoded, err := EncodeList(document)
	require.NoError(t, err)
	var raw map[string]any
	require.NoError(t, json.Unmarshal(encoded, &raw))
	assert.Equal(t, []any{}, raw["files"])
}

func TestEncodeListDoesNotMutateCallerAndEnforcesNestingAndNameContract(t *testing.T) {
	t.Parallel()

	t.Run("does not mutate caller files slice when normalizing nil cases", func(t *testing.T) {
		t.Parallel()
		files := []ListFile{
			{
				Path:  "tests/sample.test.gd",
				Suite: ListRootSuite{Name: "Sample"},
				Cases: nil,
			},
		}
		document := ListDocument{
			SchemaVersion:      ListSchemaVersion,
			Status:             ListStatusOK,
			Generation:         1,
			ContentFingerprint: "fingerprint",
			Files:              files,
		}
		encoded, err := EncodeList(document)
		require.NoError(t, err)
		assert.Nil(t, files[0].Cases, "EncodeList must not mutate caller backing slice")
		assert.Contains(t, string(encoded), `"cases":[]`)
	})

	t.Run("rejects excessive JSON nesting in metadata", func(t *testing.T) {
		t.Parallel()
		nested := map[string]any{"leaf": true}
		for depth := 0; depth <= ListMaxJSONNesting; depth++ {
			nested = map[string]any{"child": nested}
		}
		document := ListDocument{
			SchemaVersion:      ListSchemaVersion,
			Status:             ListStatusOK,
			Generation:         1,
			ContentFingerprint: "fingerprint",
			Files:              []ListFile{},
			Metadata:           nested,
		}
		_, err := EncodeList(document)
		require.Error(t, err)
		assert.ErrorContains(t, err, "nesting")
	})

	t.Run("accepts whitespace-only dynamic names and rejects empty names", func(t *testing.T) {
		t.Parallel()
		document := ListDocument{
			SchemaVersion:      ListSchemaVersion,
			Status:             ListStatusOK,
			Generation:         1,
			ContentFingerprint: "fingerprint",
			Files: []ListFile{
				{
					Path:  "tests/whitespace.test.gd",
					Suite: ListRootSuite{Name: " "},
					Cases: []ListCase{
						{
							ID:   "tests/whitespace.test.gd::dynamic@1:0[%20]",
							Name: " ",
							Suites: []ListSuite{
								{ID: "%20@0", Name: " "},
							},
						},
					},
				},
			},
		}
		encoded, err := EncodeList(document)
		require.NoError(t, err)
		decoded, err := DecodeList(encoded)
		require.NoError(t, err)
		assert.Equal(t, document, decoded)

		emptyCase := document
		emptyCase.Files = []ListFile{
			{
				Path:  "tests/whitespace.test.gd",
				Suite: ListRootSuite{Name: "Sample"},
				Cases: []ListCase{
					{ID: "tests/whitespace.test.gd::dynamic@1:0[]", Name: ""},
				},
			},
		}
		require.ErrorContains(t, emptyCase.Validate(), "name must not be empty")
	})
}

func TestProjectListExposesAndValidatesEffectiveTags(t *testing.T) {
	t.Parallel()

	manifest := DiscoveryManifest{
		ProtocolVersion:    ProtocolVersion,
		Generation:         2,
		ContentFingerprint: "tagged-fp",
		Files: []DiscoveryFile{{
			Path: "tests/combat.test.gd",
			Name: "Combat",
			Line: 1,
			Tags: []string{"smoke", "unit"},
			Cases: []DiscoveryCase{
				{
					ID:   "tests/combat.test.gd::dynamic@8:0[melee/slash]",
					Name: "slash",
					File: "tests/combat.test.gd",
					Line: 8,
					Tags: []string{"smoke", "unit", "combat/melee", "fast"},
					Suites: []DiscoverySuite{{
						ID:   "melee@0",
						Name: "melee",
						File: "tests/combat.test.gd",
						Line: 7,
						Tags: []string{"smoke", "unit", "combat/melee"},
					}},
				},
				{
					ID:         "tests/combat.test.gd::test_untagged_local",
					Name:       "Untagged local",
					File:       "tests/combat.test.gd",
					Line:       12,
					MethodName: "test_untagged_local",
					Tags:       []string{"smoke", "unit"},
				},
			},
		}},
	}
	document, err := ProjectList(manifest, nil)
	require.NoError(t, err)
	encoded, err := EncodeList(document)
	require.NoError(t, err)
	decoded, err := DecodeList(encoded)
	require.NoError(t, err)
	require.Len(t, decoded.Files, 1)
	assert.Equal(t, []string{"smoke", "unit"}, decoded.Files[0].Suite.Tags)
	require.Len(t, decoded.Files[0].Cases, 2)
	assert.Equal(t, []string{"smoke", "unit", "combat/melee", "fast"}, decoded.Files[0].Cases[0].Tags)
	require.Len(t, decoded.Files[0].Cases[0].Suites, 1)
	assert.Equal(t, []string{"smoke", "unit", "combat/melee"}, decoded.Files[0].Cases[0].Suites[0].Tags)
	assert.Equal(t, []string{"smoke", "unit"}, decoded.Files[0].Cases[1].Tags)

	badManifest := manifest
	badManifest.Files = []DiscoveryFile{{
		Path: "tests/combat.test.gd",
		Name: "Combat",
		Line: 1,
		Tags: []string{"BadTag"},
	}}
	_, err = ProjectList(badManifest, nil)
	require.Error(t, err)
	assert.ErrorContains(t, err, "lowercase ASCII")
}
