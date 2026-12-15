package app

import (
	"context"
	"errors"
	"fmt"

	"github.com/cafecito-games/gdtest/internal/discovery"
	"github.com/cafecito-games/gdtest/internal/model"
)

const (
	defaultBenchmarkWarmup     = 3
	defaultBenchmarkSamples    = 30
	defaultBenchmarkIterations = 1
)

func benchmarkListDefaults() model.BenchmarkListDefaults {
	return model.BenchmarkListDefaults{
		Warmup:     defaultBenchmarkWarmup,
		Samples:    defaultBenchmarkSamples,
		Iterations: defaultBenchmarkIterations,
	}
}

func listBenchmarks(ctx context.Context, options benchmarkOptions, streams IO) int {
	defaults := benchmarkListDefaults()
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
		document := model.NewBenchmarkListErrorDocument(
			errorGeneration, errorFingerprint, defaults, diagnostics,
		)
		if writeErr := writeBenchmarkListJSON(streams, document); writeErr != nil {
			writeDiagnostic(streams.Err, "gdtest:", writeErr)
		}
		return ExitError
	}

	if err := validateRequestID(options.requestID); err != nil {
		return fail("cli.invalid_request_id", 0, "", "", err)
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
	if options.compare != "" || options.writeBaseline != "" {
		return fail(
			"config.invalid", 0, "", "",
			errors.New("--list cannot be combined with --compare or --write-baseline"),
		)
	}

	root, err := projectRoot(options.project)
	if err != nil {
		return fail("config.invalid", 0, "", "", err)
	}
	projectConfig, err := loadProjectConfiguration(root)
	if err != nil {
		return fail("config.invalid", 0, "", root, err)
	}
	warnUnfollowedLinks(root, projectConfig, streams)

	manifest, err := discovery.DiscoverBenchmarks(root, discovery.BenchmarkOptions{
		Patterns:    projectConfig.Benchmarks,
		Exclude:     projectConfig.Exclude,
		LinkedRoots: projectConfig.LinkedRoots,
	})
	if err != nil {
		return fail("discovery.static", 0, "", root, err)
	}
	manifest, err = discovery.SelectBenchmarks(manifest, options.selectors, options.allowEmpty)
	if err != nil {
		return fail("selection.invalid", 0, manifest.ContentFingerprint, root, err)
	}
	benchmarkCount := 0
	for _, file := range manifest.Files {
		benchmarkCount += len(file.Benchmarks)
	}
	if benchmarkCount == 0 && !options.allowEmpty {
		return fail(
			"selection.invalid", 0, manifest.ContentFingerprint, root,
			errors.New("no benchmarks selected; use --allow-empty to accept an empty selection"),
		)
	}
	if err := ctx.Err(); err != nil {
		return ExitCanceled
	}

	if !options.json {
		for _, file := range manifest.Files {
			for _, item := range file.Benchmarks {
				if _, writeErr := fmt.Fprintln(streams.Out, item.ID); writeErr != nil {
					writeDiagnostic(streams.Err, "gdtest:", writeErr)
					return ExitError
				}
			}
		}
		return ExitOK
	}

	document, err := model.ProjectBenchmarkList(manifest.Files, 1, manifest.ContentFingerprint, defaults)
	if err != nil {
		return fail("discovery.error", 1, manifest.ContentFingerprint, root, err)
	}
	if err := writeBenchmarkListJSON(streams, document); err != nil {
		var encodeErr *listEncodeError
		if errors.As(err, &encodeErr) {
			fallback := model.NewBenchmarkListErrorDocument(
				1,
				manifest.ContentFingerprint,
				defaults,
				[]model.ListDiagnostic{{
					Code:    "list.output_too_large",
					Message: sanitizeListMessage(encodeErr.Error(), sanitizeListRoots(root, options.project)),
				}},
			)
			if fallbackErr := writeBenchmarkListJSON(streams, fallback); fallbackErr != nil {
				writeDiagnostic(streams.Err, "gdtest:", fallbackErr)
			}
			return ExitError
		}
		writeDiagnostic(streams.Err, "gdtest:", err)
		return ExitError
	}
	return ExitOK
}

func writeBenchmarkListJSON(streams IO, document model.BenchmarkListDocument) error {
	encoded, err := model.EncodeBenchmarkList(document)
	if err != nil {
		return &listEncodeError{err: err}
	}
	_, err = streams.Out.Write(encoded)
	return err
}
