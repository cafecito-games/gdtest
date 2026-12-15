## Bridge controller for Settings config inspection, debounced validation, and atomic apply.
@tool
extends RefCounted

## Emitted after a successful `gdtest config apply` so discovery and profiles resynchronize.
signal post_apply_sync_needed
## Emitted after a `gdtest config` document updates shared view-model metadata.
signal config_synced

## Asynchronous gdtest CLI process bridge script.
const CliBridge = preload("res://addons/gdtest_editor/cli_bridge.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Pure Settings state, provenance, and minimal-patch model script.
const SettingsModel = preload("res://addons/gdtest_editor/settings_model.gd")
## Pure project-root source location and canonical path resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")

const _DEFAULT_VALIDATE_DEBOUNCE_MSEC: int = 150

var _view_model: EditorViewModel
var _bridge: CliBridge
var _validate_debounce_msec: int = _DEFAULT_VALIDATE_DEBOUNCE_MSEC
var _validate_debounce_armed: bool = false
var _validate_debounce_deadline_msec: int = 0
var _tracked_show_request_id: String = ""
var _tracked_validate_request_id: String = ""
var _tracked_apply_request_id: String = ""
var _show_request_contexts: Dictionary[String, Dictionary] = {}
var _validate_request_contexts: Dictionary[String, Dictionary] = {}
var _open_file_override: Callable = Callable()


func _init(p_view_model: EditorViewModel, p_bridge: CliBridge) -> void:
	_view_model = p_view_model
	_bridge = p_bridge
	if _view_model != null:
		_view_model.settings_model.set_user_config_path_hint(resolve_user_config_path_hint())
		_view_model.active_view_changed.connect(_on_active_view_changed)
	if _bridge != null:
		_bridge.request_completed.connect(_on_bridge_request_completed)


## Resets tracked request IDs and pending validation timers (e.g. on project switch or teardown).
func reset_tracking() -> void:
	_validate_debounce_armed = false
	_validate_debounce_deadline_msec = 0
	_tracked_show_request_id = ""
	_tracked_validate_request_id = ""
	_tracked_apply_request_id = ""
	_show_request_contexts.clear()
	_validate_request_contexts.clear()


## Disconnects view model and bridge listeners and clears tracked requests on teardown.
func dispose() -> void:
	if (
			_view_model != null
			and _view_model.active_view_changed.is_connected(_on_active_view_changed)
	):
		_view_model.active_view_changed.disconnect(_on_active_view_changed)
	if _bridge != null and _bridge.request_completed.is_connected(_on_bridge_request_completed):
		_bridge.request_completed.disconnect(_on_bridge_request_completed)
	reset_tracking()


## Dispatches a Settings UI action (`draft_edited`, `apply`, `revert`, `preview_defaults`, etc.).
func handle_action(p_action: String) -> void:
	match p_action:
		"draft_edited":
			schedule_validation(false)
		"apply":
			request_apply()
		"revert":
			request_revert()
		"preview_defaults":
			request_preview_defaults()
		"reload":
			request_reload_from_disk()
		"open_project_config":
			var open_result: Dictionary[String, Variant] = open_project_config_file()
			if _view_model != null:
				var settings_model: SettingsModel = _view_model.settings_model
				if bool(open_result.get("opened", false)):
					settings_model.set_apply_error("")
				else:
					var reason: String = str(open_result.get("reason", "")).strip_edges()
					if reason.is_empty():
						reason = "Unable to open gdtest.json."
					settings_model.set_apply_error(reason)
				_view_model.settings_state_changed.emit()


## Configures the live CLI validation debounce delay in milliseconds (`0` dispatches immediately).
func set_validate_debounce_msec(p_delay_msec: int) -> void:
	_validate_debounce_msec = maxi(0, p_delay_msec)


## Sets an optional test hook intercepting raw `gdtest.json` file open requests.
func set_open_file_override(p_callable: Callable) -> void:
	_open_file_override = p_callable


## Advances pending debounced `gdtest config validate --patch` timers on the editor frame tick.
func poll() -> void:
	if _validate_debounce_armed and Time.get_ticks_msec() >= _validate_debounce_deadline_msec:
		_validate_debounce_armed = false
		_dispatch_validate()


## Requests a read-only `gdtest config show --json` load without creating or writing `gdtest.json`.
func request_load(p_preserve_draft: bool = true) -> String:
	if _view_model == null:
		return ""
	var settings_model: SettingsModel = _view_model.settings_model
	settings_model.set_user_config_path_hint(resolve_user_config_path_hint())
	if _bridge == null or not _view_model.can_execute_tests():
		settings_model.set_loading(false)
		_view_model.settings_state_changed.emit()
		return ""
	if not _tracked_show_request_id.is_empty():
		_bridge.cancel_request(_tracked_show_request_id)
		_tracked_show_request_id = ""
	settings_model.set_loading(true)
	_view_model.settings_state_changed.emit()
	var request_id: String = _bridge.run_config("show")
	if request_id.is_empty():
		settings_model.set_loading(false)
		_view_model.settings_state_changed.emit()
		return ""
	_tracked_show_request_id = request_id
	_show_request_contexts[request_id] = { "preserve_draft": p_preserve_draft }
	return request_id


## Requests a non-blocking background `gdtest config show --json` sync preserving any draft.
func request_background_show() -> String:
	if _view_model == null or _bridge == null or not _view_model.can_execute_tests():
		return ""
	_view_model.settings_model.set_user_config_path_hint(resolve_user_config_path_hint())
	var request_id: String = _bridge.run_config("show")
	if not request_id.is_empty():
		_show_request_contexts[request_id] = { "preserve_draft": true, "background": true }
	return request_id


## Discards local draft conflicts and reloads the authoritative on-disk `gdtest.json` state.
func request_reload_from_disk() -> String:
	_cancel_pending_validation()
	return request_load(false)


## Schedules or immediately launches debounced `gdtest config validate --json --patch` verification.
func schedule_validation(p_immediate: bool = false) -> void:
	if _view_model == null:
		return
	var settings_model: SettingsModel = _view_model.settings_model
	if settings_model.has_local_syntax_errors() or not settings_model.has_unsaved_changes():
		_cancel_pending_validation()
		settings_model.set_validating(false)
		_view_model.settings_state_changed.emit()
		return
	if _bridge == null or not _view_model.can_execute_tests():
		_cancel_pending_validation()
		settings_model.set_validating(false)
		_view_model.settings_state_changed.emit()
		return
	settings_model.set_validating(true)
	_view_model.settings_state_changed.emit()
	if p_immediate or _validate_debounce_msec <= 0:
		_validate_debounce_armed = false
		_dispatch_validate()
		return
	_validate_debounce_armed = true
	_validate_debounce_deadline_msec = Time.get_ticks_msec() + _validate_debounce_msec


## Submits the minimal project patch with `expected_revision` to `gdtest config apply --json`.
func request_apply() -> bool:
	if _view_model == null or _bridge == null:
		return false
	var settings_model: SettingsModel = _view_model.settings_model
	if settings_model.applying or not _tracked_apply_request_id.is_empty():
		return false
	if not settings_model.can_apply(_view_model.cli_ready, _view_model.is_runtime_healthy()):
		return false
	_cancel_pending_validation()
	var minimal_patch: Dictionary[String, Variant] = settings_model.build_minimal_patch(true)
	var patch_json: String = JSON.stringify(minimal_patch)
	settings_model.set_applying(true)
	_view_model.settings_state_changed.emit()
	var request_id: String = _bridge.run_config("apply", PackedStringArray(["--patch", patch_json]))
	if request_id.is_empty():
		settings_model.apply_apply_document({}, "Unable to invoke gdtest config apply.")
		_view_model.settings_state_changed.emit()
		return false
	_tracked_apply_request_id = request_id
	return true


## Reverts all local draft edits cleanly with zero disk writes.
func request_revert() -> void:
	if _view_model == null:
		return
	_cancel_pending_validation()
	_view_model.settings_model.revert_draft()
	_view_model.settings_state_changed.emit()


## Previews resetting all editable project overrides without writing to disk.
func request_preview_defaults() -> void:
	if _view_model == null:
		return
	var settings_model: SettingsModel = _view_model.settings_model
	settings_model.preview_defaults()
	if settings_model.has_unsaved_changes():
		schedule_validation(true)
	else:
		_view_model.settings_state_changed.emit()


## Opens `gdtest.json` strictly inside the canonical project root for raw repair.
func open_project_config_file() -> Dictionary[String, Variant]:
	var validated: Dictionary[String, Variant] = _resolve_safe_project_config_path()
	if not bool(validated.get("ok", false)):
		return {
			"opened": false,
			"path": str(validated.get("path", "")),
			"reason": str(validated.get("reason", "Unable to open gdtest.json.")),
		}
	var canonical_target: String = str(validated.get("path", ""))
	if _open_file_override.is_valid():
		var override_result: Variant = _open_file_override.call(canonical_target)
		var accepted: bool = true if override_result == null else bool(override_result)
		return {
			"opened": accepted,
			"path": canonical_target,
			"reason": "" if accepted else "Open rejected by override.",
		}
	if Engine.is_editor_hint() and EditorInterface != null:
		var shell_error: int = OS.shell_open(canonical_target)
		return {
			"opened": shell_error == OK,
			"path": canonical_target,
			"reason": (
					"" if shell_error == OK
					else (
							"Could not open gdtest.json with the system editor (error %d)."
							% shell_error
					)
			),
		}
	return {
		"opened": false,
		"path": canonical_target,
		"reason": "Godot EditorInterface is unavailable.",
	}


func _resolve_safe_project_config_path() -> Dictionary[String, Variant]:
	if _view_model == null or _view_model.project_root.is_empty():
		return { "ok": false, "path": "", "reason": "Project root is unavailable." }
	var canonical_root: String = SourceLocationResolver.canonicalize_directory(
			_view_model.project_root
	)
	if canonical_root.is_empty():
		return { "ok": false, "path": "", "reason": "Project root is unavailable." }
	var target_path: String = canonical_root.path_join("gdtest.json")
	var directory: DirAccess = DirAccess.open(canonical_root)
	var refusal: String = ""
	if directory == null:
		refusal = "Unable to inspect the canonical project root directory."
	elif directory.is_link(target_path):
		refusal = "Refusing to open gdtest.json through a symbolic link."
	elif DirAccess.dir_exists_absolute(target_path):
		refusal = "Refusing to open gdtest.json because the path is a directory."
	elif not FileAccess.file_exists(target_path):
		refusal = "gdtest.json does not exist yet in this project."
	if not refusal.is_empty():
		return { "ok": false, "path": target_path, "reason": refusal }
	var canonical_target: String = SourceLocationResolver.canonicalize_directory(target_path)
	var root_prefix: String = canonical_root.rstrip("/") + "/"
	if (
			canonical_target.is_empty()
			or not canonical_target.begins_with(root_prefix)
			or canonical_target != root_prefix + "gdtest.json"
	):
		return {
			"ok": false,
			"path": target_path,
			"reason": "Refusing to open gdtest.json outside the canonical project root.",
		}
	return { "ok": true, "path": canonical_target, "reason": "" }


## Ingests a completed background `config show --json` result while preserving any unsaved draft.
func ingest_background_show_result(p_result: Dictionary[String, Variant]) -> void:
	if _view_model == null:
		return
	var result_state: int = int(p_result.get("state", JsonlStreamParser.BridgeState.ERROR))
	if result_state == JsonlStreamParser.BridgeState.CANCELED:
		return
	var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
	var fallback_error: String = str(p_result.get("message", ""))
	var settings_model: SettingsModel = _view_model.settings_model
	var ok: bool = settings_model.apply_show_document(document, true, fallback_error)
	if not document.is_empty():
		_view_model.apply_config_document(document)
		config_synced.emit()
	if (
			ok
			and settings_model.has_unsaved_changes()
			and not settings_model.has_local_syntax_errors()
			and not settings_model.revision_conflict
			and settings_model.validated_draft_revision != settings_model.draft_revision
	):
		schedule_validation(true)
		return
	_view_model.settings_state_changed.emit()


## Routes completed `config` bridge responses belonging to Settings; returns true if handled.
func handle_config_completed(p_request_id: String, p_result: Dictionary[String, Variant]) -> bool:
	if _view_model == null:
		return false
	if _show_request_contexts.has(p_request_id):
		return _handle_show_completed(p_request_id, p_result)
	if _validate_request_contexts.has(p_request_id):
		return _handle_validate_completed(p_request_id, p_result)
	if p_request_id == _tracked_apply_request_id and not _tracked_apply_request_id.is_empty():
		return _handle_apply_completed(p_result)
	return false


## Returns the platform-conventional read-only path hint for user `config.json`.
static func resolve_user_config_path_hint() -> String:
	var operating_system: String = OS.get_name()
	if operating_system == "macOS":
		return "~/Library/Application Support/gdtest/config.json"
	if operating_system == "Windows":
		return "%APPDATA%\\gdtest\\config.json"
	var xdg_config_home: String = OS.get_environment("XDG_CONFIG_HOME").strip_edges()
	if not xdg_config_home.is_empty():
		return xdg_config_home.path_join("gdtest/config.json")
	return "~/.config/gdtest/config.json"


func _dispatch_validate() -> void:
	if _view_model == null or _bridge == null or not _view_model.can_execute_tests():
		return
	var settings_model: SettingsModel = _view_model.settings_model
	if settings_model.has_local_syntax_errors() or not settings_model.has_unsaved_changes():
		settings_model.set_validating(false)
		_view_model.settings_state_changed.emit()
		return
	if not _tracked_validate_request_id.is_empty():
		_bridge.cancel_request(_tracked_validate_request_id)
		_tracked_validate_request_id = ""
	var minimal_patch: Dictionary[String, Variant] = settings_model.build_minimal_patch(true)
	var patch_json: String = JSON.stringify(minimal_patch)
	var draft_revision: int = settings_model.draft_revision
	var request_id: String = _bridge.run_config(
			"validate",
			PackedStringArray(["--patch", patch_json])
	)
	if request_id.is_empty():
		settings_model.apply_validate_document(
				draft_revision,
				{},
				"Unable to launch gdtest config validate."
		)
		_view_model.settings_state_changed.emit()
		return
	_tracked_validate_request_id = request_id
	_validate_request_contexts[request_id] = { "draft_revision": draft_revision }


func _handle_show_completed(p_request_id: String, p_result: Dictionary[String, Variant]) -> bool:
	var context: Dictionary[String, Variant] = Framing.to_string_dict(
			_show_request_contexts[p_request_id]
	)
	_show_request_contexts.erase(p_request_id)
	if p_request_id == _tracked_show_request_id:
		_tracked_show_request_id = ""
	if bool(context.get("background", false)):
		ingest_background_show_result(p_result)
		return true
	var result_state: int = int(p_result.get("state", JsonlStreamParser.BridgeState.ERROR))
	if result_state == JsonlStreamParser.BridgeState.CANCELED:
		return true
	var preserve_draft: bool = bool(context.get("preserve_draft", true))
	var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
	var fallback_error: String = str(p_result.get("message", ""))
	var settings_model: SettingsModel = _view_model.settings_model
	var ok: bool = settings_model.apply_show_document(document, preserve_draft, fallback_error)
	if ok:
		_view_model.apply_config_document(document)
		config_synced.emit()
		if (
				preserve_draft
				and settings_model.has_unsaved_changes()
				and not settings_model.has_local_syntax_errors()
				and not settings_model.revision_conflict
				and settings_model.validated_draft_revision != settings_model.draft_revision
		):
			schedule_validation(true)
			return true
	_view_model.settings_state_changed.emit()
	return true


func _handle_validate_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> bool:
	var context: Dictionary[String, Variant] = Framing.to_string_dict(
			_validate_request_contexts[p_request_id]
	)
	_validate_request_contexts.erase(p_request_id)
	if p_request_id == _tracked_validate_request_id:
		_tracked_validate_request_id = ""
	var result_state: int = int(p_result.get("state", JsonlStreamParser.BridgeState.ERROR))
	if result_state == JsonlStreamParser.BridgeState.CANCELED:
		return true
	var draft_revision: int = int(context.get("draft_revision", -1))
	var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
	var fallback_error: String = str(p_result.get("message", ""))
	var settings_model: SettingsModel = _view_model.settings_model
	if settings_model.apply_validate_document(draft_revision, document, fallback_error):
		_view_model.settings_state_changed.emit()
	return true


func _handle_apply_completed(p_result: Dictionary[String, Variant]) -> bool:
	_tracked_apply_request_id = ""
	var document: Dictionary[String, Variant] = Framing.to_string_dict(p_result.get("document"))
	var fallback_error: String = str(p_result.get("message", ""))
	var settings_model: SettingsModel = _view_model.settings_model
	var applied: bool = settings_model.apply_apply_document(document, fallback_error)
	if applied:
		_view_model.apply_config_document(document)
		config_synced.emit()
		_view_model.settings_state_changed.emit()
		request_load(false)
		post_apply_sync_needed.emit()
	else:
		_view_model.settings_state_changed.emit()
	return true


func _on_bridge_request_completed(
		p_request_id: String,
		p_result: Dictionary[String, Variant]
) -> void:
	var command_kind: int = int(p_result.get("command_kind", JsonlStreamParser.CommandKind.RUN))
	if command_kind == JsonlStreamParser.CommandKind.CONFIG:
		handle_config_completed(p_request_id, p_result)


func _on_active_view_changed(p_active_view: int) -> void:
	if (
			p_active_view == EditorViewModel.WorkspaceView.SETTINGS
			and _view_model != null
			and not _view_model.settings_model.has_loaded
			and not _view_model.settings_model.loading
	):
		request_load(true)


func _cancel_pending_validation() -> void:
	_validate_debounce_armed = false
	_validate_debounce_deadline_msec = 0
	if _bridge != null and not _tracked_validate_request_id.is_empty():
		_bridge.cancel_request(_tracked_validate_request_id)
		_tracked_validate_request_id = ""
