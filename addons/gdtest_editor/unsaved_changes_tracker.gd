## Tracks unsaved Godot 4.7 editor scripts and scenes without ever silently saving files.
@tool
extends RefCounted

var _unsaved_provider: Callable = Callable()
var _save_handler: Callable = Callable()
var _save_invocation_count: int = 0


## Configures deterministic providers for automated tests without mutating open editor tabs.
func configure_test_hooks(p_unsaved_provider: Callable, p_save_handler: Callable) -> void:
	_unsaved_provider = p_unsaved_provider
	_save_handler = p_save_handler
	_save_invocation_count = 0


## Clears test hooks so live Godot 4.7 EditorInterface and ScriptEditor APIs are used.
func clear_test_hooks() -> void:
	_unsaved_provider = Callable()
	_save_handler = Callable()


## Returns the number of explicit save invocations performed through `save_all_unsaved()`.
func get_save_invocation_count() -> int:
	return _save_invocation_count


## Returns a deduplicated sorted list of unsaved script and scene paths in the active editor.
func get_unsaved_files() -> PackedStringArray:
	if _unsaved_provider.is_valid():
		var custom_result: Variant = _unsaved_provider.call()
		return _normalize_paths(custom_result)
	var collected: PackedStringArray = PackedStringArray()
	if not Engine.is_editor_hint() or EditorInterface == null:
		return collected
	var script_editor: ScriptEditor = EditorInterface.get_script_editor()
	if script_editor != null and script_editor.has_method(&"get_unsaved_files"):
		var unsaved_scripts: Variant = script_editor.call(&"get_unsaved_files")
		collected.append_array(_normalize_paths(unsaved_scripts))
	if EditorInterface.has_method(&"get_unsaved_scenes"):
		var unsaved_scenes: Variant = EditorInterface.call(&"get_unsaved_scenes")
		collected.append_array(_normalize_paths(unsaved_scenes))
	return _normalize_paths(collected)


## Returns whether any open editor script or scene currently has unsaved modifications.
func has_unsaved_files() -> bool:
	return not get_unsaved_files().is_empty()


## Explicitly saves open modified scripts and scenes only when the user selects Save and run.
func save_all_unsaved() -> bool:
	_save_invocation_count += 1
	if _save_handler.is_valid():
		return bool(_save_handler.call())
	if not Engine.is_editor_hint() or EditorInterface == null:
		return false
	var script_editor: ScriptEditor = EditorInterface.get_script_editor()
	if script_editor != null and script_editor.has_method(&"save_all_scripts"):
		script_editor.call(&"save_all_scripts")
	if EditorInterface.has_method(&"save_all_scenes"):
		EditorInterface.call(&"save_all_scenes")
	return true


static func _normalize_paths(p_source: Variant) -> PackedStringArray:
	var seen: Dictionary[String, bool] = {}
	var ordered: Array[String] = []
	if p_source is PackedStringArray:
		for item: String in p_source as PackedStringArray:
			var trimmed: String = item.strip_edges()
			if not trimmed.is_empty() and not seen.has(trimmed):
				seen[trimmed] = true
				ordered.append(trimmed)
	elif p_source is Array:
		for item_variant: Variant in p_source as Array:
			var trimmed: String = str(item_variant).strip_edges()
			if not trimmed.is_empty() and not seen.has(trimmed):
				seen[trimmed] = true
				ordered.append(trimmed)
	ordered.sort()
	var result: PackedStringArray = PackedStringArray()
	for path: String in ordered:
		result.append(path)
	return result
