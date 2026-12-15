# ADR 0028: Editor Settings Ownership Separation, Minimal Patching, Validation, and Draft Preservation

- Status: accepted
- Date: 2026-12-14

## Context

The optional Godot 4.7 editor plugin (`addons/gdtest_editor/`) hosts a Settings
page inside the expanded workspace for inspecting and editing project
configuration (`gdtest.json`), viewing user-level policy, and understanding
editor-local preferences. Implementing a naive JSON form editor introduces five
correctness hazards:

1. **Spurious file creation and config flattening**: Opening Settings in a
   default-only project without `gdtest.json` must never create `gdtest.json`
   on disk, and changing one setting (such as `jobs`) must never write resolved
   user or built-in defaults into `gdtest.json` or delete unrelated advanced
   fields (`profiles`, `test_doubles`).
2. **Ownership leakage**: Machine-wide user configuration (`config.json`,
   including daemon caps and cache retention) is read-only from a project
   context, editor-local layout preferences (`layout_mode`,
   `selected_profile_name`, split offsets) live strictly in Godot's window
   layout config, and run-only flags (`isolation`, `--fail-on-*`, benchmark
   samples) belong to run controls rather than `gdtest.json`.
3. **Divergent client-side validation**: Re-implementing Go duration, path,
   pattern, and enum validation rules in GDScript risks drift from the strict
   `internal/config` loader.
4. **Silent concurrent overwrites and repair destruction**: External edits to
   `gdtest.json` or malformed on-disk JSON must fail closed rather than
   clobbering external changes or overwriting a broken file with defaults.
5. **Lost editor drafts**: Switching between Explorer, Summary, Benchmarks,
   Settings, and the compact dock — or encountering a temporary CLI failure or
   revision conflict — must not discard the user's unsaved form edits.

## Decision

Implement the Settings page across isolated `settings_*` modules strictly
following `.gdkit/architecture.json` (`model ← bridge ← plugin`,
`model ← ui ← plugin`):

1. **Pure state & minimal-patch model (`settings_model.gd`, `settings_schema_helper.gd`)**:
   - Maintain the loaded snapshot (`loaded_revision`, `project_file_exists`,
     `effective`, `sources`, `project_overrides`, read-only `user`, `profiles`,
     `test_doubles`, and `schema`) separately from the user's unsaved draft
     (`draft_set`, `draft_reset`, `draft_raw_inputs`, monotonic
     `draft_revision`).
   - Persist `SettingsModel` on the shared `EditorViewModel` so unsaved draft
     state, selected ownership tab, and inline diagnostics survive view
     switches (`Explorer ↔ Summary ↔ Benchmarks ↔ Settings ↔ Compact`) until
     explicitly applied, reverted, or reloaded.
   - Express edits strictly as minimal project-only patches
     (`{"expected_revision": ..., "set": {...}, "reset": [...]}`) containing
     only fields explicitly edited or reset by the user. Resetting an override
     emits `"reset": ["<key>"]` rather than copying resolved user or built-in
     defaults into `"set"`. Untouched `profiles` and `test_doubles` remain
     verbatim on disk.
   - Keep `jobs = 0` distinct between inherited default (`Default`) and explicit
     override (`Project`), documenting its automatic concurrency semantics
     bounded by the read-only user `max_workers` limit.

2. **Debounced CLI validation and fail-closed apply (`settings_controller.gd`)**:
   - Load effective settings via read-only `gdtest config show --json` without
     passing an artificial `--godot` invocation override unless explicitly
     requested (`CliBridge.run_config`), ensuring accurate `Project`, `User`,
     and `Default` provenance matching `config validate` and `config apply`.
   - Debounce `gdtest config validate --json --patch <minimal_patch>` on draft
     edits (gated by monotonic `draft_revision` so superseded responses are
     discarded) to retrieve authoritative field-level diagnostics and the
     formatted `project_json` preview directly from the Go CLI.
   - Guard `gdtest config apply --json --patch <minimal_patch>` with
     double-submission suppression (`applying`), required `expected_revision`,
     and fail-closed handling:
     - `config.revision_mismatch` preserves both external disk bytes and the
       user's unsaved draft, disables Apply, and presents a conflict banner
       with **Reload from disk** and **Open `gdtest.json`**.
     - Malformed `gdtest.json` or unknown options on disk preserve prior file
       bytes and the last valid effective view, disable Apply, and offer raw
       file repair guidance.
     - Unavailable CLI validator keeps the draft intact, disables Apply, and
       explains why validation is unavailable.
     - **Revert** and **Preview defaults** perform zero disk writes.
   - After a successful Apply, immediately refresh `gdtest config show --json`
     and trigger background discovery and profile reconciliation so Explorer
     and the compact runner reflect the updated project configuration. If the
     post-apply refresh fails, retain the last valid effective view rather than
     blanking the UI.

3. **Explicit ownership presentation (`settings_action_bar.gd`, `settings_rail.gd`, `settings_field_builder.gd`, `settings_ownership_panels.gd`, `settings_view.gd`)**:
   - Present three ownership scopes in the left rail (`Project · gdtest.json`,
     `User · read-only`, `Editor · local`) alongside the four-layer precedence
     guide (`1 Run flags`, `2 Project settings`, `3 User settings`, `4 Built-in
     defaults`), `Preview defaults`, and `Reload from disk`.
   - Render per-field provenance pills (`Project`, `User`, `Default`, `Run flag`,
     `Modified`, `Reset`), per-field `Reset` override actions, inline field
     error messages directly beside offending controls, preserved `profiles`
     and `test_doubles` summaries, and a responsive side-by-side (or stacked
     on narrow widths) formatted `JSON preview` pane.
   - Display user-global configuration (`max_workers`, `memory_budget_mb`,
     `worker_max_age`, `log_level`, `godot`, `cache_max_age`,
     `cache_manifest_max_age`, `cache_max_bytes`) strictly read-only with
     resolved path guidance and never mutate user config or clear cache.
   - Display editor-local preferences (`layout_mode`, `active_view`,
     `selected_profile_name`, split offsets) strictly outside `gdtest.json`.

## Consequences

- Default-only projects remain free of `gdtest.json` until an explicit Apply.
- Every Settings edit produces minimal, reviewable diffs in `gdtest.json`
  validated by the exact Go config loader while preserving `profiles`,
  `test_doubles`, and other untouched keys verbatim.
- Concurrent edits, malformed files, invalid durations, and CLI outages fail
  closed without data loss, and unsaved drafts survive tab and layout switches.
