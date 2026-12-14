# ADR 0021: Reconciled affected-test watch cycles

- Status: accepted
- Date: 2026-12-14

## Context

`gdtest watch` previously repeated its original command options whenever a
reconciled generation advanced. Passing a static `--affected <paths...>` list
to `gdtest watch` cannot describe the files edited on each subsequent save: on
a large project, watch either re-runs every test on every save or re-runs an
increasingly stale static file list.

Editor integrations and developers using `gdtest watch` need an explicit
affected watch mode that:

1. Narrows leaf edits to their direct and transitive dependents while preserving
   the user's explicit selectors, suites, tags, profile, and focus policy.
2. Widens conservatively within that explicit scope whenever a global input,
   unresolved dynamic load, deleted runtime script, or unproven change set
   occurs — preferring false positives to false negatives.
3. Never relies on lossy OS filesystem event queues as its source of truth,
   never drops edits made during execution or while a cycle is broken, and
   converges to the newest project state across rapid saves, renames, and
   deletions.
4. Reports per-cycle mode, scope, previous/current generation, changed paths,
   widening reasons, selection reasons, empty cycles, error cycles, and clean
   completion to both terminal and JSONL stream consumers without breaking
   existing `gdtest watch` callers or the daemon↔worker wire protocol.

## Decision

### 1. Explicit `--watch-mode full|affected` flag (default `full`)

- Add `--watch-mode` to `gdtest watch` with values `full` (default) and
  `affected`. Existing `gdtest watch` invocations keep their exact full-rerun
  behavior.
- Validate `--watch-mode` fail-closed before starting watch: unknown values
  exit `2` (`cli.invalid_watch_mode`), and combining `--watch-mode affected`
  with static `--affected` exits `2` (`cli.conflicting_flags`), emitting an
  authoritative `watch_finished` error record under `--json`.

### 2. Accounted-snapshot reconciliation and rapid-edit coalescing

- Add `generation.ChangedPaths(previous, current)` to extract sorted
  project-relative added, modified, and deleted (and therefore renamed =
  deleted + added) paths between any two content-proven `generation.Snapshot`
  values.
- Expose `Snapshot` on `watch.Result` and `Reconciler.Snapshot()` /
  `Reconciler.ChangedPaths(previous)` on `internal/watch.Reconciler` so callers
  obtain an atomic snapshot paired with each reconciled generation without
  adding OS-specific notification dependencies.
- Track two snapshots across watch cycles:
  - `accountedSnapshot` / `accountedGeneration`: the snapshot of the last cycle
    that completed cleanly without configuration, discovery, selection, or
    infrastructure errors (`ExitOK` or `ExitFailures`).
  - `lastCycleSnapshot`: the snapshot of the most recent cycle (even if it
    errored).
- On Cycle 1 (`scope: "initial"`), run the full explicit scope and establish
  `accountedSnapshot`.
- On Cycle 2+, compute `changedPaths` as the sorted union of
  `ChangedPaths(accountedSnapshot, current)` and
  `ChangedPaths(lastCycleSnapshot, current)`:
  - Edits made while a previous cycle failed discovery/config are preserved in
    `ChangedPaths(accountedSnapshot, current)` and can never be skipped once
    the project recovers.
  - Reverting a broken edit back to `accountedSnapshot`'s exact bytes is still
    detected via `ChangedPaths(lastCycleSnapshot, current)`.
- Coalesce rapid edit bursts using a bounded settle window (`50ms` settle
  interval, `250ms` maximum settle duration) that respects context
  cancellation, and immediately re-reconcile after each cycle completes so
  edits written during execution converge without waiting for an idle poll.
- If a daemon stale-generation retry fires mid-cycle in affected mode,
  re-reconcile and refresh `changedPaths` against `accountedSnapshot` before
  re-planning the retry so edits made mid-run are included in the retry plan.

### 3. Fail-closed conservative widening and error-cycle recovery

- Intersect affected files with the user's explicit scope through the existing
  `selection.Apply` + `projectmeta.Load` + `selection.SelectCompleted`
  pipeline; widening never escapes the explicit selectors, suites, tags, or
  profile.
- Classify every affected cycle unambiguously:
  - `initial`: Cycle 1 baseline of the explicit scope.
  - `affected`: narrowed to direct/transitive dependents without widening.
  - `widened`: widened conservatively for global inputs (`gdtest.json`,
    `project.godot`, `addons/gdtest/`, `class_name` scripts, autoloads,
    unknown deleted runtime files), unresolved dynamic loads within the
    explicit scope, or unproven changes (recovery from invalid `gdtest.json`
    or `watch.ErrUnstableScan`).
  - `empty`: proven zero affected tests within the explicit scope (`status:
    "empty"`, `exit_code: 0`); advances `accountedSnapshot` and keeps watch
    live.
- On invalid `gdtest.json` or discovery/selection errors during Cycle 2+ of
  affected watch, emit an explicit error cycle (`status: "error"`,
  `exit_code: 2`), never emit a false green cycle, deduplicate repeated
  identical broken-config polls by error+config digest, preserve
  `accountedSnapshot`, mark `unprovenChanges` when config reconciliation
  failed, and keep watch alive so the next valid edit recovers cleanly.
- On a disappeared project root (`watch.ErrProjectMissing`), emit an explicit
  error cycle (`code: "watch.project_missing"`, `status: "error"`,
  `exit_code: 2`) followed by `watch_finished` (`status: "error"`,
  `exit_code: 2`) so deleted worktrees never produce false green cycles or
  zombie watch processes.

### 4. Backward-compatible per-cycle stream reporting

- Extend `reporter.StreamWatchCycle` with optional `omitempty` fields on
  `watch_cycle_started` and `watch_cycle_finished`: `watch_mode`, `scope`,
  `previous_generation`, `changed_paths`, `widened`, `widening_reason`, and
  deduplicated file-level `reasons` (`file`, `kind`, `changed`, `chain`,
  `message`).
- Extend `reporter.WatchCycleReport` and `reporter.ConsumeWatchStream` to
  preserve all per-cycle fields while remaining 100% compatible with existing
  watch streams and golden fixtures.
- Print concise human-readable cycle scope/reason headers to `stderr` in
  terminal affected-watch mode while preserving `gdtest: watching generation N`
  readiness lines.
- Keep `protocol.Version` (`6`) and `daemon.ProtocolVersion` unchanged.

## Consequences

- Editors and CLI users can run `gdtest watch --watch-mode affected` for fast,
  content-proven incremental feedback with explicit per-cycle scope, reasons,
  widening diagnostics, empty cycles, and automatic recovery from temporary
  config or syntax errors.
- Default `gdtest watch` (`--watch-mode full`) and all existing stream
  consumers remain backward-compatible.
- No OS-specific watcher dependency is introduced; authoritative content-hash
  reconciliation remains the single source of truth across all platforms.
