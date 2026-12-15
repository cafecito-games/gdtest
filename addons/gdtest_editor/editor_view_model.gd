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
## Emitted when discovered tests, case outcomes, or run-level diagnostics change.
signal results_changed
## Emitted when the selected case or file item changes in the compact runner.
signal selection_changed(selected_case_id: String, selected_file_path: String)
## Emitted when the test tree search query or Failed-only filter changes.
signal filter_changed
## Emitted when the active editor script target for `Run file` changes.
signal active_script_changed(relative_path: String)
## Emitted when Explorer filter, profile, or authoritative preview state changes.
signal explorer_state_changed
## Emitted when CLI-affecting Explorer selectors change and require a refreshed preview.
signal explorer_preview_needed
## Emitted when frozen session run history, historical selection, or rerun mismatch changes.
signal run_history_changed
## Emitted when discovered benchmarks, sample settings, results, or comparison state changes.
signal benchmark_state_changed
## Emitted when Settings snapshot, unsaved draft, validation, or conflict state changes.
signal settings_state_changed

## Dock layout presentation modes.
enum LayoutMode { COMPACT, EXPANDED }

## Top-level pages available inside the expanded workspace.
enum WorkspaceView { EXPLORER, SUMMARY, BENCHMARKS, SETTINGS }

## Pure benchmark discovery, sample distribution, and comparison state model script.
const BenchmarkViewModel = preload("res://addons/gdtest_editor/benchmark_view_model.gd")
## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Pure typed dictionary helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Read-only runtime inspector script.
const RuntimeProbe = preload("res://addons/gdtest_editor/runtime_probe.gd")
## Pure run-history and toolbar summary formatting helper script.
const RunHistoryFormatter = preload("res://addons/gdtest_editor/run_history_formatter.gd")
## Immutable bounded session run history store script.
const RunHistoryStore = preload("res://addons/gdtest_editor/run_history_store.gd")
## Pure Settings state, provenance, and minimal-patch model script.
const SettingsModel = preload("res://addons/gdtest_editor/settings_model.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")
## Project-scoped watch state machine script.
const WatchStateModel = preload("res://addons/gdtest_editor/watch_state_model.gd")

## ConfigFile section storing per-project gdtest editor layout preferences.
const LAYOUT_CONFIG_SECTION: String = "gdtest_editor"

const _KEY_LAYOUT_MODE: String = "layout_mode"
const _KEY_ACTIVE_VIEW: String = "active_view"
const _KEY_COMPACT_SPLIT_OFFSET: String = "compact_split_offset"
const _KEY_EXPANDED_SPLIT_OFFSET: String = "expanded_split_offset"
const _KEY_SELECTED_PROFILE_NAME: String = "selected_profile_name"
const _KEY_WATCH_PREFERRED_MODE: String = "watch_preferred_mode"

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

## Product version required by this editor plugin release.
var runtime_expected_product_version: String:
	get:
		return _runtime_expected_product_version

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

## Canonical filesystem root for the currently bound Godot project.
var project_root: String:
	get:
		return _project_root

## Validated project-relative path of the active script in ScriptEditor, or empty.
var active_script_path: String:
	get:
		return _active_script_path

## Currently selected stable test case identifier in the test tree, or empty.
var selected_case_id: String:
	get:
		return _selected_case_id

## Currently selected project-relative test file path in the test tree, or empty.
var selected_file_path: String:
	get:
		return _selected_file_path

## Active search filter query applied to the compact test tree.
var filter_text: String:
	get:
		return _filter_text

## Whether the compact test tree currently filters to failing cases only.
var failed_only: bool:
	get:
		return _failed_only

## Total duration in nanoseconds of the active or most recent test run.
var run_duration_ns: int:
	get:
		return _run_duration_ns

## Settings provenance, draft, validation, and minimal-patch model.
var settings_model: SettingsModel:
	get:
		return _settings_model

## Project-scoped watch state machine (always Manual by default on startup).
var watch_state: WatchStateModel:
	get:
		return _watch_state

var _layout_mode: int = LayoutMode.COMPACT
var _active_view: int = WorkspaceView.EXPLORER
var _runtime_status: int = RuntimeProbe.Status.MISSING_RUNTIME
var _runtime_product_version: String = ""
var _runtime_expected_product_version: String = RuntimeProbe.EDITOR_PRODUCT_VERSION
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
var _stream_finalized: bool = true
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
var _project_root: String = ""
var _active_script_path: String = ""
var _selected_case_id: String = ""
var _selected_file_path: String = ""
var _selection_pinned_by_user: bool = false
var _filter_text: String = ""
var _failed_only: bool = false
var _run_duration_ns: int = 0
var _result_store: TestResultStore = TestResultStore.new()
var _explorer_filter_model: ExplorerFilterModel = ExplorerFilterModel.new()
var _run_history_store: RunHistoryStore = RunHistoryStore.new()
var _watch_state: WatchStateModel = WatchStateModel.new()
var _active_scope_metadata: Dictionary[String, Variant] = {}
var _scope_metadata_by_request: Dictionary[String, Dictionary] = {}
var _benchmark_view_model: BenchmarkViewModel = BenchmarkViewModel.new()
var _settings_model: SettingsModel = SettingsModel.new()


## Returns the underlying `TestResultStore` holding catalog, outcomes, and diagnostics.
func get_result_store() -> TestResultStore:
	return _result_store


## Returns the Explorer filter, profile, and authoritative preview model.
func get_explorer_filter_model() -> ExplorerFilterModel:
	return _explorer_filter_model


## Returns the immutable, bounded project-session run history store.
func get_run_history_store() -> RunHistoryStore:
	return _run_history_store


## Emits a history update notification after mutations on `get_run_history_store()`.
func notify_run_history_changed() -> void:
	run_history_changed.emit()


## Returns the isolated benchmark discovery, sample distribution, and baseline model.
func get_benchmark_view_model() -> BenchmarkViewModel:
	return _benchmark_view_model


## Emits benchmark state notifications after mutations on `get_benchmark_view_model()`.
func notify_benchmark_state_changed(p_persist_preferences: bool = false) -> void:
	benchmark_state_changed.emit()
	if p_persist_preferences:
		preferences_changed.emit()


## Emits Explorer state notifications after direct mutations on `get_explorer_filter_model()`.
func notify_explorer_state_changed(
		p_request_preview: bool = false,
		p_persist_preferences: bool = false
) -> void:
	explorer_state_changed.emit()
	if p_request_preview:
		explorer_preview_needed.emit()
	if p_persist_preferences:
		preferences_changed.emit()


## Sets the canonical project root used for fail-closed source location and file validation.
func set_project_root(p_project_root: String) -> void:
	var canonical: String = SourceLocationResolver.canonicalize_directory(p_project_root)
	if canonical == _project_root:
		return
	_project_root = canonical
	_result_store.clear()
	_explorer_filter_model.clear_all_state()
	_run_history_store.clear()
	_watch_state.clear_project_state()
	_active_scope_metadata.clear()
	_scope_metadata_by_request.clear()
	_stream_finalized = true
	_benchmark_view_model.clear_all_state()
	_settings_model.clear_all_state()
	_selected_case_id = ""
	_selected_file_path = ""
	_selection_pinned_by_user = false
	results_changed.emit()
	explorer_state_changed.emit()
	run_history_changed.emit()
	benchmark_state_changed.emit()
	settings_state_changed.emit()


## Updates the active editor script path used by `Run file` (project-relative or empty).
func set_active_script_path(p_relative_path: String) -> void:
	var validated: String = SourceLocationResolver.resolve_project_script_path(
			_project_root,
			p_relative_path
	) if not _project_root.is_empty() and not p_relative_path.is_empty() else ""
	if validated == _active_script_path:
		return
	_active_script_path = validated
	active_script_changed.emit(_active_script_path)


## Selects one test case by stable ID (preserving file selection metadata).
func set_selected_case_id(p_case_id: String) -> void:
	var normalized: String = p_case_id.strip_edges()
	_selection_pinned_by_user = not normalized.is_empty()
	var next_file: String = _selected_file_path
	if not normalized.is_empty():
		var case_entry: Dictionary[String, Variant] = _result_store.get_case(normalized)
		if not case_entry.is_empty():
			next_file = str(case_entry.get("file", ""))
	if normalized == _selected_case_id and next_file == _selected_file_path:
		return
	_selected_case_id = normalized
	_selected_file_path = next_file
	selection_changed.emit(_selected_case_id, _selected_file_path)


## Selects one test file group row in the tree (clearing case selection when needed).
func set_selected_file_path(p_file_path: String) -> void:
	var normalized: String = p_file_path.strip_edges()
	_selection_pinned_by_user = not normalized.is_empty()
	if normalized == _selected_file_path and _selected_case_id.is_empty():
		return
	_selected_case_id = ""
	_selected_file_path = normalized
	selection_changed.emit(_selected_case_id, _selected_file_path)


## Updates the search filter query applied to the compact test tree.
func set_filter_text(p_query: String) -> void:
	if p_query == _filter_text:
		return
	_filter_text = p_query
	filter_changed.emit()


## Updates whether the compact test tree filters strictly to failing cases.
func set_failed_only(p_enabled: bool) -> void:
	if p_enabled == _failed_only:
		return
	_failed_only = p_enabled
	filter_changed.emit()


## Resolves the target project-relative test script for `Run file`, or empty when unavailable.
func resolve_run_file_target() -> String:
	if not _active_script_path.is_empty() and _is_runnable_test_file(_active_script_path):
		return _active_script_path
	if not _selected_case_id.is_empty():
		var case_entry: Dictionary[String, Variant] = _result_store.get_case(_selected_case_id)
		var case_file: String = str(case_entry.get("file", ""))
		if not case_file.is_empty() and _is_runnable_test_file(case_file):
			return case_file
	if not _selected_file_path.is_empty() and _is_runnable_test_file(_selected_file_path):
		return _selected_file_path
	return ""


## Returns the exact validated stable case IDs eligible for `Rerun failed`.
func get_failed_case_ids() -> PackedStringArray:
	return _result_store.get_failed_case_ids()


## Begins tracking a newly dispatched scoped run inside the result store.
func begin_scoped_run(
		p_request_id: String,
		p_scope_kind: String,
		p_scope_label: String,
		p_target_file: String = "",
		p_target_case_ids: PackedStringArray = PackedStringArray(),
		p_scope_metadata: Dictionary[String, Variant] = {}
) -> void:
	_result_store.begin_run(
			p_request_id,
			p_scope_kind,
			p_scope_label,
			p_target_file,
			p_target_case_ids
	)
	_active_scope_metadata = Framing.clone_dict(p_scope_metadata)
	_active_scope_metadata["scope_kind"] = p_scope_kind
	_active_scope_metadata["scope_label"] = (
			p_scope_label if not p_scope_label.is_empty()
			else "All tests"
	)
	if not p_target_file.is_empty() and not _active_scope_metadata.has("target_file"):
		_active_scope_metadata["target_file"] = p_target_file
	if not p_target_case_ids.is_empty() and not _active_scope_metadata.has("selected_case_ids"):
		_active_scope_metadata["selected_case_ids"] = p_target_case_ids.duplicate()
	if not p_request_id.is_empty():
		_scope_metadata_by_request[p_request_id] = Framing.clone_dict(_active_scope_metadata)
	if not p_target_case_ids.is_empty() and _selected_case_id.is_empty():
		_selected_case_id = p_target_case_ids[0]
	results_changed.emit()


## Applies a completed `gdtest list --json` discovery document to the result store.
func apply_discovery_document(p_document: Dictionary[String, Variant]) -> void:
	var store_updated: bool = _result_store.apply_discovery_document(p_document)
	var explorer_updated: bool = _explorer_filter_model.apply_baseline_discovery(p_document)
	if store_updated:
		_ensure_valid_selection()
		results_changed.emit()
	if store_updated or explorer_updated:
		explorer_state_changed.emit()


## Applies a completed `gdtest profiles --json` document to the Explorer profile picker.
func apply_profiles_document(p_document: Dictionary[String, Variant]) -> void:
	if _explorer_filter_model.apply_profiles_document(p_document):
		explorer_state_changed.emit()


## Applies a completed `gdtest config show --json` document to update focus policy and profiles.
func apply_config_document(p_document: Dictionary[String, Variant]) -> void:
	if str(p_document.get("status", "")) != "ok":
		return
	var effective: Dictionary[String, Variant] = Framing.to_string_dict(p_document.get("effective"))
	if effective.has("only_mode"):
		_result_store.set_only_mode(str(effective["only_mode"]))
		results_changed.emit()
	if _explorer_filter_model.apply_config_document(p_document):
		explorer_state_changed.emit()


## Applies every event immediately. Bridge callers reconcile selection and notify
## listeners once through the snapshot that follows each batch.
func apply_stream_event(
		p_request_id: String,
		p_record: Dictionary[String, Variant],
		p_wait_for_snapshot: bool = false
) -> void:
	if _result_store.apply_stream_event(p_request_id, p_record) and not p_wait_for_snapshot:
		_ensure_valid_selection()
		results_changed.emit()


## Returns whether the installed gdtest runtime is present and protocol-compatible.
func is_runtime_healthy() -> bool:
	return _runtime_status == RuntimeProbe.Status.READY


## Returns whether a CLI diagnosis banner should be shown (healthy runtime but broken CLI).
func should_show_cli_diagnosis() -> bool:
	return is_runtime_healthy() and _cli_checked and not _cli_ready


## Returns whether a test run is actively executing or draining its final stream records.
func is_running() -> bool:
	return (
			_run_state == JsonlStreamParser.BridgeState.RUNNING
			or _run_state != JsonlStreamParser.BridgeState.IDLE and not _stream_finalized
	)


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
			or _runtime_expected_product_version != p_probe.expected_product_version
			or _runtime_detected_protocol_version != p_probe.detected_protocol_version
			or _runtime_expected_protocol_version != p_probe.expected_protocol_version
			or _runtime_summary != p_probe.summary
			or _runtime_guidance != p_probe.guidance
	)
	_runtime_status = p_probe.status
	_runtime_product_version = p_probe.detected_product_version
	_runtime_expected_product_version = p_probe.expected_product_version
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
func apply_run_snapshot(
		p_snapshot: Dictionary[String, Variant],
		p_background: bool = false
) -> void:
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
	_run_duration_ns = int(p_snapshot.get("duration_ns", 0))
	_last_diagnostics.clear()
	for item_variant: Variant in Framing.array_field(p_snapshot, "diagnostics"):
		if typeof(item_variant) == TYPE_DICTIONARY:
			_last_diagnostics.append(Framing.to_string_dict(item_variant))
	var history_frozen: bool = false
	var stream_finalized: bool = bool(p_snapshot.get("stream_finalized", true))
	_stream_finalized = stream_finalized or _run_state == JsonlStreamParser.BridgeState.IDLE
	if not _active_request_id.is_empty():
		_result_store.apply_run_snapshot(_active_request_id, p_snapshot)
		_ensure_valid_selection()
		var command_kind: int = int(
				p_snapshot.get("command_kind", JsonlStreamParser.CommandKind.RUN)
		)
		var is_terminal: bool = (
				_run_state != JsonlStreamParser.BridgeState.IDLE
				and _run_state != JsonlStreamParser.BridgeState.RUNNING
		)
		if (
				is_terminal
				and stream_finalized
				and command_kind == JsonlStreamParser.CommandKind.RUN
				and not _run_history_store.has_frozen_request(_active_request_id)
		):
			var scope_metadata: Dictionary[String, Variant] = Framing.to_string_dict(
					_scope_metadata_by_request[_active_request_id]
			) if _scope_metadata_by_request.has(_active_request_id) else _active_scope_metadata
			_scope_metadata_by_request.erase(_active_request_id)
			var frozen: Dictionary[String, Variant] = _run_history_store.freeze_run(
					_active_request_id,
					scope_metadata,
					p_snapshot,
					_result_store,
					p_background
			)
			history_frozen = not frozen.is_empty()
	run_state_changed.emit()
	results_changed.emit()
	if history_frozen:
		run_history_changed.emit()


## Freezes a finalized run into history even if a newer primary run already superseded it.
func record_completed_run_history(
		p_request_id: String,
		p_snapshot: Dictionary[String, Variant]
) -> bool:
	if (
			p_request_id.is_empty()
			or not _scope_metadata_by_request.has(p_request_id)
			or _run_history_store.has_frozen_request(p_request_id)
	):
		return false
	if not bool(p_snapshot.get("stream_finalized", true)):
		return false
	var command_kind: int = int(p_snapshot.get("command_kind", JsonlStreamParser.CommandKind.RUN))
	if command_kind != JsonlStreamParser.CommandKind.RUN:
		return false
	var snapshot_state: int = int(p_snapshot.get("state", JsonlStreamParser.BridgeState.IDLE))
	if (
			snapshot_state == JsonlStreamParser.BridgeState.IDLE
			or snapshot_state == JsonlStreamParser.BridgeState.RUNNING
	):
		return false
	var scope_metadata: Dictionary[String, Variant] = Framing.to_string_dict(
			_scope_metadata_by_request[p_request_id]
	)
	_scope_metadata_by_request.erase(p_request_id)
	var frozen: Dictionary[String, Variant] = _run_history_store.freeze_run(
			p_request_id,
			scope_metadata,
			p_snapshot,
			null
	)
	if frozen.is_empty():
		return false
	run_history_changed.emit()
	return true


func _is_runnable_test_file(p_relative_path: String) -> bool:
	if _result_store.has_file(p_relative_path):
		return true
	if _project_root.is_empty():
		return false
	var validated: String = SourceLocationResolver.resolve_project_script_path(
			_project_root,
			p_relative_path
	)
	if validated.is_empty():
		return false
	return validated.to_lower().ends_with(".test.gd")


func _ensure_valid_selection() -> void:
	var failed_ids: PackedStringArray = _result_store.get_failed_case_ids()
	if not _selection_pinned_by_user and not failed_ids.is_empty():
		_select_case_from_store(failed_ids[0])
		return
	if not _selected_case_id.is_empty() and _result_store.has_case(_selected_case_id):
		var current_case: Dictionary[String, Variant] = _result_store.get_case(_selected_case_id)
		_selected_file_path = str(current_case.get("file", _selected_file_path))
		return
	if (
			_selection_pinned_by_user
			and _selected_case_id.is_empty()
			and not _selected_file_path.is_empty()
			and _result_store.has_file(_selected_file_path)
	):
		return
	if not failed_ids.is_empty():
		_select_case_from_store(failed_ids[0])
		return
	var all_ids: PackedStringArray = _result_store.get_all_case_ids()
	if not all_ids.is_empty():
		_select_case_from_store(all_ids[0])
		return
	_selected_case_id = ""


func _select_case_from_store(p_case_id: String) -> void:
	_selected_case_id = p_case_id
	_selected_file_path = str(_result_store.get_case(p_case_id).get("file", ""))


## Resets run progress and returns the view model to `BridgeState.IDLE`.
func reset_run_state() -> void:
	_scope_metadata_by_request.clear()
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
	var section: String = LAYOUT_CONFIG_SECTION
	p_configuration.set_value(section, _KEY_LAYOUT_MODE, _layout_mode)
	p_configuration.set_value(section, _KEY_ACTIVE_VIEW, _active_view)
	p_configuration.set_value(section, _KEY_COMPACT_SPLIT_OFFSET, _compact_split_offset)
	p_configuration.set_value(section, _KEY_EXPANDED_SPLIT_OFFSET, _expanded_split_offset)
	p_configuration.set_value(
			section,
			_KEY_SELECTED_PROFILE_NAME,
			_explorer_filter_model.selected_profile_name
	)
	_benchmark_view_model.save_preferences_to_config(p_configuration, LAYOUT_CONFIG_SECTION)
	p_configuration.set_value(section, _KEY_WATCH_PREFERRED_MODE, _watch_state.preferred_watch_mode)


## Restores project-scoped layout preferences from Godot's editor layout ConfigFile.
func load_layout_from_config(p_configuration: ConfigFile) -> void:
	var section: String = LAYOUT_CONFIG_SECTION
	if p_configuration == null or not p_configuration.has_section(section):
		return
	var saved_mode: int = _normalize_layout_mode(
			int(p_configuration.get_value(section, _KEY_LAYOUT_MODE, _layout_mode))
	)
	var saved_view: int = _normalize_workspace_view(
			int(p_configuration.get_value(section, _KEY_ACTIVE_VIEW, _active_view))
	)
	var saved_compact_offset: int = int(
			p_configuration.get_value(section, _KEY_COMPACT_SPLIT_OFFSET, _compact_split_offset)
	)
	var saved_expanded_offset: int = int(
			p_configuration.get_value(section, _KEY_EXPANDED_SPLIT_OFFSET, _expanded_split_offset)
	)
	var saved_profile_name: String = str(
			p_configuration.get_value(
					section,
					_KEY_SELECTED_PROFILE_NAME,
					_explorer_filter_model.selected_profile_name
			)
	).strip_edges()
	_watch_state.set_preferred_watch_mode(
			int(
					p_configuration.get_value(
							section,
							_KEY_WATCH_PREFERRED_MODE,
							_watch_state.preferred_watch_mode
					)
			)
	)
	var mode_changed: bool = saved_mode != _layout_mode
	var view_changed: bool = saved_view != _active_view
	var offsets_changed: bool = (
			saved_compact_offset != _compact_split_offset
			or saved_expanded_offset != _expanded_split_offset
	)
	var profile_changed: bool = _explorer_filter_model.set_selected_profile_name(saved_profile_name)
	var benchmark_changed: bool = _benchmark_view_model.load_preferences_from_config(
			p_configuration,
			LAYOUT_CONFIG_SECTION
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
	if profile_changed:
		explorer_state_changed.emit()
		explorer_preview_needed.emit()
	if benchmark_changed:
		benchmark_state_changed.emit()


## Returns a concise human-readable progress or outcome summary string for toolbars.
func format_run_summary() -> String:
	return RunHistoryFormatter.format_toolbar_run_summary(
			_run_state,
			_cancel_pending,
			_selected_count,
			_cases_started,
			_cases_finished,
			_passed_count,
			_failed_count,
			_last_status_message
	)


## Returns the human-readable title for a workspace page enum value.
static func view_title(p_view: int) -> String:
	var titles: PackedStringArray = PackedStringArray(
			["Explorer", "Summary", "Benchmarks", "Settings"]
	)
	return titles[p_view] if p_view >= 0 and p_view < titles.size() else "Explorer"


static func _normalize_layout_mode(p_mode: int) -> int:
	return LayoutMode.EXPANDED if p_mode == LayoutMode.EXPANDED else LayoutMode.COMPACT


static func _normalize_workspace_view(p_view: int) -> int:
	if p_view >= WorkspaceView.EXPLORER and p_view <= WorkspaceView.SETTINGS:
		return p_view
	return WorkspaceView.EXPLORER
