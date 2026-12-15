package model

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"unicode/utf8"
)

// ListSchemaVersion is the public schema version for `gdtest list --json`.
const ListSchemaVersion = 1

// List output bounds keep machine discovery predictable and finite.
const (
	ListMaxDocumentBytes          = 16 << 20
	ListMaxJSONNesting            = 64
	ListMaxDiagnostics            = 1024
	ListMaxDiagnosticMessageBytes = 8 * 1024
	ListMaxSuiteDepth             = 64
)

// ListStatus values distinguish an executable discovery tree from a failed discovery result.
const (
	ListStatusOK    = "ok"
	ListStatusError = "error"
)

// ListDocument is the versioned, bounded, backend-neutral output of `gdtest list --json`.
type ListDocument struct {
	SchemaVersion      int              `json:"schema_version"`
	Status             string           `json:"status"`
	Generation         uint64           `json:"generation,omitempty"`
	ContentFingerprint string           `json:"content_fingerprint,omitempty"`
	Files              []ListFile       `json:"files"`
	Diagnostics        []ListDiagnostic `json:"diagnostics,omitempty"`
	Metadata           map[string]any   `json:"metadata,omitempty"`
}

// ListFile describes one discovered test file and its implicit root suite in plan order.
type ListFile struct {
	Path     string         `json:"path"`
	Suite    ListRootSuite  `json:"suite"`
	Cases    []ListCase     `json:"cases"`
	Metadata map[string]any `json:"metadata,omitempty"`
}

// ListRootSuite describes the implicit file-level root suite.
type ListRootSuite struct {
	Name     string         `json:"name"`
	Location *ListLocation  `json:"location,omitempty"`
	Tags     []string       `json:"tags,omitempty"`
	Metadata map[string]any `json:"metadata,omitempty"`
}

// ListSuite describes one enclosing nested dynamic suite in outermost-to-innermost order.
type ListSuite struct {
	ID       string         `json:"id"`
	Name     string         `json:"name"`
	IsOnly   bool           `json:"is_only,omitempty"`
	Location *ListLocation  `json:"location,omitempty"`
	Tags     []string       `json:"tags,omitempty"`
	Metadata map[string]any `json:"metadata,omitempty"`
}

// ListCase describes one ordered, selectable test case discovered without executing its body.
type ListCase struct {
	ID            string         `json:"id"`
	Name          string         `json:"name"`
	MethodName    string         `json:"method_name,omitempty"`
	ParameterName string         `json:"parameter_name,omitempty"`
	IsOnly        bool           `json:"is_only,omitempty"`
	Location      *ListLocation  `json:"location,omitempty"`
	Tags          []string       `json:"tags,omitempty"`
	Suites        []ListSuite    `json:"suites,omitempty"`
	Metadata      map[string]any `json:"metadata,omitempty"`
}

// ListLocation identifies a project-relative source position or half-open span.
// Line and column coordinates are 1-based. Unavailable coordinates are omitted
// rather than invented.
type ListLocation struct {
	File      string `json:"file"`
	Line      *int   `json:"line,omitempty"`
	Column    *int   `json:"column,omitempty"`
	EndLine   *int   `json:"end_line,omitempty"`
	EndColumn *int   `json:"end_column,omitempty"`
}

// ListDiagnostic is a structured discovery, parse, configuration, or selector finding.
type ListDiagnostic struct {
	Code     string        `json:"code"`
	Message  string        `json:"message"`
	Location *ListLocation `json:"location,omitempty"`
}

// NewListLocation constructs a validated project-relative location, omitting any
// unavailable or non-positive coordinates instead of inventing a line or column.
func NewListLocation(file string, line, column, endLine, endColumn int) *ListLocation {
	cleanFile := normalizeListFilePath(file)
	if cleanFile == "" {
		return nil
	}
	location := &ListLocation{File: cleanFile}
	if line >= 1 {
		lineCopy := line
		location.Line = &lineCopy
		if column >= 1 {
			columnCopy := column
			location.Column = &columnCopy
		}
		if endLine >= line {
			endLineCopy := endLine
			location.EndLine = &endLineCopy
			if column >= 1 && endColumn >= 1 && (endLine > line || endColumn >= column) {
				endColumnCopy := endColumn
				location.EndColumn = &endColumnCopy
			}
		}
	}
	return location
}

// ListMethodLocationKey derives the lookup key for static method spans passed to ProjectList.
func ListMethodLocationKey(file, methodName string) string {
	return normalizeListFilePath(file) + "\x00" + methodName
}

// ProjectList projects a completed, selected discovery manifest into a validated
// v1 list document. Manifests containing errors are refused fail-closed.
func ProjectList(manifest DiscoveryManifest, staticSpans map[string]ListLocation) (ListDocument, error) {
	if len(manifest.Errors) > 0 {
		return ListDocument{}, errors.New("cannot project a discovery manifest with errors into an executable list")
	}
	files := make([]ListFile, 0, len(manifest.Files))
	for _, file := range manifest.Files {
		rootName := file.Name
		if rootName == "" {
			rootName = file.Path
		}
		cases := make([]ListCase, 0, len(file.Cases))
		for _, testCase := range file.Cases {
			suites := make([]ListSuite, 0, len(testCase.Suites))
			for _, suite := range testCase.Suites {
				suites = append(suites, ListSuite{
					ID:       suite.ID,
					Name:     suite.Name,
					IsOnly:   suite.IsOnly,
					Location: NewListLocation(suite.File, suite.Line, 0, 0, 0),
					Tags:     slices.Clone(suite.Tags),
				})
			}
			location := projectCaseLocation(testCase, staticSpans)
			cases = append(cases, ListCase{
				ID:            testCase.ID,
				Name:          testCase.Name,
				MethodName:    testCase.MethodName,
				ParameterName: testCase.ParameterName,
				IsOnly:        testCase.IsOnly,
				Location:      location,
				Tags:          slices.Clone(testCase.Tags),
				Suites:        suites,
			})
		}
		files = append(files, ListFile{
			Path: file.Path,
			Suite: ListRootSuite{
				Name:     rootName,
				Location: NewListLocation(file.Path, file.Line, 0, 0, 0),
				Tags:     slices.Clone(file.Tags),
			},
			Cases: cases,
		})
	}
	document := ListDocument{
		SchemaVersion:      ListSchemaVersion,
		Status:             ListStatusOK,
		Generation:         manifest.Generation,
		ContentFingerprint: manifest.ContentFingerprint,
		Files:              files,
	}
	if err := document.Validate(); err != nil {
		return ListDocument{}, err
	}
	return document, nil
}

// NewListErrorDocument builds a fail-closed error list document carrying bounded
// diagnostics and an explicit empty files slice (never a partial executable tree).
func NewListErrorDocument(
	generation uint64,
	contentFingerprint string,
	diagnostics []ListDiagnostic,
) ListDocument {
	bounded := make([]ListDiagnostic, 0, min(len(diagnostics), ListMaxDiagnostics))
	for _, diagnostic := range diagnostics {
		if len(bounded) >= ListMaxDiagnostics-1 && len(diagnostics) > ListMaxDiagnostics {
			remaining := len(diagnostics) - len(bounded)
			bounded = append(bounded, ListDiagnostic{
				Code:    "list.diagnostics_truncated",
				Message: fmt.Sprintf("%d additional diagnostic(s) omitted to stay within the %d diagnostic bound", remaining, ListMaxDiagnostics),
			})
			break
		}
		code := strings.TrimSpace(diagnostic.Code)
		if code == "" {
			code = "discovery.error"
		}
		message := truncateUTF8Bytes(strings.TrimSpace(diagnostic.Message), ListMaxDiagnosticMessageBytes)
		if message == "" {
			message = "discovery failed"
		}
		var location *ListLocation
		if diagnostic.Location != nil {
			line, column, endLine, endColumn := 0, 0, 0, 0
			if diagnostic.Location.Line != nil {
				line = *diagnostic.Location.Line
			}
			if diagnostic.Location.Column != nil {
				column = *diagnostic.Location.Column
			}
			if diagnostic.Location.EndLine != nil {
				endLine = *diagnostic.Location.EndLine
			}
			if diagnostic.Location.EndColumn != nil {
				endColumn = *diagnostic.Location.EndColumn
			}
			location = NewListLocation(diagnostic.Location.File, line, column, endLine, endColumn)
		}
		bounded = append(bounded, ListDiagnostic{
			Code:     code,
			Message:  message,
			Location: location,
		})
	}
	if len(bounded) == 0 {
		bounded = append(bounded, ListDiagnostic{
			Code:    "discovery.error",
			Message: "discovery failed",
		})
	}
	return ListDocument{
		SchemaVersion:      ListSchemaVersion,
		Status:             ListStatusError,
		Generation:         generation,
		ContentFingerprint: contentFingerprint,
		Files:              []ListFile{},
		Diagnostics:        bounded,
	}
}

// CaseIDs returns all discovered case IDs in document order.
func (d ListDocument) CaseIDs() []string {
	total := 0
	for _, file := range d.Files {
		total += len(file.Cases)
	}
	ids := make([]string, 0, total)
	for _, file := range d.Files {
		for _, testCase := range file.Cases {
			ids = append(ids, testCase.ID)
		}
	}
	return ids
}

// EncodeList validates document and encodes canonical, bounded JSON terminated by a newline.
func EncodeList(document ListDocument) ([]byte, error) {
	if document.Files == nil {
		document.Files = []ListFile{}
	} else {
		files := make([]ListFile, len(document.Files))
		copy(files, document.Files)
		for index := range files {
			if files[index].Cases == nil {
				files[index].Cases = []ListCase{}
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
		return nil, fmt.Errorf("encode list document: %w", err)
	}
	data := buffer.Bytes()
	if len(data) > ListMaxDocumentBytes {
		return nil, fmt.Errorf("list output %d bytes exceeds maximum %d bytes", len(data), ListMaxDocumentBytes)
	}
	if depth := listJSONNesting(data); depth > ListMaxJSONNesting {
		return nil, fmt.Errorf("list output JSON nesting %d exceeds maximum %d", depth, ListMaxJSONNesting)
	}
	return data, nil
}

// DecodeList strictly validates and decodes a bounded v1 `gdtest list --json` payload.
func DecodeList(data []byte) (ListDocument, error) {
	if len(data) == 0 {
		return ListDocument{}, errors.New("decode list document: empty input")
	}
	if len(data) > ListMaxDocumentBytes {
		return ListDocument{}, fmt.Errorf("decode list document: payload %d bytes exceeds maximum %d bytes", len(data), ListMaxDocumentBytes)
	}
	if depth := listJSONNesting(data); depth > ListMaxJSONNesting {
		return ListDocument{}, fmt.Errorf("decode list document: JSON nesting %d exceeds maximum %d", depth, ListMaxJSONNesting)
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	var document ListDocument
	if err := decoder.Decode(&document); err != nil {
		return ListDocument{}, fmt.Errorf("decode list document: %w", err)
	}
	var trailing any
	if err := decoder.Decode(&trailing); !errors.Is(err, io.EOF) {
		return ListDocument{}, errors.New("decode list document: unexpected trailing content")
	}
	if err := document.Validate(); err != nil {
		return ListDocument{}, err
	}
	return document, nil
}

// Validate enforces the fail-closed schema, path-neutrality, location, and bound contracts.
func (d ListDocument) Validate() error {
	if d.SchemaVersion != ListSchemaVersion {
		return fmt.Errorf("list schema version %d is unsupported; expected %d", d.SchemaVersion, ListSchemaVersion)
	}
	if d.Files == nil {
		return errors.New("list document must include a files array")
	}
	switch d.Status {
	case ListStatusOK:
		if len(d.Diagnostics) > 0 {
			return errors.New("list document with status ok must not include diagnostics")
		}
		if d.Generation == 0 {
			return errors.New("list document with status ok requires a positive generation")
		}
		if strings.TrimSpace(d.ContentFingerprint) == "" {
			return errors.New("list document with status ok requires a content fingerprint")
		}
	case ListStatusError:
		if len(d.Files) > 0 {
			return errors.New("list document with status error must not publish executable files")
		}
		if len(d.Diagnostics) == 0 {
			return errors.New("list document with status error requires at least one diagnostic")
		}
		if len(d.Diagnostics) > ListMaxDiagnostics {
			return fmt.Errorf("list document has %d diagnostics, exceeding maximum %d", len(d.Diagnostics), ListMaxDiagnostics)
		}
	default:
		return fmt.Errorf("list document status %q must be %q or %q", d.Status, ListStatusOK, ListStatusError)
	}
	seenFiles := make(map[string]struct{}, len(d.Files))
	seenCases := make(map[string]struct{})
	for fileIndex, file := range d.Files {
		if err := validateListFile(fileIndex, file, seenFiles, seenCases); err != nil {
			return err
		}
	}
	for diagnosticIndex, diagnostic := range d.Diagnostics {
		if err := validateListDiagnostic(diagnosticIndex, diagnostic); err != nil {
			return err
		}
	}
	return nil
}

func validateListFile(
	fileIndex int,
	file ListFile,
	seenFiles map[string]struct{},
	seenCases map[string]struct{},
) error {
	if !ValidRelativePath(file.Path) {
		return fmt.Errorf("files[%d].path %q must be a clean project-relative path", fileIndex, file.Path)
	}
	if _, duplicate := seenFiles[file.Path]; duplicate {
		return fmt.Errorf("files[%d].path %q duplicates an earlier file", fileIndex, file.Path)
	}
	seenFiles[file.Path] = struct{}{}
	if file.Suite.Name == "" {
		return fmt.Errorf("files[%d].suite.name must not be empty", fileIndex)
	}
	if file.Suite.Location != nil {
		if err := file.Suite.Location.Validate(); err != nil {
			return fmt.Errorf("files[%d].suite.location: %w", fileIndex, err)
		}
	}
	if err := ValidateTags(file.Suite.Tags); err != nil {
		return fmt.Errorf("files[%d].suite.%w", fileIndex, err)
	}
	if file.Cases == nil {
		return fmt.Errorf("files[%d].cases must be an array", fileIndex)
	}
	for caseIndex, testCase := range file.Cases {
		if testCase.ID == "" {
			return fmt.Errorf("files[%d].cases[%d].id must not be empty", fileIndex, caseIndex)
		}
		idFile, _, hasSeparator := strings.Cut(testCase.ID, "::")
		if !hasSeparator || idFile != file.Path {
			return fmt.Errorf("files[%d].cases[%d].id %q must belong to %q", fileIndex, caseIndex, testCase.ID, file.Path)
		}
		if _, duplicate := seenCases[testCase.ID]; duplicate {
			return fmt.Errorf("files[%d].cases[%d].id %q duplicates an earlier case", fileIndex, caseIndex, testCase.ID)
		}
		seenCases[testCase.ID] = struct{}{}
		if testCase.Name == "" {
			return fmt.Errorf("files[%d].cases[%d].name must not be empty", fileIndex, caseIndex)
		}
		if testCase.Location != nil {
			if err := testCase.Location.Validate(); err != nil {
				return fmt.Errorf("files[%d].cases[%d].location: %w", fileIndex, caseIndex, err)
			}
		}
		if err := ValidateTags(testCase.Tags); err != nil {
			return fmt.Errorf("files[%d].cases[%d].%w", fileIndex, caseIndex, err)
		}
		if len(testCase.Suites) > ListMaxSuiteDepth {
			return fmt.Errorf("files[%d].cases[%d].suites depth %d exceeds maximum %d", fileIndex, caseIndex, len(testCase.Suites), ListMaxSuiteDepth)
		}
		for suiteIndex, suite := range testCase.Suites {
			if suite.ID == "" {
				return fmt.Errorf("files[%d].cases[%d].suites[%d].id must not be empty", fileIndex, caseIndex, suiteIndex)
			}
			if suite.Name == "" {
				return fmt.Errorf("files[%d].cases[%d].suites[%d].name must not be empty", fileIndex, caseIndex, suiteIndex)
			}
			if suite.Location != nil {
				if err := suite.Location.Validate(); err != nil {
					return fmt.Errorf("files[%d].cases[%d].suites[%d].location: %w", fileIndex, caseIndex, suiteIndex, err)
				}
			}
			if err := ValidateTags(suite.Tags); err != nil {
				return fmt.Errorf("files[%d].cases[%d].suites[%d].%w", fileIndex, caseIndex, suiteIndex, err)
			}
		}
	}
	return nil
}

func validateListDiagnostic(index int, diagnostic ListDiagnostic) error {
	if strings.TrimSpace(diagnostic.Code) == "" {
		return fmt.Errorf("diagnostics[%d].code must not be empty", index)
	}
	if strings.TrimSpace(diagnostic.Message) == "" {
		return fmt.Errorf("diagnostics[%d].message must not be empty", index)
	}
	if len(diagnostic.Message) > ListMaxDiagnosticMessageBytes {
		return fmt.Errorf("diagnostics[%d].message exceeds maximum %d bytes", index, ListMaxDiagnosticMessageBytes)
	}
	if diagnostic.Location != nil {
		if err := diagnostic.Location.Validate(); err != nil {
			return fmt.Errorf("diagnostics[%d].location: %w", index, err)
		}
	}
	return nil
}

// Validate checks that a ListLocation uses clean project-relative paths and
// strictly 1-based coordinates without invented zeros or reversed spans.
func (l ListLocation) Validate() error {
	if !ValidRelativePath(l.File) {
		return fmt.Errorf("file %q must be a clean project-relative path", l.File)
	}
	if l.Line != nil && *l.Line < 1 {
		return fmt.Errorf("line %d must be >= 1", *l.Line)
	}
	if l.Column != nil {
		if l.Line == nil {
			return errors.New("column requires a 1-based line")
		}
		if *l.Column < 1 {
			return fmt.Errorf("column %d must be >= 1", *l.Column)
		}
	}
	if l.EndLine != nil {
		if l.Line == nil {
			return errors.New("end_line requires a 1-based line")
		}
		if *l.EndLine < *l.Line {
			return fmt.Errorf("end_line %d must be >= line %d", *l.EndLine, *l.Line)
		}
	}
	if l.EndColumn != nil {
		if l.EndLine == nil || l.Column == nil {
			return errors.New("end_column requires end_line and column")
		}
		if *l.EndColumn < 1 {
			return fmt.Errorf("end_column %d must be >= 1", *l.EndColumn)
		}
		if *l.EndLine == *l.Line && *l.EndColumn < *l.Column {
			return fmt.Errorf("end_column %d must be >= column %d on line %d", *l.EndColumn, *l.Column, *l.Line)
		}
	}
	return nil
}

// ValidRelativePath reports whether value is a clean, forward-slashed,
// project-relative path with no res:// prefix, parent traversal, or drive/root prefix.
func ValidRelativePath(value string) bool {
	if value == "" || filepath.IsAbs(value) || strings.Contains(value, `\`) ||
		strings.HasPrefix(value, "res://") || strings.HasPrefix(value, "/") ||
		(len(value) >= 3 && ((value[0] >= 'A' && value[0] <= 'Z') || (value[0] >= 'a' && value[0] <= 'z')) && value[1] == ':' && value[2] == '/') {
		return false
	}
	cleanPath := path.Clean(value)
	return cleanPath == value && cleanPath != "." && cleanPath != ".." &&
		!strings.HasPrefix(cleanPath, "../")
}

func normalizeListFilePath(value string) string {
	trimmed := strings.TrimPrefix(strings.TrimSpace(value), "res://")
	trimmed = strings.TrimPrefix(trimmed, "./")
	if !ValidRelativePath(trimmed) {
		return ""
	}
	return trimmed
}

func projectCaseLocation(testCase DiscoveryCase, staticSpans map[string]ListLocation) *ListLocation {
	if testCase.MethodName != "" && testCase.Line >= 1 && len(staticSpans) > 0 {
		key := ListMethodLocationKey(testCase.File, testCase.MethodName)
		if span, ok := staticSpans[key]; ok && span.Line != nil && *span.Line == testCase.Line {
			copied := cloneListLocation(span)
			return &copied
		}
	}
	return NewListLocation(testCase.File, testCase.Line, 0, 0, 0)
}

func cloneListLocation(source ListLocation) ListLocation {
	cloned := ListLocation{File: source.File}
	if source.Line != nil {
		value := *source.Line
		cloned.Line = &value
	}
	if source.Column != nil {
		value := *source.Column
		cloned.Column = &value
	}
	if source.EndLine != nil {
		value := *source.EndLine
		cloned.EndLine = &value
	}
	if source.EndColumn != nil {
		value := *source.EndColumn
		cloned.EndColumn = &value
	}
	return cloned
}

// AttachDeclarationSpans enriches static method cases on a validated ListDocument
// with proven declaration spans in case.Metadata["declaration_span"] without
// mutating identifier Location coordinates.
func AttachDeclarationSpans(document *ListDocument, declarationSpans map[string]ListLocation) {
	if document == nil || len(declarationSpans) == 0 {
		return
	}
	for fileIndex := range document.Files {
		file := &document.Files[fileIndex]
		for caseIndex := range file.Cases {
			testCase := &file.Cases[caseIndex]
			if testCase.MethodName == "" || testCase.Location == nil || testCase.Location.Line == nil {
				continue
			}
			key := ListMethodLocationKey(testCase.Location.File, testCase.MethodName)
			span, ok := declarationSpans[key]
			if !ok || span.Validate() != nil || span.Line == nil || span.EndLine == nil {
				continue
			}
			if *span.Line > *testCase.Location.Line || *span.EndLine < *testCase.Location.Line {
				continue
			}
			if testCase.Metadata == nil {
				testCase.Metadata = make(map[string]any, 1)
			}
			testCase.Metadata["declaration_span"] = cloneListLocation(span)
		}
	}
}

func truncateUTF8Bytes(value string, limit int) string {
	if len(value) <= limit {
		return value
	}
	const ellipsis = "..."
	if limit <= len(ellipsis) {
		return value[:limit]
	}
	cutoff := limit - len(ellipsis)
	for cutoff > 0 && !utf8.RuneStart(value[cutoff]) {
		cutoff--
	}
	return value[:cutoff] + ellipsis
}

func listJSONNesting(data []byte) int {
	depth := 0
	maximum := 0
	inString := false
	escaped := false
	for _, current := range data {
		if inString {
			if escaped {
				escaped = false
				continue
			}
			if current == '\\' {
				escaped = true
				continue
			}
			if current == '"' {
				inString = false
			}
			continue
		}
		switch current {
		case '"':
			inString = true
		case '{', '[':
			depth++
			maximum = max(maximum, depth)
		case '}', ']':
			depth--
		}
	}
	return maximum
}
