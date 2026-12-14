// Package app implements the gdtest command surface and exit policy.
package app

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	gdtest "github.com/cafecito-games/gdtest"
	benchmarking "github.com/cafecito-games/gdtest/internal/benchmark"
	"github.com/cafecito-games/gdtest/internal/cache"
	"github.com/cafecito-games/gdtest/internal/client"
	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/daemon"
	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/executor"
	"github.com/cafecito-games/gdtest/internal/index"
	"github.com/cafecito-games/gdtest/internal/migrate"
	"github.com/cafecito-games/gdtest/internal/model"
	projectidentity "github.com/cafecito-games/gdtest/internal/project"
	"github.com/cafecito-games/gdtest/internal/protocol"
	"github.com/cafecito-games/gdtest/internal/reporter"
	"github.com/cafecito-games/gdtest/internal/results"
	"github.com/cafecito-games/gdtest/internal/scheduler"
	"github.com/cafecito-games/gdtest/internal/selection"
	"github.com/cafecito-games/gdtest/internal/service"
	"github.com/cafecito-games/gdtest/internal/version"
	sourcewatch "github.com/cafecito-games/gdtest/internal/watch"
	"github.com/cafecito-games/gdtest/internal/worker"
	"github.com/spf13/cobra"
)

// Exit codes are stable CLI behavior.
const (
	ExitOK       = 0
	ExitFailures = 1
	ExitError    = 2
	ExitCanceled = 130
)

// IO holds command streams for tests and embedding.
type IO struct {
	In  io.Reader
	Out io.Writer
	Err io.Writer
}

// Run executes one command and returns its process exit code.
func Run(ctx context.Context, arguments []string, streams IO) int {
	if streams.In == nil {
		streams.In = strings.NewReader("")
	}
	if streams.Out == nil {
		streams.Out = io.Discard
	}
	if streams.Err == nil {
		streams.Err = io.Discard
	}
	if len(arguments) == 0 {
		usage(streams.Err)
		return ExitError
	}
	exitCode := ExitOK
	root := newRootCommand(streams, &exitCode)
	if len(arguments) > 0 && arguments[0] == "-version" {
		arguments = append([]string{"--version"}, arguments[1:]...)
	}
	root.SetArgs(arguments)
	root.SetIn(streams.In)
	root.SetOut(streams.Out)
	root.SetErr(streams.Err)
	err := root.ExecuteContext(ctx)
	if err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		return ExitError
	}
	return exitCode
}

type runOptions struct {
	project        string
	godot          string
	json           bool
	reportFormat   string
	reportFile     string
	allowEmpty     bool
	noDaemon       bool
	controlStdin   bool
	controlManaged bool
	requestID      string
	watchCycle     int
	profile        string
	profileSet     bool
	name           string
	suites         []string
	suiteIDs       []string
	tags           []string
	excludeTags    []string
	tagMatch       string
	onlyMode       string
	affected       []string
	affectedSet    bool
	verbose        bool
	isolation      string
	jobs           int
	jobsSet        bool
	partition      string
	partitionSet   bool
	staleRetry     int
	failOnSkip     bool
	failOnTodo     bool
	failOnVoid     bool
	selectors      []string
}

type benchmarkOptions struct {
	project        string
	godot          string
	json           bool
	allowEmpty     bool
	noDaemon       bool
	controlStdin   bool
	controlManaged bool
	requestID      string
	isolation      string
	jobs           int
	jobsSet        bool
	warmup         int
	samples        int
	iterations     int
	compare        string
	writeBaseline  string
	staleRetry     int
	selectors      []string
}

type listOptions struct {
	project        string
	godot          string
	json           bool
	allowEmpty     bool
	noDaemon       bool
	controlStdin   bool
	controlManaged bool
	requestID      string
	profile        string
	profileSet     bool
	name           string
	suites         []string
	suiteIDs       []string
	tags           []string
	excludeTags    []string
	tagMatch       string
	onlyMode       string
	onlyModeSet    bool
	affected       []string
	affectedSet    bool
	staleRetry     int
	selectors      []string
}

type migrateOptions struct {
	project string
	check   bool
	write   bool
	paths   []string
}

func newRootCommand(streams IO, exitCode *int) *cobra.Command {
	var showVersion bool
	root := &cobra.Command{
		Use:           "gdtest",
		Short:         "Run isolated GDScript tests",
		SilenceErrors: true,
		SilenceUsage:  true,
		Args:          cobra.NoArgs,
		RunE: func(_ *cobra.Command, _ []string) error {
			if showVersion {
				_, err := fmt.Fprintln(streams.Out, versionString())
				return err
			}
			return errors.New("a command is required; run gdtest --help for usage")
		},
	}
	root.CompletionOptions.DisableDefaultCmd = true
	root.Flags().BoolVar(&showVersion, "version", false, "print version information")
	root.AddCommand(
		newInitCommand(streams),
		newBenchCommand(streams, exitCode),
		newRunCommand(streams, exitCode),
		newListCommand(streams, exitCode),
		newProfilesCommand(streams, exitCode),
		newConfigCommand(streams, exitCode),
		newWatchCommand(streams, exitCode),
		newWarmCommand(streams),
		newDoctorCommand(streams),
		newVersionCommand(streams),
		newMigrateCommand(streams),
		newGenerateCommand(streams, exitCode),
		newDaemonCommand(streams),
		newCacheCommand(streams),
	)
	return root
}

func newInitCommand(streams IO) *cobra.Command {
	var project string
	command := &cobra.Command{
		Use:   "init",
		Short: "Install the gdtest runtime into a Godot project",
		Args:  cobra.NoArgs,
		RunE: func(_ *cobra.Command, _ []string) error {
			return initialize(project, streams)
		},
	}
	addProjectFlag(command, &project)
	return command
}

func newRunCommand(streams IO, exitCode *int) *cobra.Command {
	options := runOptions{}
	command := &cobra.Command{
		Use:   "run [selectors...]",
		Short: "Run selected tests",
		Args:  cobra.ArbitraryArgs,
		Run: func(command *cobra.Command, selectors []string) {
			options.selectors = selectors
			options.profileSet = command.Flags().Changed("profile")
			options.affectedSet = command.Flags().Changed("affected")
			options.jobsSet = command.Flags().Changed("jobs")
			options.partitionSet = command.Flags().Changed("partition")
			*exitCode = runTests(command.Context(), options, streams)
		},
	}
	addRunFlags(command, &options)
	return command
}

func newBenchCommand(streams IO, exitCode *int) *cobra.Command {
	options := benchmarkOptions{warmup: 3, samples: 30, iterations: 1, isolation: "reuse"}
	command := &cobra.Command{
		Use:   "bench [selectors...]",
		Short: "Run selected benchmarks",
		Args:  cobra.ArbitraryArgs,
		Run: func(command *cobra.Command, selectors []string) {
			options.selectors = selectors
			options.jobsSet = command.Flags().Changed("jobs")
			*exitCode = runBenchmarks(command.Context(), options, streams)
		},
	}
	addProjectFlag(command, &options.project)
	command.Flags().StringVar(&options.godot, "godot", "", "Godot executable (overrides project and user configuration)")
	command.Flags().BoolVar(&options.json, "json", false, "write JSON Lines benchmark events and results")
	command.Flags().BoolVar(&options.allowEmpty, "allow-empty", false, "allow selectors that match no benchmarks")
	command.Flags().BoolVar(&options.noDaemon, "no-daemon", false, "run orchestration in the foreground")
	command.Flags().BoolVar(&options.controlStdin, "control-stdin", false, "cancel this request on stdin EOF or a JSON {\"type\":\"cancel\"} command")
	command.Flags().StringVar(&options.requestID, "request-id", "", "correlation ID attached to stream records and matched by --control-stdin")
	command.Flags().StringVar(&options.isolation, "isolation", "reuse", "worker isolation: reuse, recycle, fresh, or exclusive")
	command.Flags().IntVar(&options.jobs, "jobs", 0, "maximum concurrent benchmark files (0 uses automatic concurrency)")
	command.Flags().IntVar(&options.warmup, "warmup", 3, "discarded warmup samples per benchmark")
	command.Flags().IntVar(&options.samples, "samples", 30, "measured samples per benchmark")
	command.Flags().IntVar(&options.iterations, "iterations", 1, "method invocations normalized into each sample")
	command.Flags().StringVar(&options.compare, "compare", "", "compare informationally with a benchmark baseline JSON file")
	command.Flags().StringVar(&options.writeBaseline, "write-baseline", "", "atomically write canonical benchmark baseline JSON")
	return command
}

func newWatchCommand(streams IO, exitCode *int) *cobra.Command {
	options := runOptions{}
	command := &cobra.Command{
		Use:   "watch [selectors...]",
		Short: "Run tests when project sources change",
		Args:  cobra.ArbitraryArgs,
		Run: func(command *cobra.Command, selectors []string) {
			options.selectors = selectors
			options.profileSet = command.Flags().Changed("profile")
			options.affectedSet = command.Flags().Changed("affected")
			options.jobsSet = command.Flags().Changed("jobs")
			options.partitionSet = command.Flags().Changed("partition")
			*exitCode = watchTests(command.Context(), options, streams)
		},
	}
	addRunFlags(command, &options)
	return command
}

func newListCommand(streams IO, exitCode *int) *cobra.Command {
	options := listOptions{}
	command := &cobra.Command{
		Use:   "list [selectors...]",
		Short: "List discovered tests",
		Args:  cobra.ArbitraryArgs,
		Run: func(command *cobra.Command, selectors []string) {
			options.selectors = selectors
			options.profileSet = command.Flags().Changed("profile")
			options.onlyModeSet = command.Flags().Changed("only")
			options.affectedSet = command.Flags().Changed("affected")
			*exitCode = listTests(command.Context(), options, streams)
		},
	}
	addProjectFlag(command, &options.project)
	command.Flags().StringVar(&options.godot, "godot", "", "Godot executable (overrides project and user configuration)")
	command.Flags().BoolVar(&options.json, "json", false, "write versioned JSON test discovery output")
	command.Flags().BoolVar(&options.allowEmpty, "allow-empty", false, "allow selectors that match no tests")
	command.Flags().BoolVar(&options.noDaemon, "no-daemon", false, "run discovery in the foreground")
	command.Flags().BoolVar(&options.controlStdin, "control-stdin", false, "cancel this request on stdin EOF or a JSON {\"type\":\"cancel\"} command")
	command.Flags().StringVar(&options.requestID, "request-id", "", "correlation ID matched by --control-stdin")
	command.Flags().StringVar(&options.profile, "profile", "", "select tests using a named profile from gdtest.json")
	command.Flags().StringVar(&options.name, "name", "", "select tests whose name contains this text")
	command.Flags().StringArrayVar(&options.suites, "suite", nil, "select root or nested suite by exact display path (repeatable; segments separated by ::)")
	command.Flags().StringArrayVar(&options.suiteIDs, "suite-id", nil, "select root or nested suite by unambiguous machine identity from list (repeatable)")
	command.Flags().StringArrayVar(&options.tags, "tag", nil, "select tests carrying this effective tag (repeatable)")
	command.Flags().StringArrayVar(&options.excludeTags, "exclude-tag", nil, "exclude tests carrying this effective tag (repeatable; exclusion wins)")
	command.Flags().StringVar(&options.tagMatch, "tag-match", string(selection.TagMatchAny), "tag inclusion match mode: any or all")
	command.Flags().StringVar(&options.onlyMode, "only", "", "focus policy: auto, ignore, require, or forbid")
	command.Flags().StringSliceVar(&options.affected, "affected", nil, "select tests affected by project-relative changed paths")
	return command
}

func newDoctorCommand(streams IO) *cobra.Command {
	var project string
	var godot string
	command := &cobra.Command{
		Use:   "doctor",
		Short: "Verify the local gdtest installation",
		Args:  cobra.NoArgs,
		RunE: func(command *cobra.Command, _ []string) error {
			return doctor(command.Context(), project, godot, streams)
		},
	}
	addProjectFlag(command, &project)
	command.Flags().StringVar(&godot, "godot", "", "Godot executable (overrides project and user configuration)")
	return command
}

func newWarmCommand(streams IO) *cobra.Command {
	var project string
	var godot string
	command := &cobra.Command{
		Use:   "warm",
		Short: "Start and warm the project worker",
		Args:  cobra.NoArgs,
		RunE: func(command *cobra.Command, _ []string) error {
			return warm(command.Context(), project, godot, streams)
		},
	}
	addProjectFlag(command, &project)
	command.Flags().StringVar(&godot, "godot", "", "Godot executable (overrides project and user configuration)")
	return command
}

func newVersionCommand(streams IO) *cobra.Command {
	return &cobra.Command{
		Use:   "version",
		Short: "Print version information",
		Args:  cobra.NoArgs,
		RunE: func(_ *cobra.Command, _ []string) error {
			_, err := fmt.Fprintln(streams.Out, versionString())
			return err
		},
	}
}

func newMigrateCommand(streams IO) *cobra.Command {
	command := &cobra.Command{
		Use:   "migrate",
		Short: "Migrate tests from another framework",
		Args:  cobra.NoArgs,
		RunE: func(_ *cobra.Command, _ []string) error {
			return errors.New("migrate requires the source framework name: gdtest migrate vest")
		},
	}
	options := migrateOptions{}
	vest := &cobra.Command{
		Use:   "vest [paths...]",
		Short: "Migrate supported Vest APIs",
		Args:  cobra.ArbitraryArgs,
		RunE: func(command *cobra.Command, paths []string) error {
			options.paths = paths
			return migrateVest(command.Context(), options, streams)
		},
	}
	addProjectFlag(vest, &options.project)
	vest.Flags().BoolVar(&options.check, "check", false, "report safe rewrites without changing files")
	vest.Flags().BoolVar(&options.write, "write", false, "apply safe rewrites atomically")
	vest.MarkFlagsMutuallyExclusive("check", "write")
	command.AddCommand(vest)
	return command
}

func addProjectFlag(command *cobra.Command, project *string) {
	command.Flags().StringVar(project, "project", "", "Godot project root")
}

func addRunFlags(command *cobra.Command, options *runOptions) {
	addProjectFlag(command, &options.project)
	command.Flags().StringVar(&options.godot, "godot", "", "Godot executable (overrides project and user configuration)")
	command.Flags().BoolVar(&options.json, "json", false, "shorthand for --report-format jsonl")
	command.Flags().StringVar(&options.reportFormat, "report-format", "", "report format: terminal, jsonl, or junit")
	command.Flags().StringVar(
		&options.reportFile, "report-file", "",
		"atomically write the formatted report to this file while keeping terminal output on stdout",
	)
	command.MarkFlagsMutuallyExclusive("json", "report-format")
	command.Flags().BoolVar(&options.allowEmpty, "allow-empty", false, "allow selectors that match no tests")
	command.Flags().BoolVar(&options.noDaemon, "no-daemon", false, "run orchestration in the foreground")
	command.Flags().BoolVar(&options.controlStdin, "control-stdin", false, "cancel this request on stdin EOF or a JSON {\"type\":\"cancel\"} command")
	command.Flags().StringVar(&options.requestID, "request-id", "", "correlation ID attached to stream records and matched by --control-stdin")
	command.Flags().StringVar(&options.profile, "profile", "", "select tests using a named profile from gdtest.json")
	command.Flags().StringVar(&options.name, "name", "", "select tests whose name contains this text")
	command.Flags().StringArrayVar(&options.suites, "suite", nil, "select root or nested suite by exact display path (repeatable; segments separated by ::)")
	command.Flags().StringArrayVar(&options.suiteIDs, "suite-id", nil, "select root or nested suite by unambiguous machine identity from list (repeatable)")
	command.Flags().StringArrayVar(&options.tags, "tag", nil, "select tests carrying this effective tag (repeatable)")
	command.Flags().StringArrayVar(&options.excludeTags, "exclude-tag", nil, "exclude tests carrying this effective tag (repeatable; exclusion wins)")
	command.Flags().StringVar(&options.tagMatch, "tag-match", string(selection.TagMatchAny), "tag inclusion match mode: any or all")
	command.Flags().StringVar(&options.onlyMode, "only", "", "focus policy: auto, ignore, require, or forbid")
	command.Flags().StringSliceVar(&options.affected, "affected", nil, "select tests affected by project-relative changed paths")
	command.Flags().BoolVarP(&options.verbose, "verbose", "v", false, "explain affected-test selection")
	command.Flags().StringVar(
		&options.isolation, "isolation", "reuse",
		"worker isolation: reuse, recycle, fresh, or exclusive",
	)
	command.Flags().IntVar(&options.jobs, "jobs", 0, "maximum concurrent test files and shards (0 uses automatic concurrency)")
	command.Flags().StringVar(
		&options.partition, "partition", "",
		"partition large test files across workers: file, suite, or case (overrides gdtest.json)",
	)
	command.Flags().BoolVar(&options.failOnSkip, "fail-on-skip", false, "fail the run when any case is skipped")
	command.Flags().BoolVar(&options.failOnTodo, "fail-on-todo", false, "fail the run when any case is marked todo")
	command.Flags().BoolVar(&options.failOnVoid, "fail-on-void", false, "fail the run when any case has no assertion or explicit outcome")
}

func migrateVest(ctx context.Context, options migrateOptions, streams IO) error {
	mode := migrate.Check
	if options.write {
		mode = migrate.Write
	}
	root, err := projectRoot(options.project)
	if err != nil {
		return err
	}
	paths := options.paths
	if len(paths) == 0 {
		paths, err = migrationPaths(ctx, root)
		if err != nil {
			return err
		}
	}
	report, err := migrate.Run(ctx, root, paths, mode)
	if err != nil {
		return err
	}
	for _, finding := range report.Findings {
		if _, err := fmt.Fprintf(
			streams.Out, "%s:%d:%d: %s %s: %s\n",
			finding.Path, finding.Line, finding.Column, finding.Severity, finding.Code, finding.Message,
		); err != nil {
			return err
		}
	}
	action := "would change"
	if mode == migrate.Write {
		action = "changed"
	}
	_, err = fmt.Fprintf(streams.Out, "%d file(s) %s; %d finding(s)\n", report.Changed, action, len(report.Findings))
	return err
}

func migrationPaths(ctx context.Context, root string) ([]string, error) {
	paths := make([]string, 0)
	err := filepath.WalkDir(root, func(filename string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		relative, err := filepath.Rel(root, filename)
		if err != nil {
			return err
		}
		relative = filepath.ToSlash(relative)
		if entry.IsDir() {
			switch relative {
			case ".git", ".godot", ".gdtest", "addons":
				return fs.SkipDir
			default:
				return nil
			}
		}
		if entry.Type().IsRegular() && strings.HasSuffix(strings.ToLower(relative), ".gd") {
			paths = append(paths, relative)
		}
		return nil
	})
	if err != nil {
		return nil, fmt.Errorf("enumerate GDScript migration inputs: %w", err)
	}
	return paths, nil
}

type runOutcome struct {
	exitCode   int
	status     string
	runID      string
	generation uint64
	message    string
	streamErr  *reporter.StreamError
}

func watchTests(ctx context.Context, options runOptions, streams IO) int {
	reporting, err := resolveReportConfig(options)
	if err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		return ExitError
	}
	requestID, err := resolveRequestID(options.requestID)
	if err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		_ = reporting.writeWatchRecord(streams.Out, reporter.StreamWatchFinished{
			Type:            reporter.StreamRecordWatchFinished,
			ProtocolVersion: model.ProtocolVersion,
			Completed:       true,
			Status:          reporter.StreamStatusError,
			ExitCode:        ExitError,
			Message:         err.Error(),
			Error:           &reporter.StreamError{Code: "cli.invalid_request_id", Message: err.Error()},
		})
		return ExitError
	}
	ctx, streams, stopControl := withControlStdin(ctx, options.controlStdin, requestID, streams)
	defer stopControl()

	finishWatch := func(status string, exitCode int, cycles int, generation uint64, message string, streamError *reporter.StreamError) int {
		_ = reporting.writeWatchRecord(streams.Out, reporter.StreamWatchFinished{
			Type:            reporter.StreamRecordWatchFinished,
			ProtocolVersion: model.ProtocolVersion,
			RequestID:       requestID,
			Completed:       true,
			Status:          status,
			ExitCode:        exitCode,
			Cycles:          cycles,
			Generation:      generation,
			Message:         message,
			Error:           streamError,
		})
		return exitCode
	}
	failWatch := func(code string, cycles int, generation uint64, root string, watchErr error) int {
		if errors.Is(watchErr, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
			return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycles, generation, "watch canceled", nil)
		}
		writeDiagnostic(streams.Err, "gdtest: watch:", watchErr)
		sanitized := sanitizeListMessage(watchErr.Error(), sanitizeListRoots(root, options.project))
		return finishWatch(
			reporter.StreamStatusError,
			ExitError,
			cycles,
			generation,
			sanitized,
			&reporter.StreamError{Code: code, Message: sanitized},
		)
	}

	if err := selection.ValidateTagFilter(options.tags, options.excludeTags, options.tagMatch); err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		sanitized := sanitizeListMessage(err.Error(), sanitizeListRoots("", options.project))
		return finishWatch(
			reporter.StreamStatusError,
			ExitError,
			0,
			0,
			sanitized,
			&reporter.StreamError{Code: "selection.invalid", Message: sanitized},
		)
	}
	root, err := projectRoot(options.project)
	if err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		sanitized := sanitizeListMessage(err.Error(), sanitizeListRoots("", options.project))
		return finishWatch(
			reporter.StreamStatusError,
			ExitError,
			0,
			0,
			sanitized,
			&reporter.StreamError{Code: "config.invalid", Message: sanitized},
		)
	}
	reconciler := sourcewatch.New(root)
	current, err := reconciler.Reconcile(ctx, sourcewatch.Initial)
	if err != nil {
		return failWatch("watch.reconcile", 0, 0, root, err)
	}
	for cycle := 1; ; cycle++ {
		_ = reporting.writeWatchRecord(streams.Out, reporter.StreamWatchCycle{
			Type:            reporter.StreamRecordWatchCycleStarted,
			ProtocolVersion: model.ProtocolVersion,
			RequestID:       requestID,
			Cycle:           cycle,
			Generation:      current.Update.Generation,
		})
		cycleOptions := options
		cycleOptions.requestID = requestID
		cycleOptions.controlManaged = true
		cycleOptions.watchCycle = cycle
		outcome := runTestsWithOutcome(ctx, cycleOptions, streams)
		cycleGeneration := outcome.generation
		if cycleGeneration == 0 {
			cycleGeneration = current.Update.Generation
		}
		cycleExitCode := outcome.exitCode
		_ = reporting.writeWatchRecord(streams.Out, reporter.StreamWatchCycle{
			Type:            reporter.StreamRecordWatchCycleFinished,
			ProtocolVersion: model.ProtocolVersion,
			RequestID:       requestID,
			Cycle:           cycle,
			Generation:      cycleGeneration,
			Completed:       true,
			Status:          outcome.status,
			ExitCode:        &cycleExitCode,
			RunID:           outcome.runID,
			Message:         outcome.message,
		})
		if outcome.exitCode == ExitCanceled {
			return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycle, cycleGeneration, "watch canceled", nil)
		}
		if outcome.exitCode == ExitError {
			return finishWatch(reporter.StreamStatusError, ExitError, cycle, cycleGeneration, outcome.message, outcome.streamErr)
		}
		_, _ = fmt.Fprintf(streams.Err, "gdtest: watching generation %d\n", current.Update.Generation)
		ticker := time.NewTicker(250 * time.Millisecond)
		changed := false
		for !changed {
			select {
			case <-ctx.Done():
				ticker.Stop()
				return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycle, current.Update.Generation, "watch canceled", nil)
			case <-ticker.C:
				result, reconcileErr := reconciler.Reconcile(ctx, sourcewatch.Periodic)
				if reconcileErr != nil {
					ticker.Stop()
					return failWatch("watch.reconcile", cycle, current.Update.Generation, root, reconcileErr)
				}
				if result.Update.Generation > current.Update.Generation {
					current = result
					changed = true
				}
			}
		}
		ticker.Stop()
	}
}

func initialize(project string, streams IO) error {
	root, err := projectRoot(project)
	if err != nil {
		return err
	}
	if err := gdtest.InstallRuntime(root); err != nil {
		return err
	}
	_, err = fmt.Fprintf(streams.Out, "Installed gdtest runtime in %s\n", filepath.Join(root, "addons", "gdtest"))
	return err
}

func runTests(ctx context.Context, options runOptions, streams IO) int {
	return runTestsWithOutcome(ctx, options, streams).exitCode
}

func runTestsWithOutcome(ctx context.Context, options runOptions, streams IO) runOutcome {
	commandStarted := time.Now()
	timings := make(map[string]time.Duration)
	reporting, err := resolveReportConfig(options)
	if err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		return runOutcome{
			exitCode:  ExitError,
			status:    reporter.StreamStatusError,
			message:   err.Error(),
			streamErr: &reporter.StreamError{Code: "report.invalid", Message: err.Error()},
		}
	}
	requestID, err := resolveRequestID(options.requestID)
	if err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		streamError := &reporter.StreamError{Code: "cli.invalid_request_id", Message: err.Error()}
		_ = reporting.writeStreamError(streams.Out, streamError.Code, streamError.Message, false, streamCorrelation{cycle: options.watchCycle})
		return runOutcome{
			exitCode:  ExitError,
			status:    reporter.StreamStatusError,
			message:   err.Error(),
			streamErr: streamError,
		}
	}
	options.requestID = requestID
	if !options.controlManaged {
		var stopControl func()
		ctx, streams, stopControl = withControlStdin(ctx, options.controlStdin, requestID, streams)
		defer stopControl()
		options.controlManaged = true
	}

	failRun := func(code string, generation uint64, root string, stale bool, runErr error) runOutcome {
		correlation := streamCorrelation{requestID: requestID, generation: generation, cycle: options.watchCycle}
		if errors.Is(runErr, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
			_ = reporting.writeStreamCanceled(streams.Out, results.Summary{Cases: []results.CaseResult{}, Canceled: 1}, correlation)
			return runOutcome{
				exitCode:   ExitCanceled,
				status:     reporter.StreamStatusCanceled,
				generation: generation,
				message:    "run canceled",
			}
		}
		writeDiagnostic(streams.Err, "gdtest:", runErr)
		sanitized := sanitizeListMessage(runErr.Error(), sanitizeListRoots(root, options.project))
		streamError := &reporter.StreamError{Code: code, Message: sanitized}
		_ = reporting.writeStreamError(streams.Out, code, sanitized, stale, correlation)
		return runOutcome{
			exitCode:   ExitError,
			status:     reporter.StreamStatusError,
			generation: generation,
			message:    sanitized,
			streamErr:  streamError,
		}
	}

	if err := ctx.Err(); err != nil {
		return failRun("run.canceled", 0, "", false, err)
	}
	if _, err := scheduler.ParseIsolation(options.isolation); err != nil {
		return failRun("config.invalid", 0, "", false, err)
	}
	invocationOverrides := config.InvocationOverrides{
		Godot:        options.godot,
		Jobs:         options.jobs,
		JobsSet:      options.jobsSet,
		OnlyMode:     options.onlyMode,
		Partition:    options.partition,
		PartitionSet: options.partitionSet,
	}
	if err := config.ValidateInvocationOverrides(invocationOverrides); err != nil {
		return failRun("config.invalid", 0, "", false, err)
	}
	if err := selection.ValidateTagFilter(options.tags, options.excludeTags, options.tagMatch); err != nil {
		return failRun("selection.invalid", 0, "", false, err)
	}
	root, err := projectRoot(options.project)
	if err != nil {
		return failRun("config.invalid", 0, "", false, err)
	}
	projectConfig, err := loadProjectConfiguration(root)
	if err != nil {
		return failRun("config.invalid", 0, root, false, err)
	}
	if err := config.ApplyInvocationOverrides(&projectConfig, invocationOverrides); err != nil {
		return failRun("config.invalid", 0, root, false, err)
	}
	profileLayer, _, err := resolveSelectedProfile(projectConfig, options.profile, options.profileSet)
	if err != nil {
		return failRun("selection.invalid", 0, root, false, err)
	}
	warnUnfollowedLinks(root, projectConfig, streams)
	staticStarted := time.Now()
	staticManifest, err := index.Discover(ctx, root, discovery.Options{
		Patterns:    projectConfig.Tests,
		Exclude:     projectConfig.Exclude,
		LinkedRoots: projectConfig.LinkedRoots,
	})
	if err != nil {
		return failRun("discovery.static", 0, root, false, err)
	}
	timings["static_discovery"] = time.Since(staticStarted)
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
		return failRun("selection.invalid", 0, root, false, err)
	}
	discoveryManifest := candidates.manifest
	effectiveProfile := candidates.effectiveProfileLayer
	effectiveCLI := candidates.effectiveCLILayer
	if options.affectedSet {
		affectedResult, affectedErr := affectedCandidates(discoveryManifest, root, options.affected)
		if affectedErr != nil {
			return failRun("selection.invalid", 0, root, false, affectedErr)
		}
		if options.verbose {
			for _, reason := range affectedResult.Reasons {
				_, _ = fmt.Fprintf(streams.Err, "gdtest: affected: %s\n", reason.Message)
			}
		}
		if len(affectedResult.Manifest.Files) == 0 {
			const message = "no tests were affected"
			if err := reporting.writeEmptySelection(
				streams.Out, message, streamCorrelation{requestID: requestID, cycle: options.watchCycle},
			); err != nil {
				writeDiagnostic(streams.Err, "gdtest: report:", err)
				return runOutcome{exitCode: ExitError, status: reporter.StreamStatusError, message: err.Error()}
			}
			return runOutcome{exitCode: ExitOK, status: reporter.StreamStatusEmpty, message: message}
		}
		if profileLayer == nil && len(options.suites) == 0 && len(options.suiteIDs) == 0 && len(options.tags) == 0 && len(options.excludeTags) == 0 && len(options.selectors) <= 1 {
			discoveryManifest = affectedResult.Manifest
		}
	}
	sessionID, err := resolveSessionID(ctx, root, projectConfig)
	if err != nil {
		return failRun("worker.error", 0, root, false, err)
	}
	dynamicStarted := time.Now()
	completedManifest, err := completeManifestWithTimings(
		ctx, root, projectConfig, discoveryManifest, sessionID, options.noDaemon, streams, timings,
	)
	if err != nil {
		if errors.Is(err, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
			return failRun("run.canceled", 0, root, false, err)
		}
		if isStaleGenerationError(err) {
			if options.staleRetry < maxStaleRetries {
				_ = reporting.writeStaleRetry(
					streams.Out,
					options.staleRetry+1,
					maxStaleRetries,
					"project sources changed during discovery; re-planning against the current generation",
					streamCorrelation{requestID: requestID, cycle: options.watchCycle},
				)
				options.staleRetry++
				return runTestsWithOutcome(ctx, options, streams)
			}
			return failRun("generation.stale", 0, root, true, err)
		}
		var findings *manifestErrors
		if errors.As(err, &findings) {
			correlation := streamCorrelation{requestID: requestID, generation: findings.generation, cycle: options.watchCycle}
			if writeErr := reporting.writeManifestErrors(streams.Out, findings, correlation); writeErr != nil {
				writeDiagnostic(streams.Err, "gdtest: report:", writeErr)
			}
			streamError := &reporter.StreamError{Code: "worker.discovery", Message: "discovery failed"}
			if len(findings.errors) > 0 {
				if findings.errors[0].Code != "" {
					streamError.Code = findings.errors[0].Code
				}
				if findings.errors[0].Message != "" {
					streamError.Message = findings.errors[0].Message
				}
			}
			return runOutcome{
				exitCode:   ExitError,
				status:     reporter.StreamStatusError,
				generation: findings.generation,
				message:    streamError.Message,
				streamErr:  streamError,
			}
		}
		return failRun("worker.error", 0, root, false, err)
	}
	timings["dynamic_discovery"] = time.Since(dynamicStarted)
	selectionStarted := time.Now()
	selected, err := selectCompletedManifest(completedManifest, staticManifest, root, selectionOptions{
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
	})
	if err != nil {
		return failRun("selection.invalid", completedManifest.Generation, root, false, err)
	}
	timings["selection"] = time.Since(selectionStarted)
	if len(selected.ids) == 0 {
		message := selected.message
		if message == "" {
			message = "No tests selected."
		}
		if err := reporting.writeEmptySelection(
			streams.Out,
			message,
			streamCorrelation{requestID: requestID, generation: completedManifest.Generation, cycle: options.watchCycle},
		); err != nil {
			writeDiagnostic(streams.Err, "gdtest: report:", err)
			return runOutcome{exitCode: ExitError, status: reporter.StreamStatusError, generation: completedManifest.Generation, message: err.Error()}
		}
		return runOutcome{exitCode: ExitOK, status: reporter.StreamStatusEmpty, generation: completedManifest.Generation, message: message}
	}
	plan := model.TestPlan{
		ProtocolVersion: model.ProtocolVersion, RunID: newID(),
		Generation: completedManifest.Generation, ContentFingerprint: staticManifest.ContentFingerprint,
		CaseTimeout: time.Duration(projectConfig.CaseTimeout),
		OnlyMode:    projectConfig.OnlyMode, LeakCheck: projectConfig.LeakCheck.ToModel(),
		SelectionApplied: true, SelectedIDs: append([]string(nil), selected.ids...),
		Files: discoveryManifest.Files,
	}
	// Focus and the only-mode policy are properties of the whole plan, and the
	// plan is dispatched one file at a time. A worker given one file can only
	// see the focus in that file, so both are resolved here, once, for every
	// partition mode — file partitioning simply leaves the file entries alone.
	resolved := resolvePartition(
		discoveryManifest.Files, selected.manifest.Files, plan.SelectedIDs,
		projectConfig.OnlyMode, projectConfig.Partition, projectConfig.Jobs,
	)
	plan.Files = resolved.files
	plan.SelectedIDs = resolved.selectedIDs
	plan.HasFocus = resolved.hasFocus
	partitioned := &resolved
	correlation := streamCorrelation{
		requestID:  requestID,
		runID:      plan.RunID,
		generation: completedManifest.Generation,
		cycle:      options.watchCycle,
	}
	collector := results.NewCollectorWithOrder(plan.SelectedIDs)
	session := reporting.newSessionWithCorrelation(streams.Out, correlation)
	var sink executor.EventSink = executor.EventSinkFunc(func(event model.Event) error {
		if requestID != "" && event.RequestID == "" {
			event.RequestID = requestID
		}
		if err := collector.Emit(event); err != nil {
			return err
		}
		return session.Emit(event)
	})
	if partitioned != nil && len(partitioned.sharded) > 0 {
		sink = newShardedFileEventSink(sink, partitioned.sharded)
	}
	var executionTimings map[string]time.Duration
	if partitioned != nil && partitioned.policyError != "" {
		// Report only-mode violations once, app-side, instead of once per
		// shard, and dispatch nothing: the worker skips execution on the same
		// violation.
		policyEvent := model.Event{
			ProtocolVersion: model.ProtocolVersion,
			Type:            model.EventWorkerError,
			RequestID:       requestID,
			RunID:           plan.RunID,
			Generation:      completedManifest.Generation,
			Name:            "worker.discovery",
			Message:         partitioned.policyError,
			Metadata:        map[string]any{"code": "worker.discovery"},
		}
		if emitErr := sink.Emit(policyEvent); emitErr != nil {
			writeDiagnostic(streams.Err, "gdtest: report policy error:", emitErr)
			return runOutcome{exitCode: ExitError, status: reporter.StreamStatusError, runID: plan.RunID, generation: completedManifest.Generation, message: emitErr.Error()}
		}
	} else {
		executionTimings, err = executePlan(
			ctx, sessionID, root, projectConfig.Godot, projectConfig.WorkerMaxRuns,
			time.Duration(projectConfig.WorkerIdleTimeout), projectConfig.Jobs, options.isolation,
			projectConfig.WarmWorkers, plan, sink, options.noDaemon, streams,
		)
	}
	executionErr := err
	staleExhausted := false
	if err != nil {
		if errors.Is(err, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
			canceledSummary := collector.Summary()
			_ = reporting.writeStreamCanceled(streams.Out, canceledSummary, correlation)
			return runOutcome{
				exitCode:   ExitCanceled,
				status:     reporter.StreamStatusCanceled,
				runID:      plan.RunID,
				generation: completedManifest.Generation,
				message:    "run canceled",
			}
		}
		if isStaleGenerationError(err) {
			if options.staleRetry < maxStaleRetries {
				// Results already streamed belong to the abandoned plan; say so
				// before the re-planned run reports again.
				const retryMessage = "project sources changed during the run; re-planning against the current generation"
				_, _ = fmt.Fprintln(streams.Err, "gdtest: "+retryMessage)
				_ = reporting.writeStaleRetry(streams.Out, options.staleRetry+1, maxStaleRetries, retryMessage, correlation)
				options.staleRetry++
				return runTestsWithOutcome(ctx, options, streams)
			}
			staleExhausted = true
		}
		errorName := "worker.infrastructure"
		if staleExhausted {
			errorName = "generation.stale"
		}
		infrastructure := model.Event{
			ProtocolVersion: model.ProtocolVersion,
			Type:            model.EventWorkerError,
			RequestID:       requestID,
			RunID:           plan.RunID,
			Generation:      completedManifest.Generation,
			Name:            errorName,
			Message:         sanitizeListMessage(err.Error(), sanitizeListRoots(root, options.project)),
		}
		if emitErr := sink.Emit(infrastructure); emitErr != nil {
			writeDiagnostic(streams.Err, "gdtest: report infrastructure error:", emitErr)
			return runOutcome{exitCode: ExitError, status: reporter.StreamStatusError, runID: plan.RunID, generation: completedManifest.Generation, message: emitErr.Error()}
		}
	} else {
		for name, duration := range executionTimings {
			timings[name] = duration
		}
	}
	summary := collector.Summary()
	if staleExhausted {
		summary.Stale = true
	}
	summary.ApplyOutcomePolicy(results.OutcomePolicy{
		FailOnSkip: options.failOnSkip,
		FailOnTodo: options.failOnTodo,
		FailOnVoid: options.failOnVoid,
	})
	exitCode := summaryExitCode(summary)
	if executionErr != nil {
		exitCode = ExitError
	}
	var streamError *reporter.StreamError
	if exitCode == ExitError {
		roots := sanitizeListRoots(root, options.project)
		switch {
		case executionErr != nil:
			code := "worker.infrastructure"
			if staleExhausted {
				code = "generation.stale"
			}
			streamError = &reporter.StreamError{
				Code:    code,
				Message: sanitizeListMessage(executionErr.Error(), roots),
			}
		case len(summary.Infrastructure) > 0:
			code := summary.Infrastructure[0].Name
			if code == "" {
				code = "worker.infrastructure"
			}
			streamError = &reporter.StreamError{
				Code:    code,
				Message: sanitizeListMessage(summary.Infrastructure[0].Message, roots),
			}
		default:
			streamError = &reporter.StreamError{
				Code:    "worker.error",
				Message: "test run failed with infrastructure error",
			}
		}
	}
	reportingStarted := time.Now()
	if err := session.CompleteSummary(summary, exitCode, streamError); err != nil {
		writeDiagnostic(streams.Err, "gdtest: report:", err)
		return runOutcome{exitCode: ExitError, status: reporter.StreamStatusError, runID: plan.RunID, generation: completedManifest.Generation, message: err.Error()}
	}
	timings["reporting"] = time.Since(reportingStarted)
	timings["client_total"] = time.Since(commandStarted)
	if err := session.CompleteTimingsAndPublish(streams, timings); err != nil {
		writeDiagnostic(streams.Err, "gdtest: report:", err)
		return runOutcome{exitCode: ExitError, status: reporter.StreamStatusError, runID: plan.RunID, generation: completedManifest.Generation, message: err.Error()}
	}
	if executionErr != nil {
		writeDiagnostic(streams.Err, "gdtest:", executionErr)
	}
	status, message := reporter.ClassifyRunSummary(summary, exitCode)
	if streamError != nil && message == "" {
		message = streamError.Message
	}
	return runOutcome{
		exitCode:   exitCode,
		status:     status,
		runID:      plan.RunID,
		generation: completedManifest.Generation,
		message:    message,
		streamErr:  streamError,
	}
}

func runBenchmarks(ctx context.Context, options benchmarkOptions, streams IO) int {
	requestID, err := resolveRequestID(options.requestID)
	if err != nil {
		writeDiagnostic(streams.Err, "gdtest:", err)
		if options.json {
			_ = reporter.NewJSONL(streams.Out).EmitRecord(reporter.StreamBenchmarkResults{
				Type:            reporter.StreamRecordBenchmarkResults,
				ProtocolVersion: model.ProtocolVersion,
				Completed:       true,
				Status:          reporter.StreamStatusError,
				ExitCode:        ExitError,
				Message:         err.Error(),
				Error:           &reporter.StreamError{Code: "cli.invalid_request_id", Message: err.Error()},
				Results:         benchmarking.ResultSet{SchemaVersion: benchmarking.SchemaVersion, Benchmarks: []benchmarking.Result{}},
			})
		}
		return ExitError
	}
	options.requestID = requestID
	if !options.controlManaged {
		var stopControl func()
		ctx, streams, stopControl = withControlStdin(ctx, options.controlStdin, requestID, streams)
		defer stopControl()
		options.controlManaged = true
	}

	var encoder *json.Encoder
	if options.json {
		encoder = json.NewEncoder(streams.Out)
		encoder.SetEscapeHTML(false)
	}
	emitBenchmarkTerminal := func(record reporter.StreamBenchmarkResults) error {
		if encoder == nil {
			return nil
		}
		if record.Results.SchemaVersion == 0 {
			record.Results.SchemaVersion = benchmarking.SchemaVersion
		}
		if record.Results.Benchmarks == nil {
			record.Results.Benchmarks = []benchmarking.Result{}
		}
		return encoder.Encode(record)
	}
	failBench := func(prefix string, code string, runID string, generation uint64, root string, stale bool, benchErr error) int {
		if errors.Is(benchErr, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
			_ = emitBenchmarkTerminal(reporter.StreamBenchmarkResults{
				Type:            reporter.StreamRecordBenchmarkResults,
				ProtocolVersion: model.ProtocolVersion,
				Completed:       true,
				Status:          reporter.StreamStatusCanceled,
				ExitCode:        ExitCanceled,
				RequestID:       requestID,
				RunID:           runID,
				Generation:      generation,
				Message:         "benchmark run canceled",
				Results:         benchmarking.ResultSet{SchemaVersion: benchmarking.SchemaVersion, Benchmarks: []benchmarking.Result{}},
			})
			return ExitCanceled
		}
		writeDiagnostic(streams.Err, prefix, benchErr)
		sanitized := sanitizeListMessage(benchErr.Error(), sanitizeListRoots(root, options.project))
		_ = emitBenchmarkTerminal(reporter.StreamBenchmarkResults{
			Type:            reporter.StreamRecordBenchmarkResults,
			ProtocolVersion: model.ProtocolVersion,
			Completed:       true,
			Status:          reporter.StreamStatusError,
			ExitCode:        ExitError,
			RequestID:       requestID,
			RunID:           runID,
			Generation:      generation,
			Stale:           stale,
			Message:         sanitized,
			Error:           &reporter.StreamError{Code: code, Message: sanitized},
			Results:         benchmarking.ResultSet{SchemaVersion: benchmarking.SchemaVersion, Benchmarks: []benchmarking.Result{}},
		})
		return ExitError
	}

	if err := ctx.Err(); err != nil {
		return failBench("gdtest: benchmark:", "benchmark.canceled", "", 0, "", false, err)
	}
	if options.warmup < 0 || options.samples <= 0 || options.iterations <= 0 {
		return failBench("gdtest:", "config.invalid", "", 0, "", false, errors.New("warmup must be non-negative; samples and iterations must be positive"))
	}
	if _, err := scheduler.ParseIsolation(options.isolation); err != nil {
		return failBench("gdtest:", "config.invalid", "", 0, "", false, err)
	}
	if options.jobsSet && options.jobs < 0 {
		return failBench("gdtest:", "config.invalid", "", 0, "", false, errors.New("jobs must be non-negative"))
	}
	var baseline *benchmarking.ResultSet
	if options.compare != "" {
		data, err := os.ReadFile(options.compare)
		if err != nil {
			return failBench("gdtest: benchmark baseline:", "benchmark.baseline_invalid", "", 0, "", false, err)
		}
		decoded, err := benchmarking.Decode(data)
		if err != nil {
			return failBench("gdtest: benchmark baseline:", "benchmark.baseline_invalid", "", 0, "", false, err)
		}
		baseline = &decoded
	}
	root, err := projectRoot(options.project)
	if err != nil {
		return failBench("gdtest:", "config.invalid", "", 0, "", false, err)
	}
	projectConfig, err := loadProjectConfiguration(root)
	if err != nil {
		return failBench("gdtest:", "config.invalid", "", 0, root, false, err)
	}
	if options.godot != "" {
		projectConfig.Godot = options.godot
	}
	if options.jobsSet {
		projectConfig.Jobs = options.jobs
	}
	warnUnfollowedLinks(root, projectConfig, streams)
	manifest, err := discovery.DiscoverBenchmarks(root, discovery.BenchmarkOptions{
		Patterns: projectConfig.Benchmarks, Exclude: projectConfig.Exclude,
		LinkedRoots: projectConfig.LinkedRoots,
	})
	if err != nil {
		return failBench("gdtest:", "discovery.static", "", 0, root, false, err)
	}
	manifest, err = discovery.SelectBenchmarks(manifest, options.selectors, options.allowEmpty)
	if err != nil {
		return failBench("gdtest:", "selection.invalid", "", 0, root, false, err)
	}
	benchmarkCount := 0
	for _, file := range manifest.Files {
		benchmarkCount += len(file.Benchmarks)
	}
	if benchmarkCount == 0 {
		if !options.allowEmpty {
			return failBench("gdtest:", "selection.invalid", "", 0, root, false, errors.New("no benchmarks selected; use --allow-empty to accept an empty selection"))
		}
		if encoder != nil {
			_ = emitBenchmarkTerminal(reporter.StreamBenchmarkResults{
				Type:            reporter.StreamRecordBenchmarkResults,
				ProtocolVersion: model.ProtocolVersion,
				Completed:       true,
				Status:          reporter.StreamStatusEmpty,
				ExitCode:        ExitOK,
				RequestID:       requestID,
				Empty:           true,
				Message:         "No benchmarks selected.",
				Results:         benchmarking.ResultSet{SchemaVersion: benchmarking.SchemaVersion, Benchmarks: []benchmarking.Result{}},
			})
		} else {
			_, _ = fmt.Fprintln(streams.Out, "No benchmarks selected.")
		}
		return ExitOK
	}
	sessionID, err := resolveSessionID(ctx, root, projectConfig)
	if err != nil {
		return failBench("gdtest:", "worker.error", "", 0, root, false, err)
	}
	generation := uint64(1)
	if !options.noDaemon {
		generation, err = daemonGeneration(
			ctx, sessionID, root, projectConfig.Godot,
			time.Duration(projectConfig.WorkerIdleTimeout),
		)
		if err != nil {
			return failBench("gdtest:", "worker.error", "", 0, root, false, err)
		}
	}
	plan := model.BenchmarkPlan{
		ProtocolVersion: model.ProtocolVersion, RunID: newID(), Generation: generation,
		ContentFingerprint: manifest.ContentFingerprint,
		Warmup:             options.warmup, Samples: options.samples, Iterations: options.iterations,
		Files: manifest.Files,
	}
	collector := benchmarking.NewCollector(plan)
	environment := benchmarkEnvironment(root)
	stale := false
	sink := executor.BenchmarkEventSinkFunc(func(event model.BenchmarkEvent) error {
		if event.RequestID == "" {
			event.RequestID = requestID
		}
		if event.Type == model.EventBenchmarkRunStarted {
			applyBenchmarkEnvironment(&environment, event.Metadata)
		}
		stale = stale || event.Stale
		if err := collector.EmitBenchmark(event); err != nil {
			return err
		}
		if encoder != nil {
			return encoder.Encode(event)
		}
		if event.Type == model.EventBenchmarkWorkerError {
			_, err := fmt.Fprintf(streams.Out, "ERROR %s: %s\n", event.BenchmarkID, event.Message)
			return err
		}
		return nil
	})
	_, err = executeBenchmarkPlan(
		ctx, sessionID, root, projectConfig.Godot, projectConfig.WorkerMaxRuns,
		time.Duration(projectConfig.WorkerIdleTimeout), projectConfig.Jobs, options.isolation,
		projectConfig.WarmWorkers, plan, sink, options.noDaemon, streams,
	)
	if err != nil {
		if errors.Is(err, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
			return failBench("gdtest: benchmark:", "benchmark.canceled", plan.RunID, generation, root, false, err)
		}
		if isStaleGenerationError(err) {
			if options.staleRetry < maxStaleRetries {
				if encoder != nil {
					_ = encoder.Encode(reporter.StreamStaleRetry{
						Type:            reporter.StreamRecordStaleRetry,
						ProtocolVersion: model.ProtocolVersion,
						RequestID:       requestID,
						RunID:           plan.RunID,
						Generation:      generation,
						Attempt:         options.staleRetry + 1,
						MaxRetries:      maxStaleRetries,
						Message:         "project sources changed during benchmark; re-planning against the current generation",
					})
				}
				options.staleRetry++
				return runBenchmarks(ctx, options, streams)
			}
			return failBench("gdtest: benchmark:", "generation.stale", plan.RunID, generation, root, true, err)
		}
		return failBench("gdtest: benchmark:", "worker.infrastructure", plan.RunID, generation, root, false, err)
	}
	if stale {
		if options.staleRetry < maxStaleRetries {
			if encoder != nil {
				_ = encoder.Encode(reporter.StreamStaleRetry{
					Type:            reporter.StreamRecordStaleRetry,
					ProtocolVersion: model.ProtocolVersion,
					RequestID:       requestID,
					RunID:           plan.RunID,
					Generation:      generation,
					Attempt:         options.staleRetry + 1,
					MaxRetries:      maxStaleRetries,
					Message:         "benchmark result is stale; retrying against the current generation",
				})
			}
			options.staleRetry++
			return runBenchmarks(ctx, options, streams)
		}
		return failBench("gdtest: benchmark:", "generation.stale", plan.RunID, generation, root, true, errors.New("benchmark result is stale after retry"))
	}
	result, err := collector.Results(environment)
	if err != nil {
		return failBench("gdtest: benchmark:", "benchmark.invalid", plan.RunID, generation, root, false, err)
	}
	if options.writeBaseline != "" {
		if err := benchmarking.WriteAtomic(options.writeBaseline, result); err != nil {
			return failBench("gdtest: benchmark baseline:", "benchmark.write_failed", plan.RunID, generation, root, false, err)
		}
	}
	if encoder != nil {
		if err := emitBenchmarkTerminal(reporter.StreamBenchmarkResults{
			Type:            reporter.StreamRecordBenchmarkResults,
			ProtocolVersion: model.ProtocolVersion,
			Completed:       true,
			Status:          reporter.StreamStatusPass,
			ExitCode:        ExitOK,
			RequestID:       requestID,
			RunID:           plan.RunID,
			Generation:      generation,
			Results:         result,
		}); err != nil {
			writeDiagnostic(streams.Err, "gdtest: benchmark report:", err)
			return ExitError
		}
	} else if err := writeBenchmarkTerminal(streams.Out, result); err != nil {
		writeDiagnostic(streams.Err, "gdtest: benchmark report:", err)
		return ExitError
	}
	if baseline != nil {
		comparison := benchmarking.Compare(result, *baseline)
		if encoder != nil {
			if err := encoder.Encode(reporter.StreamBenchmarkComparison{
				Type:       reporter.StreamRecordBenchmarkComparison,
				RequestID:  requestID,
				RunID:      plan.RunID,
				Comparison: comparison,
			}); err != nil {
				writeDiagnostic(streams.Err, "gdtest: benchmark comparison:", err)
				return ExitError
			}
		} else if err := writeBenchmarkComparison(streams.Out, comparison); err != nil {
			writeDiagnostic(streams.Err, "gdtest: benchmark comparison:", err)
			return ExitError
		}
	}
	return ExitOK
}

func executeBenchmarkPlan(
	ctx context.Context,
	sessionID string,
	root string,
	godot string,
	workerMaxRuns int,
	workerIdleTimeout time.Duration,
	jobs int,
	isolation string,
	warmWorkers int,
	plan model.BenchmarkPlan,
	sink executor.BenchmarkEventSink,
	noDaemon bool,
	streams IO,
) (map[string]time.Duration, error) {
	started := time.Now()
	if noDaemon {
		timings := make(map[string]time.Duration)
		workerStarted := time.Now()
		process, err := worker.Start(ctx, worker.ProcessOptions{
			Godot: godot, Project: root, SessionID: "foreground-benchmark-" + newID(),
			Generation: plan.Generation, Stdout: streams.Err, Stderr: streams.Err,
		})
		timings["worker_acquisition_startup"] = time.Since(workerStarted)
		if err != nil {
			return nil, err
		}
		mergeNanosecondTimings(timings, process.TakeStartupTimings())
		executionStarted := time.Now()
		benchErr := process.Bench(ctx, plan, sink)
		timings["foreground_worker_execution"] = time.Since(executionStarted)
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		shutdownErr := process.Shutdown(shutdownCtx)
		cancel()
		timings["foreground_total"] = time.Since(started)
		return timings, errors.Join(benchErr, shutdownErr)
	}
	daemonClient, err := compatibleClient(true)
	if err != nil {
		return nil, err
	}
	callStarted := time.Now()
	response, err := daemonClient.Call(ctx, "session.bench", service.BenchRequest{
		SessionID: sessionID, Project: root, Godot: godot, Plan: plan,
		WorkerMaxRuns: workerMaxRuns, WorkerIdleNS: workerIdleTimeout.Nanoseconds(),
		Jobs: jobs, WarmWorkers: warmWorkers, Isolation: isolation,
	}, func(data json.RawMessage) error {
		var event model.BenchmarkEvent
		if err := json.Unmarshal(data, &event); err != nil {
			return fmt.Errorf("decode daemon benchmark event: %w", err)
		}
		return sink.EmitBenchmark(event)
	})
	if err != nil {
		return nil, err
	}
	timings := map[string]time.Duration{"client_daemon_round_trip": time.Since(callStarted)}
	var result struct {
		Timings map[string]int64 `json:"timings_ns"`
	}
	if err := json.Unmarshal(response, &result); err != nil {
		return nil, fmt.Errorf("decode daemon benchmark response: %w", err)
	}
	mergeNanosecondTimings(timings, result.Timings)
	return timings, nil
}

func benchmarkEnvironment(root string) benchmarking.Environment {
	return benchmarking.Environment{
		GDTestVersion: version.Product, RuntimeVersion: version.Product,
		ModelProtocolVersion: model.ProtocolVersion, DaemonProtocolVersion: daemon.ProtocolVersion,
		WorkerProtocolVersion: protocol.Version,
		OS:                    runtime.GOOS, Architecture: runtime.GOARCH, CPUModel: cpuModel(),
		LogicalCPUCount: runtime.NumCPU(), DirtyWorktree: dirtyWorktree(root),
	}
}

func applyBenchmarkEnvironment(environment *benchmarking.Environment, metadata map[string]any) {
	if environment == nil || metadata == nil {
		return
	}
	if cpu, ok := metadata["cpu_model"].(string); ok && cpu != "" {
		environment.CPUModel = cpu
	}
	if count, ok := metadata["logical_cpu_count"].(float64); ok && count > 0 {
		environment.LogicalCPUCount = int(count)
	}
	info, ok := metadata["godot_version"].(map[string]any)
	if !ok {
		return
	}
	for _, key := range []string{"string", "full_name"} {
		if value, exists := info[key].(string); exists && value != "" {
			environment.GodotVersion = value
			break
		}
	}
	if value, exists := info["hash"].(string); exists {
		environment.GodotHash = value
	}
}

func cpuModel() string {
	if data, err := os.ReadFile("/proc/cpuinfo"); err == nil {
		for _, line := range strings.Split(string(data), "\n") {
			key, value, found := strings.Cut(line, ":")
			if found && (strings.TrimSpace(key) == "model name" || strings.TrimSpace(key) == "Hardware") {
				return strings.TrimSpace(value)
			}
		}
	}
	if runtime.GOOS == "darwin" {
		if data, err := exec.Command("sysctl", "-n", "machdep.cpu.brand_string").Output(); err == nil {
			return strings.TrimSpace(string(data))
		}
	}
	return ""
}

func dirtyWorktree(root string) bool {
	command := exec.Command("git", "-C", root, "status", "--porcelain", "--untracked-files=normal")
	data, err := command.Output()
	return err == nil && strings.TrimSpace(string(data)) != ""
}

func writeBenchmarkTerminal(writer io.Writer, result benchmarking.ResultSet) error {
	if _, err := fmt.Fprintf(
		writer, "environment: gdtest=%s runtime=%s protocols=%d/%d/%d godot=%s hash=%s os=%s arch=%s cpu=%s logical_cpus=%d dirty=%t\n",
		result.Environment.GDTestVersion, result.Environment.RuntimeVersion,
		result.Environment.ModelProtocolVersion, result.Environment.DaemonProtocolVersion,
		result.Environment.WorkerProtocolVersion, result.Environment.GodotVersion, result.Environment.GodotHash,
		result.Environment.OS, result.Environment.Architecture, result.Environment.CPUModel,
		result.Environment.LogicalCPUCount, result.Environment.DirtyWorktree,
	); err != nil {
		return err
	}
	for _, item := range result.Benchmarks {
		if _, err := fmt.Fprintf(
			writer, "%s samples=%d iterations=%d min=%s median=%s p95=%s max=%s\n",
			item.ID, item.SampleCount, item.Iterations,
			time.Duration(item.Samples.MinNS), time.Duration(item.Samples.MedianNS),
			time.Duration(item.Samples.P95NS), time.Duration(item.Samples.MaxNS),
		); err != nil {
			return err
		}
	}
	return nil
}

func writeBenchmarkComparison(writer io.Writer, comparison benchmarking.Comparison) error {
	for _, delta := range comparison.Matched {
		if _, err := fmt.Fprintf(writer, "compare %s delta=%s (%+.2f%%)\n", delta.ID, time.Duration(delta.DeltaNS), delta.DeltaPercent); err != nil {
			return err
		}
	}
	for _, id := range comparison.Added {
		if _, err := fmt.Fprintf(writer, "compare added %s\n", id); err != nil {
			return err
		}
	}
	for _, id := range comparison.Removed {
		if _, err := fmt.Fprintf(writer, "compare removed %s\n", id); err != nil {
			return err
		}
	}
	return nil
}

func summaryExitCode(summary results.Summary) int {
	if summary.HasInfrastructureFailure() {
		return ExitError
	}
	if summary.HasFailures() {
		return ExitFailures
	}
	return ExitOK
}

func executePlan(
	ctx context.Context,
	sessionID string,
	root string,
	godot string,
	workerMaxRuns int,
	workerIdleTimeout time.Duration,
	jobs int,
	isolation string,
	warmWorkers int,
	plan model.TestPlan,
	sink executor.EventSink,
	noDaemon bool,
	streams IO,
) (map[string]time.Duration, error) {
	started := time.Now()
	if noDaemon {
		sessionName := "foreground-" + newID()
		timings, err := runPlanInForeground(
			ctx,
			func(startCtx context.Context) (foregroundWorker, error) {
				return worker.Start(startCtx, worker.ProcessOptions{
					Godot: godot, Project: root, SessionID: sessionName,
					Generation: plan.Generation,
				})
			},
			plan, sink,
		)
		timings["foreground_total"] = time.Since(started)
		return timings, err
	}
	daemonClient, err := compatibleClient(true)
	if err != nil {
		return nil, err
	}
	callStarted := time.Now()
	response, err := daemonClient.Call(ctx, "session.run", service.RunRequest{
		SessionID: sessionID, Project: root, Godot: godot,
		Plan: plan, WorkerMaxRuns: workerMaxRuns,
		WorkerIdleNS: workerIdleTimeout.Nanoseconds(), Jobs: jobs,
		WarmWorkers: warmWorkers, Isolation: isolation,
	}, func(data json.RawMessage) error {
		var event model.Event
		if err := json.Unmarshal(data, &event); err != nil {
			return fmt.Errorf("decode daemon event: %w", err)
		}
		return sink.Emit(event)
	})
	if err != nil {
		return nil, err
	}
	timings := map[string]time.Duration{"client_daemon_round_trip": time.Since(callStarted)}
	var result struct {
		Timings map[string]int64 `json:"timings_ns"`
	}
	if err := json.Unmarshal(response, &result); err != nil {
		return nil, fmt.Errorf("decode daemon run response: %w", err)
	}
	for name, nanoseconds := range result.Timings {
		timings[name] = time.Duration(nanoseconds)
	}
	return timings, nil
}

// maxStaleRetries bounds how many times one invocation re-plans after the
// project's sources change under it. Godot can write sidecar files (such as
// .uid files for new scripts) while discovering or running, so a single edit
// can legitimately advance the generation more than once.
const maxStaleRetries = 3

// isStaleGenerationError reports a daemon rejection of work planned against an
// older source generation, including work fenced by the scheduler. Errors cross
// the daemon protocol as text, and runs over several files may join several
// such errors, so this matches the shared suffix anywhere in the message.
func isStaleGenerationError(err error) bool {
	return err != nil && strings.Contains(err.Error(), service.StaleGenerationSuffix)
}

func doctor(ctx context.Context, project, godotOverride string, streams IO) error {
	root, err := projectRoot(project)
	if err != nil {
		return err
	}
	projectConfig, err := loadProjectConfiguration(root)
	if err != nil {
		return err
	}
	if godotOverride != "" {
		projectConfig.Godot = godotOverride
	}
	godotPath, godotVersion, err := godotDescription(ctx, projectConfig.Godot)
	if err != nil {
		return err
	}
	warnUnfollowedLinks(root, projectConfig, streams)
	manifest, err := index.Discover(ctx, root, discovery.Options{
		Patterns: projectConfig.Tests, Exclude: projectConfig.Exclude, LinkedRoots: projectConfig.LinkedRoots,
	})
	if err != nil {
		return err
	}
	count := 0
	for _, file := range manifest.Files {
		count += len(file.Cases)
	}
	runtimePath := filepath.Join(root, "addons", "gdtest", "version.gd")
	if _, err := os.Stat(runtimePath); err != nil {
		return fmt.Errorf("gdtest runtime is not ready at %s: %w", runtimePath, err)
	}
	daemonClient, err := compatibleClient(true)
	if err != nil {
		return err
	}
	sessionID, err := resolveSessionID(ctx, root, projectConfig)
	if err != nil {
		return err
	}
	sessionConfig := projectConfig
	sessionConfig.Profiles = nil
	configuration, err := json.Marshal(sessionConfig)
	if err != nil {
		return fmt.Errorf("encode project configuration: %w", err)
	}
	response, err := daemonClient.Call(ctx, "session.warm", service.WarmRequest{
		SessionID: sessionID, Project: root, Godot: projectConfig.Godot, Generation: 1,
		WorkerIdleNS: time.Duration(projectConfig.WorkerIdleTimeout).Nanoseconds(),
	}, nil)
	if err != nil {
		return fmt.Errorf("headless worker handshake: %w", err)
	}
	completed, err := completeManifest(ctx, root, projectConfig, manifest, sessionID, false, streams)
	if err != nil {
		return fmt.Errorf("engine discovery: %w", err)
	}
	dynamicCount := 0
	for _, file := range completed.Files {
		dynamicCount += len(file.Cases)
	}
	status, err := daemonClient.Status(ctx)
	if err != nil {
		return fmt.Errorf("daemon status: %w", err)
	}
	if _, err = fmt.Fprintf(
		streams.Out,
		"project_root: %s\nconfiguration: %s\ngodot_executable: %s\ngodot_version: %s\n"+
			"runtime_path: %s\nruntime_version: %s\nimport_cache_ready: true\n"+
			"daemon_namespace: %s\ndaemon_status: %s\ndaemon_worker: %s\n"+
			"tests_static: %d\ntests_completed: %d\n",
		root, configuration, godotPath, godotVersion, runtimePath, version.Product,
		daemonClient.Namespace.Root, status, response, count, dynamicCount,
	); err != nil {
		return err
	}
	cacheRoot, err := cache.DefaultRoot()
	if err != nil {
		return err
	}
	footprint, err := cache.Usage(ctx, cacheRoot)
	if err != nil {
		return err
	}
	_, err = fmt.Fprint(streams.Out, cacheSummary(footprint))
	return err
}

func warm(ctx context.Context, project, godotOverride string, streams IO) error {
	root, err := projectRoot(project)
	if err != nil {
		return err
	}
	projectConfig, err := loadProjectConfiguration(root)
	if err != nil {
		return err
	}
	if godotOverride != "" {
		projectConfig.Godot = godotOverride
	}
	daemonClient, err := compatibleClient(true)
	if err != nil {
		return err
	}
	sessionID, err := resolveSessionID(ctx, root, projectConfig)
	if err != nil {
		return err
	}
	response, err := daemonClient.Call(ctx, "session.warm", service.WarmRequest{
		SessionID: sessionID, Project: root, Godot: projectConfig.Godot, Generation: 1,
		WorkerIdleNS: time.Duration(projectConfig.WorkerIdleTimeout).Nanoseconds(),
	}, nil)
	if err != nil {
		return err
	}
	return printJSON(streams.Out, response)
}

func newDaemonCommand(streams IO) *cobra.Command {
	command := &cobra.Command{
		Use:   "daemon",
		Short: "Manage the user-level gdtest daemon",
		Args:  cobra.NoArgs,
		RunE: func(_ *cobra.Command, _ []string) error {
			return errors.New("daemon requires status, sessions, stop, logs, or serve")
		},
	}
	var namespace string
	serve := &cobra.Command{
		Use:   "serve",
		Short: "Serve the daemon protocol",
		Args:  cobra.NoArgs,
		RunE: func(command *cobra.Command, _ []string) error {
			return serveDaemon(command.Context(), namespace, streams)
		},
	}
	serve.Flags().StringVar(&namespace, "namespace", "", "exact daemon namespace")
	command.AddCommand(
		serve,
		newDaemonRPCCommand("status", "Report daemon status", streams),
		newDaemonRPCCommand("sessions", "List daemon sessions", streams),
		newDaemonStopCommand(streams),
		newDaemonLogsCommand(streams),
	)
	return command
}

func newDaemonRPCCommand(name string, description string, streams IO) *cobra.Command {
	return &cobra.Command{
		Use:   name,
		Short: description,
		Args:  cobra.NoArgs,
		RunE: func(command *cobra.Command, _ []string) error {
			daemonClient, err := compatibleClient(false)
			if err != nil {
				return err
			}
			response, err := daemonClient.Call(command.Context(), "daemon."+name, struct{}{}, nil)
			if err != nil {
				return err
			}
			return printJSON(streams.Out, response)
		},
	}
}

func newDaemonStopCommand(streams IO) *cobra.Command {
	return &cobra.Command{
		Use:   "stop",
		Short: "Stop the daemon",
		Args:  cobra.NoArgs,
		RunE: func(command *cobra.Command, _ []string) error {
			daemonClient, err := compatibleClient(false)
			if err != nil {
				return err
			}
			if err := daemonClient.Stop(command.Context()); err != nil {
				return err
			}
			_, err = fmt.Fprintln(streams.Out, "daemon stopping")
			return err
		},
	}
}

func newDaemonLogsCommand(streams IO) *cobra.Command {
	return &cobra.Command{
		Use:   "logs",
		Short: "Print the daemon log",
		Args:  cobra.NoArgs,
		RunE: func(_ *cobra.Command, _ []string) error {
			namespace, err := daemon.DefaultNamespace()
			if err != nil {
				return err
			}
			data, err := os.ReadFile(namespace.LogPath)
			if err != nil {
				return fmt.Errorf("read daemon log: %w", err)
			}
			_, err = streams.Out.Write(data)
			return err
		},
	}
}

// cacheRetentionInterval is how often the daemon enforces cache retention.
// Reclaiming disk is not urgent, and each sweep walks every namespace.
const cacheRetentionInterval = 30 * time.Minute

// sweepCache enforces the configured cache bound. A failure is logged and never
// fails the daemon: retention is housekeeping, not part of serving a request.
func sweepCache(
	ctx context.Context,
	userConfig config.User,
	logger *daemon.Logger,
	onlyIfDue bool,
) {
	root, err := cache.DefaultRoot()
	if err != nil {
		_ = logger.Write(map[string]any{
			"event": "cache_sweep_error", "level": "warn", "error": err.Error(),
		})
		return
	}
	policy := retentionPolicy(userConfig)
	var report cache.SweepReport
	if onlyIfDue {
		var swept bool
		report, swept, err = cache.SweepIfDue(ctx, root, policy, cacheRetentionInterval, time.Now())
		if err == nil && !swept {
			return
		}
	} else {
		report, err = cache.Sweep(ctx, root, policy, time.Now())
	}
	if err != nil {
		if errors.Is(err, context.Canceled) {
			return
		}
		_ = logger.Write(map[string]any{
			"event": "cache_sweep_error", "level": "warn", "error": err.Error(),
		})
		return
	}
	if report.RemovedEntries == 0 && report.RemovedNamespaces == 0 {
		return
	}
	_ = logger.Write(map[string]any{
		"event": "cache_swept", "level": "info",
		"removed_entries": report.RemovedEntries, "removed_bytes": report.RemovedBytes,
		"removed_namespaces": report.RemovedNamespaces,
		"remaining_entries":  report.RemainingEntries, "remaining_bytes": report.RemainingBytes,
	})
}

func serveDaemon(ctx context.Context, requestedNamespace string, streams IO) error {
	namespace, err := daemon.DefaultNamespace()
	if err != nil {
		return err
	}
	if requestedNamespace != "" && filepath.Clean(requestedNamespace) != filepath.Clean(namespace.Root) {
		return errors.New("requested daemon namespace does not match this executable build")
	}
	if err := namespace.Prepare(); err != nil {
		return err
	}
	userConfig, err := config.LoadUser()
	if err != nil {
		return err
	}
	logger, err := daemon.OpenLoggerWithLevel(namespace.LogPath, 0, userConfig.LogLevel)
	if err != nil {
		return err
	}
	defer func() { _ = logger.Close() }()
	sessions := service.NewSessionServiceWithOptions(service.ServiceOptions{
		MaxWorkers: userConfig.MaxWorkers, MaxWorkerAge: time.Duration(userConfig.WorkerMaxAge),
		MemoryBudgetMB: userConfig.MemoryBudgetMB,
		Log: func(fields map[string]any) {
			fields["build_id"] = namespace.BuildID
			_ = logger.Write(fields)
		},
	})
	janitorCtx, stopJanitor := context.WithCancel(ctx)
	janitorDone := make(chan struct{})
	go func() {
		defer close(janitorDone)
		sourceTicker := time.NewTicker(time.Second)
		lifecycleTicker := time.NewTicker(5 * time.Second)
		retentionTicker := time.NewTicker(cacheRetentionInterval)
		defer sourceTicker.Stop()
		defer lifecycleTicker.Stop()
		defer retentionTicker.Stop()
		// The daemon is the only long-lived process, so it is what keeps the
		// cache bounded. Sweep on startup so a machine that has been
		// accumulating entries is reclaimed without waiting for the interval,
		// but respect the shared cadence so a restart loop cannot make every
		// start walk every namespace.
		sweepCache(janitorCtx, userConfig, logger, true)
		for {
			select {
			case <-janitorCtx.Done():
				return
			case <-retentionTicker.C:
				sweepCache(janitorCtx, userConfig, logger, false)
			case <-sourceTicker.C:
				updates, failures := sessions.ReconcileSources(janitorCtx)
				if len(updates) > 0 {
					_ = logger.Write(map[string]any{"event": "source_generations_advanced", "level": "info", "sessions": updates})
				}
				for sessionID, reconcileErr := range failures {
					_ = logger.Write(map[string]any{
						"event": "source_reconcile_error", "level": "error", "session": sessionID, "error": reconcileErr.Error(),
					})
				}
			case now := <-lifecycleTicker.C:
				removed, reconcileErr := sessions.Reconcile(now, 2*time.Second, 2*time.Minute)
				if reconcileErr != nil {
					_ = logger.Write(map[string]any{"event": "session_reconcile_error", "level": "error", "error": reconcileErr.Error()})
				} else if len(removed) > 0 {
					_ = logger.Write(map[string]any{"event": "sessions_evicted", "level": "info", "sessions": removed})
				}
			}
		}
	}()
	defer func() {
		stopJanitor()
		<-janitorDone
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		_ = sessions.Close(shutdownCtx)
		cancel()
	}()
	server := &daemon.Server{Namespace: namespace, Handler: sessions, Logger: logger}
	return server.Serve(ctx)
}

func compatibleClient(autoStart bool) (client.Client, error) {
	namespace, err := daemon.DefaultNamespace()
	if err != nil {
		return client.Client{}, err
	}
	result := client.Client{Namespace: namespace}
	if autoStart {
		result.Starter = client.ExecutableStarter("")
	}
	return result, nil
}

func resolveSessionID(ctx context.Context, root string, projectConfig config.Project) (string, error) {
	identity, err := projectidentity.Resolve(ctx, root)
	if err != nil {
		return "", err
	}
	godotExecutable, err := exec.LookPath(projectConfig.Godot)
	if err != nil {
		return "", fmt.Errorf("identify Godot executable: %w", err)
	}
	godotIdentity, err := projectidentity.ExecutableIdentity(godotExecutable)
	if err != nil {
		return "", fmt.Errorf("identify Godot executable: %w", err)
	}
	sessionConfig := projectConfig
	sessionConfig.Profiles = nil
	configuration, err := json.Marshal(sessionConfig)
	if err != nil {
		return "", fmt.Errorf("identify project configuration: %w", err)
	}
	key, err := projectidentity.NewSessionKey(
		identity,
		godotIdentity,
		projectidentity.ContentIdentity(configuration),
		version.BuildID(),
	)
	if err != nil {
		return "", err
	}
	return key.ID(), nil
}

func loadProjectConfiguration(root string) (config.Project, error) {
	userConfig, err := config.LoadUser()
	if err != nil {
		return config.Project{}, err
	}
	return config.LoadWithUser(root, userConfig)
}

func printJSON(writer io.Writer, data []byte) error {
	var value any
	if err := json.Unmarshal(data, &value); err != nil {
		return fmt.Errorf("decode daemon response: %w", err)
	}
	pretty, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(writer, string(pretty))
	return err
}

func projectRoot(explicit string) (string, error) {
	if explicit != "" {
		return canonicalProject(explicit)
	}
	directory, err := os.Getwd()
	if err != nil {
		return "", fmt.Errorf("current directory: %w", err)
	}
	for {
		if _, err := os.Stat(filepath.Join(directory, "project.godot")); err == nil {
			return canonicalProject(directory)
		}
		parent := filepath.Dir(directory)
		if parent == directory {
			return "", errors.New("no project.godot found; use --project")
		}
		directory = parent
	}
}

func canonicalProject(root string) (string, error) {
	absolute, err := filepath.Abs(root)
	if err != nil {
		return "", fmt.Errorf("project path: %w", err)
	}
	resolved, err := filepath.EvalSymlinks(absolute)
	if err != nil {
		return "", fmt.Errorf("project path: %w", err)
	}
	if _, err := os.Stat(filepath.Join(resolved, "project.godot")); err != nil {
		return "", fmt.Errorf("%s is not a Godot project: %w", resolved, err)
	}
	return resolved, nil
}

func newID() string {
	data := make([]byte, 12)
	if _, err := rand.Read(data); err != nil {
		return strings.Repeat("0", 24)
	}
	return hex.EncodeToString(data)
}

func versionString() string {
	return fmt.Sprintf("gdtest %s (%s)", version.Product, version.BuildID())
}

func usage(writer io.Writer) {
	_, _ = fmt.Fprintln(writer, "usage: gdtest <init|run|bench|list|profiles|config|watch|warm|doctor|cache|migrate|daemon> [options]")
}

func writeDiagnostic(writer io.Writer, prefix string, err error) {
	_, _ = fmt.Fprintln(writer, prefix, err)
}
