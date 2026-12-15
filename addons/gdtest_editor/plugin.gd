## Optional Godot 4.7 EditorPlugin hosting the resizable Tests dock and asynchronous CLI bridge.
@tool
extends EditorPlugin

## Plugin-layer coordinator for Benchmarks workspace actions, dialogs, and CLI requests.
const BenchmarkPluginCoordinator = preload(
		"res://addons/gdtest_editor/benchmark_plugin_coordinator.gd"
)
## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Explorer bridge controller script.
const ExplorerController = preload("res://addons/gdtest_editor/explorer_controller.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Save profile modal dialog script.
const SaveProfileDialog = preload("res://addons/gdtest_editor/save_profile_dialog.gd")
## Settings bridge controller script.
const SettingsController = preload("res://addons/gdtest_editor/settings_controller.gd")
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
## Coordinator owning watch modes, shortcuts, under-cursor execution, and FileSystem menus.
const WatchPluginCoordinator = preload("res://addons/gdtest_editor/watch_plugin_coordinator.gd")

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
var _benchmark_coordinator: BenchmarkPluginCoordinator
var _settings_controller: SettingsController
var _source_navigator: SourceNavigator
var _unsaved_tracker: UnsavedChangesTracker
var _unsaved_dialog: UnsavedChangesDialog
var _save_profile_dialog: SaveProfileDialog
var _watch_coordinator: WatchPluginCoordinator
var _pending_run_callable: Callable = Callable()
var _tracked_run_request_id: String = ""
var _tracked_discovery_request_id: String = ""
var _tracked_profiles_request_id: String = ""
var _deferred_baseline_sync: bool = false
var _dock: EditorDock
var _dock_view: TestsDockView
var _bottom_split_state: Dictionary[String, Variant] = {}


func _enter_tree() -> void:
	_teardown_owned_dock()
	var project_root_path: String = SourceLocationResolver.resolve_project_root()
	_view_model = EditorViewModel.new()
	_view_model.set_project_root(project_root_path)
	_view_model.set_project_display_name(SourceLocationResolver.resolve_project_display_name())
	_view_model.refresh_runtime()

	_source_navigator = SourceNavigator.new()
	_unsaved_tracker = UnsavedChangesTracker.new()
	_bridge = CliBridge.new(project_root_path)
	_explorer_controller = ExplorerController.new(_view_model, _bridge)
	_summary_rerun_controller = SummaryRerunController.new(_view_model, _bridge)
	_settings_controller = SettingsController.new(_view_model, _bridge)
	_sync_bridge_signals(true)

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
	_dock.add_child(_dock_view)
	_benchmark_coordinator = BenchmarkPluginCoordinator.new(
			_view_model,
			_bridge,
			_dock,
			_dispatch_with_unsaved_guard
	)
	_sync_dock_view_signals(true)
	_bridge.probe_cli(_view_model.runtime_expected_product_version)

	_unsaved_dialog = UnsavedChangesDialog.new()
	_unsaved_dialog.choice_selected.connect(_on_unsaved_choice_selected)
	_dock.add_child(_unsaved_dialog)

	_save_profile_dialog = SaveProfileDialog.new()
	_save_profile_dialog.save_confirmed.connect(request_save_profile)
	_dock.add_child(_save_profile_dialog)

	_sync_view_model_signals(true)
	_dock.closed.connect(_restore_bottom_split_state)
	_source_navigator.connect_active_script_tracking(_on_editor_script_changed)
	refresh_active_editor_script()
	_watch_coordinator = WatchPluginCoordinator.new()
	_watch_coordinator.attach(self, _dock, _dock_view, _view_model, _bridge)

	add_dock(_dock)
	set_process(true)
	set_process_shortcut_input(true)


func _process(_delta: float) -> void:
	if _view_model != null and _view_model.get_run_history_store().poll():
		_view_model.notify_run_history_changed()
	if _explorer_controller != null:
		_explorer_controller.poll()
	if _settings_controller != null:
		_settings_controller.poll()
	if _watch_coordinator != null:
		_watch_coordinator.poll()
	if _bridge != null:
		_dock_view.begin_stream_poll()
		_bridge.poll()
		if is_instance_valid(_dock_view):
			_dock_view.end_stream_poll()


func _shortcut_input(p_event: InputEvent) -> void:
	if _watch_coordinator != null and _watch_coordinator.handle_shortcut_input(p_event):
		get_viewport().set_input_as_handled()


func _exit_tree() -> void:
	set_process(false)
	set_process_shortcut_input(false)
	_teardown_owned_dock()


func _disable_plugin() -> void:
	set_process(false)
	set_process_shortcut_input(false)
	if _watch_coordinator != null:
		_watch_coordinator.dispose()
		_watch_coordinator = null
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


## Returns the Benchmarks plugin coordinator for harness inspection and testing.
func get_benchmark_coordinator() -> BenchmarkPluginCoordinator:
	return _benchmark_coordinator


## Returns the Settings inspection, validation, and atomic patch controller for testing.
func get_settings_controller() -> SettingsController:
	return _settings_controller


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


## Returns the watch, shortcut, under-cursor, and FileSystem context-menu coordinator.
func get_watch_coordinator() -> WatchPluginCoordinator:
	return _watch_coordinator


## Runs `p_launch_callable` immediately or after the unsaved-changes confirmation dialog.
func dispatch_with_unsaved_guard(p_launch_callable: Callable) -> void:
	_dispatch_with_unsaved_guard(p_launch_callable)


## Dispatches a scoped run specification dictionary (with optional unsaved-guard bypass).
func run_scoped_request(
		p_specification: Dictionary[String, Variant],
		p_bypass_unsaved_guard: bool = false
) -> bool:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return false
	var normalized: Dictionary[String, Variant] = ExplorerController.normalize_run_specification(
			p_specification
	)
	_dispatch_scoped_run(normalized, p_bypass_unsaved_guard)
	return true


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
	run_scoped_request(
			{
				"scope_kind": TestResultStore.SCOPE_ALL,
				"scope_label": "All tests",
				"selectors": p_selectors,
				"extra_arguments": p_extra_arguments,
			}
	)


## Requests running only one validated project test file; never falls back to `Run all`.
func request_run_file(p_file_path: String = "") -> bool:
	if _explorer_controller == null:
		return false
	var plan: Dictionary[String, Variant] = _explorer_controller.prepare_file_launch(p_file_path)
	return bool(plan.get("ok", false)) and run_scoped_request(plan, false)


## Requests rerunning only the exact failing stable test IDs; never falls back to `Run all`.
func request_rerun_failed(p_case_ids: PackedStringArray = PackedStringArray()) -> bool:
	if _explorer_controller == null:
		return false
	var plan: Dictionary[String, Variant] = _explorer_controller.prepare_failed_launch(p_case_ids)
	return bool(plan.get("ok", false)) and run_scoped_request(plan, false)


## Requests running only one validated stable test case ID; never falls back to `Run all`.
func request_run_case(p_case_id: String) -> bool:
	if _explorer_controller == null:
		return false
	var plan: Dictionary[String, Variant] = _explorer_controller.prepare_case_launch(p_case_id)
	return bool(plan.get("ok", false)) and run_scoped_request(plan, false)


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
	var plan: Dictionary[String, Variant] = _explorer_controller.prepare_entire_directory_launch(
			p_directory_path
	)
	return bool(plan.get("ok", false)) and run_scoped_request(plan, false)


## Requests running every test inside one canonical `--suite-id` ignoring other Explorer filters.
func request_run_entire_suite(p_suite_id: String) -> bool:
	if _explorer_controller == null:
		return false
	var plan: Dictionary[String, Variant] = _explorer_controller.prepare_entire_suite_launch(
			p_suite_id
	)
	return bool(plan.get("ok", false)) and run_scoped_request(plan, false)


## Schedules or immediately runs an authoritative `gdtest list --json` Explorer preview.
func request_explorer_preview(p_immediate: bool = false) -> void:
	if _explorer_controller != null:
		_explorer_controller.request_explorer_preview(p_immediate)


## Opens the Save Profile dialog pre-populated with the Explorer's portable selection.
func open_save_profile_dialog() -> void:
	if _view_model != null and is_instance_valid(_save_profile_dialog):
		_save_profile_dialog.open_for_view_model(
				_view_model,
				EditorThemeHelper.resolve_editor_scale()
		)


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


func _dispatch_scoped_run(
		p_specification: Dictionary[String, Variant],
		p_bypass_unsaved_guard: bool
) -> void:
	if p_bypass_unsaved_guard:
		_start_scoped_run_now(p_specification)
		return
	var launch: Callable = func() -> void: _start_scoped_run_now(p_specification)
	_dispatch_with_unsaved_guard(launch)


func _start_scoped_run_now(p_specification: Dictionary[String, Variant]) -> void:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return
	var selectors: PackedStringArray = p_specification["selectors"] as PackedStringArray
	var extra_arguments: PackedStringArray = p_specification["extra_arguments"] as PackedStringArray
	if _watch_coordinator != null:
		_watch_coordinator.on_manual_run_started(p_specification)
	var started_request_id: String = _bridge.run_tests(selectors, extra_arguments)
	if started_request_id.is_empty():
		if _watch_coordinator != null:
			_watch_coordinator.on_manual_run_completed(JsonlStreamParser.BridgeState.ERROR)
		return
	_tracked_run_request_id = started_request_id
	_view_model.begin_scoped_run(
			started_request_id,
			str(p_specification["scope_kind"]),
			str(p_specification["scope_label"]),
			str(p_specification["target_file"]),
			p_specification["target_case_ids"] as PackedStringArray,
			Framing.to_string_dict(p_specification.get("full_metadata"))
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
	if _view_model != null:
		_view_model.get_run_history_store().clear()
	_pending_run_callable = Callable()
	_reset_tracked_requests()
	_sync_bridge_signals(false)
	if _benchmark_coordinator != null:
		_benchmark_coordinator.dispose()
		_benchmark_coordinator = null
	if _explorer_controller != null:
		_explorer_controller.reset_tracking()
		_explorer_controller = null
	if _summary_rerun_controller != null:
		_summary_rerun_controller.reset_tracking()
		_summary_rerun_controller = null
	if _settings_controller != null:
		if is_instance_valid(_dock_view):
			_bind_signal(
					_dock_view.settings_action_requested,
					_settings_controller.handle_action,
					false
			)
		_settings_controller.dispose()
		_settings_controller = null
	if _bridge != null:
		_bridge.dispose()
		_bridge = null


func _reset_tracked_requests() -> void:
	_tracked_run_request_id = ""
	_tracked_discovery_request_id = ""
	_tracked_profiles_request_id = ""
	_deferred_baseline_sync = false


func _sync_bridge_signals(p_connect: bool) -> void:
	var pairs: Array[Array] = []
	if _explorer_controller != null:
		pairs.append([_explorer_controller.profile_save_finished, _on_profile_save_finished])
		pairs.append([_explorer_controller.verified_launch_ready, _on_verified_launch_ready])
		pairs.append([_explorer_controller.baseline_sync_needed, _on_baseline_sync_needed])
	if _summary_rerun_controller != null:
		pairs.append([_summary_rerun_controller.verified_rerun_ready, _on_verified_launch_ready])
	if _settings_controller != null:
		pairs.append([_settings_controller.post_apply_sync_needed, _on_settings_post_apply_sync])
		pairs.append([_settings_controller.config_synced, _sync_save_profile_dialog_existing_names])
	if _bridge != null:
		pairs.append([_bridge.cli_status_changed, _on_cli_status_changed])
		pairs.append([_bridge.state_changed, _on_bridge_state_changed])
		pairs.append([_bridge.event_received, _on_bridge_event_received])
		pairs.append([_bridge.request_completed, _on_bridge_request_completed])
	_sync_signal_pairs(pairs, p_connect)


func _teardown_owned_dock() -> void:
	if _watch_coordinator != null:
		_watch_coordinator.dispose()
		_watch_coordinator = null
	if _source_navigator != null:
		_source_navigator.disconnect_active_script_tracking(_on_editor_script_changed)
	if is_instance_valid(_dock_view):
		_sync_dock_view_signals(false)
		_dock_view.dispose()
	_dispose_bridge()
	_restore_bottom_split_state()
	if _view_model != null:
		_sync_view_model_signals(false)
	if is_instance_valid(_unsaved_dialog):
		_bind_signal(_unsaved_dialog.choice_selected, _on_unsaved_choice_selected, false)
	if is_instance_valid(_save_profile_dialog):
		_bind_signal(_save_profile_dialog.save_confirmed, request_save_profile, false)
	if is_instance_valid(_dock):
		_bind_signal(_dock.closed, _restore_bottom_split_state, false)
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


func _sync_view_model_signals(p_connect: bool) -> void:
	_sync_signal_pairs(
			[
				[_view_model.layout_mode_changed, _reconcile_dock_layout_mode],
				[_view_model.runtime_state_changed, _update_dock_chrome],
				[_view_model.cli_state_changed, _update_dock_chrome],
				[_view_model.run_state_changed, _update_dock_chrome],
				[_view_model.preferences_changed, _on_preferences_changed],
				[_view_model.explorer_preview_needed, request_explorer_preview],
			],
			p_connect
	)


func _sync_dock_view_signals(p_connect: bool) -> void:
	var pairs: Array[Array] = [
		[_dock_view.run_all_requested, request_run_tests],
		[_dock_view.run_matching_requested, request_run_explorer_matching],
		[_dock_view.run_entire_directory_requested, request_run_entire_directory],
		[_dock_view.run_directory_subset_requested, _on_run_directory_subset],
		[_dock_view.run_entire_suite_requested, request_run_entire_suite],
		[_dock_view.run_suite_subset_requested, _on_run_suite_subset],
		[_dock_view.run_file_requested, request_run_file],
		[_dock_view.rerun_failed_requested, request_rerun_failed],
		[_dock_view.run_case_requested, request_run_case],
		[_dock_view.rerun_historical_selection_requested, request_rerun_historical_selection],
		[_dock_view.rerun_historical_case_requested, request_rerun_historical_case],
		[_dock_view.open_source_requested, open_source_location],
		[_dock_view.refresh_preview_requested, _on_refresh_preview_requested],
		[_dock_view.save_profile_requested, open_save_profile_dialog],
		[_dock_view.stop_requested, _on_stop_requested],
		[_dock_view.retry_cli_requested, _on_retry_cli_requested],
	]
	if _benchmark_coordinator != null:
		pairs.append([_dock_view.benchmark_action_requested, _benchmark_coordinator.handle_action])
	if _settings_controller != null:
		pairs.append([_dock_view.settings_action_requested, _settings_controller.handle_action])
	_sync_signal_pairs(pairs, p_connect)


static func _sync_signal_pairs(p_pairs: Array[Array], p_connect: bool) -> void:
	for pair: Array[Variant] in p_pairs:
		_bind_signal(pair[0] as Signal, pair[1] as Callable, p_connect)


static func _bind_signal(p_signal: Signal, p_callable: Callable, p_connect: bool) -> void:
	if p_connect:
		if not p_signal.is_connected(p_callable):
			p_signal.connect(p_callable)
	elif p_signal.is_connected(p_callable):
		p_signal.disconnect(p_callable)


func _on_cli_status_changed(p_status_info: Dictionary[String, Variant]) -> void:
	if _view_model == null:
		return
	_view_model.apply_cli_status(p_status_info)
	if _view_model.can_execute_tests() and _bridge != null:
		_trigger_background_metadata_sync()


func _trigger_background_metadata_sync(
		p_include_preview: bool = true,
		p_include_config: bool = true
) -> void:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return
	if not _view_model.is_running():
		var discovery_id: String = _bridge.discover(
				PackedStringArray(),
				PackedStringArray(["--allow-empty"])
		)
		if not discovery_id.is_empty():
			_tracked_discovery_request_id = discovery_id
	if p_include_config and _settings_controller != null:
		_settings_controller.request_background_show()
	var profiles_id: String = _bridge.list_profiles()
	if not profiles_id.is_empty():
		_tracked_profiles_request_id = profiles_id
	if _benchmark_coordinator != null:
		_benchmark_coordinator.request_discover()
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
		p_state: int,
		p_snapshot: Dictionary[String, Variant]
) -> void:
	if (
			_watch_coordinator != null
			and (
					_watch_coordinator.handle_bridge_state_changed(
							p_request_id,
							p_state,
							p_snapshot
					)
					or _watch_coordinator.is_watch_request(p_request_id)
			)
	):
		return
	if _view_model == null or not _is_tracked_primary_request(p_request_id):
		return
	var command_kind: int = int(p_snapshot.get("command_kind", JsonlStreamParser.CommandKind.RUN))
	if command_kind == JsonlStreamParser.CommandKind.RUN:
		_view_model.apply_run_snapshot(p_snapshot, true)


func _on_bridge_event_received(p_request_id: String, p_record: Dictionary[String, Variant]) -> void:
	if (
			_watch_coordinator != null
			and (
					_watch_coordinator.handle_bridge_event(p_request_id, p_record)
					or _watch_coordinator.is_watch_request(p_request_id)
			)
	):
		return
	if _view_model == null:
		return
	if Framing.is_any_benchmark_record_type(str(p_record.get("type", ""))):
		return
	if _is_tracked_primary_request(p_request_id):
		_view_model.apply_stream_event(p_request_id, p_record, true)


func _on_bridge_request_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> void:
	if (
			_watch_coordinator != null
			and (
					_watch_coordinator.handle_bridge_request_completed(p_request_id, p_result)
					or _watch_coordinator.is_watch_request(p_request_id)
			)
	):
		return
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
		if command_kind == JsonlStreamParser.CommandKind.RUN:
			# The bridge already emitted the finalized snapshot through state_changed.
			if _watch_coordinator != null:
				_watch_coordinator.on_manual_run_completed(
						int(p_result.get("state", JsonlStreamParser.BridgeState.IDLE))
				)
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
	if p_request_id == _tracked_discovery_request_id:
		if _view_model.is_running():
			# Keep the active catalog stable. Refresh once after the run if startup raced it.
			_deferred_baseline_sync = true
			return
		var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
		if not document.is_empty():
			_view_model.apply_discovery_document(document)


func _handle_completed_profiles(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> void:
	if p_request_id != _tracked_profiles_request_id:
		return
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


func _on_verified_launch_ready(p_launch_plan: Dictionary[String, Variant]) -> void:
	run_scoped_request(p_launch_plan, true)


func _on_baseline_sync_needed(
		p_include_preview: bool = false,
		p_include_config: bool = true
) -> void:
	if _view_model == null or not _view_model.can_execute_tests():
		return
	if _view_model.is_running():
		_deferred_baseline_sync = true
		return
	_trigger_background_metadata_sync(p_include_preview, p_include_config)


func _sync_save_profile_dialog_existing_names() -> void:
	if is_instance_valid(_save_profile_dialog):
		_save_profile_dialog.sync_existing_profiles(_view_model)


func _on_profile_save_finished(p_success: bool, p_error_message: String) -> void:
	if p_success:
		if is_instance_valid(_save_profile_dialog):
			_save_profile_dialog.complete_save()
		return
	if is_instance_valid(_save_profile_dialog):
		_save_profile_dialog.show_error(p_error_message)
	if _settings_controller != null:
		_settings_controller.request_background_show()


func _on_run_directory_subset(p_directory_path: String) -> void:
	request_run_explorer_matching(p_directory_path, "")


func _on_run_suite_subset(p_suite_id: String) -> void:
	request_run_explorer_matching("", p_suite_id)


func _on_refresh_preview_requested() -> void:
	var synced_baseline: bool = false
	if _view_model != null and not _view_model.is_running():
		_trigger_background_metadata_sync(false)
		synced_baseline = true
	if _explorer_controller != null:
		_explorer_controller.request_explorer_preview(true, false, true, synced_baseline)


func _on_settings_post_apply_sync() -> void:
	_on_baseline_sync_needed(true, false)


func _on_editor_script_changed(_script: Script) -> void:
	refresh_active_editor_script()


func _on_stop_requested() -> void:
	if _watch_coordinator != null:
		_watch_coordinator.request_stop_active()
	elif _bridge != null:
		_bridge.cancel_active()


func _on_retry_cli_requested() -> void:
	if _view_model != null:
		_view_model.refresh_runtime()
	if _bridge == null or _view_model == null:
		return
	var resolved_root: String = SourceLocationResolver.resolve_project_root()
	_view_model.set_project_root(resolved_root)
	if resolved_root == _bridge.project_root:
		_bridge.probe_cli(_view_model.runtime_expected_product_version)
		return
	if _explorer_controller != null:
		_explorer_controller.reset_tracking()
	if _summary_rerun_controller != null:
		_summary_rerun_controller.reset_tracking()
	if _benchmark_coordinator != null:
		_benchmark_coordinator.reset_tracking()
	if _settings_controller != null:
		_settings_controller.reset_tracking()
	if _watch_coordinator != null:
		_watch_coordinator.handle_project_root_changed()
	_reset_tracked_requests()
	if is_instance_valid(_save_profile_dialog):
		_save_profile_dialog.hide()
	_bridge.set_project_root(resolved_root, _view_model.runtime_expected_product_version)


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
	var icon: String = EditorThemeHelper.dock_tab_icon_name(
			_view_model.is_runtime_healthy(),
			_view_model.should_show_cli_diagnosis(),
			_view_model.run_state
	)
	if _dock.icon_name != icon:
		_dock.icon_name = icon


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
