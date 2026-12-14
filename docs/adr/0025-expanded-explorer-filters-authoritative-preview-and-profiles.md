# ADR 0025: Expanded Explorer filters, authoritative CLI preview, revision-bound launch, and atomic profile saves

- Status: accepted
- Date: 2026-12-14

## Context

Issue #52 delivered the compact bottom-dock runner, structured `TestResultStore`,
failure inspector, and fail-closed source navigation. Developers working on
larger Godot projects also need the expanded **Explorer** workspace to narrow
tests by recursive directory, nested suite hierarchy, saved named profile,
tri-state tags (`Match any` / `Match all`), search query, and local `Failed only`
status — and to save portable filter combinations back into `gdtest.json` as
team-shareable profiles.

Implementing Explorer selection safely in the editor requires preserving four
invariants without re-implementing CLI selection semantics in GDScript:

1. **Single source of truth for CLI selection**: Tag inheritance across file and
   nested suites, profile ∩ CLI layer intersection, and `--suite-id` / recursive
   directory resolution are governed by `internal/selection`. Computing matching
   IDs locally in GDScript risks subtle drift from `gdtest run`.
2. **Debounce and out-of-order safety**: Rapid clicks across directory, suite,
   profile, and tri-state tag controls can overlap asynchronous `gdtest list
   --json` invocations. An older slow response arriving after a newer filter
   change must never overwrite the displayed matching count or case list, and
   preview refreshes must never cancel an active primary test run.
3. **Fail-closed revision and fingerprint binding**: Project files or
   `gdtest.json` profiles can change on disk between preview computation and
   clicking `Run M matching`. Launching blindly against stale preview IDs or
   silently falling back to `Run all` violates the fail-closed execution
   contract.
4. **Atomic, non-destructive profile persistence**: Saving a profile from the
   Explorer must persist only portable predicates (never transient `Failed only`
   or search state), require explicit user confirmation before overwriting an
   existing profile name, and preserve every unrelated setting in `gdtest.json`.

## Decision

### 1. Layered Explorer module decomposition

Extend `feature: "editor"` in `.gdkit/architecture.json` while keeping every
script strictly typed, under 1,000 lines, and decoupled from `addons/gdtest`:

- **`model` layer** (`to_layers: ["model"]`):
  - `explorer_catalog_projector.gd`: Pure recursive directory tree builder,
    suite picker disambiguation (`display_path (file_path)` when duplicate
    display names exist across files), project-wide tag counts, inherited vs.
    direct tag origin extraction from `list --json` suite stacks, profile name
    validation, portable selection export, and atomic config patch assembly.
  - `explorer_filter_model.gd`: Holds Explorer filter state (`selected_directory`,
    `selected_suite_id`, `selected_profile_name`, tri-state `_tag_states`,
    `tag_match_mode`, `sort_slowest_first`), monotonic `selector_revision`,
    authoritative preview IDs/fingerprints, and fail-closed `build_launch_plan()`
    validation.
  - `jsonl_stream_parser.gd` / `jsonl_stream_framing.gd`: Add `CommandKind.PROFILES`
    for strict `gdtest profiles --json` v1 document parsing and support
    `PackedStringArray` alongside `Array` in `Framing.to_variant_array`.
- **`bridge` layer** (`to_layers: ["model", "bridge"]`):
  - `cli_bridge.gd`: Add `list_profiles()` dispatching `gdtest profiles --json`
    as a non-primary background request (`is_primary_run = false`).
  - `explorer_controller.gd`: Owns preview debouncing (`120 ms` default,
    configurable for deterministic tests), cancels only superseded preview
    request IDs (never primary test runs), discards out-of-order preview
    responses via `selector_revision`, prepares fail-closed launch plans for
    matching subsets / entire directories / entire suites, and orchestrates the
    two-phase `gdtest config validate --patch` → `gdtest config apply --patch`
    profile save pipeline.
- **`ui` layer** (`to_layers: ["model", "ui"]`):
  - `explorer_action_bar.gd`: Top action bar (`Search tests or suites...`,
    `Failed only`, `Clear filters`, `▷ Run all N` / `Stop`, `[▷ Run M matching]`
    disabled on empty/stale/pending/errored preview) with responsive narrow-width
    layout.
  - `explorer_filter_rail.gd`: Left rail (`DIRECTORY`, `SUITE`, `PROFILE` +
    `Save profile...`, `TAGS` + `Match any`/`Match all` + tri-state tag rows)
    with right-click directory context menu distinguishing **Run entire
    directory** vs. **Run visible subset**.
  - `explorer_case_row_builder.gd` and `explorer_cases_view.gd`: Dynamic
    predicate heading, `Slowest first` toggle, subtitle metrics +
    profile-narrowing badge, changed-scope revision warning banner with
    `Refresh preview`, suite-grouped table with direct/inherited tag pills,
    `▷ Run shown` + suite context menu (**Run visible subset** vs. **Run entire
    suite**), per-case `▷` buttons, and empty-state reset.
  - `save_profile_dialog.gd`: Modal confirmation dialog showing portable
    predicates, transient-filter exclusion notice, explicit overwrite
    confirmation checkbox when replacing an existing profile name, and inline
    validation/apply error reporting.

### 2. Authoritative preview and revision-bound launch

- Every CLI-affecting filter change increments `selector_revision`, marks the
  preview pending (disabling `[▷ Run M matching]`), and schedules a debounced
  `gdtest list --json --allow-empty` with exact `--profile`, `--suite-id`,
  `--tag`, `--exclude-tag`, `--tag-match`, and positional directory arguments.
- Responses carry their dispatch `revision`, baseline discovery content
  fingerprint, and config fingerprint. Any response with
  `revision < selector_revision` or `revision < preview_applied_revision` is
  discarded immediately.
- Local status (`Failed only`) and search intersect the authoritative preview
  case IDs, deduplicating exact stable IDs.
- Before launching `Run M matching` or any visible subset (`Run shown` /
  directory visible subset), `build_launch_plan()` verifies that preview is not
  pending/errored, `preview_applied_revision == selector_revision`, discovery
  generation/content fingerprint and config fingerprint have not drifted, and
  every target case ID is a valid, present stable ID. Any mismatch blocks
  execution fail-closed, displays the changed-scope warning banner, and triggers
  an authoritative preview refresh rather than running stale or unfiltered tests.

### 3. Portable profile persistence and reload continuity

- Selected profile name persists per project through Godot's `_get_window_layout`
  / `_set_window_layout` (`gdtest_editor/selected_profile_name`) and triggers an
  authoritative preview on reload.
- Saving a profile validates the candidate patch with
  `gdtest config validate --json --patch <json>` and then applies it atomically
  via `gdtest config apply --json --patch <json>` including `expected_revision`.
  Unrelated top-level fields and existing sibling profiles in `gdtest.json` are
  preserved verbatim.

## Consequences

- Expanded Explorer matching counts and executed subsets match `gdtest list
  --json` and `gdtest run` identically across nested directories, disambiguated
  suites, inherited tags, and named profiles.
- Rapid filtering never displays stale counts or cancels active test runs,
  changed-scope drift never silently executes stale selections, and profile
  saves cannot accidentally overwrite existing profiles or clobber unrelated
  `gdtest.json` configuration.
- Both deterministic unit/state-machine checks and real `gdtest` + Godot 4.7
  integration checks in `scripts/test-editor` continuously verify every contract.
