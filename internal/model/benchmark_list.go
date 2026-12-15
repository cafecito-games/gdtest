package model

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"path"
)

// BenchmarkListSchemaVersion is the public schema version for `gdtest bench --list --json`.
const BenchmarkListSchemaVersion = 1

// BenchmarkListDefaults reports the default warmup, sample, and iteration counts
// used by `gdtest bench` when no CLI override is provided.
type BenchmarkListDefaults struct {
	Warmup     int `json:"warmup"`
	Samples    int `json:"samples"`
	Iterations int `json:"iterations"`
}

// BenchmarkListCase describes one statically discovered benchmark method.
type BenchmarkListCase struct {
	ID         string        `json:"id"`
	File       string        `json:"file"`
	Directory  string        `json:"directory"`
	Name       string        `json:"name"`
	MethodName string        `json:"method_name"`
	Line       int           `json:"line,omitempty"`
	Column     int           `json:"column,omitempty"`
	Location   *ListLocation `json:"location,omitempty"`
}

// BenchmarkListFile describes one discovered benchmark script and its ordered methods.
type BenchmarkListFile struct {
	Path       string              `json:"path"`
	Directory  string              `json:"directory"`
	Benchmarks []BenchmarkListCase `json:"benchmarks"`
}

// BenchmarkListDocument is the versioned, bounded, path-neutral output of `gdtest bench --list --json`.
type BenchmarkListDocument struct {
	SchemaVersion      int                   `json:"schema_version"`
	Status             string                `json:"status"`
	Generation         uint64                `json:"generation,omitempty"`
	ContentFingerprint string                `json:"content_fingerprint,omitempty"`
	Defaults           BenchmarkListDefaults `json:"defaults"`
	Files              []BenchmarkListFile   `json:"files"`
	Diagnostics        []ListDiagnostic      `json:"diagnostics,omitempty"`
}

// ProjectBenchmarkList projects static benchmark discovery files into a validated v1 document.
func ProjectBenchmarkList(
	sourceFiles []BenchmarkFilePlan,
	generation uint64,
	contentFingerprint string,
	defaults BenchmarkListDefaults,
) (BenchmarkListDocument, error) {
	files := make([]BenchmarkListFile, 0, len(sourceFiles))
	for _, file := range sourceFiles {
		normalizedPath := normalizeListFilePath(file.Path)
		directory := benchmarkDirectory(normalizedPath)
		entries := make([]BenchmarkListCase, 0, len(file.Benchmarks))
		for _, item := range file.Benchmarks {
			entries = append(entries, BenchmarkListCase{
				ID:         item.ID,
				File:       normalizedPath,
				Directory:  directory,
				Name:       item.Name,
				MethodName: item.MethodName,
				Line:       item.Line,
				Column:     item.Column,
				Location:   NewListLocation(normalizedPath, item.Line, item.Column, 0, 0),
			})
		}
		files = append(files, BenchmarkListFile{
			Path:       normalizedPath,
			Directory:  directory,
			Benchmarks: entries,
		})
	}
	document := BenchmarkListDocument{
		SchemaVersion:      BenchmarkListSchemaVersion,
		Status:             ListStatusOK,
		Generation:         generation,
		ContentFingerprint: contentFingerprint,
		Defaults:           defaults,
		Files:              files,
	}
	if err := document.Validate(); err != nil {
		return BenchmarkListDocument{}, err
	}
	return document, nil
}

// NewBenchmarkListErrorDocument constructs a fail-closed error document for `gdtest bench --list --json`.
func NewBenchmarkListErrorDocument(
	generation uint64,
	contentFingerprint string,
	defaults BenchmarkListDefaults,
	diagnostics []ListDiagnostic,
) BenchmarkListDocument {
	errorTemplate := NewListErrorDocument(generation, contentFingerprint, diagnostics)
	return BenchmarkListDocument{
		SchemaVersion:      BenchmarkListSchemaVersion,
		Status:             ListStatusError,
		Generation:         errorTemplate.Generation,
		ContentFingerprint: errorTemplate.ContentFingerprint,
		Defaults:           defaults,
		Files:              []BenchmarkListFile{},
		Diagnostics:        errorTemplate.Diagnostics,
	}
}

// Validate checks schema version, status invariants, path-neutrality, and duplicate IDs.
func (d BenchmarkListDocument) Validate() error {
	if d.SchemaVersion != BenchmarkListSchemaVersion {
		return fmt.Errorf("benchmark list schema_version %d does not match %d", d.SchemaVersion, BenchmarkListSchemaVersion)
	}
	if d.Defaults.Warmup < 0 || d.Defaults.Samples <= 0 || d.Defaults.Iterations <= 0 {
		return errors.New("benchmark list defaults require non-negative warmup and positive samples and iterations")
	}
	switch d.Status {
	case ListStatusOK:
		if len(d.Diagnostics) > 0 {
			return errors.New("ok benchmark list document must not carry diagnostics")
		}
	case ListStatusError:
		if len(d.Files) > 0 {
			return errors.New("error benchmark list document must not include files")
		}
		if len(d.Diagnostics) == 0 {
			return errors.New("error benchmark list document requires at least one diagnostic")
		}
		if len(d.Diagnostics) > ListMaxDiagnostics {
			return fmt.Errorf("benchmark list document has %d diagnostics, exceeding maximum %d", len(d.Diagnostics), ListMaxDiagnostics)
		}
		for diagnosticIndex, diagnostic := range d.Diagnostics {
			if err := validateListDiagnostic(diagnosticIndex, diagnostic); err != nil {
				return err
			}
		}
		return nil
	default:
		return fmt.Errorf("unsupported benchmark list status %q", d.Status)
	}
	seenFiles := make(map[string]struct{}, len(d.Files))
	seenIDs := make(map[string]struct{})
	for fileIndex, file := range d.Files {
		if !ValidRelativePath(file.Path) {
			return fmt.Errorf("files[%d].path %q must be a clean project-relative path", fileIndex, file.Path)
		}
		if _, duplicate := seenFiles[file.Path]; duplicate {
			return fmt.Errorf("files[%d].path %q duplicates an earlier file", fileIndex, file.Path)
		}
		seenFiles[file.Path] = struct{}{}
		for itemIndex, item := range file.Benchmarks {
			if item.ID == "" {
				return fmt.Errorf("files[%d].benchmarks[%d].id must not be empty", fileIndex, itemIndex)
			}
			if _, duplicate := seenIDs[item.ID]; duplicate {
				return fmt.Errorf("files[%d].benchmarks[%d].id %q duplicates an earlier benchmark", fileIndex, itemIndex, item.ID)
			}
			seenIDs[item.ID] = struct{}{}
			if !ValidRelativePath(item.File) || item.File != file.Path {
				return fmt.Errorf("files[%d].benchmarks[%d].file %q must match file path %q", fileIndex, itemIndex, item.File, file.Path)
			}
			if item.MethodName == "" {
				return fmt.Errorf("files[%d].benchmarks[%d].method_name must not be empty", fileIndex, itemIndex)
			}
			if item.Location != nil {
				if err := item.Location.Validate(); err != nil {
					return fmt.Errorf("files[%d].benchmarks[%d].location: %w", fileIndex, itemIndex, err)
				}
			}
		}
	}
	return nil
}

// EncodeBenchmarkList validates and encodes canonical, bounded JSON terminated by a newline.
func EncodeBenchmarkList(document BenchmarkListDocument) ([]byte, error) {
	if document.Files == nil {
		document.Files = []BenchmarkListFile{}
	} else {
		files := make([]BenchmarkListFile, len(document.Files))
		copy(files, document.Files)
		for index := range files {
			if files[index].Benchmarks == nil {
				files[index].Benchmarks = []BenchmarkListCase{}
			}
		}
		document.Files = files
	}
	if err := document.Validate(); err != nil {
		return nil, err
	}
	var buffer bytes.Buffer
	encoder := json.NewEncoder(&buffer)
	encoder.SetEscapeHTML(false)
	if err := encoder.Encode(document); err != nil {
		return nil, fmt.Errorf("encode benchmark list document: %w", err)
	}
	data := buffer.Bytes()
	if len(data) > ListMaxDocumentBytes {
		return nil, fmt.Errorf("benchmark list output %d bytes exceeds maximum %d bytes", len(data), ListMaxDocumentBytes)
	}
	if depth := listJSONNesting(data); depth > ListMaxJSONNesting {
		return nil, fmt.Errorf("benchmark list output JSON nesting %d exceeds maximum %d", depth, ListMaxJSONNesting)
	}
	return data, nil
}

func benchmarkDirectory(relativePath string) string {
	directory := path.Dir(relativePath)
	if directory == "." || directory == "/" {
		return ""
	}
	return directory
}
