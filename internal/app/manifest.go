package app

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/dynamic"
	"github.com/cafecito-games/gdtest/internal/generation"
	"github.com/cafecito-games/gdtest/internal/model"
	projectidentity "github.com/cafecito-games/gdtest/internal/project"
	"github.com/cafecito-games/gdtest/internal/projectlayout"
	"github.com/cafecito-games/gdtest/internal/projectmeta"
	"github.com/cafecito-games/gdtest/internal/selection"
	"github.com/cafecito-games/gdtest/internal/service"
	"github.com/cafecito-games/gdtest/internal/version"
	sourcewatch "github.com/cafecito-games/gdtest/internal/watch"
	"github.com/cafecito-games/gdtest/internal/worker"
)

type completedSelection struct {
	manifest    model.DiscoveryManifest
	ids         []string
	reasons     []selection.Reason
	message     string
	hasFocus    bool
	policyError string
}

type selectionOptions struct {
	profile     *selection.Layer
	profileName string
	selectors   []string
	suites      []string
	suiteIDs    []string
	name        string
	tags        []string
	excludeTags []string
	tagMatch    string
	allowEmpty  bool
	affectedSet bool
	affected    []string
	onlyMode    string
	applyFocus  bool
}

type discoveryCandidateResult struct {
	manifest              discovery.Manifest
	effectiveProfileLayer *selection.Layer
	effectiveCLILayer     selection.Layer
}

func completeManifest(
	ctx context.Context,
	root string,
	projectConfig config.Project,
	static discovery.Manifest,
	sessionID string,
	noDaemon bool,
	streams IO,
) (model.DiscoveryManifest, error) {
	return completeManifestWithTimings(
		ctx, root, projectConfig, static, sessionID, noDaemon, streams, nil,
	)
}

func completeManifestWithTimings(
	ctx context.Context,
	root string,
	projectConfig config.Project,
	static discovery.Manifest,
	sessionID string,
	noDaemon bool,
	streams IO,
	timings map[string]time.Duration,
) (model.DiscoveryManifest, error) {
	if len(static.Files) == 0 {
		return model.DiscoveryManifest{
			ProtocolVersion: model.ProtocolVersion, Generation: 1,
			ContentFingerprint: static.ContentFingerprint,
		}, nil
	}
	onlyMode := projectConfig.OnlyMode
	leakCheck := projectConfig.LeakCheck.ToModel()
	plan := model.TestPlan{
		ProtocolVersion:    model.ProtocolVersion,
		RunID:              newID(),
		Generation:         1,
		CaseTimeout:        time.Duration(projectConfig.CaseTimeout),
		ContentFingerprint: static.ContentFingerprint,
		OnlyMode:           onlyMode,
		LeakCheck:          leakCheck,
		Files:              static.Files,
	}
	configuration, err := json.Marshal(struct {
		Tests       []string         `json:"tests"`
		Exclude     []string         `json:"exclude"`
		OnlyMode    string           `json:"only_mode"`
		CaseTimeout config.Duration  `json:"case_timeout"`
		LeakCheck   model.LeakCheck  `json:"leak_check"`
		Files       []model.FilePlan `json:"files"`
	}{
		Tests: projectConfig.Tests, Exclude: projectConfig.Exclude,
		OnlyMode: onlyMode, CaseTimeout: projectConfig.CaseTimeout,
		LeakCheck: leakCheck, Files: static.Files,
	})
	if err != nil {
		return model.DiscoveryManifest{}, fmt.Errorf("encode dynamic discovery configuration: %w", err)
	}
	identity, err := godotIdentity(projectConfig.Godot)
	if err != nil {
		return model.DiscoveryManifest{}, err
	}
	var discoveryTimings map[string]time.Duration
	compute := func(computeCtx context.Context) (model.DiscoveryManifest, error) {
		var manifest model.DiscoveryManifest
		var computeTimings map[string]time.Duration
		var computeErr error
		if noDaemon {
			manifest, computeTimings, computeErr = discoverForeground(
				computeCtx, root, projectConfig.Godot, plan, streams,
			)
		} else {
			manifest, computeTimings, computeErr = discoverDaemon(
				computeCtx, sessionID, root, projectConfig.Godot,
				time.Duration(projectConfig.WorkerIdleTimeout), plan,
			)
		}
		discoveryTimings = computeTimings
		return manifest, computeErr
	}
	if !noDaemon {
		generation, generationErr := daemonGeneration(
			ctx, sessionID, root, projectConfig.Godot,
			time.Duration(projectConfig.WorkerIdleTimeout),
		)
		if generationErr != nil {
			return model.DiscoveryManifest{}, generationErr
		}
		plan.Generation = generation
	}
	relevantPaths, err := sourcewatch.RelevantPaths(ctx, root)
	if err != nil {
		return model.DiscoveryManifest{}, fmt.Errorf("enumerate dynamic discovery inputs: %w", err)
	}
	inputSnapshot, err := generation.BuildContent(ctx, root, relevantPaths)
	if err != nil {
		return model.DiscoveryManifest{}, fmt.Errorf("fingerprint dynamic discovery inputs: %w", err)
	}
	cacheIdentity := dynamic.Identity{
		ToolVersion: version.BuildID(), RuntimeVersion: version.Product,
		GodotIdentity: identity, Configuration: configuration,
		ContentFingerprint: static.ContentFingerprint,
		InputFingerprint:   inputSnapshot.ContentFingerprint(),
		Generation:         plan.Generation,
	}
	store, err := cache.Default(version.BuildID())
	if err != nil {
		manifest, computeErr := compute(ctx)
		mergeDiscoveryTimings(timings, discoveryTimings)
		if computeErr != nil {
			return model.DiscoveryManifest{}, computeErr
		}
		if len(manifest.Errors) > 0 {
			return model.DiscoveryManifest{}, &manifestErrors{
				errors:             manifest.Errors,
				generation:         manifest.Generation,
				contentFingerprint: manifest.ContentFingerprint,
			}
		}
		return manifest, nil
	}
	manifest, hit, err := dynamic.LoadOrCompute(ctx, store, cacheIdentity, compute)
	if err != nil {
		return model.DiscoveryManifest{}, err
	}
	if !hit {
		mergeDiscoveryTimings(timings, discoveryTimings)
	}
	if len(manifest.Errors) > 0 {
		return model.DiscoveryManifest{}, &manifestErrors{
			errors:             manifest.Errors,
			generation:         manifest.Generation,
			contentFingerprint: manifest.ContentFingerprint,
		}
	}
	return manifest, nil
}

func discoveryCandidates(
	manifest discovery.Manifest,
	profileLayer *selection.Layer,
	profileName string,
	cliLayer selection.Layer,
	allowEmpty bool,
) (discoveryCandidateResult, error) {
	if err := selection.ValidateLayer(cliLayer); err != nil {
		return discoveryCandidateResult{}, err
	}
	if profileLayer == nil {
		candidateManifest, err := layerFileCandidates(manifest, cliLayer, "", allowEmpty)
		if err != nil {
			return discoveryCandidateResult{}, err
		}
		return discoveryCandidateResult{
			manifest:          candidateManifest,
			effectiveCLILayer: cliLayer,
		}, nil
	}
	if err := selection.ValidateLayer(*profileLayer); err != nil {
		return discoveryCandidateResult{}, err
	}
	profileLabel := fmt.Sprintf("profile %q: ", profileName)
	profileCandidates, err := layerFileCandidates(manifest, *profileLayer, profileLabel, allowEmpty)
	if err != nil {
		return discoveryCandidateResult{}, err
	}
	cliCandidates, err := layerFileCandidates(manifest, cliLayer, "", allowEmpty)
	if err != nil {
		return discoveryCandidateResult{}, err
	}
	if len(profileLayer.Suites) > 0 || len(cliLayer.Suites) > 0 {
		// Display-path suite selectors can only be resolved after dynamic
		// discovery, so discover every file in either layer's scope and keep
		// both layers unpruned for exact Profile ∩ CLI selection.
		profileCopy := *profileLayer
		return discoveryCandidateResult{
			manifest:              unionDiscoveryManifests(manifest, profileCandidates, cliCandidates),
			effectiveProfileLayer: &profileCopy,
			effectiveCLILayer:     cliLayer,
		}, nil
	}
	intersected := intersectDiscoveryManifests(profileCandidates, cliCandidates)
	if len(intersected.Files) == 0 && len(manifest.Files) > 0 && !allowEmpty {
		if hasFileScope(*profileLayer) && hasFileScope(cliLayer) {
			return discoveryCandidateResult{}, &selection.UsageError{
				Message: fmt.Sprintf("profile %q intersected with CLI selectors matched no tests", profileName),
			}
		}
	}
	effectiveProfile := pruneLayerToCandidates(*profileLayer, intersected)
	effectiveCLI := pruneLayerToCandidates(cliLayer, intersected)
	return discoveryCandidateResult{
		manifest:              intersected,
		effectiveProfileLayer: &effectiveProfile,
		effectiveCLILayer:     effectiveCLI,
	}, nil
}

func hasFileScope(layer selection.Layer) bool {
	return len(layer.Selectors) > 0 || (len(layer.Suites) == 0 && len(layer.SuiteIDs) > 0)
}

func layerFileCandidates(
	manifest discovery.Manifest,
	layer selection.Layer,
	errorPrefix string,
	allowEmpty bool,
) (discovery.Manifest, error) {
	candidateManifest := manifest
	if len(layer.Selectors) > 0 {
		fileSelectors := make([]string, 0, len(layer.Selectors))
		seen := make(map[string]struct{}, len(layer.Selectors))
		for _, selector := range layer.Selectors {
			candidate := selector
			if filename, _, ok := strings.Cut(strings.ReplaceAll(selector, `\`, "/"), "::"); ok {
				candidate = filename
			}
			if _, exists := seen[candidate]; exists {
				continue
			}
			seen[candidate] = struct{}{}
			fileSelectors = append(fileSelectors, candidate)
		}
		selected, err := discovery.Select(manifest, fileSelectors, allowEmpty)
		if err != nil {
			return discovery.Manifest{}, &selection.UsageError{Message: errorPrefix + err.Error()}
		}
		candidateManifest = selected
	}
	if len(layer.Suites) == 0 && len(layer.SuiteIDs) > 0 {
		availableFiles := make(map[string]struct{}, len(candidateManifest.Files))
		for _, file := range candidateManifest.Files {
			availableFiles[file.Path] = struct{}{}
		}
		allowedFiles := make(map[string]struct{}, len(layer.SuiteIDs))
		var missing []string
		for _, rawSuiteID := range layer.SuiteIDs {
			parsed, err := selection.ParseSuiteID(rawSuiteID)
			if err != nil {
				return discovery.Manifest{}, err
			}
			if _, exists := availableFiles[parsed.File]; !exists {
				missing = append(missing, rawSuiteID)
				continue
			}
			allowedFiles[parsed.File] = struct{}{}
		}
		if len(missing) > 0 && !allowEmpty {
			return discovery.Manifest{}, &selection.UsageError{
				Message: errorPrefix + "unknown suite-id selector(s): " + strings.Join(missing, ", "),
			}
		}
		narrowed := discovery.Manifest{
			Scripts:               candidateManifest.Scripts,
			StructuralFingerprint: candidateManifest.StructuralFingerprint,
			ContentFingerprint:    candidateManifest.ContentFingerprint,
			Files:                 make([]model.FilePlan, 0, len(allowedFiles)),
		}
		for _, file := range candidateManifest.Files {
			if _, allowed := allowedFiles[file.Path]; allowed {
				narrowed.Files = append(narrowed.Files, file)
			}
		}
		return narrowed, nil
	}
	return candidateManifest, nil
}

func intersectDiscoveryManifests(first discovery.Manifest, second discovery.Manifest) discovery.Manifest {
	allowed := make(map[string]struct{}, len(second.Files))
	for _, file := range second.Files {
		allowed[file.Path] = struct{}{}
	}
	files := make([]model.FilePlan, 0, min(len(first.Files), len(second.Files)))
	for _, file := range first.Files {
		if _, ok := allowed[file.Path]; ok {
			files = append(files, file)
		}
	}
	return discovery.Manifest{
		Scripts:               first.Scripts,
		StructuralFingerprint: first.StructuralFingerprint,
		ContentFingerprint:    first.ContentFingerprint,
		Files:                 files,
	}
}

func unionDiscoveryManifests(
	source discovery.Manifest,
	first discovery.Manifest,
	second discovery.Manifest,
) discovery.Manifest {
	included := make(map[string]struct{}, len(first.Files)+len(second.Files))
	for _, file := range first.Files {
		included[file.Path] = struct{}{}
	}
	for _, file := range second.Files {
		included[file.Path] = struct{}{}
	}
	files := make([]model.FilePlan, 0, len(included))
	for _, file := range source.Files {
		if _, ok := included[file.Path]; ok {
			files = append(files, file)
		}
	}
	return discovery.Manifest{
		Scripts:               source.Scripts,
		StructuralFingerprint: source.StructuralFingerprint,
		ContentFingerprint:    source.ContentFingerprint,
		Files:                 files,
	}
}

func pruneLayerToCandidates(layer selection.Layer, candidates discovery.Manifest) selection.Layer {
	if len(candidates.Files) == 0 {
		return layer
	}
	pruned := layer
	if len(layer.Selectors) > 0 {
		retained := make([]string, 0, len(layer.Selectors))
		for _, rawSelector := range layer.Selectors {
			fileSelector := rawSelector
			if filename, _, ok := strings.Cut(strings.ReplaceAll(rawSelector, `\`, "/"), "::"); ok {
				fileSelector = filename
			}
			matched, err := discovery.Select(candidates, []string{fileSelector}, true)
			if err == nil && len(matched.Files) > 0 {
				retained = append(retained, rawSelector)
			}
		}
		if len(retained) > 0 {
			pruned.Selectors = retained
		}
	}
	if len(layer.Suites) == 0 && len(layer.SuiteIDs) > 0 {
		available := make(map[string]struct{}, len(candidates.Files))
		for _, file := range candidates.Files {
			available[file.Path] = struct{}{}
		}
		retained := make([]string, 0, len(layer.SuiteIDs))
		for _, rawSuiteID := range layer.SuiteIDs {
			parsed, err := selection.ParseSuiteID(rawSuiteID)
			if err == nil {
				if _, ok := available[parsed.File]; ok {
					retained = append(retained, rawSuiteID)
				}
			}
		}
		if len(retained) > 0 {
			pruned.SuiteIDs = retained
		}
	}
	return pruned
}

func affectedCandidates(
	manifest discovery.Manifest,
	root string,
	paths []string,
) (selection.Result, error) {
	metadata, err := projectmeta.Load(root)
	if err != nil {
		return selection.Result{}, err
	}
	return selection.Apply(manifest, selection.Options{Affected: &selection.AffectedOptions{
		Paths: paths, GlobalInputs: metadata.GlobalInputs, ConservativeAll: metadata.ConservativeAll,
	}})
}

func discoverForeground(
	ctx context.Context,
	root string,
	godot string,
	plan model.TestPlan,
	streams IO,
) (model.DiscoveryManifest, map[string]time.Duration, error) {
	timings := make(map[string]time.Duration)
	workerStarted := time.Now()
	process, err := worker.Start(ctx, worker.ProcessOptions{
		Godot: godot, Project: root, SessionID: "foreground-discovery-" + newID(),
		Generation: plan.Generation, Stdout: streams.Err, Stderr: streams.Err,
	})
	timings["worker_acquisition_startup"] = time.Since(workerStarted)
	if err != nil {
		return model.DiscoveryManifest{}, timings, err
	}
	mergeNanosecondTimings(timings, process.TakeStartupTimings())
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = process.Shutdown(shutdownCtx)
	}()
	discoveryStarted := time.Now()
	manifest, err := process.Discover(ctx, plan)
	timings["engine_discovery"] = time.Since(discoveryStarted)
	return manifest, timings, err
}

func discoverDaemon(
	ctx context.Context,
	sessionID string,
	root string,
	godot string,
	workerIdleTimeout time.Duration,
	plan model.TestPlan,
) (model.DiscoveryManifest, map[string]time.Duration, error) {
	daemonClient, err := compatibleClient(true)
	if err != nil {
		return model.DiscoveryManifest{}, nil, err
	}
	response, err := daemonClient.Call(ctx, "session.discover", service.DiscoverRequest{
		SessionID: sessionID, Project: root, Godot: godot, Plan: plan,
		WorkerIdleNS: workerIdleTimeout.Nanoseconds(),
	}, nil)
	if err != nil {
		return model.DiscoveryManifest{}, nil, err
	}
	var discovered service.DiscoverResponse
	if err := json.Unmarshal(response, &discovered); err != nil {
		return model.DiscoveryManifest{}, nil, fmt.Errorf("decode daemon discovery response: %w", err)
	}
	timings := make(map[string]time.Duration, len(discovered.TimingsNS))
	mergeNanosecondTimings(timings, discovered.TimingsNS)
	return discovered.Manifest, timings, nil
}

func mergeDiscoveryTimings(destination, source map[string]time.Duration) {
	if destination == nil {
		return
	}
	for name, duration := range source {
		destination[name] = duration
	}
}

func mergeNanosecondTimings(destination map[string]time.Duration, source map[string]int64) {
	for name, nanoseconds := range source {
		if nanoseconds >= 0 {
			destination[name] = time.Duration(nanoseconds)
		}
	}
}

func daemonGeneration(
	ctx context.Context,
	sessionID string,
	root string,
	godot string,
	workerIdleTimeout time.Duration,
) (uint64, error) {
	daemonClient, err := compatibleClient(true)
	if err != nil {
		return 0, err
	}
	response, err := daemonClient.Call(ctx, "session.generation", service.GenerationRequest{
		SessionID: sessionID, Project: root, Godot: godot,
		WorkerIdleNS: workerIdleTimeout.Nanoseconds(),
	}, nil)
	if err != nil {
		return 0, err
	}
	var warmed struct {
		Generation uint64 `json:"generation"`
	}
	if err := json.Unmarshal(response, &warmed); err != nil {
		return 0, fmt.Errorf("decode daemon generation: %w", err)
	}
	if warmed.Generation == 0 {
		return 0, errors.New("daemon returned an invalid zero source generation")
	}
	return warmed.Generation, nil
}

func canPreNarrowAffectedDiscovery(profileLayer *selection.Layer, cliLayer selection.Layer) bool {
	return profileLayer == nil &&
		len(cliLayer.Suites) == 0 &&
		len(cliLayer.SuiteIDs) == 0 &&
		cliLayer.Name == "" &&
		len(cliLayer.Tags) == 0 &&
		len(cliLayer.ExcludeTags) == 0 &&
		len(cliLayer.Selectors) <= 1
}

func selectCompletedManifest(
	manifest model.DiscoveryManifest,
	static discovery.Manifest,
	root string,
	options selectionOptions,
) (completedSelection, error) {
	result := completedSelection{}
	var allowedFiles map[string]struct{}
	if options.affectedSet {
		metadata, metadataErr := projectmeta.Load(root)
		if metadataErr != nil {
			return completedSelection{}, metadataErr
		}
		affectedResult, affectedErr := selection.Apply(static, selection.Options{Affected: &selection.AffectedOptions{
			Paths: options.affected, GlobalInputs: metadata.GlobalInputs, ConservativeAll: metadata.ConservativeAll,
		}})
		if affectedErr != nil {
			return completedSelection{}, affectedErr
		}
		result.reasons = affectedResult.Reasons
		result.message = affectedResult.Message
		allowedFiles = make(map[string]struct{}, len(affectedResult.Manifest.Files))
		for _, file := range affectedResult.Manifest.Files {
			allowedFiles[file.Path] = struct{}{}
		}
	}
	selected, err := selection.SelectCompleted(manifest, selection.CompletedOptions{
		Profile:      options.profile,
		ProfileName:  options.profileName,
		Selectors:    options.selectors,
		Suites:       options.suites,
		SuiteIDs:     options.suiteIDs,
		Name:         options.name,
		Tags:         options.tags,
		ExcludeTags:  options.excludeTags,
		TagMatch:     options.tagMatch,
		AllowedFiles: allowedFiles,
		OnlyMode:     options.onlyMode,
		ApplyFocus:   options.applyFocus,
		AllowEmpty:   options.allowEmpty,
	})
	if err != nil {
		return completedSelection{}, err
	}
	result.manifest = selected.Manifest
	result.ids = selected.CaseIDs
	result.hasFocus = selected.HasFocus
	result.policyError = selected.PolicyError
	if options.affectedSet && len(result.ids) == 0 {
		result.message = "no tests were affected"
	}
	return result, nil
}

func godotIdentity(executable string) (string, error) {
	identity, err := projectidentity.ExecutableIdentity(executable)
	if err != nil {
		return "", fmt.Errorf("identify Godot executable: %w", err)
	}
	return identity, nil
}

func godotDescription(ctx context.Context, executable string) (string, string, error) {
	path, err := exec.LookPath(executable)
	if err != nil {
		return "", "", fmt.Errorf("godot executable %q was not found: %w", executable, err)
	}
	path, err = filepath.Abs(path)
	if err != nil {
		return "", "", fmt.Errorf("resolve Godot executable: %w", err)
	}
	if resolved, resolveErr := filepath.EvalSymlinks(path); resolveErr == nil {
		path = resolved
	}
	versionCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	output, err := exec.CommandContext(versionCtx, path, "--version").CombinedOutput()
	if err != nil {
		return "", "", fmt.Errorf("identify Godot executable %q: %w: %s", path, err, strings.TrimSpace(string(output)))
	}
	return filepath.ToSlash(path), strings.TrimSpace(string(output)), nil
}

func validateOnlyMode(value string) error {
	switch value {
	case "auto", "ignore", "require", "forbid":
		return nil
	default:
		return fmt.Errorf("only policy %q must be auto, ignore, require, or forbid", value)
	}
}

type manifestErrors struct {
	errors             []model.DiscoveryError
	generation         uint64
	contentFingerprint string
}

func (e *manifestErrors) writeTo(destination interface{ Write([]byte) (int, error) }) error {
	for _, finding := range e.errors {
		location := "discovery"
		if finding.Location != nil {
			location = fmt.Sprintf("%s:%d:%d", finding.Location.File, finding.Location.Line, finding.Location.Column)
		}
		if _, err := fmt.Fprintf(destination, "%s: %s: %s\n", location, finding.Code, finding.Message); err != nil {
			return err
		}
	}
	_, err := fmt.Fprintf(destination, "%d errors\n", len(e.errors))
	return err
}

func (e *manifestErrors) Error() string {
	parts := make([]string, 0, len(e.errors))
	for _, finding := range e.errors {
		location := "discovery"
		if finding.Location != nil {
			location = fmt.Sprintf("%s:%d:%d", finding.Location.File, finding.Location.Line, finding.Location.Column)
		}
		parts = append(parts, fmt.Sprintf("%s: %s: %s", location, finding.Code, finding.Message))
	}
	return strings.Join(parts, "\n")
}

// warnUnfollowedLinks names every directory link the project walk did not
// follow, so that a green run can never silently omit the suite beneath one.
//
// The report comes from its own metadata-only walk rather than from the static
// manifest: adding a link changes no file content, so a manifest reused on
// content identity would describe the links of an earlier run. A walk that
// cannot be completed is reported and otherwise ignored, because a command that
// is otherwise able to run must not fail over its own diagnostics.
func warnUnfollowedLinks(root string, projectConfig config.Project, streams IO) {
	layout, err := projectlayout.Resolve(root, projectConfig.LinkedRoots)
	if err == nil {
		var links []string
		links, err = layout.UnfollowedLinks(projectConfig.Exclude)
		for _, link := range links {
			_, _ = fmt.Fprintf(
				streams.Err,
				"gdtest: warning: %q is a directory link that was not followed; "+
					"list it in linked_roots in %s to discover the tests beneath it, "+
					"or add it to exclude to silence this warning\n",
				link, config.Filename,
			)
		}
	}
	if err != nil {
		writeDiagnostic(streams.Err, "gdtest: warning:", err)
	}
}
