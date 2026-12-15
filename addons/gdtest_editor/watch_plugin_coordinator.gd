## Coordinator owning watch lifecycle, shortcuts, under-cursor execution, and FileSystem menus.
@tool
extends RefCounted

## Shared registration site case chooser modal dialog script.
const CaseChooserDialog = preload("res://addons/gdtest_editor/case_chooser_dialog.gd")
## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Fail-closed under-cursor test target resolver script.
const CursorTargetResolver = preload("res://addons/gdtest_editor/cursor_target_resolver.gd")
## Configurable editor shortcut registry and conflict model script.
const EditorShortcutsModel = preload("res://addons/gdtest_editor/editor_shortcuts_model.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Official FileSystem EditorContextMenuPlugin script.
const FileSystemContextMenu = preload("res://addons/gdtest_editor/filesystem_context_menu.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Modal shortcuts configuration and conflict recovery dialog script.
const ShortcutsDialog = preload("res://addons/gdtest_editor/shortcuts_dialog.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")
## Root Tests dock view script.
const TestsDockView = preload("res://addons/gdtest_editor/tests_dock_view.gd")
## Single-owner CLI watch lifecycle controller script.
const WatchController = preload("res://addons/gdtest_editor/watch_controller.gd")
## Project-scoped watch state machine script.
const WatchStateModel = preload("res://addons/gdtest_editor/watch_state_model.gd")

const _TOOL_MENU_SHORTCUTS: String = "gdtest: Shortcuts..."

var _plugin: EditorPlugin
var _dock: EditorDock
var _dock_view: TestsDockView
var _view_model: EditorViewModel
var _bridge: CliBridge
var _watch_controller: WatchController
var _shortcuts_model: EditorShortcutsModel
var _filesystem_menu: FileSystemContextMenu
var _case_chooser_dialog: CaseChooserDialog
var _shortcuts_dialog: ShortcutsDialog
var _registered_tool_menu_items: Array[String] = []
var _last_selection: Dictionary[String, Variant] = {}
var _cursor_override: Callable = Callable()
var _editor_settings_override: Object = null
var _external_shortcuts_override: Dictionary[String, Shortcut] = {}
var _has_external_shortcuts_override: bool = false
var _script_editor_connected: bool = false
var _attached: bool = false


## Attaches watch, shortcuts, tool menus, dialogs, and FileSystem context menu to `p_plugin`.
func attach(
		p_plugin: EditorPlugin,
		p_dock: EditorDock,
		p_dock_view: TestsDockView,
		p_view_model: EditorViewModel,
		p_bridge: CliBridge
) -> void:
	dispose()
	_plugin = p_plugin
	_dock = p_dock
	_dock_view = p_dock_view
	_view_model = p_view_model
	_bridge = p_bridge
	_watch_controller = WatchController.new(_view_model, _bridge)
	_shortcuts_model = EditorShortcutsModel.new()
	_shortcuts_model.shortcuts_changed.connect(_on_shortcuts_changed)

	var settings_object: Object = _resolve_editor_settings()
	var external_shortcuts: Dictionary[String, Shortcut] = _resolve_external_shortcuts(
			settings_object
	)
	_shortcuts_model.load_from_settings(settings_object, external_shortcuts)
	_on_shortcuts_changed()

	if is_instance_valid(_dock):
		_case_chooser_dialog = CaseChooserDialog.new()
		_case_chooser_dialog.cases_chosen.connect(_on_chooser_cases_chosen)
		_dock.add_child(_case_chooser_dialog)

		_shortcuts_dialog = ShortcutsDialog.new()
		_shortcuts_dialog.rebind_requested.connect(_on_shortcut_rebind_requested)
		_shortcuts_dialog.clear_requested.connect(_on_shortcut_clear_requested)
		_shortcuts_dialog.reset_requested.connect(_on_shortcut_reset_requested)
		_shortcuts_dialog.reset_all_requested.connect(_on_shortcut_reset_all_requested)
		_dock.add_child(_shortcuts_dialog)

	if is_instance_valid(_dock_view):
		_dock_view.watch_mode_selected.connect(request_set_watch_mode)
		_dock_view.watch_stop_requested.connect(_on_watch_stop_requested)
		_dock_view.shortcuts_requested.connect(open_shortcuts_dialog)

	if _view_model != null:
		_view_model.explorer_state_changed.connect(_on_explorer_state_changed)
		_watch_controller.sync_scope_from_explorer()

	_register_tool_menus()
	_register_filesystem_context_menu()
	_connect_script_editor_tracking()
	_attached = true


## Detaches menus, context menu plugin, dialogs, and stops any owned watch cleanly.
func dispose() -> void:
	_disconnect_script_editor_tracking()
	_unregister_filesystem_context_menu()
	_unregister_tool_menus()
	if _watch_controller != null:
		_watch_controller.dispose()
		_watch_controller = null
	if _shortcuts_model != null:
		_disconnect_if_connected(_shortcuts_model.shortcuts_changed, _on_shortcuts_changed)
		_shortcuts_model = null
	if _view_model != null:
		_disconnect_if_connected(_view_model.explorer_state_changed, _on_explorer_state_changed)
	if is_instance_valid(_dock_view):
		_disconnect_if_connected(_dock_view.watch_mode_selected, request_set_watch_mode)
		_disconnect_if_connected(_dock_view.watch_stop_requested, _on_watch_stop_requested)
		_disconnect_if_connected(_dock_view.shortcuts_requested, open_shortcuts_dialog)
	if is_instance_valid(_case_chooser_dialog):
		_disconnect_if_connected(_case_chooser_dialog.cases_chosen, _on_chooser_cases_chosen)
		if _case_chooser_dialog.get_parent() != null:
			_case_chooser_dialog.get_parent().remove_child(_case_chooser_dialog)
		_case_chooser_dialog.queue_free()
	if is_instance_valid(_shortcuts_dialog):
		_disconnect_if_connected(_shortcuts_dialog.rebind_requested, _on_shortcut_rebind_requested)
		_disconnect_if_connected(_shortcuts_dialog.clear_requested, _on_shortcut_clear_requested)
		_disconnect_if_connected(_shortcuts_dialog.reset_requested, _on_shortcut_reset_requested)
		_disconnect_if_connected(
				_shortcuts_dialog.reset_all_requested,
				_on_shortcut_reset_all_requested
		)
		if _shortcuts_dialog.get_parent() != null:
			_shortcuts_dialog.get_parent().remove_child(_shortcuts_dialog)
		_shortcuts_dialog.queue_free()
	_case_chooser_dialog = null
	_shortcuts_dialog = null
	_last_selection.clear()
	_plugin = null
	_dock = null
	_dock_view = null
	_view_model = null
	_bridge = null
	_attached = false


## Polls queued watch replacements on each editor frame tick.
func poll() -> void:
	if _watch_controller != null:
		_watch_controller.poll()


## Returns the single-owner watch controller for automated testing.
func get_watch_controller() -> WatchController:
	return _watch_controller


## Returns the configurable shortcut registry model for automated testing.
func get_shortcuts_model() -> EditorShortcutsModel:
	return _shortcuts_model


## Returns the registered FileSystem `EditorContextMenuPlugin` instance for automated testing.
func get_filesystem_context_menu() -> FileSystemContextMenu:
	return _filesystem_menu


## Returns the shared-site `CaseChooserDialog` instance for automated testing.
func get_case_chooser_dialog() -> CaseChooserDialog:
	return _case_chooser_dialog


## Returns the `ShortcutsDialog` instance for automated testing.
func get_shortcuts_dialog() -> ShortcutsDialog:
	return _shortcuts_dialog


## Returns the list of currently registered Tools menu item names for idempotency checks.
func get_registered_tool_menu_items() -> PackedStringArray:
	return PackedStringArray(_registered_tool_menu_items)


## Returns the last recorded manual selection specification, or empty when none ran yet.
func get_last_selection() -> Dictionary[String, Variant]:
	return Framing.clone_dict(_last_selection)


## Configures an optional test hook returning `{script_path, caret_line_zero_based}` or `{line}`.
func set_cursor_override(p_callable: Callable) -> void:
	_cursor_override = p_callable


## Configures optional test hooks for `EditorSettings` and external editor shortcuts.
func configure_shortcuts_test_hooks(
		p_editor_settings: Object,
		p_external_shortcuts: Dictionary[String, Shortcut] = {},
		p_use_external_override: bool = true
) -> void:
	_editor_settings_override = p_editor_settings
	_external_shortcuts_override = p_external_shortcuts
	_has_external_shortcuts_override = p_use_external_override
	if _shortcuts_model != null:
		_shortcuts_model.load_from_settings(
				_resolve_editor_settings(),
				_resolve_external_shortcuts(_resolve_editor_settings())
		)


## Switches watch mode (`MANUAL`, `WATCH_AFFECTED`, or `WATCH_ALL`), preserving active scope.
func request_set_watch_mode(p_mode: int, p_custom_scope: Dictionary[String, Variant] = {}) -> bool:
	if _watch_controller == null:
		return false
	if p_mode == WatchStateModel.WatchMode.MANUAL:
		_watch_controller.stop_watch(false)
		return true
	var started: bool = _watch_controller.start_watch(p_mode, p_custom_scope)
	if started and _view_model != null:
		_view_model.preferences_changed.emit()
	return started


## Explicitly stops any owned watch process and returns cleanly to Manual mode.
func request_stop_watch(p_wait_for_exit: bool = false) -> void:
	if _watch_controller != null:
		_watch_controller.stop_watch(p_wait_for_exit)


## Toggles watch between `Manual` and the locally remembered preferred opt-in watch mode.
func request_toggle_watch() -> bool:
	if _view_model == null or _watch_controller == null:
		return false
	var watch_state: WatchStateModel = _view_model.watch_state
	if watch_state.is_watching():
		_watch_controller.stop_watch(false)
		return true
	return request_set_watch_mode(watch_state.preferred_watch_mode)


## Stops either an active manual run or an active watch process cleanly.
func request_stop_active() -> bool:
	var stopped: bool = false
	if _bridge != null and _bridge.is_run_active():
		_bridge.cancel_active()
		stopped = true
	if _watch_controller != null and _watch_controller.has_watch_activity():
		_watch_controller.stop_watch(false)
		stopped = true
	return stopped


## Resolves the test case(s) under the active ScriptEditor cursor without ever guessing.
func request_run_under_cursor() -> Dictionary[String, Variant]:
	if _plugin == null or _view_model == null:
		return {
			"executed": false,
			"kind": CursorTargetResolver.ResolutionKind.NO_ACTIVE_SCRIPT,
			"reason": "Editor plugin is inactive.",
		}
	if not _view_model.can_execute_tests():
		var disabled_reason: String = _view_model.execution_disabled_reason()
		_view_model.watch_state.set_status_notice(disabled_reason, "warning")
		return {
			"executed": false,
			"kind": CursorTargetResolver.ResolutionKind.NO_DISCOVERY,
			"reason": disabled_reason,
		}

	var outcome_box: Array[Dictionary] = [
		{
			"executed": false,
			"awaiting_unsaved_dialog": true,
			"kind": CursorTargetResolver.ResolutionKind.NO_MATCH,
			"reason": "Awaiting unsaved changes confirmation.",
		},
	]
	var launch: Callable = func() -> void:
		outcome_box[0] = _execute_under_cursor_resolved()
	_plugin.call("dispatch_with_unsaved_guard", launch)
	return Framing.to_string_dict(outcome_box[0])


## Reruns the most recently launched manual test selection from this editor session.
func request_run_last_selection() -> bool:
	if _plugin == null or _view_model == null or not _view_model.can_execute_tests():
		return false
	if _last_selection.is_empty():
		_view_model.watch_state.set_status_notice(
				"No previous test selection to rerun yet.",
				"info"
		)
		return false
	_plugin.call("run_scoped_request", _last_selection, false)
	return true


## Cycles to the next failing test case in `TestResultStore` and jumps to its validated source line.
func request_next_failure() -> Dictionary[String, Variant]:
	if _plugin == null or _view_model == null:
		return { "navigated": false, "case_id": "", "opened": false, "reason": "Inactive plugin." }
	var failed_ids: PackedStringArray = _view_model.get_failed_case_ids()
	if failed_ids.is_empty():
		_view_model.watch_state.set_status_notice("No failing test cases to navigate.", "info")
		return {
			"navigated": false,
			"case_id": "",
			"opened": false,
			"reason": "No failing test cases.",
		}
	var current_selected: String = _view_model.selected_case_id
	var next_index: int = 0
	for index: int in range(failed_ids.size()):
		if failed_ids[index] == current_selected:
			next_index = (index + 1) % failed_ids.size()
			break
	var target_case_id: String = failed_ids[next_index]
	_view_model.set_selected_case_id(target_case_id)
	var location: Dictionary[String, Variant] = _resolve_case_failure_location(target_case_id)
	var open_result: Dictionary[String, Variant] = {
		"opened": false,
		"reason": "No source location",
	}
	if not str(location.get("file", "")).is_empty():
		open_result = Framing.to_string_dict(_plugin.call("open_source_location", location))
	if not bool(open_result.get("opened", false)):
		_view_model.watch_state.set_status_notice(
				"Selected failing test %s (%s)." % [
					target_case_id,
					str(open_result.get("reason", "source unavailable")),
				],
				"warning"
		)
	else:
		_view_model.watch_state.clear_status_notice()
	return {
		"navigated": true,
		"case_id": target_case_id,
		"opened": bool(open_result.get("opened", false)),
		"location": location,
		"open_result": open_result,
	}


## Opens the modal Shortcuts dialog showing bindings, conflicts, and one-click recovery actions.
func open_shortcuts_dialog() -> void:
	if not is_instance_valid(_shortcuts_dialog) or _shortcuts_model == null:
		return
	var settings_object: Object = _resolve_editor_settings()
	_shortcuts_model.detect_conflicts(_resolve_external_shortcuts(settings_object))
	_shortcuts_dialog.bind_shortcuts_model(
			_shortcuts_model,
			EditorThemeHelper.resolve_editor_scale()
	)
	_shortcuts_dialog.popup_shortcuts()


## Handles a global editor shortcut key event fail-safe (never stealing conflicting Godot bindings).
func handle_shortcut_input(p_event: InputEvent) -> bool:
	if not _attached or _shortcuts_model == null or not p_event is InputEventKey:
		return false
	if is_instance_valid(_shortcuts_dialog) and _shortcuts_dialog.visible:
		return false
	var key_event: InputEventKey = p_event as InputEventKey
	var match_result: Dictionary[String, Variant] = _shortcuts_model.match_event(key_event)
	if bool(match_result.get("blocked_by_conflict", false)):
		if _view_model != null:
			_view_model.watch_state.set_status_notice(
					"Shortcut for '%s' conflicts with another binding — open Shortcuts to recover." % str(
							match_result.get("label", "")
					),
					"warning"
			)
		return false
	if not bool(match_result.get("matched", false)):
		return false
	return invoke_command(str(match_result.get("command_id", "")))


## Invokes one registered `gdtest` command by stable command ID.
func invoke_command(p_command_id: String) -> bool:
	if _plugin == null:
		return false
	var invoked: bool = false
	match p_command_id:
		EditorShortcutsModel.COMMAND_RUN_ALL:
			_plugin.call("request_run_tests")
			invoked = true
		EditorShortcutsModel.COMMAND_RUN_UNDER_CURSOR:
			request_run_under_cursor()
			invoked = true
		EditorShortcutsModel.COMMAND_RUN_LAST_SELECTION:
			invoked = request_run_last_selection()
		EditorShortcutsModel.COMMAND_NEXT_FAILURE:
			invoked = bool(request_next_failure().get("navigated", false))
		EditorShortcutsModel.COMMAND_TOGGLE_WATCH:
			invoked = request_toggle_watch()
		EditorShortcutsModel.COMMAND_STOP_ACTIVE:
			invoked = request_stop_active()
	return invoked


## Records the latest manual selection and cleanly suspends watch during manual execution.
func on_manual_run_started(p_specification: Dictionary[String, Variant]) -> void:
	_last_selection = Framing.clone_dict(p_specification)
	if _watch_controller != null:
		_watch_controller.suspend_for_manual_run()


## Resumes a suspended watch session cleanly once a manual run finishes without cancellation.
func on_manual_run_completed(p_bridge_state: int) -> void:
	if _watch_controller == null:
		return
	if p_bridge_state == JsonlStreamParser.BridgeState.CANCELED:
		_watch_controller.stop_watch(false)
		return
	_watch_controller.resume_after_manual_run()


## Returns whether `p_request_id` belongs to an active, stopping, or previously owned watch request.
func is_watch_request(p_request_id: String) -> bool:
	if _watch_controller == null:
		return false
	return _watch_controller.is_watch_request(p_request_id)


## Routes watch stream events from `CliBridge` to `WatchController`; returns true when consumed.
func handle_bridge_event(p_request_id: String, p_record: Dictionary[String, Variant]) -> bool:
	if _watch_controller == null:
		return false
	return _watch_controller.handle_bridge_event(p_request_id, p_record)


## Routes watch state snapshots from `CliBridge` to `WatchController`; returns true when consumed.
func handle_bridge_state_changed(
		p_request_id: String,
		p_state: int,
		p_snapshot: Dictionary[String, Variant]
) -> bool:
	if _watch_controller == null:
		return false
	return _watch_controller.handle_bridge_state_changed(p_request_id, p_state, p_snapshot)


## Routes watch request completion from `CliBridge` to `WatchController`.
func handle_bridge_request_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> bool:
	if _watch_controller == null:
		return false
	return _watch_controller.handle_bridge_request_completed(p_request_id, p_result)


## Invalidates active watch ownership and refreshes FileSystem context menu on project switch.
func handle_project_root_changed() -> void:
	_last_selection.clear()
	if _watch_controller != null:
		_watch_controller.handle_project_root_changed()
	if _filesystem_menu != null and _view_model != null:
		_filesystem_menu.configure(
				_view_model.project_root,
				_view_model.get_result_store(),
				_resolve_play_icon()
		)


## Reads the active script path and 1-based line from ScriptEditor or the test cursor override.
func read_active_cursor_location() -> Dictionary[String, Variant]:
	if _cursor_override.is_valid():
		var override_data: Dictionary[String, Variant] = Framing.to_string_dict(
				_cursor_override.call()
		)
		var line_number: int = int(override_data.get("line", 0))
		if line_number <= 0 and override_data.has("caret_line_zero_based"):
			line_number = CursorTargetResolver.code_edit_caret_line_to_one_based(
					int(override_data.get("caret_line_zero_based", -1))
			)
		return { "script_path": str(override_data.get("script_path", "")), "line": line_number }
	if not Engine.is_editor_hint() or EditorInterface == null:
		return { "script_path": "", "line": 0 }
	var script_editor: ScriptEditor = EditorInterface.get_script_editor()
	if script_editor == null:
		return { "script_path": "", "line": 0 }
	var current_script: Script = script_editor.get_current_script()
	if current_script == null:
		return { "script_path": "", "line": 0 }
	var script_path: String = current_script.resource_path
	var one_based_line: int = 0
	var current_editor: ScriptEditorBase = script_editor.get_current_editor()
	if current_editor != null:
		var base_editor: Control = current_editor.get_base_editor()
		if base_editor is CodeEdit:
			one_based_line = CursorTargetResolver.code_edit_caret_line_to_one_based(
					(base_editor as CodeEdit).get_caret_line()
			)
	return { "script_path": script_path, "line": one_based_line }


func _execute_under_cursor_resolved() -> Dictionary[String, Variant]:
	var cursor_location: Dictionary[String, Variant] = read_active_cursor_location()
	var resolved: Dictionary[String, Variant] = CursorTargetResolver.resolve_at_line(
			_view_model.project_root,
			str(cursor_location.get("script_path", "")),
			int(cursor_location.get("line", 0)),
			_view_model.get_result_store()
	)
	var kind: int = int(resolved.get("kind", CursorTargetResolver.ResolutionKind.NO_MATCH))
	if kind == CursorTargetResolver.ResolutionKind.SINGLE_CASE:
		var case_id: String = str(resolved.get("case_id", ""))
		_view_model.watch_state.clear_status_notice()
		var case_entry: Dictionary[String, Variant] = _view_model.get_result_store().get_case(
				case_id
		)
		var case_label: String = str(case_entry.get("name", "")).strip_edges()
		var single_ids: PackedStringArray = PackedStringArray([case_id])
		var specification: Dictionary[String, Variant] = {
			"scope_kind": TestResultStore.SCOPE_CASE,
			"scope_label": case_label if not case_label.is_empty() else "Selected test",
			"target_file": "",
			"target_case_ids": single_ids,
			"selectors": single_ids,
			"extra_arguments": PackedStringArray(),
			"scope_metadata": {},
		}
		var started: bool = bool(_plugin.call("run_scoped_request", specification, true))
		resolved["executed"] = started
		return resolved
	if kind == CursorTargetResolver.ResolutionKind.SHARED_SITE:
		var raw_cases: Array[Variant] = Framing.array_field(resolved, "cases")
		var typed_cases: Array[Dictionary] = []
		for item: Variant in raw_cases:
			if typeof(item) == TYPE_DICTIONARY:
				typed_cases.append(Framing.to_string_dict(item))
		if is_instance_valid(_case_chooser_dialog):
			_case_chooser_dialog.configure_cases(
					str(resolved.get("script_path", "")),
					int(resolved.get("line", 0)),
					typed_cases,
					EditorThemeHelper.resolve_editor_scale()
			)
			_case_chooser_dialog.popup_chooser()
		_view_model.watch_state.set_status_notice(
				str(
						resolved.get(
								"reason",
								"Multiple test cases share this line; select one to run."
						)
				),
				"info"
		)
		resolved["executed"] = false
		resolved["chooser_opened"] = true
		return resolved

	var reason: String = str(resolved.get("reason", "Cursor is not inside a discovered test case."))
	_view_model.watch_state.set_status_notice(reason, "warning")
	resolved["executed"] = false
	return resolved


func _resolve_case_failure_location(p_case_id: String) -> Dictionary[String, Variant]:
	var case_entry: Dictionary[String, Variant] = _view_model.get_result_store().get_case(p_case_id)
	if case_entry.is_empty():
		return {}
	var failures: Array[Variant] = Framing.array_field(case_entry, "failures")
	for failure_variant: Variant in failures:
		if typeof(failure_variant) != TYPE_DICTIONARY:
			continue
		var failure_location: Dictionary[String, Variant] = Framing.to_string_dict(
				Framing.to_string_dict(failure_variant).get("location")
		)
		if not str(failure_location.get("file", "")).is_empty():
			return {
				"file": str(failure_location.get("file", "")),
				"line": int(failure_location.get("line", 0)),
				"column": int(failure_location.get("column", 0)),
			}
	return {
		"file": str(case_entry.get("file", "")),
		"line": int(case_entry.get("line", 0)),
		"column": int(case_entry.get("column", 0)),
	}


func _register_tool_menus() -> void:
	_unregister_tool_menus()
	if _plugin == null or _shortcuts_model == null:
		return
	for raw_entry: Variant in _shortcuts_model.get_command_entries():
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(raw_entry)
		var command_id: String = str(entry.get("command_id", ""))
		var menu_label: String = str(entry.get("menu_label", ""))
		if menu_label.is_empty():
			continue
		_plugin.add_tool_menu_item(menu_label, invoke_command.bind(command_id))
		_registered_tool_menu_items.append(menu_label)
	_plugin.add_tool_menu_item(_TOOL_MENU_SHORTCUTS, open_shortcuts_dialog)
	_registered_tool_menu_items.append(_TOOL_MENU_SHORTCUTS)


func _unregister_tool_menus() -> void:
	if _plugin != null:
		for menu_label: String in _registered_tool_menu_items:
			_plugin.remove_tool_menu_item(menu_label)
	_registered_tool_menu_items.clear()


func _register_filesystem_context_menu() -> void:
	_unregister_filesystem_context_menu()
	if _plugin == null or _view_model == null:
		return
	_filesystem_menu = FileSystemContextMenu.new()
	_filesystem_menu.configure(
			_view_model.project_root,
			_view_model.get_result_store(),
			_resolve_play_icon()
	)
	_filesystem_menu.run_file_requested.connect(_on_filesystem_run_file)
	_filesystem_menu.run_directory_requested.connect(_on_filesystem_run_directory)
	_plugin.add_context_menu_plugin(
			EditorContextMenuPlugin.CONTEXT_SLOT_FILESYSTEM,
			_filesystem_menu
	)


func _unregister_filesystem_context_menu() -> void:
	if _filesystem_menu != null:
		_disconnect_if_connected(_filesystem_menu.run_file_requested, _on_filesystem_run_file)
		_disconnect_if_connected(
				_filesystem_menu.run_directory_requested,
				_on_filesystem_run_directory
		)
		if _plugin != null:
			_plugin.remove_context_menu_plugin(_filesystem_menu)
		_filesystem_menu = null


func _resolve_editor_settings() -> Object:
	if _editor_settings_override != null:
		return _editor_settings_override
	if Engine.is_editor_hint() and EditorInterface != null:
		return EditorInterface.get_editor_settings()
	return null


func _resolve_external_shortcuts(p_settings_object: Object) -> Dictionary[String, Shortcut]:
	if _has_external_shortcuts_override:
		return _external_shortcuts_override
	return EditorShortcutsModel.collect_editor_shortcuts(p_settings_object)


func _resolve_play_icon() -> Texture2D:
	if is_instance_valid(_dock_view):
		return EditorThemeHelper.editor_icon(_dock_view, &"Play")
	return null


func _on_watch_stop_requested() -> void:
	request_stop_watch(false)


func _on_explorer_state_changed() -> void:
	if _watch_controller != null:
		_watch_controller.sync_scope_from_explorer()


func _on_shortcuts_changed() -> void:
	if _view_model != null and _shortcuts_model != null:
		_view_model.watch_state.set_shortcut_conflict_count(_shortcuts_model.get_conflict_count())
	if is_instance_valid(_shortcuts_dialog) and _shortcuts_dialog.visible:
		_shortcuts_dialog.refresh_rows()


func _on_shortcut_rebind_requested(p_command_id: String, p_key_event: InputEventKey) -> void:
	if _shortcuts_model == null:
		return
	var settings_object: Object = _resolve_editor_settings()
	_shortcuts_model.set_command_key(
			p_command_id,
			p_key_event,
			settings_object,
			_resolve_external_shortcuts(settings_object)
	)


func _on_shortcut_clear_requested(p_command_id: String) -> void:
	if _shortcuts_model == null:
		return
	var settings_object: Object = _resolve_editor_settings()
	_shortcuts_model.set_command_key(
			p_command_id,
			null,
			settings_object,
			_resolve_external_shortcuts(settings_object)
	)


func _on_shortcut_reset_requested(p_command_id: String) -> void:
	if _shortcuts_model == null:
		return
	var settings_object: Object = _resolve_editor_settings()
	_shortcuts_model.reset_command_to_default(
			p_command_id,
			settings_object,
			_resolve_external_shortcuts(settings_object)
	)


func _on_shortcut_reset_all_requested() -> void:
	if _shortcuts_model == null:
		return
	var settings_object: Object = _resolve_editor_settings()
	_shortcuts_model.reset_all_to_defaults(
			settings_object,
			_resolve_external_shortcuts(settings_object)
	)


func _on_chooser_cases_chosen(p_case_ids: PackedStringArray, p_group_label: String) -> void:
	if _plugin == null or p_case_ids.is_empty():
		return
	var specification: Dictionary[String, Variant] = {
		"scope_kind": TestResultStore.SCOPE_CASE,
		"scope_label": p_group_label,
		"target_file": "",
		"target_case_ids": p_case_ids,
		"selectors": p_case_ids,
		"extra_arguments": PackedStringArray(),
		"scope_metadata": {},
	}
	_plugin.call("run_scoped_request", specification, true)


func _on_filesystem_run_file(p_relative_path: String) -> void:
	if _plugin != null and not p_relative_path.is_empty():
		_plugin.call("request_run_file", p_relative_path)


func _on_filesystem_run_directory(p_directory_path: String) -> void:
	if _plugin == null or p_directory_path.is_empty():
		return
	if p_directory_path == ".":
		_plugin.call("request_run_tests")
		return
	_plugin.call("request_run_entire_directory", p_directory_path)


func _connect_script_editor_tracking() -> void:
	if _script_editor_connected or not Engine.is_editor_hint() or EditorInterface == null:
		return
	var script_editor: ScriptEditor = EditorInterface.get_script_editor()
	if (
			script_editor != null
			and not script_editor.editor_script_changed.is_connected(_on_editor_script_changed)
	):
		script_editor.editor_script_changed.connect(_on_editor_script_changed)
		_script_editor_connected = true


func _disconnect_script_editor_tracking() -> void:
	if not _script_editor_connected:
		return
	_script_editor_connected = false
	if not Engine.is_editor_hint() or EditorInterface == null:
		return
	var script_editor: ScriptEditor = EditorInterface.get_script_editor()
	if script_editor != null:
		_disconnect_if_connected(script_editor.editor_script_changed, _on_editor_script_changed)


func _on_editor_script_changed(_script: Script) -> void:
	if _plugin != null:
		_plugin.call("refresh_active_editor_script")


static func _disconnect_if_connected(p_signal: Signal, p_callable: Callable) -> void:
	if p_signal.is_connected(p_callable):
		p_signal.disconnect(p_callable)
