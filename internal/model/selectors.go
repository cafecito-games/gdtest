package model

import (
	"fmt"
	"path"
	"strings"
	"unicode"
	"unicode/utf8"
)

// TagMatchMode controls how multiple included tags combine.
type TagMatchMode string

const (
	// TagMatchAny selects cases matching at least one included tag.
	TagMatchAny TagMatchMode = "any"
	// TagMatchAll selects cases matching every included tag.
	TagMatchAll TagMatchMode = "all"
)

// ParseTagMatchMode validates one explicit tag match mode.
func ParseTagMatchMode(raw string) (TagMatchMode, error) {
	switch TagMatchMode(raw) {
	case TagMatchAny:
		return TagMatchAny, nil
	case TagMatchAll:
		return TagMatchAll, nil
	default:
		return "", fmt.Errorf("invalid tag match mode %q: must be %q or %q", raw, TagMatchAny, TagMatchAll)
	}
}

// ParsedSelector is the normalized representation of one path, directory, glob,
// or exact stable test ID selector.
type ParsedSelector struct {
	Path          string
	StableID      string
	DirectoryOnly bool
	Glob          bool
}

// ParseSelector validates and normalizes one selector using the shared CLI and
// configuration rules.
func ParseSelector(selector string) (ParsedSelector, error) {
	original := selector
	selector = strings.ReplaceAll(selector, `\`, "/")
	if selector == "" {
		return ParsedSelector{}, fmt.Errorf("selector must not be empty")
	}
	if strings.ContainsFunc(original, unicode.IsControl) {
		return ParsedSelector{}, fmt.Errorf("selector %q must not contain control characters", original)
	}
	if strings.HasPrefix(selector, "/") || hasWindowsVolume(selector) {
		return ParsedSelector{}, fmt.Errorf("selector %q must be project-relative", original)
	}
	if before, after, ok := strings.Cut(selector, "::"); ok {
		if after == "" || strings.HasSuffix(before, "/") {
			return ParsedSelector{}, fmt.Errorf("invalid stable test selector %q", original)
		}
		clean, err := cleanRelativeSelector(before, original)
		if err != nil {
			return ParsedSelector{}, err
		}
		if clean == "." || strings.ContainsAny(clean, "*?[") {
			return ParsedSelector{}, fmt.Errorf("invalid stable test selector %q", original)
		}
		return ParsedSelector{StableID: clean + "::" + after}, nil
	}
	directoryOnly := strings.HasSuffix(selector, "/")
	clean, err := cleanRelativeSelector(selector, original)
	if err != nil {
		return ParsedSelector{}, err
	}
	isGlob := strings.ContainsAny(clean, "*?[")
	if isGlob {
		for _, part := range strings.Split(clean, "/") {
			if part == "**" {
				continue
			}
			if _, matchErr := path.Match(part, ""); matchErr != nil {
				return ParsedSelector{}, fmt.Errorf("invalid selector %q: %v", original, matchErr)
			}
		}
	}
	return ParsedSelector{Path: clean, DirectoryOnly: directoryOnly, Glob: isGlob}, nil
}

// NormalizeSelectorPath normalizes a project-relative file path for selector matching.
func NormalizeSelectorPath(value string) string {
	clean, _ := cleanRelativeSelector(strings.ReplaceAll(value, `\`, "/"), value)
	return clean
}

// NormalizeStableID normalizes the file path portion of a stable test ID.
func NormalizeStableID(value string) string {
	before, after, ok := strings.Cut(strings.ReplaceAll(value, `\`, "/"), "::")
	if !ok {
		return value
	}
	return NormalizeSelectorPath(before) + "::" + after
}

// SuiteID identifies one root or nested suite by clean project-relative file
// path and optional per-file nested suite ID. An empty NestedID identifies the
// file's implicit root suite.
type SuiteID struct {
	File     string
	NestedID string
}

// String returns the canonical machine suite selector: "<file>" for a root
// suite or "<file>::<nested_id>" for a nested suite.
func (id SuiteID) String() string {
	return FormatSuiteID(id.File, id.NestedID)
}

// FormatSuiteID formats a root or nested suite's canonical machine selector.
func FormatSuiteID(file string, nestedID string) string {
	cleanFile := NormalizeSelectorPath(file)
	if nestedID == "" {
		return cleanFile
	}
	return cleanFile + "::" + nestedID
}

// ParseSuiteID validates and parses one machine `--suite-id` selector.
func ParseSuiteID(raw string) (SuiteID, error) {
	if raw == "" {
		return SuiteID{}, fmt.Errorf("suite-id selector must not be empty")
	}
	if strings.ContainsFunc(raw, unicode.IsControl) {
		return SuiteID{}, fmt.Errorf("invalid suite-id selector %q: must not contain control characters", raw)
	}
	filePart, nestedPart, hasNested := strings.Cut(raw, "::")
	normalizedFile := strings.ReplaceAll(filePart, `\`, "/")
	if normalizedFile == "" {
		return SuiteID{}, fmt.Errorf("invalid suite-id selector %q: file path must not be empty", raw)
	}
	if strings.HasPrefix(normalizedFile, "/") || hasWindowsVolume(normalizedFile) {
		return SuiteID{}, fmt.Errorf("suite-id selector %q must be project-relative", raw)
	}
	if strings.HasSuffix(normalizedFile, "/") {
		return SuiteID{}, fmt.Errorf("invalid suite-id selector %q: file path must not end with /", raw)
	}
	cleanFile, err := cleanRelativeSelector(normalizedFile, raw)
	if err != nil {
		return SuiteID{}, fmt.Errorf("invalid suite-id selector %q: %v", raw, err)
	}
	if cleanFile == "." || strings.ContainsAny(cleanFile, "*?[") {
		return SuiteID{}, fmt.Errorf("invalid suite-id selector %q: file path must name one test file", raw)
	}
	if hasNested {
		if nestedPart == "" {
			return SuiteID{}, fmt.Errorf("invalid suite-id selector %q: nested suite id must not be empty", raw)
		}
		if strings.Contains(nestedPart, "::") {
			return SuiteID{}, fmt.Errorf("invalid suite-id selector %q: nested suite id must not contain \"::\"", raw)
		}
	}
	return SuiteID{File: cleanFile, NestedID: nestedPart}, nil
}

// ParseSuiteDisplayPath parses one exact `--suite` display path into non-empty
// root-to-nested segments separated by `::`. Inside a segment, `\\` escapes a
// literal backslash and `\:` escapes a literal colon; any other escape sequence
// or empty segment is rejected fail-closed.
func ParseSuiteDisplayPath(raw string) ([]string, error) {
	if raw == "" {
		return nil, fmt.Errorf("suite selector must not be empty")
	}
	var segments []string
	var current strings.Builder
	for index := 0; index < len(raw); {
		if raw[index] == '\\' {
			if index+1 >= len(raw) {
				return nil, fmt.Errorf("invalid suite selector %q: trailing escape character", raw)
			}
			nextByte := raw[index+1]
			if nextByte == '\\' || nextByte == ':' {
				current.WriteByte(nextByte)
				index += 2
				continue
			}
			nextRune, _ := utf8.DecodeRuneInString(raw[index+1:])
			return nil, fmt.Errorf("invalid suite selector %q: unsupported escape sequence \\%c", raw, nextRune)
		}
		if raw[index] == ':' && index+1 < len(raw) && raw[index+1] == ':' {
			if current.Len() == 0 {
				return nil, fmt.Errorf("invalid suite selector %q: empty suite segment", raw)
			}
			segments = append(segments, current.String())
			current.Reset()
			index += 2
			continue
		}
		current.WriteByte(raw[index])
		index++
	}
	if current.Len() == 0 {
		return nil, fmt.Errorf("invalid suite selector %q: empty suite segment", raw)
	}
	segments = append(segments, current.String())
	return segments, nil
}

// FormatSuiteDisplayPath encodes exact root-to-nested display segments into a
// round-trippable `--suite` value.
func FormatSuiteDisplayPath(segments []string) string {
	encoded := make([]string, len(segments))
	for index, segment := range segments {
		var builder strings.Builder
		builder.Grow(len(segment))
		for position := 0; position < len(segment); position++ {
			character := segment[position]
			if character == '\\' || character == ':' {
				builder.WriteByte('\\')
			}
			builder.WriteByte(character)
		}
		encoded[index] = builder.String()
	}
	return strings.Join(encoded, "::")
}

// CleanRelativeSelector validates and cleans one project-relative path selector.
func CleanRelativeSelector(value string) (string, error) {
	return cleanRelativeSelector(value, value)
}

func cleanRelativeSelector(value string, original string) (string, error) {
	if strings.HasPrefix(value, "res://") {
		value = strings.TrimPrefix(value, "res://")
		if value == "" {
			return "", fmt.Errorf("selector %q must not be empty", original)
		}
	}
	if strings.HasPrefix(value, "/") || hasWindowsVolume(value) {
		return "", fmt.Errorf("selector %q must be project-relative", original)
	}
	value = strings.TrimPrefix(value, "./")
	clean := path.Clean(value)
	if clean == ".." || strings.HasPrefix(clean, "../") {
		return "", fmt.Errorf("selector %q escapes the project root", original)
	}
	return clean, nil
}

func hasWindowsVolume(value string) bool {
	return len(value) >= 3 && ((value[0] >= 'A' && value[0] <= 'Z') || (value[0] >= 'a' && value[0] <= 'z')) &&
		value[1] == ':' && value[2] == '/'
}
