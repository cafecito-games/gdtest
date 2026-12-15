## Plugin-layer coordinator wiring Benchmarks UI actions, dialogs, and CLI bridge lifecycle.
@tool
extends RefCounted

## Bridge controller coordinating benchmark discovery, runs, comparisons, and baseline saves.
const BenchmarkController = preload("res://addons/gdtest_editor/benchmark_controller.gd")
## Native Save Benchmark Baseline confirmation dialog script.
const BenchmarkSaveDialog = preload("res://addons/gdtest_editor/benchmark_save_dialog.gd")
## Pure benchmark state model script.
const BenchmarkViewModel = preload("res://addons/gdtest_editor/benchmark_view_model.gd")
## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and command kind enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")

var _view_model: EditorViewModel
var _bridge: CliBridge
var _controller: BenchmarkController
var _save_dialog: BenchmarkSaveDialog
var _choose_baseline_dialog: FileDialog
var _browse_save_dialog: FileDialog
var _unsaved_dispatcher: Callable = Callable()


func _init(
		p_view_model: EditorViewModel,
		p_bridge: CliBridge,
		p_dialog_host: Node,
		p_unsaved_dispatcher: Callable
) -> void:
	_view_model = p_view_model
	_bridge = p_bridge
	_unsaved_dispatcher = p_unsaved_dispatcher
	_controller = BenchmarkController.new(p_view_model, p_bridge)
	_controller.baseline_save_finished.connect(_on_baseline_save_finished)
	if _bridge != null:
		_bridge.state_changed.connect(_on_bridge_state_changed)
		_bridge.event_received.connect(_on_bridge_event_received)
		_bridge.request_completed.connect(_on_bridge_request_completed)

	_save_dialog = BenchmarkSaveDialog.new()
	_save_dialog.save_confirmed.connect(_on_save_baseline_confirmed)
	_save_dialog.browse_path_requested.connect(_on_browse_save_path_requested)
	_save_dialog.cancel_saving_requested.connect(_on_save_baseline_canceled)
	p_dialog_host.add_child(_save_dialog)

	_choose_baseline_dialog = FileDialog.new()
	_choose_baseline_dialog.name = "GDTestChooseBaselineDialog"
	_choose_baseline_dialog.title = "Choose Benchmark Baseline JSON"
	_choose_baseline_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_choose_baseline_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_choose_baseline_dialog.filters = PackedStringArray(["*.json ; Benchmark Baseline JSON"])
	_choose_baseline_dialog.file_selected.connect(_on_choose_baseline_selected)
	p_dialog_host.add_child(_choose_baseline_dialog)

	_browse_save_dialog = FileDialog.new()
	_browse_save_dialog.name = "GDTestBrowseSaveBaselineDialog"
	_browse_save_dialog.title = "Select Destination for Benchmark Baseline JSON"
	_browse_save_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_browse_save_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_browse_save_dialog.filters = PackedStringArray(["*.json ; Benchmark Baseline JSON"])
	_browse_save_dialog.file_selected.connect(_on_browse_save_selected)
	p_dialog_host.add_child(_browse_save_dialog)


## Returns the underlying `BenchmarkController` for automated verification.
func get_controller() -> BenchmarkController:
	return _controller


## Returns the `BenchmarkSaveDialog` for automated verification.
func get_save_dialog() -> BenchmarkSaveDialog:
	return _save_dialog


## Clears tracked request identifiers and hides open benchmark dialogs on project switch.
func reset_tracking() -> void:
	if _controller != null:
		_controller.reset_tracking()
	if is_instance_valid(_save_dialog):
		_save_dialog.hide()
	if is_instance_valid(_choose_baseline_dialog):
		_choose_baseline_dialog.hide()
	if is_instance_valid(_browse_save_dialog):
		_browse_save_dialog.hide()


## Disconnects signals and releases references during plugin teardown.
func dispose() -> void:
	reset_tracking()
	if _bridge != null:
		if _bridge.state_changed.is_connected(_on_bridge_state_changed):
			_bridge.state_changed.disconnect(_on_bridge_state_changed)
		if _bridge.event_received.is_connected(_on_bridge_event_received):
			_bridge.event_received.disconnect(_on_bridge_event_received)
		if _bridge.request_completed.is_connected(_on_bridge_request_completed):
			_bridge.request_completed.disconnect(_on_bridge_request_completed)
	if (
			_controller != null
			and _controller.baseline_save_finished.is_connected(_on_baseline_save_finished)
	):
		_controller.baseline_save_finished.disconnect(_on_baseline_save_finished)
	if is_instance_valid(_save_dialog):
		if _save_dialog.save_confirmed.is_connected(_on_save_baseline_confirmed):
			_save_dialog.save_confirmed.disconnect(_on_save_baseline_confirmed)
		if _save_dialog.browse_path_requested.is_connected(_on_browse_save_path_requested):
			_save_dialog.browse_path_requested.disconnect(_on_browse_save_path_requested)
		if _save_dialog.cancel_saving_requested.is_connected(_on_save_baseline_canceled):
			_save_dialog.cancel_saving_requested.disconnect(_on_save_baseline_canceled)
	if (
			is_instance_valid(_choose_baseline_dialog)
			and _choose_baseline_dialog.file_selected.is_connected(_on_choose_baseline_selected)
	):
		_choose_baseline_dialog.file_selected.disconnect(_on_choose_baseline_selected)
	if (
			is_instance_valid(_browse_save_dialog)
			and _browse_save_dialog.file_selected.is_connected(_on_browse_save_selected)
	):
		_browse_save_dialog.file_selected.disconnect(_on_browse_save_selected)
	_bridge = null
	_controller = null
	_save_dialog = null
	_choose_baseline_dialog = null
	_browse_save_dialog = null
	_view_model = null


## Triggers asynchronous `gdtest bench --list --json --allow-empty` benchmark discovery.
func request_discover() -> String:
	if _controller == null:
		return ""
	return _controller.request_discover_benchmarks()


## Dispatches a Benchmarks workspace action (`run_selected`, `run_all`, `stop`, `save_baseline`).
func handle_action(p_action: String, p_payload: Dictionary[String, Variant] = {}) -> void:
	if _controller == null or _view_model == null:
		return
	match p_action:
		"run_selected":
			var selectors: PackedStringArray = _extract_selectors(p_payload)
			_dispatch_guarded(func() -> void: _controller.start_benchmark_run(false, selectors))
		"run_all":
			_dispatch_guarded(func() -> void: _controller.start_benchmark_run(true))
		"stop":
			_controller.stop_active_benchmark()
		"save_baseline":
			open_save_baseline_dialog()
		"choose_baseline":
			open_choose_baseline_dialog()
		"discover":
			request_discover()


## Opens the Save Benchmark Baseline confirmation dialog with current scope and settings.
func open_save_baseline_dialog() -> void:
	if _view_model == null or _controller == null or not is_instance_valid(_save_dialog):
		return
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	var selected: Dictionary[String, Variant] = benchmark_model.get_selected_benchmark()
	_save_dialog.configure_dialog(
			benchmark_model.baseline_path,
			str(selected.get("display_slug", "")),
			benchmark_model.warmup,
			benchmark_model.samples,
			benchmark_model.iterations,
			_controller.baseline_file_exists,
			EditorThemeHelper.resolve_editor_scale()
	)
	_save_dialog.popup_prompt()


## Opens a native file dialog to pick an existing benchmark baseline JSON file.
func open_choose_baseline_dialog() -> void:
	if _view_model == null or _controller == null or not is_instance_valid(_choose_baseline_dialog):
		return
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	var current_absolute_path: String = _controller.resolve_baseline_absolute_path(
			benchmark_model.baseline_path
	)
	if not current_absolute_path.is_empty():
		_choose_baseline_dialog.current_dir = current_absolute_path.get_base_dir()
	elif not _view_model.project_root.is_empty():
		_choose_baseline_dialog.current_dir = _view_model.project_root
	_choose_baseline_dialog.popup_centered_ratio(0.55)


## Routes `CliBridge.state_changed` for benchmark requests; returns true if handled.
func handle_bridge_state_changed(
		p_request_id: String,
		p_snapshot: Dictionary[String, Variant]
) -> bool:
	if _controller == null:
		return false
	return _controller.handle_state_changed(p_request_id, p_snapshot)


## Routes `CliBridge.event_received` for benchmark requests; returns true if handled.
func handle_bridge_event_received(
		p_request_id: String,
		p_record: Dictionary[String, Variant]
) -> bool:
	if _controller == null:
		return false
	return _controller.handle_event_received(p_request_id, p_record)


## Routes `CliBridge.request_completed` for benchmark requests; returns true if handled.
func handle_bridge_request_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> bool:
	if _controller == null:
		return false
	return _controller.handle_request_completed(p_request_id, p_result)


## Returns whether `p_request_id` is currently owned by the benchmark controller.
func is_tracking_request(p_request_id: String) -> bool:
	return _controller != null and _controller.is_tracking_request(p_request_id)


func _on_bridge_state_changed(
		p_request_id: String,
		_state: int,
		p_snapshot: Dictionary[String, Variant]
) -> void:
	if int(p_snapshot.get("command_kind", -1)) == JsonlStreamParser.CommandKind.BENCH:
		handle_bridge_state_changed(p_request_id, p_snapshot)


func _on_bridge_event_received(p_request_id: String, p_record: Dictionary[String, Variant]) -> void:
	handle_bridge_event_received(p_request_id, p_record)


func _on_bridge_request_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> void:
	var command_kind: int = int(p_result.get("command_kind", -1))
	if command_kind in [
		JsonlStreamParser.CommandKind.BENCH,
		JsonlStreamParser.CommandKind.BENCH_LIST,
	]:
		handle_bridge_request_completed(p_request_id, p_result)


func _dispatch_guarded(p_launch: Callable) -> void:
	if _unsaved_dispatcher.is_valid():
		_unsaved_dispatcher.call(p_launch)
	else:
		p_launch.call()


func _on_save_baseline_confirmed(
		p_target_path: String,
		p_run_all: bool,
		p_overwrite_confirmed: bool
) -> void:
	if _controller == null:
		return
	var launch: Callable = func() -> void:
		var outcome: Dictionary[String, Variant] = _controller.start_save_baseline(
				p_target_path,
				p_run_all,
				p_overwrite_confirmed
		)
		if bool(outcome.get("ok", false)):
			if is_instance_valid(_save_dialog):
				_save_dialog.set_saving(true)
		elif is_instance_valid(_save_dialog):
			_save_dialog.show_error(str(outcome.get("error", "Failed to save baseline.")))
	_dispatch_guarded(launch)


func _on_save_baseline_canceled() -> void:
	if _controller != null:
		_controller.stop_active_benchmark()


func _on_baseline_save_finished(p_success: bool, p_message: String) -> void:
	if not is_instance_valid(_save_dialog):
		return
	if p_success:
		_save_dialog.complete_save()
	elif _save_dialog.visible:
		_save_dialog.show_error(p_message)
	else:
		_save_dialog.set_saving(false)


func _on_choose_baseline_selected(p_path: String) -> void:
	if _view_model == null or _controller == null:
		return
	var display_path: String = _controller.format_baseline_display_path(p_path)
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	benchmark_model.set_baseline_path(display_path, false)
	benchmark_model.clear_notices()
	_view_model.notify_benchmark_state_changed(true)


func _on_browse_save_path_requested(p_current_path: String) -> void:
	if _controller == null or not is_instance_valid(_browse_save_dialog):
		return
	var resolved: String = _controller.resolve_baseline_absolute_path(p_current_path)
	if not resolved.is_empty():
		_browse_save_dialog.current_dir = resolved.get_base_dir()
		_browse_save_dialog.current_file = resolved.get_file()
	elif _view_model != null and not _view_model.project_root.is_empty():
		_browse_save_dialog.current_dir = _view_model.project_root
	_browse_save_dialog.popup_centered_ratio(0.55)


func _on_browse_save_selected(p_path: String) -> void:
	if _controller == null or not is_instance_valid(_save_dialog):
		return
	_save_dialog.set_target_path(_controller.format_baseline_display_path(p_path))


static func _extract_selectors(p_payload: Dictionary[String, Variant]) -> PackedStringArray:
	var result: PackedStringArray = PackedStringArray()
	for value: Variant in Framing.array_field(p_payload, "selectors"):
		var text: String = str(value).strip_edges()
		if not text.is_empty():
			result.append(text)
	return result
