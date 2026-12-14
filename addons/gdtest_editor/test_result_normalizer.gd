## Pure normalization and classification helpers for test results and run diagnostics.
@tool
extends RefCounted

## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")


## Returns whether `p_status` represents a terminal case outcome.
static func is_terminal_status(p_status: String) -> bool:
	return (
			p_status == "pass"
			or p_status == "fail"
			or p_status == "skip"
			or p_status == "todo"
			or p_status == "void"
			or p_status == "error"
			or p_status == "canceled"
			or p_status == "stale"
	)


## Normalizes a project-relative path by stripping `res://` and `./` prefixes.
static func normalize_relative_path(p_raw: String) -> String:
	var cleaned: String = p_raw.strip_edges().replace("\\", "/")
	if cleaned.begins_with("res://"):
		cleaned = cleaned.substr(6)
	return cleaned.trim_prefix("./")


## Converts an array of variants into a `PackedStringArray`.
static func to_string_array(p_items: Array[Variant]) -> PackedStringArray:
	var result: PackedStringArray = PackedStringArray()
	for item: Variant in p_items:
		result.append(str(item))
	return result


## Creates a blank case entry dictionary with all required typed fields.
static func make_blank_case(
		p_case_id: String,
		p_name: String,
		p_file: String,
		p_line: int,
		p_column: int
) -> Dictionary[String, Variant]:
	return {
		"id": p_case_id,
		"name": p_name,
		"file": p_file,
		"line": p_line,
		"column": p_column,
		"method_name": "",
		"parameter_name": "",
		"is_only": false,
		"suites": [] as Array[Dictionary],
		"tags": PackedStringArray(),
		"status": "unrun",
		"is_prior": false,
		"last_run_request_id": "",
		"duration_ns": 0,
		"assertions": 0,
		"message": "",
		"messages": PackedStringArray(),
		"failures": [] as Array[Dictionary],
		"warnings": [] as Array[Dictionary],
		"output": [] as Array[Dictionary],
		"outcomes": [] as Array[Dictionary],
	}


## Normalizes an `assertion_failed` event payload into a display-ready failure dictionary.
static func normalize_failure(p_record: Dictionary[String, Variant]) -> Dictionary[String, Variant]:
	var has_expected: bool = p_record.has("expected") and p_record["expected"] != null
	var has_actual: bool = p_record.has("actual") and p_record["actual"] != null
	var expected_display: String = Framing.format_wire_value(
			p_record["expected"]
	) if has_expected else ""
	var actual_display: String = Framing.format_wire_value(p_record["actual"]) if has_actual else ""
	return {
		"assertion": str(p_record.get("assertion", "")),
		"message": str(p_record.get("message", "Assertion failed")),
		"location": Framing.to_string_dict(p_record.get("location")),
		"has_expected": has_expected,
		"has_actual": has_actual,
		"expected_display": expected_display,
		"actual_display": actual_display,
	}


## Normalizes an array of raw warning variants into display-ready warning dictionaries.
static func normalize_warnings(p_items: Array[Variant]) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for warning_variant: Variant in p_items:
		if typeof(warning_variant) != TYPE_DICTIONARY:
			continue
		var warning_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(
				warning_variant
		)
		result.append(
				{
					"assertion": str(warning_dictionary.get("assertion", "warning")),
					"message": str(warning_dictionary.get("message", "")),
					"location": Framing.to_string_dict(warning_dictionary.get("location")),
				}
		)
	return result


## Normalizes an array of raw captured output variants into `{text, stream}` dictionaries.
static func normalize_outputs(p_items: Array[Variant]) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for output_variant: Variant in p_items:
		if typeof(output_variant) == TYPE_DICTIONARY:
			result.append(normalize_output(Framing.to_string_dict(output_variant)))
	return result


## Normalizes a captured `output` event payload into `{text, stream}`.
static func normalize_output(p_record: Dictionary[String, Variant]) -> Dictionary[String, Variant]:
	var text: String = str(p_record.get("message", ""))
	var metadata: Dictionary[String, Variant] = Framing.to_string_dict(p_record.get("metadata"))
	if text.is_empty() and metadata.has("text"):
		text = str(metadata["text"])
	return { "text": text, "stream": str(metadata.get("stream", "stdout")) }


## Normalizes a discovery or runner diagnostic dictionary with default code and location.
static func normalize_diagnostic(
		p_record: Dictionary[String, Variant],
		p_default_code: String
) -> Dictionary[String, Variant]:
	return {
		"code": str(p_record.get("code", p_default_code)),
		"message": str(p_record.get("message", "Diagnostic error")),
		"location": Framing.to_string_dict(p_record.get("location")),
	}


## Classifies a `worker_error` event into `"hook"`, `"discovery"`, or `"worker"` category.
static func classify_worker_error(
		p_event: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var code: String = str(p_event.get("name", ""))
	if code.is_empty():
		code = str(p_event.get("code", ""))
	var metadata: Dictionary[String, Variant] = Framing.to_string_dict(p_event.get("metadata"))
	if code.is_empty() and metadata.has("code"):
		code = str(metadata["code"])
	if code.is_empty():
		code = "worker.error"
	var message: String = str(p_event.get("message", "Worker error"))
	var assertion: String = str(p_event.get("assertion", ""))
	var test_id: String = str(p_event.get("test_id", ""))
	var location: Dictionary[String, Variant] = Framing.to_string_dict(p_event.get("location"))
	var lower_message: String = message.to_lower()
	var lower_code: String = code.to_lower()
	var category: String = "worker"
	if (
			lower_code == "worker.framework"
			or assertion == "framework"
			or lower_code.contains("hook")
			or lower_message.contains("before_all")
			or lower_message.contains("after_all")
			or lower_message.contains("before_each")
			or lower_message.contains("after_each")
			or lower_message.contains("before_case")
			or lower_message.contains("after_case")
	):
		category = "hook"
	elif (
			lower_code == "worker.discovery"
			or lower_code == "worker.script_load"
			or lower_code == "worker.invalid_test"
			or lower_code.begins_with("discovery.")
			or lower_code.begins_with("selection.")
			or lower_code.begins_with("config.")
	):
		category = "discovery"
	var focus_error: String = ""
	if lower_message.contains("only_mode") or lower_message.contains("focused"):
		focus_error = message
	return {
		"category": category,
		"focus_error": focus_error,
		"entry": {
			"code": code,
			"message": message,
			"location": location,
			"test_id": test_id,
			"assertion": assertion,
		},
	}


## Appends a diagnostic dictionary to `p_list` unless an identical code/message/location exists.
static func append_unique_diagnostic(
		p_list: Array[Dictionary],
		p_item: Dictionary[String, Variant]
) -> void:
	var item_code: String = str(p_item.get("code", ""))
	var item_message: String = str(p_item.get("message", ""))
	var item_location: Dictionary[String, Variant] = Framing.to_string_dict(p_item.get("location"))
	var item_file: String = str(item_location.get("file", ""))
	var item_line: int = int(item_location.get("line", 0))
	for index: int in range(p_list.size()):
		var existing: Dictionary[String, Variant] = Framing.to_string_dict(p_list[index])
		if (
				str(existing.get("code", "")) != item_code
				or str(existing.get("message", "")) != item_message
		):
			continue
		var existing_location: Dictionary[String, Variant] = Framing.to_string_dict(
				existing.get("location")
		)
		var existing_file: String = str(existing_location.get("file", ""))
		var existing_line: int = int(existing_location.get("line", 0))
		if item_file.is_empty():
			return
		if existing_file.is_empty():
			existing["location"] = {
				"file": item_file,
				"line": item_line,
				"column": int(item_location.get("column", 0)),
			}
			p_list[index] = existing
			return
		if existing_file == item_file and existing_line == item_line:
			return
	p_list.append(p_item)


## Truncates multi-line plain text safely for collapsed output previews.
static func truncate_plain_text(
		p_full_text: String,
		p_max_lines: int,
		p_max_characters: int
) -> String:
	var lines: PackedStringArray = p_full_text.split("\n")
	var kept_lines: PackedStringArray = PackedStringArray()
	var limit: int = mini(p_max_lines, lines.size())
	for index: int in range(limit):
		kept_lines.append(lines[index])
	var joined: String = "\n".join(kept_lines)
	if joined.length() > p_max_characters:
		joined = joined.left(p_max_characters)
	return joined + "\n..."
