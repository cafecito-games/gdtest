## Pure formatting, timing projection, status classification, and byte-bounding helpers.
@tool
extends RefCounted

## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Pure result normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

## Human-readable label shown whenever CLI timing data was not received for a run.
const UNAVAILABLE_TIMING_LABEL: String = "Unavailable"
## Em-dash placeholder shown for unexecuted or skipped case durations.
const NO_DURATION_PLACEHOLDER: String = "—"

const _PHASE_SPECIFICATIONS: Array[Array] = [
	["discovery", "Discovery", false],
	["static_discovery", "Static discovery", false],
	["dynamic_discovery", "Dynamic discovery", false],
	["generation_reconcile", "Generation reconcile", true],
	["engine_discovery", "Engine discovery", true],
	["daemon_discovery_total", "Daemon discovery", true],
	["selection", "Selection", false],
	["index", "Index", false],
	["project_bootstrap_import", "Project bootstrap", true],
	["daemon_wait", "Daemon wait", false],
	["worker_startup", "Worker startup", false],
	["worker_acquisition_startup", "Worker startup", false],
	["execution", "Execution", false],
	["worker_execution_serialization", "Execution", false],
	["foreground_worker_execution", "Execution", false],
	["script_load_dynamic_definition", "Script load", true],
	["hooks_cases", "Hooks & cases", true],
	["result_serialization", "Result serialization", true],
	["worker_reset", "Worker reset", false],
	["foreground_worker_reset", "Worker reset", false],
	["reporting", "Reporting", false],
	["daemon_total", "Daemon total", true],
	["foreground_total", "Foreground total", true],
]


## Formats nanoseconds with `µs`, `ms`, or `s` units, or `"Unavailable"` when negative.
static func format_precise_duration_ns(p_duration_ns: int) -> String:
	if p_duration_ns < 0:
		return UNAVAILABLE_TIMING_LABEL
	if p_duration_ns == 0:
		return "0 µs"
	if p_duration_ns < 1000:
		return "< 1 µs"
	if p_duration_ns < 1000000:
		var microseconds: int = roundi(float(p_duration_ns) / 1000.0)
		if microseconds >= 1000:
			return "1 ms"
		return "%d µs" % microseconds
	if p_duration_ns < 1000000000:
		var milliseconds: int = roundi(float(p_duration_ns) / 1000000.0)
		if milliseconds >= 1000:
			return "1.00 s"
		return "%d ms" % milliseconds
	return "%.2f s" % (float(p_duration_ns) / 1000000000.0)


## Formats a single case duration for tables, using `—` for unexecuted, skipped, or missing timings.
static func format_case_table_duration(p_status: String, p_duration_ns: int) -> String:
	if (
			p_status == "not_executed"
			or p_status == "unrun"
			or p_status == "pending"
			or p_status == "canceled"
	):
		return NO_DURATION_PLACEHOLDER
	if (p_status == "skip" or p_status == "todo") and p_duration_ns <= 0:
		return NO_DURATION_PLACEHOLDER
	if p_duration_ns < 0:
		return NO_DURATION_PLACEHOLDER
	return format_precise_duration_ns(p_duration_ns)


## Extracts wall-clock elapsed nanoseconds honestly without fabricating `0 ms` when missing.
static func extract_elapsed_timing(
		p_timings_ns: Dictionary[String, Variant],
		p_bridge_snapshot: Dictionary[String, Variant],
		p_summary_envelope: Dictionary[String, Variant],
		p_nested_summary: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	if p_timings_ns.has("client_total"):
		var client_total: int = int(p_timings_ns["client_total"])
		if client_total >= 0:
			return {
				"has_elapsed": true,
				"elapsed_ns": client_total,
				"source": "timings_ns.client_total",
			}
	if p_summary_envelope.has("duration_ns"):
		var envelope_duration: int = int(p_summary_envelope["duration_ns"])
		if envelope_duration > 0:
			return {
				"has_elapsed": true,
				"elapsed_ns": envelope_duration,
				"source": "summary.duration_ns",
			}
	if p_nested_summary.has("duration_ns"):
		var nested_duration: int = int(p_nested_summary["duration_ns"])
		if nested_duration > 0:
			return {
				"has_elapsed": true,
				"elapsed_ns": nested_duration,
				"source": "summary.summary.duration_ns",
			}
	if bool(p_bridge_snapshot.get("has_elapsed", false)):
		var snapshot_elapsed: int = int(p_bridge_snapshot.get("elapsed_ns", -1))
		if snapshot_elapsed >= 0:
			return {
				"has_elapsed": true,
				"elapsed_ns": snapshot_elapsed,
				"source": "stream.elapsed_ns",
			}
	var fallback_timings: int = Framing.extract_elapsed_ns_from_timings(p_timings_ns)
	if fallback_timings >= 0:
		return { "has_elapsed": true, "elapsed_ns": fallback_timings, "source": "timings_ns.total" }
	return { "has_elapsed": false, "elapsed_ns": -1, "source": "" }


## Projects CLI `timings_ns` entries into ordered phase rows and flags overlapping sub-phases.
static func build_phase_rows(
		p_timings_ns: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var rows: Array[Dictionary] = []
	var consumed: Dictionary[String, bool] = { "client_total": true }
	var has_overlapping: bool = false
	for specification_variant: Variant in _PHASE_SPECIFICATIONS:
		var specification: Array[Variant] = Framing.to_variant_array(specification_variant)
		var phase_key: String = str(specification[0])
		if not p_timings_ns.has(phase_key):
			continue
		var duration_ns: int = int(p_timings_ns[phase_key])
		if duration_ns < 0:
			continue
		consumed[phase_key] = true
		var overlapping: bool = bool(specification[2])
		if overlapping:
			has_overlapping = true
		rows.append(
				{
					"key": phase_key,
					"label": str(specification[1]),
					"duration_ns": duration_ns,
					"overlapping": overlapping,
				}
		)
	var extra_keys: Array[String] = []
	for raw_key: String in p_timings_ns.keys():
		if not consumed.has(raw_key):
			extra_keys.append(raw_key)
	extra_keys.sort()
	for extra_key: String in extra_keys:
		var duration_ns: int = int(p_timings_ns[extra_key])
		if duration_ns < 0:
			continue
		has_overlapping = true
		rows.append(
				{
					"key": extra_key,
					"label": humanize_phase_key(extra_key),
					"duration_ns": duration_ns,
					"overlapping": true,
				}
		)
	return {
		"available": not rows.is_empty(),
		"rows": rows,
		"has_overlapping_phases": has_overlapping,
	}


## Converts a snake_case CLI timing key into a readable phase title.
static func humanize_phase_key(p_key: String) -> String:
	var cleaned: String = p_key.strip_edges().replace("_", " ")
	if cleaned.is_empty():
		return "Phase"
	return cleaned.substr(0, 1).to_upper() + cleaned.substr(1)


## Classifies a terminal run into its canonical machine status key and human display badge.
static func classify_terminal_status(
		p_bridge_state: int,
		p_terminal_status: String,
		p_message: String,
		p_scope_kind: String,
		p_is_empty: bool,
		p_is_stale: bool,
		p_has_strict_policy_failure: bool,
		p_failed_count: int,
		p_errored_count: int,
		p_not_executed_count: int
) -> Dictionary[String, Variant]:
	var lower_message: String = p_message.to_lower()
	if p_bridge_state == JsonlStreamParser.BridgeState.INCOMPLETE:
		return { "key": "incomplete", "label": "Incomplete", "tone": "warning" }
	if p_bridge_state == JsonlStreamParser.BridgeState.CANCELED or p_terminal_status == "canceled":
		return { "key": "canceled", "label": "Canceled", "tone": "warning" }
	if p_bridge_state == JsonlStreamParser.BridgeState.STALE or p_is_stale:
		return { "key": "stale", "label": "Stale", "tone": "warning" }
	if (
			p_bridge_state == JsonlStreamParser.BridgeState.EMPTY
			or p_is_empty
			or p_terminal_status == "empty"
	):
		if p_scope_kind == "affected" or lower_message.contains("affected"):
			return { "key": "empty_affected", "label": "Empty affected", "tone": "muted" }
		return { "key": "empty", "label": "Empty", "tone": "muted" }
	if (
			p_bridge_state == JsonlStreamParser.BridgeState.STRICT_FAILED
			or p_terminal_status == "strict_fail"
			or (
					p_has_strict_policy_failure
					and p_failed_count == 0
					and p_errored_count == 0
					and p_not_executed_count == 0
			)
	):
		return { "key": "strict_violation", "label": "Strict policy failed", "tone": "error" }
	if p_bridge_state == JsonlStreamParser.BridgeState.ERROR or p_terminal_status == "error":
		return { "key": "error", "label": "Error", "tone": "error" }
	if (
			p_bridge_state == JsonlStreamParser.BridgeState.FAILED
			or p_terminal_status == "fail"
			or p_failed_count > 0
			or p_errored_count > 0
			or p_not_executed_count > 0
	):
		return { "key": "fail", "label": "Failed", "tone": "error" }
	return { "key": "pass", "label": "Passed", "tone": "success" }


## Returns top N executed test cases sorted strictly numerically descending by `duration_ns`.
static func sort_slowest_cases(p_cases: Array[Dictionary], p_limit: int = 5) -> Array[Dictionary]:
	var executed: Array[Dictionary] = []
	for case_variant: Variant in p_cases:
		var case_entry: Dictionary[String, Variant] = Framing.to_string_dict(case_variant)
		var status: String = str(case_entry.get("status", "unrun"))
		if (
				status == "not_executed"
				or status == "unrun"
				or status == "pending"
				or status == "canceled"
				or status == "skip"
				or status == "todo"
		):
			continue
		var duration_ns: int = int(case_entry.get("duration_ns", 0))
		if duration_ns <= 0:
			continue
		executed.append(case_entry)
	executed.sort_custom(
			func(p_left: Variant, p_right: Variant) -> bool:
				var left_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(p_left)
				var right_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(p_right)
				var left_duration: int = int(left_dictionary.get("duration_ns", 0))
				var right_duration: int = int(right_dictionary.get("duration_ns", 0))
				if left_duration != right_duration:
					return left_duration > right_duration
				return str(left_dictionary.get("id", "")) < str(right_dictionary.get("id", ""))
	)
	var limit: int = maxi(0, p_limit)
	if limit > 0 and executed.size() > limit:
		return executed.slice(0, limit)
	return executed


## Builds the compact left-rail subtitle for one frozen run snapshot.
static func format_rail_subtitle(p_run: Dictionary[String, Variant]) -> String:
	var status_key: String = str(p_run.get("status_key", "pass"))
	var selected: int = int(p_run.get("selected", 0))
	var executed: int = int(p_run.get("executed", 0))
	var has_elapsed: bool = bool(p_run.get("has_elapsed", false))
	var elapsed_text: String = format_precise_duration_ns(
			int(p_run.get("elapsed_ns", -1))
	) if has_elapsed else UNAVAILABLE_TIMING_LABEL
	var count_label: String = "%d test%s" % [selected, "" if selected == 1 else "s"]
	match status_key:
		"empty_affected":
			return "0 tests  ·  Empty affected"
		"empty":
			return "0 tests  ·  Empty"
		"canceled":
			return "Canceled  ·  %d/%d" % [executed, selected] if selected > 0 else "Canceled"
		"incomplete":
			return "Incomplete  ·  %d/%d" % [executed, selected] if selected > 0 else "Incomplete"
		"strict_violation":
			return "%s  ·  Strict failed" % count_label
		"stale":
			return "Stale  ·  %s" % count_label
		"error":
			return "Error  ·  %s" % elapsed_text
	return "%s  ·  %s" % [count_label, elapsed_text]


## Formats a suite breadcrumb display string for one case entry (`Suite / Nested` or file name).
static func format_case_suite_display(p_case_entry: Dictionary[String, Variant]) -> String:
	var suites: Array[Variant] = Framing.array_field(p_case_entry, "suites")
	if not suites.is_empty():
		var names: PackedStringArray = PackedStringArray()
		for suite_variant: Variant in suites:
			if typeof(suite_variant) == TYPE_DICTIONARY:
				var suite_name: String = str(
						Framing.to_string_dict(suite_variant).get("name", "")
				).strip_edges()
				if not suite_name.is_empty():
					names.append(suite_name)
		if not names.is_empty():
			return " / ".join(names)
	var explicit_display: String = str(p_case_entry.get("suite_display", "")).strip_edges()
	if not explicit_display.is_empty():
		return explicit_display
	var file_path: String = str(p_case_entry.get("file", "")).strip_edges()
	if not file_path.is_empty():
		return file_path.get_file()
	return "—"


## Truncates a UTF-8 string cleanly at `p_max_bytes`, appending a marker when truncated.
static func truncate_utf8_bytes(p_text: String, p_max_bytes: int) -> Dictionary[String, Variant]:
	var limit: int = maxi(0, p_max_bytes)
	var raw_bytes: PackedByteArray = p_text.to_utf8_buffer()
	if raw_bytes.size() <= limit:
		return { "text": p_text, "bytes": raw_bytes.size(), "truncated": false }
	if limit == 0:
		return { "text": "", "bytes": 0, "truncated": true }
	var marker: String = "\n... [truncated]"
	var marker_bytes: int = marker.to_utf8_buffer().size()
	var keep_bytes: int = maxi(0, limit - marker_bytes)
	if keep_bytes == 0:
		return {
			"text": marker.strip_edges(),
			"bytes": marker.strip_edges().to_utf8_buffer().size(),
			"truncated": true,
		}
	var cut: int = mini(keep_bytes, raw_bytes.size())
	while cut > 0 and raw_bytes[cut] & 0xc0 == 0x80:
		cut -= 1
	var kept: String = raw_bytes.slice(0, cut).get_string_from_utf8() + marker
	return { "text": kept, "bytes": kept.to_utf8_buffer().size(), "truncated": true }


## Bounds an array of `{text, stream}` output entries to `p_max_bytes` UTF-8 bytes.
static func bound_output_entries(
		p_entries: Array[Variant],
		p_max_bytes: int
) -> Dictionary[String, Variant]:
	var bounded: Array[Dictionary] = []
	var remaining: int = maxi(0, p_max_bytes)
	var used_bytes: int = 0
	var truncated: bool = false
	for entry_variant: Variant in p_entries:
		if typeof(entry_variant) != TYPE_DICTIONARY:
			continue
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		var text: String = str(entry.get("text", ""))
		var stream: String = str(entry.get("stream", "stdout"))
		if remaining <= 0:
			truncated = true
			break
		var clipped: Dictionary[String, Variant] = truncate_utf8_bytes(text, remaining)
		var clipped_text: String = str(clipped["text"])
		var clipped_bytes: int = int(clipped["bytes"])
		bounded.append({ "text": clipped_text, "stream": stream })
		used_bytes += clipped_bytes
		remaining -= clipped_bytes
		if bool(clipped["truncated"]):
			truncated = true
			break
	return { "entries": bounded, "bytes": used_bytes, "truncated": truncated }


## Returns whether `p_run` carries a runnable target selection eligible for `Rerun selection`.
static func is_run_rerunnable(p_run: Dictionary[String, Variant]) -> bool:
	if p_run.is_empty():
		return false
	var status_key: String = str(p_run.get("status_key", ""))
	if status_key == "empty_affected":
		return false
	var scope_kind: String = str(p_run.get("scope_kind", TestResultStore.SCOPE_ALL))
	var selectors: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run, "selector_arguments")
	)
	var extra_arguments: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run, "extra_arguments")
	)
	var selected_case_ids: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run, "selected_case_ids")
	)
	if status_key == "empty":
		return (
				not selectors.is_empty()
				or not extra_arguments.is_empty()
				or not selected_case_ids.is_empty()
		)
	match scope_kind:
		TestResultStore.SCOPE_ALL:
			return true
		TestResultStore.SCOPE_FILE:
			return (
					not str(p_run.get("target_file", "")).strip_edges().is_empty()
					or not selectors.is_empty()
			)
		TestResultStore.SCOPE_DIRECTORY:
			return (
					not str(p_run.get("directory_path", "")).strip_edges().is_empty()
					or not selectors.is_empty()
			)
		TestResultStore.SCOPE_SUITE:
			return (
					not str(p_run.get("suite_id", "")).strip_edges().is_empty()
					or not extra_arguments.is_empty()
			)
		_:
			return (
					not selected_case_ids.is_empty()
					or not selectors.is_empty()
					or not extra_arguments.is_empty()
			)


## Computes a deterministic UTF-8 byte-size estimate for an immutable frozen run snapshot.
static func estimate_snapshot_bytes(p_snapshot: Dictionary[String, Variant]) -> int:
	return JSON.stringify(p_snapshot).to_utf8_buffer().size()


## Formats the concise human-readable toolbar progress or outcome summary for a live test run.
static func format_toolbar_run_summary(
		p_run_state: int,
		p_cancel_pending: bool,
		p_selected_count: int,
		p_cases_started: int,
		p_cases_finished: int,
		p_passed_count: int,
		p_failed_count: int,
		p_last_status_message: String
) -> String:
	var summary: String = "No runs yet"
	match p_run_state:
		JsonlStreamParser.BridgeState.RUNNING:
			if p_cancel_pending:
				return "Stopping run..."
			var progress: String = "Starting run..."
			if p_selected_count > 0:
				progress = "Running %d / %d" % [p_cases_finished, p_selected_count]
			elif p_cases_started > 0:
				progress = "Running %d (%d done)" % [p_cases_started, p_cases_finished]
			if p_passed_count > 0 or p_failed_count > 0:
				progress += "  ·  %d passed" % p_passed_count
				if p_failed_count > 0:
					progress += "  ·  %d failed" % p_failed_count
			return progress
		JsonlStreamParser.BridgeState.PASSED:
			summary = "%d passed" % p_passed_count
		JsonlStreamParser.BridgeState.EMPTY:
			summary = (
					p_last_status_message if not p_last_status_message.is_empty()
					else "0 tests selected"
			)
		JsonlStreamParser.BridgeState.FAILED:
			summary = "%d failed  ·  %d passed" % [p_failed_count, p_passed_count]
		JsonlStreamParser.BridgeState.STRICT_FAILED:
			summary = (
					p_last_status_message if not p_last_status_message.is_empty()
					else "Strict policy failed"
			)
		JsonlStreamParser.BridgeState.STALE:
			summary = "Stale generation — re-run tests"
		JsonlStreamParser.BridgeState.CANCELED:
			summary = "Run canceled"
		JsonlStreamParser.BridgeState.INCOMPLETE:
			summary = "Incomplete stream"
		JsonlStreamParser.BridgeState.ERROR:
			summary = (
					p_last_status_message if not p_last_status_message.is_empty()
					else "CLI execution error"
			)
	return summary
