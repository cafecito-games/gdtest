# ADR 0029: Opt-In Watch Modes, Configurable Shortcuts, and Contextual Execution

- Status: Accepted
- Date: 2026-12-15

## Context

Developers using the optional Godot 4.7 `gdtest_editor` plugin need fast inner-loop feedback after saving scripts, keyboard-first test commands, and direct execution from the active cursor or FileSystem dock — without background surprise work, guessed test targets, private editor node traversal, global shortcut hijacking, or orphan child processes.

Four correctness boundaries govern this feature set:

1. **Opt-in, single-owner watch lifecycle**: Starting watch automatically on plugin enable or editor launch would execute project code unexpectedly and fight manual runs. Similarly, running multiple overlapping `gdtest watch` processes for one project would race on results and leak processes on mode switch, project switch, or plugin disable.
2. **Fail-closed watch cycle integrity**: Affected watch cycles carry explicit generation proofs, scope tags (`initial`, `affected`, `widened`, `empty`, `full`), changed paths, and widening reasons. Empty affected changes must never be presented as a full green pass, and out-of-order or proof-less records must be rejected fail-closed.
3. **Proven under-cursor targeting**: Caret-based execution must never guess a nearby test using regexes or heuristics. Static methods need proven body spans from `gdparser`, and shared registration sites (parameterized rows or dynamic loops/generators sharing one line) must ask the user explicitly rather than picking one row silently.
4. **Public Godot 4.7 editor extension points**: FileSystem context menus must use Godot's public `EditorContextMenuPlugin` API (`CONTEXT_SLOT_FILESYSTEM`) rather than traversing private editor scene-tree nodes, and editor shortcuts must persist locally in `EditorSettings` without mutating team configuration (`gdtest.json`) or silently taking over Godot's built-in bindings.

## Decision

1. **Single-owner opt-in watch controller (`WatchStateModel` + `WatchController`)**:
   - Watch mode always initializes to `Manual` on plugin enable and startup. Preferred opt-in mode (`Watch affected` or `Watch all`) is stored locally in Godot's project layout `ConfigFile`, never in `gdtest.json`, and never auto-starts a watch process.
   - `WatchController` enforces at most one live `gdtest watch --json` owner per canonical `project_root`. Switching mode, changing active Explorer scope (`profile`, `directory`, `suite_id`, include/exclude `tags`, `tag_match`), or starting a manual run cleanly cancels the retiring watch via `--control-stdin` before replacement or suspension, and immediately disowns late callbacks from retiring request IDs.
   - `WatchStateModel` validates every watch record against canonical `project_root`, owned `request_id`, strictly increasing `cycle`, non-decreasing positive `generation`, and terminal `completed: true` proof. Out-of-order generations or missing proofs transition fail-closed to `Incomplete` without mutating `TestResultStore`.
   - `WatchStatusBar` surfaces mode selection, explicit `Stop`, active watch scope, semantic cycle status (`Watching · idle`, `Cycle #N running`, `Widened within scope`, `Empty change`, `Stale`, `Incomplete`, `Error`), widening reasons, changed files, and rerun counts in both compact and expanded shells without ever stealing focus from `ScriptEditor`.

2. **Proven static declaration spans & fail-closed under-cursor resolution (`CursorTargetResolver` + `CaseChooserDialog`)**:
   - Static discovery (`internal/discovery/metadata.go`) computes `DeclarationSpan` from `gdparser`'s AST covering each method from its declaration keyword through the final statement of its body without bleeding into trailing blank lines or adjacent functions, while keeping `Symbol.Location` as the exact method identifier span.
   - `gdtest list --json` attaches validated `declaration_span` entries under `cases[].metadata.declaration_span` (backward-compatible with list schema v1).
   - `CursorTargetResolver` converts `CodeEdit.get_caret_line()` (0-based) to 1-based lines and matches strictly against proven `declaration_span` or `location` spans:
     - Exactly 1 match executes that exact case ID.
     - Multiple cases sharing one registration site or parameterized method open `CaseChooserDialog` with per-case selection and `Run all N in group`.
     - Non-test lines, non-test scripts, or scripts outside `project_root` refuse cleanly with an explicit status notice and never guess.
     - Unsaved scripts always pass through `UnsavedChangesDialog` before resolution/execution.

3. **Official `EditorContextMenuPlugin` for FileSystem (`FileSystemContextMenu`)**:
   - Registers via `add_context_menu_plugin(EditorContextMenuPlugin.CONTEXT_SLOT_FILESYSTEM, ...)` and unregisters cleanly via `remove_context_menu_plugin(...)` on disable or teardown.
   - Offers `"Run gdtest File"` for validated project `.test.gd` files and `"Run gdtest Directory"` for validated project directories (executing all descendants recursively), rejecting path traversal, external paths, and non-test files fail-closed.

4. **Configurable conflict-safe shortcuts & menu actions (`EditorShortcutsModel` + `ShortcutsDialog` + `WatchPluginCoordinator`)**:
   - Registers configurable local shortcuts under `gdtest/shortcuts/*` in `EditorSettings` with conflict-free defaults (`Ctrl/Cmd+Shift+Alt+{T,U,L,N,W,X}` verified against all Godot 4.7 built-in shortcuts) plus clean `add_tool_menu_item` / `remove_tool_menu_item` lifecycle for `Run all tests`, `Run test under cursor`, `Run last selection`, `Next failure`, `Toggle watch mode`, `Stop active run`, and `Shortcuts...`.
   - Detects collisions against both `EditorSettings.get_shortcut_list()` (external Godot shortcuts) and other `gdtest` commands. Colliding shortcuts never consume input events from Godot; instead they surface a warning badge and open `ShortcutsDialog` with rebind, clear, and one-click reset recovery.

## Consequences

- `plugin.gd` stays focused and under the 1000-line quality gate by delegating watch, shortcut, under-cursor, and FileSystem context-menu orchestration to `WatchPluginCoordinator`.
- Developers gain fast affected/full watch loops, zero-guessing cursor runs, FileSystem directory/file execution, and conflict-safe shortcuts while preserving headless runtime independence and fail-closed guarantees.
- Repeated plugin enable/disable, rapid saves, project switches, and manual runs during watch leave zero orphan processes, zero duplicate menu items, and zero stale results.
