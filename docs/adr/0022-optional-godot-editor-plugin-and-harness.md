# ADR 0022: Optional Godot 4.7 editor plugin, dock lifecycle, and smoke harness

- Status: accepted
- Date: 2026-12-14

## Context

`spec.md` §10.3 requires that headless test workers in `res://addons/gdtest/`
never load icons, scenes, docks, or editor-only code, and that gdtest never
modifies a project's runtime installation as a side effect of opening the editor.
At the same time, Milestone 2 adds an optional Godot 4.7 `Tests` dock beside
`Output` supporting both a compact bottom-dock runner (keeping the Script Editor
visible above) and an expanded workspace (`Explorer`, `Summary`, `Benchmarks`,
`Settings`) with a deterministic `Restore dock` transition.

Enabling, expanding, restoring, disabling, and re-enabling the plugin must leave
zero duplicate docks, zero leaked nodes, zero dangling signal connections, and
zero editor errors, while continuing to work cleanly when the project has no
editor code or leaves the plugin disabled during headless CLI runs.

## Decision

### 1. Separate optional addon tree and strict `gdkit` boundary

- Place the optional Godot 4.7 `@tool` plugin in `addons/gdtest_editor/`
  (`plugin.cfg`, `plugin.gd`, and layered helper scripts) instead of mixing UI
  code into `addons/gdtest/`.
- Extend `.gdkit/architecture.json`, `.gdkit/lint.json`, and
  `.gdkit/format.json` to cover `addons/gdtest_editor` with strict typing,
  formatting, UID sidecars, and layer enforcement compatible with
  `gdkit >= 0.10.0`:
  - `feature: "runtime"` (`addons/gdtest/**`) retains `to_features: ["same"]` so
    runtime code can never import editor code.
  - `feature: "editor"` (`addons/gdtest_editor/**`) is layered as
    `model` (`runtime_probe.gd`, `editor_view_model.gd`) ← `ui`
    (`editor_theme_helper.gd`, `setup_guidance_panel.gd`,
    `compact_runner_shell.gd`, `expanded_workspace_shell.gd`,
    `tests_dock_view.gd`) ← `plugin` (`plugin.gd`), also with
    `to_features: ["same"]`.
- Omit `class_name` declarations inside `addons/gdtest_editor/` so enabling or
  copying the optional addon never pollutes the consumer project's global
  script class cache or causes headless worker scans to load editor UI classes.
- Prove both boundaries in `scripts/test-quality-gates` by verifying that
  `gdkit arch check` rejects `addons/gdtest/gdtest.gd` importing
  `addons/gdtest_editor/plugin.gd` and rejects
  `addons/gdtest_editor/editor_view_model.gd` importing
  `addons/gdtest_editor/plugin.gd`.

### 2. Fail-closed read-only runtime inspection

- `addons/gdtest_editor/runtime_probe.gd` inspects
  `res://addons/gdtest/version.gd` as plain text via `FileAccess` rather than
  preloading `GDTestVersion`.
- Reading the version script as text guarantees zero parse errors and zero side
  effects when `addons/gdtest/` is missing, unreadable, malformed, or pinned to
  an incompatible `WORKER_PROTOCOL_VERSION` (expected `6`).
- Whenever the runtime is missing or incompatible, `EditorViewModel` transitions
  to `MISSING_RUNTIME` or `INCOMPATIBLE_RUNTIME`, `SetupGuidancePanel` shows
  actionable remediation (`gpm install` / `gpm update gdtest` when
  `res://addons.toml` declares `[addons.gdtest]`, or `gdtest init` otherwise),
  and execution actions stay disabled.

### 3. Native Godot 4.7 `EditorDock` lifecycle and compact ↔ expanded transitions

- `addons/gdtest_editor/plugin.gd` creates and owns a single `EditorDock`
  (`name = "GDTestTestsDock"`, `title = "Tests"`,
  `layout_key = "gdtest_tests"`, `default_slot = EditorDock.DOCK_SLOT_BOTTOM`,
  `available_layouts = EditorDock.DOCK_LAYOUT_HORIZONTAL | EditorDock.DOCK_LAYOUT_FLOATING`,
  `global = false`, `closable = true`) registered via `add_dock(_dock)`.
- Setting `global = false` scopes dock placement to the current project inside
  Godot's `.godot/editor/editor_layout.cfg`. `plugin.gd` implements
  `_get_window_layout(configuration)` and `_set_window_layout(configuration)`
  under section `gdtest_editor` to store `layout_mode`, `active_view`,
  `compact_split_offset`, and `expanded_split_offset` without mutating committed
  project files (`project.godot`, `gdtest.json`, `addons.toml`).
- Switching between `COMPACT` and `EXPANDED` toggles `CompactRunnerShell` and
  `ExpandedWorkspaceShell` inside the single owned `EditorDock`. When the dock
  is hosted in `EditorBottomPanel` inside a vertical `SplitContainer`,
  `plugin.gd` records the prior `split_offset` and `custom_minimum_size.y`
  before expanding and deterministically restores both on `Restore dock`, on
  `EditorDock.closed`, and during `_disable_plugin()` / `_exit_tree()`. When the
  user floats or relocates the dock, the view transition works cleanly without
  touching unrelated editor containers.
- `_enter_tree()` defensively tears down any prior owned dock before creating a
  new one, and `_exit_tree()` restores split state, disconnects all signals on
  the view model, view, and dock, removes only the plugin-owned dock via
  `remove_dock(_dock)`, detaches it if still parented, and frees it cleanly.
- All UI controls guard `NOTIFICATION_THEME_CHANGED` against re-entrant
  `add_theme_*_override` calls, derive colors dynamically from `EditorTheme` for
  both dark and light themes, and scale dimensions from
  `EditorInterface.get_editor_scale()` (falling back to `1.0` outside the
  editor).

### 4. Automated editor smoke harness (`scripts/test-editor`)

- Add `scripts/test-editor` running against disposable temporary projects with
  isolated `HOME`/`XDG_*` directories (never touching repo state or user Godot
  config) to verify:
  1. Live Godot 4.7 `--headless --editor` plugin activation, exact single
     `Tests` dock placement beside `Output`, zero tests executed on activation,
     compact ↔ expanded switching, all four workspace tabs, layout `ConfigFile`
     round-trip, and repeated disable/re-enable cycles (including disabling
     while expanded) with zero duplicate docks, leaked instances, or script
     errors.
  2. Live Godot 4.7 fail-closed behavior with missing `addons/gdtest/` and with
     mismatched `WORKER_PROTOCOL_VERSION`.
  3. Responsive non-overlapping control bounds across dark/light themes,
     `1.0x`/`1.5x`/`2.0x` scales, and narrow (`640x320`) / wide (`1440x900`)
     viewports.
  4. Headless `gdtest run --no-daemon` independence both without
     `addons/gdtest_editor` and with `addons/gdtest_editor` present-but-disabled.
- Invoke `scripts/test-editor` from `scripts/check` whenever `godot` is on
  `PATH`, and mirror headless independence and harness coverage in
  `internal/integration/editor_plugin_test.go`.

## Consequences

- `runtime.go` and `scripts/package-addon` stay untouched in this step; final
  package distribution of the optional editor plugin is deferred to its own
  delivery step.
- Execution triggers remain disabled with explicit tooltips until the CLI runner
  bridge is wired in subsequent steps, preventing fake runs or partial UI
  behavior.
- Every future editor PR inherits automated real-Godot 4.7 lifecycle,
  fail-closed, and responsive layout verification in `scripts/check`.
