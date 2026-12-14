package selection

import (
	"fmt"
	"slices"
	"strings"

	"github.com/cafecito-games/gdtest/internal/model"
)

// SuiteID identifies one root or nested suite by clean project-relative file
// path and optional per-file nested suite ID. An empty NestedID identifies the
// file's implicit root suite.
type SuiteID = model.SuiteID

// FormatSuiteID formats a root or nested suite's canonical machine selector.
func FormatSuiteID(file string, nestedID string) string {
	return model.FormatSuiteID(file, nestedID)
}

// ParseSuiteID validates and parses one machine `--suite-id` selector.
func ParseSuiteID(raw string) (SuiteID, error) {
	suiteID, err := model.ParseSuiteID(raw)
	if err != nil {
		return SuiteID{}, &UsageError{Message: err.Error()}
	}
	return suiteID, nil
}

// ParseSuiteDisplayPath parses one exact `--suite` display path into non-empty
// root-to-nested segments separated by `::`. Inside a segment, `\\` escapes a
// literal backslash and `\:` escapes a literal colon; any other escape sequence
// or empty segment is rejected fail-closed.
func ParseSuiteDisplayPath(raw string) ([]string, error) {
	segments, err := model.ParseSuiteDisplayPath(raw)
	if err != nil {
		return nil, &UsageError{Message: err.Error()}
	}
	return segments, nil
}

// FormatSuiteDisplayPath encodes exact root-to-nested display segments into a
// round-trippable `--suite` value.
func FormatSuiteDisplayPath(segments []string) string {
	return model.FormatSuiteDisplayPath(segments)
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

// Layer defines one composable selection scope whose internal entries union
// (selectors with selectors, suites with suite IDs) while separate layers
// intersect so CLI filters can only narrow a saved profile.
type Layer struct {
	Selectors   []string
	Suites      []string
	SuiteIDs    []string
	Name        string
	Tags        []string
	ExcludeTags []string
	TagMatch    string
}

// ValidateLayer validates every selector, suite, suite-id, and tag filter in a layer.
func ValidateLayer(layer Layer) error {
	if err := ValidateSelectors(layer.Selectors, layer.Suites, layer.SuiteIDs); err != nil {
		return err
	}
	tagMatch := layer.TagMatch
	if tagMatch == "" {
		tagMatch = string(TagMatchAny)
	}
	return ValidateTagFilter(layer.Tags, layer.ExcludeTags, tagMatch)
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
	Profile      *Layer
	ProfileName  string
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

type compiledLayer struct {
	label               string
	rawSelectors        []string
	normalizedSelectors []normalizedSelector
	rawSuites           []string
	parsedSuites        [][]string
	rawSuiteIDs         []string
	parsedSuiteIDs      []SuiteID
	rawName             string
	query               string
	tagFilter           TagFilter

	hasSuiteFilter      bool
	matchedRootFiles    map[string]struct{}
	matchedNestedSuites map[SuiteID]struct{}
	knownPositional     []bool
}

func (layer *compiledLayer) hasAnyFilter() bool {
	return len(layer.normalizedSelectors) > 0 || layer.hasSuiteFilter || layer.query != "" || layer.tagFilter.Active()
}

func compileLayer(layer Layer, label string) (*compiledLayer, error) {
	tagMatchMode := layer.TagMatch
	if tagMatchMode == "" {
		tagMatchMode = string(TagMatchAny)
	}
	tagFilter, err := ParseTagFilter(layer.Tags, layer.ExcludeTags, tagMatchMode)
	if err != nil {
		return nil, prefixUsageError(label, err)
	}
	normalizedSelectors := make([]normalizedSelector, len(layer.Selectors))
	for index, selector := range layer.Selectors {
		value, parseErr := normalizeSelector(selector)
		if parseErr != nil {
			return nil, &UsageError{Message: label + parseErr.Error()}
		}
		normalizedSelectors[index] = value
	}
	parsedSuites := make([][]string, len(layer.Suites))
	for index, rawSuite := range layer.Suites {
		segments, parseErr := ParseSuiteDisplayPath(rawSuite)
		if parseErr != nil {
			return nil, prefixUsageError(label, parseErr)
		}
		parsedSuites[index] = segments
	}
	parsedSuiteIDs := make([]SuiteID, len(layer.SuiteIDs))
	for index, rawSuiteID := range layer.SuiteIDs {
		suiteID, parseErr := ParseSuiteID(rawSuiteID)
		if parseErr != nil {
			return nil, prefixUsageError(label, parseErr)
		}
		parsedSuiteIDs[index] = suiteID
	}
	return &compiledLayer{
		label:               label,
		rawSelectors:        layer.Selectors,
		normalizedSelectors: normalizedSelectors,
		rawSuites:           layer.Suites,
		parsedSuites:        parsedSuites,
		rawSuiteIDs:         layer.SuiteIDs,
		parsedSuiteIDs:      parsedSuiteIDs,
		rawName:             layer.Name,
		query:               strings.ToLower(layer.Name),
		tagFilter:           tagFilter,
		hasSuiteFilter:      len(parsedSuites) > 0 || len(parsedSuiteIDs) > 0,
		matchedRootFiles:    make(map[string]struct{}),
		matchedNestedSuites: make(map[SuiteID]struct{}),
		knownPositional:     make([]bool, len(normalizedSelectors)),
	}, nil
}

func prefixUsageError(label string, err error) error {
	if label == "" {
		return err
	}
	return &UsageError{Message: label + err.Error()}
}

func (layer *compiledLayer) scopeSuites(
	manifest model.DiscoveryManifest,
	suites []indexedSuite,
	suitesByID map[SuiteID]struct{},
	allowEmpty bool,
) ([]indexedSuite, map[SuiteID]struct{}, error) {
	if len(layer.normalizedSelectors) == 0 {
		return suites, suitesByID, nil
	}
	matchedSelectors := make([]bool, len(layer.normalizedSelectors))
	allowedFiles := make(map[string]struct{}, len(manifest.Files))
	for _, file := range manifest.Files {
		filePath := normalizePath(file.Path)
		for selectorIndex, selector := range layer.normalizedSelectors {
			matches, matchErr := selector.matchesScopeFile(filePath)
			if matchErr != nil {
				return nil, nil, &UsageError{
					Message: fmt.Sprintf("%sinvalid selector %q: %v", layer.label, layer.rawSelectors[selectorIndex], matchErr),
				}
			}
			if matches {
				matchedSelectors[selectorIndex] = true
				allowedFiles[filePath] = struct{}{}
			}
		}
	}
	if !allowEmpty {
		var unknownSelectors []string
		for selectorIndex, matched := range matchedSelectors {
			if !matched {
				unknownSelectors = append(unknownSelectors, layer.rawSelectors[selectorIndex])
			}
		}
		if len(unknownSelectors) > 0 {
			return nil, nil, &UsageError{
				Message: layer.label + "unknown selector(s): " + strings.Join(unknownSelectors, ", "),
			}
		}
	}
	scopedSuites := make([]indexedSuite, 0, len(suites))
	scopedSuitesByID := make(map[SuiteID]struct{}, len(suitesByID))
	for _, suite := range suites {
		if _, ok := allowedFiles[suite.id.File]; ok {
			scopedSuites = append(scopedSuites, suite)
			scopedSuitesByID[suite.id] = struct{}{}
		}
	}
	return scopedSuites, scopedSuitesByID, nil
}

func (layer *compiledLayer) resolveSuites(
	suites []indexedSuite,
	suitesByID map[SuiteID]struct{},
	allowEmpty bool,
) error {
	if !layer.hasSuiteFilter {
		return nil
	}
	var unknownSuites []string
	for index, segments := range layer.parsedSuites {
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
			return &UsageError{
				Message: fmt.Sprintf(
					"%sambiguous suite selector %q matched %d suites; disambiguate with --suite-id: %s",
					layer.label, layer.rawSuites[index], len(matches), strings.Join(candidates, ", "),
				),
			}
		}
		if len(matches) == 0 {
			unknownSuites = append(unknownSuites, layer.rawSuites[index])
			continue
		}
		matchID := matches[0].id
		if matchID.NestedID == "" {
			layer.matchedRootFiles[matchID.File] = struct{}{}
		} else {
			layer.matchedNestedSuites[matchID] = struct{}{}
		}
	}

	var unknownSuiteIDs []string
	for index, suiteID := range layer.parsedSuiteIDs {
		if _, exists := suitesByID[suiteID]; !exists {
			unknownSuiteIDs = append(unknownSuiteIDs, layer.rawSuiteIDs[index])
			continue
		}
		if suiteID.NestedID == "" {
			layer.matchedRootFiles[suiteID.File] = struct{}{}
		} else {
			layer.matchedNestedSuites[suiteID] = struct{}{}
		}
	}

	if !allowEmpty {
		if len(unknownSuites) > 0 {
			return &UsageError{
				Message: layer.label + "unknown suite selector(s): " + strings.Join(unknownSuites, ", "),
			}
		}
		if len(unknownSuiteIDs) > 0 {
			return &UsageError{
				Message: layer.label + "unknown suite-id selector(s): " + strings.Join(unknownSuiteIDs, ", "),
			}
		}
	}
	return nil
}

// SelectCompleted applies optional saved-profile selection intersected with CLI
// positional selectors, repeated `--suite` and `--suite-id` scopes, `--name`,
// `--tag` / `--exclude-tag` / `--tag-match`, optional affected-file
// intersection, and optional plan-wide focus policy to one completed
// DiscoveryManifest while preserving source order and emitting each case ID at
// most once.
func SelectCompleted(manifest model.DiscoveryManifest, options CompletedOptions) (CompletedResult, error) {
	cliInput := Layer{
		Selectors:   options.Selectors,
		Suites:      options.Suites,
		SuiteIDs:    options.SuiteIDs,
		Name:        options.Name,
		Tags:        options.Tags,
		ExcludeTags: options.ExcludeTags,
		TagMatch:    options.TagMatch,
	}
	cliLayer, err := compileLayer(cliInput, "")
	if err != nil {
		return CompletedResult{}, err
	}

	var profileLayer *compiledLayer
	var layers []*compiledLayer
	if options.Profile != nil {
		profileLabel := "profile: "
		if options.ProfileName != "" {
			profileLabel = fmt.Sprintf("profile %q: ", options.ProfileName)
		}
		profileLayer, err = compileLayer(*options.Profile, profileLabel)
		if err != nil {
			return CompletedResult{}, err
		}
		layers = []*compiledLayer{profileLayer, cliLayer}
	} else {
		layers = []*compiledLayer{cliLayer}
	}

	suites, suitesByID := indexManifestSuites(manifest)
	for _, layer := range layers {
		if !layer.hasSuiteFilter {
			continue
		}
		scopedSuites, scopedSuitesByID, scopeErr := layer.scopeSuites(manifest, suites, suitesByID, options.AllowEmpty)
		if scopeErr != nil {
			return CompletedResult{}, scopeErr
		}
		if err := layer.resolveSuites(scopedSuites, scopedSuitesByID, options.AllowEmpty); err != nil {
			return CompletedResult{}, err
		}
	}

	seenCaseIDs := make(map[string]struct{})
	selectedFiles := make([]model.DiscoveryFile, 0, len(manifest.Files))
	positionalFileSelected := make([]bool, len(layers))
	suiteFileSelected := make([]bool, len(layers))
	positionalCaseSelected := make([]bool, len(layers))

	for _, file := range manifest.Files {
		filePath := normalizePath(file.Path)
		for layerIndex, layer := range layers {
			fileSelected := len(layer.normalizedSelectors) == 0
			for selectorIndex, selector := range layer.normalizedSelectors {
				matches, matchErr := selector.matchesFile(filePath)
				if matchErr != nil {
					return CompletedResult{}, &UsageError{
						Message: fmt.Sprintf("%sinvalid selector %q: %v", layer.label, layer.rawSelectors[selectorIndex], matchErr),
					}
				}
				if matches {
					layer.knownPositional[selectorIndex] = true
					fileSelected = true
				}
			}
			positionalFileSelected[layerIndex] = fileSelected
			_, suiteFileSelected[layerIndex] = layer.matchedRootFiles[filePath]
		}

		selectedCases := make([]model.DiscoveryCase, 0, len(file.Cases))
		for _, testCase := range file.Cases {
			normalizedID := normalizeStableID(testCase.ID)
			for layerIndex, layer := range layers {
				caseSelected := false
				for selectorIndex, selector := range layer.normalizedSelectors {
					if selector.stableID() != "" && selector.stableID() == normalizedID {
						layer.knownPositional[selectorIndex] = true
						caseSelected = true
					}
				}
				positionalCaseSelected[layerIndex] = caseSelected
			}

			caseInfo := CaseInfo{
				ID:         testCase.ID,
				Name:       testCase.Name,
				MethodName: testCase.MethodName,
			}
			matchedAll := true
			for layerIndex, layer := range layers {
				if !positionalFileSelected[layerIndex] && !positionalCaseSelected[layerIndex] {
					matchedAll = false
					break
				}
				if layer.hasSuiteFilter && !suiteFileSelected[layerIndex] && !caseMatchesNestedSuite(filePath, testCase, layer.matchedNestedSuites) {
					matchedAll = false
					break
				}
				if layer.query != "" && !caseNameMatches(caseInfo, layer.query) {
					matchedAll = false
					break
				}
				if !layer.tagFilter.Matches(testCase.Tags) {
					matchedAll = false
					break
				}
			}
			if !matchedAll {
				continue
			}
			if _, duplicate := seenCaseIDs[testCase.ID]; duplicate {
				continue
			}
			seenCaseIDs[testCase.ID] = struct{}{}
			selectedCases = append(selectedCases, testCase)
		}

		keepEmptyFile := len(file.Cases) == 0
		if keepEmptyFile {
			for layerIndex, layer := range layers {
				if layer.query != "" || layer.tagFilter.Active() || !positionalFileSelected[layerIndex] ||
					(layer.hasSuiteFilter && !suiteFileSelected[layerIndex]) {
					keepEmptyFile = false
					break
				}
			}
		}
		if len(selectedCases) > 0 || keepEmptyFile {
			selectedFile := file
			selectedFile.Cases = selectedCases
			selectedFiles = append(selectedFiles, selectedFile)
		}
	}

	if !options.AllowEmpty {
		for _, layer := range layers {
			var unknownPositional []string
			for index, matched := range layer.knownPositional {
				if !matched {
					unknownPositional = append(unknownPositional, layer.rawSelectors[index])
				}
			}
			if len(unknownPositional) > 0 {
				return CompletedResult{}, &UsageError{
					Message: layer.label + "unknown selector(s): " + strings.Join(unknownPositional, ", "),
				}
			}
		}
		if len(selectedFiles) == 0 {
			if err := emptySelectionError(options.ProfileName, profileLayer, cliLayer); err != nil {
				return CompletedResult{}, err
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

func emptySelectionError(profileName string, profileLayer *compiledLayer, cliLayer *compiledLayer) error {
	if profileLayer != nil {
		profileReference := "profile"
		if profileName != "" {
			profileReference = fmt.Sprintf("profile %q", profileName)
		}
		if profileLayer.hasAnyFilter() && cliLayer.hasAnyFilter() {
			return &UsageError{
				Message: fmt.Sprintf("%s intersected with CLI selectors matched no tests", profileReference),
			}
		}
		if profileLayer.hasAnyFilter() {
			return &UsageError{
				Message: fmt.Sprintf("%s matched no tests", profileReference),
			}
		}
	}
	if cliLayer.query != "" && !cliLayer.tagFilter.Active() {
		return &UsageError{
			Message: fmt.Sprintf("name filter %q matched no tests", cliLayer.rawName),
		}
	}
	if cliLayer.tagFilter.Active() && cliLayer.query == "" && len(cliLayer.normalizedSelectors) == 0 && !cliLayer.hasSuiteFilter {
		return &UsageError{
			Message: "tag filter matched no tests",
		}
	}
	if cliLayer.tagFilter.Active() || cliLayer.query != "" || (len(cliLayer.normalizedSelectors) > 0 && cliLayer.hasSuiteFilter) {
		return &UsageError{
			Message: "selectors matched no tests",
		}
	}
	return nil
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
