## Official Godot 4.7 EditorContextMenuPlugin exposing FileSystem file and directory test actions.
@tool
extends EditorContextMenuPlugin

## Emitted when the user invokes "Run gdtest File" on a validated project test file.
signal run_file_requested(relative_file_path: String)
## Emitted when the user invokes "Run gdtest Directory" on a validated project directory.
signal run_directory_requested(relative_directory_path: String)

## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Pure normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

## Context menu item label for running a single `.test.gd` file.
const MENU_ITEM_RUN_FILE: String = "Run gdtest File"
## Context menu item label for running a directory recursively.
const MENU_ITEM_RUN_DIRECTORY: String = "Run gdtest Directory"

var _project_root: String = ""
var _result_store: TestResultStore
var _play_icon: Texture2D
var _last_popup_actions: PackedStringArray = PackedStringArray()


## Configures the canonical project root, catalog store, and icon used when populating menus.
func configure(
		p_project_root: String,
		p_result_store: TestResultStore,
		p_play_icon: Texture2D = null
) -> void:
	_project_root = SourceLocationResolver.canonicalize_directory(p_project_root)
	_result_store = p_result_store
	_play_icon = p_play_icon


## Returns the menu action labels offered by the most recent `_popup_menu` call (for testing).
func get_last_popup_actions() -> PackedStringArray:
	return _last_popup_actions.duplicate()


func _popup_menu(p_paths: PackedStringArray) -> void:
	_last_popup_actions = PackedStringArray()
	var classification: Dictionary[String, Variant] = classify_selection(
			_project_root,
			p_paths,
			_result_store
	)
	var target_kind: String = str(classification.get("kind", "none"))
	if target_kind == "file":
		_last_popup_actions.append(MENU_ITEM_RUN_FILE)
		add_context_menu_item(MENU_ITEM_RUN_FILE, _on_run_file_activated, _play_icon)
	elif target_kind == "directory":
		_last_popup_actions.append(MENU_ITEM_RUN_DIRECTORY)
		add_context_menu_item(MENU_ITEM_RUN_DIRECTORY, _on_run_directory_activated, _play_icon)


## Validates and classifies a FileSystem dock selection into `"file"`, `"directory"`, or `"none"`.
static func classify_selection(
		p_project_root: String,
		p_paths: PackedStringArray,
		p_result_store: TestResultStore = null
) -> Dictionary[String, Variant]:
	if p_paths.size() != 1:
		return { "kind": "none", "relative_path": "" }
	var canonical_root: String = SourceLocationResolver.canonicalize_directory(p_project_root)
	if canonical_root.is_empty():
		return { "kind": "none", "relative_path": "" }
	var raw_path: String = p_paths[0].strip_edges()
	if raw_path.is_empty():
		return { "kind": "none", "relative_path": "" }

	var script_path: String = SourceLocationResolver.resolve_project_script_path(
			canonical_root,
			raw_path
	)
	if not script_path.is_empty():
		var is_test_file: bool = (
				script_path.to_lower().ends_with(".test.gd")
				or p_result_store != null and p_result_store.has_file(script_path)
		)
		if is_test_file:
			return { "kind": "file", "relative_path": script_path }
		return { "kind": "none", "relative_path": "" }

	var directory_path: String = resolve_project_directory_path(canonical_root, raw_path)
	if not directory_path.is_empty():
		return { "kind": "directory", "relative_path": directory_path }
	return { "kind": "none", "relative_path": "" }


## Validates a project-local directory path (returning `"."` or `"dir/"`, or empty).
static func resolve_project_directory_path(p_project_root: String, p_raw_path: String) -> String:
	var canonical_root: String = SourceLocationResolver.canonicalize_directory(p_project_root)
	if canonical_root.is_empty():
		return ""
	var candidate: String = p_raw_path.strip_edges().replace("\\", "/")
	if candidate.is_empty():
		return ""
	if candidate == "res://" or candidate == "res:///":
		return "." if DirAccess.dir_exists_absolute(canonical_root) else ""
	if candidate.begins_with("res://"):
		candidate = candidate.substr(6)
	elif candidate.begins_with(canonical_root + "/"):
		candidate = candidate.substr(canonical_root.length() + 1)
	elif candidate == canonical_root:
		return "." if DirAccess.dir_exists_absolute(canonical_root) else ""
	elif candidate.contains("://") or candidate.begins_with("/"):
		return ""
	var normalized: String = TestResultNormalizer.normalize_relative_path(candidate).rstrip("/")
	if normalized.is_empty():
		return "." if DirAccess.dir_exists_absolute(canonical_root) else ""
	for segment: String in normalized.split("/"):
		if segment.is_empty() or segment == "." or segment == "..":
			return ""
	var absolute_directory: String = SourceLocationResolver.canonicalize_directory(
			canonical_root + "/" + normalized
	)
	if absolute_directory.is_empty() or not DirAccess.dir_exists_absolute(absolute_directory):
		return ""
	var root_prefix: String = canonical_root.rstrip("/") + "/"
	if not absolute_directory.begins_with(root_prefix):
		return ""
	return absolute_directory.substr(root_prefix.length()) + "/"


## Triggers the file action programmatically for verified selection testing.
func activate_selection(p_paths: PackedStringArray) -> bool:
	var classification: Dictionary[String, Variant] = classify_selection(
			_project_root,
			p_paths,
			_result_store
	)
	var target_kind: String = str(classification.get("kind", "none"))
	var relative_path: String = str(classification.get("relative_path", ""))
	if target_kind == "file" and not relative_path.is_empty():
		run_file_requested.emit(relative_path)
		return true
	if target_kind == "directory" and not relative_path.is_empty():
		run_directory_requested.emit(relative_path)
		return true
	return false


func _on_run_file_activated(p_selected_paths: Variant) -> void:
	var paths: PackedStringArray = _extract_paths(p_selected_paths)
	var classification: Dictionary[String, Variant] = classify_selection(
			_project_root,
			paths,
			_result_store
	)
	if str(classification.get("kind", "")) == "file":
		run_file_requested.emit(str(classification.get("relative_path", "")))


func _on_run_directory_activated(p_selected_paths: Variant) -> void:
	var paths: PackedStringArray = _extract_paths(p_selected_paths)
	var classification: Dictionary[String, Variant] = classify_selection(
			_project_root,
			paths,
			_result_store
	)
	if str(classification.get("kind", "")) == "directory":
		run_directory_requested.emit(str(classification.get("relative_path", "")))


static func _extract_paths(p_value: Variant) -> PackedStringArray:
	var result: PackedStringArray = PackedStringArray()
	if p_value is PackedStringArray:
		return (p_value as PackedStringArray).duplicate()
	if p_value is Array:
		for item: Variant in p_value as Array:
			result.append(str(item))
	elif typeof(p_value) == TYPE_STRING:
		result.append(str(p_value))
	return result
