## Bridge controller coordinating benchmark discovery, execution, comparison, and baseline saves.
@tool
extends RefCounted

## Emitted after a Save Baseline execution completes or fails so dialogs can update cleanly.
signal baseline_save_finished(success: bool, message: String)

## Pure benchmark state model script.
const BenchmarkViewModel = preload("res://addons/gdtest_editor/benchmark_view_model.gd")
## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")

var _view_model: EditorViewModel
var _bridge: CliBridge
var _tracked_list_request_id: String = ""
var _tracked_run_request_id: String = ""
var _active_save_target_display: String = ""
var _active_compare_target_display: String = ""


func _init(p_view_model: EditorViewModel, p_bridge: CliBridge) -> void:
	_view_model = p_view_model
	_bridge = p_bridge


## Clears tracked request identifiers during bridge disposal or project switches.
func reset_tracking() -> void:
	_tracked_list_request_id = ""
	_tracked_run_request_id = ""
	_active_save_target_display = ""
	_active_compare_target_display = ""


## Starts an asynchronous `gdtest bench --list --json --allow-empty` discovery request.
func request_discover_benchmarks() -> String:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return ""
	if not _tracked_list_request_id.is_empty():
		_bridge.cancel_request(_tracked_list_request_id)
		_tracked_list_request_id = ""
	var request_id: String = _bridge.discover_benchmarks(
			PackedStringArray(),
			PackedStringArray(["--allow-empty"])
	)
	if not request_id.is_empty():
		_tracked_list_request_id = request_id
	return request_id


## Starts an asynchronous benchmark execution for the selected scope or all benchmarks.
func start_benchmark_run(
		p_run_all: bool = false,
		p_explicit_selectors: PackedStringArray = PackedStringArray()
) -> String:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return ""
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	var selectors: PackedStringArray = p_explicit_selectors
	if not p_run_all and selectors.is_empty():
		selectors = benchmark_model.resolve_selected_scope_selectors()
	var extra_arguments: PackedStringArray = _build_sample_arguments(benchmark_model)
	var compare_display: String = ""
	if (
			benchmark_model.compare_enabled
			and not benchmark_model.baseline_path.strip_edges().is_empty()
	):
		var resolved_compare: String = resolve_baseline_absolute_path(benchmark_model.baseline_path)
		if not resolved_compare.is_empty():
			extra_arguments.append("--compare")
			extra_arguments.append(resolved_compare)
			compare_display = format_baseline_display_path(resolved_compare)
	var request_id: String = _bridge.run_benchmarks(selectors, extra_arguments)
	if request_id.is_empty():
		return ""
	_tracked_run_request_id = request_id
	_active_save_target_display = ""
	_active_compare_target_display = compare_display
	var action_name: String = (
			BenchmarkViewModel.ACTION_RUN_ALL if p_run_all
			else BenchmarkViewModel.ACTION_RUN_SELECTED
	)
	benchmark_model.begin_benchmark_run(request_id, action_name)
	_view_model.notify_benchmark_state_changed()
	return request_id


## Executes a fresh benchmark run that atomically publishes a trusted baseline on full success.
func start_save_baseline(
		p_target_path: String,
		p_run_all: bool,
		p_overwrite_confirmed: bool
) -> Dictionary[String, Variant]:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return { "ok": false, "error": "gdtest CLI is unavailable." }
	var validation: Dictionary[String, Variant] = validate_baseline_save_target(
			p_target_path,
			p_overwrite_confirmed
	)
	if not bool(validation.get("ok", false)):
		return validation
	var absolute_target: String = str(validation.get("absolute_path", ""))
	var display_target: String = str(validation.get("display_path", ""))
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	var selectors: PackedStringArray = (
			PackedStringArray() if p_run_all
			else benchmark_model.resolve_selected_scope_selectors()
	)
	var extra_arguments: PackedStringArray = _build_sample_arguments(benchmark_model)
	extra_arguments.append("--write-baseline")
	extra_arguments.append(absolute_target)
	var request_id: String = _bridge.run_benchmarks(selectors, extra_arguments)
	if request_id.is_empty():
		return { "ok": false, "error": "Failed to launch gdtest bench --write-baseline." }
	_tracked_run_request_id = request_id
	_active_save_target_display = display_target
	_active_compare_target_display = ""
	benchmark_model.begin_benchmark_run(request_id, BenchmarkViewModel.ACTION_SAVE_BASELINE)
	_view_model.notify_benchmark_state_changed()
	return {
		"ok": true,
		"request_id": request_id,
		"absolute_path": absolute_target,
		"display_path": display_target,
	}


## Gracefully stops only the currently tracked benchmark execution request.
func stop_active_benchmark() -> bool:
	if _bridge == null or _tracked_run_request_id.is_empty():
		return false
	return _bridge.cancel_request(_tracked_run_request_id)


## Handles `CliBridge.state_changed` for tracked benchmark execution requests.
func handle_state_changed(p_request_id: String, p_snapshot: Dictionary[String, Variant]) -> bool:
	if _view_model == null or p_request_id.is_empty() or p_request_id != _tracked_run_request_id:
		return false
	var snapshot_state: int = int(p_snapshot.get("state", JsonlStreamParser.BridgeState.IDLE))
	if snapshot_state != JsonlStreamParser.BridgeState.RUNNING:
		return true
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	if benchmark_model.apply_running_snapshot(p_request_id, p_snapshot):
		_view_model.notify_benchmark_state_changed()
	return true


## Handles `CliBridge.event_received` for tracked benchmark execution requests.
func handle_event_received(p_request_id: String, p_record: Dictionary[String, Variant]) -> bool:
	if _view_model == null or p_request_id.is_empty() or p_request_id != _tracked_run_request_id:
		return false
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	if benchmark_model.apply_live_event(p_request_id, p_record):
		_view_model.notify_benchmark_state_changed()
	return true


## Handles `CliBridge.request_completed` for `BENCH_LIST` and `BENCH` requests.
func handle_request_completed(p_request_id: String, p_result: Dictionary[String, Variant]) -> bool:
	if _view_model == null or p_request_id.is_empty():
		return false
	var command_kind: int = int(p_result.get("command_kind", JsonlStreamParser.CommandKind.RUN))
	if command_kind == JsonlStreamParser.CommandKind.BENCH_LIST:
		return _handle_list_completed(p_request_id, p_result)
	if command_kind == JsonlStreamParser.CommandKind.BENCH:
		return _handle_run_completed(p_request_id, p_result)
	return false


func _handle_list_completed(p_request_id: String, p_result: Dictionary[String, Variant]) -> bool:
	if p_request_id != _tracked_list_request_id:
		return true
	_tracked_list_request_id = ""
	var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
	if not document.is_empty():
		var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
		if benchmark_model.apply_discovery_document(document):
			_view_model.notify_benchmark_state_changed()
	return true


func _handle_run_completed(p_request_id: String, p_result: Dictionary[String, Variant]) -> bool:
	if p_request_id != _tracked_run_request_id:
		return true
	var saved_target: String = _active_save_target_display
	var compared_target: String = _active_compare_target_display
	_tracked_run_request_id = ""
	_active_save_target_display = ""
	_active_compare_target_display = ""
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	benchmark_model.apply_benchmark_snapshot(p_request_id, p_result, saved_target, compared_target)
	var succeeded: bool = benchmark_model.run_state == JsonlStreamParser.BridgeState.PASSED
	_view_model.notify_benchmark_state_changed(not saved_target.is_empty() and succeeded)
	if not saved_target.is_empty():
		var notice: String = (
				benchmark_model.save_notice if succeeded
				else benchmark_model.last_error_message
		)
		baseline_save_finished.emit(succeeded, notice)
	return true


## Resolves a project-relative or absolute baseline path into a normalized filesystem path.
func resolve_baseline_absolute_path(p_candidate_path: String) -> String:
	var trimmed: String = p_candidate_path.strip_edges()
	if trimmed.is_empty():
		return ""
	if trimmed.begins_with("res://"):
		var project_root: String = _view_model.project_root if _view_model != null else ""
		if project_root.is_empty():
			return ""
		return project_root.path_join(trimmed.substr(6)).simplify_path()
	if trimmed.is_absolute_path():
		return trimmed.simplify_path()
	var root_directory: String = _view_model.project_root if _view_model != null else ""
	if root_directory.is_empty():
		return trimmed.simplify_path()
	return root_directory.path_join(trimmed).simplify_path()


## Converts a resolved baseline path back to a concise project-relative label when inside root.
func format_baseline_display_path(p_absolute_path: String) -> String:
	var normalized: String = p_absolute_path.replace("\\", "/").simplify_path()
	if _view_model != null and not _view_model.project_root.is_empty():
		var root_prefix: String = _view_model.project_root.replace("\\", "/").rstrip("/") + "/"
		if normalized.begins_with(root_prefix):
			return normalized.substr(root_prefix.length())
	return normalized


## Returns whether the resolved baseline path currently exists as a regular file on disk.
func baseline_file_exists(p_candidate_path: String) -> bool:
	var absolute_path: String = resolve_baseline_absolute_path(p_candidate_path)
	if absolute_path.is_empty():
		return false
	return FileAccess.file_exists(absolute_path)


## Validates a target baseline path and enforces explicit confirmation before overwriting.
func validate_baseline_save_target(
		p_target_path: String,
		p_overwrite_confirmed: bool
) -> Dictionary[String, Variant]:
	var trimmed: String = p_target_path.strip_edges()
	if trimmed.is_empty():
		return { "ok": false, "error": "Choose a baseline file path before saving." }
	var absolute_path: String = resolve_baseline_absolute_path(trimmed)
	if absolute_path.is_empty():
		return { "ok": false, "error": "Baseline file path could not be resolved." }
	if DirAccess.dir_exists_absolute(absolute_path):
		return {
			"ok": false,
			"error": "Baseline target '%s' is a directory; choose a JSON file path." % trimmed,
		}
	var parent_directory: String = absolute_path.get_base_dir()
	if parent_directory.is_empty() or not DirAccess.dir_exists_absolute(parent_directory):
		return { "ok": false, "error": "Parent directory '%s' does not exist." % parent_directory }
	var display_path: String = format_baseline_display_path(absolute_path)
	var exists_already: bool = FileAccess.file_exists(absolute_path)
	if exists_already and not p_overwrite_confirmed:
		return {
			"ok": false,
			"error": (
					"Baseline '%s' already exists. Explicit confirmation is required before "
					+ "overwriting."
			) % display_path,
		}
	return {
		"ok": true,
		"absolute_path": absolute_path,
		"display_path": display_path,
		"exists": exists_already,
	}


## Returns whether a benchmark run or discovery request is currently tracked by this controller.
func is_tracking_request(p_request_id: String) -> bool:
	if p_request_id.is_empty():
		return false
	return p_request_id == _tracked_run_request_id or p_request_id == _tracked_list_request_id


static func _build_sample_arguments(p_model: BenchmarkViewModel) -> PackedStringArray:
	return PackedStringArray(
			[
				"--warmup",
				str(maxi(0, p_model.warmup)),
				"--samples",
				str(maxi(1, p_model.samples)),
				"--iterations",
				str(maxi(1, p_model.iterations)),
			]
	)
