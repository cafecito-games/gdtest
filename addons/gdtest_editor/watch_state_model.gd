## Project-scoped watch state machine, scope formatter, and fail-closed generation validator.
@tool
extends RefCounted

## Emitted whenever watch mode, cycle status, scope, widening details, or notices change.
signal state_changed

## Supported opt-in watch execution modes (`MANUAL` is always the default on startup).
enum WatchMode { MANUAL, WATCH_AFFECTED, WATCH_ALL }

## Authoritative lifecycle and latest-cycle classification surfaced in the watch status bar.
enum CycleStatus {
	MANUAL,
	STARTING,
	WATCHING_IDLE,
	RUNNING_CYCLE,
	PASSED,
	FAILED,
	WIDENED,
	EMPTY_CHANGE,
	STALE,
	INCOMPLETE,
	ERROR,
	STOPPING,
}

## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")

## Active watch mode (`WatchMode.MANUAL` on startup; never auto-enabled).
var active_mode: int:
	get:
		return _active_mode

## User's preferred opt-in watch mode stored locally outside `gdtest.json` for Toggle Watch.
var preferred_watch_mode: int:
	get:
		return _preferred_watch_mode

## Current watch cycle classification (`CycleStatus`).
var cycle_status: int:
	get:
		return _cycle_status

## Canonical project root associated with the currently owned watch process.
var owned_project_root: String:
	get:
		return _owned_project_root

## Correlation request ID of the single owned `gdtest watch` process, or empty when stopped.
var owned_request_id: String:
	get:
		return _owned_request_id

## Monotonic project generation proven by the latest accepted watch cycle.
var watch_generation: int:
	get:
		return _watch_generation

## Previous accounted project generation reported by the latest accepted watch cycle.
var previous_generation: int:
	get:
		return _previous_generation

## Latest 1-based watch cycle number accepted for the active owned watch session.
var cycle_number: int:
	get:
		return _cycle_number

## Human-readable description of the active watch scope.
var scope_label: String:
	get:
		return _scope_label

## Latest cycle scope token (`initial`, `affected`, `widened`, `empty`, `full`).
var cycle_scope: String:
	get:
		return _cycle_scope

## Whether the latest watch cycle widened beyond direct dependencies within the active scope.
var widened: bool:
	get:
		return _widened

## Human-readable reason explaining why the latest cycle widened within scope.
var widening_reason: String:
	get:
		return _widening_reason

## Whether the latest affected watch cycle matched zero tests (explicitly distinct from a pass).
var empty_change: bool:
	get:
		return _empty_change

## Project-relative paths reported as changed for the latest watch cycle.
var changed_paths: PackedStringArray:
	get:
		return _changed_paths.duplicate()

## Stable case IDs rerun during the latest watch cycle.
var rerun_case_ids: PackedStringArray:
	get:
		return _rerun_case_ids.duplicate()

## Structured affected-selection reasons reported for the latest watch cycle.
var selection_reasons: Array[Dictionary]:
	get:
		return _selection_reasons.duplicate(true)

## Concise status message from the latest watch cycle or terminal error.
var status_message: String:
	get:
		return _status_message

## Fail-closed integrity error recorded when watch proof is missing or generation regresses.
var integrity_error: String:
	get:
		return _integrity_error

## Non-intrusive contextual status notice (e.g. under-cursor refusal or shortcut feedback).
var status_notice: String:
	get:
		return _status_notice

## Severity tone for `status_notice` (`"info"`, `"warning"`, or `"error"`).
var status_notice_tone: String:
	get:
		return _status_notice_tone

## Whether watch mode is currently paused temporarily while a manual run executes.
var suspended_for_manual_run: bool:
	get:
		return _suspended_for_manual_run

## Count of passed cases in the latest completed watch cycle.
var last_cycle_passed: int:
	get:
		return _last_cycle_passed

## Count of failed or errored cases in the latest completed watch cycle.
var last_cycle_failed: int:
	get:
		return _last_cycle_failed

## Count of detected shortcut conflicts displayed in the watch bar's Shortcuts button.
var shortcut_conflict_count: int:
	get:
		return _shortcut_conflict_count

var _active_mode: int = WatchMode.MANUAL
var _preferred_watch_mode: int = WatchMode.WATCH_AFFECTED
var _cycle_status: int = CycleStatus.MANUAL
var _owned_project_root: String = ""
var _owned_request_id: String = ""
var _watch_generation: int = 0
var _previous_generation: int = 0
var _cycle_number: int = 0
var _active_cycle_open: bool = false
var _scope_label: String = "All tests"
var _scope_selectors: PackedStringArray = PackedStringArray()
var _scope_extra_arguments: PackedStringArray = PackedStringArray()
var _cycle_scope: String = ""
var _widened: bool = false
var _widening_reason: String = ""
var _empty_change: bool = false
var _changed_paths: PackedStringArray = PackedStringArray()
var _rerun_case_ids: PackedStringArray = PackedStringArray()
var _selection_reasons: Array[Dictionary] = []
var _status_message: String = ""
var _integrity_error: String = ""
var _status_notice: String = ""
var _status_notice_tone: String = "info"
var _suspended_for_manual_run: bool = false
var _last_cycle_passed: int = 0
var _last_cycle_failed: int = 0
var _shortcut_conflict_count: int = 0
var _rejected_event_count: int = 0


## Returns whether an opt-in watch session is active (watching, running a cycle, or stopping).
func is_watching() -> bool:
	return _active_mode != WatchMode.MANUAL


## Returns whether a watch cycle is currently executing cases.
func is_cycle_running() -> bool:
	return _active_cycle_open and _cycle_status == CycleStatus.RUNNING_CYCLE


## Returns how many stale, mismatched, or proof-less watch events were rejected fail-closed.
func get_rejected_event_count() -> int:
	return _rejected_event_count


## Returns the active watch scope selectors copy.
func get_scope_selectors() -> PackedStringArray:
	return _scope_selectors.duplicate()


## Returns the active watch scope CLI flags copy.
func get_scope_extra_arguments() -> PackedStringArray:
	return _scope_extra_arguments.duplicate()


## Clears all live watch state on project switch or disposal while preserving local preference.
func clear_project_state() -> void:
	_active_mode = WatchMode.MANUAL
	_cycle_status = CycleStatus.MANUAL
	_owned_project_root = ""
	_owned_request_id = ""
	_watch_generation = 0
	_previous_generation = 0
	_cycle_number = 0
	_active_cycle_open = false
	_scope_label = "All tests"
	_scope_selectors = PackedStringArray()
	_scope_extra_arguments = PackedStringArray()
	_cycle_scope = ""
	_widened = false
	_widening_reason = ""
	_empty_change = false
	_changed_paths = PackedStringArray()
	_rerun_case_ids = PackedStringArray()
	_selection_reasons.clear()
	_status_message = ""
	_integrity_error = ""
	_status_notice = ""
	_status_notice_tone = "info"
	_suspended_for_manual_run = false
	_last_cycle_passed = 0
	_last_cycle_failed = 0
	state_changed.emit()


## Updates the locally persisted preferred opt-in watch mode without starting watch.
func set_preferred_watch_mode(p_mode: int) -> void:
	var normalized: int = (
			WatchMode.WATCH_ALL if p_mode == WatchMode.WATCH_ALL
			else WatchMode.WATCH_AFFECTED
	)
	if normalized == _preferred_watch_mode:
		return
	_preferred_watch_mode = normalized
	state_changed.emit()


## Updates the shortcut conflict count badge displayed in the watch bar.
func set_shortcut_conflict_count(p_count: int) -> void:
	var clamped: int = maxi(0, p_count)
	if clamped == _shortcut_conflict_count:
		return
	_shortcut_conflict_count = clamped
	state_changed.emit()


## Updates the non-intrusive status notice shown in the watch detail strip.
func set_status_notice(p_message: String, p_tone: String = "info") -> void:
	var trimmed: String = p_message.strip_edges()
	var normalized_tone: String = p_tone if p_tone == "warning" or p_tone == "error" else "info"
	if trimmed == _status_notice and normalized_tone == _status_notice_tone:
		return
	_status_notice = trimmed
	_status_notice_tone = normalized_tone
	state_changed.emit()


## Clears the current contextual status notice.
func clear_status_notice() -> void:
	set_status_notice("", "info")


## Updates the displayed preview scope label when in Manual mode.
func set_preview_scope_label(p_label: String) -> void:
	var next_label: String = p_label.strip_edges()
	if next_label.is_empty():
		next_label = "All tests"
	if _active_mode == WatchMode.MANUAL and next_label != _scope_label:
		_scope_label = next_label
		state_changed.emit()


## Begins ownership of a newly spawned `gdtest watch --json` request for `p_project_root`.
func begin_watch_session(
		p_project_root: String,
		p_request_id: String,
		p_mode: int,
		p_scope_label: String,
		p_selectors: PackedStringArray,
		p_extra_arguments: PackedStringArray
) -> void:
	_owned_project_root = SourceLocationResolver.canonicalize_directory(p_project_root)
	_owned_request_id = p_request_id.strip_edges()
	_active_mode = p_mode if p_mode == WatchMode.WATCH_ALL else WatchMode.WATCH_AFFECTED
	_preferred_watch_mode = _active_mode
	_cycle_status = CycleStatus.STARTING
	_watch_generation = 0
	_previous_generation = 0
	_cycle_number = 0
	_active_cycle_open = false
	_scope_label = (
			p_scope_label.strip_edges() if not p_scope_label.strip_edges().is_empty()
			else "All tests"
	)
	_scope_selectors = p_selectors.duplicate()
	_scope_extra_arguments = p_extra_arguments.duplicate()
	_cycle_scope = ""
	_widened = false
	_widening_reason = ""
	_empty_change = false
	_changed_paths = PackedStringArray()
	_rerun_case_ids = PackedStringArray()
	_selection_reasons.clear()
	_status_message = ""
	_integrity_error = ""
	_suspended_for_manual_run = false
	_last_cycle_passed = 0
	_last_cycle_failed = 0
	state_changed.emit()


## Marks the owned watch session as stopping gracefully via `--control-stdin`.
func mark_stopping(p_suspended_for_manual: bool = false) -> void:
	_suspended_for_manual_run = p_suspended_for_manual
	if _active_mode != WatchMode.MANUAL:
		_cycle_status = CycleStatus.STOPPING
		_active_cycle_open = false
		state_changed.emit()


## Marks the owned watch session as paused cleanly while a manual run executes.
func mark_paused_for_manual_run() -> void:
	_suspended_for_manual_run = true
	if _active_mode != WatchMode.MANUAL:
		_cycle_status = CycleStatus.WATCHING_IDLE
		_active_cycle_open = false
		state_changed.emit()


## Transitions cleanly back to Manual mode after explicit Stop or cancellation.
func mark_stopped_manual() -> void:
	_active_mode = WatchMode.MANUAL
	_cycle_status = CycleStatus.MANUAL
	_owned_request_id = ""
	_active_cycle_open = false
	_suspended_for_manual_run = false
	state_changed.emit()


## Validates and applies a `watch_cycle_started` JSONL record fail-closed.
func validate_and_apply_cycle_started(
		p_project_root: String,
		p_request_id: String,
		p_record: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var owner_check: String = _validate_owner(p_project_root, p_request_id)
	if not owner_check.is_empty():
		_rejected_event_count += 1
		return { "accepted": false, "reason": owner_check }

	var next_cycle: int = int(p_record.get("cycle", 0))
	var next_generation: int = int(p_record.get("generation", 0))
	if next_cycle < 1 or next_generation < 1:
		return _reject_integrity("Watch cycle missing required positive cycle or generation proof")
	if next_cycle <= _cycle_number:
		return _reject_integrity(
				"Rejected out-of-order watch cycle #%d (current #%d)" % [next_cycle, _cycle_number]
		)
	if _watch_generation > 0 and next_generation < _watch_generation:
		return _reject_integrity(
				"Rejected stale watch generation %d (current %d)" % [
					next_generation,
					_watch_generation,
				]
		)

	_cycle_number = next_cycle
	_previous_generation = int(p_record.get("previous_generation", _watch_generation))
	_watch_generation = next_generation
	_active_cycle_open = true
	_cycle_status = CycleStatus.RUNNING_CYCLE
	_cycle_scope = str(p_record.get("scope", ""))
	_widened = bool(p_record.get("widened", false)) or _cycle_scope == "widened"
	_widening_reason = str(p_record.get("widening_reason", "")).strip_edges()
	_empty_change = _cycle_scope == "empty"
	_changed_paths = _extract_string_array(p_record, "changed_paths")
	_rerun_case_ids = PackedStringArray()
	_selection_reasons = _extract_reason_array(p_record)
	if _widened and _widening_reason.is_empty():
		_widening_reason = _first_reason_message(_selection_reasons)
	_status_message = str(p_record.get("message", "")).strip_edges()
	_integrity_error = ""
	_last_cycle_passed = 0
	_last_cycle_failed = 0
	state_changed.emit()
	return {
		"accepted": true,
		"cycle": _cycle_number,
		"generation": _watch_generation,
		"scope": _cycle_scope,
		"changed_paths": _changed_paths.duplicate(),
	}


## Validates an in-cycle execution or summary record against owner and monotonic generation.
func validate_in_cycle_record(
		p_project_root: String,
		p_request_id: String,
		p_record: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var owner_check: String = _validate_owner(p_project_root, p_request_id)
	if not owner_check.is_empty():
		_rejected_event_count += 1
		return { "accepted": false, "reason": owner_check }
	if not _active_cycle_open:
		_rejected_event_count += 1
		return { "accepted": false, "reason": "Watch record arrived outside an active cycle" }
	var record_generation: int = int(p_record.get("generation", 0))
	if record_generation > 0 and record_generation < _watch_generation:
		return _reject_integrity(
				"Rejected stale in-cycle record for generation %d (current %d)" % [
					record_generation,
					_watch_generation,
				]
		)
	var record_cycle: int = int(p_record.get("cycle", 0))
	if record_cycle > 0 and record_cycle != _cycle_number:
		return _reject_integrity(
				"Rejected mismatched in-cycle record for cycle #%d (active #%d)" % [
					record_cycle,
					_cycle_number,
				]
		)
	if str(p_record.get("type", "")) == "case_finished":
		var test_id: String = str(p_record.get("test_id", "")).strip_edges()
		if not test_id.is_empty() and not _rerun_case_ids.has(test_id):
			_rerun_case_ids.append(test_id)
	return { "accepted": true }


## Validates and applies a `watch_cycle_finished` JSONL record and its cycle summary fail-closed.
func validate_and_apply_cycle_finished(
		p_project_root: String,
		p_request_id: String,
		p_record: Dictionary[String, Variant],
		p_summary_record: Dictionary[String, Variant] = {}
) -> Dictionary[String, Variant]:
	var owner_check: String = _validate_owner(p_project_root, p_request_id)
	if not owner_check.is_empty():
		_rejected_event_count += 1
		return { "accepted": false, "reason": owner_check }

	var finished_cycle: int = int(p_record.get("cycle", 0))
	var finished_generation: int = int(p_record.get("generation", 0))
	if not _active_cycle_open or finished_cycle != _cycle_number:
		return _reject_integrity(
				"Watch cycle completion #%d did not match active cycle #%d" % [
					finished_cycle,
					_cycle_number,
				]
		)
	if finished_generation < 1 or finished_generation < _watch_generation:
		return _reject_integrity(
				"Watch cycle completion missing or regressed generation (%d < %d)" % [
					finished_generation,
					_watch_generation,
				]
		)
	if not bool(p_record.get("completed", false)):
		return _reject_integrity("Watch cycle completion record did not assert completed=true")

	_watch_generation = finished_generation
	_active_cycle_open = false
	_cycle_scope = str(p_record.get("scope", _cycle_scope))
	_widened = _widened or bool(p_record.get("widened", false)) or _cycle_scope == "widened"
	var finished_reason: String = str(p_record.get("widening_reason", "")).strip_edges()
	if not finished_reason.is_empty():
		_widening_reason = finished_reason
	var finished_reasons: Array[Dictionary] = _extract_reason_array(p_record)
	if not finished_reasons.is_empty():
		_selection_reasons = finished_reasons
	if _widened and _widening_reason.is_empty():
		_widening_reason = _first_reason_message(_selection_reasons)
	var finished_changed: PackedStringArray = _extract_string_array(p_record, "changed_paths")
	if not finished_changed.is_empty():
		_changed_paths = finished_changed

	var raw_status: String = str(p_record.get("status", "")).strip_edges().to_lower()
	var summary_status: String = str(p_summary_record.get("status", "")).strip_edges().to_lower()
	var is_stale: bool = (
			bool(p_record.get("stale", false))
			or bool(p_summary_record.get("stale", false))
			or raw_status == "stale"
			or summary_status == "stale"
	)
	var is_empty: bool = (
			_cycle_scope == "empty"
			or raw_status == "empty"
			or summary_status == "empty"
			or bool(p_summary_record.get("empty", false))
	)
	_empty_change = is_empty
	_status_message = str(p_record.get("message", _status_message)).strip_edges()
	if _status_message.is_empty():
		_status_message = str(p_summary_record.get("message", "")).strip_edges()

	var nested_summary: Dictionary[String, Variant] = Framing.to_string_dict(
			p_summary_record.get("summary")
	)
	_last_cycle_passed = int(nested_summary.get("passed", 0))
	_last_cycle_failed = int(
			nested_summary.get("failed", 0)
	) + int(nested_summary.get("errored", 0))
	for case_variant: Variant in Framing.array_field(nested_summary, "cases"):
		if typeof(case_variant) == TYPE_DICTIONARY:
			var case_id: String = str(
					Framing.to_string_dict(case_variant).get("id", "")
			).strip_edges()
			if not case_id.is_empty() and not _rerun_case_ids.has(case_id):
				_rerun_case_ids.append(case_id)

	if is_stale:
		_cycle_status = CycleStatus.STALE
	elif raw_status == "error" or summary_status == "error":
		_cycle_status = CycleStatus.ERROR
	elif raw_status == "fail" or raw_status == "strict_fail" or _last_cycle_failed > 0:
		_cycle_status = CycleStatus.FAILED
	elif is_empty:
		_cycle_status = CycleStatus.EMPTY_CHANGE
		if _status_message.is_empty():
			_status_message = "No tests were affected"
	elif _widened:
		_cycle_status = CycleStatus.WIDENED
	elif raw_status == "pass":
		_cycle_status = CycleStatus.PASSED
	else:
		_cycle_status = CycleStatus.WATCHING_IDLE

	state_changed.emit()
	return { "accepted": true, "cycle_status": _cycle_status, "empty_change": _empty_change }


## Applies terminal `gdtest watch` exit snapshot fail-closed when the owned watch process exits.
func apply_watch_terminated(
		p_project_root: String,
		p_request_id: String,
		p_result_snapshot: Dictionary[String, Variant]
) -> bool:
	if not _validate_owner(p_project_root, p_request_id).is_empty():
		_rejected_event_count += 1
		return false
	var bridge_state: int = int(
			p_result_snapshot.get("state", JsonlStreamParser.BridgeState.INCOMPLETE)
	)
	var message: String = str(p_result_snapshot.get("message", "")).strip_edges()
	_active_cycle_open = false
	_owned_request_id = ""
	if bridge_state == JsonlStreamParser.BridgeState.CANCELED:
		if not _suspended_for_manual_run:
			_active_mode = WatchMode.MANUAL
			_cycle_status = CycleStatus.MANUAL
		else:
			_cycle_status = CycleStatus.WATCHING_IDLE
	elif bridge_state == JsonlStreamParser.BridgeState.INCOMPLETE:
		_active_mode = WatchMode.MANUAL
		_cycle_status = CycleStatus.INCOMPLETE
		_integrity_error = (
				message if not message.is_empty()
				else "Watch stream ended without authoritative watch_finished proof"
		)
	else:
		_active_mode = WatchMode.MANUAL
		_cycle_status = CycleStatus.ERROR
		_status_message = (
				message if not message.is_empty()
				else "Watch session exited with an error"
		)
	state_changed.emit()
	return true


## Returns a concise display label for the current watch cycle status badge.
func format_cycle_status_label() -> String:
	if _suspended_for_manual_run and _active_mode != WatchMode.MANUAL:
		return "Watching · paused for manual run"
	var label: String = "Manual"
	match _cycle_status:
		CycleStatus.STARTING:
			label = "Starting watch..."
		CycleStatus.WATCHING_IDLE:
			label = "Watching · idle"
		CycleStatus.RUNNING_CYCLE:
			label = "Cycle #%d running" % maxi(1, _cycle_number)
		CycleStatus.PASSED:
			label = "Watching · Cycle #%d passed" % maxi(1, _cycle_number)
		CycleStatus.FAILED:
			label = "Watching · Cycle #%d failed" % maxi(1, _cycle_number)
		CycleStatus.WIDENED:
			label = "Widened within scope"
		CycleStatus.EMPTY_CHANGE:
			label = "Empty change"
		CycleStatus.STALE:
			label = "Stale"
		CycleStatus.INCOMPLETE:
			label = "Incomplete"
		CycleStatus.ERROR:
			label = "Watch error"
		CycleStatus.STOPPING:
			label = "Stopping watch..."
	return label


## Formats the detail strip line explaining widening, changed files, empty changes, or notices.
func format_detail_line() -> String:
	if not _integrity_error.is_empty():
		return "Watch integrity error · %s" % _integrity_error
	if not _status_notice.is_empty():
		return _status_notice
	if _active_mode == WatchMode.MANUAL and _cycle_status == CycleStatus.MANUAL:
		return ""
	if _cycle_status == CycleStatus.ERROR and not _status_message.is_empty():
		return "Watch error · %s" % _status_message
	var parts: PackedStringArray = PackedStringArray()
	if not _changed_paths.is_empty():
		parts.append("Changed: %s" % _format_path_list(_changed_paths))
	if _cycle_status == CycleStatus.EMPTY_CHANGE or _empty_change:
		parts.append("No tests were affected (prior results unchanged; not a full pass)")
	elif _widened:
		if not _widening_reason.is_empty():
			parts.append("Widened within scope: %s" % _widening_reason)
		else:
			parts.append("Widened within active scope")
	elif _cycle_status == CycleStatus.STALE:
		parts.append("Generation became stale; awaiting reconciliation")
	elif not _rerun_case_ids.is_empty() and _cycle_status != CycleStatus.RUNNING_CYCLE:
		parts.append(
				"Reran %d case%s" % [
					_rerun_case_ids.size(),
					"" if _rerun_case_ids.size() == 1 else "s",
				]
		)
	elif not _status_message.is_empty():
		parts.append(_status_message)
	return "  ·  ".join(parts)


## Builds CLI watch scope selectors, flags, and display label from `ExplorerFilterModel`.
static func build_watch_scope(p_filter_model: ExplorerFilterModel) -> Dictionary[String, Variant]:
	var selectors: PackedStringArray = PackedStringArray()
	var extra_arguments: PackedStringArray = PackedStringArray()
	var label_parts: PackedStringArray = PackedStringArray()
	if p_filter_model != null:
		if not p_filter_model.selected_profile_name.is_empty():
			extra_arguments.append("--profile")
			extra_arguments.append(p_filter_model.selected_profile_name)
			label_parts.append("Profile: %s" % p_filter_model.selected_profile_name)
		if not p_filter_model.selected_directory.is_empty():
			selectors.append(p_filter_model.selected_directory)
			label_parts.append(p_filter_model.selected_directory)
		if not p_filter_model.selected_suite_id.is_empty():
			extra_arguments.append("--suite-id")
			extra_arguments.append(p_filter_model.selected_suite_id)
			label_parts.append("Suite: %s" % p_filter_model.selected_suite_id.get_file())
		var included_tags: PackedStringArray = p_filter_model.get_included_tags()
		for tag_name: String in included_tags:
			extra_arguments.append("--tag")
			extra_arguments.append(tag_name)
			label_parts.append("+%s" % tag_name)
		if not included_tags.is_empty():
			extra_arguments.append("--tag-match")
			extra_arguments.append(p_filter_model.tag_match_mode)
		for excluded_tag: String in p_filter_model.get_excluded_tags():
			extra_arguments.append("--exclude-tag")
			extra_arguments.append(excluded_tag)
			label_parts.append("-%s" % excluded_tag)
	var label: String = " · ".join(label_parts) if not label_parts.is_empty() else "All tests"
	return { "selectors": selectors, "extra_arguments": extra_arguments, "scope_label": label }


## Maps `WatchMode` enum value to the CLI `--watch-mode` flag value (`"affected"` or `"full"`).
static func cli_watch_mode_flag(p_mode: int) -> String:
	return "full" if p_mode == WatchMode.WATCH_ALL else "affected"


func _validate_owner(p_project_root: String, p_request_id: String) -> String:
	if _owned_request_id.is_empty() or p_request_id != _owned_request_id:
		return "Watch event request_id does not match active watch owner"
	var canonical_root: String = SourceLocationResolver.canonicalize_directory(p_project_root)
	if canonical_root.is_empty() or canonical_root != _owned_project_root:
		return "Watch event project_root does not match active watch owner"
	return ""


func _reject_integrity(p_message: String) -> Dictionary[String, Variant]:
	_rejected_event_count += 1
	_active_cycle_open = false
	_cycle_status = CycleStatus.INCOMPLETE
	_integrity_error = p_message
	state_changed.emit()
	return { "accepted": false, "integrity_rejected": true, "reason": p_message }


static func _extract_string_array(
		p_record: Dictionary[String, Variant],
		p_key: String
) -> PackedStringArray:
	var result: PackedStringArray = PackedStringArray()
	for item: Variant in Framing.array_field(p_record, p_key):
		var text: String = str(item).strip_edges()
		if not text.is_empty():
			result.append(text)
	return result


static func _extract_reason_array(p_record: Dictionary[String, Variant]) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for item: Variant in Framing.array_field(p_record, "reasons"):
		if typeof(item) == TYPE_DICTIONARY:
			result.append(Framing.to_string_dict(item))
	return result


static func _first_reason_message(p_reasons: Array[Dictionary]) -> String:
	for raw_reason: Variant in p_reasons:
		var reason_entry: Dictionary[String, Variant] = Framing.to_string_dict(raw_reason)
		var message: String = str(reason_entry.get("message", "")).strip_edges()
		if not message.is_empty():
			return message
	return ""


static func _format_path_list(p_paths: PackedStringArray) -> String:
	if p_paths.size() <= 3:
		return ", ".join(p_paths)
	var head: PackedStringArray = PackedStringArray([p_paths[0], p_paths[1], p_paths[2]])
	return "%s (+%d more)" % [", ".join(head), p_paths.size() - 3]
