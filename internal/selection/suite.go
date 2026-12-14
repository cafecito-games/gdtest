package selection

import (
	"fmt"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/cafecito-games/gdtest/internal/model"
)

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
	cleanFile := normalizePath(file)
	if nestedID == "" {
		return cleanFile
	}
	return cleanFile + "::" + nestedID
}

// ParseSuiteID validates and parses one machine `--suite-id` selector.
func ParseSuiteID(raw string) (SuiteID, error) {
	if raw == "" {
		return SuiteID{}, &UsageError{Message: "suite-id selector must not be empty"}
	}
	filePart, nestedPart, hasNested := strings.Cut(raw, "::")
	normalizedFile := strings.ReplaceAll(filePart, `\`, "/")
	if normalizedFile == "" {
		return SuiteID{}, &UsageError{Message: fmt.Sprintf("invalid suite-id selector %q: file path must not be empty", raw)}
	}
	if strings.HasPrefix(normalizedFile, "/") || hasWindowsVolume(normalizedFile) {
		return SuiteID{}, &UsageError{Message: fmt.Sprintf("suite-id selector %q must be project-relative", raw)}
	}
	if strings.HasSuffix(normalizedFile, "/") {
		return SuiteID{}, &UsageError{Message: fmt.Sprintf("invalid suite-id selector %q: file path must not end with /", raw)}
	}
	cleanFile, err := cleanRelative(normalizedFile)
	if err != nil {
		return SuiteID{}, &UsageError{Message: fmt.Sprintf("invalid suite-id selector %q: %v", raw, err)}
	}
	if cleanFile == "." || strings.ContainsAny(cleanFile, "*?[") {
		return SuiteID{}, &UsageError{Message: fmt.Sprintf("invalid suite-id selector %q: file path must name one test file", raw)}
	}
	if hasNested {
		if nestedPart == "" {
			return SuiteID{}, &UsageError{Message: fmt.Sprintf("invalid suite-id selector %q: nested suite id must not be empty", raw)}
		}
		if strings.Contains(nestedPart, "::") {
			return SuiteID{}, &UsageError{Message: fmt.Sprintf("invalid suite-id selector %q: nested suite id must not contain ::", raw)}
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
		return nil, &UsageError{Message: "suite selector must not be empty"}
	}
	var segments []string
	var current strings.Builder
	for index := 0; index < len(raw); {
		if raw[index] == '\\' {
			if index+1 >= len(raw) {
				return nil, &UsageError{Message: fmt.Sprintf("invalid suite selector %q: trailing escape character", raw)}
			}
			nextByte := raw[index+1]
			if nextByte == '\\' || nextByte == ':' {
				current.WriteByte(nextByte)
				index += 2
				continue
			}
			nextRune, _ := utf8.DecodeRuneInString(raw[index+1:])
			return nil, &UsageError{Message: fmt.Sprintf("invalid suite selector %q: unsupported escape sequence \\%c", raw, nextRune)}
		}
		if raw[index] == ':' && index+1 < len(raw) && raw[index+1] == ':' {
			if current.Len() == 0 {
				return nil, &UsageError{Message: fmt.Sprintf("invalid suite selector %q: empty suite segment", raw)}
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
		return nil, &UsageError{Message: fmt.Sprintf("invalid suite selector %q: empty suite segment", raw)}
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

// ValidateSelectors validates positional, `--suite`, and `--suite-id` selector
// syntax before any discovery or affected-path short-circuit.
func ValidateSelectors(selectors []string, suites []string, suiteIDs []string) error {
	for _, selector := range selectors {
		if _, err := normalizeSelector(selector); err != nil {
			return &UsageError{Message: err.Error()}
		}
	}
	for _, suite := range suites {
		if _, err := ParseSuiteDisplayPath(suite); err != nil {
			return err
		}
	}
	for _, suiteID := range suiteIDs {
		if _, err := ParseSuiteID(suiteID); err != nil {
			return err
		}
	}
	return nil
}

// OnlyPolicyError mirrors the worker's Protocol.only_policy_error so every
// command enforces require/forbid focus policy identically.
func OnlyPolicyError(onlyMode string, hasFocus bool) string {
	switch onlyMode {
	case "", "auto", "ignore":
		return ""
	case "require":
		if hasFocus {
			return ""
		}
		return "only mode requires at least one focused selected case"
	case "forbid":
		if hasFocus {
			return "focused tests are forbidden by only mode"
		}
		return ""
	default:
		return "unsupported only mode: " + onlyMode
	}
}

// CompletedOptions controls unified completed-manifest selection shared by
// list, run, and watch.
type CompletedOptions struct {
	Selectors    []string
	Suites       []string
	SuiteIDs     []string
	Name         string
	Tags         []string
	ExcludeTags  []string
	TagMatch     string
	AllowedFiles map[string]struct{}
	OnlyMode     string
	ApplyFocus   bool
	AllowEmpty   bool
}

// CompletedResult holds the filtered DiscoveryManifest, ordered unique case
// IDs, and plan-wide focus resolution metadata.
type CompletedResult struct {
	Manifest    model.DiscoveryManifest
	CaseIDs     []string
	HasFocus    bool
	PolicyError string
}

type indexedSuite struct {
	id       SuiteID
	segments []string
}

// SelectCompleted applies positional selectors, repeated `--suite` and
// `--suite-id` scopes, `--name`, `--tag` / `--exclude-tag` / `--tag-match`,
// optional affected-file intersection, and optional plan-wide focus policy to
// one completed DiscoveryManifest while preserving source order and emitting
// each case ID at most once.
func SelectCompleted(manifest model.DiscoveryManifest, options CompletedOptions) (CompletedResult, error) {
	tagMatchMode := options.TagMatch
	if tagMatchMode == "" {
		tagMatchMode = string(TagMatchAny)
	}
	tagFilter, err := ParseTagFilter(options.Tags, options.ExcludeTags, tagMatchMode)
	if err != nil {
		return CompletedResult{}, err
	}
	normalizedSelectors := make([]normalizedSelector, len(options.Selectors))
	for index, selector := range options.Selectors {
		value, err := normalizeSelector(selector)
		if err != nil {
			return CompletedResult{}, &UsageError{Message: err.Error()}
		}
		normalizedSelectors[index] = value
	}
	parsedSuites := make([][]string, len(options.Suites))
	for index, rawSuite := range options.Suites {
		segments, err := ParseSuiteDisplayPath(rawSuite)
		if err != nil {
			return CompletedResult{}, err
		}
		parsedSuites[index] = segments
	}
	parsedSuiteIDs := make([]SuiteID, len(options.SuiteIDs))
	for index, rawSuiteID := range options.SuiteIDs {
		suiteID, err := ParseSuiteID(rawSuiteID)
		if err != nil {
			return CompletedResult{}, err
		}
		parsedSuiteIDs[index] = suiteID
	}

	suites, suitesByID := indexManifestSuites(manifest)

	hasSuiteFilter := len(parsedSuites) > 0 || len(parsedSuiteIDs) > 0
	matchedRootFiles := make(map[string]struct{})
	matchedNestedSuites := make(map[SuiteID]struct{})
	if hasSuiteFilter {
		var unknownSuites []string
		for index, segments := range parsedSuites {
			var matches []indexedSuite
			for _, candidate := range suites {
				if slices.Equal(candidate.segments, segments) {
					matches = append(matches, candidate)
				}
			}
			if len(matches) > 1 {
				candidates := make([]string, len(matches))
				for matchIndex, match := range matches {
					candidates[matchIndex] = match.id.String()
				}
				return CompletedResult{}, &UsageError{
					Message: fmt.Sprintf(
						"ambiguous suite selector %q matched %d suites; disambiguate with --suite-id: %s",
						options.Suites[index], len(matches), strings.Join(candidates, ", "),
					),
				}
			}
			if len(matches) == 0 {
				unknownSuites = append(unknownSuites, options.Suites[index])
				continue
			}
			matchID := matches[0].id
			if matchID.NestedID == "" {
				matchedRootFiles[matchID.File] = struct{}{}
			} else {
				matchedNestedSuites[matchID] = struct{}{}
			}
		}

		var unknownSuiteIDs []string
		for index, suiteID := range parsedSuiteIDs {
			if _, exists := suitesByID[suiteID]; !exists {
				unknownSuiteIDs = append(unknownSuiteIDs, options.SuiteIDs[index])
				continue
			}
			if suiteID.NestedID == "" {
				matchedRootFiles[suiteID.File] = struct{}{}
			} else {
				matchedNestedSuites[suiteID] = struct{}{}
			}
		}

		if !options.AllowEmpty {
			if len(unknownSuites) > 0 {
				return CompletedResult{}, &UsageError{
					Message: "unknown suite selector(s): " + strings.Join(unknownSuites, ", "),
				}
			}
			if len(unknownSuiteIDs) > 0 {
				return CompletedResult{}, &UsageError{
					Message: "unknown suite-id selector(s): " + strings.Join(unknownSuiteIDs, ", "),
				}
			}
		}
	}

	knownPositional := make([]bool, len(normalizedSelectors))
	seenCaseIDs := make(map[string]struct{})
	query := strings.ToLower(options.Name)
	selectedFiles := make([]model.DiscoveryFile, 0, len(manifest.Files))
	for _, file := range manifest.Files {
		filePath := normalizePath(file.Path)
		positionalFileSelected := len(normalizedSelectors) == 0
		for index, selector := range normalizedSelectors {
			matches, err := selector.matchesFile(filePath)
			if err != nil {
				return CompletedResult{}, &UsageError{
					Message: fmt.Sprintf("invalid selector %q: %v", options.Selectors[index], err),
				}
			}
			if matches {
				knownPositional[index] = true
				positionalFileSelected = true
			}
		}
		_, suiteFileSelected := matchedRootFiles[filePath]

		selectedCases := make([]model.DiscoveryCase, 0, len(file.Cases))
		for _, testCase := range file.Cases {
			normalizedID := normalizeStableID(testCase.ID)
			positionalCaseSelected := false
			for index, selector := range normalizedSelectors {
				if selector.stableID != "" && selector.stableID == normalizedID {
					knownPositional[index] = true
					positionalCaseSelected = true
				}
			}
			if !positionalFileSelected && !positionalCaseSelected {
				continue
			}
			if hasSuiteFilter && !suiteFileSelected && !caseMatchesNestedSuite(filePath, testCase, matchedNestedSuites) {
				continue
			}
			if query != "" && !caseNameMatches(CaseInfo{
				ID:         testCase.ID,
				Name:       testCase.Name,
				MethodName: testCase.MethodName,
			}, query) {
				continue
			}
			if !tagFilter.Matches(testCase.Tags) {
				continue
			}
			if _, duplicate := seenCaseIDs[testCase.ID]; duplicate {
				continue
			}
			seenCaseIDs[testCase.ID] = struct{}{}
			selectedCases = append(selectedCases, testCase)
		}
		if len(selectedCases) > 0 || (len(file.Cases) == 0 && query == "" && !tagFilter.Active() && positionalFileSelected && (!hasSuiteFilter || suiteFileSelected)) {
			selectedFile := file
			selectedFile.Cases = selectedCases
			selectedFiles = append(selectedFiles, selectedFile)
		}
	}

	var unknownPositional []string
	for index, matched := range knownPositional {
		if !matched {
			unknownPositional = append(unknownPositional, options.Selectors[index])
		}
	}
	if len(unknownPositional) > 0 && !options.AllowEmpty {
		return CompletedResult{}, &UsageError{
			Message: "unknown selector(s): " + strings.Join(unknownPositional, ", "),
		}
	}
	if len(selectedFiles) == 0 && !options.AllowEmpty {
		if query != "" && !tagFilter.Active() {
			return CompletedResult{}, &UsageError{
				Message: fmt.Sprintf("name filter %q matched no tests", options.Name),
			}
		}
		if tagFilter.Active() && query == "" && len(normalizedSelectors) == 0 && !hasSuiteFilter {
			return CompletedResult{}, &UsageError{
				Message: "tag filter matched no tests",
			}
		}
		if tagFilter.Active() || query != "" || (len(normalizedSelectors) > 0 && hasSuiteFilter) {
			return CompletedResult{}, &UsageError{
				Message: "selectors matched no tests",
			}
		}
	}

	if options.AllowedFiles != nil {
		filteredFiles := make([]model.DiscoveryFile, 0, len(selectedFiles))
		for _, file := range selectedFiles {
			if _, allowed := options.AllowedFiles[normalizePath(file.Path)]; allowed {
				filteredFiles = append(filteredFiles, file)
			}
		}
		selectedFiles = filteredFiles
	}

	hasFocus := false
	totalCases := 0
	for _, file := range selectedFiles {
		for _, testCase := range file.Cases {
			totalCases++
			if testCase.IsOnly {
				hasFocus = true
			}
		}
	}

	policyError := ""
	if totalCases > 0 && options.ApplyFocus {
		policyError = OnlyPolicyError(options.OnlyMode, hasFocus)
		if policyError == "" && hasFocus && options.OnlyMode != "ignore" {
			focusedFiles := make([]model.DiscoveryFile, 0, len(selectedFiles))
			for _, file := range selectedFiles {
				focusedCases := make([]model.DiscoveryCase, 0, len(file.Cases))
				for _, testCase := range file.Cases {
					if testCase.IsOnly {
						focusedCases = append(focusedCases, testCase)
					}
				}
				if len(focusedCases) > 0 {
					focusedFile := file
					focusedFile.Cases = focusedCases
					focusedFiles = append(focusedFiles, focusedFile)
				}
			}
			selectedFiles = focusedFiles
		}
	}

	caseIDs := make([]string, 0, totalCases)
	for _, file := range selectedFiles {
		for _, testCase := range file.Cases {
			caseIDs = append(caseIDs, testCase.ID)
		}
	}

	filteredManifest := manifest
	filteredManifest.Files = selectedFiles
	return CompletedResult{
		Manifest:    filteredManifest,
		CaseIDs:     caseIDs,
		HasFocus:    hasFocus,
		PolicyError: policyError,
	}, nil
}

func indexManifestSuites(manifest model.DiscoveryManifest) ([]indexedSuite, map[SuiteID]struct{}) {
	suites := make([]indexedSuite, 0, len(manifest.Files))
	seen := make(map[SuiteID]struct{}, len(manifest.Files))
	for _, file := range manifest.Files {
		filePath := normalizePath(file.Path)
		rootName := file.Name
		if rootName == "" {
			rootName = filePath
		}
		rootID := SuiteID{File: filePath}
		if _, exists := seen[rootID]; !exists {
			seen[rootID] = struct{}{}
			suites = append(suites, indexedSuite{
				id:       rootID,
				segments: []string{rootName},
			})
		}
		for _, testCase := range file.Cases {
			segments := make([]string, 0, 1+len(testCase.Suites))
			segments = append(segments, rootName)
			for _, suite := range testCase.Suites {
				segments = append(segments, suite.Name)
				nestedID := SuiteID{File: filePath, NestedID: suite.ID}
				if _, exists := seen[nestedID]; exists {
					continue
				}
				seen[nestedID] = struct{}{}
				suites = append(suites, indexedSuite{
					id:       nestedID,
					segments: append([]string(nil), segments...),
				})
			}
		}
	}
	return suites, seen
}

func caseMatchesNestedSuite(filePath string, testCase model.DiscoveryCase, matched map[SuiteID]struct{}) bool {
	for _, suite := range testCase.Suites {
		if _, exists := matched[SuiteID{File: filePath, NestedID: suite.ID}]; exists {
			return true
		}
	}
	return false
}
