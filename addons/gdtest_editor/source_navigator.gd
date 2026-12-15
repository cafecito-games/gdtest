## Fail-closed editor source navigator that opens validated project scripts in ScriptEditor.
@tool
extends RefCounted

## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")

var _open_override: Callable = Callable()
var _current_script_override: Callable = Callable()
var _script_editor_connected: bool = false


## Sets an optional test hook intercepting validated script open calls.
func set_open_override(p_callable: Callable) -> void:
	_open_override = p_callable


## Sets an optional test hook returning the active editor script path for `Run file` testing.
func set_current_script_override(p_callable: Callable) -> void:
	_current_script_override = p_callable


## Validates a location strictly inside `p_project_root` and opens it in Godot's ScriptEditor.
func open_location(
		p_project_root: String,
		p_raw_file: String,
		p_line: int = 0,
		p_column: int = 0
) -> Dictionary[String, Variant]:
	var resolved: Dictionary[String, Variant] = SourceLocationResolver.resolve(
			p_project_root,
			p_raw_file,
			p_line,
			p_column
	)
	if not bool(resolved.get("available", false)):
		return {
			"opened": false,
			"reason": str(resolved.get("reason", "Source location unavailable")),
			"resolved": resolved,
		}
	var resource_path: String = str(resolved["resource_path"])
	var editor_line: int = int(resolved["editor_line"])
	var editor_column: int = int(resolved["editor_column"])
	if _open_override.is_valid():
		var override_result: Variant = _open_override.call(
				resource_path,
				editor_line,
				editor_column,
				resolved
		)
		var accepted: bool = true if override_result == null else bool(override_result)
		return {
			"opened": accepted,
			"reason": "" if accepted else "Open rejected by override",
			"resolved": resolved,
		}
	if not Engine.is_editor_hint() or EditorInterface == null:
		return {
			"opened": false,
			"reason": "Godot EditorInterface is unavailable",
			"resolved": resolved,
		}
	var loaded: Resource = ResourceLoader.load(resource_path)
	if not loaded is Script:
		return {
			"opened": false,
			"reason": "Target file could not be loaded as a Script",
			"resolved": resolved,
		}
	EditorInterface.edit_script(loaded as Script, editor_line, editor_column, true)
	return { "opened": true, "reason": "", "resolved": resolved }


## Returns the validated project-relative path of the active editor script, or empty if invalid.
func resolve_active_editor_script_path(p_project_root: String) -> String:
	var raw_path: String = ""
	if _current_script_override.is_valid():
		raw_path = str(_current_script_override.call())
	elif Engine.is_editor_hint() and EditorInterface != null:
		var script_editor: ScriptEditor = EditorInterface.get_script_editor()
		if script_editor != null:
			var current_script: Script = script_editor.get_current_script()
			if current_script != null:
				raw_path = current_script.resource_path
	if raw_path.is_empty():
		return ""
	return SourceLocationResolver.resolve_project_script_path(p_project_root, raw_path)


## Connects `p_callback` to `ScriptEditor.editor_script_changed` once while in the editor.
func connect_active_script_tracking(p_callback: Callable) -> void:
	if _script_editor_connected or not Engine.is_editor_hint() or EditorInterface == null:
		return
	var script_editor: ScriptEditor = EditorInterface.get_script_editor()
	if script_editor != null and not script_editor.editor_script_changed.is_connected(p_callback):
		script_editor.editor_script_changed.connect(p_callback)
		_script_editor_connected = true


## Disconnects `p_callback` from `ScriptEditor.editor_script_changed` on plugin teardown.
func disconnect_active_script_tracking(p_callback: Callable) -> void:
	if not _script_editor_connected:
		return
	_script_editor_connected = false
	if Engine.is_editor_hint() and EditorInterface != null:
		var script_editor: ScriptEditor = EditorInterface.get_script_editor()
		if script_editor != null and script_editor.editor_script_changed.is_connected(p_callback):
			script_editor.editor_script_changed.disconnect(p_callback)
