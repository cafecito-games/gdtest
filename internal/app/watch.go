package app

import (
	"context"
	"errors"
	"fmt"
	"io"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/cafecito-games/gdtest/internal/config"
	"github.com/cafecito-games/gdtest/internal/generation"
	"github.com/cafecito-games/gdtest/internal/model"
	"github.com/cafecito-games/gdtest/internal/reporter"
	"github.com/cafecito-games/gdtest/internal/selection"
	sourcewatch "github.com/cafecito-games/gdtest/internal/watch"
)

const (
	watchPollInterval       = 250 * time.Millisecond
	watchSettleInterval     = 50 * time.Millisecond
	watchMaxSettleDuration  = 250 * time.Millisecond
	reasonKindUnproven      = "unproven_changes"
	defaultUnprovenMessage  = "changed set could not be proven; running entire explicit scope"
	unstableScanMessage     = "project changed during reconciliation; running entire explicit scope"
	configRecoveryMessage   = "project configuration recovered after an error; running entire explicit scope"
	noTestsAffectedMessage  = "no tests were affected"
	watchMissingProjectCode = "watch.project_missing"
)

type watchCycleMetadata struct {
	watchMode          string
	scope              string
	previousGeneration uint64
	generation         uint64
	changedPaths       []string
	widened            bool
	wideningReason     string
	reasons            []reporter.StreamSelectionReason
	message            string
}

type watchCycleRefreshResult struct {
	changedPaths   []string
	snapshot       generation.Snapshot
	generation     uint64
	unproven       bool
	unprovenReason string
}

type watchCycleContext struct {
	watchMode      string
	unproven       bool
	unprovenReason string
	metadata       watchCycleMetadata
	started        bool
	emitStarted    func(watchCycleMetadata)
	refresh        func(context.Context) (watchCycleRefreshResult, error)
	activeSnapshot generation.Snapshot
}

func (contextState *watchCycleContext) ensureStarted(generationNumber uint64, message string) {
	if contextState == nil {
		return
	}
	if generationNumber > 0 {
		contextState.metadata.generation = generationNumber
	}
	if message != "" && contextState.metadata.message == "" {
		contextState.metadata.message = message
	}
	if contextState.started {
		return
	}
	contextState.started = true
	if contextState.emitStarted != nil {
		contextState.emitStarted(contextState.metadata)
	}
}

func validateWatchMode(mode string, affectedSet bool) (string, string, error) {
	if mode == "" {
		mode = reporter.WatchModeFull
	}
	switch mode {
	case reporter.WatchModeFull:
		return mode, "", nil
	case reporter.WatchModeAffected:
		if affectedSet {
			return "", "cli.conflicting_flags", errors.New("--watch-mode affected cannot be combined with static --affected")
		}
		return mode, "", nil
	default:
		return "", "cli.invalid_watch_mode", fmt.Errorf("watch mode %q must be full or affected", mode)
	}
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

	finishWatch := func(status string, exitCode int, cycles int, generationNumber uint64, message string, streamError *reporter.StreamError) int {
		_ = reporting.writeWatchRecord(streams.Out, reporter.StreamWatchFinished{
			Type:            reporter.StreamRecordWatchFinished,
			ProtocolVersion: model.ProtocolVersion,
			RequestID:       requestID,
			Completed:       true,
			Status:          status,
			ExitCode:        exitCode,
			Cycles:          cycles,
			Generation:      generationNumber,
			Message:         message,
			Error:           streamError,
		})
		return exitCode
	}
	failWatch := func(code string, cycles int, generationNumber uint64, root string, watchErr error) int {
		if errors.Is(watchErr, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
			return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycles, generationNumber, "watch canceled", nil)
		}
		writeDiagnostic(streams.Err, "gdtest: watch:", watchErr)
		sanitized := sanitizeListMessage(watchErr.Error(), sanitizeListRoots(root, options.project))
		return finishWatch(
			reporter.StreamStatusError,
			ExitError,
			cycles,
			generationNumber,
			sanitized,
			&reporter.StreamError{Code: code, Message: sanitized},
		)
	}

	watchMode, modeErrorCode, modeErr := validateWatchMode(options.watchMode, options.affectedSet)
	if modeErr != nil {
		writeDiagnostic(streams.Err, "gdtest:", modeErr)
		sanitized := sanitizeListMessage(modeErr.Error(), sanitizeListRoots("", options.project))
		return finishWatch(
			reporter.StreamStatusError,
			ExitError,
			0,
			0,
			sanitized,
			&reporter.StreamError{Code: modeErrorCode, Message: sanitized},
		)
	}
	options.watchMode = watchMode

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
		code := classifyWatchReconcileErrorCode(err)
		return failWatch(code, 0, 0, root, err)
	}

	emitCycleStarted := func(cycleNumber int, metadata watchCycleMetadata) {
		_ = reporting.writeWatchRecord(streams.Out, reporter.StreamWatchCycle{
			Type:               reporter.StreamRecordWatchCycleStarted,
			ProtocolVersion:    model.ProtocolVersion,
			RequestID:          requestID,
			Cycle:              cycleNumber,
			WatchMode:          metadata.watchMode,
			Scope:              metadata.scope,
			PreviousGeneration: metadata.previousGeneration,
			Generation:         metadata.generation,
			ChangedPaths:       slices.Clone(metadata.changedPaths),
			Widened:            metadata.widened,
			WideningReason:     metadata.wideningReason,
			Reasons:            cloneStreamSelectionReasons(metadata.reasons),
			Message:            metadata.message,
		})
		if !reporting.isStdoutJSONL() && watchMode == reporter.WatchModeAffected {
			writeWatchCycleHeader(streams.Err, cycleNumber, metadata)
		}
	}

	emitErrorCycle := func(
		cycleNumber int,
		previousGeneration uint64,
		generationNumber uint64,
		changedPaths []string,
		code string,
		message string,
	) {
		metadata := watchCycleMetadata{
			watchMode:          watchMode,
			scope:              watchErrorScope(watchMode),
			previousGeneration: previousGeneration,
			generation:         generationNumber,
			changedPaths:       slices.Clone(changedPaths),
			message:            message,
		}
		emitCycleStarted(cycleNumber, metadata)
		_ = reporting.writeStreamError(
			streams.Out,
			code,
			message,
			false,
			streamCorrelation{requestID: requestID, generation: generationNumber, cycle: cycleNumber},
		)
		exitCode := ExitError
		_ = reporting.writeWatchRecord(streams.Out, reporter.StreamWatchCycle{
			Type:               reporter.StreamRecordWatchCycleFinished,
			ProtocolVersion:    model.ProtocolVersion,
			RequestID:          requestID,
			Cycle:              cycleNumber,
			WatchMode:          metadata.watchMode,
			Scope:              metadata.scope,
			PreviousGeneration: metadata.previousGeneration,
			Generation:         metadata.generation,
			ChangedPaths:       slices.Clone(metadata.changedPaths),
			Completed:          true,
			Status:             reporter.StreamStatusError,
			ExitCode:           &exitCode,
			Message:            message,
		})
	}

	var accountedSnapshot generation.Snapshot
	var accountedGeneration uint64
	hasAccounted := false

	var lastCycleSnapshot generation.Snapshot
	var lastCycleGeneration uint64
	hasLastCycle := false

	unprovenChanges := false
	unprovenReason := ""
	lastErrorKey := ""
	nextCyclePending := false

	cycle := 1
	handleAffectedReconcileError := func(probe reconcileProbe) (sourcewatch.Result, bool, int, bool) {
		outcome := settleAffectedReconcileError(ctx, root, reconciler.Reconcile, probe, lastErrorKey)
		if errors.Is(outcome.err, context.Canceled) || errors.Is(outcome.err, context.DeadlineExceeded) || ctx.Err() != nil {
			return sourcewatch.Result{}, false, finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycle, current.Update.Generation, "watch canceled", nil), true
		}
		if errors.Is(outcome.err, sourcewatch.ErrProjectMissing) {
			cycle++
			sanitized := sanitizeListMessage(outcome.err.Error(), sanitizeListRoots(root, options.project))
			writeDiagnostic(streams.Err, "gdtest: watch:", outcome.err)
			emitErrorCycle(cycle, accountedGeneration, current.Update.Generation, nil, watchMissingProjectCode, sanitized)
			return sourcewatch.Result{}, false, finishWatch(
				reporter.StreamStatusError,
				ExitError,
				cycle,
				current.Update.Generation,
				sanitized,
				&reporter.StreamError{Code: watchMissingProjectCode, Message: sanitized},
			), true
		}
		if outcome.unstable {
			unprovenChanges = true
			unprovenReason = outcome.unstableReason
			return sourcewatch.Result{}, false, 0, false
		}
		if outcome.recovered {
			return outcome.result, true, 0, false
		}
		unprovenChanges = true
		unprovenReason = configRecoveryMessage
		if outcome.errorKey != lastErrorKey {
			lastErrorKey = outcome.errorKey
			cycle++
			code := classifyWatchReconcileErrorCode(outcome.err)
			sanitized := sanitizeListMessage(outcome.err.Error(), sanitizeListRoots(root, options.project))
			writeDiagnostic(streams.Err, "gdtest: watch:", outcome.err)
			emitErrorCycle(cycle, accountedGeneration, current.Update.Generation, nil, code, sanitized)
			_, _ = fmt.Fprintf(streams.Err, "gdtest: watching generation %d\n", current.Update.Generation)
		}
		return sourcewatch.Result{}, false, 0, false
	}

	for ; ; cycle++ {
		cycleSnapshot := current.Snapshot
		cycleOptions := options
		cycleOptions.requestID = requestID
		cycleOptions.controlManaged = true
		cycleOptions.watchCycle = cycle

		initialMetadata := watchCycleMetadata{
			watchMode:  watchMode,
			generation: current.Update.Generation,
		}
		cycleContext := &watchCycleContext{
			watchMode:      watchMode,
			activeSnapshot: cycleSnapshot,
			emitStarted: func(metadata watchCycleMetadata) {
				emitCycleStarted(cycle, metadata)
			},
		}

		if watchMode == reporter.WatchModeFull {
			initialMetadata.scope = reporter.WatchScopeFull
			if hasLastCycle {
				initialMetadata.previousGeneration = lastCycleGeneration
				initialMetadata.changedPaths = generation.ChangedPaths(lastCycleSnapshot, cycleSnapshot)
			}
		} else {
			if cycle == 1 || !hasAccounted {
				initialMetadata.scope = reporter.WatchScopeInitial
			} else {
				initialMetadata.previousGeneration = accountedGeneration
				changedPaths := computeAffectedWatchChanges(accountedSnapshot, lastCycleSnapshot, hasLastCycle, cycleSnapshot)
				initialMetadata.changedPaths = changedPaths
				if unprovenChanges || len(changedPaths) == 0 {
					reason := unprovenReason
					if reason == "" {
						reason = defaultUnprovenMessage
					}
					cycleContext.unproven = true
					cycleContext.unprovenReason = reason
					initialMetadata.scope = reporter.WatchScopeWidened
					initialMetadata.widened = true
					initialMetadata.wideningReason = reason
				} else {
					initialMetadata.scope = reporter.WatchScopeAffected
					cycleOptions.affectedSet = true
					cycleOptions.affected = changedPaths
				}
				cycleContext.refresh = func(refreshCtx context.Context) (watchCycleRefreshResult, error) {
					settled, settledUnproven, settledReason, refreshErr := settleReconcile(refreshCtx, reconciler, current)
					if refreshErr != nil {
						return watchCycleRefreshResult{}, refreshErr
					}
					current = settled
					refreshedPaths := computeAffectedWatchChanges(accountedSnapshot, lastCycleSnapshot, hasLastCycle, settled.Snapshot)
					refreshedUnproven := unprovenChanges || settledUnproven || len(refreshedPaths) == 0
					refreshedReason := unprovenReason
					if settledUnproven && settledReason != "" {
						refreshedReason = settledReason
					}
					if refreshedUnproven && refreshedReason == "" {
						refreshedReason = defaultUnprovenMessage
					}
					return watchCycleRefreshResult{
						changedPaths:   refreshedPaths,
						snapshot:       settled.Snapshot,
						generation:     settled.Update.Generation,
						unproven:       refreshedUnproven,
						unprovenReason: refreshedReason,
					}, nil
				}
			}
		}

		cycleContext.metadata = initialMetadata
		cycleOptions.watchContext = cycleContext

		outcome := runTestsWithOutcome(ctx, cycleOptions, streams)
		finalMetadata := cycleContext.metadata
		cycleGeneration := finalMetadata.generation
		if cycleGeneration == 0 {
			cycleGeneration = current.Update.Generation
		}
		if cycleGeneration == 0 {
			cycleGeneration = outcome.generation
		}
		finalMetadata.generation = cycleGeneration
		if outcome.message != "" && finalMetadata.message == "" {
			finalMetadata.message = outcome.message
		}
		if !cycleContext.started {
			cycleContext.ensureStarted(cycleGeneration, outcome.message)
		}

		cycleExitCode := outcome.exitCode
		_ = reporting.writeWatchRecord(streams.Out, reporter.StreamWatchCycle{
			Type:               reporter.StreamRecordWatchCycleFinished,
			ProtocolVersion:    model.ProtocolVersion,
			RequestID:          requestID,
			Cycle:              cycle,
			WatchMode:          finalMetadata.watchMode,
			Scope:              finalMetadata.scope,
			PreviousGeneration: finalMetadata.previousGeneration,
			Generation:         cycleGeneration,
			ChangedPaths:       slices.Clone(finalMetadata.changedPaths),
			Widened:            finalMetadata.widened,
			WideningReason:     finalMetadata.wideningReason,
			Reasons:            cloneStreamSelectionReasons(finalMetadata.reasons),
			Completed:          true,
			Status:             outcome.status,
			ExitCode:           &cycleExitCode,
			RunID:              outcome.runID,
			Message:            finalMetadata.message,
		})

		if outcome.exitCode == ExitCanceled {
			return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycle, cycleGeneration, "watch canceled", nil)
		}

		lastCycleSnapshot = cycleContext.activeSnapshot
		lastCycleGeneration = cycleGeneration
		hasLastCycle = true

		if outcome.exitCode == ExitError {
			if watchMode == reporter.WatchModeFull || cycle == 1 || !hasAccounted {
				return finishWatch(reporter.StreamStatusError, ExitError, cycle, cycleGeneration, outcome.message, outcome.streamErr)
			}
			// Preserve accountedSnapshot so edits made while broken are never
			// skipped once the project recovers.
			if outcome.streamErr != nil && outcome.streamErr.Code == "generation.stale" {
				unprovenChanges = true
				unprovenReason = unstableScanMessage
			}
		} else {
			accountedSnapshot = cycleContext.activeSnapshot
			accountedGeneration = cycleGeneration
			hasAccounted = true
			unprovenChanges = false
			unprovenReason = ""
			lastErrorKey = ""
		}

		// Reconcile immediately after execution so edits made while the cycle was
		// running converge without waiting for an idle tick or losing changes.
		nextCyclePending = false
		if watchMode == reporter.WatchModeAffected {
			postCheck, postErr := reconciler.Reconcile(ctx, sourcewatch.Periodic)
			switch {
			case postErr == nil && postCheck.Update.Generation > current.Update.Generation:
				settled, settledUnproven, settledReason, settleErr := settleReconcile(ctx, reconciler, postCheck)
				switch {
				case settleErr == nil:
					current = settled
					if settledUnproven {
						unprovenChanges = true
						unprovenReason = settledReason
					}
					nextCyclePending = true
				case errors.Is(settleErr, context.Canceled) || errors.Is(ctx.Err(), context.Canceled):
					return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycle, cycleGeneration, "watch canceled", nil)
				case errors.Is(settleErr, sourcewatch.ErrProjectMissing):
					cycle++
					sanitized := sanitizeListMessage(settleErr.Error(), sanitizeListRoots(root, options.project))
					writeDiagnostic(streams.Err, "gdtest: watch:", settleErr)
					emitErrorCycle(cycle, accountedGeneration, current.Update.Generation, nil, watchMissingProjectCode, sanitized)
					return finishWatch(
						reporter.StreamStatusError,
						ExitError,
						cycle,
						current.Update.Generation,
						sanitized,
						&reporter.StreamError{Code: watchMissingProjectCode, Message: sanitized},
					)
				case errors.Is(settleErr, sourcewatch.ErrUnstableScan):
					unprovenChanges = true
					unprovenReason = unstableScanMessage
				default:
					unprovenChanges = true
					unprovenReason = configRecoveryMessage
				}
			case errors.Is(postErr, context.Canceled) || errors.Is(ctx.Err(), context.Canceled):
				return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycle, cycleGeneration, "watch canceled", nil)
			case errors.Is(postErr, sourcewatch.ErrProjectMissing):
				cycle++
				sanitized := sanitizeListMessage(postErr.Error(), sanitizeListRoots(root, options.project))
				writeDiagnostic(streams.Err, "gdtest: watch:", postErr)
				emitErrorCycle(cycle, accountedGeneration, current.Update.Generation, nil, watchMissingProjectCode, sanitized)
				return finishWatch(
					reporter.StreamStatusError,
					ExitError,
					cycle,
					current.Update.Generation,
					sanitized,
					&reporter.StreamError{Code: watchMissingProjectCode, Message: sanitized},
				)
			case errors.Is(postErr, sourcewatch.ErrUnstableScan):
				unprovenChanges = true
				unprovenReason = unstableScanMessage
			}
		}

		if nextCyclePending {
			continue
		}

		_, _ = fmt.Fprintf(streams.Err, "gdtest: watching generation %d\n", current.Update.Generation)
		ticker := time.NewTicker(watchPollInterval)
		changed := false
		for !changed {
			select {
			case <-ctx.Done():
				ticker.Stop()
				return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycle, current.Update.Generation, "watch canceled", nil)
			case <-ticker.C:
				var probe reconcileProbe
				if watchMode == reporter.WatchModeAffected {
					probe = probeReconcile(ctx, root, reconciler.Reconcile)
				} else {
					reconcileResult, reconcileError := reconciler.Reconcile(ctx, sourcewatch.Periodic)
					probe = reconcileProbe{result: reconcileResult, err: reconcileError}
				}
				result := probe.result
				if probe.err != nil {
					if errors.Is(probe.err, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
						ticker.Stop()
						return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycle, current.Update.Generation, "watch canceled", nil)
					}
					if errors.Is(probe.err, sourcewatch.ErrProjectMissing) {
						ticker.Stop()
						cycle++
						sanitized := sanitizeListMessage(probe.err.Error(), sanitizeListRoots(root, options.project))
						writeDiagnostic(streams.Err, "gdtest: watch:", probe.err)
						emitErrorCycle(cycle, accountedGeneration, current.Update.Generation, nil, watchMissingProjectCode, sanitized)
						return finishWatch(
							reporter.StreamStatusError,
							ExitError,
							cycle,
							current.Update.Generation,
							sanitized,
							&reporter.StreamError{Code: watchMissingProjectCode, Message: sanitized},
						)
					}
					if watchMode == reporter.WatchModeFull {
						ticker.Stop()
						return failWatch(classifyWatchReconcileErrorCode(probe.err), cycle, current.Update.Generation, root, probe.err)
					}
					if errors.Is(probe.err, sourcewatch.ErrUnstableScan) {
						unprovenChanges = true
						unprovenReason = unstableScanMessage
						continue
					}
					recoveredResult, recovered, exitCode, finished := handleAffectedReconcileError(probe)
					if finished {
						ticker.Stop()
						return exitCode
					}
					if !recovered {
						continue
					}
					result = recoveredResult
				}

				if result.Update.Generation > current.Update.Generation || (watchMode == reporter.WatchModeAffected && lastErrorKey != "") {
					settled, settledUnproven, settledReason, settleErr := settleReconcile(ctx, reconciler, result)
					if settleErr != nil {
						if errors.Is(settleErr, context.Canceled) || errors.Is(ctx.Err(), context.Canceled) {
							ticker.Stop()
							return finishWatch(reporter.StreamStatusCanceled, ExitCanceled, cycle, current.Update.Generation, "watch canceled", nil)
						}
						if errors.Is(settleErr, sourcewatch.ErrProjectMissing) {
							ticker.Stop()
							cycle++
							sanitized := sanitizeListMessage(settleErr.Error(), sanitizeListRoots(root, options.project))
							writeDiagnostic(streams.Err, "gdtest: watch:", settleErr)
							emitErrorCycle(cycle, accountedGeneration, current.Update.Generation, nil, watchMissingProjectCode, sanitized)
							return finishWatch(
								reporter.StreamStatusError,
								ExitError,
								cycle,
								current.Update.Generation,
								sanitized,
								&reporter.StreamError{Code: watchMissingProjectCode, Message: sanitized},
							)
						}
						if watchMode == reporter.WatchModeFull {
							ticker.Stop()
							return failWatch(classifyWatchReconcileErrorCode(settleErr), cycle, current.Update.Generation, root, settleErr)
						}
						if errors.Is(settleErr, sourcewatch.ErrUnstableScan) {
							unprovenChanges = true
							unprovenReason = unstableScanMessage
							continue
						}
						recoveredResult, recovered, exitCode, finished := handleAffectedReconcileError(reconcileProbe{
							err:    settleErr,
							stable: false,
						})
						if finished {
							ticker.Stop()
							return exitCode
						}
						if !recovered {
							continue
						}
						settled = recoveredResult
					}
					current = settled
					if settledUnproven {
						unprovenChanges = true
						unprovenReason = settledReason
					}
					lastErrorKey = ""
					changed = true
				}
			}
		}
		ticker.Stop()
	}
}

func settleReconcile(
	ctx context.Context,
	reconciler *sourcewatch.Reconciler,
	initial sourcewatch.Result,
) (sourcewatch.Result, bool, string, error) {
	latest := initial
	unproven := false
	unprovenReason := ""
	deadline := time.Now().Add(watchMaxSettleDuration)

	for time.Now().Before(deadline) {
		remaining := time.Until(deadline)
		waitDuration := min(watchSettleInterval, remaining)
		timer := time.NewTimer(waitDuration)
		select {
		case <-ctx.Done():
			timer.Stop()
			return sourcewatch.Result{}, unproven, unprovenReason, ctx.Err()
		case <-timer.C:
		}
		next, err := reconciler.Reconcile(ctx, sourcewatch.Periodic)
		if err != nil {
			if errors.Is(err, sourcewatch.ErrUnstableScan) {
				unproven = true
				unprovenReason = unstableScanMessage
				continue
			}
			return sourcewatch.Result{}, unproven, unprovenReason, err
		}
		if next.Update.Generation == latest.Update.Generation {
			return latest, unproven, unprovenReason, nil
		}
		latest = next
	}
	return latest, unproven, unprovenReason, nil
}

type reconcileFunc func(context.Context, sourcewatch.Trigger) (sourcewatch.Result, error)

type configurationDigest struct {
	revision  string
	errorText string
}

type reconcileProbe struct {
	result   sourcewatch.Result
	err      error
	errorKey string
	stable   bool
}

type affectedReconcileOutcome struct {
	recovered      bool
	result         sourcewatch.Result
	unstable       bool
	unstableReason string
	errorKey       string
	err            error
}

func readConfigurationDigest(root string) configurationDigest {
	snapshot, err := config.ReadProjectFile(root)
	if err != nil {
		return configurationDigest{errorText: err.Error()}
	}
	return configurationDigest{revision: snapshot.Revision}
}

func formatReconcileErrorKey(reconcileError error, digest configurationDigest) string {
	if digest.errorText != "" {
		return reconcileError.Error() + "\x00err:" + digest.errorText
	}
	return reconcileError.Error() + "\x00rev:" + digest.revision
}

// probeReconcile brackets reconciliation with project configuration digests so
// a concurrent write to gdtest.json cannot pair a stale error with newer bytes.
func probeReconcile(
	ctx context.Context,
	root string,
	reconcile reconcileFunc,
) reconcileProbe {
	before := readConfigurationDigest(root)
	result, err := reconcile(ctx, sourcewatch.Periodic)
	if err == nil {
		return reconcileProbe{result: result, stable: true}
	}
	after := readConfigurationDigest(root)
	if before != after {
		return reconcileProbe{err: err, stable: false}
	}
	return reconcileProbe{
		err:      err,
		errorKey: formatReconcileErrorKey(err, after),
		stable:   true,
	}
}

// settleAffectedReconcileError confirms that a new reconcile error persists
// across two matching stable probes before emitting an error cycle, preventing
// transient non-atomic writes or concurrent recovery writes from emitting
// spurious diagnostics.
func settleAffectedReconcileError(
	ctx context.Context,
	root string,
	reconcile reconcileFunc,
	initial reconcileProbe,
	lastErrorKey string,
) affectedReconcileOutcome {
	if err := ctx.Err(); err != nil {
		return affectedReconcileOutcome{err: err}
	}
	if initial.stable && initial.errorKey != "" && initial.errorKey == lastErrorKey {
		return affectedReconcileOutcome{
			errorKey: initial.errorKey,
			err:      initial.err,
		}
	}

	confirmedKey := ""
	if initial.stable {
		confirmedKey = initial.errorKey
	}

	deadline := time.Now().Add(watchMaxSettleDuration)
	for {
		remaining := time.Until(deadline)
		if remaining <= 0 {
			return affectedReconcileOutcome{
				unstable:       true,
				unstableReason: configRecoveryMessage,
			}
		}
		waitDuration := min(watchSettleInterval, remaining)
		timer := time.NewTimer(waitDuration)
		select {
		case <-ctx.Done():
			timer.Stop()
			return affectedReconcileOutcome{err: ctx.Err()}
		case <-timer.C:
		}

		next := probeReconcile(ctx, root, reconcile)
		if err := ctx.Err(); err != nil {
			return affectedReconcileOutcome{err: err}
		}
		if next.err == nil {
			return affectedReconcileOutcome{
				recovered: true,
				result:    next.result,
			}
		}
		if errors.Is(next.err, context.Canceled) || errors.Is(next.err, context.DeadlineExceeded) {
			return affectedReconcileOutcome{err: next.err}
		}
		if errors.Is(next.err, sourcewatch.ErrProjectMissing) {
			return affectedReconcileOutcome{err: next.err}
		}
		if errors.Is(next.err, sourcewatch.ErrUnstableScan) {
			return affectedReconcileOutcome{
				unstable:       true,
				unstableReason: unstableScanMessage,
			}
		}
		if !next.stable {
			confirmedKey = ""
			continue
		}
		if next.errorKey != "" && next.errorKey == lastErrorKey {
			return affectedReconcileOutcome{
				errorKey: next.errorKey,
				err:      next.err,
			}
		}
		if confirmedKey != "" && next.errorKey == confirmedKey {
			return affectedReconcileOutcome{
				errorKey: next.errorKey,
				err:      next.err,
			}
		}
		confirmedKey = next.errorKey
	}
}

func computeAffectedWatchChanges(
	accounted generation.Snapshot,
	lastCycle generation.Snapshot,
	hasLastCycle bool,
	current generation.Snapshot,
) []string {
	primary := generation.ChangedPaths(accounted, current)
	if !hasLastCycle {
		return primary
	}
	secondary := generation.ChangedPaths(lastCycle, current)
	if len(secondary) == 0 {
		return primary
	}
	unique := make(map[string]struct{}, len(primary)+len(secondary))
	for _, name := range primary {
		unique[name] = struct{}{}
	}
	for _, name := range secondary {
		unique[name] = struct{}{}
	}
	combined := make([]string, 0, len(unique))
	for name := range unique {
		combined = append(combined, name)
	}
	sort.Strings(combined)
	return combined
}

func classifyWatchReconcileErrorCode(err error) string {
	if errors.Is(err, sourcewatch.ErrProjectMissing) {
		return watchMissingProjectCode
	}
	if err != nil {
		message := err.Error()
		if strings.Contains(message, config.Filename) || strings.Contains(message, "linked_roots") || strings.Contains(message, "configuration") {
			return "config.invalid"
		}
	}
	return "watch.reconcile"
}

func watchErrorScope(watchMode string) string {
	if watchMode == reporter.WatchModeAffected {
		return reporter.WatchScopeWidened
	}
	return reporter.WatchScopeFull
}

func resolveWatchCycleSelectionMetadata(
	contextState *watchCycleContext,
	selectedFiles []model.DiscoveryFile,
	selectionReasons []selection.Reason,
	affectedActive bool,
	generationNumber uint64,
) {
	if contextState == nil {
		return
	}
	if generationNumber > 0 {
		contextState.metadata.generation = generationNumber
	}
	if contextState.watchMode != reporter.WatchModeAffected || contextState.metadata.scope == reporter.WatchScopeInitial {
		return
	}
	if contextState.unproven {
		reason := contextState.unprovenReason
		if reason == "" {
			reason = defaultUnprovenMessage
		}
		contextState.metadata.scope = reporter.WatchScopeWidened
		contextState.metadata.widened = true
		contextState.metadata.wideningReason = reason
		contextState.metadata.reasons = buildUnprovenSelectionReasons(selectedFiles, reason)
		contextState.metadata.message = ""
		return
	}
	if !affectedActive {
		return
	}
	if len(selectedFiles) == 0 {
		contextState.metadata.scope = reporter.WatchScopeEmpty
		contextState.metadata.widened = false
		contextState.metadata.wideningReason = ""
		contextState.metadata.reasons = nil
		contextState.metadata.message = noTestsAffectedMessage
		return
	}

	reasons, widened, wideningReason := summarizeWatchSelectionReasons(selectedFiles, selectionReasons)
	contextState.metadata.reasons = reasons
	contextState.metadata.widened = widened
	contextState.metadata.wideningReason = wideningReason
	contextState.metadata.message = ""
	if widened {
		contextState.metadata.scope = reporter.WatchScopeWidened
	} else {
		contextState.metadata.scope = reporter.WatchScopeAffected
	}
}

func buildUnprovenSelectionReasons(selectedFiles []model.DiscoveryFile, message string) []reporter.StreamSelectionReason {
	if len(selectedFiles) == 0 {
		return nil
	}
	files := make([]string, 0, len(selectedFiles))
	seen := make(map[string]struct{}, len(selectedFiles))
	for _, file := range selectedFiles {
		normalized := model.NormalizeSelectorPath(file.Path)
		if _, duplicate := seen[normalized]; duplicate {
			continue
		}
		seen[normalized] = struct{}{}
		files = append(files, normalized)
	}
	sort.Strings(files)
	reasons := make([]reporter.StreamSelectionReason, len(files))
	for index, filename := range files {
		reasons[index] = reporter.StreamSelectionReason{
			File:    filename,
			Kind:    reasonKindUnproven,
			Message: message,
		}
	}
	return reasons
}

func summarizeWatchSelectionReasons(
	selectedFiles []model.DiscoveryFile,
	rawReasons []selection.Reason,
) ([]reporter.StreamSelectionReason, bool, string) {
	allowed := make(map[string]struct{}, len(selectedFiles))
	for _, file := range selectedFiles {
		allowed[model.NormalizeSelectorPath(file.Path)] = struct{}{}
	}

	type reasonKey struct {
		file    string
		kind    string
		changed string
		chain   string
	}
	seen := make(map[reasonKey]struct{}, len(rawReasons))
	result := make([]reporter.StreamSelectionReason, 0, len(selectedFiles))
	globalWidening := ""
	dynamicWidening := ""

	for _, reason := range rawReasons {
		filePath := model.NormalizeSelectorPath(reason.File)
		if _, retained := allowed[filePath]; !retained {
			continue
		}
		key := reasonKey{
			file:    filePath,
			kind:    string(reason.Kind),
			changed: reason.Changed,
			chain:   strings.Join(reason.Chain, "\x00"),
		}
		if _, duplicate := seen[key]; duplicate {
			continue
		}
		seen[key] = struct{}{}
		result = append(result, reporter.StreamSelectionReason{
			File:    filePath,
			Kind:    string(reason.Kind),
			Changed: reason.Changed,
			Chain:   slices.Clone(reason.Chain),
			Message: reason.Message,
		})
		if reason.Kind == selection.ReasonGlobalInput && globalWidening == "" {
			globalWidening = reason.Message
		}
		if reason.Kind == selection.ReasonDynamicDependency && dynamicWidening == "" {
			dynamicWidening = reason.Message
		}
	}

	sort.SliceStable(result, func(left, right int) bool {
		if result[left].File != result[right].File {
			return result[left].File < result[right].File
		}
		if result[left].Changed != result[right].Changed {
			return result[left].Changed < result[right].Changed
		}
		if result[left].Kind != result[right].Kind {
			return result[left].Kind < result[right].Kind
		}
		return result[left].Message < result[right].Message
	})

	if globalWidening != "" {
		return result, true, globalWidening
	}
	if dynamicWidening != "" {
		return result, true, dynamicWidening
	}
	return result, false, ""
}

func cloneStreamSelectionReasons(reasons []reporter.StreamSelectionReason) []reporter.StreamSelectionReason {
	if len(reasons) == 0 {
		return nil
	}
	cloned := make([]reporter.StreamSelectionReason, len(reasons))
	for index, reason := range reasons {
		reason.Chain = slices.Clone(reason.Chain)
		cloned[index] = reason
	}
	return cloned
}

func writeWatchCycleHeader(writer io.Writer, cycle int, metadata watchCycleMetadata) {
	if writer == nil {
		return
	}
	details := make([]string, 0, 4)
	details = append(details, fmt.Sprintf("mode=%s", metadata.watchMode))
	if metadata.scope != "" {
		details = append(details, fmt.Sprintf("scope=%s", metadata.scope))
	}
	if metadata.generation > 0 {
		details = append(details, fmt.Sprintf("generation=%d", metadata.generation))
	}
	if len(metadata.changedPaths) > 0 {
		details = append(details, "changed="+strings.Join(metadata.changedPaths, ","))
	}
	line := fmt.Sprintf("gdtest: watch cycle %d (%s)", cycle, strings.Join(details, ", "))
	switch {
	case metadata.widened && metadata.wideningReason != "":
		line += ": " + metadata.wideningReason
	case metadata.message != "":
		line += ": " + metadata.message
	}
	_, _ = fmt.Fprintln(writer, line)
}

func refreshAffectedWatchOptions(ctx context.Context, options *runOptions) error {
	if options == nil || options.watchContext == nil || options.watchContext.refresh == nil {
		return nil
	}
	refreshed, err := options.watchContext.refresh(ctx)
	if err != nil {
		return err
	}
	options.watchContext.activeSnapshot = refreshed.snapshot
	options.watchContext.metadata.generation = refreshed.generation
	options.watchContext.metadata.changedPaths = slices.Clone(refreshed.changedPaths)
	options.watchContext.unproven = refreshed.unproven
	options.watchContext.unprovenReason = refreshed.unprovenReason
	if refreshed.unproven {
		options.affectedSet = false
		options.affected = nil
		options.watchContext.metadata.scope = reporter.WatchScopeWidened
		options.watchContext.metadata.widened = true
		options.watchContext.metadata.wideningReason = refreshed.unprovenReason
	} else {
		options.affectedSet = true
		options.affected = slices.Clone(refreshed.changedPaths)
		options.watchContext.metadata.scope = reporter.WatchScopeAffected
		options.watchContext.metadata.widened = false
		options.watchContext.metadata.wideningReason = ""
	}
	return nil
}
