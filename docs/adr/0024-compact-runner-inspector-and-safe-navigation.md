# ADR 0024: Compact editor runner, failure inspector, fail-closed source navigation, and prior-result reconciliation

- Status: accepted
- Date: 2026-12-14

## Context

Issue #51 established the asynchronous Godot 4.7 CLI process bridge (`CliBridge`),
incremental UTF-8 JSONL framing (`JsonlStreamParser`), request-scoped cancellation,
and unsaved-buffer confirmation. However, the compact bottom dock still showed only
a placeholder status card, could not browse discovered test files/cases or filter
failures, could not run targeted scopes (`Run file`, `Rerun failed`, `Run test`),
could not inspect structured assertion values (`expected`/`actual`), multi-failure
cases, captured output, or non-case errors, and could not navigate to failing
source lines in Godot's ScriptEditor.

Implementing these features safely in a Godot 4.7 editor plugin surfaced five
concrete invariants and engine behaviors:

1. **Wire event type alignment**: `gdtest run --json` emits `assertion_failed`
   (`model.EventAssertionFail`), while `JsonlStreamFraming` previously listed
   `"assertion_fail"`. Aligning the parser to `"assertion_failed"` is required for
   real failing runs to stream without failing closed as `stream.unknown_record`.
2. **Godot 4.7 `EditorInterface.edit_script` coordinates**: Empirical verification
   against Godot 4.7.2 (`EditorInterface.edit_script(script, line, column, true)`)
   confirmed that `edit_script` accepts **1-based `line`** (default `-1` when
   omitted) and **1-based `column`** (with `0` and `1` both landing at 0-based
   `CodeEdit` column `0`, `2` landing at column `1`, etc.). Passing 1-based
   coordinates from `gdtest` directly (with `-1` for missing line and `0` for
   missing column) places the caret on the exact assertion line and column.
3. **Fail-closed source path containment**: Streamed or discovered paths can be
   stale, deleted, malformed, non-scripts, or point outside the open project via
   `..` segments, absolute paths, URI schemes, or filesystem symlinks. Clicking a
   source link must never open a guessed file or escape the canonical project root.
4. **Scoped reruns and partial/canceled runs**: Running a narrower scope
   (`Run file`, `Rerun failed`, `Run test`) or canceling a run mid-flight must
   never wipe unrelated prior results or replace unfinished/previously failing
   cases with fake passes.
5. **Non-case failures and plain-text diagnostics**: Strict policy failures with
   zero failed test cases (`strict_fail`), discovery errors, lifecycle hook errors,
   and worker/infrastructure errors must remain prominently visible and actionable,
   and failure values/captured output must render strictly as plain text without
   BBCode interpretation and with bounded collapsible previews for long output.

## Decision

### 1. Layered editor module decomposition

Extend `feature: "editor"` in `.gdkit/architecture.json` while keeping each file
focused, strictly typed, and under 1,000 lines:

- **`model` layer** (`to_layers: ["model"]`):
  - `source_location_resolver.gd`: Pure canonical project-root containment,
    symlink-hop validation (`DirAccess.is_link` / `DirAccess.read_link`),
    `.gd` script verification, stable case ID validation, and Godot 4.7
    coordinate conversion.
  - `test_result_normalizer.gd`: Pure wire-value, failure, output, and
    worker/hook/discovery error classification helpers plus plain-text truncation.
  - `test_result_store.gd`: Authoritative catalog of discovered files/cases,
    scoped run tracking, pre-run backup/rollback for partial and canceled runs,
    exact-once per-request terminal case counting, focus policy state
    (`only_mode`, `focused_case_count`), and run-level diagnostic buckets.
- **`bridge` layer** (`to_layers: ["model", "bridge"]`):
  - `source_navigator.gd`: Re-validates locations through
    `SourceLocationResolver` immediately before loading a `Script` and calling
    `EditorInterface.edit_script(script, editor_line, editor_column, true)`
    (preventing TOCTOU deletion races), with injectable test overrides.
- **`ui` layer** (`to_layers: ["model", "ui"]`):
  - `compact_test_tree.gd`: Searchable (`Filter tests...`) and `Failed only`
    collapsible file/case `Tree` with distinct icon + text semantics for every
    status (`pending`, `pass`, `fail`, `skip`, `todo`, `void`, `canceled`,
    `error`, `stale`) plus dimmed `prior · ` tagging, selection and scroll
    preservation, and keyboard navigation (`Up`/`Down`/`Left`/`Right`,
    `Enter`/`Space`, `Ctrl+F`/`Cmd+F`/`/`, `Escape`).
  - `run_diagnostics_panel.gd`: Dedicated banners for strict policy failures
    (even with 0 failed cases), incomplete/canceled/stale runs, discovery errors,
    hook/lifecycle errors, and worker/runner errors with collapsible stderr tails.
  - `failure_inspector_panel.gd`: Selected case inspector displaying status,
    explicit `Prior` and `Focused` badges, duration, safe clickable or explicitly
    unavailable source locations, side-by-side Expected/Actual cards, stacked
    multi-failure cards, warnings, collapsible plain-text captured output (never
    `RichTextLabel` BBCode), and the scoped `[▶ Run test]` action.
  - `compact_runner_shell.gd`: Compact toolbar (`Run all`↔`Stop`, `Run file`,
    `Rerun failed`, focus policy indicator, scope label, icon+text outcome chips,
    duration, `Expand`), thin segmented proportional progress bar, and responsive
    split layout.

### 2. Fail-closed scoped dispatch

- Positional selectors are separated from CLI flags with `--` in `CliBridge`.
- `Run file`, `Rerun failed`, and `Run test` validate their exact target file or
  stable test IDs (`<file>::<suffix>`) before dispatching. Empty or invalid
  targets refuse to launch and **never** fall back to `Run all`.
- `Rerun failed` is disabled whenever the current failed case count is zero.
- On CLI readiness (`cli_ready == true`), the plugin triggers non-blocking
  background `gdtest list --json --allow-empty` and `gdtest config show --json`
  metadata syncs (neither executes test bodies) so the tree and focus policy
  indicator populate immediately.

### 3. Prior-result and cancellation integrity

- `TestResultStore.begin_run(...)` snapshots pre-run terminal outcomes for every
  case in the new run's target scope, marks targeted cases `pending`, and marks
  untouched terminal cases outside the scope as `is_prior = true`.
- Live events and terminal summaries are gated strictly by `active_request_id`,
  and each terminal `case_finished` is counted exact-once per request.
- When a run ends as `CANCELED`, `INCOMPLETE`, `ERROR`, or with `not_executed`
  entries, any targeted case that did not reach a terminal outcome restores its
  pre-run snapshot marked `is_prior = true` (preserving prior failure evidence)
  or falls back to `canceled`/`unrun` — never `pass`.

## Consequences

- Developers can run all tests, the active test file, only failing tests, or one
  selected case from the compact bottom dock while keeping Godot's ScriptEditor
  open above, jump directly to validated failure lines, and inspect multi-failure
  diagnostics, strict policy violations, and plain-text output safely.
- Every fail-closed rule (unsafe/deleted/symlink source paths, missing rerun IDs,
  strict policy with 0 failed cases, partial/canceled runs preserving prior
  failures, literal BBCode rendering, and real CLI fail → jump → fix → rerun
  failed → prior marking) is enforced continuously in `scripts/test-editor`.
