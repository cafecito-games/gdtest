## Fail-closed project-root source location validation and coordinate conversion.
@tool
extends RefCounted

const _MAX_SYMLINK_HOPS: int = 16


## Resolves and validates a source location strictly inside `p_project_root`.
static func resolve(
		p_project_root: String,
		p_raw_file: String,
		p_line: int = 0,
		p_column: int = 0
) -> Dictionary[String, Variant]:
	var display_path: String = format_location_display(p_raw_file, p_line)
	var canonical_root: String = canonicalize_directory(p_project_root)
	if canonical_root.is_empty():
		return _unavailable(display_path, "Project root is unavailable")
	var validation: Dictionary[String, Variant] = _validate_relative_script_path(p_raw_file)
	if not bool(validation.get("valid", false)):
		return _unavailable(display_path, str(validation.get("reason", "Invalid source path")))
	var relative_path: String = str(validation["relative_path"])
	var normalized_display: String = format_location_display(relative_path, p_line)
	var symlink_check: Dictionary[String, Variant] = _resolve_inside_root(
			canonical_root,
			relative_path
	)
	if not bool(symlink_check.get("valid", false)):
		return _unavailable(
				normalized_display,
				str(symlink_check.get("reason", "Source file is outside the project root"))
		)
	var absolute_path: String = str(symlink_check["absolute_path"])
	if (
			not absolute_path.to_lower().ends_with(".gd")
			or absolute_path.get_file().to_lower() == ".gd"
	):
		return _unavailable(normalized_display, "Target file is not a GDScript source file")
	if not FileAccess.file_exists(absolute_path):
		return _unavailable(normalized_display, "Source file no longer exists")
	var root_prefix: String = canonical_root.rstrip("/") + "/"
	var canonical_relative_path: String = absolute_path.substr(root_prefix.length())
	var valid_line: int = p_line if p_line >= 1 else 0
	var valid_column: int = p_column if valid_line >= 1 and p_column >= 1 else 0
	return {
		"available": true,
		"reason": "",
		"display_path": normalized_display,
		"relative_path": canonical_relative_path,
		"resource_path": "res://" + canonical_relative_path,
		"absolute_path": absolute_path,
		"line": valid_line,
		"column": valid_column,
		"editor_line": valid_line if valid_line >= 1 else -1,
		"editor_column": valid_column if valid_column >= 1 else 0,
	}


## Validates whether a script path is an existing project-local GDScript file suitable for Run file.
static func resolve_project_script_path(p_project_root: String, p_raw_file: String) -> String:
	var canonical_root: String = canonicalize_directory(p_project_root)
	if canonical_root.is_empty():
		return ""
	var candidate: String = p_raw_file.strip_edges()
	if candidate.is_empty():
		return ""
	var candidate_normalized: String = candidate.replace("\\", "/")
	if candidate_normalized.begins_with(canonical_root + "/"):
		candidate = candidate_normalized.substr(canonical_root.length() + 1)
	var resolved: Dictionary[String, Variant] = resolve(canonical_root, candidate, 0, 0)
	if not bool(resolved.get("available", false)):
		return ""
	return str(resolved.get("relative_path", ""))


## Returns whether `p_case_id` is a valid non-empty stable test identifier (`<file>::<suffix>`).
static func is_valid_stable_case_id(p_case_id: String) -> bool:
	var trimmed: String = p_case_id.strip_edges()
	if trimmed.is_empty() or _contains_control_character(trimmed):
		return false
	var separator_index: int = trimmed.find("::")
	if separator_index <= 0 or separator_index + 2 >= trimmed.length():
		return false
	var file_part: String = trimmed.substr(0, separator_index)
	var validation: Dictionary[String, Variant] = _validate_relative_script_path(file_part)
	return bool(validation.get("valid", false))


## Extracts the normalized project-relative file path from a stable test ID, or empty if invalid.
static func extract_file_from_case_id(p_case_id: String) -> String:
	var separator_index: int = p_case_id.find("::")
	if separator_index <= 0:
		return ""
	var file_part: String = p_case_id.substr(0, separator_index)
	var validation: Dictionary[String, Variant] = _validate_relative_script_path(file_part)
	if not bool(validation.get("valid", false)):
		return ""
	return str(validation.get("relative_path", ""))


## Formats a project-relative location as `path:line` or `path` without inventing line numbers.
static func format_location_display(p_raw_file: String, p_line: int = 0) -> String:
	var cleaned: String = p_raw_file.strip_edges()
	if cleaned.begins_with("res://"):
		cleaned = cleaned.substr(6)
	if cleaned.is_empty():
		return "Unknown location"
	if p_line >= 1:
		return "%s:%d" % [cleaned, p_line]
	return cleaned


## Canonicalizes an existing directory path, resolving symlinks along its ancestry.
static func canonicalize_directory(p_directory_path: String) -> String:
	var trimmed: String = p_directory_path.strip_edges()
	if trimmed.is_empty():
		return ""
	var normalized: String = trimmed.replace("\\", "/")
	if normalized.length() > 1:
		normalized = normalized.rstrip("/")
	if normalized.is_empty():
		return ""
	return _resolve_path_symlinks(normalized)


## Resolves the normalized host path of the active Godot project root (`res://`).
static func resolve_project_root() -> String:
	return ProjectSettings.globalize_path("res://").simplify_path().rstrip("/\\")


## Resolves the human-readable project title from `project.godot` or the root directory name.
static func resolve_project_display_name() -> String:
	var configured: String = str(
			ProjectSettings.get_setting("application/config/name", "")
	).strip_edges()
	if not configured.is_empty():
		return configured
	var directory_name: String = resolve_project_root().get_file().strip_edges()
	return directory_name if not directory_name.is_empty() else "Project"


static func _validate_relative_script_path(p_raw_file: String) -> Dictionary[String, Variant]:
	if p_raw_file.is_empty():
		return { "valid": false, "reason": "Source path is empty" }
	if _contains_control_character(p_raw_file):
		return { "valid": false, "reason": "Source path contains control characters" }
	if p_raw_file.contains("\\"):
		return { "valid": false, "reason": "Source path must use forward slashes" }
	var working: String = p_raw_file
	if working.begins_with("res://"):
		working = working.substr(6)
	elif working.contains("://"):
		return { "valid": false, "reason": "Unsupported URI scheme outside project root" }
	if working.is_empty():
		return { "valid": false, "reason": "Source path is empty" }
	if working.begins_with("/") or _has_windows_drive_prefix(working):
		return { "valid": false, "reason": "Absolute paths outside project root are blocked" }
	var segments: PackedStringArray = working.split("/")
	for segment: String in segments:
		if segment.is_empty() or segment == "." or segment == "..":
			return { "valid": false, "reason": "Path traversal segments are blocked" }
	if not working.to_lower().ends_with(".gd") or working.get_file().to_lower() == ".gd":
		return { "valid": false, "reason": "Target file is not a GDScript source file" }
	return { "valid": true, "relative_path": working }


static func _resolve_inside_root(
		p_canonical_root: String,
		p_relative_path: String
) -> Dictionary[String, Variant]:
	var candidate: String = p_canonical_root + "/" + p_relative_path
	var resolved: String = _resolve_path_symlinks(candidate)
	if resolved.is_empty():
		return { "valid": false, "reason": "Symlink resolution exceeded safety limit" }
	if not _is_strictly_inside(p_canonical_root, resolved):
		return { "valid": false, "reason": "Source path resolves outside project root" }
	return { "valid": true, "absolute_path": resolved }


static func _resolve_path_symlinks(p_absolute_path: String) -> String:
	var raw_path: String = p_absolute_path.replace("\\", "/")
	if raw_path.is_empty():
		return ""
	var root_prefix: String = ""
	var remainder: String = raw_path
	if remainder.begins_with("/"):
		root_prefix = "/"
		remainder = remainder.substr(1)
	elif _has_windows_drive_prefix(remainder):
		root_prefix = remainder.substr(0, 2)
		remainder = remainder.substr(2).trim_prefix("/")
	var resolved_segments: Array[String] = []
	var pending_segments: Array[String] = _split_non_empty_segments(remainder)
	var hops: int = 0
	while not pending_segments.is_empty():
		var segment: String = pending_segments.pop_front()
		if segment.is_empty() or segment == ".":
			continue
		if segment == "..":
			if not resolved_segments.is_empty():
				resolved_segments.pop_back()
			continue
		var parent_directory: String = _join_resolved_path(root_prefix, resolved_segments)
		var candidate_path: String = _append_segment(parent_directory, segment)
		var directory: DirAccess = DirAccess.open(
				parent_directory
		) if not parent_directory.is_empty() else null
		if directory != null and directory.is_link(candidate_path):
			hops += 1
			if hops > _MAX_SYMLINK_HOPS:
				return ""
			var target: String = directory.read_link(candidate_path).replace("\\", "/")
			if target.is_empty():
				return ""
			var target_remainder: String = target
			if target_remainder.begins_with("/"):
				root_prefix = "/"
				resolved_segments.clear()
				target_remainder = target_remainder.substr(1)
			elif _has_windows_drive_prefix(target_remainder):
				root_prefix = target_remainder.substr(0, 2)
				resolved_segments.clear()
				target_remainder = target_remainder.substr(2).trim_prefix("/")
			var target_segments: Array[String] = _split_non_empty_segments(target_remainder)
			target_segments.append_array(pending_segments)
			pending_segments = target_segments
			continue
		resolved_segments.append(segment)
	var final_path: String = _join_resolved_path(root_prefix, resolved_segments)
	return final_path.rstrip("/") if final_path.length() > 1 else final_path


static func _split_non_empty_segments(p_path: String) -> Array[String]:
	var segments: Array[String] = []
	for part: String in p_path.split("/", false):
		segments.append(part)
	return segments


static func _join_resolved_path(p_root_prefix: String, p_segments: Array[String]) -> String:
	var joined: String = "/".join(PackedStringArray(p_segments))
	if p_root_prefix == "/":
		return "/" + joined
	if not p_root_prefix.is_empty():
		return p_root_prefix + "/" + joined
	return joined


static func _append_segment(p_parent_directory: String, p_segment: String) -> String:
	if p_parent_directory.is_empty():
		return p_segment
	if p_parent_directory.ends_with("/"):
		return p_parent_directory + p_segment
	return p_parent_directory + "/" + p_segment


static func _is_strictly_inside(p_canonical_root: String, p_candidate_path: String) -> bool:
	var root_prefix: String = p_canonical_root.rstrip("/") + "/"
	return p_candidate_path.begins_with(root_prefix)


static func _contains_control_character(p_text: String) -> bool:
	for index: int in range(p_text.length()):
		var code_point: int = p_text.unicode_at(index)
		if code_point < 0x20 or code_point == 0x7f:
			return true
	return false


static func _has_windows_drive_prefix(p_text: String) -> bool:
	if p_text.length() < 2 or p_text.unicode_at(1) != 58:
		return false
	var first_character: int = p_text.unicode_at(0)
	return (
			first_character >= 65 and first_character <= 90
			or first_character >= 97 and first_character <= 122
	)


static func _unavailable(p_display_path: String, p_reason: String) -> Dictionary[String, Variant]:
	return {
		"available": false,
		"reason": p_reason,
		"display_path": p_display_path,
		"relative_path": "",
		"resource_path": "",
		"absolute_path": "",
		"line": 0,
		"column": 0,
		"editor_line": -1,
		"editor_column": 0,
	}
