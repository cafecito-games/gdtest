## Structured test catalog, scoped prior-result reconciliation, and run diagnostics store.
@tool
extends RefCounted

## A case changed, or all rows need reconciliation when the ID is empty.
signal rows_changed(case_id: String, catalog_replaced: bool)

## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Pure normalization and diagnostic classification helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")

## Scope identifier for full-project runs (`Run all`).
const SCOPE_ALL: String = "all"
## Scope identifier for single-file runs (`Run file`).
const SCOPE_FILE: String = "file"
## Scope identifier for failing-case reruns (`Rerun failed`).
const SCOPE_FAILED: String = "failed"
## Scope identifier for single-case runs (`Run test`).
const SCOPE_CASE: String = "case"
## Scope identifier for filtered Explorer runs (`Run M matching` / `Run shown`).
const SCOPE_FILTERED: String = "filtered"
## Scope identifier for directory-scoped runs (`Run entire directory`).
const SCOPE_DIRECTORY: String = "directory"
## Scope identifier for suite-scoped runs (`Run entire suite`).
const SCOPE_SUITE: String = "suite"

var _files_order: Array[String] = []
var _files_by_path: Dictionary[String, Dictionary] = {}
var _cases_by_id: Dictionary[String, Dictionary] = {}

# Bulk transitions rebuild these indexes. Stream events adjust only their own case.
var _catalog_counts: Dictionary[String, int] = {}
var _scope_counts: Dictionary[String, int] = {}
var _failed_ids: PackedStringArray = PackedStringArray()
var _failures_dirty: bool = false

var _active_request_id: String = ""
var _unfinished_reconciled_request_id: String = ""
var _scope_kind: String = SCOPE_ALL
var _scope_label: String = "All tests"
var _scope_file: String = ""
var _scope_case_ids: Dictionary[String, bool] = {}
var _pre_run_backups: Dictionary[String, Dictionary] = {}
var _terminal_cases_in_run: Dictionary[String, bool] = {}

var _run_active: bool = false
var _run_state: int = JsonlStreamParser.BridgeState.IDLE
var _run_duration_ns: int = 0
var _discovery_generation: int = 0
var _discovery_content_fingerprint: String = ""
var _last_run_generation: int = 0
var _selected_in_run: int = 0
var _executed_in_run: int = 0
var _not_executed_ids: PackedStringArray = PackedStringArray()
var _stale_run: bool = false

var _only_mode: String = "auto"
var _focused_case_count: int = 0
var _focus_policy_error: String = ""

var _policy_failures: Array[Dictionary] = []
var _discovery_errors: Array[Dictionary] = []
var _hook_errors: Array[Dictionary] = []
var _worker_errors: Array[Dictionary] = []
var _run_warnings: Array[Dictionary] = []
var _run_output: Array[Dictionary] = []


## Clears all discovered files, case results, and run diagnostics (e.g. on project switch).
func clear() -> void:
	_files_order.clear()
	_files_by_path.clear()
	_cases_by_id.clear()
	_reset_run_header("", SCOPE_ALL, "All tests", "", false)
	_run_state = JsonlStreamParser.BridgeState.IDLE
	_scope_case_ids.clear()
	_discovery_generation = 0
	_discovery_content_fingerprint = ""
	_last_run_generation = 0
	_only_mode = "auto"
	_focused_case_count = 0
	_refresh_all_rows(true)


## Updates the effective focus policy (`auto`, `ignore`, `require`, or `forbid`).
func set_only_mode(p_only_mode: String) -> void:
	var normalized: String = p_only_mode.strip_edges().to_lower()
	if (
			normalized == "auto"
			or normalized == "ignore"
			or normalized == "require"
			or normalized == "forbid"
	):
		_only_mode = normalized


## Returns the effective focus policy mode (`auto`, `ignore`, `require`, or `forbid`).
func get_only_mode() -> String:
	return _only_mode


## Returns the number of discovered test cases currently marked focused (`is_only`).
func get_focused_case_count() -> int:
	return _focused_case_count


## Returns whether focus currently constrains or rejects `Run all`.
func is_focus_constraining_run_all() -> bool:
	if not _focus_policy_error.is_empty():
		return true
	if _only_mode == "require":
		return true
	return _focused_case_count > 0 and _only_mode != "ignore"


## Returns a concise label for the toolbar focus policy badge, or empty when inactive.
func format_focus_policy_badge() -> String:
	if _only_mode == "forbid" and _focused_case_count > 0:
		return "Focus forbidden (%d)" % _focused_case_count
	if _only_mode == "require":
		return "Focus required (%d)" % _focused_case_count
	if _focused_case_count > 0 and _only_mode != "ignore":
		return "Focus active (%d)" % _focused_case_count
	if not _focus_policy_error.is_empty():
		return "Focus policy"
	return ""


## Applies a parsed `gdtest list --json` document to the catalog while preserving prior outcomes.
func apply_discovery_document(p_document: Dictionary[String, Variant]) -> bool:
	if _run_active:
		return false
	var document_status: String = str(p_document.get("status", ""))
	var generation: int = int(p_document.get("generation", 0))
	if generation > 0 and (generation < _last_run_generation or generation < _discovery_generation):
		return false
	if generation > 0:
		_discovery_generation = generation
	var fingerprint: String = str(p_document.get("content_fingerprint", "")).strip_edges()
	if not fingerprint.is_empty():
		_discovery_content_fingerprint = fingerprint
	if document_status != "ok":
		_discovery_errors.clear()
		for raw_diagnostic: Variant in Framing.array_field(p_document, "diagnostics"):
			if typeof(raw_diagnostic) == TYPE_DICTIONARY:
				_discovery_errors.append(
						TestResultNormalizer.normalize_diagnostic(
								Framing.to_string_dict(raw_diagnostic),
								"discovery.error"
						)
				)
		if _discovery_errors.is_empty():
			_discovery_errors.append(
					{
						"code": "discovery.error",
						"message": "Test discovery failed",
						"location": {},
					}
			)
		return true

	_discovery_errors.clear()
	var previous_cases: Dictionary[String, Dictionary] = _cases_by_id.duplicate(true)
	var next_files_order: Array[String] = []
	var next_files_by_path: Dictionary[String, Dictionary] = {}
	var next_cases_by_id: Dictionary[String, Dictionary] = {}
	var generation_changed: bool = (
			_last_run_generation > 0
			and generation > 0
			and generation > _last_run_generation
	)

	for file_variant: Variant in Framing.array_field(p_document, "files"):
		if typeof(file_variant) != TYPE_DICTIONARY:
			continue
		var file_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(file_variant)
		var file_path: String = TestResultNormalizer.normalize_relative_path(
				str(file_dictionary.get("path", ""))
		)
		if file_path.is_empty():
			continue
		var suite_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(
				file_dictionary.get("suite")
		)
		var file_case_ids: Array[String] = []
		for case_variant: Variant in Framing.array_field(file_dictionary, "cases"):
			if typeof(case_variant) != TYPE_DICTIONARY:
				continue
			var case_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(case_variant)
			var case_id: String = str(case_dictionary.get("id", ""))
			if case_id.is_empty():
				continue
			next_cases_by_id[case_id] = _build_discovered_case_entry(
					case_dictionary,
					file_path,
					previous_cases,
					generation_changed
			)
			file_case_ids.append(case_id)
		next_files_order.append(file_path)
		var file_record: Dictionary[String, Variant] = {
			"path": file_path,
			"display_name": file_path.get_file(),
			"suite_name": str(suite_dictionary.get("name", file_path.get_file())),
			"tags": TestResultNormalizer.to_string_array(
					Framing.array_field(suite_dictionary, "tags")
			),
			"case_ids": file_case_ids,
		}
		next_files_by_path[file_path] = file_record

	_files_order = next_files_order
	_files_by_path = next_files_by_path
	_cases_by_id = next_cases_by_id
	_recompute_focus_count()
	_refresh_all_rows(true)
	return true


## Begins a new tracked run with explicit scope, backing up prior outcomes for safe rollback.
func begin_run(
		p_request_id: String,
		p_scope_kind: String,
		p_scope_label: String,
		p_target_file: String = "",
		p_target_case_ids: PackedStringArray = PackedStringArray()
) -> void:
	_reset_run_header(p_request_id, p_scope_kind, p_scope_label, p_target_file, true)
	_scope_case_ids = _resolve_initial_scope_targets(p_scope_kind, _scope_file, p_target_case_ids)
	_selected_in_run = _scope_case_ids.size()
	for case_id: String in _cases_by_id.keys():
		var entry: Dictionary[String, Variant] = _cases_by_id[case_id]
		if _scope_case_ids.has(case_id):
			if TestResultNormalizer.is_terminal_status(str(entry.get("status", "unrun"))):
				_pre_run_backups[case_id] = entry.duplicate(true)
			TestResultNormalizer.reset_case_for_pending(entry)
		elif TestResultNormalizer.is_terminal_status(str(entry.get("status", "unrun"))):
			entry["is_prior"] = true

	_refresh_all_rows(false)


## Begins a new watch cycle while preserving non-rerun cases as prior outcomes.
func begin_watch_cycle(
		p_request_id: String,
		p_scope_label: String,
		p_empty_cycle: bool = false
) -> void:
	_reset_run_header(
			p_request_id,
			SCOPE_FILTERED,
			p_scope_label if not p_scope_label.is_empty() else "Watch",
			"",
			not p_empty_cycle
	)
	if p_empty_cycle:
		_run_state = JsonlStreamParser.BridgeState.EMPTY
	_scope_case_ids.clear()
	TestResultNormalizer.mark_terminal_cases_prior(_cases_by_id)
	_refresh_all_rows(false)


func _reset_run_header(
		p_request_id: String,
		p_scope_kind: String,
		p_scope_label: String,
		p_target_file: String,
		p_active: bool
) -> void:
	_active_request_id = p_request_id
	_unfinished_reconciled_request_id = ""
	_scope_kind = p_scope_kind
	_scope_label = p_scope_label if not p_scope_label.is_empty() else "All tests"
	_scope_file = TestResultNormalizer.normalize_relative_path(p_target_file)
	_run_active = p_active
	_run_state = JsonlStreamParser.BridgeState.RUNNING
	_run_duration_ns = 0
	_selected_in_run = 0
	_executed_in_run = 0
	_not_executed_ids = PackedStringArray()
	_stale_run = false
	_focus_policy_error = ""
	_terminal_cases_in_run.clear()
	_pre_run_backups.clear()
	_clear_run_diagnostics()


## Applies a live streamed JSONL record if and only if it matches the active request ID.
func apply_stream_event(p_request_id: String, p_record: Dictionary[String, Variant]) -> bool:
	if p_request_id.is_empty() or p_request_id != _active_request_id:
		return false
	var record_type: String = str(p_record.get("type", ""))
	var case_id: String = str(p_record.get("test_id", ""))
	var changes_status: bool = record_type == "case_started" or record_type == "case_finished"
	if changes_status:
		_count_case(case_id, -1)
	var handled: bool = false
	match record_type:
		"stale_retry":
			_handle_stale_retry()
			handled = true
		"timings":
			var timings: Dictionary[String, Variant] = Framing.to_string_dict(
					p_record.get("timings_ns")
			)
			var client_total: int = int(timings.get("client_total", 0))
			if client_total > 0:
				_run_duration_ns = client_total
			handled = true
		"case_started":
			handled = _handle_case_started(p_record)
		"assertion_failed":
			handled = _handle_assertion_failed(p_record)
		"case_warning":
			handled = _handle_case_warning(p_record)
		"output":
			handled = _handle_output_event(p_record)
		"case_finished":
			handled = _handle_case_finished(p_record)
		"worker_error":
			_classify_and_append_worker_error(p_record)
			handled = true
		"run_finished":
			var finished_duration: int = int(p_record.get("duration_ns", 0))
			if finished_duration > 0:
				_run_duration_ns = finished_duration
			handled = true
	if changes_status:
		_count_case(case_id, 1)
	if handled:
		if record_type == "stale_retry":
			_refresh_all_rows(false)
		elif not case_id.is_empty():
			rows_changed.emit(case_id, false)
	return handled


## Reconciles a terminal or live snapshot from `CliBridge` / `JsonlStreamParser`.
func apply_run_snapshot(p_request_id: String, p_snapshot: Dictionary[String, Variant]) -> bool:
	if p_request_id.is_empty():
		return false
	if _active_request_id.is_empty():
		_active_request_id = p_request_id
	elif p_request_id != _active_request_id:
		return false

	var next_state: int = int(p_snapshot.get("state", JsonlStreamParser.BridgeState.IDLE))
	_run_state = next_state
	_run_active = next_state == JsonlStreamParser.BridgeState.RUNNING
	var snapshot_duration: int = int(p_snapshot.get("duration_ns", 0))
	if snapshot_duration > 0:
		_run_duration_ns = snapshot_duration
	var snapshot_selected: int = int(p_snapshot.get("selected_count", 0))
	if snapshot_selected > 0:
		_selected_in_run = snapshot_selected
	var snapshot_generation: int = int(p_snapshot.get("generation", 0))
	if snapshot_generation > 0:
		_last_run_generation = snapshot_generation

	if _run_active:
		return true

	_stale_run = (
			bool(p_snapshot.get("stale", false))
			or next_state == JsonlStreamParser.BridgeState.STALE
	)
	var summary_envelope: Dictionary[String, Variant] = Framing.to_string_dict(
			p_snapshot.get("summary")
	)
	var nested_summary: Dictionary[String, Variant] = Framing.to_string_dict(
			summary_envelope.get("summary")
	)
	if not nested_summary.is_empty():
		_reconcile_nested_summary(summary_envelope, nested_summary)
	_reconcile_stream_diagnostics(summary_envelope, p_snapshot)
	if _unfinished_reconciled_request_id != _active_request_id:
		_reconcile_unfinished_targets(next_state)
		_unfinished_reconciled_request_id = _active_request_id
	_recompute_focus_count()
	_refresh_all_rows(false)
	return true


## Returns the latest discovery generation recorded in the catalog.
func get_discovery_generation() -> int:
	return _discovery_generation


## Returns the latest discovery content fingerprint recorded in the catalog.
func get_discovery_content_fingerprint() -> String:
	return _discovery_content_fingerprint


## Returns ordered project-relative file paths currently in the catalog.
func get_file_paths() -> Array[String]:
	return _files_order.duplicate()


## Returns metadata for one file in the catalog, or an empty dictionary when absent.
func get_file_entry(p_file_path: String) -> Dictionary[String, Variant]:
	if not _files_by_path.has(p_file_path):
		return {}
	return Framing.to_string_dict(_files_by_path[p_file_path].duplicate(true))


## Takes an isolated snapshot of the catalog before handing it to a history worker.
func copy_cases() -> Dictionary[String, Dictionary]:
	return _cases_by_id.duplicate(true)


## Returns one case record by stable ID, or an empty dictionary when absent.
func get_case(p_case_id: String) -> Dictionary[String, Variant]:
	if not _cases_by_id.has(p_case_id):
		return {}
	return Framing.to_string_dict(_cases_by_id[p_case_id].duplicate(true))


## Returns whether `p_case_id` exists in the current catalog.
func has_case(p_case_id: String) -> bool:
	return _cases_by_id.has(p_case_id)


## Returns whether the catalog contains any cases for `p_file_path`.
func has_file(p_file_path: String) -> bool:
	return _files_by_path.has(TestResultNormalizer.normalize_relative_path(p_file_path))


## Returns the ordered stable case IDs targeted by the active or latest run scope.
func get_scope_case_ids() -> PackedStringArray:
	var result: PackedStringArray = PackedStringArray()
	for case_id: String in get_all_case_ids():
		if _scope_case_ids.has(case_id):
			result.append(case_id)
	for extra_id: String in _scope_case_ids.keys():
		if not _cases_by_id.has(extra_id):
			result.append(extra_id)
	return result


## Returns catalog size without constructing a list of stable IDs.
func get_case_count() -> int:
	return _cases_by_id.size()


## Copies only the live result fields into a presentation row, without duplicating evidence.
func update_row_outcome(p_row: Dictionary[String, Variant]) -> void:
	var entry: Dictionary[String, Variant] = _cases_by_id.get(
			p_row["id"],
			{} as Dictionary[String, Variant]
	)
	p_row["status"] = entry.get("status", "unrun")
	p_row["is_prior"] = entry.get("is_prior", false)
	p_row["duration_ns"] = entry.get("duration_ns", 0)


## Returns all case IDs in deterministic file and case order.
func get_all_case_ids() -> PackedStringArray:
	var result: PackedStringArray = PackedStringArray()
	for file_path: String in _files_order:
		var file_entry: Dictionary[String, Variant] = _files_by_path[file_path]
		for case_id_variant: Variant in Framing.array_field(file_entry, "case_ids"):
			result.append(str(case_id_variant))
	return result


func _refresh_all_rows(p_replaced: bool) -> void:
	_catalog_counts.clear()
	_scope_counts.clear()
	_failed_ids.clear()
	_failures_dirty = false
	for case_id: String in _cases_by_id:
		_count_case(case_id, 1)
	rows_changed.emit("", p_replaced)


func _count_case(p_id: String, p_delta: int) -> void:
	if not _cases_by_id.has(p_id):
		return
	var entry: Dictionary[String, Variant] = _cases_by_id[p_id]
	var status: String = str(entry.get("status", "unrun"))
	if status == "unrun":
		return
	_catalog_counts[status] = int(_catalog_counts.get(status, 0)) + p_delta
	if _scope_case_ids.has(p_id) and not bool(entry.get("is_prior", false)):
		_scope_counts[status] = int(_scope_counts.get(status, 0)) + p_delta
	if status == "fail":
		_failures_dirty = true


## Returns validated failing IDs in catalog order, independent of worker finish order.
func get_failed_case_ids() -> PackedStringArray:
	if _failures_dirty:
		_failed_ids.clear()
		for case_id: String in get_all_case_ids():
			if str(_cases_by_id[case_id].get("status", "")) == "fail":
				if SourceLocationResolver.is_valid_stable_case_id(case_id):
					_failed_ids.append(case_id)
		_failures_dirty = false
	return _failed_ids.duplicate()


## Returns aggregate counts for the current scope (or catalog) plus incomplete/stale metadata.
func get_summary_metrics() -> Dictionary[String, Variant]:
	var use_scope_only: bool = (
			not _scope_case_ids.is_empty()
			and (_run_active or _run_state != JsonlStreamParser.BridgeState.IDLE)
	)
	var counts: Dictionary[String, int] = _scope_counts if use_scope_only else _catalog_counts
	var non_case_errors: int = (
			_discovery_errors.size()
			+ _hook_errors.size()
			+ _worker_errors.size()
	)
	var executed: int = _executed_in_run if _executed_in_run > 0 else _terminal_cases_in_run.size()
	var selected: int = _selected_in_run if _selected_in_run > 0 else _scope_case_ids.size()
	var incomplete_count: int = _not_executed_ids.size()
	if (
			incomplete_count == 0
			and not _run_active
			and (
					_run_state == JsonlStreamParser.BridgeState.CANCELED
					or _run_state == JsonlStreamParser.BridgeState.INCOMPLETE
			)
			and selected > executed
	):
		incomplete_count = selected - executed
	return {
		"scope_kind": _scope_kind,
		"scope_label": _scope_label,
		"selected": selected,
		"executed": executed,
		"passed": int(counts.get("pass", 0)),
		"failed": int(counts.get("fail", 0)),
		"total_failed_all": int(_catalog_counts.get("fail", 0)),
		"skipped": int(counts.get("skip", 0)),
		"todo": int(counts.get("todo", 0)),
		"void": int(counts.get("void", 0)),
		"errored": int(counts.get("error", 0)) + non_case_errors,
		"canceled": int(counts.get("canceled", 0)),
		"stale": int(counts.get("stale", 0)),
		"stale_run": _stale_run,
		"pending": int(counts.get("pending", 0)),
		"incomplete_count": incomplete_count,
		"duration_ns": _run_duration_ns,
		"has_strict_failures": not _policy_failures.is_empty(),
		"has_non_case_diagnostics": has_non_case_diagnostics(),
	}


## Returns all run-level non-case diagnostic collections for the failure inspector.
func get_non_case_diagnostics() -> Dictionary[String, Variant]:
	return {
		"policy_failures": _policy_failures.duplicate(true),
		"discovery_errors": _discovery_errors.duplicate(true),
		"hook_errors": _hook_errors.duplicate(true),
		"worker_errors": _worker_errors.duplicate(true),
		"run_warnings": _run_warnings.duplicate(true),
		"run_output": _run_output.duplicate(true),
		"not_executed": _not_executed_ids.duplicate(),
		"selected": _selected_in_run,
		"executed": _executed_in_run if _executed_in_run > 0 else _terminal_cases_in_run.size(),
		"focus_policy_error": _focus_policy_error,
	}


## Returns whether any run-level strict policy, discovery, hook, worker, or incomplete issue exists.
func has_non_case_diagnostics() -> bool:
	return (
			not _policy_failures.is_empty()
			or not _discovery_errors.is_empty()
			or not _hook_errors.is_empty()
			or not _worker_errors.is_empty()
			or not _not_executed_ids.is_empty()
			or _run_state == JsonlStreamParser.BridgeState.CANCELED
			or _run_state == JsonlStreamParser.BridgeState.INCOMPLETE
			or _run_state == JsonlStreamParser.BridgeState.STALE
	)


func _clear_run_diagnostics() -> void:
	_policy_failures.clear()
	_discovery_errors.clear()
	_hook_errors.clear()
	_worker_errors.clear()
	_run_warnings.clear()
	_run_output.clear()


func _build_discovered_case_entry(
		p_case_dictionary: Dictionary[String, Variant],
		p_file_path: String,
		p_previous_cases: Dictionary[String, Dictionary],
		p_mark_prior: bool
) -> Dictionary[String, Variant]:
	var case_id: String = str(p_case_dictionary.get("id", ""))
	var location: Dictionary[String, Variant] = Framing.to_string_dict(
			p_case_dictionary.get("location")
	)
	var suites: Array[Dictionary] = []
	var suite_is_only: bool = false
	for suite_variant: Variant in Framing.array_field(p_case_dictionary, "suites"):
		if typeof(suite_variant) == TYPE_DICTIONARY:
			var suite_entry: Dictionary[String, Variant] = Framing.to_string_dict(suite_variant)
			if bool(suite_entry.get("is_only", false)):
				suite_is_only = true
			suites.append(suite_entry)
	var entry: Dictionary[String, Variant] = TestResultNormalizer.make_blank_case(
			case_id,
			str(p_case_dictionary.get("name", case_id)),
			p_file_path,
			int(location.get("line", 0)),
			int(location.get("column", 0))
	)
	entry["location_file"] = TestResultNormalizer.normalize_relative_path(
			str(location.get("file", p_file_path))
	)
	entry["end_line"] = int(location.get("end_line", 0))
	var case_metadata: Dictionary[String, Variant] = Framing.to_string_dict(
			p_case_dictionary.get("metadata")
	)
	entry["declaration_span"] = Framing.to_string_dict(case_metadata.get("declaration_span"))
	entry["method_name"] = str(p_case_dictionary.get("method_name", ""))
	entry["parameter_name"] = str(p_case_dictionary.get("parameter_name", ""))
	entry["is_only"] = bool(p_case_dictionary.get("is_only", false)) or suite_is_only
	entry["suites"] = suites
	entry["tags"] = TestResultNormalizer.to_string_array(
			Framing.array_field(p_case_dictionary, "tags")
	)
	if p_previous_cases.has(case_id):
		var prior: Dictionary[String, Variant] = Framing.to_string_dict(p_previous_cases[case_id])
		var prior_status: String = str(prior.get("status", "unrun"))
		entry["status"] = prior_status
		entry["is_prior"] = (
				bool(prior.get("is_prior", false))
				or p_mark_prior and TestResultNormalizer.is_terminal_status(prior_status)
		)
		entry["last_run_request_id"] = str(prior.get("last_run_request_id", ""))
		entry["duration_ns"] = int(prior.get("duration_ns", 0))
		entry["assertions"] = int(prior.get("assertions", 0))
		entry["message"] = str(prior.get("message", ""))
		entry["messages"] = prior.get("messages", PackedStringArray())
		entry["failures"] = prior.get("failures", [] as Array[Dictionary])
		entry["warnings"] = prior.get("warnings", [] as Array[Dictionary])
		entry["output"] = prior.get("output", [] as Array[Dictionary])
		entry["outcomes"] = prior.get("outcomes", [] as Array[Dictionary])
	return entry


func _resolve_initial_scope_targets(
		p_scope_kind: String,
		p_target_file: String,
		p_target_case_ids: PackedStringArray
) -> Dictionary[String, bool]:
	var targeted: Dictionary[String, bool] = {}
	if not p_target_case_ids.is_empty() and p_scope_kind != SCOPE_ALL:
		for case_id: String in p_target_case_ids:
			if not case_id.is_empty():
				targeted[case_id] = true
		return targeted
	if p_scope_kind == SCOPE_FILE:
		if _files_by_path.has(p_target_file):
			for id_variant: Variant in Framing.array_field(
					_files_by_path[p_target_file],
					"case_ids"
			):
				targeted[str(id_variant)] = true
		return targeted
	var focus_filters_all: bool = _focused_case_count > 0 and _only_mode != "ignore"
	for case_id: String in _cases_by_id.keys():
		if focus_filters_all and not bool(_cases_by_id[case_id].get("is_only", false)):
			continue
		targeted[case_id] = true
	return targeted


func _handle_stale_retry() -> void:
	_terminal_cases_in_run.clear()
	_clear_run_diagnostics()
	for case_id: String in _scope_case_ids.keys():
		if _cases_by_id.has(case_id):
			TestResultNormalizer.reset_case_for_pending(_cases_by_id[case_id])


func _handle_case_started(p_record: Dictionary[String, Variant]) -> bool:
	var case_id: String = str(p_record.get("test_id", ""))
	if case_id.is_empty():
		return false
	var location: Dictionary[String, Variant] = Framing.to_string_dict(p_record.get("location"))
	var entry: Dictionary[String, Variant] = _ensure_case_exists(
			case_id,
			str(p_record.get("name", case_id)),
			str(location.get("file", "")),
			int(location.get("line", 0)),
			int(location.get("column", 0))
	)
	if not _scope_case_ids.has(case_id):
		if TestResultNormalizer.is_terminal_status(str(entry.get("status", "unrun"))):
			_pre_run_backups[case_id] = entry.duplicate(true)
		_scope_case_ids[case_id] = true
	TestResultNormalizer.reset_case_for_pending(entry)
	return true


func _handle_assertion_failed(p_record: Dictionary[String, Variant]) -> bool:
	var case_id: String = str(p_record.get("test_id", ""))
	var failure: Dictionary[String, Variant] = TestResultNormalizer.normalize_failure(p_record)
	if case_id.is_empty():
		TestResultNormalizer.append_unique_diagnostic(
				_hook_errors,
				{
					"code": str(failure.get("assertion", "assertion_failed")),
					"message": str(failure.get("message", "File-level assertion failed")),
					"location": failure.get("location", {}),
				}
		)
		return true
	var location: Dictionary[String, Variant] = Framing.to_string_dict(failure.get("location"))
	var entry: Dictionary[String, Variant] = _ensure_case_exists(
			case_id,
			str(p_record.get("name", case_id)),
			str(location.get("file", "")),
			int(location.get("line", 0)),
			int(location.get("column", 0))
	)
	var failures: Array[Dictionary] = entry["failures"] as Array[Dictionary]
	failures.append(failure)
	entry["failures"] = failures
	return true


func _handle_case_warning(p_record: Dictionary[String, Variant]) -> bool:
	var case_id: String = str(p_record.get("test_id", ""))
	var warning: Dictionary[String, Variant] = {
		"assertion": str(p_record.get("assertion", "warning")),
		"message": str(p_record.get("message", "")),
		"location": Framing.to_string_dict(p_record.get("location")),
	}
	if case_id.is_empty():
		_run_warnings.append(warning)
		return true
	var entry: Dictionary[String, Variant] = _ensure_case_exists(
			case_id,
			str(p_record.get("name", case_id)),
			"",
			0,
			0
	)
	var warnings: Array[Dictionary] = entry["warnings"] as Array[Dictionary]
	warnings.append(warning)
	entry["warnings"] = warnings
	return true


func _handle_output_event(p_record: Dictionary[String, Variant]) -> bool:
	var case_id: String = str(p_record.get("test_id", ""))
	var output_entry: Dictionary[String, Variant] = TestResultNormalizer.normalize_output(p_record)
	if case_id.is_empty():
		_run_output.append(output_entry)
		return true
	var entry: Dictionary[String, Variant] = _ensure_case_exists(
			case_id,
			str(p_record.get("name", case_id)),
			"",
			0,
			0
	)
	var outputs: Array[Dictionary] = entry["output"] as Array[Dictionary]
	outputs.append(output_entry)
	entry["output"] = outputs
	return true


func _handle_case_finished(p_record: Dictionary[String, Variant]) -> bool:
	var case_id: String = str(p_record.get("test_id", ""))
	if case_id.is_empty() or _terminal_cases_in_run.has(case_id):
		return false
	_terminal_cases_in_run[case_id] = true
	var location: Dictionary[String, Variant] = Framing.to_string_dict(p_record.get("location"))
	var entry: Dictionary[String, Variant] = _ensure_case_exists(
			case_id,
			str(p_record.get("name", case_id)),
			str(location.get("file", "")),
			int(location.get("line", 0)),
			int(location.get("column", 0))
	)
	_scope_case_ids[case_id] = true
	entry["status"] = str(p_record.get("status", "error"))
	entry["is_prior"] = false
	entry["last_run_request_id"] = _active_request_id
	entry["duration_ns"] = int(p_record.get("duration_ns", 0))
	entry["assertions"] = int(p_record.get("assertions", 0))
	entry["message"] = str(p_record.get("message", ""))
	entry["messages"] = TestResultNormalizer.to_string_array(
			Framing.array_field(p_record, "messages")
	)
	var outcomes: Array[Dictionary] = []
	for outcome_variant: Variant in Framing.array_field(p_record, "outcomes"):
		if typeof(outcome_variant) == TYPE_DICTIONARY:
			outcomes.append(Framing.to_string_dict(outcome_variant))
	entry["outcomes"] = outcomes
	return true


func _reconcile_nested_summary(
		p_envelope: Dictionary[String, Variant],
		p_nested: Dictionary[String, Variant]
) -> void:
	_selected_in_run = int(p_nested.get("selected", _selected_in_run))
	_executed_in_run = int(p_nested.get("executed", _executed_in_run))
	_not_executed_ids = TestResultNormalizer.to_string_array(
			Framing.array_field(p_nested, "not_executed")
	)
	_policy_failures.clear()
	var violations_source: Array[Variant] = Framing.array_field(p_envelope, "strict_violations")
	if violations_source.is_empty():
		violations_source = Framing.array_field(p_nested, "policy_failures")
	for violation_variant: Variant in violations_source:
		if typeof(violation_variant) == TYPE_DICTIONARY:
			var violation: Dictionary[String, Variant] = Framing.to_string_dict(violation_variant)
			_policy_failures.append(
					{
						"status": str(violation.get("status", "")),
						"count": int(violation.get("count", 0)),
					}
			)

	for case_variant: Variant in Framing.array_field(p_nested, "cases"):
		if typeof(case_variant) == TYPE_DICTIONARY:
			_reconcile_summary_case(Framing.to_string_dict(case_variant))

	for failure_variant: Variant in Framing.array_field(p_nested, "failures"):
		if typeof(failure_variant) == TYPE_DICTIONARY:
			var failure: Dictionary[String, Variant] = TestResultNormalizer.normalize_failure(
					Framing.to_string_dict(failure_variant)
			)
			TestResultNormalizer.append_unique_diagnostic(
					_hook_errors,
					{
						"code": str(failure.get("assertion", "assertion_failed")),
						"message": str(failure.get("message", "Run-level assertion failed")),
						"location": failure.get("location", {}),
					}
			)
	for error_variant: Variant in Framing.array_field(p_nested, "errors"):
		if typeof(error_variant) == TYPE_DICTIONARY:
			_classify_and_append_worker_error(Framing.to_string_dict(error_variant))
	for infrastructure_variant: Variant in Framing.array_field(p_nested, "infrastructure"):
		if typeof(infrastructure_variant) == TYPE_DICTIONARY:
			_classify_and_append_worker_error(Framing.to_string_dict(infrastructure_variant))


func _reconcile_summary_case(p_case_result: Dictionary[String, Variant]) -> void:
	var case_id: String = str(p_case_result.get("id", ""))
	if case_id.is_empty():
		return
	var entry: Dictionary[String, Variant] = _ensure_case_exists(
			case_id,
			str(p_case_result.get("name", case_id)),
			str(p_case_result.get("file", "")),
			int(p_case_result.get("line", 0)),
			0
	)
	_scope_case_ids[case_id] = true
	var result_status: String = str(p_case_result.get("status", ""))
	if not result_status.is_empty():
		_terminal_cases_in_run[case_id] = true
		entry["status"] = "stale" if _stale_run else result_status
		entry["is_prior"] = false
		entry["last_run_request_id"] = _active_request_id
	TestResultNormalizer.apply_summary_case_fields(entry, p_case_result)


func _reconcile_stream_diagnostics(
		p_envelope: Dictionary[String, Variant],
		p_snapshot: Dictionary[String, Variant]
) -> void:
	if typeof(p_envelope.get("error")) == TYPE_DICTIONARY:
		var stream_error: Dictionary[String, Variant] = Framing.to_string_dict(
				p_envelope.get("error")
		)
		_classify_and_append_worker_error(
				{
					"name": str(stream_error.get("code", "worker.error")),
					"message": str(stream_error.get("message", "Execution error")),
				}
		)
	for diagnostic_variant: Variant in Framing.array_field(p_snapshot, "diagnostics"):
		if typeof(diagnostic_variant) != TYPE_DICTIONARY:
			continue
		var diagnostic: Dictionary[String, Variant] = Framing.to_string_dict(diagnostic_variant)
		var code: String = str(diagnostic.get("code", ""))
		if code == "stream.stale_retry" or code == "stream.late_event":
			continue
		TestResultNormalizer.append_unique_diagnostic(
				_worker_errors,
				{
					"code": code if not code.is_empty() else "stream.error",
					"message": str(diagnostic.get("message", "Stream diagnostic")),
					"location": {},
				}
		)


func _reconcile_unfinished_targets(p_terminal_state: int) -> void:
	var is_canceled: bool = p_terminal_state == JsonlStreamParser.BridgeState.CANCELED
	for case_id: String in _scope_case_ids.keys():
		if _terminal_cases_in_run.has(case_id):
			if _stale_run and _cases_by_id.has(case_id):
				_cases_by_id[case_id]["status"] = "stale"
			continue
		if not _cases_by_id.has(case_id):
			continue
		if _pre_run_backups.has(case_id):
			var restored: Dictionary[String, Variant] = Framing.to_string_dict(
					_pre_run_backups[case_id].duplicate(true)
			)
			restored["is_prior"] = true
			_cases_by_id[case_id] = restored
		else:
			var entry: Dictionary[String, Variant] = _cases_by_id[case_id]
			entry["status"] = "canceled" if is_canceled else "unrun"
			entry["is_prior"] = false


func _classify_and_append_worker_error(p_event: Dictionary[String, Variant]) -> void:
	var classified: Dictionary[String, Variant] = TestResultNormalizer.classify_worker_error(
			p_event
	)
	var focus_error: String = str(classified.get("focus_error", ""))
	if not focus_error.is_empty():
		_focus_policy_error = focus_error
	var entry: Dictionary[String, Variant] = Framing.to_string_dict(classified.get("entry"))
	var category: String = str(classified.get("category", "worker"))
	if category == "hook":
		TestResultNormalizer.append_unique_diagnostic(_hook_errors, entry)
	elif category == "discovery":
		TestResultNormalizer.append_unique_diagnostic(_discovery_errors, entry)
	else:
		TestResultNormalizer.append_unique_diagnostic(_worker_errors, entry)


func _ensure_case_exists(
		p_case_id: String,
		p_name: String,
		p_file: String,
		p_line: int,
		p_column: int
) -> Dictionary[String, Variant]:
	var normalized_file: String = TestResultNormalizer.normalize_relative_path(p_file)
	if normalized_file.is_empty():
		normalized_file = SourceLocationResolver.extract_file_from_case_id(p_case_id)
	if normalized_file.is_empty():
		normalized_file = "unknown"
	if _cases_by_id.has(p_case_id):
		var existing: Dictionary[String, Variant] = _cases_by_id[p_case_id]
		if not p_name.is_empty() and str(existing.get("name", "")) == p_case_id:
			existing["name"] = p_name
		if int(existing.get("line", 0)) <= 0 and p_line > 0:
			existing["line"] = p_line
		if int(existing.get("column", 0)) <= 0 and p_column > 0:
			existing["column"] = p_column
		return existing
	var entry: Dictionary[String, Variant] = TestResultNormalizer.make_blank_case(
			p_case_id,
			p_name if not p_name.is_empty() else p_case_id,
			normalized_file,
			p_line,
			p_column
	)
	_cases_by_id[p_case_id] = entry
	if not _files_by_path.has(normalized_file):
		_files_order.append(normalized_file)
		var file_record: Dictionary[String, Variant] = {
			"path": normalized_file,
			"display_name": normalized_file.get_file(),
			"suite_name": normalized_file.get_file(),
			"tags": PackedStringArray(),
			"case_ids": [] as Array[String],
		}
		_files_by_path[normalized_file] = file_record
	var file_entry: Dictionary[String, Variant] = _files_by_path[normalized_file]
	var ids: Array[String] = file_entry["case_ids"] as Array[String]
	if not ids.has(p_case_id):
		ids.append(p_case_id)
		file_entry["case_ids"] = ids
	return entry


func _recompute_focus_count() -> void:
	var count: int = 0
	for case_id: String in _cases_by_id.keys():
		if bool(_cases_by_id[case_id].get("is_only", false)):
			count += 1
	_focused_case_count = count
