## Shared state model for the compact gdtest dock and expanded testing workspace.
@tool
extends RefCounted

## Emitted when the dock switches between compact and expanded modes.
signal layout_mode_changed(layout_mode: int)
## Emitted when the active expanded workspace page changes.
signal active_view_changed(active_view: int)
## Emitted when the probed runtime health or version metadata changes.
signal runtime_state_changed
## Emitted when project-scoped layout preferences change.
signal preferences_changed
## Emitted when the displayed project title changes.
signal project_display_name_changed(display_name: String)
## Emitted when persisted split offsets change from loaded layout configuration.
signal split_offsets_changed(compact_offset: int, expanded_offset: int)

## Dock layout presentation modes.
enum LayoutMode { COMPACT, EXPANDED }

## Top-level pages available inside the expanded workspace.
enum WorkspaceView { EXPLORER, SUMMARY, BENCHMARKS, SETTINGS }

## Read-only runtime inspector script.
const RuntimeProbe = preload("res://addons/gdtest_editor/runtime_probe.gd")

## ConfigFile section storing per-project gdtest editor layout preferences.
const LAYOUT_CONFIG_SECTION: String = "gdtest_editor"

const _KEY_LAYOUT_MODE: String = "layout_mode"
const _KEY_ACTIVE_VIEW: String = "active_view"
const _KEY_COMPACT_SPLIT_OFFSET: String = "compact_split_offset"
const _KEY_EXPANDED_SPLIT_OFFSET: String = "expanded_split_offset"

## Current dock layout mode (`LayoutMode.COMPACT` or `LayoutMode.EXPANDED`).
var layout_mode: int:
	get:
		return _layout_mode

## Active page in expanded mode (`WorkspaceView`).
var active_view: int:
	get:
		return _active_view

## Probed runtime compatibility status (`RuntimeProbe.Status`).
var runtime_status: int:
	get:
		return _runtime_status

## Product version reported by the runtime probe, or empty when unavailable.
var runtime_product_version: String:
	get:
		return _runtime_product_version

## Protocol version reported by the runtime probe, or `-1` when unavailable.
var runtime_detected_protocol_version: int:
	get:
		return _runtime_detected_protocol_version

## Protocol version expected by the editor plugin.
var runtime_expected_protocol_version: int:
	get:
		return _runtime_expected_protocol_version

## Concise runtime status headline.
var runtime_summary: String:
	get:
		return _runtime_summary

## Actionable setup or upgrade guidance when the runtime is missing or incompatible.
var runtime_guidance: String:
	get:
		return _runtime_guidance

## Human-readable project name shown in the expanded workspace header.
var project_display_name: String:
	get:
		return _project_display_name

## Persisted split offset for the compact dock's tree/detail divider.
var compact_split_offset: int:
	get:
		return _compact_split_offset

## Persisted split offset for the expanded workspace's left rail/content divider.
var expanded_split_offset: int:
	get:
		return _expanded_split_offset

var _layout_mode: int = LayoutMode.COMPACT
var _active_view: int = WorkspaceView.EXPLORER
var _runtime_status: int = RuntimeProbe.Status.MISSING_RUNTIME
var _runtime_product_version: String = ""
var _runtime_detected_protocol_version: int = -1
var _runtime_expected_protocol_version: int = RuntimeProbe.EXPECTED_WORKER_PROTOCOL_VERSION
var _runtime_summary: String = "gdtest runtime not checked"
var _runtime_guidance: String = ""
var _project_display_name: String = "Project"
var _compact_split_offset: int = 0
var _expanded_split_offset: int = 0
var _runner_bridge_available: bool = false


## Returns whether the installed gdtest runtime is present and protocol-compatible.
func is_runtime_healthy() -> bool:
	return _runtime_status == RuntimeProbe.Status.READY


## Returns whether test execution actions may be invoked right now.
func can_execute_tests() -> bool:
	return is_runtime_healthy() and _runner_bridge_available


## Returns the reason execution controls are currently disabled, or empty when ready.
func execution_disabled_reason() -> String:
	if not is_runtime_healthy():
		return _runtime_summary
	if not _runner_bridge_available:
		return "Test execution controls are inactive until the CLI runner bridge is connected."
	return ""


## Switches the dock between compact and expanded presentation modes.
func set_layout_mode(p_layout_mode: int) -> void:
	var normalized_mode: int = _normalize_layout_mode(p_layout_mode)
	if normalized_mode == _layout_mode:
		return
	_layout_mode = normalized_mode
	layout_mode_changed.emit(_layout_mode)
	preferences_changed.emit()


## Toggles between compact and expanded presentation modes.
func toggle_layout_mode() -> void:
	if _layout_mode == LayoutMode.COMPACT:
		set_layout_mode(LayoutMode.EXPANDED)
	else:
		set_layout_mode(LayoutMode.COMPACT)


## Selects the active page inside the expanded workspace.
func set_active_view(p_active_view: int) -> void:
	var normalized_view: int = _normalize_workspace_view(p_active_view)
	if normalized_view == _active_view:
		return
	_active_view = normalized_view
	active_view_changed.emit(_active_view)
	preferences_changed.emit()


## Updates the persisted compact horizontal split offset.
func set_compact_split_offset(p_offset: int) -> void:
	if p_offset == _compact_split_offset:
		return
	_compact_split_offset = p_offset
	preferences_changed.emit()


## Updates the persisted expanded horizontal split offset.
func set_expanded_split_offset(p_offset: int) -> void:
	if p_offset == _expanded_split_offset:
		return
	_expanded_split_offset = p_offset
	preferences_changed.emit()


## Updates the project display name shown in the workspace navigation header.
func set_project_display_name(p_display_name: String) -> void:
	var trimmed_name: String = p_display_name.strip_edges()
	if trimmed_name.is_empty():
		trimmed_name = "Project"
	if trimmed_name == _project_display_name:
		return
	_project_display_name = trimmed_name
	project_display_name_changed.emit(_project_display_name)


## Applies a completed runtime probe result to the view model.
func apply_runtime_probe(p_probe: RuntimeProbe) -> void:
	if p_probe == null:
		return
	var changed: bool = (
			_runtime_status != p_probe.status
			or _runtime_product_version != p_probe.detected_product_version
			or _runtime_detected_protocol_version != p_probe.detected_protocol_version
			or _runtime_expected_protocol_version != p_probe.expected_protocol_version
			or _runtime_summary != p_probe.summary
			or _runtime_guidance != p_probe.guidance
	)
	_runtime_status = p_probe.status
	_runtime_product_version = p_probe.detected_product_version
	_runtime_detected_protocol_version = p_probe.detected_protocol_version
	_runtime_expected_protocol_version = p_probe.expected_protocol_version
	_runtime_summary = p_probe.summary
	_runtime_guidance = p_probe.guidance
	if changed:
		runtime_state_changed.emit()


## Runs a read-only runtime probe and updates the view model state.
func refresh_runtime(
		p_version_script_path: String = RuntimeProbe.DEFAULT_VERSION_SCRIPT_PATH,
		p_gpm_manifest_path: String = RuntimeProbe.DEFAULT_GPM_MANIFEST_PATH
) -> void:
	var probe_result: RuntimeProbe = RuntimeProbe.new()
	probe_result.inspect(p_version_script_path, p_gpm_manifest_path)
	apply_runtime_probe(probe_result)


## Saves project-scoped layout preferences into Godot's editor layout ConfigFile.
func save_layout_to_config(p_configuration: ConfigFile) -> void:
	if p_configuration == null:
		return
	p_configuration.set_value(LAYOUT_CONFIG_SECTION, _KEY_LAYOUT_MODE, _layout_mode)
	p_configuration.set_value(LAYOUT_CONFIG_SECTION, _KEY_ACTIVE_VIEW, _active_view)
	p_configuration.set_value(
			LAYOUT_CONFIG_SECTION,
			_KEY_COMPACT_SPLIT_OFFSET,
			_compact_split_offset
	)
	p_configuration.set_value(
			LAYOUT_CONFIG_SECTION,
			_KEY_EXPANDED_SPLIT_OFFSET,
			_expanded_split_offset
	)


## Restores project-scoped layout preferences from Godot's editor layout ConfigFile.
func load_layout_from_config(p_configuration: ConfigFile) -> void:
	if p_configuration == null or not p_configuration.has_section(LAYOUT_CONFIG_SECTION):
		return
	var saved_mode: int = _normalize_layout_mode(
			int(p_configuration.get_value(LAYOUT_CONFIG_SECTION, _KEY_LAYOUT_MODE, _layout_mode))
	)
	var saved_view: int = _normalize_workspace_view(
			int(p_configuration.get_value(LAYOUT_CONFIG_SECTION, _KEY_ACTIVE_VIEW, _active_view))
	)
	var saved_compact_offset: int = int(
			p_configuration.get_value(
					LAYOUT_CONFIG_SECTION,
					_KEY_COMPACT_SPLIT_OFFSET,
					_compact_split_offset
			)
	)
	var saved_expanded_offset: int = int(
			p_configuration.get_value(
					LAYOUT_CONFIG_SECTION,
					_KEY_EXPANDED_SPLIT_OFFSET,
					_expanded_split_offset
			)
	)
	var mode_changed: bool = saved_mode != _layout_mode
	var view_changed: bool = saved_view != _active_view
	var offsets_changed: bool = (
			saved_compact_offset != _compact_split_offset
			or saved_expanded_offset != _expanded_split_offset
	)
	_layout_mode = saved_mode
	_active_view = saved_view
	_compact_split_offset = saved_compact_offset
	_expanded_split_offset = saved_expanded_offset
	if mode_changed:
		layout_mode_changed.emit(_layout_mode)
	if view_changed:
		active_view_changed.emit(_active_view)
	if offsets_changed:
		split_offsets_changed.emit(_compact_split_offset, _expanded_split_offset)


## Returns the human-readable title for a workspace page enum value.
static func view_title(p_view: int) -> String:
	match p_view:
		WorkspaceView.EXPLORER:
			return "Explorer"
		WorkspaceView.SUMMARY:
			return "Summary"
		WorkspaceView.BENCHMARKS:
			return "Benchmarks"
		WorkspaceView.SETTINGS:
			return "Settings"
	return "Explorer"


static func _normalize_layout_mode(p_mode: int) -> int:
	if p_mode == LayoutMode.EXPANDED:
		return LayoutMode.EXPANDED
	return LayoutMode.COMPACT


static func _normalize_workspace_view(p_view: int) -> int:
	if (
			p_view == WorkspaceView.EXPLORER
			or p_view == WorkspaceView.SUMMARY
			or p_view == WorkspaceView.BENCHMARKS
			or p_view == WorkspaceView.SETTINGS
	):
		return p_view
	return WorkspaceView.EXPLORER
