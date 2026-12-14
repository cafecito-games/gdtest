// Package discovery performs deterministic static GDScript test discovery.
package discovery

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"unicode"

	"github.com/cafecito-games/gdparser"
	"github.com/cafecito-games/gdparser/ast"
	"github.com/cafecito-games/gdparser/lexer"
	"github.com/cafecito-games/gdparser/parser"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/pathglob"
	"github.com/cafecito-games/gdtest/internal/projectlayout"
)

// DiagnosticError is a source-located static discovery or parse failure.
// Its Error string preserves the human-readable CLI diagnostic while exposing
// structured code, message, and project-relative coordinates to machine callers.
type DiagnosticError struct {
	Code      string
	Message   string
	Location  *Location
	formatted string
	cause     error
}

// Error returns the human-readable diagnostic text.
func (e *DiagnosticError) Error() string { return e.formatted }

// Unwrap returns the underlying error when one was wrapped.
func (e *DiagnosticError) Unwrap() error { return e.cause }

func wrapParseError(relative string, err error) error {
	cleanPath := normalizeRelative(relative)
	formatted := fmt.Sprintf("parse %s: %s", relative, err.Error())
	var parseErr *parser.Error
	if errors.As(err, &parseErr) {
		location := sourceLocation(cleanPath, parseErr.Token.Span)
		message := fmt.Sprintf("%s (found %s)", parseErr.Message, parseErr.Token)
		return &DiagnosticError{
			Code:      "discovery.parse",
			Message:   message,
			Location:  &location,
			formatted: formatted,
			cause:     err,
		}
	}
	var lexErr *lexer.Error
	if errors.As(err, &lexErr) {
		location := Location{
			Path:   cleanPath,
			Line:   lexErr.Position.Line,
			Column: lexErr.Position.Column,
		}
		return &DiagnosticError{
			Code:      "discovery.parse",
			Message:   lexErr.Message,
			Location:  &location,
			formatted: formatted,
			cause:     err,
		}
	}
	location := Location{Path: cleanPath}
	return &DiagnosticError{
		Code:      "discovery.parse",
		Message:   err.Error(),
		Location:  &location,
		formatted: formatted,
		cause:     err,
	}
}

// Manifest is an ordered, project-relative static test manifest.
type Manifest struct {
	Files                 []model.FilePlan `json:"files"`
	Scripts               []ScriptMetadata `json:"scripts,omitempty"`
	StructuralFingerprint string           `json:"structural_fingerprint"`
	ContentFingerprint    string           `json:"content_fingerprint"`
}

// Options controls filesystem discovery.
type Options struct {
	Patterns    []string
	Exclude     []string
	LinkedRoots []string
}

// ParseFunc parses one project-relative GDScript source. Cached discovery may
// provide a content-addressed implementation while direct callers use gdparser.
type ParseFunc func(relative string, source []byte) (*ast.File, error)

// Discover walks root and builds a deterministic static index. All GDScript
// files participate in inheritance and dependency resolution, while only
// matching GDTest descendants contribute executable plans.
func Discover(root string, options Options) (Manifest, error) {
	return DiscoverWithParser(root, options, gdparser.ParseFile)
}

// DiscoverWithParser performs discovery with an injected syntax-tree parser.
func DiscoverWithParser(root string, options Options, parse ParseFunc) (Manifest, error) {
	if parse == nil {
		return Manifest{}, errors.New("discovery parser is nil")
	}
	if len(options.Patterns) == 0 {
		options.Patterns = []string{"**/*.test.gd"}
	}
	layout, err := projectlayout.Resolve(root, options.LinkedRoots)
	if err != nil {
		return Manifest{}, err
	}
	var paths []string
	err = layout.Walk(func(relative string, entry fs.DirEntry) error {
		if entry.IsDir() && pathglob.MatchesAny(relative+"/placeholder", options.Exclude) {
			return fs.SkipDir
		}
		if entry.Type().IsRegular() && strings.HasSuffix(relative, ".gd") && !pathglob.MatchesAny(relative, options.Exclude) {
			paths = append(paths, relative)
		}
		return nil
	})
	if err != nil {
		return Manifest{}, fmt.Errorf("walk project: %w", err)
	}
	sort.Strings(paths)
	scripts := make(map[string]*parsedScript, len(paths))
	for _, relative := range paths {
		data, err := os.ReadFile(filepath.Join(root, filepath.FromSlash(relative)))
		if err != nil {
			return Manifest{}, fmt.Errorf("read %s: %w", relative, err)
		}
		tree, err := parse(relative, data)
		if err != nil {
			return Manifest{}, wrapParseError(relative, err)
		}
		script, err := inspectScript(relative, data, tree, false)
		if err != nil {
			return Manifest{}, err
		}
		scripts[script.metadata.Path] = &script
	}
	resolveInheritance(scripts)
	for _, relative := range paths {
		script := scripts[normalizeRelative(relative)]
		if !script.metadata.ExtendsGDTest {
			continue
		}
		validated, err := inspectScript(script.metadata.Path, script.source, script.tree, true)
		if err != nil {
			return Manifest{}, err
		}
		script.localFileTags = validated.localFileTags
		script.localMethodTags = validated.localMethodTags
	}
	if err := resolveInheritedTags(scripts); err != nil {
		return Manifest{}, err
	}

	manifest := Manifest{
		Files:   make([]model.FilePlan, 0),
		Scripts: make([]ScriptMetadata, 0, len(paths)),
	}
	var structural, content strings.Builder
	for _, relative := range paths {
		relative = normalizeRelative(relative)
		script := scripts[relative]
		manifest.Scripts = append(manifest.Scripts, script.metadata)
		structural.WriteString(relative)
		structural.WriteByte(0)
		structural.WriteString(script.metadata.StructuralFingerprint)
		if script.metadata.ExtendsGDTest {
			structural.WriteString(":gdtest")
		}
		structural.WriteByte('\n')
		content.WriteString(relative)
		content.WriteByte(0)
		content.WriteString(script.metadata.ContentFingerprint)
		content.WriteByte('\n')
		if pathglob.MatchesAny(relative, options.Patterns) && script.metadata.ExtendsGDTest {
			manifest.Files = append(manifest.Files, script.plan)
		}
	}
	manifest.StructuralFingerprint = fingerprint([]byte(structural.String()))
	manifest.ContentFingerprint = fingerprint([]byte(content.String()))
	return manifest, nil
}

// Parse discovers direct method tests from one source file in source order.
func Parse(relative string, source []byte) (model.FilePlan, error) {
	tree, err := gdparser.ParseFile(relative, source)
	if err != nil {
		return model.FilePlan{}, wrapParseError(relative, err)
	}
	script, err := inspectScript(relative, source, tree, true)
	if err != nil {
		return model.FilePlan{}, err
	}
	return script.plan, nil
}

func displayName(name string) string {
	words := strings.ReplaceAll(name, "_", " ")
	if words == "" {
		return words
	}
	runes := []rune(words)
	runes[0] = unicode.ToUpper(runes[0])
	return string(runes)
}

type discoverySelector struct {
	path          string
	stableID      string
	directoryOnly bool
	glob          bool
}

// Select filters a manifest by exact file path, directory, glob, or stable ID.
func Select(manifest Manifest, selectors []string, allowEmpty bool) (Manifest, error) {
	if len(selectors) == 0 {
		return manifest, nil
	}
	normalized := make([]discoverySelector, len(selectors))
	for index, selector := range selectors {
		parsed, err := normalizeDiscoverySelector(selector)
		if err != nil {
			return Manifest{}, err
		}
		normalized[index] = parsed
	}
	selected := Manifest{
		Scripts:               manifest.Scripts,
		StructuralFingerprint: manifest.StructuralFingerprint,
		ContentFingerprint:    manifest.ContentFingerprint,
	}
	known := make([]bool, len(selectors))
	seenCaseIDs := make(map[string]struct{})
	for _, file := range manifest.Files {
		out := model.FilePlan{Path: file.Path, Tags: slices.Clone(file.Tags)}
		fileSelected := false
		for index, selector := range normalized {
			if selector.matchesFile(file.Path) {
				known[index] = true
				fileSelected = true
			}
		}
		for _, testCase := range file.Cases {
			caseSelected := false
			for index, selector := range normalized {
				if selector.stableID != "" && selector.stableID == testCase.ID {
					known[index] = true
					caseSelected = true
				}
			}
			if !fileSelected && !caseSelected {
				continue
			}
			if _, duplicate := seenCaseIDs[testCase.ID]; duplicate {
				continue
			}
			seenCaseIDs[testCase.ID] = struct{}{}
			out.Cases = append(out.Cases, testCase)
		}
		if fileSelected || len(out.Cases) > 0 {
			selected.Files = append(selected.Files, out)
		}
	}
	var unknown []string
	for index, selector := range selectors {
		if !known[index] {
			unknown = append(unknown, selector)
		}
	}
	if len(unknown) > 0 && !allowEmpty {
		return Manifest{}, fmt.Errorf("unknown selector(s): %s", strings.Join(unknown, ", "))
	}
	if len(selected.Files) == 0 && !allowEmpty {
		return Manifest{}, errors.New("selectors matched no tests")
	}
	return selected, nil
}

func (s discoverySelector) matchesFile(filePath string) bool {
	if s.stableID != "" {
		return false
	}
	if s.glob {
		return pathglob.Match(s.path, filePath)
	}
	if s.path == "." {
		return true
	}
	if s.directoryOnly {
		return strings.HasPrefix(filePath, s.path+"/")
	}
	return s.path == filePath || strings.HasPrefix(filePath, s.path+"/")
}

func normalizeDiscoverySelector(selector string) (discoverySelector, error) {
	original := selector
	selector = strings.ReplaceAll(selector, `\`, "/")
	if selector == "" {
		return discoverySelector{}, errors.New("selector must not be empty")
	}
	if strings.HasPrefix(selector, "/") ||
		(len(selector) >= 3 && selector[1] == ':' && selector[2] == '/') {
		return discoverySelector{}, fmt.Errorf("selector %q must be project-relative", original)
	}
	if before, after, ok := strings.Cut(selector, "::"); ok {
		if after == "" || strings.HasSuffix(before, "/") {
			return discoverySelector{}, fmt.Errorf("invalid stable test selector %q", original)
		}
		cleanFile, err := cleanDiscoveryPath(before, original)
		if err != nil {
			return discoverySelector{}, err
		}
		if cleanFile == "." || strings.ContainsAny(cleanFile, "*?[") {
			return discoverySelector{}, fmt.Errorf("invalid stable test selector %q", original)
		}
		return discoverySelector{stableID: cleanFile + "::" + after}, nil
	}
	directoryOnly := strings.HasSuffix(selector, "/")
	clean, err := cleanDiscoveryPath(selector, original)
	if err != nil {
		return discoverySelector{}, err
	}
	isGlob := strings.ContainsAny(clean, "*?[")
	if isGlob {
		for _, part := range strings.Split(clean, "/") {
			if part == "**" {
				continue
			}
			if _, err := path.Match(part, ""); err != nil {
				return discoverySelector{}, fmt.Errorf("invalid selector %q: %w", original, err)
			}
		}
	}
	return discoverySelector{path: clean, directoryOnly: directoryOnly, glob: isGlob}, nil
}

func cleanDiscoveryPath(value, original string) (string, error) {
	value = strings.TrimPrefix(value, "res://")
	if strings.HasPrefix(value, "/") {
		return "", fmt.Errorf("selector %q must be project-relative", original)
	}
	value = strings.TrimPrefix(value, "./")
	clean := filepath.ToSlash(filepath.Clean(filepath.FromSlash(value)))
	if clean == ".." || strings.HasPrefix(clean, "../") {
		return "", fmt.Errorf("selector %q escapes the project root", original)
	}
	return clean, nil
}
