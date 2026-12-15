## Immutable, bounded project-session run history store for the Summary view.
@tool
extends RefCounted

## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Pure formatting, timing projection, status classification, and byte-bounding helpers.
const RunHistoryFormatter = preload("res://addons/gdtest_editor/run_history_formatter.gd")
## Pure result normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")
## Isolated terminal data used by the history builder.
const HistoryInput = preload("res://addons/gdtest_editor/run_history_input.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

## Default maximum number of frozen run snapshots retained in memory per project session.
const DEFAULT_MAX_RETAINED_RUNS: int = 25
## Default maximum total retained UTF-8 byte budget across all frozen runs (4 MiB).
const DEFAULT_MAX_RETAINED_BYTES: int = 4194304
## Default maximum captured output bytes retained per individual test case (16 KiB).
const DEFAULT_MAX_CASE_OUTPUT_BYTES: int = 16384
## Default maximum total captured output bytes retained across one run snapshot (64 KiB).
const DEFAULT_MAX_RUN_OUTPUT_BYTES: int = 65536
## Default maximum stderr tail bytes retained per run snapshot (16 KiB).
const DEFAULT_MAX_STDERR_BYTES: int = 16384

var _max_retained_runs: int = DEFAULT_MAX_RETAINED_RUNS
var _max_retained_bytes: int = DEFAULT_MAX_RETAINED_BYTES
var _max_case_output_bytes: int = DEFAULT_MAX_CASE_OUTPUT_BYTES
var _max_run_output_bytes: int = DEFAULT_MAX_RUN_OUTPUT_BYTES
var _max_stderr_bytes: int = DEFAULT_MAX_STDERR_BYTES

var _task: int = -1
var _prepared: Dictionary[String, Variant] = {}
var _runs: Array[Dictionary] = []
var _frozen_request_ids: Dictionary[String, bool] = {}
var _next_run_number: int = 1
var _selected_run_number: int = 0
var _selected_case_by_run: Dictionary[int, String] = {}
var _total_retained_bytes: int = 0
var _evicted_run_count: int = 0
var _rerun_mismatch: Dictionary[String, Variant] = {}


func _init(
		p_max_retained_runs: int = DEFAULT_MAX_RETAINED_RUNS,
		p_max_retained_bytes: int = DEFAULT_MAX_RETAINED_BYTES,
		p_max_case_output_bytes: int = DEFAULT_MAX_CASE_OUTPUT_BYTES,
		p_max_run_output_bytes: int = DEFAULT_MAX_RUN_OUTPUT_BYTES,
		p_max_stderr_bytes: int = DEFAULT_MAX_STDERR_BYTES
) -> void:
	configure_limits(
			p_max_retained_runs,
			p_max_retained_bytes,
			p_max_case_output_bytes,
			p_max_run_output_bytes,
			p_max_stderr_bytes
	)


## Configures retention and log-bounding limits and immediately enforces eviction if needed.
func configure_limits(
		p_max_retained_runs: int,
		p_max_retained_bytes: int,
		p_max_case_output_bytes: int = DEFAULT_MAX_CASE_OUTPUT_BYTES,
		p_max_run_output_bytes: int = DEFAULT_MAX_RUN_OUTPUT_BYTES,
		p_max_stderr_bytes: int = DEFAULT_MAX_STDERR_BYTES
) -> void:
	_finish_pending(true)
	_max_retained_runs = maxi(1, p_max_retained_runs)
	_max_retained_bytes = maxi(256, p_max_retained_bytes)
	_max_case_output_bytes = maxi(64, p_max_case_output_bytes)
	_max_run_output_bytes = maxi(64, p_max_run_output_bytes)
	_max_stderr_bytes = maxi(64, p_max_stderr_bytes)
	_enforce_retention_bounds()


## Clears all retained session runs, counters, selection, and mismatch state (e.g. project switch).
func clear() -> void:
	_finish_pending(false)
	_runs.clear()
	_frozen_request_ids.clear()
	_next_run_number = 1
	_selected_run_number = 0
	_selected_case_by_run.clear()
	_total_retained_bytes = 0
	_evicted_run_count = 0
	_rerun_mismatch.clear()


## Returns whether `p_request_id` has already been frozen into immutable history.
func has_frozen_request(p_request_id: String) -> bool:
	return not p_request_id.is_empty() and _frozen_request_ids.has(p_request_id)


## Publish in completion order on the editor thread. Superseded sessions discard pending work.
func poll() -> bool:
	if _task == -1 or not WorkerThreadPool.is_task_completed(_task):
		return false
	_finish_pending(true)
	return true


func _finish_pending(p_publish: bool) -> void:
	if _task == -1:
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	if p_publish:
		_publish(_prepared)
	_prepared = {}


## Freeze exactly once. Large editor runs return an empty result until poll publishes them.
func freeze_run(
		p_request_id: String,
		p_scope_metadata: Dictionary[String, Variant],
		p_bridge_snapshot: Dictionary[String, Variant],
		p_result_store: TestResultStore,
		p_background: bool = false
) -> Dictionary[String, Variant]:
	if p_request_id.is_empty():
		return {}
	if _frozen_request_ids.has(p_request_id):
		return _find_run_by_request_id(p_request_id)
	var bridge_state: int = int(p_bridge_snapshot.get("state", JsonlStreamParser.BridgeState.IDLE))
	if (
			bridge_state == JsonlStreamParser.BridgeState.IDLE
			or bridge_state == JsonlStreamParser.BridgeState.RUNNING
	):
		return {}

	_finish_pending(true)
	var run_number: int = _next_run_number
	_next_run_number += 1
	_frozen_request_ids[p_request_id] = true

	var source: HistoryInput = HistoryInput.new(p_result_store) if p_result_store != null else null
	if p_background and source != null and source.scope.size() >= 256:
		# Events have already been reconciled. Only the terminal envelope belongs in history.
		source.detach()
		var terminal: Dictionary[String, Variant] = p_bridge_snapshot.duplicate()
		terminal.erase("events")
		_task = WorkerThreadPool.add_task(
				_prepare.bind(
						run_number,
						p_request_id,
						p_scope_metadata.duplicate(true),
						terminal.duplicate(true),
						source
				),
				false,
				"gdtest history"
		)
		return {}
	var snapshot: Dictionary[String, Variant] = _build_immutable_snapshot(
			run_number,
			p_request_id,
			p_scope_metadata,
			p_bridge_snapshot,
			source
	)
	_publish(snapshot)
	return snapshot.duplicate(true)


func _prepare(
		p_number: int,
		p_id: String,
		p_scope: Dictionary[String, Variant],
		p_terminal: Dictionary[String, Variant],
		p_source: HistoryInput
) -> void:
	_prepared = _build_immutable_snapshot(p_number, p_id, p_scope, p_terminal, p_source)


func _publish(snapshot: Dictionary[String, Variant]) -> void:
	for existing_variant: Variant in _runs:
		var existing: Dictionary[String, Variant] = existing_variant as Dictionary[String, Variant]
		existing["is_latest"] = false
	_runs.push_front(snapshot)
	_total_retained_bytes += int(snapshot.get("estimated_bytes", 0))
	_selected_run_number = snapshot["run_number"]
	_rerun_mismatch.clear()
	_enforce_retention_bounds()


## Returns deep copies of all retained runs ordered newest first.
func get_runs() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for run_variant: Variant in _runs:
		var run_entry: Dictionary[String, Variant] = Framing.to_string_dict(run_variant)
		result.append(run_entry.duplicate(true))
	return result


## Returns a deep copy of the run with `p_run_number`, or empty when absent/evicted.
func get_run_by_number(p_run_number: int) -> Dictionary[String, Variant]:
	for run_variant: Variant in _runs:
		var run_entry: Dictionary[String, Variant] = Framing.to_string_dict(run_variant)
		if int(run_entry.get("run_number", 0)) == p_run_number:
			return Framing.to_string_dict(run_entry.duplicate(true))
	return {}


## Returns a deep copy of the currently selected run in Summary, or empty when history is empty.
func get_selected_run() -> Dictionary[String, Variant]:
	if _runs.is_empty():
		return {}
	var selected: Dictionary[String, Variant] = get_run_by_number(_selected_run_number)
	if not selected.is_empty():
		return selected
	return Framing.to_string_dict(_runs[0].duplicate(true))


## Returns the currently selected `run_number`, or `0` when history is empty.
func get_selected_run_number() -> int:
	return _selected_run_number


## Selects a retained run by `p_run_number`; returns true when selection changed or matched.
func select_run(p_run_number: int) -> bool:
	for run_variant: Variant in _runs:
		var run_entry: Dictionary[String, Variant] = Framing.to_string_dict(run_variant)
		if int(run_entry.get("run_number", 0)) == p_run_number:
			if _selected_run_number != p_run_number:
				_selected_run_number = p_run_number
				if int(_rerun_mismatch.get("run_number", 0)) != p_run_number:
					_rerun_mismatch.clear()
			return true
	return false


## Sets or clears the selected case ID drilled into inside `p_run_number`'s result inspector.
func select_case_in_run(p_run_number: int, p_case_id: String) -> void:
	var trimmed: String = p_case_id.strip_edges()
	if trimmed.is_empty():
		_selected_case_by_run.erase(p_run_number)
	else:
		_selected_case_by_run[p_run_number] = trimmed


## Returns the currently selected case ID for `p_run_number`, or empty when none is expanded.
func get_selected_case_in_run(p_run_number: int) -> String:
	return str(_selected_case_by_run.get(p_run_number, ""))


## Returns the number of runs currently retained in this project session.
func get_run_count() -> int:
	return _runs.size()


## Returns the total estimated UTF-8 memory bytes retained across all frozen run snapshots.
func get_total_retained_bytes() -> int:
	return _total_retained_bytes


## Returns how many historical runs have been evicted due to retention bounds in this session.
func get_evicted_run_count() -> int:
	return _evicted_run_count


## Returns the configured maximum number of retained runs per project session.
func get_max_retained_runs() -> int:
	return _max_retained_runs


## Returns the configured maximum retained byte budget per project session.
func get_max_retained_bytes() -> int:
	return _max_retained_bytes


## Records a fail-closed historical rerun mismatch explanation for the Summary banner.
func set_rerun_mismatch(
		p_run_number: int,
		p_message: String,
		p_missing_targets: PackedStringArray = PackedStringArray()
) -> void:
	_rerun_mismatch = {
		"run_number": p_run_number,
		"message": p_message.strip_edges(),
		"missing_targets": p_missing_targets.duplicate(),
	}


## Clears any active historical rerun mismatch banner.
func clear_rerun_mismatch() -> void:
	_rerun_mismatch.clear()


## Returns a deep copy of the active historical rerun mismatch banner, or empty when none.
func get_rerun_mismatch() -> Dictionary[String, Variant]:
	return Framing.to_string_dict(_rerun_mismatch.duplicate(true))


func _find_run_by_request_id(p_request_id: String) -> Dictionary[String, Variant]:
	for run_variant: Variant in _runs:
		var run_entry: Dictionary[String, Variant] = Framing.to_string_dict(run_variant)
		if str(run_entry.get("request_id", "")) == p_request_id:
			return Framing.to_string_dict(run_entry.duplicate(true))
	return {}


func _enforce_retention_bounds() -> void:
	while _runs.size() > _max_retained_runs and _runs.size() > 1:
		_evict_oldest_run()
	while _total_retained_bytes > _max_retained_bytes and _runs.size() > 1:
		_evict_oldest_run()
	if _runs.is_empty():
		_selected_run_number = 0
		return
	if get_run_by_number(_selected_run_number).is_empty():
		_selected_run_number = int(_runs[0].get("run_number", 0))
		if int(_rerun_mismatch.get("run_number", 0)) != _selected_run_number:
			_rerun_mismatch.clear()


func _evict_oldest_run() -> void:
	var evicted: Dictionary[String, Variant] = Framing.to_string_dict(_runs.pop_back())
	var evicted_number: int = int(evicted.get("run_number", 0))
	var evicted_bytes: int = int(evicted.get("estimated_bytes", 0))
	_total_retained_bytes = maxi(0, _total_retained_bytes - evicted_bytes)
	_selected_case_by_run.erase(evicted_number)
	_evicted_run_count += 1


func _build_immutable_snapshot(
		p_run_number: int,
		p_request_id: String,
		p_scope_metadata: Dictionary[String, Variant],
		p_bridge_snapshot: Dictionary[String, Variant],
		p_result_store: HistoryInput
) -> Dictionary[String, Variant]:
	var summary_envelope: Dictionary[String, Variant] = Framing.to_string_dict(
			p_bridge_snapshot.get("summary")
	)
	var nested_summary: Dictionary[String, Variant] = Framing.to_string_dict(
			summary_envelope.get("summary")
	)
	var timings_ns: Dictionary[String, Variant] = Framing.to_string_dict(
			p_bridge_snapshot.get("timings_ns")
	)
	var scope: Dictionary[String, Variant] = _normalize_scope_metadata(
			p_scope_metadata,
			p_result_store
	)
	var bridge_state: int = int(p_bridge_snapshot.get("state", JsonlStreamParser.BridgeState.ERROR))
	var terminal_status: String = str(
			p_bridge_snapshot.get("terminal_status", summary_envelope.get("status", ""))
	)
	var terminal_message: String = str(
			p_bridge_snapshot.get("message", summary_envelope.get("message", ""))
	)
	var is_stale: bool = (
			bool(p_bridge_snapshot.get("stale", false))
			or bool(summary_envelope.get("stale", false))
			or bool(nested_summary.get("stale", false))
			or bridge_state == JsonlStreamParser.BridgeState.STALE
	)
	var is_empty: bool = (
			bool(p_bridge_snapshot.get("empty", false))
			or bool(summary_envelope.get("empty", false))
			or bridge_state == JsonlStreamParser.BridgeState.EMPTY
			or terminal_status == "empty"
	)

	var remaining_run_output: Array[int] = [_max_run_output_bytes]
	var case_assembly: Dictionary[String, Variant] = _collect_run_cases(
			p_request_id,
			scope,
			nested_summary,
			p_result_store,
			is_stale,
			is_empty,
			remaining_run_output
	)
	var frozen_cases: Array[Dictionary] = case_assembly["cases"] as Array[Dictionary]
	var not_executed_ids: PackedStringArray = case_assembly["not_executed"] as PackedStringArray
	var sum_case_duration_ns: int = int(case_assembly["sum_case_duration_ns"])
	var counts: Dictionary[String, int] = _compute_outcome_counts(
			frozen_cases,
			nested_summary,
			p_bridge_snapshot,
			scope,
			not_executed_ids,
			is_empty
	)
	var diagnostics: Dictionary[String, Variant] = _collect_isolated_diagnostics(
			summary_envelope,
			nested_summary,
			p_bridge_snapshot,
			p_result_store,
			not_executed_ids,
			remaining_run_output
	)
	var policy_failures: Array[Variant] = Framing.array_field(diagnostics, "policy_failures")
	var has_strict_policy_failure: bool = (
			bool(p_bridge_snapshot.get("strict_policy_failure", false))
			or not policy_failures.is_empty()
			or bridge_state == JsonlStreamParser.BridgeState.STRICT_FAILED
	)
	var status_info: Dictionary[String, Variant] = RunHistoryFormatter.classify_terminal_status(
			bridge_state,
			terminal_status,
			terminal_message,
			str(scope.get("scope_kind", TestResultStore.SCOPE_ALL)),
			is_empty,
			is_stale,
			has_strict_policy_failure,
			counts["failed"],
			counts["errored"],
			counts["not_executed"]
	)
	var elapsed_info: Dictionary[String, Variant] = RunHistoryFormatter.extract_elapsed_timing(
			timings_ns,
			p_bridge_snapshot,
			summary_envelope,
			nested_summary
	)
	var phase_info: Dictionary[String, Variant] = RunHistoryFormatter.build_phase_rows(timings_ns)
	var generation: int = int(
			p_bridge_snapshot.get("generation", summary_envelope.get("generation", 0))
	)
	var snapshot: Dictionary[String, Variant] = {
		"run_number": p_run_number,
		"request_id": p_request_id,
		"run_id": str(p_bridge_snapshot.get("run_id", summary_envelope.get("run_id", ""))),
		"generation": generation,
		"timestamp_msec": Time.get_ticks_msec(),
		"is_latest": true,
		"bridge_state": bridge_state,
		"exit_code": int(p_bridge_snapshot.get("exit_code", -1)),
		"status_key": str(status_info["key"]),
		"status_label": str(status_info["label"]),
		"status_tone": str(status_info["tone"]),
		"message": terminal_message,
		"stale": is_stale,
		"empty": is_empty,
		"strict_policy_failure": has_strict_policy_failure,
		"scope_kind": str(scope["scope_kind"]),
		"scope_label": str(scope["scope_label"]),
		"target_file": str(scope["target_file"]),
		"directory_path": str(scope["directory_path"]),
		"suite_id": str(scope["suite_id"]),
		"profile_name": str(scope["profile_name"]),
		"selector_arguments": (scope["selectors"] as PackedStringArray).duplicate(),
		"extra_arguments": (scope["extra_arguments"] as PackedStringArray).duplicate(),
		"selected_case_ids": (scope["selected_case_ids"] as PackedStringArray).duplicate(),
		"selected": counts["selected"],
		"executed": counts["executed"],
		"not_executed": counts["not_executed"],
		"passed": counts["passed"],
		"failed": counts["failed"],
		"skipped": counts["skipped"],
		"todo": counts["todo"],
		"void": counts["void"],
		"errored": counts["errored"],
		"canceled": counts["canceled"],
		"stale_cases": counts["stale"],
		"has_elapsed": bool(elapsed_info["has_elapsed"]),
		"elapsed_ns": int(elapsed_info["elapsed_ns"]),
		"elapsed_source": str(elapsed_info["source"]),
		"sum_case_duration_ns": sum_case_duration_ns,
		"phases_available": bool(phase_info["available"]),
		"phases": phase_info["rows"],
		"has_overlapping_phases": bool(phase_info["has_overlapping_phases"]),
		"raw_timings_ns": Framing.clone_dict(timings_ns),
		"diagnostics": diagnostics,
		"cases": frozen_cases,
		"output_truncated": (
				bool(case_assembly["output_truncated"])
				or bool(diagnostics.get("output_truncated", false))
		),
		"estimated_bytes": 0,
	}
	snapshot["estimated_bytes"] = RunHistoryFormatter.estimate_snapshot_bytes(snapshot)
	return snapshot


func _normalize_scope_metadata(
		p_scope_metadata: Dictionary[String, Variant],
		p_result_store: HistoryInput
) -> Dictionary[String, Variant]:
	var store_metrics: Dictionary[String, Variant] = {}
	if p_result_store != null:
		store_metrics = p_result_store.metrics
	var scope_kind: String = str(
			p_scope_metadata.get(
					"scope_kind",
					store_metrics.get("scope_kind", TestResultStore.SCOPE_ALL)
			)
	)
	var scope_label: String = str(
			p_scope_metadata.get("scope_label", store_metrics.get("scope_label", "All tests"))
	).strip_edges()
	if scope_label.is_empty():
		scope_label = "All tests"
	var selected_ids: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_scope_metadata, "selected_case_ids")
	)
	if selected_ids.is_empty() and p_result_store != null:
		selected_ids = p_result_store.scope
	return {
		"scope_kind": scope_kind,
		"scope_label": scope_label,
		"target_file": str(p_scope_metadata.get("target_file", "")).strip_edges(),
		"directory_path": str(p_scope_metadata.get("directory_path", "")).strip_edges(),
		"suite_id": str(p_scope_metadata.get("suite_id", "")).strip_edges(),
		"profile_name": str(p_scope_metadata.get("profile_name", "")).strip_edges(),
		"selectors": TestResultNormalizer.to_string_array(
				Framing.array_field(p_scope_metadata, "selectors")
		),
		"extra_arguments": TestResultNormalizer.to_string_array(
				Framing.array_field(p_scope_metadata, "extra_arguments")
		),
		"selected_case_ids": selected_ids,
	}


func _collect_run_cases(
		p_request_id: String,
		p_scope: Dictionary[String, Variant],
		p_nested_summary: Dictionary[String, Variant],
		p_result_store: HistoryInput,
		p_is_stale: bool,
		p_is_empty: bool,
		p_remaining_output: Array[int]
) -> Dictionary[String, Variant]:
	if p_is_empty:
		return {
			"cases": [] as Array[Dictionary],
			"not_executed": PackedStringArray(),
			"sum_case_duration_ns": 0,
			"output_truncated": false,
		}
	var cases_by_id: Dictionary[String, Dictionary] = {}
	var ordered_ids: Array[String] = []
	var inline_unexecuted_ids: PackedStringArray = PackedStringArray()
	var unexecuted_raw_by_id: Dictionary[String, Dictionary] = {}
	var output_truncated: bool = false
	var summary_cases: Array[Variant] = Framing.array_field(p_nested_summary, "cases")

	if not summary_cases.is_empty():
		for case_variant: Variant in summary_cases:
			if typeof(case_variant) != TYPE_DICTIONARY:
				continue
			var raw_case: Dictionary[String, Variant] = Framing.to_string_dict(case_variant)
			var case_id: String = str(raw_case.get("id", "")).strip_edges()
			if case_id.is_empty():
				continue
			var raw_status: String = str(raw_case.get("status", "")).strip_edges()
			if raw_status.is_empty():
				unexecuted_raw_by_id[case_id] = raw_case
				if not inline_unexecuted_ids.has(case_id):
					inline_unexecuted_ids.append(case_id)
				continue
			var store_case: Dictionary[String, Variant] = {}
			if p_result_store != null:
				store_case = p_result_store.get_case(case_id)
			var built: Dictionary[String, Variant] = _freeze_case_from_summary(
					raw_case,
					store_case,
					p_request_id,
					p_is_stale,
					p_remaining_output
			)
			if bool(built["output_truncated"]):
				output_truncated = true
			if not cases_by_id.has(case_id):
				ordered_ids.append(case_id)
			cases_by_id[case_id] = built["entry"] as Dictionary
	elif p_result_store != null:
		for case_id: String in p_result_store.ids:
			var store_case: Dictionary[String, Variant] = p_result_store.get_case(case_id)
			if str(store_case.get("last_run_request_id", "")) != p_request_id:
				continue
			var built: Dictionary[String, Variant] = _freeze_case_from_store(
					store_case,
					p_is_stale,
					p_remaining_output
			)
			if bool(built["output_truncated"]):
				output_truncated = true
			if not cases_by_id.has(case_id):
				ordered_ids.append(case_id)
			cases_by_id[case_id] = built["entry"] as Dictionary

	var not_executed_ids: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_nested_summary, "not_executed")
	)
	var has_authoritative_not_executed: bool = not not_executed_ids.is_empty()
	var not_executed_set: Dictionary[String, bool] = {}
	for missing_id: String in not_executed_ids:
		not_executed_set[missing_id] = true
	for inline_id: String in inline_unexecuted_ids:
		if not cases_by_id.has(inline_id) and not not_executed_set.has(inline_id):
			not_executed_ids.append(inline_id)
			not_executed_set[inline_id] = true
	if not has_authoritative_not_executed:
		var summary_selected: int = int(p_nested_summary.get("selected", 0))
		var summary_executed: int = int(p_nested_summary.get("executed", 0))
		var summary_complete: bool = (
				not p_nested_summary.is_empty()
				and summary_selected > 0
				and summary_executed >= summary_selected
		)
		if not summary_complete:
			for target_id: String in p_scope["selected_case_ids"] as PackedStringArray:
				if (
						not target_id.is_empty()
						and not cases_by_id.has(target_id)
						and not not_executed_set.has(target_id)
				):
					not_executed_ids.append(target_id)
					not_executed_set[target_id] = true

	for unexecuted_id: String in not_executed_ids:
		if cases_by_id.has(unexecuted_id):
			continue
		var raw_unexecuted: Dictionary[String, Variant] = Framing.to_string_dict(
				unexecuted_raw_by_id.get(unexecuted_id, {})
		)
		var store_case: Dictionary[String, Variant] = {}
		if p_result_store != null:
			store_case = p_result_store.get_case(unexecuted_id)
		var placeholder: Dictionary[String, Variant] = _build_not_executed_placeholder(
				unexecuted_id,
				raw_unexecuted,
				store_case
		)
		ordered_ids.append(unexecuted_id)
		cases_by_id[unexecuted_id] = placeholder

	var ordered_cases: Array[Dictionary] = []
	var sum_case_duration_ns: int = 0
	for case_id: String in ordered_ids:
		var frozen_case: Dictionary[String, Variant] = Framing.to_string_dict(cases_by_id[case_id])
		ordered_cases.append(frozen_case)
		var status: String = str(frozen_case.get("status", ""))
		var duration_ns: int = int(frozen_case.get("duration_ns", 0))
		if status != "not_executed" and duration_ns > 0:
			sum_case_duration_ns += duration_ns
	return {
		"cases": ordered_cases,
		"not_executed": not_executed_ids,
		"sum_case_duration_ns": sum_case_duration_ns,
		"output_truncated": output_truncated,
	}


func _build_not_executed_placeholder(
		p_case_id: String,
		p_raw_case: Dictionary[String, Variant],
		p_store_case: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var raw_name: String = str(p_raw_case.get("name", "")).strip_edges()
	var resolved_name: String = raw_name if not raw_name.is_empty() else str(
			p_store_case.get("name", p_case_id)
	)
	var raw_file: String = str(p_raw_case.get("file", "")).strip_edges()
	var resolved_file: String = TestResultNormalizer.normalize_relative_path(
			raw_file if not raw_file.is_empty() else str(p_store_case.get("file", ""))
	)
	var raw_line: int = int(p_raw_case.get("line", 0))
	var resolved_line: int = raw_line if raw_line > 0 else int(p_store_case.get("line", 0))
	var raw_column: int = int(p_raw_case.get("column", 0))
	var resolved_column: int = raw_column if raw_column > 0 else int(p_store_case.get("column", 0))
	var raw_suites: Array[Variant] = Framing.array_field(p_raw_case, "suites")
	var suites: Array[Variant] = raw_suites.duplicate(
			true
	) if not raw_suites.is_empty() else Framing.array_field(p_store_case, "suites").duplicate(true)
	var raw_message: String = str(p_raw_case.get("message", "")).strip_edges()
	return {
		"id": p_case_id,
		"name": resolved_name,
		"file": resolved_file,
		"line": resolved_line,
		"column": resolved_column,
		"suites": suites,
		"suite_display": RunHistoryFormatter.format_case_suite_display(
				{ "suites": suites, "file": resolved_file }
		),
		"tags": TestResultNormalizer.to_string_array(Framing.array_field(p_store_case, "tags")),
		"status": "not_executed",
		"is_prior": false,
		"is_only": bool(p_store_case.get("is_only", false)),
		"duration_ns": -1,
		"assertions": 0,
		"message": (
				raw_message if not raw_message.is_empty()
				else "Case was selected but did not finish executing in this run."
		),
		"messages": PackedStringArray(),
		"failures": [] as Array[Dictionary],
		"warnings": [] as Array[Dictionary],
		"output": [] as Array[Dictionary],
		"outcomes": [] as Array[Dictionary],
	}


func _freeze_case_from_summary(
		p_raw_case: Dictionary[String, Variant],
		p_store_case: Dictionary[String, Variant],
		p_request_id: String,
		p_is_stale: bool,
		p_remaining_output: Array[int]
) -> Dictionary[String, Variant]:
	var case_id: String = str(p_raw_case.get("id", ""))
	var matches_request: bool = str(p_store_case.get("last_run_request_id", "")) == p_request_id
	var status: String = str(p_raw_case.get("status", "error"))
	if p_is_stale and not status.is_empty():
		status = "stale"
	var failures: Array[Dictionary] = []
	var raw_failures: Array[Variant] = Framing.array_field(p_raw_case, "failures")
	if not raw_failures.is_empty():
		for item: Variant in raw_failures:
			if typeof(item) == TYPE_DICTIONARY:
				failures.append(
						TestResultNormalizer.normalize_failure(Framing.to_string_dict(item))
				)
	elif matches_request:
		for item: Variant in Framing.array_field(p_store_case, "failures"):
			if typeof(item) == TYPE_DICTIONARY:
				failures.append(Framing.to_string_dict(item).duplicate(true))

	var warnings: Array[Dictionary] = []
	var raw_warnings: Array[Variant] = Framing.array_field(p_raw_case, "warnings")
	if not raw_warnings.is_empty():
		for item: Variant in raw_warnings:
			if typeof(item) == TYPE_DICTIONARY:
				var warning_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(item)
				warnings.append(
						{
							"assertion": str(warning_dictionary.get("assertion", "warning")),
							"message": str(warning_dictionary.get("message", "")),
							"location": Framing.to_string_dict(warning_dictionary.get("location")),
						}
				)
	elif matches_request:
		for item: Variant in Framing.array_field(p_store_case, "warnings"):
			if typeof(item) == TYPE_DICTIONARY:
				warnings.append(Framing.to_string_dict(item).duplicate(true))

	var raw_output: Array[Variant] = []
	var summary_output: Array[Variant] = Framing.array_field(p_raw_case, "output")
	if not summary_output.is_empty():
		for item: Variant in summary_output:
			if typeof(item) == TYPE_DICTIONARY:
				raw_output.append(
						TestResultNormalizer.normalize_output(Framing.to_string_dict(item))
				)
	elif matches_request:
		raw_output = Framing.array_field(p_store_case, "output")

	var case_budget: int = mini(_max_case_output_bytes, maxi(0, p_remaining_output[0]))
	var bounded_output: Dictionary[String, Variant] = RunHistoryFormatter.bound_output_entries(
			raw_output,
			case_budget
	)
	p_remaining_output[0] = maxi(0, p_remaining_output[0] - int(bounded_output["bytes"]))

	var suites: Array[Variant] = Framing.array_field(p_store_case, "suites").duplicate(true)
	var file_path: String = TestResultNormalizer.normalize_relative_path(
			str(p_raw_case.get("file", p_store_case.get("file", "")))
	)
	var entry: Dictionary[String, Variant] = {
		"id": case_id,
		"name": str(p_raw_case.get("name", p_store_case.get("name", case_id))),
		"file": file_path,
		"line": int(p_raw_case.get("line", p_store_case.get("line", 0))),
		"column": int(p_store_case.get("column", 0)),
		"suites": suites,
		"suite_display": RunHistoryFormatter.format_case_suite_display(
				{ "suites": suites, "file": file_path }
		),
		"tags": TestResultNormalizer.to_string_array(Framing.array_field(p_store_case, "tags")),
		"status": status,
		"is_prior": false,
		"is_only": bool(p_store_case.get("is_only", false)),
		"duration_ns": int(p_raw_case.get("duration_ns", 0)),
		"assertions": int(p_raw_case.get("assertions", 0)),
		"message": str(p_raw_case.get("message", "")),
		"messages": TestResultNormalizer.to_string_array(
				Framing.array_field(p_raw_case, "messages")
		),
		"failures": failures,
		"warnings": warnings,
		"output": bounded_output["entries"],
		"outcomes": Framing.array_field(p_raw_case, "outcomes").duplicate(true),
	}
	return { "entry": entry, "output_truncated": bool(bounded_output["truncated"]) }


func _freeze_case_from_store(
		p_store_case: Dictionary[String, Variant],
		p_is_stale: bool,
		p_remaining_output: Array[int]
) -> Dictionary[String, Variant]:
	var entry: Dictionary[String, Variant] = Framing.to_string_dict(p_store_case.duplicate(true))
	if p_is_stale:
		entry["status"] = "stale"
	entry["is_prior"] = false
	entry["suite_display"] = RunHistoryFormatter.format_case_suite_display(entry)
	var case_budget: int = mini(_max_case_output_bytes, maxi(0, p_remaining_output[0]))
	var bounded_output: Dictionary[String, Variant] = RunHistoryFormatter.bound_output_entries(
			Framing.array_field(entry, "output"),
			case_budget
	)
	p_remaining_output[0] = maxi(0, p_remaining_output[0] - int(bounded_output["bytes"]))
	entry["output"] = bounded_output["entries"]
	return { "entry": entry, "output_truncated": bool(bounded_output["truncated"]) }


func _compute_outcome_counts(
		p_frozen_cases: Array[Dictionary],
		p_nested_summary: Dictionary[String, Variant],
		p_bridge_snapshot: Dictionary[String, Variant],
		p_scope: Dictionary[String, Variant],
		p_not_executed_ids: PackedStringArray,
		p_is_empty: bool
) -> Dictionary[String, int]:
	if p_is_empty:
		return {
			"selected": 0,
			"executed": 0,
			"not_executed": 0,
			"passed": 0,
			"failed": 0,
			"skipped": 0,
			"todo": 0,
			"void": 0,
			"errored": 0,
			"canceled": 0,
			"stale": 0,
		}
	var passed: int = 0
	var failed: int = 0
	var skipped: int = 0
	var todo: int = 0
	var void_count: int = 0
	var errored: int = 0
	var canceled: int = 0
	var stale_cases: int = 0
	var executed_from_cases: int = 0
	for case_variant: Variant in p_frozen_cases:
		var case_entry: Dictionary[String, Variant] = Framing.to_string_dict(case_variant)
		var status: String = str(case_entry.get("status", ""))
		if status == "not_executed" or status.is_empty():
			continue
		executed_from_cases += 1
		match status:
			"pass":
				passed += 1
			"fail":
				failed += 1
			"skip":
				skipped += 1
			"todo":
				todo += 1
			"void":
				void_count += 1
			"error":
				errored += 1
			"canceled":
				canceled += 1
			"stale":
				stale_cases += 1

	var has_nested: bool = not p_nested_summary.is_empty()
	if has_nested:
		errored = maxi(errored, int(p_nested_summary.get("errored", 0)))
		failed = maxi(failed, int(p_nested_summary.get("failed", 0)))
		canceled = maxi(canceled, int(p_nested_summary.get("canceled", 0)))
		if executed_from_cases == 0:
			passed = int(p_nested_summary.get("passed", passed))
			skipped = int(p_nested_summary.get("skipped", skipped))
			todo = int(p_nested_summary.get("todo", todo))
			void_count = int(p_nested_summary.get("void", void_count))

	var executed: int = int(
			p_nested_summary.get("executed", executed_from_cases)
	) if has_nested else executed_from_cases
	var selected: int = 0
	if has_nested and p_nested_summary.has("selected"):
		selected = int(p_nested_summary.get("selected", 0))
	if selected == 0:
		selected = int(p_bridge_snapshot.get("selected_count", 0))
	if selected == 0:
		selected = (p_scope["selected_case_ids"] as PackedStringArray).size()
	if selected == 0:
		selected = executed + p_not_executed_ids.size()
	var not_executed: int = maxi(p_not_executed_ids.size(), maxi(0, selected - executed))
	return {
		"selected": selected,
		"executed": executed,
		"not_executed": not_executed,
		"passed": passed,
		"failed": failed,
		"skipped": skipped,
		"todo": todo,
		"void": void_count,
		"errored": errored,
		"canceled": canceled,
		"stale": stale_cases,
	}


func _collect_isolated_diagnostics(
		p_summary_envelope: Dictionary[String, Variant],
		p_nested_summary: Dictionary[String, Variant],
		p_bridge_snapshot: Dictionary[String, Variant],
		p_result_store: HistoryInput,
		p_not_executed_ids: PackedStringArray,
		p_remaining_output: Array[int]
) -> Dictionary[String, Variant]:
	var store_diagnostics: Dictionary[String, Variant] = {}
	if p_result_store != null:
		store_diagnostics = p_result_store.diagnostics
	var policy_failures: Array[Dictionary] = []
	var violations_source: Array[Variant] = Framing.array_field(
			p_summary_envelope,
			"strict_violations"
	)
	if violations_source.is_empty():
		violations_source = Framing.array_field(p_nested_summary, "policy_failures")
	if violations_source.is_empty():
		violations_source = Framing.array_field(store_diagnostics, "policy_failures")
	for item: Variant in violations_source:
		if typeof(item) == TYPE_DICTIONARY:
			var violation: Dictionary[String, Variant] = Framing.to_string_dict(item)
			policy_failures.append(
					{
						"status": str(violation.get("status", "")),
						"count": int(violation.get("count", 0)),
					}
			)

	var run_output_source: Array[Variant] = Framing.array_field(store_diagnostics, "run_output")
	if run_output_source.is_empty():
		var summary_run_output: Array[Variant] = Framing.array_field(p_nested_summary, "output")
		for output_variant: Variant in summary_run_output:
			if typeof(output_variant) == TYPE_DICTIONARY:
				run_output_source.append(
						TestResultNormalizer.normalize_output(
								Framing.to_string_dict(output_variant)
						)
				)
	var bounded_run_output: Dictionary[String, Variant] = RunHistoryFormatter.bound_output_entries(
			run_output_source,
			maxi(0, p_remaining_output[0])
	)
	p_remaining_output[0] = maxi(0, p_remaining_output[0] - int(bounded_run_output["bytes"]))

	var raw_stderr: String = str(p_bridge_snapshot.get("stderr_tail", "")).strip_edges()
	var bounded_stderr: Dictionary[String, Variant] = RunHistoryFormatter.truncate_utf8_bytes(
			raw_stderr,
			_max_stderr_bytes
	)
	return {
		"policy_failures": policy_failures,
		"discovery_errors": Framing.array_field(
				store_diagnostics,
				"discovery_errors"
		).duplicate(true),
		"hook_errors": Framing.array_field(store_diagnostics, "hook_errors").duplicate(true),
		"worker_errors": Framing.array_field(store_diagnostics, "worker_errors").duplicate(true),
		"run_warnings": Framing.array_field(store_diagnostics, "run_warnings").duplicate(true),
		"run_output": bounded_run_output["entries"],
		"stderr_tail": str(bounded_stderr["text"]),
		"stderr_truncated": (
				bool(bounded_stderr["truncated"])
				or bool(p_bridge_snapshot.get("stderr_truncated", false))
		),
		"not_executed": p_not_executed_ids.duplicate(),
		"focus_policy_error": str(store_diagnostics.get("focus_policy_error", "")),
		"output_truncated": bool(bounded_run_output["truncated"]),
	}
