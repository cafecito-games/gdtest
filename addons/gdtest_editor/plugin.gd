## Optional Godot 4.7 EditorPlugin hosting the resizable Tests dock and asynchronous CLI bridge.
@tool
extends EditorPlugin

## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Root Tests dock view script.
const TestsDockView = preload("res://addons/gdtest_editor/tests_dock_view.gd")
## Unsaved changes confirmation dialog script.
const UnsavedChangesDialog = preload("res://addons/gdtest_editor/unsaved_changes_dialog.gd")
## Unsaved changes inspection and explicit save helper script.
const UnsavedChangesTracker = preload("res://addons/gdtest_editor/unsaved_changes_tracker.gd")

## Stable node name assigned to the single plugin-owned EditorDock.
const DOCK_NODE_NAME: String = "GDTestTestsDock"
## User-facing title shown on the Tests dock tab beside Output.
const DOCK_TITLE: String = "Tests"
## Per-project layout key used by Godot 4.7's EditorDock persistence.
const DOCK_LAYOUT_KEY: String = "gdtest_tests"

const _EXPANDED_MIN_HEIGHT_LOGICAL: float = 240.0
const _EXPANDED_HEIGHT_RATIO: float = 0.72
const _MIN_UPPER_VIEWPORT_HEIGHT_LOGICAL: float = 120.0

var _view_model: EditorViewModel
var _bridge: CliBridge
var _unsaved_tracker: UnsavedChangesTracker
var _unsaved_dialog: UnsavedChangesDialog
var _pending_run_callable: Callable = Callable()
var _tracked_run_request_id: String = ""
var _dock: EditorDock
var _dock_view: TestsDockView
var _has_saved_split_offset: bool = false
var _saved_split_offset: int = 0
var _saved_dock_minimum_height: float = 0.0
var _expanded_layout_applied: bool = false


func _enter_tree() -> void:
	_teardown_owned_dock()
	_view_model = EditorViewModel.new()
	_view_model.set_project_display_name(_resolve_project_display_name())
	_view_model.refresh_runtime()

	_unsaved_tracker = UnsavedChangesTracker.new()
	_bridge = CliBridge.new(_resolve_project_root())
	_bridge.cli_status_changed.connect(_on_cli_status_changed)
	_bridge.state_changed.connect(_on_bridge_state_changed)
	_bridge.request_completed.connect(_on_bridge_request_completed)
	_bridge.probe_cli(_view_model.runtime_product_version)

	_dock = EditorDock.new()
	_dock.name = DOCK_NODE_NAME
	_dock.title = DOCK_TITLE
	_dock.layout_key = DOCK_LAYOUT_KEY
	_dock.default_slot = EditorDock.DOCK_SLOT_BOTTOM
	_dock.available_layouts = EditorDock.DOCK_LAYOUT_HORIZONTAL | EditorDock.DOCK_LAYOUT_FLOATING
	_dock.global = false
	_dock.closable = true
	_update_dock_chrome()

	_dock_view = TestsDockView.new()
	_dock_view.set_ui_scale(EditorThemeHelper.resolve_editor_scale())
	_dock_view.bind_view_model(_view_model)
	_dock_view.run_all_requested.connect(_on_run_all_requested)
	_dock_view.stop_requested.connect(_on_stop_requested)
	_dock_view.retry_cli_requested.connect(_on_retry_cli_requested)
	_dock.add_child(_dock_view)

	_unsaved_dialog = UnsavedChangesDialog.new()
	_unsaved_dialog.choice_selected.connect(_on_unsaved_choice_selected)
	_dock.add_child(_unsaved_dialog)

	_view_model.layout_mode_changed.connect(_on_layout_mode_changed)
	_view_model.runtime_state_changed.connect(_on_runtime_state_changed)
	_view_model.cli_state_changed.connect(_on_cli_view_state_changed)
	_view_model.run_state_changed.connect(_on_run_view_state_changed)
	_view_model.preferences_changed.connect(_on_preferences_changed)
	_dock.closed.connect(_on_dock_closed)

	add_dock(_dock)
	set_process(true)


func _process(_delta: float) -> void:
	if _bridge != null:
		_bridge.poll()


func _exit_tree() -> void:
	set_process(false)
	_teardown_owned_dock()


func _disable_plugin() -> void:
	set_process(false)
	_dispose_bridge()
	_restore_bottom_split_state()


func _get_window_layout(p_configuration: ConfigFile) -> void:
	if _view_model != null:
		_view_model.save_layout_to_config(p_configuration)


func _set_window_layout(p_configuration: ConfigFile) -> void:
	if _view_model == null:
		return
	_view_model.load_layout_from_config(p_configuration)
	_reconcile_dock_layout_mode()


## Returns the single plugin-owned EditorDock, or null when inactive.
func get_tests_dock() -> EditorDock:
	return _dock


## Returns the root TestsDockView control, or null when inactive.
func get_tests_dock_view() -> TestsDockView:
	return _dock_view


## Returns the shared editor view model, or null when inactive.
func get_view_model() -> EditorViewModel:
	return _view_model


## Returns the active asynchronous CLI bridge, or null when inactive.
func get_cli_bridge() -> CliBridge:
	return _bridge


## Returns the unsaved-changes tracker for harness inspection and testing.
func get_unsaved_tracker() -> UnsavedChangesTracker:
	return _unsaved_tracker


## Returns the unsaved-changes confirmation dialog for harness inspection and testing.
func get_unsaved_dialog() -> UnsavedChangesDialog:
	return _unsaved_dialog


## Requests a test run, prompting if open editor files have unsaved changes.
func request_run_tests(
		p_selectors: PackedStringArray = PackedStringArray(),
		p_extra_arguments: PackedStringArray = PackedStringArray()
) -> void:
	if _bridge == null or _view_model == null:
		return
	if not _view_model.can_execute_tests():
		return
	var launch: Callable = func() -> void:
		if _bridge != null:
			var started_request_id: String = _bridge.run_tests(p_selectors, p_extra_arguments)
			if not started_request_id.is_empty():
				_tracked_run_request_id = started_request_id
	_dispatch_with_unsaved_guard(launch)


## Requests test discovery (`list --json`), prompting if open editor files have unsaved changes.
func request_discover_tests(
		p_selectors: PackedStringArray = PackedStringArray(),
		p_extra_arguments: PackedStringArray = PackedStringArray()
) -> void:
	if _bridge == null or _view_model == null:
		return
	if not _view_model.can_execute_tests():
		return
	var launch: Callable = func() -> void:
		if _bridge != null:
			_bridge.discover(p_selectors, p_extra_arguments)
	_dispatch_with_unsaved_guard(launch)


func _dispatch_with_unsaved_guard(p_launch_callable: Callable) -> void:
	var unsaved_files: PackedStringArray = (
			_unsaved_tracker.get_unsaved_files() if _unsaved_tracker != null
			else PackedStringArray()
	)
	if unsaved_files.is_empty():
		p_launch_callable.call()
		return
	_pending_run_callable = p_launch_callable
	if is_instance_valid(_unsaved_dialog):
		_unsaved_dialog.configure_unsaved_files(
				unsaved_files,
				EditorThemeHelper.resolve_editor_scale()
		)
		_unsaved_dialog.popup_prompt()


func _dispose_bridge() -> void:
	_pending_run_callable = Callable()
	_tracked_run_request_id = ""
	if _bridge != null:
		if _bridge.cli_status_changed.is_connected(_on_cli_status_changed):
			_bridge.cli_status_changed.disconnect(_on_cli_status_changed)
		if _bridge.state_changed.is_connected(_on_bridge_state_changed):
			_bridge.state_changed.disconnect(_on_bridge_state_changed)
		if _bridge.request_completed.is_connected(_on_bridge_request_completed):
			_bridge.request_completed.disconnect(_on_bridge_request_completed)
		_bridge.dispose()
		_bridge = null


func _teardown_owned_dock() -> void:
	_dispose_bridge()
	_restore_bottom_split_state()
	if _view_model != null:
		if _view_model.layout_mode_changed.is_connected(_on_layout_mode_changed):
			_view_model.layout_mode_changed.disconnect(_on_layout_mode_changed)
		if _view_model.runtime_state_changed.is_connected(_on_runtime_state_changed):
			_view_model.runtime_state_changed.disconnect(_on_runtime_state_changed)
		if _view_model.cli_state_changed.is_connected(_on_cli_view_state_changed):
			_view_model.cli_state_changed.disconnect(_on_cli_view_state_changed)
		if _view_model.run_state_changed.is_connected(_on_run_view_state_changed):
			_view_model.run_state_changed.disconnect(_on_run_view_state_changed)
		if _view_model.preferences_changed.is_connected(_on_preferences_changed):
			_view_model.preferences_changed.disconnect(_on_preferences_changed)
	if is_instance_valid(_unsaved_dialog):
		if _unsaved_dialog.choice_selected.is_connected(_on_unsaved_choice_selected):
			_unsaved_dialog.choice_selected.disconnect(_on_unsaved_choice_selected)
	if is_instance_valid(_dock_view):
		if _dock_view.run_all_requested.is_connected(_on_run_all_requested):
			_dock_view.run_all_requested.disconnect(_on_run_all_requested)
		if _dock_view.stop_requested.is_connected(_on_stop_requested):
			_dock_view.stop_requested.disconnect(_on_stop_requested)
		if _dock_view.retry_cli_requested.is_connected(_on_retry_cli_requested):
			_dock_view.retry_cli_requested.disconnect(_on_retry_cli_requested)
		_dock_view.dispose()
	if is_instance_valid(_dock):
		if _dock.closed.is_connected(_on_dock_closed):
			_dock.closed.disconnect(_on_dock_closed)
		remove_dock(_dock)
		if _dock.get_parent() != null:
			_dock.get_parent().remove_child(_dock)
		_dock.queue_free()
	_dock = null
	_dock_view = null
	_unsaved_dialog = null
	_unsaved_tracker = null
	_view_model = null


func _on_cli_status_changed(p_status_info: Dictionary[String, Variant]) -> void:
	if _view_model != null:
		_view_model.apply_cli_status(p_status_info)


func _is_tracked_primary_request(p_request_id: String) -> bool:
	if p_request_id.is_empty():
		return false
	if _bridge != null and not _bridge.latest_primary_request_id.is_empty():
		_tracked_run_request_id = _bridge.latest_primary_request_id
	if _tracked_run_request_id.is_empty():
		return false
	return p_request_id == _tracked_run_request_id


func _on_bridge_state_changed(
		p_request_id: String,
		_state: int,
		p_snapshot: Dictionary[String, Variant]
) -> void:
	if _view_model == null or not _is_tracked_primary_request(p_request_id):
		return
	var command_kind: int = int(p_snapshot.get("command_kind", JsonlStreamParser.CommandKind.RUN))
	if (
			command_kind == JsonlStreamParser.CommandKind.RUN
			or command_kind == JsonlStreamParser.CommandKind.WATCH
			or command_kind == JsonlStreamParser.CommandKind.BENCH
	):
		_view_model.apply_run_snapshot(p_snapshot)


func _on_bridge_request_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> void:
	if _view_model == null or not _is_tracked_primary_request(p_request_id):
		return
	var command_kind: int = int(p_result.get("command_kind", JsonlStreamParser.CommandKind.RUN))
	if (
			command_kind == JsonlStreamParser.CommandKind.RUN
			or command_kind == JsonlStreamParser.CommandKind.WATCH
			or command_kind == JsonlStreamParser.CommandKind.BENCH
	):
		_view_model.apply_run_snapshot(p_result)


func _on_run_all_requested() -> void:
	request_run_tests()


func _on_stop_requested() -> void:
	if _bridge != null:
		_bridge.cancel_active()


func _on_retry_cli_requested() -> void:
	if _view_model != null:
		_view_model.refresh_runtime()
	if _bridge != null and _view_model != null:
		var resolved_root: String = _resolve_project_root()
		if resolved_root != _bridge.project_root:
			_bridge.set_project_root(resolved_root, _view_model.runtime_product_version)
		else:
			_bridge.probe_cli(_view_model.runtime_product_version)


func _on_unsaved_choice_selected(p_choice: int) -> void:
	var launch: Callable = _pending_run_callable
	_pending_run_callable = Callable()
	if p_choice == UnsavedChangesDialog.Choice.CANCEL:
		return
	if p_choice == UnsavedChangesDialog.Choice.SAVE_AND_RUN and _unsaved_tracker != null:
		_unsaved_tracker.save_all_unsaved()
	if launch.is_valid():
		launch.call()


func _on_layout_mode_changed(_layout_mode: int) -> void:
	_reconcile_dock_layout_mode()


func _on_runtime_state_changed() -> void:
	_update_dock_chrome()


func _on_cli_view_state_changed() -> void:
	_update_dock_chrome()


func _on_run_view_state_changed() -> void:
	_update_dock_chrome()


func _on_preferences_changed() -> void:
	if is_inside_tree():
		queue_save_layout()


func _on_dock_closed() -> void:
	_restore_bottom_split_state()


func _update_dock_chrome() -> void:
	if not is_instance_valid(_dock) or _view_model == null:
		return
	if not _view_model.is_runtime_healthy() or _view_model.should_show_cli_diagnosis():
		_dock.icon_name = &"StatusWarning"
		return
	match _view_model.run_state:
		JsonlStreamParser.BridgeState.RUNNING:
			_dock.icon_name = &"Play"
		JsonlStreamParser.BridgeState.FAILED, \
		JsonlStreamParser.BridgeState.ERROR, \
		JsonlStreamParser.BridgeState.INCOMPLETE:
			_dock.icon_name = &"StatusError"
		JsonlStreamParser.BridgeState.STRICT_FAILED, \
		JsonlStreamParser.BridgeState.STALE, \
		JsonlStreamParser.BridgeState.CANCELED:
			_dock.icon_name = &"StatusWarning"
		_:
			_dock.icon_name = &"StatusSuccess"


func _reconcile_dock_layout_mode() -> void:
	if not is_instance_valid(_dock) or _view_model == null:
		return
	if _view_model.layout_mode == EditorViewModel.LayoutMode.EXPANDED:
		_dock.make_visible()
		_apply_expanded_bottom_split_state()
	else:
		_restore_bottom_split_state()


func _apply_expanded_bottom_split_state() -> void:
	if not is_instance_valid(_dock):
		return
	var ui_scale: float = EditorThemeHelper.resolve_editor_scale()
	if not _expanded_layout_applied:
		_saved_dock_minimum_height = _dock.custom_minimum_size.y
	_dock.custom_minimum_size.y = maxf(
			_saved_dock_minimum_height,
			float(EditorThemeHelper.scaled_int(_EXPANDED_MIN_HEIGHT_LOGICAL, ui_scale))
	)
	var bottom_split: SplitContainer = _find_bottom_split_container()
	if bottom_split != null:
		if not _has_saved_split_offset:
			_saved_split_offset = bottom_split.split_offset
			_has_saved_split_offset = true
		var total_height: float = bottom_split.size.y
		if total_height > 0.0:
			var minimum_upper: float = float(
					EditorThemeHelper.scaled_int(_MIN_UPPER_VIEWPORT_HEIGHT_LOGICAL, ui_scale)
			)
			var desired_dock_height: float = minf(
					total_height * _EXPANDED_HEIGHT_RATIO,
					maxf(0.0, total_height - minimum_upper)
			)
			var target_offset: int = -roundi(desired_dock_height)
			bottom_split.split_offset = mini(bottom_split.split_offset, target_offset)
	_expanded_layout_applied = true


func _restore_bottom_split_state() -> void:
	if is_instance_valid(_dock) and _expanded_layout_applied:
		_dock.custom_minimum_size.y = _saved_dock_minimum_height
	if _has_saved_split_offset:
		var bottom_split: SplitContainer = _find_bottom_split_container()
		if bottom_split != null:
			bottom_split.split_offset = _saved_split_offset
	_has_saved_split_offset = false
	_saved_split_offset = 0
	_saved_dock_minimum_height = 0.0
	_expanded_layout_applied = false


func _find_bottom_split_container() -> SplitContainer:
	if not is_instance_valid(_dock):
		return null
	var dock_host: Node = _dock.get_parent()
	if dock_host == null or dock_host.get_class() != "EditorBottomPanel":
		return null
	var parent_split: Node = dock_host.get_parent()
	if parent_split is SplitContainer:
		return parent_split as SplitContainer
	return null


func _resolve_project_root() -> String:
	return ProjectSettings.globalize_path("res://").simplify_path().rstrip("/\\")


func _resolve_project_display_name() -> String:
	var configured_name: String = str(
			ProjectSettings.get_setting("application/config/name", "")
	).strip_edges()
	if not configured_name.is_empty():
		return configured_name
	var absolute_root: String = _resolve_project_root()
	var directory_name: String = absolute_root.get_file().strip_edges()
	if not directory_name.is_empty():
		return directory_name
	return "Project"
