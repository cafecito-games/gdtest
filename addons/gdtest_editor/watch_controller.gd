## Single-owner CLI watch lifecycle controller with fail-closed generation and process hygiene.
@tool
extends RefCounted

## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Project-scoped watch state machine script.
const WatchStateModel = preload("res://addons/gdtest_editor/watch_state_model.gd")

var _view_model: EditorViewModel
var _bridge: CliBridge
var _watch_state: WatchStateModel
var _owned_request_id: String = ""
var _stopping_request_id: String = ""
var _tracked_watch_request_ids: Dictionary[String, bool] = {}
var _pending_start: Dictionary[String, Variant] = {}
var _suspended_specification: Dictionary[String, Variant] = {}
var _latest_cycle_summary: Dictionary[String, Variant] = {}
var _active_scope_label: String = "All tests"
var _disposed: bool = false


func _init(p_view_model: EditorViewModel, p_bridge: CliBridge) -> void:
	_view_model = p_view_model
	_bridge = p_bridge
	_watch_state = _view_model.watch_state if _view_model != null else WatchStateModel.new()


## Returns the currently owned live `gdtest watch` request ID, or empty when stopped.
func get_owned_request_id() -> String:
	return _owned_request_id


## Returns whether `p_request_id` belongs to an active, stopping, or previously owned watch request.
func is_watch_request(p_request_id: String) -> bool:
	if p_request_id.is_empty():
		return false
	if (
			p_request_id == _owned_request_id
			or p_request_id == _stopping_request_id
			or _tracked_watch_request_ids.has(p_request_id)
	):
		return true
	if _bridge != null:
		var snapshot: Dictionary[String, Variant] = _bridge.get_request_snapshot(p_request_id)
		if (
				not snapshot.is_empty()
				and int(
						snapshot.get("command_kind", JsonlStreamParser.CommandKind.RUN)
				) == JsonlStreamParser.CommandKind.WATCH
		):
			return true
	return false


## Returns whether a watch process is live, shutting down, or queued to restart.
func has_watch_activity() -> bool:
	return (
			not _owned_request_id.is_empty()
			or not _stopping_request_id.is_empty()
			or not _pending_start.is_empty()
	)


## Starts or switches the single owned `gdtest watch` process, preserving active Explorer scope.
func start_watch(p_mode: int, p_custom_scope: Dictionary[String, Variant] = {}) -> bool:
	if _disposed or _view_model == null or _bridge == null:
		return false
	if p_mode == WatchStateModel.WatchMode.MANUAL:
		stop_watch(false)
		return true
	if not _view_model.can_execute_tests():
		_watch_state.set_status_notice(_view_model.execution_disabled_reason(), "warning")
		return false

	var normalized_mode: int = (
			WatchStateModel.WatchMode.WATCH_ALL if p_mode == WatchStateModel.WatchMode.WATCH_ALL
			else WatchStateModel.WatchMode.WATCH_AFFECTED
	)
	var scope: Dictionary[String, Variant] = Framing.clone_dict(
			p_custom_scope
	) if not p_custom_scope.is_empty() else WatchStateModel.build_watch_scope(
			_view_model.get_explorer_filter_model()
	)
	_suspended_specification.clear()
	_watch_state.clear_status_notice()

	if _is_request_live(_owned_request_id):
		_pending_start = { "mode": normalized_mode, "scope": scope }
		_begin_graceful_stop_owned(false)
		return true
	if _is_request_live(_stopping_request_id):
		_pending_start = { "mode": normalized_mode, "scope": scope }
		_watch_state.mark_stopping(false)
		return true
	return _launch_watch_now(normalized_mode, scope)


## Gracefully stops the single owned watch process via `--control-stdin` and returns to Manual.
func stop_watch(p_wait_for_exit: bool = false) -> void:
	_pending_start.clear()
	_suspended_specification.clear()
	_latest_cycle_summary.clear()
	var target_id: String = _owned_request_id
	_owned_request_id = ""
	if not target_id.is_empty():
		_tracked_watch_request_ids[target_id] = true
	if not target_id.is_empty() and _bridge != null:
		_bridge.cancel_request(target_id)
		if p_wait_for_exit:
			_wait_until_request_exits(target_id)
		if _is_request_live(target_id):
			_stopping_request_id = target_id
	if p_wait_for_exit and not _stopping_request_id.is_empty() and _bridge != null:
		if _stopping_request_id != target_id:
			_bridge.cancel_request(_stopping_request_id)
			_wait_until_request_exits(_stopping_request_id)
		if not _is_request_live(_stopping_request_id):
			_stopping_request_id = ""
	if _watch_state != null:
		_watch_state.mark_stopped_manual()


## Suspends active watch cleanly before a manual run starts so runs never collide or duplicate.
func suspend_for_manual_run() -> void:
	if _disposed or _watch_state == null:
		return
	if not _watch_state.is_watching() and _pending_start.is_empty():
		return
	var saved_mode: int = int(
			_pending_start.get("mode", _watch_state.active_mode)
	) if not _pending_start.is_empty() else _watch_state.active_mode
	var saved_scope: Dictionary[String, Variant] = {}
	if not _pending_start.is_empty():
		saved_scope = Framing.to_string_dict(_pending_start.get("scope"))
	else:
		saved_scope = {
			"selectors": _watch_state.get_scope_selectors(),
			"extra_arguments": _watch_state.get_scope_extra_arguments(),
			"scope_label": _watch_state.scope_label,
		}
	_pending_start.clear()
	if saved_mode != WatchStateModel.WatchMode.MANUAL:
		_suspended_specification = { "mode": saved_mode, "scope": saved_scope }
	_begin_graceful_stop_owned(true)


## Resumes a watch session that was cleanly suspended while a manual run executed.
func resume_after_manual_run() -> void:
	if _disposed or _suspended_specification.is_empty() or _view_model == null:
		return
	if _view_model.is_running():
		return
	if not _view_model.can_execute_tests():
		_suspended_specification.clear()
		stop_watch(false)
		return
	var mode: int = int(
			_suspended_specification.get("mode", WatchStateModel.WatchMode.WATCH_AFFECTED)
	)
	var scope: Dictionary[String, Variant] = Framing.to_string_dict(
			_suspended_specification.get("scope")
	)
	_suspended_specification.clear()
	start_watch(mode, scope)


## Reconciles Explorer scope changes by cleanly replacing the active watch process on the new scope.
func sync_scope_from_explorer() -> void:
	if _disposed or _view_model == null or _watch_state == null:
		return
	var scope: Dictionary[String, Variant] = WatchStateModel.build_watch_scope(
			_view_model.get_explorer_filter_model()
	)
	var next_label: String = str(scope.get("scope_label", "All tests"))
	if not _watch_state.is_watching():
		_watch_state.set_preview_scope_label(next_label)
		return
	if (
			_watch_state.scope_label == next_label
			and _watch_state.get_scope_selectors() == scope.get("selectors", PackedStringArray())
			and _watch_state.get_scope_extra_arguments() == scope.get(
					"extra_arguments",
					PackedStringArray()
			)
	):
		return
	start_watch(_watch_state.active_mode, scope)


## Advances queued watch replacements once a retiring watch process has exited cleanly.
func poll() -> void:
	if _disposed or _bridge == null:
		return
	if not _stopping_request_id.is_empty() and not _is_request_live(_stopping_request_id):
		_stopping_request_id = ""
	if _stopping_request_id.is_empty() and not _pending_start.is_empty():
		var queued: Dictionary[String, Variant] = Framing.clone_dict(_pending_start)
		_pending_start.clear()
		var mode: int = int(queued.get("mode", WatchStateModel.WatchMode.WATCH_AFFECTED))
		var scope: Dictionary[String, Variant] = Framing.to_string_dict(queued.get("scope"))
		_launch_watch_now(mode, scope)


## Handles a streamed JSONL record from `CliBridge` if it belongs to a watch request.
func handle_bridge_event(p_request_id: String, p_record: Dictionary[String, Variant]) -> bool:
	if _disposed or p_request_id.is_empty():
		return false
	if p_request_id != _owned_request_id:
		return is_watch_request(p_request_id)

	var project_root: String = _view_model.project_root if _view_model != null else ""
	var record_type: String = str(p_record.get("type", ""))
	if record_type == "watch_cycle_started":
		_handle_cycle_started(project_root, p_request_id, p_record)
	elif record_type == "watch_cycle_finished":
		_handle_cycle_finished(project_root, p_request_id, p_record)
	elif record_type == "summary":
		_handle_cycle_summary(project_root, p_request_id, p_record)
	elif record_type != "watch_finished":
		var validation: Dictionary[String, Variant] = _watch_state.validate_in_cycle_record(
				project_root,
				p_request_id,
				p_record
		)
		if bool(validation.get("accepted", false)):
			_view_model.apply_stream_event(p_request_id, p_record)
		elif bool(validation.get("integrity_rejected", false)):
			_apply_integrity_rejected_snapshot(p_request_id, str(validation.get("reason", "")))
	return true


## Handles live state-change snapshots for owned watch requests without stealing focus.
func handle_bridge_state_changed(
		p_request_id: String,
		_state: int,
		p_snapshot: Dictionary[String, Variant]
) -> bool:
	if _disposed or p_request_id.is_empty():
		return false
	var command_kind: int = int(p_snapshot.get("command_kind", JsonlStreamParser.CommandKind.RUN))
	if command_kind != JsonlStreamParser.CommandKind.WATCH and not is_watch_request(p_request_id):
		return false
	if p_request_id != _owned_request_id:
		return true
	if _watch_state.is_cycle_running():
		var live_snapshot: Dictionary[String, Variant] = Framing.clone_dict(p_snapshot)
		live_snapshot["state"] = JsonlStreamParser.BridgeState.RUNNING
		live_snapshot.erase("summary")
		live_snapshot["stream_finalized"] = true
		_view_model.apply_run_snapshot(live_snapshot)
	return true


## Handles final process exit for an owned or retiring `gdtest watch` request.
func handle_bridge_request_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> bool:
	if _disposed or p_request_id.is_empty():
		return false
	var command_kind: int = int(p_result.get("command_kind", JsonlStreamParser.CommandKind.RUN))
	var watch_request: bool = (
			command_kind == JsonlStreamParser.CommandKind.WATCH
			or is_watch_request(p_request_id)
	)
	if not watch_request:
		return false
	_tracked_watch_request_ids.erase(p_request_id)

	if p_request_id == _stopping_request_id:
		_stopping_request_id = ""
		if not _pending_start.is_empty():
			var queued: Dictionary[String, Variant] = Framing.clone_dict(_pending_start)
			_pending_start.clear()
			_launch_watch_now(
					int(queued.get("mode", WatchStateModel.WatchMode.WATCH_AFFECTED)),
					Framing.to_string_dict(queued.get("scope"))
			)
		return true

	if p_request_id != _owned_request_id:
		return true

	var project_root: String = _view_model.project_root if _view_model != null else ""
	_owned_request_id = ""
	_latest_cycle_summary.clear()
	_watch_state.apply_watch_terminated(project_root, p_request_id, p_result)
	var final_state: int = int(p_result.get("state", JsonlStreamParser.BridgeState.INCOMPLETE))
	if (
			final_state == JsonlStreamParser.BridgeState.INCOMPLETE
			or final_state == JsonlStreamParser.BridgeState.ERROR
	):
		var finalized_snapshot: Dictionary[String, Variant] = Framing.clone_dict(p_result)
		finalized_snapshot["stream_finalized"] = true
		_view_model.apply_run_snapshot(finalized_snapshot)
	return true


## Immediately invalidates and terminates any owned watch session on project root change.
func handle_project_root_changed() -> void:
	stop_watch(false)
	if _watch_state != null:
		_watch_state.clear_project_state()


## Cancels any active or retiring watch process and disables further callbacks.
func dispose() -> void:
	if _disposed:
		return
	stop_watch(false)
	_disposed = true


func _launch_watch_now(p_mode: int, p_scope: Dictionary[String, Variant]) -> bool:
	if _disposed or _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return false
	var selectors: PackedStringArray = _to_packed_string_array(p_scope.get("selectors"))
	var extra_arguments: PackedStringArray = _to_packed_string_array(p_scope.get("extra_arguments"))
	var scope_label: String = str(p_scope.get("scope_label", "All tests")).strip_edges()
	if scope_label.is_empty():
		scope_label = "All tests"
	var watch_flag: String = WatchStateModel.cli_watch_mode_flag(p_mode)
	var request_id: String = _bridge.start_watch(selectors, watch_flag, extra_arguments)
	if request_id.is_empty():
		_watch_state.set_status_notice("Unable to start gdtest watch process.", "error")
		return false
	_owned_request_id = request_id
	_tracked_watch_request_ids[request_id] = true
	_active_scope_label = scope_label
	_latest_cycle_summary.clear()
	_watch_state.begin_watch_session(
			_view_model.project_root,
			request_id,
			p_mode,
			scope_label,
			selectors,
			extra_arguments
	)
	return true


func _begin_graceful_stop_owned(p_suspended_for_manual: bool) -> void:
	var target_id: String = _owned_request_id
	_owned_request_id = ""
	_latest_cycle_summary.clear()
	if not target_id.is_empty():
		_tracked_watch_request_ids[target_id] = true
	if not target_id.is_empty() and _bridge != null:
		_bridge.cancel_request(target_id)
		if _is_request_live(target_id):
			_stopping_request_id = target_id
	if _watch_state != null:
		if p_suspended_for_manual:
			_watch_state.mark_paused_for_manual_run()
		else:
			_watch_state.mark_stopping(false)


func _handle_cycle_started(
		p_project_root: String,
		p_request_id: String,
		p_record: Dictionary[String, Variant]
) -> void:
	var validation: Dictionary[String, Variant] = _watch_state.validate_and_apply_cycle_started(
			p_project_root,
			p_request_id,
			p_record
	)
	if not bool(validation.get("accepted", false)):
		if bool(validation.get("integrity_rejected", false)):
			_apply_integrity_rejected_snapshot(p_request_id, str(validation.get("reason", "")))
		return
	_latest_cycle_summary.clear()
	var cycle_scope: String = str(validation.get("scope", ""))
	var cycle_label: String = "%s · Cycle #%d" % [_active_scope_label, _watch_state.cycle_number]
	_view_model.get_result_store().begin_watch_cycle(
			p_request_id,
			cycle_label,
			cycle_scope == "empty"
	)
	var start_snapshot: Dictionary[String, Variant] = _bridge.get_request_snapshot(p_request_id)
	if not start_snapshot.is_empty():
		start_snapshot["state"] = JsonlStreamParser.BridgeState.RUNNING
		start_snapshot.erase("summary")
		start_snapshot["stream_finalized"] = true
		_view_model.apply_run_snapshot(start_snapshot)


func _handle_cycle_summary(
		p_project_root: String,
		p_request_id: String,
		p_record: Dictionary[String, Variant]
) -> void:
	var validation: Dictionary[String, Variant] = _watch_state.validate_in_cycle_record(
			p_project_root,
			p_request_id,
			p_record
	)
	if not bool(validation.get("accepted", false)):
		if bool(validation.get("integrity_rejected", false)):
			_apply_integrity_rejected_snapshot(p_request_id, str(validation.get("reason", "")))
		return
	_latest_cycle_summary = Framing.clone_dict(p_record)


func _handle_cycle_finished(
		p_project_root: String,
		p_request_id: String,
		p_record: Dictionary[String, Variant]
) -> void:
	var summary_copy: Dictionary[String, Variant] = Framing.clone_dict(_latest_cycle_summary)
	_latest_cycle_summary.clear()
	var validation: Dictionary[String, Variant] = _watch_state.validate_and_apply_cycle_finished(
			p_project_root,
			p_request_id,
			p_record,
			summary_copy
	)
	if not bool(validation.get("accepted", false)):
		if bool(validation.get("integrity_rejected", false)):
			_apply_integrity_rejected_snapshot(p_request_id, str(validation.get("reason", "")))
		return
	var cycle_snapshot: Dictionary[String, Variant] = _bridge.get_request_snapshot(p_request_id)
	if cycle_snapshot.is_empty():
		cycle_snapshot = {
			"command_kind": JsonlStreamParser.CommandKind.WATCH,
			"request_id": p_request_id,
			"generation": _watch_state.watch_generation,
			"cycle": _watch_state.cycle_number,
		}
	cycle_snapshot["summary"] = summary_copy
	cycle_snapshot["stream_finalized"] = true
	var cycle_status: int = int(
			validation.get("cycle_status", WatchStateModel.CycleStatus.WATCHING_IDLE)
	)
	if bool(validation.get("empty_change", false)):
		cycle_snapshot["state"] = JsonlStreamParser.BridgeState.EMPTY
		cycle_snapshot["empty"] = true
		cycle_snapshot["message"] = (
				_watch_state.status_message if not _watch_state.status_message.is_empty()
				else "No tests were affected"
		)
	else:
		var raw_status: String = str(p_record.get("status", "")).strip_edges().to_lower()
		var summary_status: String = str(summary_copy.get("status", "")).strip_edges().to_lower()
		if raw_status == "strict_fail" or summary_status == "strict_fail":
			cycle_snapshot["state"] = JsonlStreamParser.BridgeState.STRICT_FAILED
		else:
			cycle_snapshot["state"] = _bridge_state_for_cycle_status(cycle_status)
		if cycle_status == WatchStateModel.CycleStatus.STALE:
			cycle_snapshot["stale"] = true
		if not _watch_state.status_message.is_empty():
			cycle_snapshot["message"] = _watch_state.status_message
	_view_model.apply_run_snapshot(cycle_snapshot)


func _apply_integrity_rejected_snapshot(p_request_id: String, p_reason: String) -> void:
	_latest_cycle_summary.clear()
	if _view_model == null:
		return
	var snapshot: Dictionary[String, Variant] = {
		"command_kind": JsonlStreamParser.CommandKind.WATCH,
		"request_id": p_request_id,
		"state": JsonlStreamParser.BridgeState.INCOMPLETE,
		"generation": _watch_state.watch_generation,
		"cycle": _watch_state.cycle_number,
		"completed": false,
		"stream_finalized": true,
		"summary": {} as Dictionary[String, Variant],
		"message": (
				p_reason if not p_reason.is_empty()
				else "Watch stream failed integrity verification"
		),
	}
	_view_model.apply_run_snapshot(snapshot)


static func _bridge_state_for_cycle_status(p_cycle_status: int) -> int:
	match p_cycle_status:
		WatchStateModel.CycleStatus.PASSED, WatchStateModel.CycleStatus.WIDENED:
			return JsonlStreamParser.BridgeState.PASSED
		WatchStateModel.CycleStatus.FAILED:
			return JsonlStreamParser.BridgeState.FAILED
		WatchStateModel.CycleStatus.EMPTY_CHANGE:
			return JsonlStreamParser.BridgeState.EMPTY
		WatchStateModel.CycleStatus.STALE:
			return JsonlStreamParser.BridgeState.STALE
		WatchStateModel.CycleStatus.ERROR:
			return JsonlStreamParser.BridgeState.ERROR
		WatchStateModel.CycleStatus.INCOMPLETE:
			return JsonlStreamParser.BridgeState.INCOMPLETE
	return JsonlStreamParser.BridgeState.IDLE


func _is_request_live(p_request_id: String) -> bool:
	if p_request_id.is_empty() or _bridge == null:
		return false
	return not _bridge.get_request_snapshot(p_request_id).is_empty()


func _wait_until_request_exits(p_request_id: String) -> void:
	if _bridge == null or p_request_id.is_empty():
		return
	var deadline_msec: int = Time.get_ticks_msec() + CliBridge.DEFAULT_DISPOSE_GRACE_MSEC
	while _is_request_live(p_request_id) and Time.get_ticks_msec() < deadline_msec:
		_bridge.poll()
		OS.delay_msec(5)


static func _to_packed_string_array(p_value: Variant) -> PackedStringArray:
	var result: PackedStringArray = PackedStringArray()
	if p_value is PackedStringArray:
		return (p_value as PackedStringArray).duplicate()
	if p_value is Array:
		for item: Variant in p_value as Array:
			var text: String = str(item).strip_edges()
			if not text.is_empty():
				result.append(text)
	return result
