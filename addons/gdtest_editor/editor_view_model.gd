## Shared state model for the compact gdtest dock and expanded testing workspace.
@tool
extends RefCounted

## Emitted when the dock switches between compact and expanded modes.
signal layout_mode_changed(layout_mode: int)
## Emitted when the active expanded workspace page changes.
signal active_view_changed(active_view: int)
## Emitted when the probed runtime health or version metadata changes.
signal runtime_state_changed
## Emitted when the resolved CLI executable availability or version state changes.
signal cli_state_changed
## Emitted when the active test run state, progress counts, or diagnostics change.
signal run_state_changed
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

## Pure typed dictionary helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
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

## Whether the gdtest CLI executable has been verified and is ready.
var cli_ready: bool:
	get:
		return _cli_ready

## Machine status code from the latest CLI resolution attempt.
var cli_status_code: String:
	get:
		return _cli_status_code

## Resolved path to the gdtest executable, or empty when unavailable.
var cli_executable_path: String:
	get:
		return _cli_executable_path

## Detected CLI product version, or empty when unavailable.
var cli_version: String:
	get:
		return _cli_version

## Concise headline describing the CLI availability state.
var cli_summary: String:
	get:
		return _cli_summary

## Actionable remediation guidance when the CLI is missing, incompatible, or failed to spawn.
var cli_guidance: String:
	get:
		return _cli_guidance

## Technical detail string for the CLI diagnosis banner.
var cli_detail: String:
	get:
		return _cli_detail

## Current bridge run state (`JsonlStreamParser.BridgeState`).
var run_state: int:
	get:
		return _run_state

## Active or most recent request correlation identifier.
var active_request_id: String:
	get:
		return _active_request_id

## Whether a graceful stop request has been sent and is awaiting child exit.
var cancel_pending: bool:
	get:
		return _cancel_pending

## Count of test cases started in the current or most recent run.
var cases_started: int:
	get:
		return _cases_started

## Count of test cases finished in the current or most recent run.
var cases_finished: int:
	get:
		return _cases_finished

## Total selected test cases when known, or `0` while streaming before summary.
var selected_count: int:
	get:
		return _selected_count

## Count of passed test cases in the current or most recent run.
var passed_count: int:
	get:
		return _passed_count

## Count of failed test cases in the current or most recent run.
var failed_count: int:
	get:
		return _failed_count

## Count of skipped test cases in the current or most recent run.
var skipped_count: int:
	get:
		return _skipped_count

## Count of todo test cases in the current or most recent run.
var todo_count: int:
	get:
		return _todo_count

## Count of void test cases in the current or most recent run.
var void_count: int:
	get:
		return _void_count

## Count of errored test cases in the current or most recent run.
var errored_count: int:
	get:
		return _errored_count

## Count of canceled test cases in the current or most recent run.
var canceled_count: int:
	get:
		return _canceled_count

## Display name of the most recently started test case.
var current_case_name: String:
	get:
		return _current_case_name

## Machine identifier of the most recently started test case.
var current_case_id: String:
	get:
		return _current_case_id

## Terminal or live status explanation from the most recent run.
var last_status_message: String:
	get:
		return _last_status_message

## Bounded stderr tail captured from the most recent CLI run.
var last_stderr_tail: String:
	get:
		return _last_stderr_tail

## Bounded stream diagnostics captured from the most recent CLI run.
var last_diagnostics: Array[Dictionary]:
	get:
		return _last_diagnostics.duplicate(true)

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
var _cli_checked: bool = false
var _cli_ready: bool = false
var _cli_status_code: String = "unchecked"
var _cli_executable_path: String = ""
var _cli_version: String = ""
var _cli_summary: String = "gdtest CLI not checked"
var _cli_guidance: String = ""
var _cli_detail: String = ""
var _run_state: int = JsonlStreamParser.BridgeState.IDLE
var _active_request_id: String = ""
var _cancel_pending: bool = false
var _cases_started: int = 0
var _cases_finished: int = 0
var _selected_count: int = 0
var _passed_count: int = 0
var _failed_count: int = 0
var _skipped_count: int = 0
var _todo_count: int = 0
var _void_count: int = 0
var _errored_count: int = 0
var _canceled_count: int = 0
var _current_case_name: String = ""
var _current_case_id: String = ""
var _last_status_message: String = ""
var _last_stderr_tail: String = ""
var _last_diagnostics: Array[Dictionary] = []
var _project_display_name: String = "Project"
var _compact_split_offset: int = 0
var _expanded_split_offset: int = 0


## Returns whether the installed gdtest runtime is present and protocol-compatible.
func is_runtime_healthy() -> bool:
	return _runtime_status == RuntimeProbe.Status.READY


## Returns whether a CLI diagnosis banner should be shown (healthy runtime but broken CLI).
func should_show_cli_diagnosis() -> bool:
	return is_runtime_healthy() and _cli_checked and not _cli_ready


## Returns whether a test run is actively executing.
func is_running() -> bool:
	return _run_state == JsonlStreamParser.BridgeState.RUNNING


## Returns whether test execution actions may be invoked right now.
func can_execute_tests() -> bool:
	return is_runtime_healthy() and _cli_ready


## Returns the reason execution controls are currently disabled, or empty when ready.
func execution_disabled_reason() -> String:
	if not is_runtime_healthy():
		return _runtime_summary
	if not _cli_checked:
		return "Checking gdtest CLI executable..."
	if not _cli_ready:
		return _cli_summary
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


## Applies a CLI locator and version verification status dictionary to the view model.
func apply_cli_status(p_status_info: Dictionary[String, Variant]) -> void:
	var next_ready: bool = bool(p_status_info.get("ready", false))
	var next_code: String = str(p_status_info.get("code", "missing_executable"))
	var next_path: String = str(p_status_info.get("executable_path", ""))
	var next_version: String = str(p_status_info.get("cli_version", ""))
	var next_summary: String = str(p_status_info.get("summary", "gdtest CLI unavailable"))
	var next_guidance: String = str(p_status_info.get("guidance", ""))
	var next_detail: String = str(p_status_info.get("detail", ""))
	var changed: bool = (
			not _cli_checked
			or _cli_ready != next_ready
			or _cli_status_code != next_code
			or _cli_executable_path != next_path
			or _cli_version != next_version
			or _cli_summary != next_summary
			or _cli_guidance != next_guidance
			or _cli_detail != next_detail
	)
	_cli_checked = true
	_cli_ready = next_ready
	_cli_status_code = next_code
	_cli_executable_path = next_path
	_cli_version = next_version
	_cli_summary = next_summary
	_cli_guidance = next_guidance
	_cli_detail = next_detail
	if changed:
		cli_state_changed.emit()


## Applies a live or terminal bridge run snapshot to the view model.
func apply_run_snapshot(p_snapshot: Dictionary[String, Variant]) -> void:
	_run_state = int(p_snapshot.get("state", JsonlStreamParser.BridgeState.IDLE))
	_active_request_id = str(p_snapshot.get("request_id", ""))
	_cancel_pending = bool(p_snapshot.get("cancel_pending", false))
	_cases_started = int(p_snapshot.get("cases_started", 0))
	_cases_finished = int(p_snapshot.get("cases_finished", 0))
	_selected_count = int(p_snapshot.get("selected_count", 0))
	_passed_count = int(p_snapshot.get("passed_count", 0))
	_failed_count = int(p_snapshot.get("failed_count", 0))
	_skipped_count = int(p_snapshot.get("skipped_count", 0))
	_todo_count = int(p_snapshot.get("todo_count", 0))
	_void_count = int(p_snapshot.get("void_count", 0))
	_errored_count = int(p_snapshot.get("errored_count", 0))
	_canceled_count = int(p_snapshot.get("canceled_count", 0))
	_current_case_name = str(p_snapshot.get("current_case_name", ""))
	_current_case_id = str(p_snapshot.get("current_case_id", ""))
	_last_status_message = str(p_snapshot.get("message", ""))
	_last_stderr_tail = str(p_snapshot.get("stderr_tail", ""))
	_last_diagnostics.clear()
	for item_variant: Variant in Framing.array_field(p_snapshot, "diagnostics"):
		if typeof(item_variant) == TYPE_DICTIONARY:
			_last_diagnostics.append(Framing.to_string_dict(item_variant))
	run_state_changed.emit()


## Resets run progress and returns the view model to `BridgeState.IDLE`.
func reset_run_state() -> void:
	apply_run_snapshot({ "state": JsonlStreamParser.BridgeState.IDLE })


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


## Returns a concise human-readable progress or outcome summary string for toolbars.
func format_run_summary() -> String:
	var summary: String = "No runs yet"
	match _run_state:
		JsonlStreamParser.BridgeState.RUNNING:
			summary = _format_running_summary()
		JsonlStreamParser.BridgeState.PASSED:
			summary = "%d passed" % _passed_count
		JsonlStreamParser.BridgeState.EMPTY:
			summary = (
					_last_status_message if not _last_status_message.is_empty()
					else "0 tests selected"
			)
		JsonlStreamParser.BridgeState.FAILED:
			summary = "%d failed  ·  %d passed" % [_failed_count, _passed_count]
		JsonlStreamParser.BridgeState.STRICT_FAILED:
			summary = (
					_last_status_message if not _last_status_message.is_empty()
					else "Strict policy failed"
			)
		JsonlStreamParser.BridgeState.STALE:
			summary = "Stale generation — re-run tests"
		JsonlStreamParser.BridgeState.CANCELED:
			summary = "Run canceled"
		JsonlStreamParser.BridgeState.INCOMPLETE:
			summary = "Incomplete stream"
		JsonlStreamParser.BridgeState.ERROR:
			summary = (
					_last_status_message if not _last_status_message.is_empty()
					else "CLI execution error"
			)
	return summary


func _format_running_summary() -> String:
	if _cancel_pending:
		return "Stopping run..."
	var progress: String = "Starting run..."
	if _selected_count > 0:
		progress = "Running %d / %d" % [_cases_finished, _selected_count]
	elif _cases_started > 0:
		progress = "Running %d (%d done)" % [_cases_started, _cases_finished]
	if _passed_count > 0 or _failed_count > 0:
		progress += "  ·  %d passed" % _passed_count
		if _failed_count > 0:
			progress += "  ·  %d failed" % _failed_count
	return progress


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
