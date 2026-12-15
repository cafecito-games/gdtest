## Optional Godot 4.7 EditorPlugin hosting the resizable Tests dock and asynchronous CLI bridge.
@tool
extends EditorPlugin

## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Explorer bridge controller script.
const ExplorerController = preload("res://addons/gdtest_editor/explorer_controller.gd")
## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Save profile modal dialog script.
const SaveProfileDialog = preload("res://addons/gdtest_editor/save_profile_dialog.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Fail-closed editor source navigator script.
const SourceNavigator = preload("res://addons/gdtest_editor/source_navigator.gd")
## Fail-closed historical Summary rerun controller script.
const SummaryRerunController = preload("res://addons/gdtest_editor/summary_rerun_controller.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")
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
var _explorer_controller: ExplorerController
var _summary_rerun_controller: SummaryRerunController
var _source_navigator: SourceNavigator
var _unsaved_tracker: UnsavedChangesTracker
var _unsaved_dialog: UnsavedChangesDialog
var _save_profile_dialog: SaveProfileDialog
var _pending_run_callable: Callable = Callable()
var _tracked_run_request_id: String = ""
var _tracked_discovery_request_id: String = ""
var _tracked_config_request_id: String = ""
var _tracked_profiles_request_id: String = ""
var _deferred_baseline_sync: bool = false
var _script_editor_connected: bool = false
var _dock: EditorDock
var _dock_view: TestsDockView
var _bottom_split_state: Dictionary[String, Variant] = {}


func _enter_tree() -> void:
	_teardown_owned_dock()
	var project_root_path: String = _resolve_project_root()
	_view_model = EditorViewModel.new()
	_view_model.set_project_root(project_root_path)
	_view_model.set_project_display_name(_resolve_project_display_name())
	_view_model.refresh_runtime()

	_source_navigator = SourceNavigator.new()
	_unsaved_tracker = UnsavedChangesTracker.new()
	_bridge = CliBridge.new(project_root_path)
	_bridge.cli_status_changed.connect(_on_cli_status_changed)
	_bridge.state_changed.connect(_on_bridge_state_changed)
	_bridge.event_received.connect(_on_bridge_event_received)
	_bridge.request_completed.connect(_on_bridge_request_completed)
	_explorer_controller = ExplorerController.new(_view_model, _bridge)
	_explorer_controller.profile_save_finished.connect(_on_profile_save_finished)
	_explorer_controller.verified_launch_ready.connect(_on_verified_launch_ready)
	_explorer_controller.baseline_sync_needed.connect(_on_baseline_sync_needed)
	_summary_rerun_controller = SummaryRerunController.new(_view_model, _bridge)
	_summary_rerun_controller.verified_rerun_ready.connect(_on_verified_launch_ready)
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
	_dock_view.run_matching_requested.connect(_on_run_matching_requested)
	_dock_view.run_entire_directory_requested.connect(request_run_entire_directory)
	_dock_view.run_directory_subset_requested.connect(_on_run_directory_subset_requested)
	_dock_view.run_entire_suite_requested.connect(request_run_entire_suite)
	_dock_view.run_suite_subset_requested.connect(_on_run_suite_subset_requested)
	_dock_view.run_file_requested.connect(request_run_file)
	_dock_view.rerun_failed_requested.connect(request_rerun_failed)
	_dock_view.run_case_requested.connect(request_run_case)
	_dock_view.rerun_historical_selection_requested.connect(
			_on_rerun_historical_selection_requested
	)
	_dock_view.rerun_historical_case_requested.connect(request_rerun_historical_case)
	_dock_view.open_source_requested.connect(open_source_location)
	_dock_view.refresh_preview_requested.connect(_on_refresh_preview_requested)
	_dock_view.save_profile_requested.connect(open_save_profile_dialog)
	_dock_view.stop_requested.connect(_on_stop_requested)
	_dock_view.retry_cli_requested.connect(_on_retry_cli_requested)
	_dock.add_child(_dock_view)

	_unsaved_dialog = UnsavedChangesDialog.new()
	_unsaved_dialog.choice_selected.connect(_on_unsaved_choice_selected)
	_dock.add_child(_unsaved_dialog)

	_save_profile_dialog = SaveProfileDialog.new()
	_save_profile_dialog.save_confirmed.connect(request_save_profile)
	_dock.add_child(_save_profile_dialog)

	_view_model.layout_mode_changed.connect(_reconcile_dock_layout_mode)
	_view_model.runtime_state_changed.connect(_update_dock_chrome)
	_view_model.cli_state_changed.connect(_update_dock_chrome)
	_view_model.run_state_changed.connect(_update_dock_chrome)
	_view_model.preferences_changed.connect(_on_preferences_changed)
	_view_model.explorer_preview_needed.connect(request_explorer_preview)
	_dock.closed.connect(_restore_bottom_split_state)
	_connect_script_editor_tracking()
	refresh_active_editor_script()

	add_dock(_dock)
	set_process(true)


func _process(_delta: float) -> void:
	if _explorer_controller != null:
		_explorer_controller.poll()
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


## Returns the Explorer preview and profile-save controller for harness inspection and testing.
func get_explorer_controller() -> ExplorerController:
	return _explorer_controller


## Returns the historical Summary rerun preflight controller for harness inspection and testing.
func get_summary_rerun_controller() -> SummaryRerunController:
	return _summary_rerun_controller


## Returns the unsaved-changes tracker for harness inspection and testing.
func get_unsaved_tracker() -> UnsavedChangesTracker:
	return _unsaved_tracker


## Returns the unsaved-changes confirmation dialog for harness inspection and testing.
func get_unsaved_dialog() -> UnsavedChangesDialog:
	return _unsaved_dialog


## Returns the Save Profile modal dialog for harness inspection and testing.
func get_save_profile_dialog() -> SaveProfileDialog:
	return _save_profile_dialog


## Returns the fail-closed source navigator for harness inspection and testing.
func get_source_navigator() -> SourceNavigator:
	return _source_navigator


## Configures the Explorer preview debounce delay in milliseconds (0 dispatches synchronously).
func set_preview_debounce_msec(p_delay_msec: int) -> void:
	if _explorer_controller != null:
		_explorer_controller.set_preview_debounce_msec(p_delay_msec)


## Refreshes the active ScriptEditor file path stored on the view model for `Run file`.
func refresh_active_editor_script() -> void:
	if _view_model == null or _source_navigator == null:
		return
	var active_path: String = _source_navigator.resolve_active_editor_script_path(
			_view_model.project_root
	)
	_view_model.set_active_script_path(active_path)


## Requests a test run, prompting if open editor files have unsaved changes.
func request_run_tests(
		p_selectors: PackedStringArray = PackedStringArray(),
		p_extra_arguments: PackedStringArray = PackedStringArray()
) -> void:
	_request_scoped_run(
			TestResultStore.SCOPE_ALL,
			"All tests",
			"",
			PackedStringArray(),
			p_selectors,
			p_extra_arguments
	)


## Requests running only one validated project test file; never falls back to `Run all`.
func request_run_file(p_file_path: String = "") -> bool:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return false
	var candidate: String = (
			p_file_path if not p_file_path.is_empty()
			else _view_model.resolve_run_file_target()
	)
	var validated: String = SourceLocationResolver.resolve_project_script_path(
			_view_model.project_root,
			candidate
	)
	if validated.is_empty():
		return false
	_request_scoped_run(
			TestResultStore.SCOPE_FILE,
			validated.get_file(),
			validated,
			PackedStringArray(),
			PackedStringArray([validated]),
			PackedStringArray()
	)
	return true


## Requests rerunning only the exact failing stable test IDs; never falls back to `Run all`.
func request_rerun_failed(p_case_ids: PackedStringArray = PackedStringArray()) -> bool:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return false
	var source_ids: PackedStringArray = (
			p_case_ids if not p_case_ids.is_empty()
			else _view_model.get_failed_case_ids()
	)
	var validated_ids: PackedStringArray = PackedStringArray()
	for case_id: String in source_ids:
		if SourceLocationResolver.is_valid_stable_case_id(case_id):
			validated_ids.append(case_id.strip_edges())
	if validated_ids.is_empty():
		return false
	_request_scoped_run(
			TestResultStore.SCOPE_FAILED,
			"Failed (%d)" % validated_ids.size(),
			"",
			validated_ids,
			validated_ids,
			PackedStringArray()
	)
	return true


## Requests running only one validated stable test case ID; never falls back to `Run all`.
func request_run_case(p_case_id: String) -> bool:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return false
	if not SourceLocationResolver.is_valid_stable_case_id(p_case_id):
		return false
	var single_id: PackedStringArray = PackedStringArray([p_case_id.strip_edges()])
	var case_entry: Dictionary[String, Variant] = _view_model.get_result_store().get_case(
			single_id[0]
	)
	var case_label: String = str(case_entry.get("name", "")).strip_edges()
	_request_scoped_run(
			TestResultStore.SCOPE_CASE,
			case_label if not case_label.is_empty() else "Selected test",
			"",
			single_id,
			single_id,
			PackedStringArray()
	)
	return true


## Requests rerunning a historical Summary run fail-closed via unsaved-guard and live preflight.
func request_rerun_historical_selection(p_run_number: int = 0) -> bool:
	if _summary_rerun_controller == null:
		return false
	return _dispatch_historical_preflight(
			_summary_rerun_controller.prepare_historical_rerun(p_run_number)
	)


## Requests rerunning one historical Summary case fail-closed via unsaved-guard and preflight.
func request_rerun_historical_case(p_run_number: int, p_case_id: String) -> bool:
	if _summary_rerun_controller == null:
		return false
	return _dispatch_historical_preflight(
			_summary_rerun_controller.prepare_historical_case_rerun(p_run_number, p_case_id)
	)


func _dispatch_historical_preflight(p_prepared: Dictionary[String, Variant]) -> bool:
	if not bool(p_prepared.get("ok", false)):
		return false
	var run_snapshot: Dictionary[String, Variant] = Framing.to_string_dict(p_prepared.get("run"))
	var started_state: Array[bool] = [true]
	var launch: Callable = func() -> void:
		started_state[0] = (
				_summary_rerun_controller != null
				and _summary_rerun_controller.start_preflight_verification(run_snapshot)
		)
	_dispatch_with_unsaved_guard(launch)
	return started_state[0]


## Requests running the verified Explorer visible subset; fails closed on stale or empty scope.
func request_run_explorer_matching(
		p_directory_filter: String = "",
		p_suite_id_filter: String = ""
) -> bool:
	if _bridge == null or _view_model == null or _explorer_controller == null:
		return false
	if not _view_model.can_execute_tests() or _view_model.is_running():
		return false
	var plan: Dictionary[String, Variant] = _explorer_controller.prepare_matching_launch(
			p_directory_filter,
			p_suite_id_filter
	)
	if not bool(plan.get("ok", false)):
		return false
	var started_state: Array[bool] = [true]
	var launch: Callable = func() -> void:
		started_state[0] = (
				_explorer_controller != null
				and _explorer_controller.start_preflight_verification(plan)
		)
	_dispatch_with_unsaved_guard(launch)
	return started_state[0]


## Requests running every test inside one validated directory ignoring Explorer filters.
func request_run_entire_directory(p_directory_path: String) -> bool:
	if _explorer_controller == null:
		return false
	return _request_plan_run(_explorer_controller.prepare_entire_directory_launch(p_directory_path))


## Requests running every test inside one canonical `--suite-id` ignoring other Explorer filters.
func request_run_entire_suite(p_suite_id: String) -> bool:
	if _explorer_controller == null:
		return false
	return _request_plan_run(_explorer_controller.prepare_entire_suite_launch(p_suite_id))


func _request_plan_run(p_plan: Dictionary[String, Variant]) -> bool:
	if not bool(p_plan.get("ok", false)):
		return false
	_request_scoped_run(
			str(p_plan.get("scope_kind", TestResultStore.SCOPE_ALL)),
			str(p_plan.get("scope_label", "All tests")),
			"",
			p_plan.get("case_ids", PackedStringArray()),
			p_plan.get("selectors", PackedStringArray()),
			p_plan.get("extra_arguments", PackedStringArray()),
			{
				"directory_path": str(p_plan.get("directory_path", "")),
				"suite_id": str(p_plan.get("suite_id", "")),
			}
	)
	return true


## Schedules or immediately runs an authoritative `gdtest list --json` Explorer preview.
func request_explorer_preview(p_immediate: bool = false) -> void:
	if _explorer_controller != null:
		_explorer_controller.request_explorer_preview(p_immediate)


## Opens the Save Profile dialog pre-populated with the Explorer's portable selection.
func open_save_profile_dialog() -> void:
	if _view_model == null or not is_instance_valid(_save_profile_dialog):
		return
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var has_transient: bool = (
			_view_model.failed_only
			or not _view_model.filter_text.strip_edges().is_empty()
	)
	_save_profile_dialog.configure_dialog(
			filter_model.build_portable_profile_selection(),
			_collect_existing_profile_names(),
			filter_model.selected_profile_name,
			has_transient,
			EditorThemeHelper.resolve_editor_scale()
	)
	_save_profile_dialog.popup_prompt()


## Validates and atomically saves the Explorer's portable selection into `gdtest.json`.
func request_save_profile(
		p_profile_name: String,
		p_description: String,
		p_overwrite_confirmed: bool
) -> bool:
	if _explorer_controller == null:
		return false
	return _explorer_controller.request_save_profile(
			p_profile_name,
			p_description,
			p_overwrite_confirmed
	)


## Validates and opens a project-local source location fail-closed in ScriptEditor.
func open_source_location(p_location: Dictionary[String, Variant]) -> Dictionary[String, Variant]:
	if _source_navigator == null or _view_model == null:
		return { "opened": false, "reason": "Source navigator unavailable" }
	return _source_navigator.open_location(
			_view_model.project_root,
			str(p_location.get("file", "")),
			int(p_location.get("line", 0)),
			int(p_location.get("column", 0))
	)


## Requests test discovery (`list --json`), prompting if open editor files have unsaved changes.
func request_discover_tests(
		p_selectors: PackedStringArray = PackedStringArray(),
		p_extra_arguments: PackedStringArray = PackedStringArray()
) -> void:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return
	var launch: Callable = func() -> void:
		if _bridge != null:
			var started_id: String = _bridge.discover(p_selectors, p_extra_arguments)
			if not started_id.is_empty():
				_tracked_discovery_request_id = started_id
	_dispatch_with_unsaved_guard(launch)


func _request_scoped_run(
		p_scope_kind: String,
		p_scope_label: String,
		p_target_file: String,
		p_target_case_ids: PackedStringArray,
		p_selectors: PackedStringArray,
		p_extra_arguments: PackedStringArray,
		p_scope_metadata: Dictionary[String, Variant] = {}
) -> void:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return
	var launch: Callable = func() -> void:
		_start_scoped_run_now(
				p_scope_kind,
				p_scope_label,
				p_target_file,
				p_target_case_ids,
				p_selectors,
				p_extra_arguments,
				p_scope_metadata
		)
	_dispatch_with_unsaved_guard(launch)


func _start_scoped_run_now(
		p_scope_kind: String,
		p_scope_label: String,
		p_target_file: String,
		p_target_case_ids: PackedStringArray,
		p_selectors: PackedStringArray,
		p_extra_arguments: PackedStringArray,
		p_scope_metadata: Dictionary[String, Variant] = {}
) -> void:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return
	var started_request_id: String = _bridge.run_tests(p_selectors, p_extra_arguments)
	if started_request_id.is_empty():
		return
	_tracked_run_request_id = started_request_id
	var full_metadata: Dictionary[String, Variant] = Framing.clone_dict(p_scope_metadata)
	full_metadata["selectors"] = p_selectors.duplicate()
	full_metadata["extra_arguments"] = p_extra_arguments.duplicate()
	if not p_target_file.is_empty():
		full_metadata["target_file"] = p_target_file
	if not p_target_case_ids.is_empty():
		full_metadata["selected_case_ids"] = p_target_case_ids.duplicate()
	_view_model.begin_scoped_run(
			started_request_id,
			p_scope_kind,
			p_scope_label,
			p_target_file,
			p_target_case_ids,
			full_metadata
	)
	var initial_snapshot: Dictionary[String, Variant] = _bridge.get_request_snapshot(
			started_request_id
	)
	if not initial_snapshot.is_empty():
		_view_model.apply_run_snapshot(initial_snapshot)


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
	_reset_tracked_requests()
	if _explorer_controller != null:
		_disconnect_if_connected(
				_explorer_controller.profile_save_finished,
				_on_profile_save_finished
		)
		_disconnect_if_connected(
				_explorer_controller.verified_launch_ready,
				_on_verified_launch_ready
		)
		_disconnect_if_connected(
				_explorer_controller.baseline_sync_needed,
				_on_baseline_sync_needed
		)
		_explorer_controller.reset_tracking()
		_explorer_controller = null
	if _summary_rerun_controller != null:
		_disconnect_if_connected(
				_summary_rerun_controller.verified_rerun_ready,
				_on_verified_launch_ready
		)
		_summary_rerun_controller.reset_tracking()
		_summary_rerun_controller = null
	if _bridge != null:
		_disconnect_if_connected(_bridge.cli_status_changed, _on_cli_status_changed)
		_disconnect_if_connected(_bridge.state_changed, _on_bridge_state_changed)
		_disconnect_if_connected(_bridge.event_received, _on_bridge_event_received)
		_disconnect_if_connected(_bridge.request_completed, _on_bridge_request_completed)
		_bridge.dispose()
		_bridge = null


func _teardown_owned_dock() -> void:
	_disconnect_script_editor_tracking()
	_dispose_bridge()
	_restore_bottom_split_state()
	if _view_model != null:
		_disconnect_if_connected(_view_model.layout_mode_changed, _reconcile_dock_layout_mode)
		_disconnect_if_connected(_view_model.runtime_state_changed, _update_dock_chrome)
		_disconnect_if_connected(_view_model.cli_state_changed, _update_dock_chrome)
		_disconnect_if_connected(_view_model.run_state_changed, _update_dock_chrome)
		_disconnect_if_connected(_view_model.preferences_changed, _on_preferences_changed)
		_disconnect_if_connected(_view_model.explorer_preview_needed, request_explorer_preview)
	if is_instance_valid(_unsaved_dialog):
		_disconnect_if_connected(_unsaved_dialog.choice_selected, _on_unsaved_choice_selected)
	if is_instance_valid(_save_profile_dialog):
		_disconnect_if_connected(_save_profile_dialog.save_confirmed, request_save_profile)
	if is_instance_valid(_dock_view):
		_disconnect_dock_view_signals()
		_dock_view.dispose()
	if is_instance_valid(_dock):
		_disconnect_if_connected(_dock.closed, _restore_bottom_split_state)
		remove_dock(_dock)
		if _dock.get_parent() != null:
			_dock.get_parent().remove_child(_dock)
		_dock.queue_free()
	_dock = null
	_dock_view = null
	_unsaved_dialog = null
	_save_profile_dialog = null
	_unsaved_tracker = null
	_source_navigator = null
	_view_model = null


func _disconnect_dock_view_signals() -> void:
	_disconnect_if_connected(_dock_view.run_all_requested, _on_run_all_requested)
	_disconnect_if_connected(_dock_view.run_matching_requested, _on_run_matching_requested)
	_disconnect_if_connected(
			_dock_view.run_entire_directory_requested,
			request_run_entire_directory
	)
	_disconnect_if_connected(
			_dock_view.run_directory_subset_requested,
			_on_run_directory_subset_requested
	)
	_disconnect_if_connected(_dock_view.run_entire_suite_requested, request_run_entire_suite)
	_disconnect_if_connected(_dock_view.run_suite_subset_requested, _on_run_suite_subset_requested)
	_disconnect_if_connected(_dock_view.run_file_requested, request_run_file)
	_disconnect_if_connected(_dock_view.rerun_failed_requested, request_rerun_failed)
	_disconnect_if_connected(_dock_view.run_case_requested, request_run_case)
	_disconnect_if_connected(
			_dock_view.rerun_historical_selection_requested,
			_on_rerun_historical_selection_requested
	)
	_disconnect_if_connected(
			_dock_view.rerun_historical_case_requested,
			request_rerun_historical_case
	)
	_disconnect_if_connected(_dock_view.open_source_requested, open_source_location)
	_disconnect_if_connected(_dock_view.refresh_preview_requested, _on_refresh_preview_requested)
	_disconnect_if_connected(_dock_view.save_profile_requested, open_save_profile_dialog)
	_disconnect_if_connected(_dock_view.stop_requested, _on_stop_requested)
	_disconnect_if_connected(_dock_view.retry_cli_requested, _on_retry_cli_requested)


static func _disconnect_if_connected(p_signal: Signal, p_callable: Callable) -> void:
	if p_signal.is_connected(p_callable):
		p_signal.disconnect(p_callable)


func _on_cli_status_changed(p_status_info: Dictionary[String, Variant]) -> void:
	if _view_model == null:
		return
	_view_model.apply_cli_status(p_status_info)
	if _view_model.can_execute_tests() and _bridge != null:
		_trigger_background_metadata_sync()


func _trigger_background_metadata_sync(p_include_preview: bool = true) -> void:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return
	if not _view_model.is_running():
		var discovery_id: String = _bridge.discover(
				PackedStringArray(),
				PackedStringArray(["--allow-empty"])
		)
		if not discovery_id.is_empty():
			_tracked_discovery_request_id = discovery_id
	var config_id: String = _bridge.run_config("show")
	if not config_id.is_empty():
		_tracked_config_request_id = config_id
	var profiles_id: String = _bridge.list_profiles()
	if not profiles_id.is_empty():
		_tracked_profiles_request_id = profiles_id
	if p_include_preview and _view_model.get_explorer_filter_model().has_cli_filters():
		request_explorer_preview(true)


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


func _on_bridge_event_received(p_request_id: String, p_record: Dictionary[String, Variant]) -> void:
	if _view_model == null or not _is_tracked_primary_request(p_request_id):
		return
	_view_model.apply_stream_event(p_request_id, p_record)


func _on_bridge_request_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> void:
	if _view_model == null:
		return
	var command_kind: int = int(p_result.get("command_kind", JsonlStreamParser.CommandKind.RUN))
	if command_kind == JsonlStreamParser.CommandKind.LIST:
		_handle_completed_list(p_request_id, p_result)
	elif command_kind == JsonlStreamParser.CommandKind.PROFILES:
		_handle_completed_profiles(p_request_id, p_result)
	elif command_kind == JsonlStreamParser.CommandKind.CONFIG:
		_handle_completed_config(p_request_id, p_result)
	elif _is_tracked_primary_request(p_request_id):
		if (
				command_kind == JsonlStreamParser.CommandKind.RUN
				or command_kind == JsonlStreamParser.CommandKind.WATCH
				or command_kind == JsonlStreamParser.CommandKind.BENCH
		):
			_view_model.apply_run_snapshot(p_result)
			if _deferred_baseline_sync and not _view_model.is_running():
				_deferred_baseline_sync = false
				_trigger_background_metadata_sync(false)
	elif command_kind == JsonlStreamParser.CommandKind.RUN:
		_view_model.record_completed_run_history(p_request_id, p_result)


func _handle_completed_list(p_request_id: String, p_result: Dictionary[String, Variant]) -> void:
	if (
			_summary_rerun_controller != null
			and _summary_rerun_controller.handle_list_completed(p_request_id, p_result)
	):
		return
	if (
			_explorer_controller != null
			and _explorer_controller.handle_list_completed(p_request_id, p_result)
	):
		return
	if p_request_id == _tracked_discovery_request_id and not _view_model.is_running():
		var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
		if not document.is_empty():
			_view_model.apply_discovery_document(document)


func _handle_completed_profiles(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> void:
	if p_request_id == _tracked_profiles_request_id:
		var profiles_document: Dictionary[String, Variant] = Framing.to_string_dict(
				p_result.get("document")
		)
		if not profiles_document.is_empty():
			_view_model.apply_profiles_document(profiles_document)
			_sync_save_profile_dialog_existing_names()


func _handle_completed_config(p_request_id: String, p_result: Dictionary[String, Variant]) -> void:
	if (
			_explorer_controller != null
			and _explorer_controller.handle_config_completed(p_request_id, p_result)
	):
		_sync_save_profile_dialog_existing_names()
		return
	if p_request_id == _tracked_config_request_id:
		var config_document: Dictionary[String, Variant] = Framing.to_string_dict(
				p_result.get("document")
		)
		if not config_document.is_empty():
			_view_model.apply_config_document(config_document)
			_sync_save_profile_dialog_existing_names()


func _on_verified_launch_ready(p_launch_plan: Dictionary[String, Variant]) -> void:
	_start_scoped_run_now(
			str(p_launch_plan.get("scope_kind", TestResultStore.SCOPE_FILTERED)),
			str(p_launch_plan.get("scope_label", "Matching tests")),
			str(p_launch_plan.get("target_file", "")),
			p_launch_plan.get("case_ids", PackedStringArray()),
			p_launch_plan.get("selectors", PackedStringArray()),
			p_launch_plan.get("extra_arguments", PackedStringArray()),
			{
				"directory_path": str(p_launch_plan.get("directory_path", "")),
				"suite_id": str(p_launch_plan.get("suite_id", "")),
				"profile_name": str(p_launch_plan.get("profile_name", "")),
			}
	)


func _on_baseline_sync_needed() -> void:
	if _view_model == null or not _view_model.can_execute_tests():
		return
	if _view_model.is_running():
		_deferred_baseline_sync = true
		return
	_trigger_background_metadata_sync(false)


func _collect_existing_profile_names() -> PackedStringArray:
	var existing_names: PackedStringArray = PackedStringArray()
	if _view_model == null:
		return existing_names
	for profile_variant: Variant in _view_model.get_explorer_filter_model().get_profiles():
		var profile_entry: Dictionary[String, Variant] = Framing.to_string_dict(profile_variant)
		existing_names.append(str(profile_entry.get("name", "")))
	return existing_names


func _sync_save_profile_dialog_existing_names() -> void:
	if not is_instance_valid(_save_profile_dialog) or not _save_profile_dialog.visible:
		return
	_save_profile_dialog.update_existing_profile_names(_collect_existing_profile_names())


func _on_profile_save_finished(p_success: bool, p_error_message: String) -> void:
	if p_success:
		if is_instance_valid(_save_profile_dialog):
			_save_profile_dialog.complete_save()
		return
	if is_instance_valid(_save_profile_dialog):
		_save_profile_dialog.show_error(p_error_message)
	if _bridge != null and _view_model != null and _view_model.can_execute_tests():
		var refresh_config_id: String = _bridge.run_config("show")
		if not refresh_config_id.is_empty():
			_tracked_config_request_id = refresh_config_id


func _on_run_all_requested() -> void:
	request_run_tests()


func _on_run_matching_requested() -> void:
	request_run_explorer_matching()


func _on_run_directory_subset_requested(p_directory_path: String) -> void:
	request_run_explorer_matching(p_directory_path, "")


func _on_run_suite_subset_requested(p_suite_id: String) -> void:
	request_run_explorer_matching("", p_suite_id)


func _on_rerun_historical_selection_requested() -> void:
	request_rerun_historical_selection()


func _on_refresh_preview_requested() -> void:
	var synced_baseline: bool = false
	if _view_model != null and not _view_model.is_running():
		_trigger_background_metadata_sync(false)
		synced_baseline = true
	if _explorer_controller != null:
		_explorer_controller.request_explorer_preview(true, false, true, synced_baseline)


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
	refresh_active_editor_script()


func _on_stop_requested() -> void:
	if _bridge != null:
		_bridge.cancel_active()


func _on_retry_cli_requested() -> void:
	if _view_model != null:
		_view_model.refresh_runtime()
	if _bridge == null or _view_model == null:
		return
	var resolved_root: String = _resolve_project_root()
	_view_model.set_project_root(resolved_root)
	if resolved_root == _bridge.project_root:
		_bridge.probe_cli(_view_model.runtime_product_version)
		return
	if _explorer_controller != null:
		_explorer_controller.reset_tracking()
	if _summary_rerun_controller != null:
		_summary_rerun_controller.reset_tracking()
	_reset_tracked_requests()
	if is_instance_valid(_save_profile_dialog):
		_save_profile_dialog.hide()
	_bridge.set_project_root(resolved_root, _view_model.runtime_product_version)


func _reset_tracked_requests() -> void:
	_tracked_run_request_id = ""
	_tracked_discovery_request_id = ""
	_tracked_config_request_id = ""
	_tracked_profiles_request_id = ""
	_deferred_baseline_sync = false


func _on_unsaved_choice_selected(p_choice: int) -> void:
	var launch: Callable = _pending_run_callable
	_pending_run_callable = Callable()
	if p_choice == UnsavedChangesDialog.Choice.CANCEL:
		return
	if p_choice == UnsavedChangesDialog.Choice.SAVE_AND_RUN and _unsaved_tracker != null:
		_unsaved_tracker.save_all_unsaved()
	if launch.is_valid():
		launch.call()


func _on_preferences_changed() -> void:
	if is_inside_tree():
		queue_save_layout()


func _update_dock_chrome() -> void:
	if not is_instance_valid(_dock) or _view_model == null:
		return
	_dock.icon_name = EditorThemeHelper.dock_tab_icon_name(
			_view_model.is_runtime_healthy(),
			_view_model.should_show_cli_diagnosis(),
			_view_model.run_state
	)


func _reconcile_dock_layout_mode(_layout_mode: int = 0) -> void:
	if not is_instance_valid(_dock) or _view_model == null:
		return
	if _view_model.layout_mode == EditorViewModel.LayoutMode.EXPANDED:
		_dock.make_visible()
		EditorThemeHelper.apply_expanded_bottom_split(
				_dock,
				_bottom_split_state,
				_EXPANDED_MIN_HEIGHT_LOGICAL,
				_EXPANDED_HEIGHT_RATIO,
				_MIN_UPPER_VIEWPORT_HEIGHT_LOGICAL
		)
	else:
		_restore_bottom_split_state()


func _restore_bottom_split_state() -> void:
	EditorThemeHelper.restore_bottom_split(_dock, _bottom_split_state)


func _resolve_project_root() -> String:
	return ProjectSettings.globalize_path("res://").simplify_path().rstrip("/\\")


func _resolve_project_display_name() -> String:
	var configured_name: String = str(
			ProjectSettings.get_setting("application/config/name", "")
	).strip_edges()
	if not configured_name.is_empty():
		return configured_name
	var directory_name: String = _resolve_project_root().get_file().strip_edges()
	return directory_name if not directory_name.is_empty() else "Project"
