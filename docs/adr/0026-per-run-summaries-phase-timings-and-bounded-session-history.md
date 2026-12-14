# ADR 0026: Per-run summaries, phase timings, bounded session history, and fail-closed historical rerun

- Status: accepted
- Date: 2026-12-14

## Context

Issues #52 and #53 delivered the compact runner, failure inspector, safe source
navigation, and the expanded **Explorer** workspace. Once developers run
multiple targeted and full-suite runs in a session, they need the expanded
**Summary** page to inspect per-run outcome breakdowns, wall-clock vs. parallel
case timings, CLI phase timings, and earlier runs from the same editor session
without losing earlier failure evidence when a later narrow rerun passes.

Implementing Summary and session history safely requires preserving five
invariants:

1. **Snapshot immutability and freeze timing**: In `gdtest run --json`, the
   `timings` record (`timings_ns`) is emitted immediately *after* the terminal
   `summary` record. Freezing a run prematurely on the first `summary` chunk
   would drop phase timings and final exit-code validation, whereas mutating a
   historical run when later events or newer runs arrive would corrupt earlier
   failure evidence.
2. **Bounded, project-scoped, ephemeral memory**: Captured stdout/stderr and
   per-run case lists can grow large over long editor sessions. Session history
   must never grow without bound, never leak across project switches, and never
   serialize captured logs or historical runs into shared `gdtest.json` or
   editor `ConfigFile` layout storage.
3. **Honest timings and exact-once retry accounting**: Parallel test execution
   naturally produces a combined sum of case durations greater than wall-clock
   elapsed time, and nested/daemon CLI phases can overlap. Missing CLI timing
   records must surface honestly as `Unavailable` rather than fabricating
   `0 ms`, and retried cases (`stale_retry` or duplicate terminal events) must
   not be double-counted.
4. **Clear distinction across non-passing terminal states**: `pass`, `fail`,
   `strict_violation`, `empty_affected`, `empty`, `stale`, `canceled`, `error`,
   and `incomplete` runs must remain visually and programmatically distinct,
   including explicit `not_executed` counts on partial or canceled runs.
5. **Fail-closed historical `Rerun selection`**: Targets recorded in an earlier
   run (case IDs, files, directories, canonical `--suite-id`s, or profiles) may
   have been deleted or renamed since that run. Rerunning a historical snapshot
   must pass through `UnsavedChangesDialog`, verify live discovery via
   `gdtest list --json --allow-empty`, refuse launch with an explicit mismatch
   explanation when any target is missing, and never fall back to `Run all`.

## Decision

### 1. Layered Summary module decomposition

Extend `feature: "editor"` in `.gdkit/architecture.json` while keeping every
script strictly typed, under 1,000 lines, and decoupled from `addons/gdtest`:

- **`model` layer** (`to_layers: ["model"]`):
  - `jsonl_stream_parser.gd` / `jsonl_stream_framing.gd`: Preserve all integer
    nanosecond keys from `timings.timings_ns`, distinguish explicit elapsed
    timings (`has_elapsed`, `elapsed_ns = -1` when absent) from summed case
    durations, reset timings on `stale_retry`, and mark finalized snapshots with
    `stream_finalized = true` only inside `finalize()`.
  - `run_history_formatter.gd`: Pure formatting (`µs` / `ms` / `s` and
    `Unavailable`), chronological CLI `timings_ns` phase projection with
    overlapping sub-phase detection, 9-way terminal status classification,
    numeric descending `Slowest tests` sorting, UTF-8 byte truncation, and
    snapshot size estimation.
  - `run_history_store.gd`: Immutable, bounded project-session run history
    store keyed by `request_id` (freeze-once guard) and monotonic `run_number`,
    deep-copying on both write and read. Enforces injectable `max_retained_runs`
    (default 25), `max_retained_bytes` (default 4 MiB), `max_case_output_bytes`
    (default 16 KiB), `max_run_output_bytes` (default 64 KiB), and
    `max_stderr_bytes` (default 16 KiB).
  - `editor_view_model.gd`: Owns `RunHistoryStore`, tracks active run scope
    metadata, freezes finalized terminal `CommandKind.RUN` snapshots once per
    `request_id`, clears history on `set_project_root()`, and keeps
    `save_layout_to_config()` strictly limited to layout preferences and
    `selected_profile_name`.
- **`bridge` layer** (`to_layers: ["model", "bridge"]`):
  - `summary_rerun_controller.gd`: Validates whether a frozen run has a
    runnable selection, dispatches live `gdtest list --json --allow-empty`
    preflight checks against the workspace, verifies every recorded target
    (exact stable case IDs, file, directory, `--suite-id`, or profile/selectors),
    emits `verified_rerun_ready` only when all targets match, and otherwise
    records an explicit mismatch banner on `RunHistoryStore`.
- **`ui` layer** (`to_layers: ["model", "ui"]`):
  - `summary_action_bar.gd`: Subheader (`Run summary / Session history`,
    `Explore tests`, primary accent `Rerun selection` / `Stop`).
  - `summary_recent_runs_rail.gd`: Scrollable newest-first `RECENT RUNS` rail
    with status glyphs and compact run subtitles.
  - `summary_tables_builder.gd` and `summary_view.gd`: Eyebrow + generation and
    status badges, KPI strip, proportional outcome meter, isolated run findings
    (reusing `RunDiagnosticsPanel.rebuild_from_snapshot()`), responsive
    two-column `Slowest tests` (proportional bars) and `Time by phase` tables,
    and `All results` table with inline historical `FailureInspectorPanel`
    drill-down (`bind_historical_case()`).

### 2. Freeze-once semantics and timing provenance

- While `CliBridge` streams live chunks, `build_snapshot()` sets
  `stream_finalized = false`. Once stdout/stderr pipes close and the child
  process exits, `JsonlStreamParser.finalize()` validates exit codes and marks
  `stream_finalized = true`, guaranteeing `timings_ns` and `stderr_tail` are
  present before `RunHistoryStore.freeze_run()` runs exactly once for that
  `request_id`.
- `extract_elapsed_timing()` reads `timings_ns.client_total` first, then
  explicit summary/stream duration fields, then `daemon_total` /
  `foreground_total`, returning `has_elapsed = false, elapsed_ns = -1` when no
  CLI timing data arrived. The UI renders `Unavailable` rather than `0 ms`.

### 3. Bounded memory and deterministic eviction

- Captured output entries are truncated cleanly at valid UTF-8 boundaries per
  case and across the run before the snapshot's UTF-8 byte footprint is
  estimated, preventing a single noisy test from starving retained run metadata.
- Whenever retained run count exceeds `max_retained_runs` or retained bytes
  exceed `max_retained_bytes`, oldest runs are popped from the tail until both
  limits hold (always retaining at least the newest run). If the currently
  selected run was evicted, selection advances to the newest retained run.

### 4. Fail-closed historical `Rerun selection`

- Invoking `request_rerun_historical_selection()` first triggers
  `UnsavedChangesDialog` when open editor files are dirty, then runs a live
  `gdtest list --json --allow-empty` preflight through `SummaryRerunController`.
- For case/failed/filtered runs with recorded `selected_case_ids`, every target
  ID is checked against the live catalog; for file, directory, suite, or
  profile runs, live discovery must succeed and match at least one case. Any
  missing, renamed, or empty target refuses launch, surfaces an inline mismatch
  banner with an `Explore tests` button, and never falls back to `Run all`.

## Consequences

- Developers can run a full suite, fix and rerun a single failing test, and
  still inspect the earlier full-suite failure details, Expected/Actual cards,
  source links, and captured output without losing evidence.
- Memory growth in long-running editor sessions is bounded deterministically
  and verified by regression tests for both run-count and byte-budget eviction.
- Missing CLI timing records, canceled/incomplete runs, strict policy
  violations, and empty-affected runs are surfaced honestly without fabricated
  timings or misleading success indicators.
- Historical reruns cannot silently execute stale or expanded scopes after
  tests, files, suites, or profiles are deleted or renamed.
