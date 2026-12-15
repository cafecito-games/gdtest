## Pure state model for benchmark discovery, sample distributions, and informational comparisons.
@tool
extends RefCounted

## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")

## Default project-relative path for the canonical benchmark baseline artifact.
const DEFAULT_BASELINE_FILENAME: String = "gdtest-benchmarks.json"
## Default discarded warmup count matching `gdtest bench`.
const DEFAULT_WARMUP: int = 3
## Default measured sample count matching `gdtest bench`.
const DEFAULT_SAMPLES: int = 30
## Default iterations per measured sample matching `gdtest bench`.
const DEFAULT_ITERATIONS: int = 1

const _KEY_BASELINE_PATH: String = "benchmark_baseline_path"
const _KEY_COMPARE_ENABLED: String = "benchmark_compare_enabled"
const _KEY_WARMUP: String = "benchmark_warmup"
const _KEY_SAMPLES: String = "benchmark_samples"
const _KEY_ITERATIONS: String = "benchmark_iterations"

## Action identifier when running the currently selected benchmark, file, or directory scope.
const ACTION_RUN_SELECTED: String = "run_selected"
## Action identifier when running all discovered benchmarks.
const ACTION_RUN_ALL: String = "run_all"
## Action identifier when executing a fresh run to atomically write a baseline artifact.
const ACTION_SAVE_BASELINE: String = "save_baseline"

## Whether static benchmark discovery has completed at least once for the current project.
var discovery_loaded: bool = false
## Sanitized error message from the most recent benchmark discovery failure, or empty.
var discovery_error: String = ""
## Content fingerprint reported by the latest `gdtest bench --list --json` document.
var discovery_fingerprint: String = ""

## Optional directory or file scope filter for the Benchmarks left rail (empty means all).
var selected_scope_path: String = ""
## Currently selected stable benchmark ID, or empty when none is selected.
var selected_benchmark_id: String = ""

## Configured discarded warmup count for subsequent benchmark runs.
var warmup: int = DEFAULT_WARMUP
## Configured measured sample count for subsequent benchmark runs.
var samples: int = DEFAULT_SAMPLES
## Configured iterations normalized into each measured sample.
var iterations: int = DEFAULT_ITERATIONS
## Built-in default warmup count reported by `gdtest bench --list --json`.
var default_warmup: int = DEFAULT_WARMUP
## Built-in default measured sample count reported by `gdtest bench --list --json`.
var default_samples: int = DEFAULT_SAMPLES
## Built-in default iterations per sample reported by `gdtest bench --list --json`.
var default_iterations: int = DEFAULT_ITERATIONS

## Active baseline artifact path shown in the rail (project-relative or user-selected).
var baseline_path: String = DEFAULT_BASELINE_FILENAME
## Whether informational baseline comparison (`--compare`) is enabled.
var compare_enabled: bool = true
## Whether at least one validated baseline path is known and preserved across failures.
var has_trusted_baseline: bool = false

## Current bridge execution state for benchmark runs (`JsonlStreamParser.BridgeState`).
var run_state: int = JsonlStreamParser.BridgeState.IDLE
## Active or most recent benchmark request correlation identifier.
var active_request_id: String = ""
## Active benchmark action (`ACTION_RUN_SELECTED`, `ACTION_RUN_ALL`, or `ACTION_SAVE_BASELINE`).
var active_action: String = ""
## Whether graceful cancellation (`--control-stdin`) has been requested for the active run.
var cancel_pending: bool = false
## Count of benchmarks started in the active run.
var benchmarks_started: int = 0
## Count of benchmarks finished in the active run.
var benchmarks_finished: int = 0
## Stable ID of the currently executing benchmark, or empty when idle.
var current_benchmark_id: String = ""
## Human label of the currently executing benchmark, or empty when idle.
var current_benchmark_name: String = ""
## 1-based sample index currently running (when live events stream).
var current_sample_index: int = 0
## Whether the currently streaming sample is a discarded warmup.
var current_sample_warmup: bool = false

## Whether validated measured results from at least one completed run are available.
var has_results: bool = false
## Whether a validated baseline comparison is attached to the latest results.
var has_comparison: bool = false
## Latest benchmark or baseline error code, or empty when healthy.
var last_error_code: String = ""
## Latest actionable benchmark or baseline error message, or empty when healthy.
var last_error_message: String = ""
## Whether the latest error explicitly retained a previously valid baseline artifact.
var error_retained_baseline: bool = false
## Concise confirmation notice emitted after atomically saving a baseline artifact.
var save_notice: String = ""
## Monotonic count of completed benchmark executions in this session.
var run_sequence: int = 0
## Source generation reported by the latest completed benchmark result set.
var run_generation: int = 0

var _files: Array[Dictionary] = []
var _benchmarks_by_id: Dictionary[String, Dictionary] = {}
var _benchmark_order: PackedStringArray = PackedStringArray()
var _directories: PackedStringArray = PackedStringArray()
var _trusted_baseline_path: String = ""
var _results_by_id: Dictionary[String, Dictionary] = {}
var _result_order: PackedStringArray = PackedStringArray()
var _environment: Dictionary[String, Variant] = {}
var _comparison_by_id: Dictionary[String, Dictionary] = {}
var _added_ids: PackedStringArray = PackedStringArray()
var _removed_ids: PackedStringArray = PackedStringArray()
var _baseline_environment: Dictionary[String, Variant] = {}
var _comparability_warnings: Array[Dictionary] = []


## Resets all discovered benchmarks, results, comparisons, and errors when switching projects.
func clear_all_state() -> void:
	discovery_loaded = false
	discovery_error = ""
	discovery_fingerprint = ""
	selected_scope_path = ""
	selected_benchmark_id = ""
	warmup = DEFAULT_WARMUP
	samples = DEFAULT_SAMPLES
	iterations = DEFAULT_ITERATIONS
	default_warmup = DEFAULT_WARMUP
	default_samples = DEFAULT_SAMPLES
	default_iterations = DEFAULT_ITERATIONS
	baseline_path = DEFAULT_BASELINE_FILENAME
	compare_enabled = true
	run_state = JsonlStreamParser.BridgeState.IDLE
	active_request_id = ""
	active_action = ""
	cancel_pending = false
	benchmarks_started = 0
	benchmarks_finished = 0
	current_benchmark_id = ""
	current_benchmark_name = ""
	current_sample_index = 0
	current_sample_warmup = false
	has_results = false
	has_comparison = false
	has_trusted_baseline = false
	_trusted_baseline_path = ""
	last_error_code = ""
	last_error_message = ""
	error_retained_baseline = false
	save_notice = ""
	run_sequence = 0
	run_generation = 0
	_files.clear()
	_benchmarks_by_id.clear()
	_benchmark_order = PackedStringArray()
	_directories = PackedStringArray()
	_results_by_id.clear()
	_result_order = PackedStringArray()
	_environment.clear()
	_comparison_by_id.clear()
	_added_ids = PackedStringArray()
	_removed_ids = PackedStringArray()
	_baseline_environment.clear()
	_comparability_warnings.clear()


## Applies a completed `gdtest bench --list --json` document to the static benchmark catalog.
func apply_discovery_document(p_document: Dictionary[String, Variant]) -> bool:
	if p_document.is_empty():
		return false
	var status: String = str(p_document.get("status", ""))
	if status == "error":
		discovery_loaded = true
		discovery_error = Framing.extract_document_error_message(p_document)
		return true
	if status != "ok":
		return false

	var defaults: Dictionary[String, Variant] = Framing.to_string_dict(p_document.get("defaults"))
	if not defaults.is_empty():
		default_warmup = maxi(0, int(defaults.get("warmup", DEFAULT_WARMUP)))
		default_samples = maxi(1, int(defaults.get("samples", DEFAULT_SAMPLES)))
		default_iterations = maxi(1, int(defaults.get("iterations", DEFAULT_ITERATIONS)))

	_files.clear()
	_benchmarks_by_id.clear()
	_benchmark_order = PackedStringArray()
	var seen_directories: Dictionary[String, bool] = {}
	_directories = PackedStringArray()

	for file_variant: Variant in Framing.array_field(p_document, "files"):
		var file_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(file_variant)
		var file_path: String = str(file_dictionary.get("path", "")).strip_edges()
		if file_path.is_empty():
			continue
		var directory_name: String = str(file_dictionary.get("directory", "")).strip_edges()
		if not directory_name.is_empty() and not seen_directories.has(directory_name):
			seen_directories[directory_name] = true
			_directories.append(directory_name)
		var file_entries: Array[Dictionary] = []
		for item_variant: Variant in Framing.array_field(file_dictionary, "benchmarks"):
			var item: Dictionary[String, Variant] = Framing.to_string_dict(item_variant)
			var benchmark_id: String = str(item.get("id", "")).strip_edges()
			if benchmark_id.is_empty() or _benchmarks_by_id.has(benchmark_id):
				continue
			var method_name: String = str(item.get("method_name", ""))
			var display_name: String = str(item.get("name", ""))
			var location: Dictionary[String, Variant] = Framing.to_string_dict(item.get("location"))
			var line_number: int = int(item.get("line", int(location.get("line", 0))))
			var column_number: int = int(item.get("column", int(location.get("column", 0))))
			if location.is_empty() and not file_path.is_empty():
				location = { "file": file_path }
				if line_number >= 1:
					location["line"] = line_number
				if column_number >= 1:
					location["column"] = column_number
			var normalized: Dictionary[String, Variant] = {
				"id": benchmark_id,
				"file": file_path,
				"directory": directory_name,
				"name": display_name,
				"method_name": method_name,
				"display_slug": method_display_slug(method_name, display_name),
				"line": line_number,
				"column": column_number,
				"location": location,
			}
			_benchmarks_by_id[benchmark_id] = normalized
			_benchmark_order.append(benchmark_id)
			file_entries.append(normalized)
		_files.append(
				{ "path": file_path, "directory": directory_name, "benchmarks": file_entries }
		)

	discovery_loaded = true
	discovery_error = ""
	discovery_fingerprint = str(p_document.get("content_fingerprint", ""))
	_ensure_valid_selection()
	return true


## Marks the start of a newly dispatched asynchronous benchmark execution request.
func begin_benchmark_run(p_request_id: String, p_action: String) -> void:
	active_request_id = p_request_id
	active_action = p_action
	run_state = JsonlStreamParser.BridgeState.RUNNING
	cancel_pending = false
	benchmarks_started = 0
	benchmarks_finished = 0
	current_benchmark_id = ""
	current_benchmark_name = ""
	current_sample_index = 0
	current_sample_warmup = false
	last_error_code = ""
	last_error_message = ""
	error_retained_baseline = false
	save_notice = ""


## Updates live progress counters from a streamed `model.BenchmarkEvent` JSONL record.
func apply_live_event(p_request_id: String, p_record: Dictionary[String, Variant]) -> bool:
	if p_request_id.is_empty() or p_request_id != active_request_id:
		return false
	var record_type: String = str(p_record.get("type", ""))
	match record_type:
		"benchmark_started":
			benchmarks_started += 1
			current_benchmark_id = str(p_record.get("benchmark_id", ""))
			current_benchmark_name = _resolve_benchmark_label(
					current_benchmark_id,
					str(p_record.get("name", ""))
			)
			current_sample_index = 0
			current_sample_warmup = false
			return true
		"benchmark_sample_started", "benchmark_sample":
			current_sample_index = int(p_record.get("sample_index", 0)) + 1
			current_sample_warmup = bool(p_record.get("warmup", false))
			return true
		"benchmark_finished":
			benchmarks_finished += 1
			return true
	return false


## Updates in-flight execution state (such as cancel_pending) while a benchmark run is active.
func apply_running_snapshot(p_request_id: String, p_snapshot: Dictionary[String, Variant]) -> bool:
	if p_request_id.is_empty() or p_request_id != active_request_id:
		return false
	if int(
			p_snapshot.get("state", JsonlStreamParser.BridgeState.IDLE)
	) != JsonlStreamParser.BridgeState.RUNNING:
		return false
	var next_cancel_pending: bool = bool(p_snapshot.get("cancel_pending", false))
	var changed: bool = (
			run_state != JsonlStreamParser.BridgeState.RUNNING
			or cancel_pending != next_cancel_pending
	)
	run_state = JsonlStreamParser.BridgeState.RUNNING
	cancel_pending = next_cancel_pending
	return changed


## Applies a terminal `CliBridge` benchmark snapshot without corrupting prior validated baselines.
func apply_benchmark_snapshot(
		p_request_id: String,
		p_snapshot: Dictionary[String, Variant],
		p_saved_baseline_path: String = "",
		p_compared_baseline_path: String = ""
) -> bool:
	if (
			p_request_id.is_empty()
			or not active_request_id.is_empty() and p_request_id != active_request_id
	):
		return false
	active_request_id = p_request_id
	var next_state: int = int(p_snapshot.get("state", JsonlStreamParser.BridgeState.IDLE))
	run_state = next_state
	cancel_pending = bool(p_snapshot.get("cancel_pending", false))

	if next_state == JsonlStreamParser.BridgeState.RUNNING:
		return true

	active_action = ""
	cancel_pending = false
	current_benchmark_id = ""
	current_benchmark_name = ""
	current_sample_index = 0
	current_sample_warmup = false

	if next_state == JsonlStreamParser.BridgeState.PASSED:
		return _apply_completed_results(p_snapshot, p_saved_baseline_path, p_compared_baseline_path)
	if next_state == JsonlStreamParser.BridgeState.EMPTY:
		last_error_code = ""
		last_error_message = ""
		error_retained_baseline = false
	elif next_state == JsonlStreamParser.BridgeState.CANCELED:
		last_error_code = "benchmark.canceled"
		last_error_message = "Benchmark run canceled before completion."
		error_retained_baseline = has_trusted_baseline
	else:
		var error_info: Dictionary[String, Variant] = _extract_error_info(p_snapshot)
		last_error_code = str(error_info.get("code", "benchmark.error"))
		last_error_message = str(error_info.get("message", "Benchmark run failed."))
		error_retained_baseline = has_trusted_baseline
	return true


## Updates the selected benchmark method ID and returns whether selection changed.
func set_selected_benchmark_id(p_benchmark_id: String) -> bool:
	var normalized: String = p_benchmark_id.strip_edges()
	if normalized == selected_benchmark_id:
		return false
	selected_benchmark_id = normalized
	return true


## Updates the optional directory or file scope filter and reconciles active selection.
func set_selected_scope_path(p_scope_path: String) -> bool:
	var normalized: String = p_scope_path.strip_edges()
	if normalized == selected_scope_path:
		return false
	selected_scope_path = normalized
	_ensure_valid_selection()
	return true


## Updates warmup, measured sample, and iteration counts within valid positive bounds.
func set_sample_settings(p_warmup: int, p_samples: int, p_iterations: int) -> bool:
	var next_warmup: int = maxi(0, p_warmup)
	var next_samples: int = maxi(1, p_samples)
	var next_iterations: int = maxi(1, p_iterations)
	if next_warmup == warmup and next_samples == samples and next_iterations == iterations:
		return false
	warmup = next_warmup
	samples = next_samples
	iterations = next_iterations
	return true


## Toggles informational baseline comparison visibility and `--compare` execution.
func set_compare_enabled(p_enabled: bool) -> bool:
	if p_enabled == compare_enabled:
		return false
	compare_enabled = p_enabled
	return true


## Updates the active baseline artifact path and tracks whether it already exists as trusted.
func set_baseline_path(p_path: String, p_mark_trusted: bool = false) -> bool:
	var normalized: String = p_path.strip_edges()
	var changed: bool = normalized != baseline_path
	baseline_path = normalized
	if p_mark_trusted and not normalized.is_empty():
		_trusted_baseline_path = normalized
		has_trusted_baseline = true
	return changed


## Clears any displayed benchmark error or save notice banner.
func clear_notices() -> void:
	last_error_code = ""
	last_error_message = ""
	error_retained_baseline = false
	save_notice = ""


## Persists benchmark baseline path, compare toggle, and sample settings into a ConfigFile.
func save_preferences_to_config(p_configuration: ConfigFile, p_section: String) -> void:
	if p_configuration == null:
		return
	p_configuration.set_value(p_section, _KEY_BASELINE_PATH, baseline_path)
	p_configuration.set_value(p_section, _KEY_COMPARE_ENABLED, compare_enabled)
	p_configuration.set_value(p_section, _KEY_WARMUP, warmup)
	p_configuration.set_value(p_section, _KEY_SAMPLES, samples)
	p_configuration.set_value(p_section, _KEY_ITERATIONS, iterations)


## Eagerly restores benchmark preferences from a ConfigFile and returns whether any changed.
func load_preferences_from_config(p_configuration: ConfigFile, p_section: String) -> bool:
	if p_configuration == null:
		return false
	var saved_baseline_path: String = str(
			p_configuration.get_value(p_section, _KEY_BASELINE_PATH, baseline_path)
	).strip_edges()
	var saved_compare_enabled: bool = bool(
			p_configuration.get_value(p_section, _KEY_COMPARE_ENABLED, compare_enabled)
	)
	var saved_warmup: int = int(p_configuration.get_value(p_section, _KEY_WARMUP, warmup))
	var saved_samples: int = int(p_configuration.get_value(p_section, _KEY_SAMPLES, samples))
	var saved_iterations: int = int(
			p_configuration.get_value(p_section, _KEY_ITERATIONS, iterations)
	)
	var baseline_changed: bool = set_baseline_path(saved_baseline_path)
	var compare_changed: bool = set_compare_enabled(saved_compare_enabled)
	var settings_changed: bool = set_sample_settings(saved_warmup, saved_samples, saved_iterations)
	return baseline_changed or compare_changed or settings_changed


## Returns whether a benchmark CLI execution is currently active.
func is_running() -> bool:
	return run_state == JsonlStreamParser.BridgeState.RUNNING


## Returns the retained validated baseline path, or empty when no baseline has been validated.
func get_trusted_baseline_path() -> String:
	return _trusted_baseline_path


## Returns all discovered benchmark files in source order.
func get_discovered_files() -> Array[Dictionary]:
	return _files.duplicate(true)


## Returns all discovered benchmark directories in sorted discovery order.
func get_directories() -> PackedStringArray:
	return _directories.duplicate()


## Returns discovered benchmarks matching `selected_scope_path` (or all when empty).
func get_visible_benchmarks() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var order: PackedStringArray = (
			_benchmark_order if not _benchmark_order.is_empty()
			else _result_order
	)
	for benchmark_id: String in order:
		var entry: Dictionary[String, Variant] = _resolve_catalog_or_result_entry(benchmark_id)
		if entry.is_empty():
			continue
		if _matches_scope(entry):
			result.append(entry)
	return result


## Returns metadata for the currently selected benchmark, or an empty dictionary when absent.
func get_selected_benchmark() -> Dictionary[String, Variant]:
	if selected_benchmark_id.is_empty():
		return {}
	return _resolve_catalog_or_result_entry(selected_benchmark_id)


## Returns the latest measured result record for `p_benchmark_id`, or empty when not yet run.
func get_result_for_id(p_benchmark_id: String) -> Dictionary[String, Variant]:
	if not _results_by_id.has(p_benchmark_id):
		return {}
	return Framing.clone_dict(Framing.to_string_dict(_results_by_id[p_benchmark_id]))


## Returns the latest baseline delta record for `p_benchmark_id`, or empty when unmatched.
func get_comparison_for_id(p_benchmark_id: String) -> Dictionary[String, Variant]:
	if not _comparison_by_id.has(p_benchmark_id):
		return {}
	return Framing.clone_dict(Framing.to_string_dict(_comparison_by_id[p_benchmark_id]))


## Returns ordered rows combining measured results with optional baseline comparison deltas.
func get_result_rows() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	var order: PackedStringArray = (
			_result_order if not _result_order.is_empty()
			else _benchmark_order
	)
	for benchmark_id: String in order:
		if not _results_by_id.has(benchmark_id):
			continue
		var result_entry: Dictionary[String, Variant] = Framing.to_string_dict(
				_results_by_id[benchmark_id]
		)
		var catalog_entry: Dictionary[String, Variant] = _resolve_catalog_or_result_entry(
				benchmark_id
		)
		var samples_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(
				result_entry.get("samples")
		)
		var comparison_entry: Dictionary[String, Variant] = {}
		if _comparison_by_id.has(benchmark_id):
			comparison_entry = Framing.to_string_dict(_comparison_by_id[benchmark_id])
		var is_added: bool = _added_ids.has(benchmark_id)
		rows.append(
				{
					"id": benchmark_id,
					"display_slug": str(
							catalog_entry.get(
									"display_slug",
									method_display_slug(
											str(result_entry.get("method_name", "")),
											benchmark_id
									)
							)
					),
					"file": str(result_entry.get("file", catalog_entry.get("file", ""))),
					"median_ns": int(samples_dictionary.get("median_ns", 0)),
					"has_baseline": not comparison_entry.is_empty(),
					"baseline_ns": int(comparison_entry.get("baseline_ns", 0)),
					"delta_ns": int(comparison_entry.get("delta_ns", 0)),
					"delta_percent": float(comparison_entry.get("delta_percent", 0.0)),
					"is_added": is_added,
				}
		)
	return rows


## Returns benchmark IDs present in the current run but absent from the compared baseline.
func get_added_ids() -> PackedStringArray:
	return _added_ids.duplicate()


## Returns benchmark IDs present in the compared baseline but absent from the current run.
func get_removed_ids() -> PackedStringArray:
	return _removed_ids.duplicate()


## Returns the execution environment metadata recorded on the latest benchmark result set.
func get_environment() -> Dictionary[String, Variant]:
	return Framing.clone_dict(_environment)


## Returns the execution environment metadata recorded on the compared baseline, if available.
func get_baseline_environment() -> Dictionary[String, Variant]:
	return Framing.clone_dict(_baseline_environment)


## Returns explicit comparability limitation warnings when environment or settings differ.
func get_comparability_warnings() -> Array[Dictionary]:
	return _comparability_warnings.duplicate(true)


## Returns a concise label for the active benchmark execution scope (e.g. method, file, or all).
func resolve_selected_scope_selectors() -> PackedStringArray:
	if not selected_benchmark_id.is_empty():
		return PackedStringArray([selected_benchmark_id])
	if not selected_scope_path.is_empty():
		return PackedStringArray([selected_scope_path])
	return PackedStringArray()


## Formats a nanosecond benchmark duration cleanly (`840 µs`, `1,640 µs`, `32 µs`, `2.50 ms`).
static func format_duration_ns(p_duration_ns: int) -> String:
	if p_duration_ns < 0:
		return "—"
	if p_duration_ns < 1000:
		return "%d ns" % p_duration_ns
	if p_duration_ns < 10000000:
		var microseconds: float = float(p_duration_ns) / 1000.0
		var rounded: int = roundi(microseconds)
		if absf(microseconds - float(rounded)) < 0.05 or microseconds >= 100.0:
			return "%s µs" % _format_thousands(rounded)
		return "%.1f µs" % microseconds
	if p_duration_ns < 1000000000:
		var milliseconds: float = float(p_duration_ns) / 1000000.0
		return "%.2f ms" % milliseconds
	var seconds: float = float(p_duration_ns) / 1000000000.0
	return "%.2f s" % seconds


## Formats a signed median percentage change (`+12%`, `-10%`, `+2.5%`, `0%`).
static func format_delta_percent(p_delta_percent: float) -> String:
	var rounded_tenth: float = snappedf(p_delta_percent, 0.1)
	if absf(rounded_tenth) < 0.05:
		return "0%"
	var sign_prefix: String = "+" if rounded_tenth > 0.0 else ""
	var whole_value: int = roundi(rounded_tenth)
	if absf(rounded_tenth - float(whole_value)) < 0.05:
		return "%s%d%%" % [sign_prefix, whole_value]
	return "%s%.1f%%" % [sign_prefix, rounded_tenth]


## Classifies a median delta into `"slower"`, `"faster"`, or `"unchanged"` (never failed).
static func classify_delta(p_delta_ns: int, p_delta_percent: float) -> String:
	var rounded_tenth: float = snappedf(p_delta_percent, 0.1)
	if absf(rounded_tenth) < 0.05 and p_delta_ns == 0:
		return "unchanged"
	if p_delta_ns > 0 or rounded_tenth > 0.0:
		return "slower"
	if p_delta_ns < 0 or rounded_tenth < 0.0:
		return "faster"
	return "unchanged"


## Converts `benchmark_find_shortest_path` into the concise display slug `find_shortest_path`.
static func method_display_slug(p_method_name: String, p_fallback_name: String = "") -> String:
	var trimmed: String = p_method_name.strip_edges()
	if trimmed.begins_with("benchmark_") and trimmed.length() > 10:
		return trimmed.substr(10)
	if not trimmed.is_empty():
		return trimmed
	return p_fallback_name.strip_edges()


func _apply_completed_results(
		p_snapshot: Dictionary[String, Variant],
		p_saved_baseline_path: String,
		p_compared_baseline_path: String
) -> bool:
	var results_record: Dictionary[String, Variant] = Framing.to_string_dict(
			p_snapshot.get("benchmark_results")
	)
	var result_set: Dictionary[String, Variant] = Framing.to_string_dict(
			results_record.get("results")
	)
	var validation_error: String = _validate_result_set(result_set)
	if not validation_error.is_empty():
		run_state = JsonlStreamParser.BridgeState.ERROR
		last_error_code = "benchmark.invalid_results"
		last_error_message = validation_error
		error_retained_baseline = has_trusted_baseline
		return true

	_results_by_id.clear()
	_result_order = PackedStringArray()
	_environment = Framing.to_string_dict(result_set.get("environment"))
	for entry_variant: Variant in Framing.array_field(result_set, "benchmarks"):
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		var benchmark_id: String = str(entry.get("id", "")).strip_edges()
		_results_by_id[benchmark_id] = entry
		_result_order.append(benchmark_id)

	has_results = not _results_by_id.is_empty()
	run_sequence += 1
	run_generation = int(results_record.get("generation", p_snapshot.get("generation", 0)))
	last_error_code = ""
	last_error_message = ""
	error_retained_baseline = false

	var comparison_payload: Dictionary[String, Variant] = Framing.to_string_dict(
			p_snapshot.get("benchmark_comparison")
	)
	if not comparison_payload.is_empty():
		_apply_comparison(comparison_payload)
		if not p_compared_baseline_path.is_empty():
			baseline_path = p_compared_baseline_path
			_trusted_baseline_path = p_compared_baseline_path
			has_trusted_baseline = true
	else:
		has_comparison = false
		_comparison_by_id.clear()
		_added_ids = PackedStringArray()
		_removed_ids = PackedStringArray()
		_baseline_environment.clear()
		_comparability_warnings.clear()

	if not p_saved_baseline_path.is_empty():
		baseline_path = p_saved_baseline_path
		_trusted_baseline_path = p_saved_baseline_path
		has_trusted_baseline = true
		save_notice = "Saved trusted baseline to %s" % p_saved_baseline_path
	else:
		save_notice = ""

	_ensure_valid_selection()
	return true


func _apply_comparison(p_comparison: Dictionary[String, Variant]) -> void:
	_comparison_by_id.clear()
	_added_ids = PackedStringArray()
	_removed_ids = PackedStringArray()
	_baseline_environment = Framing.to_string_dict(p_comparison.get("baseline_environment"))
	_comparability_warnings.clear()

	for matched_variant: Variant in Framing.array_field(p_comparison, "matched"):
		var delta_entry: Dictionary[String, Variant] = Framing.to_string_dict(matched_variant)
		var benchmark_id: String = str(delta_entry.get("id", "")).strip_edges()
		if not benchmark_id.is_empty():
			_comparison_by_id[benchmark_id] = delta_entry

	for added_variant: Variant in Framing.array_field(p_comparison, "added"):
		var added_id: String = str(added_variant).strip_edges()
		if not added_id.is_empty():
			_added_ids.append(added_id)

	for removed_variant: Variant in Framing.array_field(p_comparison, "removed"):
		var removed_id: String = str(removed_variant).strip_edges()
		if not removed_id.is_empty():
			_removed_ids.append(removed_id)

	for warning_variant: Variant in Framing.array_field(p_comparison, "comparability_warnings"):
		var warning: Dictionary[String, Variant] = Framing.to_string_dict(warning_variant)
		if not warning.is_empty():
			_comparability_warnings.append(warning)

	if _comparability_warnings.is_empty() and not _baseline_environment.is_empty():
		_derive_environment_warnings()

	has_comparison = true


func _derive_environment_warnings() -> void:
	var fields: Array[PackedStringArray] = [
		PackedStringArray(["godot_version", "Godot version"]),
		PackedStringArray(["os", "Operating system"]),
		PackedStringArray(["architecture", "CPU architecture"]),
		PackedStringArray(["cpu_model", "CPU model"]),
		PackedStringArray(["logical_cpu_count", "Logical CPU count"]),
		PackedStringArray(["dirty_worktree", "Worktree dirty state"]),
	]
	for pair: PackedStringArray in fields:
		var key: String = pair[0]
		var label: String = pair[1]
		var current_value: String = str(_environment.get(key, ""))
		var baseline_value: String = str(_baseline_environment.get(key, ""))
		if current_value != baseline_value:
			_comparability_warnings.append(
					{
						"code": "environment.%s" % key,
						"field": key,
						"baseline": baseline_value,
						"current": current_value,
						"message": "%s differs from baseline (%s -> %s)" % [
							label,
							baseline_value,
							current_value,
						],
					}
			)


static func _validate_result_set(p_result_set: Dictionary[String, Variant]) -> String:
	if int(p_result_set.get("schema_version", 0)) != 1:
		return "Benchmark result payload has unsupported schema_version."
	if typeof(p_result_set.get("benchmarks")) != TYPE_ARRAY:
		return "Benchmark result payload is missing a benchmarks array."
	var benchmarks: Array[Variant] = Framing.array_field(p_result_set, "benchmarks")
	var seen_ids: Dictionary[String, bool] = {}
	for entry_variant: Variant in benchmarks:
		if typeof(entry_variant) != TYPE_DICTIONARY:
			return "Benchmark result entry is malformed."
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		var benchmark_id: String = str(entry.get("id", "")).strip_edges()
		if benchmark_id.is_empty():
			return "Benchmark result entry has an empty ID."
		if seen_ids.has(benchmark_id):
			return "Benchmark result payload contains duplicate ID '%s'." % benchmark_id
		seen_ids[benchmark_id] = true
		var sample_count: int = int(entry.get("sample_count", 0))
		var iteration_count: int = int(entry.get("iterations", 0))
		if sample_count <= 0 or iteration_count <= 0:
			return "Benchmark '%s' requires positive sample_count and iterations." % benchmark_id
		var samples_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(
				entry.get("samples")
		)
		var raw_samples: Array[Variant] = Framing.array_field(samples_dictionary, "raw_samples_ns")
		if raw_samples.size() != sample_count:
			return "Benchmark '%s' sample set is incomplete (%d of %d samples)." % [
				benchmark_id,
				raw_samples.size(),
				sample_count,
			]
		for sample_variant: Variant in raw_samples:
			if int(sample_variant) < 0:
				return "Benchmark '%s' contains a negative sample duration." % benchmark_id
	return ""


static func _extract_error_info(
		p_snapshot: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var results_record: Dictionary[String, Variant] = Framing.to_string_dict(
			p_snapshot.get("benchmark_results")
	)
	var stream_error: Dictionary[String, Variant] = Framing.to_string_dict(
			results_record.get("error")
	)
	var code: String = str(stream_error.get("code", ""))
	var message: String = str(stream_error.get("message", ""))
	if message.is_empty():
		message = str(p_snapshot.get("message", "")).strip_edges()
	if message.is_empty():
		var diagnostics: Array[Variant] = Framing.array_field(p_snapshot, "diagnostics")
		if not diagnostics.is_empty() and typeof(diagnostics[0]) == TYPE_DICTIONARY:
			var first: Dictionary[String, Variant] = Framing.to_string_dict(diagnostics[0])
			code = str(first.get("code", code))
			message = str(first.get("message", ""))
	if message.is_empty():
		var stderr_tail: String = str(p_snapshot.get("stderr_tail", "")).strip_edges()
		if not stderr_tail.is_empty():
			message = stderr_tail
	if message.is_empty():
		message = "Benchmark execution failed."
	if code.is_empty():
		code = "benchmark.error"
	return { "code": code, "message": message }


func _resolve_catalog_or_result_entry(p_benchmark_id: String) -> Dictionary[String, Variant]:
	if _benchmarks_by_id.has(p_benchmark_id):
		return Framing.clone_dict(Framing.to_string_dict(_benchmarks_by_id[p_benchmark_id]))
	if _results_by_id.has(p_benchmark_id):
		var result: Dictionary[String, Variant] = Framing.to_string_dict(
				_results_by_id[p_benchmark_id]
		)
		var file_path: String = str(result.get("file", ""))
		var method_name: String = str(result.get("method_name", ""))
		var line_number: int = int(result.get("line", 0))
		var location: Dictionary[String, Variant] = {}
		if not file_path.is_empty():
			location["file"] = file_path
			if line_number >= 1:
				location["line"] = line_number
		return {
			"id": p_benchmark_id,
			"file": file_path,
			"directory": file_path.get_base_dir() if file_path.contains("/") else "",
			"name": method_display_slug(method_name, p_benchmark_id),
			"method_name": method_name,
			"display_slug": method_display_slug(method_name, p_benchmark_id),
			"line": line_number,
			"column": 0,
			"location": location,
		}
	return {}


func _matches_scope(p_entry: Dictionary[String, Variant]) -> bool:
	if selected_scope_path.is_empty():
		return true
	var file_path: String = str(p_entry.get("file", ""))
	var directory_name: String = str(p_entry.get("directory", ""))
	if file_path == selected_scope_path or directory_name == selected_scope_path:
		return true
	if file_path.begins_with(selected_scope_path + "/"):
		return true
	return false


func _ensure_valid_selection() -> void:
	var visible_entries: Array[Dictionary] = get_visible_benchmarks()
	if visible_entries.is_empty():
		selected_benchmark_id = ""
		return
	if not selected_benchmark_id.is_empty():
		for entry_variant: Variant in visible_entries:
			var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
			if str(entry.get("id", "")) == selected_benchmark_id:
				return
	selected_benchmark_id = str(visible_entries[0].get("id", ""))


func _resolve_benchmark_label(p_benchmark_id: String, p_fallback: String) -> String:
	if _benchmarks_by_id.has(p_benchmark_id):
		return str(_benchmarks_by_id[p_benchmark_id].get("display_slug", p_benchmark_id))
	if not p_fallback.is_empty():
		return p_fallback
	return p_benchmark_id


static func _format_thousands(p_value: int) -> String:
	var raw: String = str(p_value)
	var sign_prefix: String = ""
	if raw.begins_with("-"):
		sign_prefix = "-"
		raw = raw.substr(1)
	if raw.length() <= 3:
		return sign_prefix + raw
	var chunks: PackedStringArray = PackedStringArray()
	var index: int = raw.length()
	while index > 0:
		var start_index: int = maxi(0, index - 3)
		chunks.insert(0, raw.substr(start_index, index - start_index))
		index = start_index
	return sign_prefix + ",".join(chunks)
