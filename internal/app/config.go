package app

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/spf13/cobra"
)

type configShowOptions struct {
	project      string
	json         bool
	godot        string
	jobs         int
	jobsSet      bool
	onlyMode     string
	partition    string
	partitionSet bool
}

type configValidateOptions struct {
	project      string
	json         bool
	stdin        bool
	input        string
	inputSet     bool
	patch        string
	patchSet     bool
	patchFile    string
	patchFileSet bool
}

type configApplyOptions struct {
	project      string
	json         bool
	dryRun       bool
	stdin        bool
	patch        string
	patchSet     bool
	patchFile    string
	patchFileSet bool
}

func newConfigCommand(streams IO, exitCode *int) *cobra.Command {
	command := &cobra.Command{
		Use:   "config",
		Short: "Inspect, validate, and atomically patch project configuration",
		Args:  cobra.NoArgs,
		RunE: func(_ *cobra.Command, _ []string) error {
			return errors.New("config requires show, validate, or apply")
		},
	}
	command.AddCommand(
		newConfigShowCommand(streams, exitCode),
		newConfigValidateCommand(streams, exitCode),
		newConfigApplyCommand(streams, exitCode),
	)
	return command
}

func newConfigShowCommand(streams IO, exitCode *int) *cobra.Command {
	options := configShowOptions{}
	command := &cobra.Command{
		Use:   "show",
		Short: "Show effective project and user configuration with value provenance",
		Args:  cobra.NoArgs,
		Run: func(command *cobra.Command, _ []string) {
			options.jobsSet = command.Flags().Changed("jobs")
			options.partitionSet = command.Flags().Changed("partition")
			*exitCode = runConfigShow(options, streams)
		},
	}
	addProjectFlag(command, &options.project)
	command.Flags().BoolVar(&options.json, "json", false, "write versioned JSON effective configuration and provenance")
	command.Flags().StringVar(&options.godot, "godot", "", "Godot executable override to evaluate")
	command.Flags().IntVar(&options.jobs, "jobs", 0, "maximum concurrent jobs override to evaluate (0 uses automatic concurrency)")
	command.Flags().StringVar(&options.onlyMode, "only", "", "focus policy override to evaluate: auto, ignore, require, or forbid")
	command.Flags().StringVar(&options.partition, "partition", "", "partition mode override to evaluate: file, suite, or case")
	return command
}

func newConfigValidateCommand(streams IO, exitCode *int) *cobra.Command {
	options := configValidateOptions{}
	command := &cobra.Command{
		Use:   "validate",
		Short: "Validate project configuration, an unsaved candidate document, or a project patch",
		Args:  cobra.NoArgs,
		Run: func(command *cobra.Command, _ []string) {
			options.inputSet = command.Flags().Changed("input")
			options.patchSet = command.Flags().Changed("patch")
			options.patchFileSet = command.Flags().Changed("patch-file")
			*exitCode = runConfigValidate(options, streams)
		},
	}
	addProjectFlag(command, &options.project)
	command.Flags().BoolVar(&options.json, "json", false, "write versioned JSON validation output")
	command.Flags().BoolVar(&options.stdin, "stdin", false, "read a candidate gdtest.json document from stdin")
	command.Flags().StringVar(&options.input, "input", "", "read a candidate gdtest.json document from a file")
	command.Flags().StringVar(&options.patch, "patch", "", "validate an inline JSON project patch against gdtest.json without writing")
	command.Flags().StringVar(&options.patchFile, "patch-file", "", "validate a JSON project patch file against gdtest.json without writing")
	return command
}

func newConfigApplyCommand(streams IO, exitCode *int) *cobra.Command {
	options := configApplyOptions{}
	command := &cobra.Command{
		Use:   "apply",
		Short: "Preview or atomically apply a project-only patch to gdtest.json",
		Args:  cobra.NoArgs,
		Run: func(command *cobra.Command, _ []string) {
			options.patchSet = command.Flags().Changed("patch")
			options.patchFileSet = command.Flags().Changed("patch-file")
			*exitCode = runConfigApply(options, streams)
		},
	}
	addProjectFlag(command, &options.project)
	command.Flags().BoolVar(&options.json, "json", false, "write versioned JSON patch preview or apply result")
	command.Flags().BoolVar(&options.dryRun, "dry-run", false, "validate and preview the patched gdtest.json without modifying disk")
	command.Flags().BoolVar(&options.stdin, "stdin", false, "read the JSON patch payload from stdin")
	command.Flags().StringVar(&options.patch, "patch", "", "inline JSON patch payload")
	command.Flags().StringVar(&options.patchFile, "patch-file", "", "read the JSON patch payload from a file")
	return command
}

func runConfigShow(options configShowOptions, streams IO) int {
	userRoots := sanitizeUserConfigRoots()
	fail := func(defaultCode string, root string, err error) int {
		projectRoots := sanitizeListRoots(root, options.project)
		diagnostic := configDiagnosticFromError(defaultCode, err, projectRoots, userRoots)
		if !options.json {
			writeDiagnostic(streams.Err, "gdtest:", errors.New(diagnostic.Message))
			return ExitError
		}
		document := model.NewConfigShowErrorDocument([]model.ConfigDiagnostic{diagnostic})
		if writeErr := writeConfigShowJSON(streams, document); writeErr != nil {
			writeDiagnostic(streams.Err, "gdtest:", writeErr)
		}
		return ExitError
	}

	overrides := config.InvocationOverrides{
		Godot:        options.godot,
		Jobs:         options.jobs,
		JobsSet:      options.jobsSet,
		OnlyMode:     options.onlyMode,
		Partition:    options.partition,
		PartitionSet: options.partitionSet,
	}
	if err := config.ValidateInvocationOverrides(overrides); err != nil {
		return fail("config.invalid", "", err)
	}
	root, err := projectRoot(options.project)
	if err != nil {
		return fail("config.invalid", "", err)
	}
	userSnapshot, err := config.LoadUserSnapshot()
	if err != nil {
		return fail("config.invalid", root, err)
	}
	inspection, err := config.InspectProject(root, userSnapshot, overrides)
	if err != nil {
		return fail("config.invalid", root, err)
	}

	if !options.json {
		if err := writeConfigShowPlain(streams.Out, inspection); err != nil {
			writeDiagnostic(streams.Err, "gdtest:", err)
			return ExitError
		}
		return ExitOK
	}

	effective := config.ToModelEffectiveProject(inspection.Effective)
	userSection := config.ToModelUserSection(inspection.User)
	schema := config.SchemaMetadata()
	document := model.ConfigShowDocument{
		SchemaVersion: model.ConfigSchemaVersion,
		Status:        model.ConfigStatusOK,
		ProjectFile: &model.ConfigFileState{
			Exists:   inspection.File.Exists,
			Revision: inspection.File.Revision,
		},
		ConfigFingerprint: inspection.ConfigFingerprint,
		Effective:         &effective,
		Sources:           inspection.Sources,
		ProjectOverrides:  model.RawOverridesPointer(inspection.RawOverrides),
		User:              &userSection,
		Profiles:          inspection.Profiles,
		Schema:            &schema,
	}
	if err := writeConfigShowJSON(streams, document); err != nil {
		var encodeErr *configEncodeError
		if errors.As(err, &encodeErr) {
			fallback := model.NewConfigShowErrorDocument([]model.ConfigDiagnostic{{
				Code:    "config.output_too_large",
				Message: sanitizeConfigMessage(encodeErr.Error(), sanitizeListRoots(root, options.project), userRoots),
			}})
			if fallbackErr := writeConfigShowJSON(streams, fallback); fallbackErr != nil {
				writeDiagnostic(streams.Err, "gdtest:", fallbackErr)
			}
			return ExitError
		}
		writeDiagnostic(streams.Err, "gdtest:", err)
		return ExitError
	}
	return ExitOK
}

func runConfigValidate(options configValidateOptions, streams IO) int {
	hasInput := options.inputSet || options.input != ""
	hasPatch := options.patchSet || options.patch != ""
	hasPatchFile := options.patchFileSet || options.patchFile != ""

	sourceCount := 0
	if options.stdin {
		sourceCount++
	}
	if hasInput {
		sourceCount++
	}
	if hasPatch {
		sourceCount++
	}
	if hasPatchFile {
		sourceCount++
	}

	mode := model.ConfigValidateModeProject
	if sourceCount == 1 {
		switch {
		case options.stdin || hasInput:
			mode = model.ConfigValidateModeCandidate
		case hasPatch || hasPatchFile:
			mode = model.ConfigValidateModePatch
		}
	}

	userRoots := sanitizeUserConfigRoots()
	fail := func(defaultCode string, root string, fileState *model.ConfigFileState, err error) int {
		projectRoots := sanitizeListRoots(root, options.project)
		diagnostic := configDiagnosticFromError(defaultCode, err, projectRoots, userRoots)
		if !options.json {
			writeDiagnostic(streams.Err, "gdtest:", errors.New(diagnostic.Message))
			return ExitError
		}
		document := model.NewConfigValidateErrorDocument(mode, fileState, []model.ConfigDiagnostic{diagnostic})
		if writeErr := writeConfigValidateJSON(streams, document); writeErr != nil {
			writeDiagnostic(streams.Err, "gdtest:", writeErr)
		}
		return ExitError
	}

	if sourceCount > 1 {
		return fail("config.usage", "", nil, errors.New("validate accepts at most one input source: --stdin, --input, --patch, or --patch-file"))
	}

	root, err := projectRoot(options.project)
	if err != nil {
		return fail("config.invalid", "", nil, err)
	}
	userSnapshot, err := config.LoadUserSnapshot()
	if err != nil {
		return fail("config.invalid", root, nil, err)
	}

	var (
		fileState         *model.ConfigFileState
		candidateRevision string
		inspection        config.Inspection
		projectJSON       string
	)
	if snapshot, readErr := config.ReadProjectFile(root); readErr == nil {
		fileState = &model.ConfigFileState{Exists: snapshot.Exists, Revision: snapshot.Revision}
	}

	switch mode {
	case model.ConfigValidateModeProject:
		inspection, err = config.InspectProject(root, userSnapshot, config.InvocationOverrides{})
		if err != nil {
			return fail("config.invalid", root, fileState, err)
		}
		fileState = &model.ConfigFileState{Exists: inspection.File.Exists, Revision: inspection.File.Revision}
		candidateRevision = inspection.File.Revision

	case model.ConfigValidateModeCandidate:
		var candidateBytes []byte
		if options.stdin {
			candidateBytes, err = readBoundedConfigInput(streams.In, "stdin")
		} else if hasInput {
			candidateBytes, err = readBoundedConfigFile(options.input)
		}
		if err != nil {
			return fail("config.read_failed", root, fileState, err)
		}
		inspection, err = config.InspectCandidate(candidateBytes, userSnapshot, config.InvocationOverrides{})
		if err != nil {
			return fail("config.invalid", root, fileState, err)
		}
		candidateRevision = inspection.File.Revision

	case model.ConfigValidateModePatch:
		var patchBytes []byte
		if hasPatch {
			patchBytes = []byte(options.patch)
		} else if hasPatchFile {
			patchBytes, err = readBoundedConfigFile(options.patchFile)
			if err != nil {
				return fail("config.read_failed", root, fileState, err)
			}
		}
		patch, decodeErr := config.DecodePatchBytes(patchBytes)
		if decodeErr != nil {
			return fail("config.invalid", root, fileState, decodeErr)
		}
		plan, planErr := config.PlanPatch(root, userSnapshot, patch, false)
		if planErr != nil {
			return fail("config.invalid", root, fileState, planErr)
		}
		fileState = &model.ConfigFileState{Exists: plan.PreviousExists, Revision: plan.PreviousRevision}
		candidateRevision = plan.NextRevision
		inspection = plan.Inspection
		projectJSON = string(plan.CandidateBytes)
	}

	if !options.json {
		if _, writeErr := fmt.Fprintf(streams.Out, "valid (%s, revision=%s)\n", mode, candidateRevision); writeErr != nil {
			writeDiagnostic(streams.Err, "gdtest:", writeErr)
			return ExitError
		}
		return ExitOK
	}

	effective := config.ToModelEffectiveProject(inspection.Effective)
	document := model.ConfigValidateDocument{
		SchemaVersion:     model.ConfigSchemaVersion,
		Status:            model.ConfigStatusOK,
		Valid:             true,
		Mode:              mode,
		ProjectFile:       fileState,
		CandidateRevision: candidateRevision,
		ConfigFingerprint: inspection.ConfigFingerprint,
		Effective:         &effective,
		Sources:           inspection.Sources,
		ProjectOverrides:  model.RawOverridesPointer(inspection.RawOverrides),
		Profiles:          inspection.Profiles,
		ProjectJSON:       projectJSON,
	}
	if err := writeConfigValidateJSON(streams, document); err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		return ExitError
	}
	return ExitOK
}

func runConfigApply(options configApplyOptions, streams IO) int {
	userRoots := sanitizeUserConfigRoots()
	fail := func(defaultCode string, root string, fileState *model.ConfigFileState, err error) int {
		projectRoots := sanitizeListRoots(root, options.project)
		diagnostic := configDiagnosticFromError(defaultCode, err, projectRoots, userRoots)
		if !options.json {
			writeDiagnostic(streams.Err, "gdtest:", errors.New(diagnostic.Message))
			return ExitError
		}
		document := model.NewConfigApplyErrorDocument(options.dryRun, fileState, []model.ConfigDiagnostic{diagnostic})
		if writeErr := writeConfigApplyJSON(streams, document); writeErr != nil {
			writeDiagnostic(streams.Err, "gdtest:", writeErr)
		}
		return ExitError
	}

	hasPatch := options.patchSet || options.patch != ""
	hasPatchFile := options.patchFileSet || options.patchFile != ""

	sourceCount := 0
	if options.stdin {
		sourceCount++
	}
	if hasPatch {
		sourceCount++
	}
	if hasPatchFile {
		sourceCount++
	}
	if sourceCount == 0 {
		return fail("config.usage", "", nil, errors.New("apply requires one patch source: --stdin, --patch, or --patch-file"))
	}
	if sourceCount > 1 {
		return fail("config.usage", "", nil, errors.New("apply accepts only one patch source: --stdin, --patch, or --patch-file"))
	}

	root, err := projectRoot(options.project)
	if err != nil {
		return fail("config.invalid", "", nil, err)
	}

	var currentFileState *model.ConfigFileState
	if snapshot, readErr := config.ReadProjectFile(root); readErr == nil {
		currentFileState = &model.ConfigFileState{Exists: snapshot.Exists, Revision: snapshot.Revision}
	}

	userSnapshot, err := config.LoadUserSnapshot()
	if err != nil {
		return fail("config.invalid", root, currentFileState, err)
	}

	var patchBytes []byte
	switch {
	case options.stdin:
		patchBytes, err = readBoundedConfigInput(streams.In, "stdin")
	case hasPatch:
		patchBytes = []byte(options.patch)
	case hasPatchFile:
		patchBytes, err = readBoundedConfigFile(options.patchFile)
	}
	if err != nil {
		return fail("config.read_failed", root, currentFileState, err)
	}

	patch, err := config.DecodePatchBytes(patchBytes)
	if err != nil {
		return fail("config.invalid", root, currentFileState, err)
	}

	var (
		plan      config.PatchPlan
		applied   bool
		fileState model.ConfigFileState
	)
	if options.dryRun {
		plan, err = config.PlanPatch(root, userSnapshot, patch, false)
		if err != nil {
			return fail("config.invalid", root, currentFileState, err)
		}
		applied = false
		fileState = model.ConfigFileState{Exists: plan.PreviousExists, Revision: plan.PreviousRevision}
	} else {
		result, applyErr := config.ApplyPatch(root, userSnapshot, patch)
		if applyErr != nil {
			// Refresh current on-disk state so revision-mismatch diagnostics report the latest revision.
			if refreshed, readErr := config.ReadProjectFile(root); readErr == nil {
				currentFileState = &model.ConfigFileState{Exists: refreshed.Exists, Revision: refreshed.Revision}
			}
			return fail("config.invalid", root, currentFileState, applyErr)
		}
		plan = result.Plan
		applied = result.Applied
		fileState = model.ConfigFileState{Exists: plan.NextExists, Revision: plan.NextRevision}
	}

	if !options.json {
		verb := "applied"
		if options.dryRun {
			verb = "dry-run"
		}
		if _, writeErr := fmt.Fprintf(
			streams.Out,
			"%s: changed=%t previous=%s next=%s\n",
			verb, plan.Changed, plan.PreviousRevision, plan.NextRevision,
		); writeErr != nil {
			writeDiagnostic(streams.Err, "gdtest:", writeErr)
			return ExitError
		}
		return ExitOK
	}

	effective := config.ToModelEffectiveProject(plan.Inspection.Effective)
	document := model.ConfigApplyDocument{
		SchemaVersion:     model.ConfigSchemaVersion,
		Status:            model.ConfigStatusOK,
		DryRun:            options.dryRun,
		Applied:           applied,
		Changed:           plan.Changed,
		ProjectFile:       &fileState,
		PreviousRevision:  plan.PreviousRevision,
		NextRevision:      plan.NextRevision,
		ConfigFingerprint: plan.Inspection.ConfigFingerprint,
		Effective:         &effective,
		Sources:           plan.Inspection.Sources,
		ProjectOverrides:  model.RawOverridesPointer(plan.Inspection.RawOverrides),
		Profiles:          plan.Inspection.Profiles,
		ProjectJSON:       string(plan.CandidateBytes),
	}
	if err := writeConfigApplyJSON(streams, document); err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		return ExitError
	}
	return ExitOK
}

func writeConfigShowPlain(writer io.Writer, inspection config.Inspection) error {
	effective := config.ToModelEffectiveProject(inspection.Effective)
	if _, err := fmt.Fprintf(
		writer, "project_file: exists=%t revision=%s\n",
		inspection.File.Exists, inspection.File.Revision,
	); err != nil {
		return err
	}
	projectValues := map[string]any{
		"tests":               effective.Tests,
		"benchmarks":          effective.Benchmarks,
		"exclude":             effective.Exclude,
		"linked_roots":        effective.LinkedRoots,
		"godot":               effective.Godot,
		"jobs":                effective.Jobs,
		"warm_workers":        effective.WarmWorkers,
		"worker_idle_timeout": effective.WorkerIdleTimeout,
		"worker_max_runs":     effective.WorkerMaxRuns,
		"case_timeout":        effective.CaseTimeout,
		"only_mode":           effective.OnlyMode,
		"partition":           effective.Partition,
		"leak_check.policy":   effective.LeakCheck.Policy,
		"leak_check.ignore":   effective.LeakCheck.Ignore,
		"test_doubles":        effective.TestDoubles,
		"profiles":            inspection.Effective.ProfileNames(),
	}
	orderedProject := []string{
		"tests", "benchmarks", "exclude", "linked_roots", "godot", "jobs",
		"warm_workers", "worker_idle_timeout", "worker_max_runs", "case_timeout",
		"only_mode", "partition", "leak_check.policy", "leak_check.ignore",
		"test_doubles", "profiles",
	}
	for _, key := range orderedProject {
		encoded, err := json.Marshal(projectValues[key])
		if err != nil {
			return err
		}
		if _, err := fmt.Fprintf(writer, "%s = %s (%s)\n", key, string(encoded), inspection.Sources[key]); err != nil {
			return err
		}
	}

	userSection := config.ToModelUserSection(inspection.User)
	if _, err := fmt.Fprintf(writer, "user_config (read-only): exists=%t\n", userSection.Exists); err != nil {
		return err
	}
	userValues := map[string]any{
		"max_workers":            userSection.Effective.MaxWorkers,
		"memory_budget_mb":       userSection.Effective.MemoryBudgetMB,
		"worker_max_age":         userSection.Effective.WorkerMaxAge,
		"log_level":              userSection.Effective.LogLevel,
		"godot":                  userSection.Effective.Godot,
		"cache_max_age":          userSection.Effective.CacheMaxAge,
		"cache_manifest_max_age": userSection.Effective.CacheManifestMaxAge,
		"cache_max_bytes":        userSection.Effective.CacheMaxBytes,
	}
	for _, key := range config.CanonicalUserKeys {
		encoded, err := json.Marshal(userValues[key])
		if err != nil {
			return err
		}
		if _, err := fmt.Fprintf(writer, "user.%s = %s (%s)\n", key, string(encoded), userSection.Sources[key]); err != nil {
			return err
		}
	}
	return nil
}

type configEncodeError struct{ err error }

func (e *configEncodeError) Error() string { return e.err.Error() }
func (e *configEncodeError) Unwrap() error { return e.err }

func writeConfigShowJSON(streams IO, document model.ConfigShowDocument) error {
	encoded, err := model.EncodeConfigShow(document)
	if err != nil {
		return &configEncodeError{err: err}
	}
	_, err = streams.Out.Write(encoded)
	return err
}

func writeConfigValidateJSON(streams IO, document model.ConfigValidateDocument) error {
	encoded, err := model.EncodeConfigValidate(document)
	if err != nil {
		return &configEncodeError{err: err}
	}
	_, err = streams.Out.Write(encoded)
	return err
}

func writeConfigApplyJSON(streams IO, document model.ConfigApplyDocument) error {
	encoded, err := model.EncodeConfigApply(document)
	if err != nil {
		return &configEncodeError{err: err}
	}
	_, err = streams.Out.Write(encoded)
	return err
}

func readBoundedConfigInput(reader io.Reader, sourceLabel string) ([]byte, error) {
	if reader == nil {
		return nil, &config.IOError{Op: "read", Target: sourceLabel, Err: errors.New("input stream is unavailable")}
	}
	data, err := io.ReadAll(io.LimitReader(reader, model.ConfigMaxInputBytes+1))
	if err != nil {
		return nil, &config.IOError{Op: "read", Target: sourceLabel, Err: unwrapPathError(err)}
	}
	if len(data) > model.ConfigMaxInputBytes {
		return nil, &config.IOError{
			Op:     "read",
			Target: sourceLabel,
			Err:    fmt.Errorf("input exceeds maximum %d bytes", model.ConfigMaxInputBytes),
		}
	}
	return data, nil
}

func readBoundedConfigFile(filename string) ([]byte, error) {
	if filename == "" {
		return nil, &config.IOError{Op: "read", Target: "file", Err: errors.New("path must not be empty")}
	}
	target := filepath.Base(filename)
	file, err := os.Open(filename)
	if err != nil {
		return nil, &config.IOError{Op: "read", Target: target, Err: unwrapPathError(err)}
	}
	defer func() { _ = file.Close() }()

	info, err := file.Stat()
	if err != nil {
		return nil, &config.IOError{Op: "read", Target: target, Err: unwrapPathError(err)}
	}
	if info.IsDir() {
		return nil, &config.IOError{Op: "read", Target: target, Err: errors.New("path is a directory")}
	}
	return readBoundedConfigInput(file, target)
}

func unwrapPathError(err error) error {
	var pathError *fs.PathError
	if errors.As(err, &pathError) && pathError.Err != nil {
		return pathError.Err
	}
	return err
}

func sanitizeUserConfigRoots() []string {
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
		if resolved, err := filepath.EvalSymlinks(clean); err == nil {
			resolved = filepath.Clean(resolved)
			if resolved != string(filepath.Separator) {
				candidates[resolved] = struct{}{}
				candidates[filepath.ToSlash(resolved)] = struct{}{}
			}
		}
	}
	if userPath, err := config.UserPath(); err == nil {
		add(filepath.Dir(userPath))
	}
	if userDir, err := os.UserConfigDir(); err == nil {
		add(userDir)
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

func sanitizeConfigMessage(message string, projectRoots []string, userRoots []string) string {
	sanitized := message
	for _, root := range userRoots {
		sanitized = strings.ReplaceAll(sanitized, root+"/", "")
		sanitized = strings.ReplaceAll(sanitized, root+`\`, "")
		sanitized = strings.ReplaceAll(sanitized, root, "<user-config>")
	}
	return sanitizeListMessage(sanitized, projectRoots)
}

func configDiagnosticFromError(
	defaultCode string,
	err error,
	projectRoots []string,
	userRoots []string,
) model.ConfigDiagnostic {
	code := defaultCode
	field := ""

	var mismatchErr *config.RevisionMismatchError
	var unsafeErr *config.UnsafeTargetError
	var ioErr *config.IOError
	var fieldErr *config.FieldError

	switch {
	case errors.As(err, &mismatchErr):
		code = "config.revision_mismatch"
		field = "expected_revision"
	case errors.As(err, &unsafeErr):
		code = "config.unsafe_target"
	case errors.As(err, &ioErr):
		if ioErr.Op == "write" {
			code = "config.write_failed"
		} else {
			code = "config.read_failed"
		}
	case errors.As(err, &fieldErr):
		code = "config.invalid"
		field = fieldErr.Field
	}
	if code == "" {
		code = "config.invalid"
	}
	return model.ConfigDiagnostic{
		Code:    code,
		Field:   field,
		Message: sanitizeConfigMessage(err.Error(), projectRoots, userRoots),
	}
}
