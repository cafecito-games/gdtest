## Pure UTF-8 validation, JSON nesting checks, and typed dictionary helpers for stream parsing.
@tool
extends RefCounted


## Converts an untyped Godot Dictionary (e.g. from `JSON.parse`) to `Dictionary[String, Variant]`.
static func to_string_dict(p_value: Variant) -> Dictionary[String, Variant]:
	var result: Dictionary[String, Variant] = {}
	if typeof(p_value) != TYPE_DICTIONARY:
		return result
	for raw_key: Variant in p_value.keys():
		result[str(raw_key)] = p_value[raw_key]
	return result


## Returns a shallow typed copy of a `Dictionary[String, Variant]`.
static func clone_dict(p_source: Dictionary[String, Variant]) -> Dictionary[String, Variant]:
	var copy: Dictionary[String, Variant] = {}
	for key: String in p_source.keys():
		var value: Variant = p_source[key]
		if typeof(value) == TYPE_DICTIONARY:
			copy[key] = to_string_dict(value)
		elif typeof(value) == TYPE_ARRAY:
			copy[key] = to_variant_array(value)
		else:
			copy[key] = value
	return copy


## Converts an untyped Array or PackedStringArray variant into a typed `Array[Variant]`.
static func to_variant_array(p_value: Variant) -> Array[Variant]:
	var result: Array[Variant] = []
	var value_type: int = typeof(p_value)
	if value_type != TYPE_ARRAY and value_type != TYPE_PACKED_STRING_ARRAY:
		return result
	for item: Variant in p_value:
		result.append(item)
	return result


## Reads an array field from a typed dictionary as `Array[Variant]`.
static func array_field(p_dictionary: Dictionary[String, Variant], p_key: String) -> Array[Variant]:
	if not p_dictionary.has(p_key):
		return []
	return to_variant_array(p_dictionary[p_key])


## Trims leading and trailing ASCII whitespace bytes without decoding UTF-8.
static func trim_ascii_whitespace(p_bytes: PackedByteArray) -> PackedByteArray:
	var length: int = p_bytes.size()
	var start_index: int = 0
	while start_index < length and is_ascii_space(p_bytes[start_index]):
		start_index += 1
	var end_index: int = length
	while end_index > start_index and is_ascii_space(p_bytes[end_index - 1]):
		end_index -= 1
	var result: PackedByteArray = PackedByteArray()
	if start_index == 0 and end_index == length:
		result = p_bytes
	elif start_index < end_index:
		result = p_bytes.slice(start_index, end_index)
	return result


## Returns whether `p_byte` is an ASCII space, tab, carriage return, or newline.
static func is_ascii_space(p_byte: int) -> bool:
	return p_byte == 32 or p_byte == 9 or p_byte == 10 or p_byte == 13


## Measures maximum JSON object/array nesting depth, stopping early once `p_limit` is exceeded.
static func measure_json_nesting(p_bytes: PackedByteArray, p_limit: int) -> int:
	var depth: int = 0
	var maximum: int = 0
	var in_string: bool = false
	var escaped: bool = false
	for index: int in range(p_bytes.size()):
		var current: int = p_bytes[index]
		if in_string:
			if escaped:
				escaped = false
				continue
			if current == 92:
				escaped = true
				continue
			if current == 34:
				in_string = false
			continue
		if current == 34:
			in_string = true
		elif current == 123 or current == 91:
			depth += 1
			if depth > maximum:
				maximum = depth
			if maximum > p_limit:
				return maximum
		elif current == 125 or current == 93:
			depth -= 1
	return maximum


## Validates strict RFC 3629 UTF-8 byte sequences before decoding strings in Godot.
static func is_valid_utf8(p_bytes: PackedByteArray) -> bool:
	var index: int = 0
	var total: int = p_bytes.size()
	while index < total:
		var lead: int = p_bytes[index]
		if lead < 0x80:
			index += 1
			continue
		var step: int = _utf8_sequence_length(p_bytes, index, total)
		if step <= 0:
			return false
		index += step
	return true


## Strips truncated leading UTF-8 continuation bytes from a bounded stderr tail window.
static func sanitize_utf8_tail(p_bytes: PackedByteArray) -> PackedByteArray:
	var start_index: int = 0
	var total: int = p_bytes.size()
	while start_index < total and p_bytes[start_index] & 0xc0 == 0x80:
		start_index += 1
	var candidate: PackedByteArray = p_bytes if start_index == 0 else p_bytes.slice(
			start_index,
			total
	)
	if is_valid_utf8(candidate):
		return candidate
	var clean: PackedByteArray = PackedByteArray()
	for index: int in range(candidate.size()):
		var value: int = candidate[index]
		if value >= 0x20 and value <= 0x7e or value == 9 or value == 10 or value == 13:
			clean.append(value)
		else:
			clean.append(63)
	return clean


static func _utf8_sequence_length(p_bytes: PackedByteArray, p_index: int, p_total: int) -> int:
	var lead: int = p_bytes[p_index]
	var length: int = 0
	if lead >= 0xc2 and lead <= 0xdf:
		if p_index + 1 < p_total and p_bytes[p_index + 1] & 0xc0 == 0x80:
			length = 2
	elif lead >= 0xe0 and lead <= 0xef:
		if p_index + 2 < p_total:
			var second_byte: int = p_bytes[p_index + 1]
			var third_byte: int = p_bytes[p_index + 2]
			var valid_range: bool = (
					second_byte & 0xc0 == 0x80
					and third_byte & 0xc0 == 0x80
					and not (lead == 0xe0 and second_byte < 0xa0)
					and not (lead == 0xed and second_byte >= 0xa0)
			)
			if valid_range:
				length = 3
	elif lead >= 0xf0 and lead <= 0xf4:
		if p_index + 3 < p_total:
			var second_byte: int = p_bytes[p_index + 1]
			var third_byte: int = p_bytes[p_index + 2]
			var fourth_byte: int = p_bytes[p_index + 3]
			var valid_four: bool = (
					second_byte & 0xc0 == 0x80
					and third_byte & 0xc0 == 0x80
					and fourth_byte & 0xc0 == 0x80
					and not (lead == 0xf0 and second_byte < 0x90)
					and not (lead == 0xf4 and second_byte >= 0x90)
			)
			if valid_four:
				length = 4
	return length


## Validates a single-document `list`, `bench --list`, `profiles`, or `config` JSON record.
static func validate_document_record(
		p_record: Dictionary[String, Variant],
		p_already_completed: bool,
		p_require_files_array: bool,
		p_require_profiles_array: bool = false,
		p_require_benchmark_defaults: bool = false
) -> String:
	var problem: String = ""
	if p_already_completed:
		problem = "unexpected extra JSON record after document completion"
	elif not p_record.has("schema_version") or not p_record.has("status"):
		problem = "JSON document missing required schema_version or status"
	elif int(p_record.get("schema_version", 0)) != 1:
		problem = "unsupported JSON document schema_version %d" % int(
				p_record.get("schema_version", 0)
		)
	else:
		var document_status: String = str(p_record.get("status", ""))
		if document_status != "ok" and document_status != "error":
			problem = "unexpected JSON document status '%s'" % document_status
		elif p_require_files_array and document_status == "ok":
			if typeof(p_record.get("files")) != TYPE_ARRAY:
				problem = "list document missing files array"
			elif (
					p_require_benchmark_defaults
					and typeof(p_record.get("defaults")) != TYPE_DICTIONARY
			):
				problem = "benchmark list document missing defaults object"
		elif p_require_profiles_array and document_status == "ok":
			if typeof(p_record.get("profiles")) != TYPE_ARRAY:
				problem = "profiles document missing profiles array"
	return problem


## Validates an authoritative terminal `summary` JSONL record against fail-closed rules.
static func validate_run_summary(p_record: Dictionary[String, Variant]) -> String:
	var problem: String = ""
	if not bool(p_record.get("completed", false)):
		problem = "terminal summary record does not assert completed=true"
	elif typeof(p_record.get("summary")) != TYPE_DICTIONARY:
		problem = "terminal summary record missing nested summary object"
	else:
		var nested: Dictionary[String, Variant] = to_string_dict(p_record.get("summary"))
		var summary_status: String = str(p_record.get("status", ""))
		var summary_exit_code: int = int(p_record.get("exit_code", -1))
		problem = _validate_run_status_and_exit(p_record, nested, summary_status, summary_exit_code)
	return problem


static func _validate_run_status_and_exit(
		p_record: Dictionary[String, Variant],
		p_nested: Dictionary[String, Variant],
		p_status: String,
		p_exit_code: int
) -> String:
	var problem: String = ""
	match p_status:
		"pass", "empty":
			if p_exit_code != 0:
				problem = "terminal status '%s' conflicts with exit_code %d" % [
					p_status,
					p_exit_code,
				]
			elif (
					int(p_nested.get("failed", 0)) > 0
					or int(p_nested.get("errored", 0)) > 0
					or not array_field(p_nested, "not_executed").is_empty()
					or not array_field(p_nested, "infrastructure").is_empty()
					or not array_field(p_nested, "policy_failures").is_empty()
			):
				problem = "terminal status '%s' conflicts with recorded failures" % p_status
		"fail":
			if p_exit_code != 1:
				problem = "terminal status 'fail' conflicts with exit_code %d" % p_exit_code
		"strict_fail":
			if p_exit_code != 1:
				problem = "terminal status 'strict_fail' conflicts with exit_code %d" % p_exit_code
			elif (
					array_field(p_record, "strict_violations").is_empty()
					and array_field(p_nested, "policy_failures").is_empty()
			):
				problem = "strict_fail terminal record must include strict policy violations"
		"error":
			if p_exit_code != 2:
				problem = "terminal status 'error' conflicts with exit_code %d" % p_exit_code
		"canceled":
			if p_exit_code != 130:
				problem = "terminal status 'canceled' conflicts with exit_code %d" % p_exit_code
		_:
			problem = "unknown terminal summary status '%s'" % p_status
	return problem


## Validates an authoritative terminal `watch_finished` JSONL record.
static func validate_watch_finished(p_record: Dictionary[String, Variant]) -> String:
	var watch_status: String = str(p_record.get("status", ""))
	var watch_exit_code: int = int(p_record.get("exit_code", -1))
	var valid_cancel: bool = watch_status == "canceled" and watch_exit_code == 130
	var valid_error: bool = watch_status == "error" and watch_exit_code == 2
	if bool(p_record.get("completed", false)) and (valid_cancel or valid_error):
		return ""
	return "watch_finished status '%s' conflicts with completed/exit_code %d" % [
		watch_status,
		watch_exit_code,
	]


## Returns whether a terminal run summary represents a strict-policy failure without case errors.
static func is_strict_policy_failure(
		p_record: Dictionary[String, Variant],
		p_nested_summary: Dictionary[String, Variant],
		p_exit_code: int
) -> bool:
	if str(p_record.get("status", "")) == "strict_fail":
		return true
	var has_violations: bool = (
			not array_field(p_record, "strict_violations").is_empty()
			or not array_field(p_nested_summary, "policy_failures").is_empty()
	)
	return (
			p_exit_code == 1
			and int(p_nested_summary.get("failed", 0)) == 0
			and int(p_nested_summary.get("errored", 0)) == 0
			and array_field(p_nested_summary, "not_executed").is_empty()
			and has_violations
	)


## Validates an authoritative terminal `benchmark_results` JSONL record.
static func validate_benchmark_results(p_record: Dictionary[String, Variant]) -> String:
	var problem: String = ""
	if not bool(p_record.get("completed", false)):
		problem = "terminal benchmark_results record does not assert completed=true"
	else:
		var benchmark_status: String = str(p_record.get("status", ""))
		var benchmark_exit_code: int = int(p_record.get("exit_code", -1))
		match benchmark_status:
			"pass", "empty":
				if benchmark_exit_code != 0:
					problem = "benchmark status '%s' conflicts with exit_code %d" % [
						benchmark_status,
						benchmark_exit_code,
					]
				elif typeof(p_record.get("results")) != TYPE_DICTIONARY:
					problem = "benchmark_results record missing results payload"
				else:
					var results_dictionary: Dictionary[String, Variant] = to_string_dict(
							p_record.get("results")
					)
					if int(results_dictionary.get("schema_version", 0)) != 1:
						problem = "benchmark results schema_version mismatch"
			"error":
				if benchmark_exit_code != 2:
					problem = (
							"benchmark status 'error' conflicts with exit_code %d"
							% benchmark_exit_code
					)
			"canceled":
				if benchmark_exit_code != 130:
					problem = (
							"benchmark status 'canceled' conflicts with exit_code %d"
							% benchmark_exit_code
					)
			_:
				problem = "unknown benchmark terminal status '%s'" % benchmark_status
	return problem


## Extracts the primary error message from a `list` or `config` error JSON document.
static func extract_document_error_message(p_document: Dictionary[String, Variant]) -> String:
	var diagnostics_array: Array[Variant] = array_field(p_document, "diagnostics")
	if not diagnostics_array.is_empty() and typeof(diagnostics_array[0]) == TYPE_DICTIONARY:
		var first_diagnostic: Dictionary[String, Variant] = to_string_dict(diagnostics_array[0])
		var message: String = str(first_diagnostic.get("message", ""))
		if not message.is_empty():
			return message
	return "gdtest command returned an error document"


## Returns whether `p_record_type` is a valid execution event emitted by `run` or `watch`.
static func is_run_event_type(p_record_type: String) -> bool:
	return (
			p_record_type == "worker_ready"
			or p_record_type == "run_started"
			or p_record_type == "suite_started"
			or p_record_type == "case_started"
			or p_record_type == "assertion_failed"
			or p_record_type == "case_warning"
			or p_record_type == "output"
			or p_record_type == "case_finished"
			or p_record_type == "suite_finished"
			or p_record_type == "run_finished"
			or p_record_type == "worker_tainted"
			or p_record_type == "worker_error"
	)


## Returns whether `p_record_type` is a valid execution event emitted by `bench`.
static func is_benchmark_event_type(p_record_type: String) -> bool:
	return (
			p_record_type == "benchmark_run_started"
			or p_record_type == "benchmark_started"
			or p_record_type == "benchmark_sample_started"
			or p_record_type == "benchmark_sample"
			or p_record_type == "benchmark_finished"
			or p_record_type == "benchmark_run_finished"
			or p_record_type == "benchmark_worker_error"
	)


## Decodes a trimmed JSONL line into `{ok, record, code, message, incomplete}`.
static func decode_json_object(
		p_trimmed_bytes: PackedByteArray,
		p_unterminated: bool,
		p_max_json_nesting: int
) -> Dictionary[String, Variant]:
	if not is_valid_utf8(p_trimmed_bytes):
		return {
			"ok": false,
			"record": {},
			"code": "stream.truncated_record" if p_unterminated else "stream.invalid_utf8",
			"message": "stream record contains invalid UTF-8 bytes",
			"incomplete": p_unterminated,
		}
	var nesting_depth: int = measure_json_nesting(p_trimmed_bytes, p_max_json_nesting)
	if nesting_depth > p_max_json_nesting:
		return {
			"ok": false,
			"record": {},
			"code": "stream.nesting_exceeded",
			"message": "stream record JSON nesting exceeds maximum %d" % p_max_json_nesting,
			"incomplete": false,
		}
	var json_parser: JSON = JSON.new()
	if json_parser.parse(p_trimmed_bytes.get_string_from_utf8()) != OK:
		return {
			"ok": false,
			"record": {},
			"code": "stream.truncated_record" if p_unterminated else "stream.malformed_record",
			"message": "JSONL decode error: %s" % json_parser.get_error_message(),
			"incomplete": p_unterminated,
		}
	if typeof(json_parser.data) != TYPE_DICTIONARY:
		return {
			"ok": false,
			"record": {},
			"code": "stream.malformed_record",
			"message": "stream record must be a JSON object",
			"incomplete": false,
		}
	return {
		"ok": true,
		"record": to_string_dict(json_parser.data),
		"code": "",
		"message": "",
		"incomplete": false,
	}


## Appends `p_chunk` to `p_tail` while capping the retained window to `p_max_bytes`.
static func append_bounded_tail(
		p_tail: PackedByteArray,
		p_chunk: PackedByteArray,
		p_max_bytes: int
) -> Dictionary[String, Variant]:
	if p_chunk.size() >= p_max_bytes:
		var was_truncated: bool = p_chunk.size() > p_max_bytes or not p_tail.is_empty()
		return {
			"tail": p_chunk.slice(p_chunk.size() - p_max_bytes, p_chunk.size()),
			"truncated": was_truncated,
		}
	var combined_size: int = p_tail.size() + p_chunk.size()
	if combined_size <= p_max_bytes:
		var grown: PackedByteArray = p_tail
		grown.append_array(p_chunk)
		return { "tail": grown, "truncated": false }
	var overflow: int = combined_size - p_max_bytes
	var next_tail: PackedByteArray = PackedByteArray()
	if overflow >= p_tail.size():
		next_tail = p_chunk.slice(overflow - p_tail.size(), p_chunk.size())
	else:
		next_tail = p_tail.slice(overflow, p_tail.size())
		next_tail.append_array(p_chunk)
	return { "tail": next_tail, "truncated": true }


## Splits `p_chunk` into newline-delimited byte records within `p_max_bytes`.
static func extract_bounded_lines(
		p_pending: PackedByteArray,
		p_chunk: PackedByteArray,
		p_max_bytes: int
) -> Dictionary[String, Variant]:
	var lines: Array[PackedByteArray] = []
	var buffer: PackedByteArray = p_pending
	var chunk_size: int = p_chunk.size()
	var scan_start: int = 0
	for index: int in range(chunk_size):
		if p_chunk[index] == 10:
			var slice_length: int = index - scan_start
			if buffer.size() + slice_length + 1 > p_max_bytes:
				return { "lines": lines, "pending": PackedByteArray(), "overflow": true }
			if slice_length > 0:
				buffer.append_array(p_chunk.slice(scan_start, index))
			lines.append(buffer)
			buffer = PackedByteArray()
			scan_start = index + 1
	if scan_start < chunk_size:
		var trailing: PackedByteArray = p_chunk.slice(scan_start, chunk_size)
		if buffer.size() + trailing.size() > p_max_bytes:
			return { "lines": lines, "pending": PackedByteArray(), "overflow": true }
		buffer.append_array(trailing)
	return { "lines": lines, "pending": buffer, "overflow": false }


## Returns the human-readable status label for a `BridgeState` enum ordinal.
static func state_label_for_ordinal(p_state: int) -> String:
	var labels: PackedStringArray = PackedStringArray(
			[
				"Idle",
				"Running",
				"Passed",
				"Empty",
				"Failed",
				"Strict failed",
				"Stale",
				"Canceled",
				"Error",
				"Incomplete",
			]
	)
	if p_state >= 0 and p_state < labels.size():
		return labels[p_state]
	return "Idle"


## Maps a terminal run summary status string to its `BridgeState` ordinal.
static func state_for_run_status(p_status: String, p_is_stale: bool) -> int:
	var table: Dictionary[String, int] = {
		"pass": 2,
		"empty": 3,
		"fail": 4,
		"strict_fail": 5,
		"canceled": 7,
	}
	if table.has(p_status):
		return table[p_status]
	return 6 if p_is_stale else 8


## Maps a terminal benchmark status string to its `BridgeState` ordinal.
static func state_for_benchmark_status(p_status: String, p_is_stale: bool) -> int:
	var table: Dictionary[String, int] = { "pass": 2, "empty": 3, "canceled": 7 }
	if table.has(p_status):
		return table[p_status]
	return 6 if p_is_stale else 8


## Returns whether `p_record_type` is any benchmark stream event or terminal benchmark record.
static func is_any_benchmark_record_type(p_record_type: String) -> bool:
	return (
			is_benchmark_event_type(p_record_type)
			or p_record_type == "benchmark_results"
			or p_record_type == "benchmark_comparison"
	)


## Constructs a typed stream diagnostic dictionary for parser and bridge reporting.
static func build_diagnostic_entry(
		p_code: String,
		p_message: String,
		p_line: int,
		p_record_type: String,
		p_request_id: String,
		p_run_id: String
) -> Dictionary[String, Variant]:
	return {
		"code": p_code,
		"message": p_message,
		"line": p_line,
		"record_type": p_record_type,
		"request_id": p_request_id,
		"run_id": p_run_id,
	}


## Checks whether a terminal bridge state conflicts with a non-zero process exit code.
static func check_exit_code_mismatch(
		p_is_document: bool,
		p_state: int,
		p_process_exit_code: int
) -> Dictionary[String, Variant]:
	if p_process_exit_code <= 0:
		return {}
	if p_is_document and p_state == 2:
		return {
			"message": "Command returned ok document but exited with code %d" % p_process_exit_code,
			"state": 8,
		}
	if not p_is_document and (p_state == 2 or p_state == 3):
		return {
			"message": (
					"Terminal summary asserted success but process exited with code %d"
					% p_process_exit_code
			),
			"state": 9,
		}
	return {}


## Extracts a displayable terminal message from a `summary` record and its optional nested `error`.
static func extract_summary_message(p_record: Dictionary[String, Variant]) -> String:
	var message: String = str(p_record.get("message", ""))
	if message.is_empty() and typeof(p_record.get("error")) == TYPE_DICTIONARY:
		var error_dictionary: Dictionary[String, Variant] = to_string_dict(p_record.get("error"))
		message = str(error_dictionary.get("message", ""))
	return message


## Formats a backend-neutral wire value payload or raw JSON variant into plain display text.
static func format_wire_value(p_value: Variant) -> String:
	if p_value == null:
		return ""
	if typeof(p_value) == TYPE_DICTIONARY:
		var wire: Dictionary[String, Variant] = to_string_dict(p_value)
		var display_text: String = str(wire.get("display", ""))
		if not display_text.is_empty():
			return display_text
		if wire.has("value"):
			var raw_value: Variant = wire["value"]
			if typeof(raw_value) == TYPE_STRING:
				return str(raw_value)
			return JSON.stringify(raw_value)
		if wire.has("items") and typeof(wire["items"]) == TYPE_ARRAY:
			var parts: PackedStringArray = PackedStringArray()
			for item: Variant in to_variant_array(wire["items"]):
				parts.append(format_wire_value(item))
			return "[%s]" % ", ".join(parts)
		if wire.has("entries") and typeof(wire["entries"]) == TYPE_ARRAY:
			var entry_parts: PackedStringArray = PackedStringArray()
			for entry_variant: Variant in to_variant_array(wire["entries"]):
				var entry_dictionary: Dictionary[String, Variant] = to_string_dict(entry_variant)
				entry_parts.append(
						"%s: %s" % [
							format_wire_value(entry_dictionary.get("key")),
							format_wire_value(entry_dictionary.get("value")),
						]
				)
			return "{%s}" % ", ".join(entry_parts)
		return str(wire.get("type", ""))
	if typeof(p_value) == TYPE_STRING:
		return str(p_value)
	return JSON.stringify(p_value)


## Merges timing entries from `p_record` into `p_target` and returns elapsed ns (`-1` if absent).
static func merge_timings_record(
		p_target: Dictionary[String, Variant],
		p_record: Dictionary[String, Variant]
) -> int:
	var incoming: Dictionary[String, Variant] = to_string_dict(p_record.get("timings_ns"))
	for key: String in incoming.keys():
		var raw_value: Variant = incoming[key]
		var value_type: int = typeof(raw_value)
		if value_type == TYPE_INT or value_type == TYPE_FLOAT:
			p_target[key] = int(raw_value)
	return extract_elapsed_ns_from_timings(p_target)


## Extracts wall-clock elapsed nanoseconds from a `timings_ns` map, or `-1` when absent.
static func extract_elapsed_ns_from_timings(p_timings_ns: Dictionary[String, Variant]) -> int:
	if p_timings_ns.has("client_total"):
		var client_total: int = int(p_timings_ns["client_total"])
		if client_total >= 0:
			return client_total
	if p_timings_ns.has("daemon_total"):
		var daemon_total: int = int(p_timings_ns["daemon_total"])
		if daemon_total >= 0:
			return daemon_total
	if p_timings_ns.has("foreground_total"):
		var foreground_total: int = int(p_timings_ns["foreground_total"])
		if foreground_total >= 0:
			return foreground_total
	return -1


## Formats a nanosecond duration as a concise millisecond or second label.
static func format_duration_ns(p_duration_ns: int) -> String:
	if p_duration_ns <= 0:
		return "0 ms"
	if p_duration_ns < 1000000:
		return "< 1 ms"
	var milliseconds: float = float(p_duration_ns) / 1000000.0
	if milliseconds >= 10000.0:
		return "%.2f s" % (milliseconds / 1000.0)
	return "%d ms" % roundi(milliseconds)
