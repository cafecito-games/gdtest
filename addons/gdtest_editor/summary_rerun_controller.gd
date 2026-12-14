## Bridge controller verifying historical Summary reruns fail-closed via live `gdtest list --json`.
@tool
extends RefCounted

## Emitted when live preflight confirms all historical targets still exist and launch may begin.
signal verified_rerun_ready(launch_plan: Dictionary[String, Variant])

## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Pure formatting and run-eligibility helpers for run history.
const RunHistoryFormatter = preload("res://addons/gdtest_editor/run_history_formatter.gd")
## Immutable bounded session run history store script.
const RunHistoryStore = preload("res://addons/gdtest_editor/run_history_store.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Pure result normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

const _LIST_VALUE_FLAGS: Array[String] = [
	"--profile",
	"--name",
	"--suite",
	"--suite-id",
	"--tag",
	"--exclude-tag",
	"--tag-match",
	"--only",
	"--affected",
	"--godot",
]

var _view_model: EditorViewModel
var _bridge: CliBridge
var _tracked_preflight_request_id: String = ""
var _preflight_contexts: Dictionary[String, Dictionary] = {}


func _init(p_view_model: EditorViewModel, p_bridge: CliBridge) -> void:
	_view_model = p_view_model
	_bridge = p_bridge


## Clears tracked preflight requests after teardown or project switch.
func reset_tracking() -> void:
	_cancel_tracked_preflight()
	_preflight_contexts.clear()


## Returns whether a live historical rerun preflight check is currently in flight.
func is_preflight_pending() -> bool:
	return not _tracked_preflight_request_id.is_empty()


## Validates whether a historical run is ready to enter the unsaved-changes guard and preflight.
func prepare_historical_rerun(p_run_number: int = 0) -> Dictionary[String, Variant]:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return { "ok": false }
	if _view_model.is_running() or is_preflight_pending():
		return { "ok": false }
	var history_store: RunHistoryStore = _view_model.get_run_history_store()
	var run_snapshot: Dictionary[String, Variant] = history_store.get_run_by_number(
			p_run_number
	) if p_run_number > 0 else history_store.get_selected_run()
	if run_snapshot.is_empty():
		return { "ok": false }
	if not RunHistoryFormatter.is_run_rerunnable(run_snapshot):
		_report_mismatch(
				int(run_snapshot.get("run_number", 0)),
				"RUN #%d has no runnable test selection. Open Explorer to choose tests." % int(
						run_snapshot.get("run_number", 0)
				),
				PackedStringArray()
		)
		return { "ok": false }
	return { "ok": true, "run": run_snapshot }


## Validates whether one case from a historical run is ready to enter unsaved-guard and preflight.
func prepare_historical_case_rerun(
		p_run_number: int,
		p_case_id: String
) -> Dictionary[String, Variant]:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return { "ok": false }
	if _view_model.is_running() or is_preflight_pending():
		return { "ok": false }
	var history_store: RunHistoryStore = _view_model.get_run_history_store()
	var run_snapshot: Dictionary[String, Variant] = history_store.get_run_by_number(
			p_run_number
	) if p_run_number > 0 else history_store.get_selected_run()
	if run_snapshot.is_empty():
		return { "ok": false }
	var run_number: int = int(run_snapshot.get("run_number", p_run_number))
	var trimmed_case_id: String = p_case_id.strip_edges()
	if not SourceLocationResolver.is_valid_stable_case_id(trimmed_case_id):
		_report_mismatch(
				run_number,
				"Cannot rerun case '%s' from RUN #%d: invalid test case identifier." % [
					trimmed_case_id,
					run_number,
				],
				PackedStringArray(
						[trimmed_case_id]
				) if not trimmed_case_id.is_empty() else PackedStringArray()
		)
		return { "ok": false }
	var case_label: String = _resolve_case_label(run_snapshot, trimmed_case_id)
	var single_id: PackedStringArray = PackedStringArray([trimmed_case_id])
	var case_snapshot: Dictionary[String, Variant] = {
		"run_number": run_number,
		"scope_kind": TestResultStore.SCOPE_CASE,
		"scope_label": case_label if not case_label.is_empty() else "Selected test",
		"target_file": "",
		"directory_path": "",
		"suite_id": "",
		"profile_name": "",
		"selector_arguments": single_id,
		"extra_arguments": PackedStringArray(),
		"selected_case_ids": single_id,
	}
	return { "ok": true, "run": case_snapshot }


## Launches live `gdtest list --json --allow-empty` verification for one frozen run snapshot.
func start_preflight_verification(p_run_snapshot: Dictionary[String, Variant]) -> bool:
	if (
			_bridge == null
			or _view_model == null
			or not _view_model.can_execute_tests()
			or _view_model.is_running()
			or p_run_snapshot.is_empty()
	):
		return false
	_cancel_tracked_preflight()
	_view_model.get_run_history_store().clear_rerun_mismatch()
	_view_model.notify_run_history_changed()
	var run_number: int = int(p_run_snapshot.get("run_number", 0))
	var specification: Dictionary[String, Variant] = _build_preflight_request(p_run_snapshot)
	if not bool(specification.get("ok", false)):
		_report_mismatch(
				run_number,
				str(specification.get("message", "Cannot rerun RUN #%d." % run_number)),
				specification.get("missing_targets", PackedStringArray()) as PackedStringArray
		)
		return false
	var request_id: String = _bridge.discover(
			specification.get("selectors", PackedStringArray()) as PackedStringArray,
			specification.get(
					"extra_arguments",
					PackedStringArray(["--allow-empty"])
			) as PackedStringArray
	)
	if request_id.is_empty():
		_report_mismatch(
				run_number,
				"Unable to run live gdtest list --json preflight for RUN #%d." % run_number,
				PackedStringArray()
		)
		return false
	_tracked_preflight_request_id = request_id
	_preflight_contexts[request_id] = {
		"run": Framing.clone_dict(p_run_snapshot),
		"verify_exact_case_ids": bool(specification.get("verify_exact_case_ids", false)),
		"project_root": _view_model.project_root,
	}
	return true


## Handles completed historical preflight `list --json` requests; returns true if handled.
func handle_list_completed(p_request_id: String, p_result: Dictionary[String, Variant]) -> bool:
	if not _preflight_contexts.has(p_request_id):
		return false
	var context: Dictionary[String, Variant] = Framing.to_string_dict(
			_preflight_contexts[p_request_id]
	)
	_preflight_contexts.erase(p_request_id)
	if p_request_id == _tracked_preflight_request_id:
		_tracked_preflight_request_id = ""
	var result_state: int = int(p_result.get("state", JsonlStreamParser.BridgeState.ERROR))
	var recorded_project_root: String = str(context.get("project_root", ""))
	if (
			result_state == JsonlStreamParser.BridgeState.CANCELED
			or _view_model == null
			or _view_model.is_running()
			or not _view_model.can_execute_tests()
			or _view_model.project_root != recorded_project_root
	):
		return true
	var run_snapshot: Dictionary[String, Variant] = Framing.to_string_dict(context.get("run"))
	var run_number: int = int(run_snapshot.get("run_number", 0))
	var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
	if document.is_empty() or str(document.get("status", "")) != "ok":
		var error_detail: String = Framing.extract_document_error_message(
				document
		) if not document.is_empty() else str(
				p_result.get("message", "Live preflight discovery failed.")
		)
		if error_detail.is_empty():
			error_detail = "Live preflight discovery failed."
		_report_mismatch(
				run_number,
				"Cannot rerun RUN #%d: %s" % [run_number, error_detail],
				PackedStringArray()
		)
		return true
	var live_ids: PackedStringArray = _extract_live_case_ids(document)
	if bool(context.get("verify_exact_case_ids", false)):
		_verify_exact_case_ids_result(run_snapshot, live_ids)
	else:
		_verify_scope_result(run_snapshot, live_ids)
	return true


func _build_preflight_request(
		p_run_snapshot: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var run_number: int = int(p_run_snapshot.get("run_number", 0))
	var scope_kind: String = str(p_run_snapshot.get("scope_kind", TestResultStore.SCOPE_ALL))
	var target_file: String = str(p_run_snapshot.get("target_file", "")).strip_edges()
	var directory_path: String = str(p_run_snapshot.get("directory_path", "")).strip_edges()
	var suite_id: String = str(p_run_snapshot.get("suite_id", "")).strip_edges()
	var profile_name: String = str(p_run_snapshot.get("profile_name", "")).strip_edges()
	var selectors: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run_snapshot, "selector_arguments")
	)
	var extra_arguments: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run_snapshot, "extra_arguments")
	)
	var filtered_extra: PackedStringArray = _filter_list_extra_arguments(extra_arguments)
	var selected_case_ids: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run_snapshot, "selected_case_ids")
	)
	var preflight_selectors: PackedStringArray = PackedStringArray()
	var preflight_extra: PackedStringArray = PackedStringArray(["--allow-empty"])
	var verify_exact_case_ids: bool = false
	var error_message: String = ""
	var missing_targets: PackedStringArray = PackedStringArray()

	if scope_kind == TestResultStore.SCOPE_FILE:
		var resolved_file: String = (
				target_file if not target_file.is_empty()
				else selectors[0] if not selectors.is_empty()
				else ""
		)
		if (
				resolved_file.is_empty()
				or SourceLocationResolver.resolve_project_script_path(
						_view_model.project_root,
						resolved_file
				).is_empty()
		):
			error_message = (
					"Cannot rerun RUN #%d: test file '%s' no longer exists in the workspace."
					% [run_number, resolved_file]
			)
			missing_targets.append(resolved_file)
		else:
			preflight_selectors.append(resolved_file)
			preflight_extra.append_array(filtered_extra)
	elif scope_kind == TestResultStore.SCOPE_DIRECTORY:
		var resolved_directory: String = (
				directory_path if not directory_path.is_empty()
				else selectors[0] if not selectors.is_empty()
				else ""
		)
		if resolved_directory.is_empty():
			error_message = "Cannot rerun RUN #%d: recorded directory target is empty." % run_number
		else:
			preflight_selectors.append(resolved_directory)
			preflight_extra.append_array(filtered_extra)
	elif scope_kind == TestResultStore.SCOPE_SUITE:
		if not suite_id.is_empty():
			preflight_extra.append_array(filtered_extra)
			if not _has_flag(preflight_extra, "--suite-id"):
				preflight_extra.append("--suite-id")
				preflight_extra.append(suite_id)
		elif not filtered_extra.is_empty():
			preflight_extra.append_array(filtered_extra)
		else:
			error_message = (
					"Cannot rerun RUN #%d: recorded suite identity is unavailable."
					% run_number
			)
	elif (
			scope_kind == TestResultStore.SCOPE_CASE
			or scope_kind == TestResultStore.SCOPE_FAILED
			or scope_kind == TestResultStore.SCOPE_FILTERED
	):
		if not selected_case_ids.is_empty():
			verify_exact_case_ids = true
			preflight_extra.append_array(filtered_extra)
		elif not selectors.is_empty() or not filtered_extra.is_empty():
			preflight_selectors.append_array(selectors)
			preflight_extra.append_array(filtered_extra)
		else:
			error_message = (
					"Cannot rerun RUN #%d: no valid target case IDs were recorded."
					% run_number
			)
	else:
		preflight_selectors.append_array(selectors)
		preflight_extra.append_array(filtered_extra)

	if (
			error_message.is_empty()
			and not profile_name.is_empty()
			and not _has_flag(preflight_extra, "--profile")
	):
		preflight_extra.append("--profile")
		preflight_extra.append(profile_name)

	return {
		"ok": error_message.is_empty(),
		"message": error_message,
		"missing_targets": missing_targets,
		"selectors": preflight_selectors,
		"extra_arguments": preflight_extra,
		"verify_exact_case_ids": verify_exact_case_ids,
	}


func _verify_exact_case_ids_result(
		p_run_snapshot: Dictionary[String, Variant],
		p_live_ids: PackedStringArray
) -> void:
	var live_id_set: Dictionary[String, bool] = {}
	for live_id: String in p_live_ids:
		live_id_set[live_id] = true
	var run_number: int = int(p_run_snapshot.get("run_number", 0))
	var profile_name: String = str(p_run_snapshot.get("profile_name", "")).strip_edges()
	var expected_ids: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run_snapshot, "selected_case_ids")
	)
	var missing_ids: PackedStringArray = PackedStringArray()
	var verified_ids: PackedStringArray = PackedStringArray()
	for expected_id: String in expected_ids:
		var cleaned_id: String = expected_id.strip_edges()
		if (
				not SourceLocationResolver.is_valid_stable_case_id(cleaned_id)
				or not live_id_set.has(cleaned_id)
		):
			missing_ids.append(cleaned_id)
		elif not verified_ids.has(cleaned_id):
			verified_ids.append(cleaned_id)
	if not missing_ids.is_empty() or verified_ids.is_empty():
		var preview: String = _format_missing_preview(missing_ids)
		var singular: bool = missing_ids.size() == 1
		var reason_phrase: String = "no longer %s profile '%s' or %s in the workspace" % [
			"matches" if singular else "match",
			profile_name,
			"exists" if singular else "exist",
		] if not profile_name.is_empty() else "no longer exist%s in the workspace" % (
				"s" if singular
				else ""
		)
		_report_mismatch(
				run_number,
				(
						"Cannot rerun RUN #%d: %d target test%s %s (%s). "
						+ "Open Explorer to choose a current selection."
				) % [
					run_number,
					missing_ids.size(),
					"" if singular else "s",
					reason_phrase,
					preview,
				],
				missing_ids
		)
		return
	var recorded_extra: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run_snapshot, "extra_arguments")
	)
	var launch_specification: Dictionary[String, Variant] = {
		"scope_kind": str(p_run_snapshot.get("scope_kind", TestResultStore.SCOPE_FILTERED)),
		"scope_label": str(p_run_snapshot.get("scope_label", "Matching tests")),
		"target_file": str(p_run_snapshot.get("target_file", "")).strip_edges(),
		"directory_path": str(p_run_snapshot.get("directory_path", "")).strip_edges(),
		"suite_id": str(p_run_snapshot.get("suite_id", "")).strip_edges(),
		"profile_name": profile_name,
		"case_ids": verified_ids,
		"selectors": verified_ids,
		"extra_arguments": recorded_extra,
	}
	verified_rerun_ready.emit(launch_specification)


func _verify_scope_result(
		p_run_snapshot: Dictionary[String, Variant],
		p_live_ids: PackedStringArray
) -> void:
	var run_number: int = int(p_run_snapshot.get("run_number", 0))
	var scope_kind: String = str(p_run_snapshot.get("scope_kind", TestResultStore.SCOPE_ALL))
	var scope_label: String = str(p_run_snapshot.get("scope_label", "All tests"))
	var target_file: String = str(p_run_snapshot.get("target_file", "")).strip_edges()
	var directory_path: String = str(p_run_snapshot.get("directory_path", "")).strip_edges()
	var suite_id: String = str(p_run_snapshot.get("suite_id", "")).strip_edges()
	var profile_name: String = str(p_run_snapshot.get("profile_name", "")).strip_edges()
	if p_live_ids.is_empty():
		var target_descriptor: String = scope_label
		var missing_targets: PackedStringArray = PackedStringArray()
		if scope_kind == TestResultStore.SCOPE_FILE and not target_file.is_empty():
			target_descriptor = target_file
			missing_targets.append(target_file)
		elif scope_kind == TestResultStore.SCOPE_DIRECTORY and not directory_path.is_empty():
			target_descriptor = directory_path
			missing_targets.append(directory_path)
		elif scope_kind == TestResultStore.SCOPE_SUITE and not suite_id.is_empty():
			target_descriptor = suite_id
			missing_targets.append(suite_id)
		_report_mismatch(
				run_number,
				(
						"Cannot rerun RUN #%d: selection '%s' no longer matches any discovered "
						+ "tests. Open Explorer to choose a current selection."
				) % [run_number, target_descriptor],
				missing_targets
		)
		return
	var launch_selectors: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run_snapshot, "selector_arguments")
	)
	var launch_extra: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(p_run_snapshot, "extra_arguments")
	)
	if (
			scope_kind == TestResultStore.SCOPE_FILE
			and launch_selectors.is_empty()
			and not target_file.is_empty()
	):
		launch_selectors.append(target_file)
	elif (
			scope_kind == TestResultStore.SCOPE_DIRECTORY
			and launch_selectors.is_empty()
			and not directory_path.is_empty()
	):
		launch_selectors.append(directory_path)
	elif (
			scope_kind == TestResultStore.SCOPE_SUITE
			and launch_extra.is_empty()
			and not suite_id.is_empty()
	):
		launch_extra = PackedStringArray(["--suite-id", suite_id])
	var launch_specification: Dictionary[String, Variant] = {
		"scope_kind": scope_kind,
		"scope_label": scope_label,
		"target_file": target_file,
		"directory_path": directory_path,
		"suite_id": suite_id,
		"profile_name": profile_name,
		"case_ids": p_live_ids,
		"selectors": launch_selectors,
		"extra_arguments": launch_extra,
	}
	verified_rerun_ready.emit(launch_specification)


func _cancel_tracked_preflight() -> void:
	if _bridge != null and not _tracked_preflight_request_id.is_empty():
		_bridge.cancel_request(_tracked_preflight_request_id)
	_tracked_preflight_request_id = ""


func _report_mismatch(
		p_run_number: int,
		p_message: String,
		p_missing_targets: PackedStringArray
) -> void:
	if _view_model == null:
		return
	_view_model.get_run_history_store().set_rerun_mismatch(
			p_run_number,
			p_message,
			p_missing_targets
	)
	_view_model.notify_run_history_changed()


static func _extract_live_case_ids(p_document: Dictionary[String, Variant]) -> PackedStringArray:
	var result: PackedStringArray = PackedStringArray()
	for file_variant: Variant in Framing.array_field(p_document, "files"):
		if typeof(file_variant) != TYPE_DICTIONARY:
			continue
		var file_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(file_variant)
		for case_variant: Variant in Framing.array_field(file_dictionary, "cases"):
			if typeof(case_variant) != TYPE_DICTIONARY:
				continue
			var case_id: String = str(
					Framing.to_string_dict(case_variant).get("id", "")
			).strip_edges()
			if not case_id.is_empty():
				result.append(case_id)
	return result


func _resolve_case_label(p_run_snapshot: Dictionary[String, Variant], p_case_id: String) -> String:
	for case_variant: Variant in Framing.array_field(p_run_snapshot, "cases"):
		if typeof(case_variant) != TYPE_DICTIONARY:
			continue
		var case_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(case_variant)
		if str(case_dictionary.get("id", "")).strip_edges() == p_case_id:
			var frozen_name: String = str(case_dictionary.get("name", "")).strip_edges()
			if not frozen_name.is_empty():
				return frozen_name
	if _view_model != null:
		var store_case: Dictionary[String, Variant] = _view_model.get_result_store().get_case(
				p_case_id
		)
		var store_name: String = str(store_case.get("name", "")).strip_edges()
		if not store_name.is_empty():
			return store_name
	return ""


static func _filter_list_extra_arguments(p_arguments: PackedStringArray) -> PackedStringArray:
	var filtered: PackedStringArray = PackedStringArray()
	var index: int = 0
	var count: int = p_arguments.size()
	while index < count:
		var argument: String = p_arguments[index].strip_edges()
		if (
				argument.is_empty()
				or argument == "--allow-empty"
				or argument.begins_with("--allow-empty=")
		):
			index += 1
			continue
		if argument == "--no-daemon":
			if not filtered.has("--no-daemon"):
				filtered.append("--no-daemon")
			index += 1
			continue
		if _LIST_VALUE_FLAGS.has(argument):
			filtered.append(argument)
			if index + 1 < count:
				filtered.append(p_arguments[index + 1])
				index += 2
			else:
				index += 1
			continue
		var matched_inline: bool = false
		for flag: String in _LIST_VALUE_FLAGS:
			if argument.begins_with(flag + "="):
				filtered.append(argument)
				matched_inline = true
				break
		index += 1
		if matched_inline:
			continue
	return filtered


static func _has_flag(p_arguments: PackedStringArray, p_flag: String) -> bool:
	var prefix: String = p_flag + "="
	for raw_argument: String in p_arguments:
		var argument: String = raw_argument.strip_edges()
		if argument == p_flag or argument.begins_with(prefix):
			return true
	return false


static func _format_missing_preview(p_missing_ids: PackedStringArray) -> String:
	if p_missing_ids.is_empty():
		return "none"
	var limit: int = mini(3, p_missing_ids.size())
	var parts: PackedStringArray = PackedStringArray()
	for index: int in range(limit):
		parts.append(p_missing_ids[index])
	if p_missing_ids.size() > limit:
		parts.append("+%d more" % (p_missing_ids.size() - limit))
	return ", ".join(parts)
