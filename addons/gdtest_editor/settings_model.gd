## Pure state, provenance, validation, and minimal-patch model for the gdtest Settings view.
@tool
extends RefCounted

## Ownership tabs presented in the Settings left rail.
enum OwnershipScope { PROJECT, USER, EDITOR }

## Pure typed dictionary and framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Pure schema defaults, normalization, and formatting helper script.
const SchemaHelper = preload("res://addons/gdtest_editor/settings_schema_helper.gd")

## Canonical top-level `gdtest.json` key order.
const CANONICAL_PROJECT_KEYS: PackedStringArray = SchemaHelper.CANONICAL_PROJECT_KEYS
## Editable project setting field keys covered by the Settings form and minimal patches.
const EDITABLE_PROJECT_KEYS: PackedStringArray = SchemaHelper.EDITABLE_PROJECT_KEYS
## Canonical read-only user `config.json` key order.
const CANONICAL_USER_KEYS: PackedStringArray = SchemaHelper.CANONICAL_USER_KEYS
## Built-in fallback revision literal when `gdtest.json` does not exist on disk.
const REVISION_ABSENT: String = "absent"

## Active ownership scope selected in the Settings left rail (`OwnershipScope`).
var active_scope: int:
	get:
		return _active_scope

## Whether an initial `gdtest config show --json` snapshot has completed cleanly.
var has_loaded: bool:
	get:
		return _has_loaded

## Whether a `gdtest config show --json` load or reload request is currently in flight.
var loading: bool:
	get:
		return _loading

## Whether `gdtest.json` currently exists on disk according to the latest loaded snapshot.
var project_file_exists: bool:
	get:
		return _project_file_exists

## Exact content revision (`"absent"` or 64-char SHA-256 hex) of the loaded `gdtest.json`.
var loaded_revision: String:
	get:
		return _loaded_revision

## Config fingerprint of the loaded effective project configuration.
var config_fingerprint: String:
	get:
		return _config_fingerprint

## Monotonic counter incremented on every draft edit, reset, or revert.
var draft_revision: int:
	get:
		return _draft_revision

## Whether a debounced or in-flight `gdtest config validate --patch` request is pending.
var validating: bool:
	get:
		return _validating

## Whether the latest validation result for the current `draft_revision` succeeded.
var validation_valid: bool:
	get:
		return _validation_valid

## Draft revision verified by the latest authoritative validation result.
var validated_draft_revision: int:
	get:
		return _validated_draft_revision

## Whether a `gdtest config apply --patch` write request is currently in flight.
var applying: bool:
	get:
		return _applying

## Authoritative formatted `gdtest.json` preview string shown in the right JSON pane.
var preview_project_json: String:
	get:
		return _preview_project_json

## Non-empty error message when on-disk `gdtest.json` is malformed, unsafe, or unreadable.
var disk_load_error: String:
	get:
		return _disk_load_error

## Machine error code for `disk_load_error` (e.g. `config.invalid`, `config.unsafe_target`).
var disk_load_error_code: String:
	get:
		return _disk_load_error_code

## Offending field reported for `disk_load_error`, if any.
var disk_load_error_field: String:
	get:
		return _disk_load_error_field

## Whether an apply or validate detected an external revision change on `gdtest.json`.
var revision_conflict: bool:
	get:
		return _revision_conflict

## Human-readable explanation of the detected revision conflict.
var revision_conflict_message: String:
	get:
		return _revision_conflict_message

## Latest on-disk revision reported alongside a revision conflict, if available.
var revision_conflict_disk_revision: String:
	get:
		return _revision_conflict_disk_revision

## Non-empty error message when `gdtest config apply` failed for a non-conflict reason.
var apply_error: String:
	get:
		return _apply_error

## Non-empty transient status notice shown after Apply or Revert.
var status_notice: String:
	get:
		return _status_notice

## Whether `status_notice` represents a positive completion outcome.
var status_notice_is_success: bool:
	get:
		return _status_notice_is_success

## Whether the read-only user config file exists on disk.
var user_file_exists: bool:
	get:
		return _user_file_exists

## Display path hint for the read-only user configuration file.
var user_config_path_hint: String:
	get:
		return _user_config_path_hint

var _active_scope: int = OwnershipScope.PROJECT
var _has_loaded: bool = false
var _loading: bool = false
var _project_file_exists: bool = false
var _loaded_revision: String = REVISION_ABSENT
var _config_fingerprint: String = ""
var _effective_project: Dictionary[String, Variant] = {}
var _sources: Dictionary[String, String] = {}
var _project_overrides: Dictionary[String, Variant] = {}
var _profiles: Array[Dictionary] = []
var _test_doubles: Array[Dictionary] = []
var _user_file_exists: bool = false
var _user_effective: Dictionary[String, Variant] = {}
var _user_sources: Dictionary[String, String] = {}
var _user_config_path_hint: String = ""
var _schema_constraints: Dictionary[String, Variant] = {}

var _draft_set: Dictionary[String, Variant] = {}
var _draft_reset: PackedStringArray = PackedStringArray()
var _draft_raw_inputs: Dictionary[String, String] = {}
var _local_field_errors: Dictionary[String, String] = {}
var _draft_revision: int = 0

var _validating: bool = false
var _validation_valid: bool = true
var _validated_draft_revision: int = 0
var _preview_project_json: String = "{}\n"
var _preview_effective: Dictionary[String, Variant] = {}
var _preview_sources: Dictionary[String, String] = {}
var _remote_field_errors: Dictionary[String, String] = {}
var _general_errors: PackedStringArray = PackedStringArray()

var _applying: bool = false
var _disk_load_error: String = ""
var _disk_load_error_code: String = ""
var _disk_load_error_field: String = ""
var _revision_conflict: bool = false
var _revision_conflict_message: String = ""
var _revision_conflict_disk_revision: String = ""
var _apply_error: String = ""
var _status_notice: String = ""
var _status_notice_is_success: bool = false


func _init() -> void:
	_reset_defaults()


## Clears all loaded snapshot, draft, validation, and conflict state (e.g. on project switch).
func clear_all_state() -> void:
	_active_scope = OwnershipScope.PROJECT
	_has_loaded = false
	_loading = false
	_project_file_exists = false
	_loaded_revision = REVISION_ABSENT
	_config_fingerprint = ""
	_project_overrides.clear()
	_profiles.clear()
	_test_doubles.clear()
	_user_file_exists = false
	_schema_constraints.clear()
	_draft_set.clear()
	_draft_reset = PackedStringArray()
	_draft_raw_inputs.clear()
	_local_field_errors.clear()
	_draft_revision += 1
	_validating = false
	_validation_valid = true
	_validated_draft_revision = _draft_revision
	_preview_project_json = "{}\n"
	_preview_effective.clear()
	_preview_sources.clear()
	_remote_field_errors.clear()
	_general_errors = PackedStringArray()
	_applying = false
	_disk_load_error = ""
	_disk_load_error_code = ""
	_disk_load_error_field = ""
	_revision_conflict = false
	_revision_conflict_message = ""
	_revision_conflict_disk_revision = ""
	_apply_error = ""
	_status_notice = ""
	_status_notice_is_success = false
	_reset_defaults()


## Selects the active ownership scope (`OwnershipScope.PROJECT`, `USER`, or `EDITOR`).
func set_active_scope(p_scope: int) -> bool:
	var normalized: int = clampi(p_scope, OwnershipScope.PROJECT, OwnershipScope.EDITOR)
	if normalized == _active_scope:
		return false
	_active_scope = normalized
	return true


## Updates the display path hint for the read-only user config file.
func set_user_config_path_hint(p_path_hint: String) -> void:
	_user_config_path_hint = p_path_hint.strip_edges()


## Marks a `config show` load/reload as in progress or idle.
func set_loading(p_loading: bool) -> void:
	_loading = p_loading


## Marks debounced or in-flight `config validate --patch` state.
func set_validating(p_validating: bool) -> void:
	_validating = p_validating


## Marks whether `config apply --patch` is currently executing to suppress double submission.
func set_applying(p_applying: bool) -> void:
	_applying = p_applying
	if p_applying:
		_apply_error = ""
		_status_notice = ""


## Records or clears a non-conflict action or apply error message for the Settings banner.
func set_apply_error(p_message: String) -> void:
	_apply_error = p_message.strip_edges()
	if not _apply_error.is_empty():
		_status_notice = ""
		_status_notice_is_success = false


## Returns whether the user has any pending edits, resets, or invalid raw inputs in the draft.
func has_unsaved_changes() -> bool:
	return (
			not _draft_set.is_empty()
			or not _draft_reset.is_empty()
			or not _draft_raw_inputs.is_empty()
	)


## Returns whether any local input syntax error currently prevents CLI validation or Apply.
func has_local_syntax_errors() -> bool:
	return not _local_field_errors.is_empty()


## Returns whether the current draft can be atomically applied to `gdtest.json`.
func can_apply(p_cli_ready: bool, p_runtime_healthy: bool) -> bool:
	return (
			p_cli_ready
			and p_runtime_healthy
			and _has_loaded
			and _disk_load_error.is_empty()
			and has_unsaved_changes()
			and not _applying
			and not _validating
			and not _revision_conflict
			and _local_field_errors.is_empty()
			and _validation_valid
			and _validated_draft_revision == _draft_revision
	)


## Returns the human-readable reason Apply is currently disabled, or empty when Apply is ready.
func apply_disabled_reason(p_cli_ready: bool, p_runtime_healthy: bool) -> String:
	var reason: String = ""
	if not p_runtime_healthy:
		reason = "Install or update addons/gdtest before editing project settings."
	elif not p_cli_ready:
		reason = "gdtest CLI validator is unavailable; unsaved draft is preserved."
	elif not _disk_load_error.is_empty():
		reason = "Repair malformed gdtest.json on disk and reload before applying."
	elif not _has_loaded:
		reason = "Loading current project configuration..."
	elif _revision_conflict:
		reason = "gdtest.json changed externally on disk. Reload from disk before applying."
	elif _applying:
		reason = "Applying changes to gdtest.json..."
	elif not has_unsaved_changes():
		reason = "No unsaved project changes to apply."
	elif not _local_field_errors.is_empty():
		var first_key: String = str(_local_field_errors.keys()[0])
		reason = str(_local_field_errors[first_key])
	elif _validating or _validated_draft_revision != _draft_revision:
		reason = "Validating changes with gdtest config validate..."
	elif not _validation_valid:
		var all_errors: Dictionary[String, String] = get_all_field_errors()
		if not all_errors.is_empty():
			reason = str(all_errors[str(all_errors.keys()[0])])
		elif not _general_errors.is_empty():
			reason = _general_errors[0]
		else:
			reason = "Fix validation errors before applying."
	return reason


## Updates one text, comma-separated list, integer, or duration field in the unsaved draft.
func set_field_text_input(p_field_key: String, p_raw_text: String) -> bool:
	if not EDITABLE_PROJECT_KEYS.has(p_field_key):
		return false
	_status_notice = ""
	_apply_error = ""
	if SchemaHelper.is_integer_field(p_field_key):
		return _apply_integer_input(p_field_key, p_raw_text)
	var had_prior_input_or_error: bool = (
			_local_field_errors.has(p_field_key)
			or _draft_raw_inputs.has(p_field_key)
	)
	if SchemaHelper.is_string_array_field(p_field_key):
		var parsed_items: Array[String] = SchemaHelper.parse_comma_list(p_raw_text)
		_draft_raw_inputs.erase(p_field_key)
		_local_field_errors.erase(p_field_key)
		var changed: bool = _record_parsed_draft_value(p_field_key, parsed_items)
		if _draft_set.has(p_field_key):
			_draft_raw_inputs[p_field_key] = p_raw_text
		elif not changed and had_prior_input_or_error:
			_bump_draft_revision()
			return true
		return changed
	var trimmed: String = p_raw_text.strip_edges()
	_draft_raw_inputs.erase(p_field_key)
	_local_field_errors.erase(p_field_key)
	var changed_scalar: bool = _record_parsed_draft_value(p_field_key, trimmed)
	if _draft_set.has(p_field_key):
		_draft_raw_inputs[p_field_key] = p_raw_text
	elif not changed_scalar and had_prior_input_or_error:
		_bump_draft_revision()
		return true
	return changed_scalar


## Updates one enum field (`partition`, `only_mode`, `leak_check.policy`) in the unsaved draft.
func set_field_enum_value(p_field_key: String, p_value: String) -> bool:
	if not SchemaHelper.is_enum_field(p_field_key):
		return false
	_status_notice = ""
	_apply_error = ""
	_draft_raw_inputs.erase(p_field_key)
	_local_field_errors.erase(p_field_key)
	return _record_parsed_draft_value(p_field_key, p_value.strip_edges())


## Marks a project override to be unset (`reset`) or clears an unsaved edit on an inherited field.
func reset_field_override(p_field_key: String) -> bool:
	if not EDITABLE_PROJECT_KEYS.has(p_field_key):
		return false
	_status_notice = ""
	_apply_error = ""
	var had_draft: bool = (
			_draft_set.has(p_field_key)
			or _draft_raw_inputs.has(p_field_key)
			or _local_field_errors.has(p_field_key)
	)
	_draft_set.erase(p_field_key)
	_draft_raw_inputs.erase(p_field_key)
	_local_field_errors.erase(p_field_key)
	var changed: bool = had_draft
	if is_saved_project_override(p_field_key) and not _draft_reset.has(p_field_key):
		_draft_reset.append(p_field_key)
		changed = true
	if changed:
		_bump_draft_revision()
	return changed


## Previews resetting all editable project overrides back to inherited defaults without writing.
func preview_defaults() -> bool:
	_status_notice = ""
	_apply_error = ""
	var changed: bool = (
			not _draft_set.is_empty()
			or not _draft_raw_inputs.is_empty()
			or not _local_field_errors.is_empty()
	)
	_draft_set.clear()
	_draft_raw_inputs.clear()
	_local_field_errors.clear()
	for field_key: String in EDITABLE_PROJECT_KEYS:
		if is_saved_project_override(field_key) and not _draft_reset.has(field_key):
			_draft_reset.append(field_key)
			changed = true
	if changed:
		_bump_draft_revision()
		_status_notice = "Previewing built-in defaults — click Apply to write or Revert to cancel."
		_status_notice_is_success = false
	else:
		_status_notice = "Already using inherited defaults for all editable project settings."
		_status_notice_is_success = false
	return changed


## Discards all unsaved draft edits, validation errors, and conflicts with zero disk writes.
func revert_draft() -> bool:
	var had_changes: bool = (
			has_unsaved_changes()
			or not _remote_field_errors.is_empty()
			or not _general_errors.is_empty()
			or not _apply_error.is_empty()
			or _revision_conflict
	)
	_draft_set.clear()
	_draft_reset = PackedStringArray()
	_draft_raw_inputs.clear()
	_local_field_errors.clear()
	_remote_field_errors.clear()
	_general_errors = PackedStringArray()
	_apply_error = ""
	_revision_conflict = false
	_revision_conflict_message = ""
	_revision_conflict_disk_revision = ""
	_validating = false
	_validation_valid = true
	_draft_revision += 1
	_validated_draft_revision = _draft_revision
	_preview_effective = Framing.clone_dict(_effective_project)
	_preview_sources = _sources.duplicate()
	_preview_project_json = SchemaHelper.format_project_overrides_json(_project_overrides)
	if had_changes:
		_status_notice = "Reverted unsaved changes."
		_status_notice_is_success = false
	return had_changes


## Builds the minimal project-only JSON patch (`expected_revision?`, `set?`, `reset?`).
func build_minimal_patch(p_include_expected_revision: bool = true) -> Dictionary[String, Variant]:
	return SchemaHelper.build_minimal_patch(
			_loaded_revision,
			_draft_set,
			_draft_reset,
			p_include_expected_revision
	)


## Applies a completed `gdtest config show --json` document while optionally preserving draft edits.
func apply_show_document(
		p_document: Dictionary[String, Variant],
		p_preserve_draft: bool = true,
		p_fallback_error: String = ""
) -> bool:
	_loading = false
	if str(p_document.get("status", "")) != "ok":
		var diagnostics: Array[Dictionary] = SchemaHelper.extract_diagnostics(p_document)
		var first_message: String = str(
				diagnostics[0].get("message", "")
		) if not diagnostics.is_empty() else p_fallback_error
		if first_message.is_empty():
			first_message = "Unable to inspect gdtest.json configuration."
		_disk_load_error = first_message
		_disk_load_error_code = str(
				diagnostics[0].get("code", "config.invalid")
		) if not diagnostics.is_empty() else "config.invalid"
		_disk_load_error_field = str(
				diagnostics[0].get("field", "")
		) if not diagnostics.is_empty() else ""
		return false

	if p_preserve_draft and _has_loaded and has_unsaved_changes():
		var incoming_project_file: Dictionary[String, Variant] = Framing.to_string_dict(
				p_document.get("project_file")
		)
		if not incoming_project_file.is_empty():
			var incoming_revision: String = str(
					incoming_project_file.get("revision", REVISION_ABSENT)
			).strip_edges()
			if incoming_revision.is_empty():
				incoming_revision = REVISION_ABSENT
			if incoming_revision != _loaded_revision:
				_record_revision_conflict(
						"gdtest.json changed externally on disk; reload configuration and retry.",
						p_document
				)
				return false

	_disk_load_error = ""
	_disk_load_error_code = ""
	_disk_load_error_field = ""
	_has_loaded = true
	_ingest_project_snapshot(p_document)
	_ingest_user_snapshot(p_document)
	_ingest_schema(p_document)
	if not p_preserve_draft:
		_clear_draft_and_conflicts()
	if not has_unsaved_changes():
		_preview_effective = Framing.clone_dict(_effective_project)
		_preview_sources = _sources.duplicate()
		_preview_project_json = SchemaHelper.format_project_overrides_json(_project_overrides)
		_validated_draft_revision = _draft_revision
		_validation_valid = true
	return true


## Applies a `gdtest config validate --json --patch` result if it matches the latest draft revision.
func apply_validate_document(
		p_draft_revision: int,
		p_document: Dictionary[String, Variant],
		p_fallback_error: String = ""
) -> bool:
	if p_draft_revision != _draft_revision:
		return false
	_validating = false
	_remote_field_errors.clear()
	_general_errors = PackedStringArray()
	if str(p_document.get("status", "")) == "ok" and bool(p_document.get("valid", false)):
		_validation_valid = true
		_validated_draft_revision = p_draft_revision
		_revision_conflict = false
		_revision_conflict_message = ""
		_revision_conflict_disk_revision = ""
		var formatted: String = str(p_document.get("project_json", ""))
		if not formatted.is_empty():
			_preview_project_json = formatted
		var effective_object: Dictionary[String, Variant] = Framing.to_string_dict(
				p_document.get("effective")
		)
		if not effective_object.is_empty():
			_preview_effective = SchemaHelper.flatten_effective_project(effective_object)
		var next_sources: Dictionary[String, Variant] = Framing.to_string_dict(
				p_document.get("sources")
		)
		if not next_sources.is_empty():
			_preview_sources.clear()
			for source_key: String in next_sources.keys():
				_preview_sources[source_key] = str(next_sources[source_key])
		return true

	_validation_valid = false
	_validated_draft_revision = p_draft_revision
	var diagnostics: Array[Dictionary] = SchemaHelper.extract_diagnostics(p_document)
	if diagnostics.is_empty():
		var fallback: String = (
				p_fallback_error if not p_fallback_error.is_empty()
				else "Configuration validation failed."
		)
		_general_errors.append(fallback)
		return true
	for raw_diagnostic: Variant in diagnostics:
		var diagnostic: Dictionary[String, Variant] = Framing.to_string_dict(raw_diagnostic)
		var code: String = str(diagnostic.get("code", ""))
		var field: String = str(diagnostic.get("field", "")).strip_edges()
		var message: String = str(diagnostic.get("message", "Configuration validation failed."))
		if code == "config.revision_mismatch":
			_record_revision_conflict(message, p_document)
		elif not field.is_empty() and SchemaHelper.is_known_error_field(field):
			_remote_field_errors[field] = message
		else:
			_general_errors.append(message)
	return true


## Applies a completed `gdtest config apply --json --patch` result, failing closed on any error.
func apply_apply_document(
		p_document: Dictionary[String, Variant],
		p_fallback_error: String = ""
) -> bool:
	_applying = false
	if str(p_document.get("status", "")) == "ok" and bool(p_document.get("applied", false)):
		_disk_load_error = ""
		_disk_load_error_code = ""
		_disk_load_error_field = ""
		_has_loaded = true
		_ingest_project_snapshot(p_document)
		var next_revision: String = str(p_document.get("next_revision", "")).strip_edges()
		if not next_revision.is_empty():
			_loaded_revision = next_revision
		_clear_draft_and_conflicts()
		var applied_json: String = str(p_document.get("project_json", ""))
		_preview_project_json = (
				applied_json if not applied_json.is_empty()
				else SchemaHelper.format_project_overrides_json(_project_overrides)
		)
		_preview_effective = Framing.clone_dict(_effective_project)
		_preview_sources = _sources.duplicate()
		var changed_disk: bool = bool(p_document.get("changed", true))
		_status_notice = (
				"Applied changes to gdtest.json." if changed_disk
				else "No file changes needed — gdtest.json already matches."
		)
		_status_notice_is_success = true
		return true

	_status_notice = ""
	_status_notice_is_success = false
	var diagnostics: Array[Dictionary] = SchemaHelper.extract_diagnostics(p_document)
	if diagnostics.is_empty():
		_apply_error = (
				p_fallback_error if not p_fallback_error.is_empty()
				else "Failed to apply configuration changes to gdtest.json."
		)
		return false
	for raw_diagnostic: Variant in diagnostics:
		var diagnostic: Dictionary[String, Variant] = Framing.to_string_dict(raw_diagnostic)
		var code: String = str(diagnostic.get("code", ""))
		var field: String = str(diagnostic.get("field", "")).strip_edges()
		var message: String = str(diagnostic.get("message", "Failed to apply configuration."))
		if code == "config.revision_mismatch":
			_record_revision_conflict(message, p_document)
		elif not field.is_empty() and SchemaHelper.is_known_error_field(field):
			_remote_field_errors[field] = message
			_validation_valid = false
			if _apply_error.is_empty():
				_apply_error = message
		else:
			_apply_error = message
	return false


## Returns whether `p_field_key` is explicitly overridden in the loaded `gdtest.json`.
func is_saved_project_override(p_field_key: String) -> bool:
	return SchemaHelper.has_saved_override(_project_overrides, p_field_key)


## Returns whether the per-field Reset button should be enabled for `p_field_key`.
func can_reset_field(p_field_key: String) -> bool:
	if _draft_set.has(p_field_key) or _draft_raw_inputs.has(p_field_key):
		return true
	return is_saved_project_override(p_field_key) and not _draft_reset.has(p_field_key)


## Returns the provenance badge tag (`project`, `user`, `default`, `invocation`, `draft`, `reset`).
func get_field_provenance(p_field_key: String) -> String:
	if _draft_reset.has(p_field_key):
		return "reset"
	if _draft_set.has(p_field_key) or _draft_raw_inputs.has(p_field_key):
		return "draft"
	return str(_sources.get(p_field_key, "default"))


## Returns the current editable text value to display in a form input for `p_field_key`.
func get_field_display_text(p_field_key: String) -> String:
	if _draft_raw_inputs.has(p_field_key):
		return _draft_raw_inputs[p_field_key]
	var value: Variant = get_field_display_value(p_field_key)
	if SchemaHelper.is_string_array_field(p_field_key):
		var items: PackedStringArray = PackedStringArray()
		for item: Variant in Framing.to_variant_array(value):
			items.append(str(item))
		return ", ".join(items)
	return str(value)


## Returns the current effective or draft value for `p_field_key`.
func get_field_display_value(p_field_key: String) -> Variant:
	if _draft_set.has(p_field_key):
		return _draft_set[p_field_key]
	if _draft_reset.has(p_field_key):
		return SchemaHelper.resolve_inherited_fallback(
				p_field_key,
				_user_effective,
				_schema_constraints
		)
	return _get_saved_effective_value(p_field_key)


## Returns the merged map of local and CLI field-level validation errors.
func get_all_field_errors() -> Dictionary[String, String]:
	var combined: Dictionary[String, String] = {}
	for field_key: String in _remote_field_errors.keys():
		combined[field_key] = _remote_field_errors[field_key]
	for field_key: String in _local_field_errors.keys():
		combined[field_key] = _local_field_errors[field_key]
	return combined


## Returns the validation error message for one field key, or empty when valid.
func get_field_error(p_field_key: String) -> String:
	if _local_field_errors.has(p_field_key):
		return _local_field_errors[p_field_key]
	return str(_remote_field_errors.get(p_field_key, ""))


## Returns a copy of non-field-specific validation errors.
func get_general_errors() -> PackedStringArray:
	return _general_errors.duplicate()


## Returns the legal enum choices for `p_field_key` from schema metadata or built-in defaults.
func get_enum_options(p_field_key: String) -> PackedStringArray:
	var constraint: Dictionary[String, Variant] = Framing.to_string_dict(
			_schema_constraints.get(p_field_key)
	)
	var raw_values: Array[Variant] = Framing.array_field(constraint, "values")
	if not raw_values.is_empty():
		var options: PackedStringArray = PackedStringArray()
		for item: Variant in raw_values:
			options.append(str(item))
		return options
	return SchemaHelper.default_enum_options(p_field_key)


## Returns the read-only effective user configuration map.
func get_user_effective() -> Dictionary[String, Variant]:
	return Framing.clone_dict(_user_effective)


## Returns the read-only user provenance map (`"user"` or `"default"`).
func get_user_sources() -> Dictionary[String, String]:
	return _user_sources.duplicate()


## Returns the effective user daemon worker limit (`max_workers`) for explaining `jobs = 0 (auto)`.
func get_user_max_workers() -> int:
	return maxi(1, int(_user_effective.get("max_workers", 4)))


## Returns a defensive copy of configured project profile summaries.
func get_profiles() -> Array[Dictionary]:
	return _profiles.duplicate(true)


## Returns a defensive copy of configured project test double entries.
func get_test_doubles() -> Array[Dictionary]:
	return _test_doubles.duplicate(true)


## Returns a concise summary of the minimal pending patch (`set` / `reset` keys), or empty.
func format_pending_patch_summary() -> String:
	return SchemaHelper.format_pending_patch_summary(_draft_set, _draft_reset)


func _reset_defaults() -> void:
	_effective_project = SchemaHelper.default_effective_project()
	_sources.clear()
	for field_key: String in EDITABLE_PROJECT_KEYS:
		_sources[field_key] = "default"
	_user_effective = SchemaHelper.default_effective_user()
	_user_sources.clear()
	for user_key: String in CANONICAL_USER_KEYS:
		_user_sources[user_key] = "default"
	_preview_effective = Framing.clone_dict(_effective_project)
	_preview_sources = _sources.duplicate()


func _clear_draft_and_conflicts() -> void:
	_draft_set.clear()
	_draft_reset = PackedStringArray()
	_draft_raw_inputs.clear()
	_local_field_errors.clear()
	_remote_field_errors.clear()
	_general_errors = PackedStringArray()
	_apply_error = ""
	_revision_conflict = false
	_revision_conflict_message = ""
	_revision_conflict_disk_revision = ""
	_draft_revision += 1
	_validated_draft_revision = _draft_revision
	_validation_valid = true


func _apply_integer_input(p_field_key: String, p_raw_text: String) -> bool:
	var trimmed: String = p_raw_text.strip_edges()
	var normalized: String = SchemaHelper.normalize_strict_integer_string(trimmed)
	if normalized.is_empty():
		_draft_raw_inputs[p_field_key] = p_raw_text
		_draft_set.erase(p_field_key)
		_remove_from_draft_reset(p_field_key)
		_local_field_errors[p_field_key] = "%s must be an integer" % p_field_key
		_bump_draft_revision()
		return true
	var had_prior_input_or_error: bool = (
			_local_field_errors.has(p_field_key)
			or _draft_raw_inputs.has(p_field_key)
	)
	var parsed_integer: int = normalized.to_int()
	_local_field_errors.erase(p_field_key)
	_draft_raw_inputs.erase(p_field_key)
	var changed: bool = _record_parsed_draft_value(p_field_key, parsed_integer)
	if _draft_set.has(p_field_key):
		_draft_raw_inputs[p_field_key] = trimmed
	elif not changed and had_prior_input_or_error:
		_bump_draft_revision()
		return true
	return changed


func _record_parsed_draft_value(p_field_key: String, p_value: Variant) -> bool:
	var was_set: bool = _draft_set.has(p_field_key)
	var previous_set_value: Variant = _draft_set.get(p_field_key)
	var was_reset: bool = _draft_reset.has(p_field_key)
	_remove_from_draft_reset(p_field_key)

	var baseline_matches: bool = false
	if is_saved_project_override(p_field_key):
		baseline_matches = SchemaHelper.values_equal(
				p_value,
				_get_saved_override_value(p_field_key)
		)
	else:
		baseline_matches = SchemaHelper.values_equal(
				p_value,
				_get_saved_effective_value(p_field_key)
		)

	if baseline_matches:
		_draft_set.erase(p_field_key)
		if was_set or was_reset:
			_bump_draft_revision()
			return true
		return false

	if was_set and not was_reset and SchemaHelper.values_equal(previous_set_value, p_value):
		return false
	_draft_set[p_field_key] = p_value
	_bump_draft_revision()
	return true


func _bump_draft_revision() -> void:
	_draft_revision += 1
	_remote_field_errors.clear()
	_general_errors = PackedStringArray()
	if not _local_field_errors.is_empty():
		_validation_valid = false
		_validating = false
	elif not has_unsaved_changes():
		_validation_valid = true
		_validated_draft_revision = _draft_revision
		_validating = false
		_preview_effective = Framing.clone_dict(_effective_project)
		_preview_sources = _sources.duplicate()
		_preview_project_json = SchemaHelper.format_project_overrides_json(_project_overrides)
	else:
		_validation_valid = false


func _ingest_project_snapshot(p_document: Dictionary[String, Variant]) -> void:
	var project_file: Dictionary[String, Variant] = Framing.to_string_dict(
			p_document.get("project_file")
	)
	if not project_file.is_empty():
		_project_file_exists = bool(project_file.get("exists", false))
		_loaded_revision = str(project_file.get("revision", REVISION_ABSENT)).strip_edges()
		if _loaded_revision.is_empty():
			_loaded_revision = REVISION_ABSENT
	var fingerprint: String = str(p_document.get("config_fingerprint", "")).strip_edges()
	if not fingerprint.is_empty():
		_config_fingerprint = fingerprint
	var effective_object: Dictionary[String, Variant] = Framing.to_string_dict(
			p_document.get("effective")
	)
	if not effective_object.is_empty():
		_effective_project = SchemaHelper.flatten_effective_project(effective_object)
		_test_doubles.clear()
		for double_variant: Variant in Framing.array_field(effective_object, "test_doubles"):
			if typeof(double_variant) == TYPE_DICTIONARY:
				_test_doubles.append(Framing.to_string_dict(double_variant))
	var raw_sources: Dictionary[String, Variant] = Framing.to_string_dict(p_document.get("sources"))
	if not raw_sources.is_empty():
		_sources.clear()
		for source_key: String in raw_sources.keys():
			_sources[source_key] = str(raw_sources[source_key])
	if p_document.has("project_overrides"):
		_project_overrides = Framing.to_string_dict(p_document.get("project_overrides"))
	if p_document.has("profiles"):
		_profiles.clear()
		for profile_variant: Variant in Framing.array_field(p_document, "profiles"):
			if typeof(profile_variant) == TYPE_DICTIONARY:
				_profiles.append(Framing.to_string_dict(profile_variant))


func _ingest_user_snapshot(p_document: Dictionary[String, Variant]) -> void:
	var user_section: Dictionary[String, Variant] = Framing.to_string_dict(p_document.get("user"))
	if user_section.is_empty():
		return
	_user_file_exists = bool(user_section.get("exists", false))
	var user_effective_object: Dictionary[String, Variant] = Framing.to_string_dict(
			user_section.get("effective")
	)
	if not user_effective_object.is_empty():
		_user_effective = user_effective_object
	var raw_user_sources: Dictionary[String, Variant] = Framing.to_string_dict(
			user_section.get("sources")
	)
	if not raw_user_sources.is_empty():
		_user_sources.clear()
		for user_key: String in raw_user_sources.keys():
			_user_sources[user_key] = str(raw_user_sources[user_key])


func _ingest_schema(p_document: Dictionary[String, Variant]) -> void:
	var schema_object: Dictionary[String, Variant] = Framing.to_string_dict(
			p_document.get("schema")
	)
	if schema_object.is_empty():
		return
	var constraints: Dictionary[String, Variant] = Framing.to_string_dict(
			schema_object.get("constraints")
	)
	if not constraints.is_empty():
		_schema_constraints = constraints


func _record_revision_conflict(p_message: String, p_document: Dictionary[String, Variant]) -> void:
	_revision_conflict = true
	_revision_conflict_message = p_message
	var project_file: Dictionary[String, Variant] = Framing.to_string_dict(
			p_document.get("project_file")
	)
	_revision_conflict_disk_revision = str(project_file.get("revision", "")).strip_edges()


func _get_saved_effective_value(p_field_key: String) -> Variant:
	if _effective_project.has(p_field_key):
		return _effective_project[p_field_key]
	return SchemaHelper.resolve_inherited_fallback(
			p_field_key,
			_user_effective,
			_schema_constraints
	)


func _get_saved_override_value(p_field_key: String) -> Variant:
	return SchemaHelper.get_saved_override_value(_project_overrides, p_field_key)


func _remove_from_draft_reset(p_field_key: String) -> void:
	var updated: PackedStringArray = PackedStringArray()
	for existing: String in _draft_reset:
		if existing != p_field_key:
			updated.append(existing)
	_draft_reset = updated
