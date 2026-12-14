## Incremental UTF-8 JSONL stream parser and fail-closed state machine for gdtest CLI commands.
@tool
extends RefCounted

## Supported gdtest CLI command families parsed by the editor bridge.
enum CommandKind { RUN, WATCH, LIST, CONFIG, BENCH, PROFILES }

## Typed bridge execution states surfaced to the editor view model and UI.
enum BridgeState {
	IDLE,
	RUNNING,
	PASSED,
	EMPTY,
	FAILED,
	STRICT_FAILED,
	STALE,
	CANCELED,
	ERROR,
	INCOMPLETE,
}

## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

## Maximum allowed single JSONL record size in bytes (16 MiB).
const MAX_RECORD_BYTES: int = 16777216
## Maximum retained stderr tail size in bytes (64 KiB).
const MAX_STDERR_BYTES: int = 65536
## Maximum retained diagnostic entries per request.
const MAX_DIAGNOSTICS: int = 256
## Maximum allowed JSON container nesting depth.
const MAX_JSON_NESTING: int = 64

## Active CLI command family (`CommandKind`).
var command_kind: int:
	get:
		return _command_kind

## Current fail-closed bridge state (`BridgeState`).
var state: int:
	get:
		return _state

## Correlated request identifier for this stream.
var request_id: String:
	get:
		return _request_id

## Active run identifier for the latest attempt.
var active_run_id: String:
	get:
		return _active_run_id

## Latest observed project generation.
var generation: int:
	get:
		return _generation

## Active watch cycle index (1-based for watch streams, 0 otherwise).
var cycle: int:
	get:
		return _cycle

## Whether an authoritative terminal completion record has been validated.
var completed: bool:
	get:
		return _completed

## Whether the parser entered a fail-closed fatal error state on this stream.
var has_fatal_error: bool:
	get:
		return _fatal_error

## Process or terminal exit code (`-1` while unknown).
var exit_code: int:
	get:
		return _exit_code

var _command_kind: int = CommandKind.RUN
var _state: int = BridgeState.IDLE
var _request_id: String = ""
var _active_run_id: String = ""
var _superseded_run_ids: Dictionary[String, bool] = {}
var _generation: int = 0
var _cycle: int = 0
var _completed: bool = false
var _fatal_error: bool = false
var _strict_policy_failure: bool = false
var _stale: bool = false
var _empty: bool = false
var _exit_code: int = -1
var _terminal_status: String = ""
var _terminal_message: String = ""

var _max_record_bytes: int = MAX_RECORD_BYTES
var _max_stderr_bytes: int = MAX_STDERR_BYTES
var _max_diagnostics: int = MAX_DIAGNOSTICS
var _max_json_nesting: int = MAX_JSON_NESTING

var _pending_bytes: PackedByteArray = PackedByteArray()
var _line_number: int = 0
var _stderr_tail: PackedByteArray = PackedByteArray()
var _stderr_total_bytes: int = 0
var _stderr_truncated: bool = false
var _dropped_diagnostics: int = 0

var _events: Array[Dictionary] = []
var _diagnostics: Array[Dictionary] = []
var _stale_retries: Array[Dictionary] = []
var _watch_cycles: Array[Dictionary] = []
var _summary_record: Dictionary[String, Variant] = {}
var _timings_ns: Dictionary[String, Variant] = {}
var _document: Dictionary[String, Variant] = {}
var _watch_finished_record: Dictionary[String, Variant] = {}
var _benchmark_results_record: Dictionary[String, Variant] = {}
var _benchmark_comparison: Dictionary[String, Variant] = {}

var _cases_started: int = 0
var _cases_finished: int = 0
var _selected_count: int = 0
var _passed_count: int = 0
var _failed_count: int = 0
var _skipped_count: int = 0
var _todo_count: int = 0
var _void_count: int = 0
var _errored_count: int = 0
var _canceled_count: int = 0
var _current_case_id: String = ""
var _current_case_name: String = ""
var _finished_case_ids: Dictionary[String, bool] = {}
var _run_duration_ns: int = 0
var _has_elapsed_duration: bool = false
var _case_duration_sum_ns: int = 0
var _stream_finalized: bool = false


func _init(
		p_command_kind: int = CommandKind.RUN,
		p_expected_request_id: String = "",
		p_max_record_bytes: int = MAX_RECORD_BYTES,
		p_max_stderr_bytes: int = MAX_STDERR_BYTES,
		p_max_diagnostics: int = MAX_DIAGNOSTICS,
		p_max_json_nesting: int = MAX_JSON_NESTING
) -> void:
	_max_record_bytes = maxi(64, p_max_record_bytes)
	_max_stderr_bytes = maxi(64, p_max_stderr_bytes)
	_max_diagnostics = maxi(1, p_max_diagnostics)
	_max_json_nesting = maxi(2, p_max_json_nesting)
	reset(p_command_kind, p_expected_request_id)


## Resets all parser state for a new CLI request and enters `BridgeState.RUNNING`.
func reset(p_command_kind: int, p_expected_request_id: String = "") -> void:
	_command_kind = p_command_kind
	_state = BridgeState.RUNNING
	_request_id = p_expected_request_id
	_active_run_id = ""
	_superseded_run_ids.clear()
	_generation = 0
	_cycle = 0
	_completed = false
	_fatal_error = false
	_strict_policy_failure = false
	_stale = false
	_empty = false
	_exit_code = -1
	_terminal_status = ""
	_terminal_message = ""
	_pending_bytes = PackedByteArray()
	_line_number = 0
	_stderr_tail = PackedByteArray()
	_stderr_total_bytes = 0
	_stderr_truncated = false
	_dropped_diagnostics = 0
	_events.clear()
	_diagnostics.clear()
	_stale_retries.clear()
	_watch_cycles.clear()
	_summary_record.clear()
	_timings_ns.clear()
	_document.clear()
	_watch_finished_record.clear()
	_benchmark_results_record.clear()
	_benchmark_comparison.clear()
	_stream_finalized = false
	_reset_live_counters()


## Feeds an arbitrary raw stdout byte chunk and returns parsed records emitted by this chunk.
func push_stdout_chunk(p_chunk: PackedByteArray) -> Array[Dictionary]:
	var emitted: Array[Dictionary] = []
	if p_chunk.is_empty() or _fatal_error:
		return emitted
	var split: Dictionary[String, Variant] = Framing.extract_bounded_lines(
			_pending_bytes,
			p_chunk,
			_max_record_bytes
	)
	_pending_bytes = split["pending"] as PackedByteArray
	for line_bytes: PackedByteArray in split["lines"] as Array[PackedByteArray]:
		var processed: Dictionary[String, Variant] = _process_line_bytes(line_bytes, false)
		if not processed.is_empty():
			emitted.append(processed)
		if _fatal_error:
			return emitted
	if bool(split.get("overflow", false)):
		_line_number += 1
		_fail_closed(
				"stream.record_too_large",
				"stream record exceeds maximum %d bytes" % _max_record_bytes,
				BridgeState.INCOMPLETE
		)
	return emitted


## Feeds a raw stderr byte chunk while preserving only a bounded trailing window.
func push_stderr_chunk(p_chunk: PackedByteArray) -> void:
	if p_chunk.is_empty():
		return
	_stderr_total_bytes += p_chunk.size()
	var updated: Dictionary[String, Variant] = Framing.append_bounded_tail(
			_stderr_tail,
			p_chunk,
			_max_stderr_bytes
	)
	_stderr_tail = updated["tail"] as PackedByteArray
	if bool(updated.get("truncated", false)):
		_stderr_truncated = true


## Ingests a pre-bounded stderr tail chunk and any bytes already dropped by background draining.
func feed_stderr_drained(p_chunk: PackedByteArray, p_dropped_bytes: int) -> void:
	if p_dropped_bytes > 0:
		_stderr_total_bytes += p_dropped_bytes
		_stderr_truncated = true
		_stderr_tail = PackedByteArray()
	if not p_chunk.is_empty():
		push_stderr_chunk(p_chunk)


## Finalizes the stream after process exit and enforces fail-closed completion checks.
func finalize(
		p_process_exit_code: int,
		p_cancel_requested: bool = false
) -> Dictionary[String, Variant]:
	if not _fatal_error and not _pending_bytes.is_empty():
		var remainder: PackedByteArray = _pending_bytes
		_pending_bytes = PackedByteArray()
		_process_line_bytes(remainder, true)
	_stream_finalized = true
	if _fatal_error:
		_completed = false
		if _exit_code < 0 and p_process_exit_code >= 0:
			_exit_code = p_process_exit_code
		return build_snapshot()
	if not _completed:
		_finalize_without_terminal(p_process_exit_code, p_cancel_requested)
		return build_snapshot()
	_validate_final_exit_code(p_process_exit_code)
	return build_snapshot()


## Returns the bounded UTF-8 stderr tail safely without emitting Godot decode errors.
func get_stderr_tail() -> String:
	if _stderr_tail.is_empty():
		return ""
	var sanitized: PackedByteArray = Framing.sanitize_utf8_tail(_stderr_tail)
	if sanitized.is_empty():
		return ""
	return sanitized.get_string_from_utf8()


## Returns a shallow copy of retained stream diagnostics.
func get_diagnostics() -> Array[Dictionary]:
	return _diagnostics.duplicate(true)


## Returns a shallow copy of active execution events.
func get_events() -> Array[Dictionary]:
	return _events.duplicate(true)


## Returns a snapshot dictionary summarizing current stream progress and terminal state.
func build_snapshot() -> Dictionary[String, Variant]:
	return {
		"command_kind": _command_kind,
		"state": _state,
		"state_label": state_label(_state),
		"request_id": _request_id,
		"run_id": _active_run_id,
		"generation": _generation,
		"cycle": _cycle,
		"completed": _completed,
		"stream_finalized": _stream_finalized,
		"exit_code": _exit_code,
		"strict_policy_failure": _strict_policy_failure,
		"stale": _stale,
		"empty": _empty,
		"terminal_status": _terminal_status,
		"message": _terminal_message,
		"cases_started": _cases_started,
		"cases_finished": _cases_finished,
		"selected_count": _selected_count,
		"passed_count": _passed_count,
		"failed_count": _failed_count,
		"skipped_count": _skipped_count,
		"todo_count": _todo_count,
		"void_count": _void_count,
		"errored_count": _errored_count,
		"canceled_count": _canceled_count,
		"current_case_id": _current_case_id,
		"current_case_name": _current_case_name,
		"duration_ns": _run_duration_ns if _run_duration_ns > 0 else _case_duration_sum_ns,
		"has_elapsed": _has_elapsed_duration,
		"elapsed_ns": _run_duration_ns if _has_elapsed_duration else -1,
		"case_duration_sum_ns": _case_duration_sum_ns,
		"summary": Framing.clone_dict(_summary_record),
		"timings_ns": Framing.clone_dict(_timings_ns),
		"document": Framing.clone_dict(_document),
		"watch_cycles": _watch_cycles.duplicate(true),
		"watch_finished": Framing.clone_dict(_watch_finished_record),
		"benchmark_results": Framing.clone_dict(_benchmark_results_record),
		"benchmark_comparison": Framing.clone_dict(_benchmark_comparison),
		"stale_retries": _stale_retries.duplicate(true),
		"events": _events.duplicate(true),
		"diagnostics": _diagnostics.duplicate(true),
		"dropped_diagnostics": _dropped_diagnostics,
		"stderr_tail": get_stderr_tail(),
		"stderr_total_bytes": _stderr_total_bytes,
		"stderr_truncated": _stderr_truncated,
	}


## Returns the human-readable status label for a `BridgeState` value.
static func state_label(p_state: int) -> String:
	return Framing.state_label_for_ordinal(p_state)


func _finalize_without_terminal(p_process_exit_code: int, p_cancel_requested: bool) -> void:
	if p_cancel_requested and p_process_exit_code == 130 and _is_document_command():
		_state = BridgeState.CANCELED
		_exit_code = 130
		_terminal_status = "canceled"
		_terminal_message = "Request canceled"
		return
	var missing_message: String = "Stream ended without an authoritative terminal completion record"
	if p_process_exit_code >= 0:
		missing_message += " (exit code %d)" % p_process_exit_code
	_append_diagnostic("stream.missing_terminal", missing_message, _line_number)
	_state = BridgeState.INCOMPLETE
	_exit_code = p_process_exit_code
	_terminal_message = missing_message


func _validate_final_exit_code(p_process_exit_code: int) -> void:
	if p_process_exit_code < 0:
		return
	if _is_document_command():
		if _state == BridgeState.PASSED and p_process_exit_code != 0:
			_fail_closed(
					"stream.exit_code_mismatch",
					"Command returned ok document but exited with code %d" % p_process_exit_code,
					BridgeState.ERROR
			)
		_exit_code = p_process_exit_code
		return
	if (_state == BridgeState.PASSED or _state == BridgeState.EMPTY) and p_process_exit_code != 0:
		_fail_closed(
				"stream.exit_code_mismatch",
				(
						"Terminal summary asserted success but process exited with code %d"
						% p_process_exit_code
				),
				BridgeState.INCOMPLETE
		)
		_exit_code = p_process_exit_code


func _is_document_command() -> bool:
	return _command_kind in [CommandKind.LIST, CommandKind.CONFIG, CommandKind.PROFILES]


func _reset_live_counters() -> void:
	_cases_started = 0
	_cases_finished = 0
	_selected_count = 0
	_passed_count = 0
	_failed_count = 0
	_skipped_count = 0
	_todo_count = 0
	_void_count = 0
	_errored_count = 0
	_canceled_count = 0
	_current_case_id = ""
	_current_case_name = ""
	_finished_case_ids.clear()
	_run_duration_ns = 0
	_has_elapsed_duration = false
	_case_duration_sum_ns = 0


func _process_line_bytes(
		p_raw_bytes: PackedByteArray,
		p_unterminated: bool
) -> Dictionary[String, Variant]:
	var empty_result: Dictionary[String, Variant] = {}
	var trimmed_bytes: PackedByteArray = Framing.trim_ascii_whitespace(p_raw_bytes)
	if trimmed_bytes.is_empty():
		return empty_result
	_line_number += 1
	var outcome: Dictionary[String, Variant] = Framing.decode_json_object(
			trimmed_bytes,
			p_unterminated,
			_max_json_nesting
	)
	if not bool(outcome.get("ok", false)):
		var target_state: int = BridgeState.INCOMPLETE if bool(
				outcome.get("incomplete", false)
		) else BridgeState.ERROR
		_fail_closed(
				str(outcome.get("code", "stream.malformed_record")),
				str(outcome.get("message", "malformed JSONL record")),
				target_state
		)
		return empty_result
	var decoded: Dictionary[String, Variant] = Framing.to_string_dict(outcome.get("record"))
	if _is_document_command():
		return _handle_document_record(decoded)
	return _handle_stream_record(decoded)


func _handle_document_record(p_record: Dictionary[String, Variant]) -> Dictionary[String, Variant]:
	var empty_result: Dictionary[String, Variant] = {}
	var error_message: String = Framing.validate_document_record(
			p_record,
			_completed,
			_command_kind == CommandKind.LIST,
			_command_kind == CommandKind.PROFILES
	)
	if not error_message.is_empty():
		_fail_closed("stream.malformed_record", error_message, BridgeState.ERROR)
		return empty_result
	var document_status: String = str(p_record.get("status", ""))
	_document = p_record
	_completed = true
	_terminal_status = document_status
	var document_generation: int = int(p_record.get("generation", 0))
	if document_generation > 0:
		_generation = document_generation
	if document_status == "ok":
		_state = BridgeState.PASSED
		_exit_code = 0
		_terminal_message = ""
	else:
		_state = BridgeState.ERROR
		_exit_code = 2
		_terminal_message = Framing.extract_document_error_message(p_record)
	return p_record


func _handle_stream_record(p_record: Dictionary[String, Variant]) -> Dictionary[String, Variant]:
	var empty_result: Dictionary[String, Variant] = {}
	var record_type_variant: Variant = p_record.get("type", "")
	if typeof(record_type_variant) != TYPE_STRING or str(record_type_variant).is_empty():
		_fail_closed("stream.malformed_record", "stream record missing type", BridgeState.ERROR)
		return empty_result
	var record_type: String = str(record_type_variant)
	var record_request_id: String = str(p_record.get("request_id", ""))
	var record_run_id: String = str(p_record.get("run_id", ""))
	if _is_obsolete_correlation(record_type, record_request_id, record_run_id):
		return empty_result
	if _command_kind == CommandKind.RUN:
		return _handle_run_record(record_type, p_record, record_request_id, record_run_id)
	if _command_kind == CommandKind.WATCH:
		return _handle_watch_record(record_type, p_record, record_request_id, record_run_id)
	return _handle_benchmark_record(record_type, p_record, record_request_id, record_run_id)


func _is_obsolete_correlation(p_type: String, p_request_id: String, p_run_id: String) -> bool:
	if not p_request_id.is_empty():
		if _request_id.is_empty():
			_request_id = p_request_id
		elif p_request_id != _request_id:
			var mismatch_message: String = (
					"ignored record for obsolete request_id '%s' (active '%s')"
					% [p_request_id, _request_id]
			)
			_record_late_event(mismatch_message, p_type, p_request_id, p_run_id)
			return true
	if not p_run_id.is_empty() and _superseded_run_ids.has(p_run_id):
		_record_late_event(
				"ignored record for superseded run_id '%s'" % p_run_id,
				p_type,
				p_request_id,
				p_run_id
		)
		return true
	return false


func _handle_run_record(
		p_type: String,
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	var empty_result: Dictionary[String, Variant] = {}
	if p_type == "stale_retry":
		_apply_stale_retry(p_record, p_request_id, p_run_id)
		return p_record
	if p_type == "summary":
		return _accept_run_summary(p_record, p_request_id, p_run_id, true)
	if p_type == "timings":
		_apply_timings_record(p_record)
		return p_record
	if not Framing.is_run_event_type(p_type):
		var unknown_message: String = "unsupported run stream record type '%s'" % p_type
		_fail_closed(
				"stream.unknown_record",
				unknown_message,
				BridgeState.ERROR,
				p_type,
				p_request_id,
				p_run_id
		)
		return empty_result
	return _accept_execution_event(p_type, p_record, p_request_id, p_run_id)


func _handle_watch_record(
		p_type: String,
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	if p_type == "watch_cycle_started":
		return _accept_watch_cycle_started(p_record, p_request_id, p_run_id)
	if p_type == "watch_cycle_finished":
		return _accept_watch_cycle_finished(p_record, p_request_id, p_run_id)
	if p_type == "watch_finished":
		return _accept_watch_finished(p_record, p_request_id, p_run_id)
	if p_type == "summary":
		return _accept_run_summary(p_record, p_request_id, p_run_id, false)
	return _accept_watch_tail_record(p_type, p_record, p_request_id, p_run_id)


func _accept_watch_tail_record(
		p_type: String,
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	if p_type == "stale_retry":
		if _completed:
			_record_late_event(
					"ignored stale_retry after watch_finished",
					p_type,
					p_request_id,
					p_run_id
			)
			return {}
		_apply_stale_retry(p_record, p_request_id, p_run_id)
		return p_record
	if p_type == "timings":
		if _completed:
			_record_late_event(
					"ignored timings after watch_finished",
					p_type,
					p_request_id,
					p_run_id
			)
			return {}
		_apply_timings_record(p_record)
		return p_record
	if not Framing.is_run_event_type(p_type):
		_fail_closed(
				"stream.unknown_record",
				"unsupported watch stream record type '%s'" % p_type,
				BridgeState.ERROR,
				p_type,
				p_request_id,
				p_run_id
		)
		return {}
	return _accept_execution_event(p_type, p_record, p_request_id, p_run_id)


func _accept_watch_cycle_started(
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	if _completed:
		_record_late_event(
				"ignored watch_cycle_started after watch_finished",
				"watch_cycle_started",
				p_request_id,
				p_run_id
		)
		return {}
	_cycle = int(p_record.get("cycle", _watch_cycles.size() + 1))
	var record_generation: int = int(p_record.get("generation", 0))
	if record_generation > 0:
		_generation = record_generation
	_active_run_id = ""
	_events.clear()
	_reset_live_counters()
	_state = BridgeState.RUNNING
	return p_record


func _accept_watch_cycle_finished(
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	if _completed:
		_record_late_event(
				"ignored watch_cycle_finished after watch_finished",
				"watch_cycle_finished",
				p_request_id,
				p_run_id
		)
		return {}
	var cycle_record: Dictionary[String, Variant] = Framing.clone_dict(p_record)
	if not _summary_record.is_empty():
		cycle_record["summary"] = Framing.clone_dict(_summary_record)
	_watch_cycles.append(cycle_record)
	return p_record


func _accept_watch_finished(
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	var empty_result: Dictionary[String, Variant] = {}
	if _completed:
		_record_late_event(
				"ignored duplicate watch_finished after watch completion",
				"watch_finished",
				p_request_id,
				p_run_id
		)
		return empty_result
	var validation_error: String = Framing.validate_watch_finished(p_record)
	if not validation_error.is_empty():
		_fail_closed(
				"stream.inconsistent_terminal",
				validation_error,
				BridgeState.ERROR,
				"watch_finished",
				p_request_id,
				p_run_id
		)
		return empty_result
	var watch_status: String = str(p_record.get("status", ""))
	_state = BridgeState.CANCELED if watch_status == "canceled" else BridgeState.ERROR
	_watch_finished_record = Framing.clone_dict(p_record)
	_completed = true
	_exit_code = int(p_record.get("exit_code", -1))
	_terminal_status = watch_status
	_terminal_message = str(p_record.get("message", ""))
	var finished_generation: int = int(p_record.get("generation", 0))
	if finished_generation > 0:
		_generation = finished_generation
	return p_record


func _handle_benchmark_record(
		p_type: String,
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	var empty_result: Dictionary[String, Variant] = {}
	if p_type == "stale_retry":
		_apply_stale_retry(p_record, p_request_id, p_run_id)
		return p_record
	if p_type == "benchmark_results":
		return _accept_benchmark_results(p_record, p_request_id, p_run_id)
	if p_type == "benchmark_comparison":
		_benchmark_comparison = Framing.to_string_dict(p_record.get("comparison"))
		return p_record
	if not Framing.is_benchmark_event_type(p_type):
		_fail_closed(
				"stream.unknown_record",
				"unsupported benchmark stream record type '%s'" % p_type,
				BridgeState.ERROR,
				p_type,
				p_request_id,
				p_run_id
		)
		return empty_result
	return _accept_benchmark_event(p_type, p_record, p_request_id, p_run_id)


func _accept_benchmark_results(
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	var empty_result: Dictionary[String, Variant] = {}
	if _completed:
		_record_late_event(
				"ignored duplicate benchmark_results after completion",
				"benchmark_results",
				p_request_id,
				p_run_id
		)
		return empty_result
	var validation_error: String = Framing.validate_benchmark_results(p_record)
	if not validation_error.is_empty():
		_fail_closed(
				"stream.inconsistent_terminal",
				validation_error,
				BridgeState.ERROR,
				"benchmark_results",
				p_request_id,
				p_run_id
		)
		return empty_result
	_benchmark_results_record = Framing.clone_dict(p_record)
	_completed = true
	_exit_code = int(p_record.get("exit_code", -1))
	_stale = bool(p_record.get("stale", false))
	_empty = bool(p_record.get("empty", false))
	_terminal_status = str(p_record.get("status", ""))
	_terminal_message = str(p_record.get("message", ""))
	if not p_run_id.is_empty():
		_active_run_id = p_run_id
	var benchmark_generation: int = int(p_record.get("generation", 0))
	if benchmark_generation > 0:
		_generation = benchmark_generation
	if _terminal_status == "fail" or _terminal_status == "strict_fail":
		_state = BridgeState.STALE if _stale else BridgeState.ERROR
	else:
		_state = Framing.state_for_run_status(_terminal_status, _stale)
	return p_record


func _accept_benchmark_event(
		p_type: String,
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	if not _begin_live_event(p_type, p_record, p_request_id, p_run_id):
		return {}
	if p_type == "benchmark_started":
		_cases_started += 1
		_current_case_id = str(p_record.get("benchmark_id", ""))
		_current_case_name = str(p_record.get("name", _current_case_id))
	elif p_type == "benchmark_finished":
		_cases_finished += 1
		if str(p_record.get("status", "")) == "pass":
			_passed_count += 1
		else:
			_errored_count += 1
	_events.append(p_record)
	return p_record


func _accept_run_summary(
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String,
		p_mark_completed: bool
) -> Dictionary[String, Variant]:
	var empty_result: Dictionary[String, Variant] = {}
	if _completed:
		_record_late_event("ignored duplicate terminal summary", "summary", p_request_id, p_run_id)
		return empty_result
	var validation_error: String = Framing.validate_run_summary(p_record)
	if not validation_error.is_empty():
		_fail_closed(
				"stream.inconsistent_terminal",
				validation_error,
				BridgeState.ERROR,
				"summary",
				p_request_id,
				p_run_id
		)
		return empty_result
	_apply_run_summary(p_record, p_mark_completed)
	return p_record


func _accept_execution_event(
		p_type: String,
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	if not _begin_live_event(p_type, p_record, p_request_id, p_run_id):
		return {}
	if p_type == "case_started":
		_cases_started += 1
		_current_case_id = str(p_record.get("test_id", ""))
		_current_case_name = str(p_record.get("name", _current_case_id))
	elif p_type == "case_finished":
		var finished_test_id: String = str(p_record.get("test_id", ""))
		var already_counted: bool = (
				not finished_test_id.is_empty()
				and _finished_case_ids.has(finished_test_id)
		)
		if not already_counted:
			if not finished_test_id.is_empty():
				_finished_case_ids[finished_test_id] = true
			_cases_finished += 1
			_increment_case_status_counter(str(p_record.get("status", "")))
			var case_duration: int = int(p_record.get("duration_ns", 0))
			if case_duration > 0:
				_case_duration_sum_ns += case_duration
	elif p_type == "run_finished":
		var finished_duration: int = int(p_record.get("duration_ns", 0))
		if finished_duration > 0:
			_run_duration_ns = finished_duration
			_has_elapsed_duration = true
	_events.append(p_record)
	return p_record


func _begin_live_event(
		p_type: String,
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> bool:
	if _completed:
		_record_late_event(
				"ignored event '%s' after completion" % p_type,
				p_type,
				p_request_id,
				p_run_id
		)
		return false
	if not _check_and_bind_run_id(p_type, p_request_id, p_run_id):
		return false
	var event_generation: int = int(p_record.get("generation", 0))
	if event_generation > 0:
		_generation = event_generation
	return true


func _check_and_bind_run_id(p_type: String, p_request_id: String, p_run_id: String) -> bool:
	if p_run_id.is_empty():
		return true
	if _active_run_id.is_empty():
		_active_run_id = p_run_id
		return true
	if p_run_id != _active_run_id:
		_record_late_event(
				"ignored event for unexpected run_id '%s' (active '%s')" % [
					p_run_id,
					_active_run_id,
				],
				p_type,
				p_request_id,
				p_run_id
		)
		return false
	return true


func _increment_case_status_counter(p_case_status: String) -> void:
	match p_case_status:
		"pass":
			_passed_count += 1
		"fail":
			_failed_count += 1
		"skip":
			_skipped_count += 1
		"todo":
			_todo_count += 1
		"void":
			_void_count += 1
		"error":
			_errored_count += 1
		"canceled":
			_canceled_count += 1


func _apply_timings_record(p_record: Dictionary[String, Variant]) -> void:
	var extracted: int = Framing.merge_timings_record(_timings_ns, p_record)
	if extracted >= 0:
		_run_duration_ns = extracted
		_has_elapsed_duration = true


func _apply_stale_retry(
		p_record: Dictionary[String, Variant],
		p_request_id: String,
		p_run_id: String
) -> void:
	if not p_run_id.is_empty():
		_superseded_run_ids[p_run_id] = true
	if not _active_run_id.is_empty():
		_superseded_run_ids[_active_run_id] = true
	_active_run_id = ""
	_events.clear()
	_timings_ns.clear()
	_reset_live_counters()
	_stale_retries.append(Framing.clone_dict(p_record))
	var retry_message: String = str(p_record.get("message", "stale generation retry"))
	_append_diagnostic(
			"stream.stale_retry",
			retry_message,
			_line_number,
			"stale_retry",
			p_request_id,
			p_run_id
	)


func _apply_run_summary(p_record: Dictionary[String, Variant], p_mark_completed: bool) -> void:
	_summary_record = Framing.clone_dict(p_record)
	if p_mark_completed:
		_completed = true
	_exit_code = int(p_record.get("exit_code", -1))
	_terminal_status = str(p_record.get("status", ""))
	_terminal_message = str(p_record.get("message", ""))
	if _terminal_message.is_empty() and typeof(p_record.get("error")) == TYPE_DICTIONARY:
		_terminal_message = str(Framing.to_string_dict(p_record.get("error")).get("message", ""))
	var nested_summary: Dictionary[String, Variant] = Framing.to_string_dict(
			p_record.get("summary")
	)
	_stale = bool(p_record.get("stale", false)) or bool(nested_summary.get("stale", false))
	_empty = bool(p_record.get("empty", false)) or _terminal_status == "empty"
	_strict_policy_failure = Framing.is_strict_policy_failure(p_record, nested_summary, _exit_code)
	var summary_run_id: String = str(p_record.get("run_id", ""))
	if not summary_run_id.is_empty():
		_active_run_id = summary_run_id
	var summary_generation: int = int(p_record.get("generation", 0))
	if summary_generation > 0:
		_generation = summary_generation
	if not nested_summary.is_empty():
		_selected_count = int(nested_summary.get("selected", _selected_count))
		_cases_finished = int(nested_summary.get("executed", _cases_finished))
		_passed_count = int(nested_summary.get("passed", _passed_count))
		_failed_count = int(nested_summary.get("failed", _failed_count))
		_skipped_count = int(nested_summary.get("skipped", _skipped_count))
		_todo_count = int(nested_summary.get("todo", _todo_count))
		_void_count = int(nested_summary.get("void", _void_count))
		_errored_count = int(nested_summary.get("errored", _errored_count))
		_canceled_count = int(nested_summary.get("canceled", _canceled_count))
	var summary_duration: int = int(
			p_record.get("duration_ns", nested_summary.get("duration_ns", 0))
	)
	if summary_duration > 0 and not _has_elapsed_duration:
		_run_duration_ns = summary_duration
		_has_elapsed_duration = true
	_state = Framing.state_for_run_status(_terminal_status, _stale)


func _record_late_event(
		p_message: String,
		p_type: String,
		p_request_id: String,
		p_run_id: String
) -> void:
	_append_diagnostic("stream.late_event", p_message, _line_number, p_type, p_request_id, p_run_id)


func _fail_closed(
		p_code: String,
		p_message: String,
		p_target_state: int,
		p_record_type: String = "",
		p_request_id: String = "",
		p_run_id: String = ""
) -> void:
	_fatal_error = true
	_completed = false
	_state = p_target_state
	_terminal_message = p_message
	_append_diagnostic(p_code, p_message, _line_number, p_record_type, p_request_id, p_run_id)


func _append_diagnostic(
		p_code: String,
		p_message: String,
		p_line: int = 0,
		p_record_type: String = "",
		p_request_id: String = "",
		p_run_id: String = ""
) -> void:
	if _diagnostics.size() >= _max_diagnostics:
		_dropped_diagnostics += 1
		return
	var entry: Dictionary[String, Variant] = {
		"code": p_code,
		"message": p_message,
		"line": p_line,
		"record_type": p_record_type,
		"request_id": p_request_id,
		"run_id": p_run_id,
	}
	_diagnostics.append(entry)
