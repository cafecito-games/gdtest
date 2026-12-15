package model

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestBenchmarkListDocumentValidateRejectsInvalidPathsLocationsAndDiagnostics(t *testing.T) {
	t.Parallel()

	defaults := BenchmarkListDefaults{Warmup: 3, Samples: 30, Iterations: 1}
	invalidLine := 0

	testCases := []struct {
		name     string
		document BenchmarkListDocument
		want     string
	}{
		{
			name: "parent traversal file path",
			document: BenchmarkListDocument{
				SchemaVersion: BenchmarkListSchemaVersion,
				Status:        ListStatusOK,
				Defaults:      defaults,
				Files: []BenchmarkListFile{
					{Path: "../escape.bench.gd"},
				},
			},
			want: "clean project-relative path",
		},
		{
			name: "windows drive file path",
			document: BenchmarkListDocument{
				SchemaVersion: BenchmarkListSchemaVersion,
				Status:        ListStatusOK,
				Defaults:      defaults,
				Files: []BenchmarkListFile{
					{Path: "C:/project/bench.bench.gd"},
				},
			},
			want: "clean project-relative path",
		},
		{
			name: "mismatched benchmark item file",
			document: BenchmarkListDocument{
				SchemaVersion: BenchmarkListSchemaVersion,
				Status:        ListStatusOK,
				Defaults:      defaults,
				Files: []BenchmarkListFile{
					{
						Path: "bench/a.bench.gd",
						Benchmarks: []BenchmarkListCase{
							{
								ID:         "bench/a.bench.gd::benchmark_one",
								File:       "bench/other.bench.gd",
								MethodName: "benchmark_one",
							},
						},
					},
				},
			},
			want: "must match file path",
		},
		{
			name: "invalid benchmark item location",
			document: BenchmarkListDocument{
				SchemaVersion: BenchmarkListSchemaVersion,
				Status:        ListStatusOK,
				Defaults:      defaults,
				Files: []BenchmarkListFile{
					{
						Path: "bench/a.bench.gd",
						Benchmarks: []BenchmarkListCase{
							{
								ID:         "bench/a.bench.gd::benchmark_one",
								File:       "bench/a.bench.gd",
								MethodName: "benchmark_one",
								Location:   &ListLocation{File: "bench/a.bench.gd", Line: &invalidLine},
							},
						},
					},
				},
			},
			want: "line 0 must be >= 1",
		},
		{
			name: "invalid error diagnostic",
			document: BenchmarkListDocument{
				SchemaVersion: BenchmarkListSchemaVersion,
				Status:        ListStatusError,
				Defaults:      defaults,
				Diagnostics: []ListDiagnostic{
					{Code: "", Message: "broken"},
				},
			},
			want: "diagnostics[0].code must not be empty",
		},
	}

	for _, testCase := range testCases {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			err := testCase.document.Validate()
			require.Error(t, err)
			assert.ErrorContains(t, err, testCase.want)
		})
	}
}
