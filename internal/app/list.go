package app

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/index"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/selection"
)

func listTests(ctx context.Context, options listOptions, streams IO) int {
	fail := func(code string, generation uint64, contentFingerprint string, root string, err error) int {
		if errors.Is(err, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
			return ExitCanceled
		}
		if !options.json {
			writeDiagnostic(streams.Err, "gdtest:", err)
			return ExitError
		}
		roots := sanitizeListRoots(root, options.project)
		errorGeneration, errorFingerprint, diagnostics := listDiagnosticsFromError(
			code, generation, contentFingerprint, err, roots,
		)
		document := model.NewListErrorDocument(errorGeneration, errorFingerprint, diagnostics)
		if writeErr := writeListJSON(streams, document); writeErr != nil {
			writeDiagnostic(streams.Err, "gdtest:", writeErr)
		}
		return ExitError
	}

	if err := validateRequestID(options.requestID); err != nil {
		return fail("selection.invalid", 0, "", "", err)
	}
	if !options.controlManaged {
		var stopControl func()
		ctx, streams, stopControl = withControlStdin(ctx, options.controlStdin, options.requestID, streams)
		defer stopControl()
		options.controlManaged = true
	}
	if err := ctx.Err(); err != nil {
		return ExitCanceled
	}

	root, err := projectRoot(options.project)
	if err != nil {
		return fail("config.invalid", 0, "", "", err)
	}
	projectConfig, err := loadProjectConfiguration(root)
	if err != nil {
		return fail("config.invalid", 0, "", root, err)
	}
	if options.godot != "" {
		projectConfig.Godot = options.godot
	}
	if options.onlyMode != "" {
		projectConfig.OnlyMode = options.onlyMode
	}
	if err := validateOnlyMode(projectConfig.OnlyMode); err != nil {
		return fail("config.invalid", 0, "", root, err)
	}
	if err := selection.ValidateTagFilter(options.tags, options.excludeTags, options.tagMatch); err != nil {
		return fail("selection.invalid", 0, "", root, err)
	}
	profileLayer, profileFingerprint, err := resolveSelectedProfile(projectConfig, options.profile, options.profileSet)
	if err != nil {
		return fail("selection.invalid", 0, "", root, err)
	}
	if options.staleRetry == 0 {
		warnUnfollowedLinks(root, projectConfig, streams)
	}
	staticManifest, err := index.Discover(ctx, root, discovery.Options{
		Patterns:    projectConfig.Tests,
		Exclude:     projectConfig.Exclude,
		LinkedRoots: projectConfig.LinkedRoots,
	})
	if err != nil {
		return fail("discovery.static", 0, "", root, err)
	}
	listFingerprint := listContentFingerprint(staticManifest.ContentFingerprint, profileFingerprint)
	cliLayer := selection.Layer{
		Selectors:   options.selectors,
		Suites:      options.suites,
		SuiteIDs:    options.suiteIDs,
		Name:        options.name,
		Tags:        options.tags,
		ExcludeTags: options.excludeTags,
		TagMatch:    options.tagMatch,
	}
	candidates, err := discoveryCandidates(
		staticManifest, profileLayer, options.profile, cliLayer, options.allowEmpty,
	)
	if err != nil {
		return fail("selection.invalid", 0, listFingerprint, root, err)
	}
	discoveryManifest := candidates.manifest
	effectiveProfile := candidates.effectiveProfileLayer
	effectiveCLI := candidates.effectiveCLILayer
	if options.affectedSet {
		affectedResult, affectedErr := affectedCandidates(discoveryManifest, root, options.affected)
		if affectedErr != nil {
			return fail("selection.invalid", 0, listFingerprint, root, affectedErr)
		}
		if len(affectedResult.Manifest.Files) == 0 {
			if !options.json {
				return ExitOK
			}
			emptyDocument, projectErr := model.ProjectList(model.DiscoveryManifest{
				ProtocolVersion:    model.ProtocolVersion,
				Generation:         1,
				ContentFingerprint: listFingerprint,
			}, nil)
			if projectErr != nil {
				return fail("discovery.error", 1, listFingerprint, root, projectErr)
			}
			if writeErr := writeListJSON(streams, emptyDocument); writeErr != nil {
				writeDiagnostic(streams.Err, "gdtest:", writeErr)
				return ExitError
			}
			return ExitOK
		}
		if canPreNarrowAffectedDiscovery(profileLayer, cliLayer) {
			discoveryManifest = affectedResult.Manifest
		}
	}
	sessionID := ""
	if len(discoveryManifest.Files) > 0 {
		sessionID, err = resolveSessionID(ctx, root, projectConfig)
		if err != nil {
			return fail("worker.error", 0, listFingerprint, root, err)
		}
	}
	manifest, err := completeManifest(ctx, root, projectConfig, discoveryManifest, sessionID, options.noDaemon, streams)
	if err != nil {
		if isStaleGenerationError(err) && options.staleRetry < maxStaleRetries {
			options.staleRetry++
			return listTests(ctx, options, streams)
		}
		return fail("worker.error", 0, listFingerprint, root, err)
	}
	selected, err := selectCompletedManifest(manifest, staticManifest, root, selectionOptions{
		profile:     effectiveProfile,
		profileName: options.profile,
		selectors:   effectiveCLI.Selectors,
		suites:      effectiveCLI.Suites,
		suiteIDs:    effectiveCLI.SuiteIDs,
		name:        effectiveCLI.Name,
		tags:        effectiveCLI.Tags,
		excludeTags: effectiveCLI.ExcludeTags,
		tagMatch:    effectiveCLI.TagMatch,
		allowEmpty:  options.allowEmpty,
		affectedSet: options.affectedSet,
		affected:    options.affected,
		onlyMode:    projectConfig.OnlyMode,
		applyFocus:  options.onlyModeSet,
	})
	if err != nil {
		return fail("selection.invalid", manifest.Generation, listFingerprint, root, err)
	}
	if selected.policyError != "" {
		return fail("worker.discovery", manifest.Generation, listFingerprint, root, errors.New(selected.policyError))
	}
	if err := ctx.Err(); err != nil {
		return ExitCanceled
	}
	if !options.json {
		for _, file := range selected.manifest.Files {
			for _, testCase := range file.Cases {
				if _, writeErr := fmt.Fprintln(streams.Out, testCase.ID); writeErr != nil {
					writeDiagnostic(streams.Err, "gdtest:", writeErr)
					return ExitError
				}
			}
		}
		return ExitOK
	}

	selected.manifest.ContentFingerprint = listFingerprint
	document, err := model.ProjectList(selected.manifest, staticMethodSpans(staticManifest))
	if err != nil {
		return fail("discovery.error", manifest.Generation, listFingerprint, root, err)
	}
	model.AttachDeclarationSpans(&document, staticMethodDeclarationSpans(staticManifest))
	if err := writeListJSON(streams, document); err != nil {
		var encodeErr *listEncodeError
		if errors.As(err, &encodeErr) {
			fallback := model.NewListErrorDocument(
				manifest.Generation,
				listFingerprint,
				[]model.ListDiagnostic{{
					Code:    "list.output_too_large",
					Message: sanitizeListMessage(encodeErr.Error(), sanitizeListRoots(root, options.project)),
				}},
			)
			if fallbackErr := writeListJSON(streams, fallback); fallbackErr != nil {
				writeDiagnostic(streams.Err, "gdtest:", fallbackErr)
			}
			return ExitError
		}
		writeDiagnostic(streams.Err, "gdtest:", err)
		return ExitError
	}
	return ExitOK
}

type listEncodeError struct{ err error }

func (e *listEncodeError) Error() string { return e.err.Error() }
func (e *listEncodeError) Unwrap() error { return e.err }

func writeListJSON(streams IO, document model.ListDocument) error {
	encoded, err := model.EncodeList(document)
	if err != nil {
		return &listEncodeError{err: err}
	}
	_, err = streams.Out.Write(encoded)
	return err
}

func staticMethodSpans(manifest discovery.Manifest) map[string]model.ListLocation {
	spans := make(map[string]model.ListLocation)
	for _, script := range manifest.Scripts {
		for _, method := range script.Methods {
			location := model.NewListLocation(
				method.Location.Path,
				method.Location.Line,
				method.Location.Column,
				method.Location.EndLine,
				method.Location.EndColumn,
			)
			if location != nil {
				spans[model.ListMethodLocationKey(script.Path, method.Name)] = *location
			}
		}
	}
	return spans
}

func staticMethodDeclarationSpans(manifest discovery.Manifest) map[string]model.ListLocation {
	spans := make(map[string]model.ListLocation)
	for _, script := range manifest.Scripts {
		for _, method := range script.Methods {
			if method.DeclarationSpan == nil {
				continue
			}
			location := model.NewListLocation(
				method.DeclarationSpan.Path,
				method.DeclarationSpan.Line,
				method.DeclarationSpan.Column,
				method.DeclarationSpan.EndLine,
				method.DeclarationSpan.EndColumn,
			)
			if location != nil {
				spans[model.ListMethodLocationKey(script.Path, method.Name)] = *location
			}
		}
	}
	return spans
}

func listDiagnosticsFromError(
	defaultCode string,
	generation uint64,
	contentFingerprint string,
	err error,
	roots []string,
) (uint64, string, []model.ListDiagnostic) {
	var findings *manifestErrors
	if errors.As(err, &findings) {
		if findings.generation > 0 {
			generation = findings.generation
		}
		if findings.contentFingerprint != "" {
			contentFingerprint = findings.contentFingerprint
		}
		diagnostics := make([]model.ListDiagnostic, 0, len(findings.errors))
		for _, finding := range findings.errors {
			code := finding.Code
			if code == "" {
				code = "worker.discovery"
			}
			var location *model.ListLocation
			if finding.Location != nil {
				location = model.NewListLocation(
					relativizeListPath(finding.Location.File, roots),
					finding.Location.Line,
					finding.Location.Column,
					0,
					0,
				)
			}
			diagnostics = append(diagnostics, model.ListDiagnostic{
				Code:     code,
				Message:  sanitizeListMessage(finding.Message, roots),
				Location: location,
			})
		}
		return generation, contentFingerprint, diagnostics
	}

	var diagnosticErr *discovery.DiagnosticError
	if errors.As(err, &diagnosticErr) {
		var location *model.ListLocation
		if diagnosticErr.Location != nil {
			location = model.NewListLocation(
				relativizeListPath(diagnosticErr.Location.Path, roots),
				diagnosticErr.Location.Line,
				diagnosticErr.Location.Column,
				diagnosticErr.Location.EndLine,
				diagnosticErr.Location.EndColumn,
			)
		}
		return generation, contentFingerprint, []model.ListDiagnostic{{
			Code:     diagnosticErr.Code,
			Message:  sanitizeListMessage(diagnosticErr.Message, roots),
			Location: location,
		}}
	}

	code := defaultCode
	var usageErr *selection.UsageError
	if errors.As(err, &usageErr) {
		code = "selection.invalid"
	}
	if code == "" {
		code = "discovery.error"
	}
	return generation, contentFingerprint, []model.ListDiagnostic{{
		Code:    code,
		Message: sanitizeListMessage(err.Error(), roots),
	}}
}

func sanitizeListRoots(root string, requestedProject string) []string {
	candidates := make(map[string]struct{})
	add := func(value string) {
		value = strings.TrimSpace(value)
		if value == "" {
			return
		}
		clean := filepath.Clean(value)
		if filepath.IsAbs(clean) && clean != string(filepath.Separator) {
			candidates[clean] = struct{}{}
			candidates[filepath.ToSlash(clean)] = struct{}{}
		}
		if absolute, err := filepath.Abs(value); err == nil {
			absolute = filepath.Clean(absolute)
			if absolute != string(filepath.Separator) {
				candidates[absolute] = struct{}{}
				candidates[filepath.ToSlash(absolute)] = struct{}{}
			}
			if resolved, resolveErr := filepath.EvalSymlinks(absolute); resolveErr == nil {
				resolved = filepath.Clean(resolved)
				if resolved != string(filepath.Separator) {
					candidates[resolved] = struct{}{}
					candidates[filepath.ToSlash(resolved)] = struct{}{}
				}
			}
		}
	}
	add(root)
	if requestedProject != "" {
		add(requestedProject)
	} else if workingDirectory, err := os.Getwd(); err == nil {
		if root == "" {
			add(workingDirectory)
		} else {
			canonicalRoot := filepath.Clean(root)
			if resolved, resolveErr := filepath.EvalSymlinks(canonicalRoot); resolveErr == nil {
				canonicalRoot = filepath.Clean(resolved)
			}
			directory := filepath.Clean(workingDirectory)
			for {
				if resolved, resolveErr := filepath.EvalSymlinks(directory); resolveErr == nil && filepath.Clean(resolved) == canonicalRoot {
					add(directory)
				}
				parent := filepath.Dir(directory)
				if parent == directory {
					break
				}
				directory = parent
			}
		}
	}
	roots := make([]string, 0, len(candidates))
	for candidate := range candidates {
		roots = append(roots, candidate)
	}
	sort.Slice(roots, func(i, j int) bool {
		if len(roots[i]) != len(roots[j]) {
			return len(roots[i]) > len(roots[j])
		}
		return roots[i] < roots[j]
	})
	return roots
}

func sanitizeListMessage(message string, roots []string) string {
	sanitized := message
	for _, root := range roots {
		sanitized = strings.ReplaceAll(sanitized, root+"/", "")
		sanitized = strings.ReplaceAll(sanitized, root+`\`, "")
		sanitized = strings.ReplaceAll(sanitized, root, "<project>")
	}
	return sanitized
}

func relativizeListPath(value string, roots []string) string {
	cleaned := strings.TrimSpace(value)
	cleaned = strings.TrimPrefix(cleaned, "res://")
	cleaned = strings.ReplaceAll(cleaned, `\`, "/")
	for _, root := range roots {
		slashRoot := filepath.ToSlash(root)
		if after, found := strings.CutPrefix(cleaned, slashRoot+"/"); found {
			cleaned = after
			break
		}
	}
	return cleaned
}
