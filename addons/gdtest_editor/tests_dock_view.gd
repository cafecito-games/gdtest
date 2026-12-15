## Root control hosted inside the gdtest Tests EditorDock.
@tool
extends VBoxContainer

## Emitted when the user requests running all tests from either shell.
signal run_all_requested
## Emitted when the user requests running the currently matching Explorer tests.
signal run_matching_requested
## Emitted when the user requests running every test in a directory regardless of active filters.
signal run_entire_directory_requested(directory_path: String)
## Emitted when the user requests running only the visible filtered subset inside a directory.
signal run_directory_subset_requested(directory_path: String)
## Emitted when the user requests running an entire suite regardless of active filters.
signal run_entire_suite_requested(suite_id: String)
## Emitted when the user requests running only the visible filtered subset of a suite.
signal run_suite_subset_requested(suite_id: String)
## Emitted when the user requests refreshing the authoritative Explorer preview.
signal refresh_preview_requested
## Emitted when the user requests opening the Save Profile dialog.
signal save_profile_requested
## Emitted when the user triggers a Benchmarks workspace action.
signal benchmark_action_requested(action: String, payload: Dictionary[String, Variant])
## Emitted when the user requests running only one project test file.
signal run_file_requested(file_path: String)
## Emitted when the user requests rerunning only the exact failing stable test IDs.
signal rerun_failed_requested(case_ids: PackedStringArray)
## Emitted when the user requests running only one stable test case ID.
signal run_case_requested(case_id: String)
## Emitted when the user requests rerunning the selected historical run from Summary.
signal rerun_historical_selection_requested
## Emitted when the user requests rerunning one case from a historical Summary run inspector.
signal rerun_historical_case_requested(run_number: int, case_id: String)
## Emitted when the user activates a validated source location link.
signal open_source_requested(location: Dictionary[String, Variant])
## Emitted when the user requests stopping the currently active test run.
signal stop_requested
## Emitted when the user requests re-checking the gdtest runtime and CLI availability.
signal retry_cli_requested
## Emitted when a Settings action occurs (`draft_edited`, `apply`, `revert`, `reload`, etc.).
signal settings_action_requested(action: String)
## Emitted when the user selects a watch mode from either shell's watch strip.
signal watch_mode_selected(mode: int)
## Emitted when the user clicks Stop on either shell's watch strip.
signal watch_stop_requested
## Emitted when the user opens the Shortcuts dialog from either shell.
signal shortcuts_requested

## Compact bottom-dock runner shell script.
const CompactRunnerShell = preload("res://addons/gdtest_editor/compact_runner_shell.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Expanded workspace shell script.
const ExpandedWorkspaceShell = preload("res://addons/gdtest_editor/expanded_workspace_shell.gd")

var _view_model: EditorViewModel
var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _compact_shell: CompactRunnerShell
var _expanded_shell: ExpandedWorkspaceShell
var _next_progress_msec: int = 0
var _polling: bool = false
var _stream_dirty: bool = false
var _bound_signals: bool = false


func _init() -> void:
	name = "TestsDockView"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	clip_contents = true
	add_theme_constant_override(&"separation", 0)
	_build_shells()


func _ready() -> void:
	if _ui_scale <= 0.0:
		_ui_scale = EditorThemeHelper.resolve_editor_scale()
	apply_theme_refresh()


func _exit_tree() -> void:
	dispose()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _applying_theme:
		apply_theme_refresh()


## Attaches the shared view model to this dock view and synchronizes both shells.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_disconnect_view_model()
	_view_model = p_view_model
	if _view_model == null:
		return
	_connect_view_model()
	_sync_from_view_model()


## Sets an explicit UI scale factor and refreshes both shells immediately.
func set_ui_scale(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	apply_theme_refresh()


## Re-applies theme colors, icons, typography, and scale to both shells.
func apply_theme_refresh() -> void:
	if _applying_theme:
		return
	_applying_theme = true
	_compact_shell.apply_theme(_ui_scale)
	_expanded_shell.apply_theme(_ui_scale)
	_applying_theme = false


## Disconnects all signal handlers cleanly so teardown leaves zero dangling references.
func dispose() -> void:
	_stream_dirty = false
	_polling = false
	_compact_shell.get_test_tree().bind_view_model(null)
	_disconnect_view_model()


## Returns the bound view model, or null if detached.
func get_view_model() -> EditorViewModel:
	return _view_model


## Returns the compact bottom-dock runner shell.
func get_compact_shell() -> CompactRunnerShell:
	return _compact_shell


## Returns the expanded workspace shell.
func get_expanded_shell() -> ExpandedWorkspaceShell:
	return _expanded_shell


## Returns whether setup guidance is visible in the currently active shell.
func is_setup_guidance_visible() -> bool:
	if _expanded_shell.visible:
		return _expanded_shell.is_setup_guidance_visible()
	return _compact_shell.is_setup_guidance_visible()


## Returns whether the CLI diagnosis banner is visible in the currently active shell.
func is_cli_diagnosis_visible() -> bool:
	if _expanded_shell.visible:
		return _expanded_shell.is_cli_diagnosis_visible()
	return _compact_shell.is_cli_diagnosis_visible()


## Returns whether test execution actions are disabled in both shells.
func are_execution_actions_disabled() -> bool:
	return (
			_compact_shell.are_execution_actions_disabled()
			and _expanded_shell.are_execution_actions_disabled()
	)


func _build_shells() -> void:
	_compact_shell = CompactRunnerShell.new()
	_compact_shell.run_all_requested.connect(_on_run_all_requested)
	_compact_shell.run_file_requested.connect(_on_run_file_requested)
	_compact_shell.rerun_failed_requested.connect(_on_rerun_failed_requested)
	_compact_shell.run_case_requested.connect(_on_run_case_requested)
	_compact_shell.open_source_requested.connect(_on_open_source_requested)
	_compact_shell.stop_requested.connect(_on_stop_requested)
	_compact_shell.expand_requested.connect(_on_expand_requested)
	_compact_shell.recheck_runtime_requested.connect(_on_recheck_runtime_requested)
	_compact_shell.retry_cli_requested.connect(_on_retry_cli_requested)
	_compact_shell.split_offset_changed.connect(_on_compact_split_offset_changed)
	_compact_shell.watch_mode_selected.connect(_on_watch_mode_selected)
	_compact_shell.watch_stop_requested.connect(_on_watch_stop_requested)
	_compact_shell.shortcuts_requested.connect(_on_shortcuts_requested)
	add_child(_compact_shell)

	_expanded_shell = ExpandedWorkspaceShell.new()
	_expanded_shell.visible = false
	_expanded_shell.run_all_requested.connect(_on_run_all_requested)
	_expanded_shell.run_matching_requested.connect(_on_run_matching_requested)
	_expanded_shell.run_entire_directory_requested.connect(_on_run_entire_directory_requested)
	_expanded_shell.run_directory_subset_requested.connect(_on_run_directory_subset_requested)
	_expanded_shell.run_entire_suite_requested.connect(_on_run_entire_suite_requested)
	_expanded_shell.run_suite_subset_requested.connect(_on_run_suite_subset_requested)
	_expanded_shell.run_case_requested.connect(_on_run_case_requested)
	_expanded_shell.rerun_historical_selection_requested.connect(
			_on_rerun_historical_selection_requested
	)
	_expanded_shell.rerun_historical_case_requested.connect(_on_rerun_historical_case_requested)
	_expanded_shell.open_source_requested.connect(_on_open_source_requested)
	_expanded_shell.refresh_preview_requested.connect(_on_refresh_preview_requested)
	_expanded_shell.save_profile_requested.connect(_on_save_profile_requested)
	_expanded_shell.benchmark_action_requested.connect(_on_benchmark_action_requested)
	_expanded_shell.stop_requested.connect(_on_stop_requested)
	_expanded_shell.restore_dock_requested.connect(_on_restore_dock_requested)
	_expanded_shell.view_selected.connect(_on_view_selected)
	_expanded_shell.recheck_runtime_requested.connect(_on_recheck_runtime_requested)
	_expanded_shell.retry_cli_requested.connect(_on_retry_cli_requested)
	_expanded_shell.split_offset_changed.connect(_on_expanded_split_offset_changed)
	_expanded_shell.settings_action_requested.connect(_on_settings_action_requested)
	_expanded_shell.watch_mode_selected.connect(_on_watch_mode_selected)
	_expanded_shell.watch_stop_requested.connect(_on_watch_stop_requested)
	_expanded_shell.shortcuts_requested.connect(_on_shortcuts_requested)
	add_child(_expanded_shell)


func _connect_view_model() -> void:
	if _view_model == null or _bound_signals:
		return
	_view_model.layout_mode_changed.connect(_on_layout_mode_changed)
	_view_model.active_view_changed.connect(_on_active_view_changed)
	_view_model.runtime_state_changed.connect(_on_runtime_state_changed)
	_view_model.cli_state_changed.connect(_on_cli_state_changed)
	_view_model.run_state_changed.connect(_on_run_state_changed)
	_view_model.results_changed.connect(_on_results_changed)
	_view_model.selection_changed.connect(_on_selection_changed)
	_view_model.filter_changed.connect(_on_filter_changed)
	_view_model.active_script_changed.connect(_on_active_script_changed)
	_view_model.explorer_state_changed.connect(_on_explorer_state_changed)
	_view_model.run_history_changed.connect(_on_run_history_changed)
	_view_model.benchmark_state_changed.connect(_on_benchmark_state_changed)
	_view_model.settings_state_changed.connect(_on_settings_state_changed)
	_view_model.project_display_name_changed.connect(_on_project_display_name_changed)
	_view_model.split_offsets_changed.connect(_on_split_offsets_changed)
	_view_model.watch_state.state_changed.connect(_on_watch_state_changed)
	_bound_signals = true


func _disconnect_view_model() -> void:
	if _view_model == null or not _bound_signals:
		_bound_signals = false
		return
	if _view_model.layout_mode_changed.is_connected(_on_layout_mode_changed):
		_view_model.layout_mode_changed.disconnect(_on_layout_mode_changed)
	if _view_model.active_view_changed.is_connected(_on_active_view_changed):
		_view_model.active_view_changed.disconnect(_on_active_view_changed)
	if _view_model.runtime_state_changed.is_connected(_on_runtime_state_changed):
		_view_model.runtime_state_changed.disconnect(_on_runtime_state_changed)
	if _view_model.cli_state_changed.is_connected(_on_cli_state_changed):
		_view_model.cli_state_changed.disconnect(_on_cli_state_changed)
	if _view_model.run_state_changed.is_connected(_on_run_state_changed):
		_view_model.run_state_changed.disconnect(_on_run_state_changed)
	if _view_model.results_changed.is_connected(_on_results_changed):
		_view_model.results_changed.disconnect(_on_results_changed)
	if _view_model.selection_changed.is_connected(_on_selection_changed):
		_view_model.selection_changed.disconnect(_on_selection_changed)
	if _view_model.filter_changed.is_connected(_on_filter_changed):
		_view_model.filter_changed.disconnect(_on_filter_changed)
	if _view_model.active_script_changed.is_connected(_on_active_script_changed):
		_view_model.active_script_changed.disconnect(_on_active_script_changed)
	if _view_model.explorer_state_changed.is_connected(_on_explorer_state_changed):
		_view_model.explorer_state_changed.disconnect(_on_explorer_state_changed)
	if _view_model.run_history_changed.is_connected(_on_run_history_changed):
		_view_model.run_history_changed.disconnect(_on_run_history_changed)
	if _view_model.benchmark_state_changed.is_connected(_on_benchmark_state_changed):
		_view_model.benchmark_state_changed.disconnect(_on_benchmark_state_changed)
	if _view_model.settings_state_changed.is_connected(_on_settings_state_changed):
		_view_model.settings_state_changed.disconnect(_on_settings_state_changed)
	if _view_model.project_display_name_changed.is_connected(_on_project_display_name_changed):
		_view_model.project_display_name_changed.disconnect(_on_project_display_name_changed)
	if _view_model.split_offsets_changed.is_connected(_on_split_offsets_changed):
		_view_model.split_offsets_changed.disconnect(_on_split_offsets_changed)
	if _view_model.watch_state.state_changed.is_connected(_on_watch_state_changed):
		_view_model.watch_state.state_changed.disconnect(_on_watch_state_changed)
	_bound_signals = false


func _sync_from_view_model() -> void:
	if _view_model == null:
		return
	var is_expanded: bool = _view_model.layout_mode == EditorViewModel.LayoutMode.EXPANDED
	_compact_shell.get_test_tree().set_paused(is_expanded)
	_compact_shell.visible = not is_expanded
	_expanded_shell.visible = is_expanded
	_compact_shell.bind_view_model(_view_model)
	_expanded_shell.bind_view_model(_view_model)


func _on_layout_mode_changed(_layout_mode: int) -> void:
	_sync_from_view_model()


func _on_active_view_changed(_active_view: int) -> void:
	if _view_model != null:
		_expanded_shell.bind_view_model(_view_model)


func _on_runtime_state_changed() -> void:
	_sync_from_view_model()


func _on_cli_state_changed() -> void:
	_sync_from_view_model()


## Keep model and history signals synchronous, but paint only after all requests yield.
func begin_stream_poll() -> void:
	_polling = true


## Flush the current model only, even if the primary request changed during dispatch.
func end_stream_poll() -> void:
	_polling = false
	if not _stream_dirty or _view_model == null:
		return
	var now: int = Time.get_ticks_msec()
	if _view_model.is_running() and not _view_model.cancel_pending and now < _next_progress_msec:
		return
	_next_progress_msec = now + 75
	_stream_dirty = false
	_on_results_changed()


func _on_run_state_changed() -> void:
	_on_results_changed()


func _on_results_changed() -> void:
	if _polling:
		_stream_dirty = true
		return
	if _view_model == null:
		return
	if _compact_shell.visible:
		_compact_shell.bind_view_model(_view_model)
	if _expanded_shell.visible:
		_expanded_shell.refresh_results(_view_model)


func _on_selection_changed(_selected_case_id: String, _selected_file_path: String) -> void:
	_on_results_changed()


func _on_filter_changed() -> void:
	if _view_model == null:
		return
	if _compact_shell.visible:
		_compact_shell.bind_view_model(_view_model)
	if _expanded_shell.visible:
		_expanded_shell.refresh_results(_view_model, true)


func _on_explorer_state_changed() -> void:
	_expanded_shell.get_explorer_cases_view().invalidate_matches()
	if _view_model != null and _expanded_shell.visible:
		_expanded_shell.bind_view_model(_view_model)


func _on_run_history_changed() -> void:
	if _view_model == null or _view_model.active_view != EditorViewModel.WorkspaceView.SUMMARY:
		return
	if _polling:
		_stream_dirty = true
		return
	if _expanded_shell.visible:
		_expanded_shell.bind_view_model(_view_model)


func _on_benchmark_state_changed() -> void:
	if _view_model == null or _view_model.active_view != EditorViewModel.WorkspaceView.BENCHMARKS:
		return
	if _expanded_shell.visible:
		_expanded_shell.bind_view_model(_view_model)


func _on_settings_state_changed() -> void:
	if _view_model == null or _view_model.active_view != EditorViewModel.WorkspaceView.SETTINGS:
		return
	if _expanded_shell.visible:
		_expanded_shell.bind_view_model(_view_model)


func _on_active_script_changed(_relative_path: String) -> void:
	if _view_model != null and _compact_shell.visible:
		_compact_shell.bind_view_model(_view_model)


func _on_project_display_name_changed(_display_name: String) -> void:
	if _view_model != null:
		_expanded_shell.bind_view_model(_view_model)


func _on_split_offsets_changed(_compact_offset: int, _expanded_offset: int) -> void:
	_sync_from_view_model()


func _on_run_all_requested() -> void:
	run_all_requested.emit()


func _on_run_matching_requested() -> void:
	run_matching_requested.emit()


func _on_run_entire_directory_requested(p_directory_path: String) -> void:
	run_entire_directory_requested.emit(p_directory_path)


func _on_run_directory_subset_requested(p_directory_path: String) -> void:
	run_directory_subset_requested.emit(p_directory_path)


func _on_run_entire_suite_requested(p_suite_id: String) -> void:
	run_entire_suite_requested.emit(p_suite_id)


func _on_run_suite_subset_requested(p_suite_id: String) -> void:
	run_suite_subset_requested.emit(p_suite_id)


func _on_refresh_preview_requested() -> void:
	refresh_preview_requested.emit()


func _on_save_profile_requested() -> void:
	save_profile_requested.emit()


func _on_benchmark_action_requested(
		p_action: String,
		p_payload: Dictionary[String, Variant]
) -> void:
	benchmark_action_requested.emit(p_action, p_payload)


func _on_run_file_requested(p_file_path: String) -> void:
	run_file_requested.emit(p_file_path)


func _on_rerun_failed_requested(p_case_ids: PackedStringArray) -> void:
	rerun_failed_requested.emit(p_case_ids)


func _on_run_case_requested(p_case_id: String) -> void:
	run_case_requested.emit(p_case_id)


func _on_rerun_historical_selection_requested() -> void:
	rerun_historical_selection_requested.emit()


func _on_rerun_historical_case_requested(p_run_number: int, p_case_id: String) -> void:
	rerun_historical_case_requested.emit(p_run_number, p_case_id)


func _on_open_source_requested(p_location: Dictionary[String, Variant]) -> void:
	open_source_requested.emit(p_location)


func _on_stop_requested() -> void:
	stop_requested.emit()


func _on_expand_requested() -> void:
	if _view_model != null:
		_view_model.set_layout_mode(EditorViewModel.LayoutMode.EXPANDED)


func _on_restore_dock_requested() -> void:
	if _view_model != null:
		_view_model.set_layout_mode(EditorViewModel.LayoutMode.COMPACT)


func _on_view_selected(p_view: int) -> void:
	if _view_model != null:
		_view_model.set_active_view(p_view)


func _on_recheck_runtime_requested() -> void:
	if _view_model != null:
		_view_model.refresh_runtime()
	retry_cli_requested.emit()


func _on_retry_cli_requested() -> void:
	retry_cli_requested.emit()


func _on_compact_split_offset_changed(p_offset: int) -> void:
	if _view_model != null:
		_view_model.set_compact_split_offset(p_offset)


func _on_expanded_split_offset_changed(p_offset: int) -> void:
	if _view_model != null:
		_view_model.set_expanded_split_offset(p_offset)


func _on_settings_action_requested(p_action: String) -> void:
	settings_action_requested.emit(p_action)


func _on_watch_state_changed() -> void:
	if _view_model == null:
		return
	_compact_shell.get_watch_status_bar().bind_view_model(_view_model)
	_expanded_shell.get_watch_status_bar().bind_view_model(_view_model)


func _on_watch_mode_selected(p_mode: int) -> void:
	watch_mode_selected.emit(p_mode)


func _on_watch_stop_requested() -> void:
	watch_stop_requested.emit()


func _on_shortcuts_requested() -> void:
	shortcuts_requested.emit()
