## Fail-closed under-cursor test target resolver backed strictly by proven discovery spans.
@tool
extends RefCounted

## Outcome classification returned when resolving the test case(s) under the editor caret.
enum ResolutionKind {
	SINGLE_CASE,
	SHARED_SITE,
	NO_MATCH,
	NON_TEST_FILE,
	NO_ACTIVE_SCRIPT,
	OUTSIDE_PROJECT,
	NO_DISCOVERY,
}

## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Pure normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")


## Converts Godot `CodeEdit.get_caret_line()` (0-based) into a 1-based source line number.
static func code_edit_caret_line_to_one_based(p_zero_based_line: int) -> int:
	if p_zero_based_line < 0:
		return 0
	return p_zero_based_line + 1


## Resolves the exact test case or shared registration site under a 1-based line without guessing.
static func resolve_at_line(
		p_project_root: String,
		p_raw_script_path: String,
		p_one_based_line: int,
		p_result_store: TestResultStore
) -> Dictionary[String, Variant]:
	var trimmed_path: String = p_raw_script_path.strip_edges()
	if trimmed_path.is_empty():
		return _result(
				ResolutionKind.NO_ACTIVE_SCRIPT,
				"",
				p_one_based_line,
				[],
				"No active GDScript file is open in ScriptEditor."
		)
	var validated_path: String = SourceLocationResolver.resolve_project_script_path(
			p_project_root,
			trimmed_path
	)
	if validated_path.is_empty():
		return _result(
				ResolutionKind.OUTSIDE_PROJECT,
				"",
				p_one_based_line,
				[],
				"Active script is outside the current project or unavailable."
		)
	if p_result_store == null or p_result_store.get_all_case_ids().is_empty():
		return _result(
				ResolutionKind.NO_DISCOVERY,
				validated_path,
				p_one_based_line,
				[],
				"Test discovery has not completed yet; refresh or run tests first."
		)
	if p_one_based_line < 1:
		return _result(
				ResolutionKind.NO_MATCH,
				validated_path,
				0,
				[],
				"Editor caret line is unavailable for %s." % validated_path
		)

	var file_cases: Array[Dictionary] = _collect_cases_for_script(p_result_store, validated_path)
	if file_cases.is_empty():
		return _result(
				ResolutionKind.NON_TEST_FILE,
				validated_path,
				p_one_based_line,
				[],
				"%s has no discovered test cases." % validated_path
		)

	var matched: Array[Dictionary] = []
	var narrowest_span_width: int = -1
	for raw_candidate: Variant in file_cases:
		var candidate: Dictionary[String, Variant] = Framing.to_string_dict(raw_candidate)
		var start_line: int = int(candidate["span_start"])
		var end_line: int = int(candidate["span_end"])
		if start_line < 1 or end_line < start_line:
			continue
		if p_one_based_line >= start_line and p_one_based_line <= end_line:
			var span_width: int = end_line - start_line
			if narrowest_span_width < 0 or span_width < narrowest_span_width:
				narrowest_span_width = span_width
				matched.clear()
				matched.append(candidate)
			elif span_width == narrowest_span_width:
				matched.append(candidate)

	if matched.is_empty():
		return _result(
				ResolutionKind.NO_MATCH,
				validated_path,
				p_one_based_line,
				[],
				"Line %d in %s is not inside a discovered test case." % [
					p_one_based_line,
					validated_path,
				]
		)
	if matched.size() == 1:
		var single: Dictionary[String, Variant] = Framing.to_string_dict(matched[0])
		return _result(ResolutionKind.SINGLE_CASE, validated_path, p_one_based_line, [single], "")
	return _result(
			ResolutionKind.SHARED_SITE,
			validated_path,
			p_one_based_line,
			matched,
			"%d test cases share %s:%d" % [matched.size(), validated_path, p_one_based_line]
	)


static func _collect_cases_for_script(
		p_result_store: TestResultStore,
		p_script_path: String
) -> Array[Dictionary]:
	var collected: Array[Dictionary] = []
	for case_id: String in p_result_store.get_all_case_ids():
		var entry: Dictionary[String, Variant] = p_result_store.get_case(case_id)
		var span: Dictionary[String, Variant] = _extract_proven_span(entry, p_script_path)
		if bool(span.get("matches_script", false)):
			collected.append(
					{
						"id": case_id,
						"name": str(entry.get("name", case_id)),
						"method_name": str(entry.get("method_name", "")),
						"parameter_name": str(entry.get("parameter_name", "")),
						"status": str(entry.get("status", "unrun")),
						"file": p_script_path,
						"span_start": int(span["start_line"]),
						"span_end": int(span["end_line"]),
					}
			)
	return collected


static func _extract_proven_span(
		p_case_entry: Dictionary[String, Variant],
		p_script_path: String
) -> Dictionary[String, Variant]:
	var declaration_span: Dictionary[String, Variant] = Framing.to_string_dict(
			p_case_entry.get("declaration_span")
	)
	if not declaration_span.is_empty():
		var declaration_file: String = TestResultNormalizer.normalize_relative_path(
				str(declaration_span.get("file", ""))
		)
		var declaration_start: int = int(declaration_span.get("line", 0))
		var declaration_end: int = int(declaration_span.get("end_line", 0))
		if (
				declaration_file == p_script_path
				and declaration_start >= 1
				and declaration_end >= declaration_start
		):
			return {
				"matches_script": true,
				"start_line": declaration_start,
				"end_line": declaration_end,
			}
	var location_file: String = TestResultNormalizer.normalize_relative_path(
			str(p_case_entry.get("location_file", p_case_entry.get("file", "")))
	)
	if location_file != p_script_path:
		return { "matches_script": false, "start_line": 0, "end_line": 0 }
	var line_number: int = int(p_case_entry.get("line", 0))
	if line_number < 1:
		return { "matches_script": true, "start_line": 0, "end_line": 0 }
	var end_line_number: int = int(p_case_entry.get("end_line", 0))
	if end_line_number < line_number:
		end_line_number = line_number
	return { "matches_script": true, "start_line": line_number, "end_line": end_line_number }


static func _result(
		p_kind: int,
		p_script_path: String,
		p_line: int,
		p_matches: Array[Dictionary],
		p_reason: String
) -> Dictionary[String, Variant]:
	var case_ids: PackedStringArray = PackedStringArray()
	for raw_entry: Variant in p_matches:
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(raw_entry)
		var case_id: String = str(entry.get("id", "")).strip_edges()
		if not case_id.is_empty():
			case_ids.append(case_id)
	return {
		"kind": p_kind,
		"script_path": p_script_path,
		"line": p_line,
		"case_id": case_ids[0] if case_ids.size() == 1 else "",
		"case_ids": case_ids,
		"cases": p_matches,
		"reason": p_reason,
	}
