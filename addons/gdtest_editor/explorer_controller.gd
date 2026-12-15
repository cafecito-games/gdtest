## Bridge controller coordinating Explorer previews, fail-closed launches, and profile saves.
@tool
extends RefCounted

## Emitted when profile validation or atomic apply finishes with success or an error message.
signal profile_save_finished(success: bool, error_message: String)
## Emitted when live preflight verification confirms the exact scope and launch may start.
signal verified_launch_ready(launch_plan: Dictionary[String, Variant])
## Emitted when baseline discovery, config, and profiles should resync in the background.
signal baseline_sync_needed

## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure catalog facet projections and profile patch helpers.
const ExplorerCatalogProjector = preload("res://addons/gdtest_editor/explorer_catalog_projector.gd")
## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

const _DEFAULT_PREVIEW_DEBOUNCE_MSEC: int = 120

var _view_model: EditorViewModel
var _bridge: CliBridge
var _tracked_preview_request_id: String = ""
var _tracked_preflight_request_id: String = ""
var _preview_request_contexts: Dictionary[String, Dictionary] = {}
var _preflight_request_contexts: Dictionary[String, Dictionary] = {}
var _pending_profile_save: Dictionary[String, Variant] = {}
var _preview_debounce_msec: int = _DEFAULT_PREVIEW_DEBOUNCE_MSEC
var _preview_debounce_armed: bool = false
var _preview_debounce_deadline_msec: int = 0
var _preview_preserve_warning: bool = false
var _preview_defer_config_fingerprint: bool = false
var _preview_already_synced_baseline: bool = false


func _init(p_view_model: EditorViewModel, p_bridge: CliBridge) -> void:
	_view_model = p_view_model
	_bridge = p_bridge


## Updates the bound view model and bridge instances (e.g. after teardown or reset).
func reset_tracking() -> void:
	_tracked_preview_request_id = ""
	_tracked_preflight_request_id = ""
	_preview_request_contexts.clear()
	_preflight_request_contexts.clear()
	_pending_profile_save.clear()
	_preview_debounce_armed = false
	_preview_preserve_warning = false
	_preview_defer_config_fingerprint = false
	_preview_already_synced_baseline = false


## Returns whether a live preflight `gdtest list --json` launch verification is currently running.
func is_preflight_pending() -> bool:
	return not _tracked_preflight_request_id.is_empty()


## Returns the list of known saved profile names from the Explorer filter model.
func get_existing_profile_names() -> PackedStringArray:
	var existing_names: PackedStringArray = PackedStringArray()
	if _view_model == null:
		return existing_names
	for profile_variant: Variant in _view_model.get_explorer_filter_model().get_profiles():
		var profile_entry: Dictionary[String, Variant] = Framing.to_string_dict(profile_variant)
		existing_names.append(str(profile_entry.get("name", "")))
	return existing_names


## Configures the preview debounce delay in milliseconds (0 dispatches synchronously).
func set_preview_debounce_msec(p_delay_msec: int) -> void:
	_preview_debounce_msec = maxi(0, p_delay_msec)


## Advances pending debounced preview timers on the editor frame tick.
func poll() -> void:
	if _preview_debounce_armed and Time.get_ticks_msec() >= _preview_debounce_deadline_msec:
		_preview_debounce_armed = false
		_dispatch_explorer_preview()


## Schedules or immediately launches an authoritative `gdtest list --json` Explorer preview.
func request_explorer_preview(
		p_immediate: bool = false,
		p_preserve_warning: bool = false,
		p_defer_config_fingerprint: bool = false,
		p_already_synced_baseline: bool = false
) -> void:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return
	_cancel_tracked_preflight()
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	filter_model.mark_preview_pending()
	_preview_preserve_warning = p_preserve_warning
	_preview_defer_config_fingerprint = p_defer_config_fingerprint
	_preview_already_synced_baseline = p_already_synced_baseline
	_view_model.notify_explorer_state_changed(false)
	if p_immediate or _preview_debounce_msec <= 0:
		_preview_debounce_armed = false
		_dispatch_explorer_preview()
		return
	_preview_debounce_armed = true
	_preview_debounce_deadline_msec = Time.get_ticks_msec() + _preview_debounce_msec


## Normalizes a scoped run specification dictionary into canonical launch fields and metadata.
static func normalize_run_specification(
		p_specification: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var metadata: Dictionary[String, Variant] = Framing.to_string_dict(
			p_specification.get("scope_metadata")
	)
	for key: String in ["directory_path", "suite_id", "profile_name"]:
		if not metadata.has(key) and p_specification.has(key):
			metadata[key] = str(p_specification.get(key, ""))
	var case_ids: PackedStringArray = p_specification.get(
			"target_case_ids",
			PackedStringArray()
	) if p_specification.has(
			"target_case_ids"
	) else p_specification.get("case_ids", PackedStringArray())
	var selectors: PackedStringArray = (
			p_specification.get("selectors", PackedStringArray())
			as PackedStringArray
	).duplicate()
	var extra_arguments: PackedStringArray = (
			p_specification.get("extra_arguments", PackedStringArray())
			as PackedStringArray
	).duplicate()
	var target_file: String = str(p_specification.get("target_file", ""))
	var target_case_ids: PackedStringArray = case_ids.duplicate()
	var full_metadata: Dictionary[String, Variant] = Framing.clone_dict(metadata)
	full_metadata["selectors"] = selectors.duplicate()
	full_metadata["extra_arguments"] = extra_arguments.duplicate()
	if not target_file.is_empty():
		full_metadata["target_file"] = target_file
	if not target_case_ids.is_empty():
		full_metadata["selected_case_ids"] = target_case_ids.duplicate()
	return {
		"scope_kind": str(p_specification.get("scope_kind", TestResultStore.SCOPE_ALL)),
		"scope_label": str(p_specification.get("scope_label", "All tests")),
		"target_file": target_file,
		"target_case_ids": target_case_ids,
		"selectors": selectors,
		"extra_arguments": extra_arguments,
		"scope_metadata": metadata,
		"full_metadata": full_metadata,
	}


## Validates and builds a scoped launch specification for one project test file.
func prepare_file_launch(p_file_path: String = "") -> Dictionary[String, Variant]:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return { "ok": false }
	var candidate: String = (
			p_file_path if not p_file_path.is_empty()
			else _view_model.resolve_run_file_target()
	)
	var validated: String = SourceLocationResolver.resolve_project_script_path(
			_view_model.project_root,
			candidate
	)
	if validated.is_empty():
		return { "ok": false }
	return {
		"ok": true,
		"scope_kind": TestResultStore.SCOPE_FILE,
		"scope_label": validated.get_file(),
		"target_file": validated,
		"selectors": PackedStringArray([validated]),
	}


## Validates and builds a scoped launch specification for the exact failing stable test IDs.
func prepare_failed_launch(
		p_case_ids: PackedStringArray = PackedStringArray()
) -> Dictionary[String, Variant]:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return { "ok": false }
	var source_ids: PackedStringArray = (
			p_case_ids if not p_case_ids.is_empty()
			else _view_model.get_failed_case_ids()
	)
	var validated_ids: PackedStringArray = PackedStringArray()
	for case_id: String in source_ids:
		if SourceLocationResolver.is_valid_stable_case_id(case_id):
			validated_ids.append(case_id.strip_edges())
	if validated_ids.is_empty():
		return { "ok": false }
	return {
		"ok": true,
		"scope_kind": TestResultStore.SCOPE_FAILED,
		"scope_label": "Failed (%d)" % validated_ids.size(),
		"target_case_ids": validated_ids,
		"selectors": validated_ids,
	}


## Validates and builds a scoped launch specification for one stable test case ID.
func prepare_case_launch(p_case_id: String) -> Dictionary[String, Variant]:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return { "ok": false }
	if not SourceLocationResolver.is_valid_stable_case_id(p_case_id):
		return { "ok": false }
	var single_id: PackedStringArray = PackedStringArray([p_case_id.strip_edges()])
	var case_entry: Dictionary[String, Variant] = _view_model.get_result_store().get_case(
			single_id[0]
	)
	var case_label: String = str(case_entry.get("name", "")).strip_edges()
	return {
		"ok": true,
		"scope_kind": TestResultStore.SCOPE_CASE,
		"scope_label": case_label if not case_label.is_empty() else "Selected test",
		"target_case_ids": single_id,
		"selectors": single_id,
	}


## Validates freshness and builds a fail-closed scoped run specification for matching cases.
func prepare_matching_launch(
		p_directory_filter: String = "",
		p_suite_id_filter: String = ""
) -> Dictionary[String, Variant]:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return { "ok": false }
	if _view_model.is_running() or is_preflight_pending():
		return { "ok": false }
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var plan: Dictionary[String, Variant] = filter_model.build_launch_plan(
			_view_model.get_result_store(),
			_view_model.filter_text,
			_view_model.failed_only,
			p_directory_filter,
			p_suite_id_filter
	)
	if not bool(plan.get("ok", false)):
		if bool(plan.get("needs_refresh", false)):
			filter_model.set_scope_change_warning(str(plan.get("reason", "")), true)
			_view_model.notify_explorer_state_changed(false)
			baseline_sync_needed.emit()
			request_explorer_preview(true, true, true, true)
		return { "ok": false }
	return plan


## Runs live daemon-cached `gdtest list --json` preflight verification before launching tests.
func start_preflight_verification(p_plan: Dictionary[String, Variant]) -> bool:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return false
	if _view_model.is_running():
		return false
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var plan_revision: int = int(p_plan.get("revision", 0))
	if filter_model.selector_revision != plan_revision:
		filter_model.set_scope_change_warning(
				"Selection changed before launch — refreshing preview. Review before running.",
				true
		)
		_view_model.notify_explorer_state_changed(false)
		baseline_sync_needed.emit()
		request_explorer_preview(true, true, true, true)
		return false
	_preview_debounce_armed = false
	if not _tracked_preview_request_id.is_empty():
		_bridge.cancel_request(_tracked_preview_request_id)
		_tracked_preview_request_id = ""
	_cancel_tracked_preflight()
	filter_model.mark_preview_pending()
	_view_model.notify_explorer_state_changed(false)
	var request_specification: Dictionary[String, Variant] = filter_model.build_preview_cli_request()
	var selectors: PackedStringArray = request_specification.get("selectors", PackedStringArray())
	var extra_arguments: PackedStringArray = request_specification.get(
			"extra_arguments",
			PackedStringArray(["--allow-empty"])
	)
	var request_id: String = _bridge.discover(selectors, extra_arguments)
	if request_id.is_empty():
		filter_model.apply_preview_failure(
				plan_revision,
				"Unable to launch live preflight gdtest list --json verification."
		)
		_view_model.notify_explorer_state_changed(false)
		return false
	_tracked_preflight_request_id = request_id
	_preflight_request_contexts[request_id] = {
		"revision": plan_revision,
		"plan": Framing.clone_dict(p_plan),
		"baseline_generation": _view_model.get_result_store().get_discovery_generation(),
		"baseline_fingerprint": _view_model.get_result_store().get_discovery_content_fingerprint(),
		"config_fingerprint": filter_model.config_fingerprint,
	}
	return true


## Validates and builds a scoped run specification for running every test in one directory.
func prepare_entire_directory_launch(p_directory_path: String) -> Dictionary[String, Variant]:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return { "ok": false }
	var normalized: String = ExplorerCatalogProjector.normalize_directory_selector(p_directory_path)
	if normalized.is_empty():
		return { "ok": false }
	var target_ids: PackedStringArray = PackedStringArray()
	var result_store: TestResultStore = _view_model.get_result_store()
	for file_path: String in result_store.get_file_paths():
		if ExplorerCatalogProjector.file_in_directory(file_path, normalized):
			var file_entry: Dictionary[String, Variant] = result_store.get_file_entry(file_path)
			for case_id_variant: Variant in Framing.array_field(file_entry, "case_ids"):
				target_ids.append(str(case_id_variant))
	return {
		"ok": true,
		"scope_kind": TestResultStore.SCOPE_DIRECTORY,
		"scope_label": normalized,
		"directory_path": normalized,
		"case_ids": target_ids,
		"selectors": PackedStringArray([normalized]),
		"extra_arguments": PackedStringArray(),
	}


## Validates and builds a scoped run specification for running every test in one canonical suite ID.
func prepare_entire_suite_launch(p_suite_id: String) -> Dictionary[String, Variant]:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return { "ok": false }
	var suite_id: String = p_suite_id.strip_edges()
	if suite_id.is_empty():
		return { "ok": false }
	var file_part: String = suite_id.get_slice("::", 0)
	if SourceLocationResolver.resolve_project_script_path(
			_view_model.project_root,
			file_part
	).is_empty():
		return { "ok": false }
	var target_ids: PackedStringArray = PackedStringArray()
	var result_store: TestResultStore = _view_model.get_result_store()
	var suite_display_label: String = suite_id
	for case_id: String in result_store.get_all_case_ids():
		var case_entry: Dictionary[String, Variant] = result_store.get_case(case_id)
		var file_path: String = str(case_entry.get("file", ""))
		if file_path == suite_id:
			target_ids.append(case_id)
			var file_entry: Dictionary[String, Variant] = result_store.get_file_entry(file_path)
			var root_name: String = str(file_entry.get("suite_name", "")).strip_edges()
			if not root_name.is_empty():
				suite_display_label = root_name
			continue
		var suite_names: PackedStringArray = PackedStringArray()
		for suite_variant: Variant in Framing.array_field(case_entry, "suites"):
			if typeof(suite_variant) != TYPE_DICTIONARY:
				continue
			var suite_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(
					suite_variant
			)
			var segment_name: String = str(suite_dictionary.get("name", "")).strip_edges()
			if not segment_name.is_empty():
				suite_names.append(segment_name)
			var nested_id: String = str(suite_dictionary.get("id", "")).strip_edges()
			if not nested_id.is_empty() and "%s::%s" % [file_path, nested_id] == suite_id:
				target_ids.append(case_id)
				if not suite_names.is_empty():
					suite_display_label = " / ".join(suite_names)
				break
	return {
		"ok": true,
		"scope_kind": TestResultStore.SCOPE_SUITE,
		"scope_label": suite_display_label,
		"suite_id": suite_id,
		"case_ids": target_ids,
		"selectors": PackedStringArray(),
		"extra_arguments": PackedStringArray(["--suite-id", suite_id]),
	}


## Validates and starts the atomic `config validate` -> `config apply` profile save pipeline.
func request_save_profile(
		p_profile_name: String,
		p_description: String,
		p_overwrite_confirmed: bool
) -> bool:
	var validation_error: String = _validate_save_profile_request(
			p_profile_name,
			p_overwrite_confirmed
	)
	if not validation_error.is_empty():
		profile_save_finished.emit(false, validation_error)
		return false
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var patch: Dictionary[String, Variant] = filter_model.build_save_profile_patch(
			p_profile_name,
			p_description
	)
	if patch.is_empty():
		profile_save_finished.emit(
				false,
				"Current selection cannot be serialized into a lossless profile."
		)
		return false
	var patch_json: String = JSON.stringify(patch)
	var validate_request_id: String = _bridge.run_config(
			"validate",
			PackedStringArray(["--patch", patch_json])
	)
	if validate_request_id.is_empty():
		profile_save_finished.emit(false, "Unable to invoke gdtest config validate.")
		return false
	_pending_profile_save = {
		"validate_request_id": validate_request_id,
		"apply_request_id": "",
		"name": p_profile_name,
		"patch_json": patch_json,
	}
	return true


func _validate_save_profile_request(p_profile_name: String, p_overwrite_confirmed: bool) -> String:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return "gdtest CLI is unavailable."
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var name_error: String = ExplorerFilterModel.validate_profile_name(p_profile_name)
	if not name_error.is_empty():
		return name_error
	if filter_model.has_profile(p_profile_name) and not p_overwrite_confirmed:
		return "Explicit confirmation is required before overwriting profile '%s'." % p_profile_name
	var portable_result: Dictionary[String, Variant] = filter_model.build_portable_profile_selection()
	if not bool(portable_result.get("ok", false)):
		return str(
				portable_result.get(
						"error",
						"Current narrowed selection cannot be represented losslessly as one profile."
				)
		)
	return ""


## Handles completed Explorer preview and preflight `list --json` requests; returns true if handled.
func handle_list_completed(p_request_id: String, p_result: Dictionary[String, Variant]) -> bool:
	if _preflight_request_contexts.has(p_request_id):
		return _handle_preflight_completed(p_request_id, p_result)
	if not _preview_request_contexts.has(p_request_id):
		return false
	var context: Dictionary[String, Variant] = Framing.to_string_dict(
			_preview_request_contexts[p_request_id]
	)
	_preview_request_contexts.erase(p_request_id)
	if p_request_id == _tracked_preview_request_id:
		_tracked_preview_request_id = ""
	var revision: int = int(context.get("revision", 0))
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var result_state: int = int(p_result.get("state", JsonlStreamParser.BridgeState.ERROR))
	if result_state == JsonlStreamParser.BridgeState.CANCELED:
		return true
	var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
	var applied: bool = false
	if not document.is_empty():
		applied = filter_model.apply_preview_document(
				revision,
				document,
				str(context.get("baseline_fingerprint", "")),
				str(context.get("config_fingerprint", "")),
				int(context.get("baseline_generation", 0)),
				bool(context.get("defer_config_fingerprint", false))
		)
	else:
		applied = filter_model.apply_preview_failure(
				revision,
				str(p_result.get("message", "Preview request failed."))
		)
	if applied:
		if bool(context.get("preserve_warning", false)) and filter_model.preview_error.is_empty():
			var refreshed_count: int = filter_model.get_visible_cases(
					_view_model.get_result_store(),
					_view_model.filter_text,
					_view_model.failed_only
			).size()
			filter_model.set_scope_change_warning(
					(
							"Scope changed since previous preview — refreshed to %d matching test(s). Review before running."
							% refreshed_count
					),
					false
			)
		if (
				filter_model.preview_error.is_empty()
				and not _view_model.is_running()
				and not bool(context.get("already_synced_baseline", false))
				and _preview_needs_baseline_sync(filter_model, _view_model.get_result_store())
		):
			baseline_sync_needed.emit()
		_view_model.notify_explorer_state_changed(false)
	return true


## Handles completed `config validate` and `config apply` profile saves; returns true if handled.
func handle_config_completed(p_request_id: String, p_result: Dictionary[String, Variant]) -> bool:
	var validate_id: String = str(_pending_profile_save.get("validate_request_id", ""))
	var apply_id: String = str(_pending_profile_save.get("apply_request_id", ""))
	if p_request_id != validate_id and p_request_id != apply_id:
		return false
	var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
	var document_status: String = str(document.get("status", ""))
	if p_request_id == validate_id:
		if document_status != "ok" or not bool(document.get("valid", false)):
			var error_message: String = Framing.extract_document_error_message(document)
			if error_message.is_empty():
				error_message = str(
						p_result.get("message", "Profile configuration validation failed.")
				)
			_pending_profile_save.clear()
			profile_save_finished.emit(false, error_message)
			return true
		var patch_json: String = str(_pending_profile_save.get("patch_json", ""))
		var next_apply_id: String = _bridge.run_config(
				"apply",
				PackedStringArray(["--patch", patch_json])
		)
		if next_apply_id.is_empty():
			_pending_profile_save.clear()
			profile_save_finished.emit(false, "Unable to invoke gdtest config apply.")
			return true
		_pending_profile_save["apply_request_id"] = next_apply_id
		return true

	var saved_name: String = str(_pending_profile_save.get("name", ""))
	_pending_profile_save.clear()
	if document_status != "ok" or not bool(document.get("applied", false)):
		var apply_error: String = Framing.extract_document_error_message(document)
		if apply_error.is_empty():
			apply_error = str(p_result.get("message", "Failed to apply profile to gdtest.json."))
		profile_save_finished.emit(false, apply_error)
		return true
	_view_model.apply_config_document(document)
	if not saved_name.is_empty():
		_view_model.get_explorer_filter_model().set_selected_profile_name(saved_name)
		_view_model.notify_explorer_state_changed(true, true)
	profile_save_finished.emit(true, "")
	return true


func _dispatch_explorer_preview() -> void:
	if _bridge == null or _view_model == null or not _view_model.can_execute_tests():
		return
	if not _tracked_preview_request_id.is_empty():
		_bridge.cancel_request(_tracked_preview_request_id)
		_tracked_preview_request_id = ""
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var request_specification: Dictionary[String, Variant] = filter_model.build_preview_cli_request()
	var selectors: PackedStringArray = request_specification.get("selectors", PackedStringArray())
	var extra_arguments: PackedStringArray = request_specification.get(
			"extra_arguments",
			PackedStringArray(["--allow-empty"])
	)
	var request_id: String = _bridge.discover(selectors, extra_arguments)
	if request_id.is_empty():
		filter_model.apply_preview_failure(
				int(request_specification.get("revision", filter_model.selector_revision)),
				"Unable to launch gdtest list --json preview."
		)
		_view_model.notify_explorer_state_changed(false)
		return
	_tracked_preview_request_id = request_id
	_preview_request_contexts[request_id] = {
		"revision": int(request_specification.get("revision", filter_model.selector_revision)),
		"baseline_generation": _view_model.get_result_store().get_discovery_generation(),
		"baseline_fingerprint": _view_model.get_result_store().get_discovery_content_fingerprint(),
		"config_fingerprint": filter_model.config_fingerprint,
		"preserve_warning": _preview_preserve_warning,
		"defer_config_fingerprint": _preview_defer_config_fingerprint,
		"already_synced_baseline": _preview_already_synced_baseline,
	}
	_preview_preserve_warning = false
	_preview_defer_config_fingerprint = false
	_preview_already_synced_baseline = false


func _handle_preflight_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> bool:
	var context: Dictionary[String, Variant] = Framing.to_string_dict(
			_preflight_request_contexts[p_request_id]
	)
	_preflight_request_contexts.erase(p_request_id)
	if p_request_id == _tracked_preflight_request_id:
		_tracked_preflight_request_id = ""
	var result_state: int = int(p_result.get("state", JsonlStreamParser.BridgeState.ERROR))
	if result_state == JsonlStreamParser.BridgeState.CANCELED:
		return true
	var revision: int = int(context.get("revision", 0))
	var plan: Dictionary[String, Variant] = Framing.to_string_dict(context.get("plan"))
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var result_store: TestResultStore = _view_model.get_result_store()
	if (
			filter_model.selector_revision != revision
			or _view_model.is_running()
			or not _view_model.can_execute_tests()
	):
		return true

	var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
	if document.is_empty() or str(document.get("status", "")) != "ok":
		if not document.is_empty():
			filter_model.apply_preview_document(
					revision,
					document,
					str(context.get("baseline_fingerprint", "")),
					str(context.get("config_fingerprint", "")),
					int(context.get("baseline_generation", 0)),
					true
			)
		else:
			filter_model.apply_preview_failure(
					revision,
					str(p_result.get("message", "Live preflight verification failed."))
			)
		var failure_warning: String = (
				filter_model.preview_error if not filter_model.preview_error.is_empty()
				else "Live preflight verification failed. Review before running."
		)
		filter_model.set_scope_change_warning(failure_warning, true)
		baseline_sync_needed.emit()
		_view_model.notify_explorer_state_changed(false)
		return true

	var live_generation: int = int(document.get("generation", 0))
	var live_fingerprint: String = str(document.get("content_fingerprint", "")).strip_edges()
	var expected_generation: int = int(plan.get("preview_generation", 0))
	var expected_fingerprint: String = str(
			plan.get("preview_content_fingerprint", "")
	).strip_edges()
	var metadata_matches: bool = (
			live_generation == expected_generation
			and live_fingerprint == expected_fingerprint
	)
	filter_model.apply_preview_document(
			revision,
			document,
			str(context.get("baseline_fingerprint", "")),
			str(context.get("config_fingerprint", "")),
			int(context.get("baseline_generation", 0)),
			not metadata_matches
	)

	var directory_filter: String = str(plan.get("directory_filter", ""))
	var suite_id_filter: String = str(plan.get("suite_id_filter", ""))
	var verified: Dictionary[String, Variant] = _collect_verified_case_ids(
			filter_model,
			result_store,
			directory_filter,
			suite_id_filter,
			_view_model.filter_text,
			_view_model.failed_only
	)
	var verified_ids: PackedStringArray = verified.get("case_ids", PackedStringArray())
	var expected_ids: PackedStringArray = plan.get("case_ids", PackedStringArray())
	var all_valid: bool = bool(verified.get("all_valid", false))
	var ids_match: bool = all_valid and not verified_ids.is_empty() and verified_ids == expected_ids

	if metadata_matches and ids_match:
		filter_model.set_scope_change_warning("", false)
		var needs_baseline_sync: bool = _preview_needs_baseline_sync(filter_model, result_store)
		_view_model.notify_explorer_state_changed(false)
		var launch_specification: Dictionary[String, Variant] = {
			"scope_kind": TestResultStore.SCOPE_FILTERED,
			"scope_label": str(plan.get("scope_label", "Matching tests")),
			"directory_path": filter_model.selected_directory,
			"suite_id": filter_model.selected_suite_id,
			"profile_name": filter_model.selected_profile_name,
			"case_ids": verified_ids,
			"selectors": verified_ids,
			"extra_arguments": PackedStringArray(),
		}
		verified_launch_ready.emit(launch_specification)
		if needs_baseline_sync:
			baseline_sync_needed.emit()
		return true

	var refreshed_count: int = verified_ids.size()
	filter_model.set_scope_change_warning(
			(
					"Scope changed since previous preview — refreshed to %d matching test(s). Review before running."
					% refreshed_count
			),
			false
	)
	baseline_sync_needed.emit()
	_view_model.notify_explorer_state_changed(false)
	return true


func _cancel_tracked_preflight() -> void:
	if _bridge != null and not _tracked_preflight_request_id.is_empty():
		_bridge.cancel_request(_tracked_preflight_request_id)
	_tracked_preflight_request_id = ""


func _preview_needs_baseline_sync(
		p_filter_model: ExplorerFilterModel,
		p_result_store: TestResultStore
) -> bool:
	if p_result_store == null:
		return false
	if (
			p_filter_model.preview_generation > 0
			and p_filter_model.preview_generation > p_result_store.get_discovery_generation()
	):
		return true
	for case_id: String in p_filter_model.get_preview_case_ids():
		if not p_result_store.has_case(case_id):
			return true
	return false


func _collect_verified_case_ids(
		p_filter_model: ExplorerFilterModel,
		p_result_store: TestResultStore,
		p_directory_filter: String,
		p_suite_id_filter: String,
		p_search_text: String,
		p_failed_only: bool
) -> Dictionary[String, Variant]:
	var rows: Array[Dictionary] = p_filter_model.get_visible_cases(
			p_result_store,
			p_search_text,
			p_failed_only
	)
	var normalized_directory: String = ExplorerCatalogProjector.normalize_directory_selector(
			p_directory_filter
	)
	var target_suite_id: String = p_suite_id_filter.strip_edges()
	var verified_ids: PackedStringArray = PackedStringArray()
	var seen: Dictionary[String, bool] = {}
	for row_variant: Variant in rows:
		var row: Dictionary[String, Variant] = Framing.to_string_dict(row_variant)
		var case_id: String = str(row.get("id", ""))
		var file_path: String = str(row.get("file", ""))
		if (
				not normalized_directory.is_empty()
				and not ExplorerCatalogProjector.file_in_directory(file_path, normalized_directory)
		):
			continue
		if not target_suite_id.is_empty():
			var row_suite_ids: PackedStringArray = row.get("suite_ids", PackedStringArray())
			if (
					not row_suite_ids.has(target_suite_id)
					and str(row.get("suite_id", "")) != target_suite_id
			):
				continue
		if not SourceLocationResolver.is_valid_stable_case_id(case_id):
			return { "all_valid": false, "case_ids": PackedStringArray() }
		if not seen.has(case_id):
			seen[case_id] = true
			verified_ids.append(case_id)
	return { "all_valid": true, "case_ids": verified_ids }
