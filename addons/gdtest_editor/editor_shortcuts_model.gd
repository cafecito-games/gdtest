## Configurable editor shortcut registry, EditorSettings persistence, and conflict detection model.
@tool
extends RefCounted

## Emitted whenever shortcut bindings or detected conflicts change.
signal shortcuts_changed

## Stable command identifier for running all tests.
const COMMAND_RUN_ALL: String = "run_all"
## Stable command identifier for running the test case under the active editor cursor.
const COMMAND_RUN_UNDER_CURSOR: String = "run_under_cursor"
## Stable command identifier for rerunning the last recorded selection.
const COMMAND_RUN_LAST_SELECTION: String = "run_last_selection"
## Stable command identifier for navigating to the next failing test case.
const COMMAND_NEXT_FAILURE: String = "next_failure"
## Stable command identifier for toggling opt-in watch mode.
const COMMAND_TOGGLE_WATCH: String = "toggle_watch"
## Stable command identifier for stopping the active test run or watch process.
const COMMAND_STOP_ACTIVE: String = "stop_active"

## EditorSettings prefix under which `gdtest` stores configurable local shortcuts.
const SETTINGS_PREFIX: String = "gdtest/shortcuts/"
## EditorSettings shortcut registry prefix for `gdtest` commands.
const SHORTCUT_PATH_PREFIX: String = "gdtest/"

## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")


class _CommandEntry extends RefCounted:
	var command_id: String = ""
	var label: String = ""
	var menu_label: String = ""
	var description: String = ""
	var settings_path: String = ""
	var shortcut_path: String = ""
	var default_event: InputEventKey = null
	var current_event: InputEventKey = null
	var conflicts: Array[Dictionary] = []
	var has_editor_conflict: bool = false


var _command_order: Array[String] = []
var _commands: Dictionary[String, _CommandEntry] = {}
var _conflict_count: int = 0


func _init() -> void:
	_register_defaults()


## Returns the ordered command definitions with current bindings, defaults, and conflicts.
func get_command_entries() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	for command_id: String in _command_order:
		entries.append(_build_entry_snapshot(command_id))
	return entries


## Returns one command definition snapshot by `p_command_id`, or an empty dictionary when unknown.
func get_command_entry(p_command_id: String) -> Dictionary[String, Variant]:
	if not _commands.has(p_command_id):
		return {}
	return _build_entry_snapshot(p_command_id)


## Returns the total number of `gdtest` commands currently affected by a shortcut conflict.
func get_conflict_count() -> int:
	return _conflict_count


## Loads persisted local shortcut bindings from `EditorSettings` (never touching `gdtest.json`).
func load_from_settings(
		p_editor_settings: Object,
		p_external_shortcuts: Dictionary[String, Shortcut] = {}
) -> void:
	for command_id: String in _command_order:
		var command_data: _CommandEntry = _commands[command_id]
		var loaded_event: InputEventKey = clone_key_event(command_data.default_event)
		if p_editor_settings != null and p_editor_settings.has_method(&"has_setting"):
			if bool(p_editor_settings.call(&"has_setting", command_data.settings_path)):
				var stored_value: Variant = p_editor_settings.call(
						&"get_setting",
						command_data.settings_path
				)
				loaded_event = _extract_key_event(stored_value)
		command_data.current_event = loaded_event
		_sync_shortcut_resource(p_editor_settings, command_data)
	detect_conflicts(p_external_shortcuts)


## Sets or clears the key for `p_command_id`, persists to EditorSettings, and checks conflicts.
func set_command_key(
		p_command_id: String,
		p_event: InputEventKey,
		p_editor_settings: Object = null,
		p_external_shortcuts: Dictionary[String, Shortcut] = {}
) -> bool:
	if not _commands.has(p_command_id):
		return false
	var command_data: _CommandEntry = _commands[p_command_id]
	command_data.current_event = clone_key_event(p_event) if p_event != null else null
	_persist_command_to_settings(p_editor_settings, command_data)
	detect_conflicts(p_external_shortcuts)
	return true


## Resets one command back to its conflict-free default binding and persists to `EditorSettings`.
func reset_command_to_default(
		p_command_id: String,
		p_editor_settings: Object = null,
		p_external_shortcuts: Dictionary[String, Shortcut] = {}
) -> bool:
	if not _commands.has(p_command_id):
		return false
	var command_data: _CommandEntry = _commands[p_command_id]
	command_data.current_event = clone_key_event(command_data.default_event)
	_persist_command_to_settings(p_editor_settings, command_data)
	detect_conflicts(p_external_shortcuts)
	return true


## Resets every `gdtest` command back to its conflict-free default binding.
func reset_all_to_defaults(
		p_editor_settings: Object = null,
		p_external_shortcuts: Dictionary[String, Shortcut] = {}
) -> void:
	for command_id: String in _command_order:
		var command_data: _CommandEntry = _commands[command_id]
		command_data.current_event = clone_key_event(command_data.default_event)
		_persist_command_to_settings(p_editor_settings, command_data)
	detect_conflicts(p_external_shortcuts)


## Detects both external Godot editor shortcut collisions and internal `gdtest` duplicate bindings.
func detect_conflicts(p_external_shortcuts: Dictionary[String, Shortcut] = {}) -> int:
	_conflict_count = 0
	for command_id: String in _command_order:
		var command_data: _CommandEntry = _commands[command_id]
		var current_event: InputEventKey = command_data.current_event
		var conflicts: Array[Dictionary] = []
		var has_editor_conflict: bool = false
		if current_event != null:
			for other_id: String in _command_order:
				if other_id == command_id:
					continue
				var other_data: _CommandEntry = _commands[other_id]
				if (
						other_data.current_event != null
						and events_equal(current_event, other_data.current_event)
				):
					conflicts.append(
							{
								"kind": "gdtest",
								"target": other_id,
								"label": "gdtest: %s" % other_data.label,
							}
					)
			var external_paths: Array[String] = []
			for shortcut_path: String in p_external_shortcuts.keys():
				if shortcut_path.begins_with(SHORTCUT_PATH_PREFIX):
					continue
				var shortcut_resource: Shortcut = p_external_shortcuts[shortcut_path]
				if (
						shortcut_resource != null
						and shortcut_matches_key(shortcut_resource, current_event)
				):
					external_paths.append(shortcut_path)
			external_paths.sort()
			for shortcut_path: String in external_paths:
				has_editor_conflict = true
				conflicts.append(
						{ "kind": "editor", "target": shortcut_path, "label": shortcut_path }
				)
		command_data.conflicts = conflicts
		command_data.has_editor_conflict = has_editor_conflict
		if not conflicts.is_empty():
			_conflict_count += 1

	shortcuts_changed.emit()
	return _conflict_count


## Matches `p_event` fail-safe without consuming keys colliding with Godot or duplicates.
func match_event(p_event: InputEventKey) -> Dictionary[String, Variant]:
	if p_event == null or not p_event.pressed or p_event.echo:
		return { "matched": false, "blocked_by_conflict": false, "command_id": "", "conflicts": [] }
	for command_id: String in _command_order:
		var command_data: _CommandEntry = _commands[command_id]
		if (
				command_data.current_event == null
				or not events_equal(command_data.current_event, p_event)
		):
			continue
		if not command_data.conflicts.is_empty():
			return {
				"matched": false,
				"blocked_by_conflict": true,
				"command_id": command_id,
				"label": command_data.label,
				"conflicts": command_data.conflicts.duplicate(true),
			}
		return {
			"matched": true,
			"blocked_by_conflict": false,
			"command_id": command_id,
			"label": command_data.label,
			"conflicts": [],
		}
	return { "matched": false, "blocked_by_conflict": false, "command_id": "", "conflicts": [] }


## Collects all non-`gdtest` registered shortcuts from `EditorSettings` for conflict checking.
static func collect_editor_shortcuts(p_editor_settings: Object) -> Dictionary[String, Shortcut]:
	var collected: Dictionary[String, Shortcut] = {}
	if p_editor_settings == null or not p_editor_settings.has_method(&"get_shortcut_list"):
		return collected
	var paths_variant: Variant = p_editor_settings.call(&"get_shortcut_list")
	if not paths_variant is PackedStringArray:
		return collected
	for shortcut_path: String in paths_variant as PackedStringArray:
		if shortcut_path.begins_with(SHORTCUT_PATH_PREFIX):
			continue
		var shortcut_variant: Variant = p_editor_settings.call(&"get_shortcut", shortcut_path)
		if shortcut_variant is Shortcut:
			collected[shortcut_path] = shortcut_variant as Shortcut
	return collected


## Builds a normalized `InputEventKey` shortcut descriptor using platform Command/Ctrl autoremap.
static func make_key_event(
		p_keycode: Key,
		p_command_or_control: bool = true,
		p_shift: bool = true,
		p_alt: bool = true
) -> InputEventKey:
	var event: InputEventKey = InputEventKey.new()
	event.keycode = p_keycode
	event.command_or_control_autoremap = p_command_or_control
	event.shift_pressed = p_shift
	event.alt_pressed = p_alt
	event.pressed = true
	return event


## Builds an `InputEventKey` preserving explicit `ctrl_pressed` and `meta_pressed` modifiers.
static func make_explicit_key_event(
		p_keycode: Key,
		p_ctrl: bool = false,
		p_meta: bool = false,
		p_shift: bool = false,
		p_alt: bool = false
) -> InputEventKey:
	var event: InputEventKey = InputEventKey.new()
	event.keycode = p_keycode
	event.command_or_control_autoremap = false
	event.ctrl_pressed = p_ctrl
	event.meta_pressed = p_meta
	event.shift_pressed = p_shift
	event.alt_pressed = p_alt
	event.pressed = true
	return event


## Clones `p_source` while preserving autoremap or explicit Ctrl/Meta/Shift/Alt modifiers.
static func clone_key_event(p_source: InputEventKey) -> InputEventKey:
	if p_source == null:
		return null
	var key_value: Key = (
			p_source.keycode if p_source.keycode != KEY_NONE
			else p_source.physical_keycode
	)
	if key_value == KEY_NONE:
		return null
	if p_source.command_or_control_autoremap:
		return make_key_event(key_value, true, p_source.shift_pressed, p_source.alt_pressed)
	return make_explicit_key_event(
			key_value,
			p_source.ctrl_pressed,
			p_source.meta_pressed,
			p_source.shift_pressed,
			p_source.alt_pressed
	)


## Returns whether two key events represent the same logical shortcut combination.
static func events_equal(p_left: InputEventKey, p_right: InputEventKey) -> bool:
	if p_left == null or p_right == null:
		return false
	var left_key: Key = p_left.keycode if p_left.keycode != KEY_NONE else p_left.physical_keycode
	var right_key: Key = (
			p_right.keycode if p_right.keycode != KEY_NONE
			else p_right.physical_keycode
	)
	if left_key == KEY_NONE or left_key != right_key:
		return false
	return (
			_effective_ctrl_pressed(p_left) == _effective_ctrl_pressed(p_right)
			and _effective_meta_pressed(p_left) == _effective_meta_pressed(p_right)
			and p_left.shift_pressed == p_right.shift_pressed
			and p_left.alt_pressed == p_right.alt_pressed
	)


## Returns whether a Godot `Shortcut` resource binds any key matching `p_key_event`.
static func shortcut_matches_key(p_shortcut: Shortcut, p_key_event: InputEventKey) -> bool:
	if p_shortcut == null or p_key_event == null:
		return false
	if p_shortcut.matches_event(p_key_event):
		return true
	for raw_event: Variant in p_shortcut.events:
		if raw_event is InputEventKey and events_equal(raw_event as InputEventKey, p_key_event):
			return true
	return false


## Formats a key event into a concise readable label (`"Unbound"` when null).
static func format_key_label(p_event: InputEventKey) -> String:
	if p_event == null:
		return "Unbound"
	var text: String = p_event.as_text().strip_edges()
	return text if not text.is_empty() else "Unbound"


## Builds a `Shortcut` resource wrapping `p_event` (empty events array when unbound).
static func wrap_as_shortcut(p_event: InputEventKey) -> Shortcut:
	var shortcut: Shortcut = Shortcut.new()
	if p_event != null:
		var events: Array[Variant] = [clone_key_event(p_event)]
		shortcut.events = events
	return shortcut


func _register_defaults() -> void:
	_add_command(
			COMMAND_RUN_ALL,
			"Run all tests",
			"gdtest: Run All Tests",
			"Run every test in the current project.",
			make_key_event(KEY_T, true, true, true)
	)
	_add_command(
			COMMAND_RUN_UNDER_CURSOR,
			"Run test under cursor",
			"gdtest: Run Test Under Cursor",
			"Run the discovered test case at the active ScriptEditor caret line.",
			make_key_event(KEY_U, true, true, true)
	)
	_add_command(
			COMMAND_RUN_LAST_SELECTION,
			"Run last selection",
			"gdtest: Run Last Selection",
			"Rerun the most recently launched test scope from this session.",
			make_key_event(KEY_L, true, true, true)
	)
	_add_command(
			COMMAND_NEXT_FAILURE,
			"Next failure",
			"gdtest: Next Failure",
			"Jump to the next failing test case and open its validated source location.",
			make_key_event(KEY_N, true, true, true)
	)
	_add_command(
			COMMAND_TOGGLE_WATCH,
			"Toggle watch mode",
			"gdtest: Toggle Watch Mode",
			"Start or stop opt-in gdtest watch mode for the active scope.",
			make_key_event(KEY_W, true, true, true)
	)
	_add_command(
			COMMAND_STOP_ACTIVE,
			"Stop active run",
			"gdtest: Stop Active Run",
			"Gracefully stop the active test run or watch process.",
			make_key_event(KEY_X, true, true, true)
	)


func _add_command(
		p_command_id: String,
		p_label: String,
		p_menu_label: String,
		p_description: String,
		p_default_event: InputEventKey
) -> void:
	var entry: _CommandEntry = _CommandEntry.new()
	entry.command_id = p_command_id
	entry.label = p_label
	entry.menu_label = p_menu_label
	entry.description = p_description
	entry.settings_path = SETTINGS_PREFIX + p_command_id
	entry.shortcut_path = SHORTCUT_PATH_PREFIX + p_command_id
	entry.default_event = p_default_event
	entry.current_event = clone_key_event(p_default_event)
	_command_order.append(p_command_id)
	_commands[p_command_id] = entry


func _build_entry_snapshot(p_command_id: String) -> Dictionary[String, Variant]:
	var entry: _CommandEntry = _commands[p_command_id]
	return {
		"command_id": entry.command_id,
		"label": entry.label,
		"menu_label": entry.menu_label,
		"description": entry.description,
		"settings_path": entry.settings_path,
		"shortcut_path": entry.shortcut_path,
		"current_event": clone_key_event(entry.current_event),
		"default_event": clone_key_event(entry.default_event),
		"binding_label": format_key_label(entry.current_event),
		"default_label": format_key_label(entry.default_event),
		"conflicts": entry.conflicts.duplicate(true),
		"has_editor_conflict": entry.has_editor_conflict,
	}


func _persist_command_to_settings(p_editor_settings: Object, p_entry: _CommandEntry) -> void:
	if p_editor_settings == null:
		return
	var shortcut_resource: Shortcut = wrap_as_shortcut(p_entry.current_event)
	if p_editor_settings.has_method(&"set_setting"):
		p_editor_settings.call(&"set_setting", p_entry.settings_path, shortcut_resource)
	_sync_shortcut_resource(p_editor_settings, p_entry)


func _sync_shortcut_resource(p_editor_settings: Object, p_entry: _CommandEntry) -> void:
	if p_editor_settings == null or not p_editor_settings.has_method(&"add_shortcut"):
		return
	p_editor_settings.call(
			&"add_shortcut",
			p_entry.shortcut_path,
			wrap_as_shortcut(p_entry.current_event)
	)


static func _extract_key_event(p_stored_value: Variant) -> InputEventKey:
	if p_stored_value is InputEventKey:
		return clone_key_event(p_stored_value as InputEventKey)
	if p_stored_value is Shortcut:
		var shortcut_resource: Shortcut = p_stored_value as Shortcut
		for raw_event: Variant in shortcut_resource.events:
			if raw_event is InputEventKey:
				return clone_key_event(raw_event as InputEventKey)
		return null
	if typeof(p_stored_value) == TYPE_DICTIONARY:
		var serialized: Dictionary[String, Variant] = Framing.to_string_dict(p_stored_value)
		var keycode_value: int = int(serialized.get("keycode", 0))
		if keycode_value <= 0:
			return null
		if serialized.has("ctrl") or serialized.has("meta"):
			return make_explicit_key_event(
					keycode_value as Key,
					bool(serialized.get("ctrl", false)),
					bool(serialized.get("meta", false)),
					bool(serialized.get("shift", false)),
					bool(serialized.get("alt", false))
			)
		return make_key_event(
				keycode_value as Key,
				bool(serialized.get("command_or_control", false)),
				bool(serialized.get("shift", false)),
				bool(serialized.get("alt", false))
		)
	return null


static func _effective_ctrl_pressed(p_event: InputEventKey) -> bool:
	return (
			p_event.ctrl_pressed
			or p_event.command_or_control_autoremap and not OS.has_feature("macos")
	)


static func _effective_meta_pressed(p_event: InputEventKey) -> bool:
	return p_event.meta_pressed or p_event.command_or_control_autoremap and OS.has_feature("macos")
