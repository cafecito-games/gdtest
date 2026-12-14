## Compact bottom-dock test runner shell keeping the Script Editor visible above.
@tool
extends VBoxContainer

## Emitted when the user requests running all tests from the compact toolbar.
signal run_all_requested
## Emitted when the user requests running only the targeted project test file.
signal run_file_requested(file_path: String)
## Emitted when the user requests rerunning only the exact failing stable test IDs.
signal rerun_failed_requested(case_ids: PackedStringArray)
## Emitted when the user requests running only the selected test case ID.
signal run_case_requested(case_id: String)
## Emitted when the user activates a validated source location link.
signal open_source_requested(location: Dictionary[String, Variant])
## Emitted when the user requests stopping the currently active test run.
signal stop_requested
## Emitted when the user requests switching from compact mode to the expanded workspace.
signal expand_requested
## Emitted when the user requests re-checking the gdtest runtime installation.
signal recheck_runtime_requested
## Emitted when the user requests re-probing the gdtest CLI executable.
signal retry_cli_requested
## Emitted when the user drags the compact horizontal split divider.
signal split_offset_changed(offset: int)

## CLI error diagnosis banner script.
const CliDiagnosisBanner = preload("res://addons/gdtest_editor/cli_diagnosis_banner.gd")
## Searchable file and case tree script.
const CompactTestTree = preload("res://addons/gdtest_editor/compact_test_tree.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Right-hand failure and result inspector script.
const FailureInspectorPanel = preload("res://addons/gdtest_editor/failure_inspector_panel.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Actionable setup guidance panel script.
const SetupGuidancePanel = preload("res://addons/gdtest_editor/setup_guidance_panel.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _view_model: EditorViewModel

var _toolbar_panel: PanelContainer
var _toolbar_row: HBoxContainer
var _run_all_button: Button
var _run_file_button: Button
var _rerun_failed_button: Button
var _focus_badge_panel: PanelContainer
var _focus_badge_label: Label
var _scope_label: Label
var _metrics_row: HBoxContainer
var _duration_label: Label
var _expand_button: Button

var _progress_bar_track: Control
var _progress_bar_background: ColorRect
var _progress_bar_pass_fill: ColorRect
var _progress_bar_fail_fill: ColorRect
var _progress_bar_warning_fill: ColorRect

var _split_container: HSplitContainer
var _left_panel: PanelContainer
var _test_tree: CompactTestTree
var _right_panel: PanelContainer
var _right_scroll: ScrollContainer
var _right_column: VBoxContainer
var _setup_guidance: SetupGuidancePanel
var _cli_diagnosis: CliDiagnosisBanner
var _failure_inspector: FailureInspectorPanel

var _summary_metrics_snapshot: String = ""


func _init() -> void:
	name = "CompactRunnerShell"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	clip_contents = true
	add_theme_constant_override(&"separation", 0)
	_build_layout()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _applying_theme:
		apply_theme(_ui_scale)
	elif p_what == NOTIFICATION_RESIZED and is_node_ready():
		_update_responsive_toolbar()
		_update_progress_bar_geometry()


func _shortcut_input(p_event: InputEvent) -> void:
	if not visible or not p_event is InputEventKey:
		return
	var key_event: InputEventKey = p_event as InputEventKey
	if not key_event.pressed or key_event.echo:
		return
	var focus_owner: Control = (
			get_viewport().gui_get_focus_owner() if get_viewport() != null
			else null
	)
	if focus_owner == null or not is_ancestor_of(focus_owner):
		return
	if key_event.keycode == KEY_F and key_event.is_command_or_control_pressed():
		_test_tree.focus_search()
		accept_event()


## Synchronizes compact shell toolbar, progress bar, tree, and inspector with view model state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var runtime_healthy: bool = _view_model.is_runtime_healthy()
	var cli_diagnosis_visible: bool = _view_model.should_show_cli_diagnosis()
	var can_run: bool = _view_model.can_execute_tests()
	var is_running: bool = _view_model.is_running()

	_bind_toolbar_actions(can_run, is_running)
	_bind_toolbar_summary(runtime_healthy, cli_diagnosis_visible, is_running)

	_setup_guidance.bind_view_model(_view_model)
	_cli_diagnosis.bind_view_model(_view_model)
	_test_tree.bind_view_model(_view_model)
	_failure_inspector.bind_view_model(_view_model)

	if _split_container.split_offset != _view_model.compact_split_offset:
		_split_container.split_offset = _view_model.compact_split_offset
	apply_theme(_ui_scale)


## Refreshes colors, icons, typography, and minimum sizes for the active theme and scale.
func apply_theme(p_scale: float) -> void:
	if _applying_theme:
		return
	_applying_theme = true
	_ui_scale = maxf(0.5, p_scale)
	var surface: Color = EditorThemeHelper.surface_color(self)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var header_surface: Color = EditorThemeHelper.header_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var is_running: bool = _view_model != null and _view_model.is_running()
	var body_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84)
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))

	_toolbar_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(header_surface, border, _ui_scale, 10.0, 6.0, 0.0)
	)
	_toolbar_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	_apply_run_all_button_theme(is_running, button_height, body_size)
	_apply_secondary_toolbar_button_theme(
			_run_file_button,
			&"Play",
			accent,
			button_height,
			compact_size
	)
	_apply_secondary_toolbar_button_theme(
			_rerun_failed_button,
			&"Reload",
			primary_text,
			button_height,
			compact_size
	)
	_apply_secondary_toolbar_button_theme(
			_expand_button,
			&"ExpandBottomDock",
			muted_text,
			button_height,
			compact_size
	)

	var focus_color: Color = EditorThemeHelper.warning_color(self)
	_focus_badge_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(
					surface.lerp(focus_color, 0.16),
					surface.lerp(focus_color, 0.54),
					_ui_scale
			)
	)
	_focus_badge_label.add_theme_color_override(&"font_color", focus_color)
	_focus_badge_label.add_theme_font_size_override(&"font_size", caption_size)

	_scope_label.add_theme_color_override(&"font_color", muted_text)
	_scope_label.add_theme_font_size_override(&"font_size", compact_size)
	_metrics_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	_duration_label.add_theme_color_override(&"font_color", muted_text)
	_duration_label.add_theme_font_size_override(&"font_size", caption_size)
	var monospace_font: Font = EditorThemeHelper.code_font(self)
	if monospace_font != null:
		_duration_label.add_theme_font_override(&"font", monospace_font)

	var bar_height: float = float(EditorThemeHelper.scaled_int(3.0, _ui_scale))
	_progress_bar_track.custom_minimum_size = Vector2(0.0, bar_height)
	_progress_bar_background.color = border
	_progress_bar_pass_fill.color = EditorThemeHelper.success_color(self)
	_progress_bar_fail_fill.color = EditorThemeHelper.error_color(self)
	_progress_bar_warning_fill.color = EditorThemeHelper.warning_color(self)
	_update_progress_bar_geometry()

	_split_container.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(1.0, _ui_scale)
	)
	_split_container.add_theme_stylebox_override(
			&"split_bar_background",
			EditorThemeHelper.make_panel_style(border, border, _ui_scale, 0.0, 0.0)
	)

	var left_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			rail_surface,
			border,
			_ui_scale,
			8.0,
			8.0
	)
	left_style.border_width_right = EditorThemeHelper.scaled_int(1.0, _ui_scale)
	_left_panel.add_theme_stylebox_override(&"panel", left_style)
	_left_panel.custom_minimum_size = Vector2(
			minf(float(EditorThemeHelper.scaled_int(160.0, _ui_scale)), 200.0),
			0.0
	)

	_right_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(surface, border, _ui_scale, 20.0, 14.0)
	)
	_right_panel.custom_minimum_size = Vector2(
			minf(float(EditorThemeHelper.scaled_int(200.0, _ui_scale)), 240.0),
			0.0
	)
	_right_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)

	_setup_guidance.apply_theme(_ui_scale)
	_cli_diagnosis.apply_theme(_ui_scale)
	_test_tree.apply_theme(_ui_scale)
	_failure_inspector.apply_theme(_ui_scale)
	_update_responsive_toolbar()
	_applying_theme = false


## Returns whether the setup guidance banner is currently visible.
func is_setup_guidance_visible() -> bool:
	return _setup_guidance.visible


## Returns whether the CLI error diagnosis banner is currently visible.
func is_cli_diagnosis_visible() -> bool:
	return _cli_diagnosis.visible


## Returns whether all test execution triggers in the compact shell are disabled.
func are_execution_actions_disabled() -> bool:
	return _run_all_button.disabled and _run_file_button.disabled and _rerun_failed_button.disabled


## Returns the expand toggle button for keyboard and harness testing.
func get_expand_button() -> Button:
	return _expand_button


## Returns the primary run/stop button for harness inspection.
func get_run_all_button() -> Button:
	return _run_all_button


## Returns the `Run file` toolbar button for harness inspection.
func get_run_file_button() -> Button:
	return _run_file_button


## Returns the `Rerun failed` toolbar button for harness inspection.
func get_rerun_failed_button() -> Button:
	return _rerun_failed_button


## Returns the searchable grouped file and case tree component.
func get_test_tree() -> CompactTestTree:
	return _test_tree


## Returns the right-hand failure and result inspector component.
func get_failure_inspector() -> FailureInspectorPanel:
	return _failure_inspector


## Returns the CLI error diagnosis banner for harness inspection.
func get_cli_diagnosis_banner() -> CliDiagnosisBanner:
	return _cli_diagnosis


## Returns the horizontal split container separating list and detail panes.
func get_split_container() -> HSplitContainer:
	return _split_container


## Returns whether the toolbar focus-policy indicator pill is currently visible.
func is_focus_badge_visible() -> bool:
	return _focus_badge_panel.visible


## Returns the text of the toolbar focus-policy indicator pill.
func get_focus_badge_text() -> String:
	return _focus_badge_label.text


## Returns a plain-text summary snapshot of toolbar scope and outcome metrics for tests.
func get_summary_metrics_text() -> String:
	return _summary_metrics_snapshot


func _bind_toolbar_actions(p_can_run: bool, p_is_running: bool) -> void:
	if p_is_running:
		_run_all_button.text = "Stopping..." if _view_model.cancel_pending else "Stop"
		_run_all_button.disabled = _view_model.cancel_pending
		_run_all_button.tooltip_text = (
				"Waiting for the active gdtest request to stop cleanly." if _view_model.cancel_pending
				else "Gracefully stop only this editor test run."
		)
	else:
		_run_all_button.text = "Run all"
		_run_all_button.disabled = not p_can_run
		_run_all_button.tooltip_text = (
				"Run all tests in this project asynchronously via gdtest." if p_can_run
				else _view_model.execution_disabled_reason()
		)

	var file_target: String = _view_model.resolve_run_file_target()
	var can_run_file: bool = p_can_run and not p_is_running and not file_target.is_empty()
	_run_file_button.disabled = not can_run_file
	if not p_can_run:
		_run_file_button.tooltip_text = _view_model.execution_disabled_reason()
	elif p_is_running:
		_run_file_button.tooltip_text = "Stop the active run before running a file."
	elif file_target.is_empty():
		_run_file_button.tooltip_text = (
				"Open or select a project test script (*.test.gd) "
				+ "to run a single file."
		)
	else:
		_run_file_button.tooltip_text = "Run only %s." % file_target

	var failed_ids: PackedStringArray = _view_model.get_failed_case_ids()
	var can_rerun_failed: bool = p_can_run and not p_is_running and not failed_ids.is_empty()
	_rerun_failed_button.disabled = not can_rerun_failed
	if not p_can_run:
		_rerun_failed_button.tooltip_text = _view_model.execution_disabled_reason()
	elif p_is_running:
		_rerun_failed_button.tooltip_text = "Stop the active run before rerunning failed tests."
	elif failed_ids.is_empty():
		_rerun_failed_button.tooltip_text = "No failing test cases to rerun."
	else:
		_rerun_failed_button.tooltip_text = "Rerun %d failing test case%s by exact stable ID." % [
			failed_ids.size(),
			"" if failed_ids.size() == 1 else "s",
		]


func _bind_toolbar_summary(
		p_runtime_healthy: bool,
		p_cli_diagnosis_visible: bool,
		p_is_running: bool
) -> void:
	_clear_children(_metrics_row)
	var summary_parts: PackedStringArray = PackedStringArray()

	if not p_runtime_healthy:
		_focus_badge_panel.visible = false
		_scope_label.text = _view_model.runtime_summary
		_duration_label.visible = false
		_summary_metrics_snapshot = _scope_label.text
		return
	if p_cli_diagnosis_visible:
		_focus_badge_panel.visible = false
		_scope_label.text = _view_model.cli_summary
		_duration_label.visible = false
		_summary_metrics_snapshot = _scope_label.text
		return

	var store: TestResultStore = _view_model.get_result_store()
	var focus_badge: String = store.format_focus_policy_badge()
	_focus_badge_panel.visible = not focus_badge.is_empty()
	_focus_badge_label.text = focus_badge
	if _focus_badge_panel.visible:
		_focus_badge_panel.tooltip_text = (
				"Focus markers (only_mode=%s) currently constrain Run all."
				% store.get_only_mode()
		)
		summary_parts.append(focus_badge)

	var metrics: Dictionary[String, Variant] = store.get_summary_metrics()
	var run_state: int = _view_model.run_state
	var selected: int = int(metrics.get("selected", _view_model.selected_count))
	var executed: int = int(metrics.get("executed", _view_model.cases_finished))
	var passed: int = int(metrics.get("passed", _view_model.passed_count))
	var failed: int = int(metrics.get("failed", _view_model.failed_count))
	var skipped: int = int(metrics.get("skipped", _view_model.skipped_count))
	var todo_count: int = int(metrics.get("todo", _view_model.todo_count))
	var void_count: int = int(metrics.get("void", _view_model.void_count))
	var errored: int = int(metrics.get("errored", _view_model.errored_count))
	var canceled: int = int(metrics.get("canceled", _view_model.canceled_count))
	var stale_count: int = int(metrics.get("stale", 0))
	var stale_run: bool = bool(metrics.get("stale_run", false))
	var incomplete_count: int = int(metrics.get("incomplete_count", 0))

	if p_is_running:
		if _view_model.cancel_pending:
			_scope_label.text = "Stopping..."
		elif selected > 0:
			_scope_label.text = "Running %d / %d" % [_view_model.cases_finished, selected]
		else:
			_scope_label.text = "Running..."
	elif run_state == JsonlStreamParser.BridgeState.IDLE:
		var total_discovered: int = store.get_all_case_ids().size()
		_scope_label.text = "%d test%s" % [
			total_discovered,
			"" if total_discovered == 1 else "s",
		] if total_discovered > 0 else "No runs yet"
	elif run_state == JsonlStreamParser.BridgeState.EMPTY:
		_scope_label.text = "0 tests selected"
	elif run_state == JsonlStreamParser.BridgeState.CANCELED:
		_scope_label.text = "Canceled (%d / %d)" % [
			executed,
			selected,
		] if selected > 0 else "Canceled"
	elif run_state == JsonlStreamParser.BridgeState.INCOMPLETE or incomplete_count > 0:
		_scope_label.text = "Incomplete (%d / %d)" % [
			executed,
			selected,
		] if selected > 0 else "Incomplete"
	elif run_state == JsonlStreamParser.BridgeState.STRICT_FAILED:
		_scope_label.text = "Strict failed"
	elif run_state == JsonlStreamParser.BridgeState.STALE or stale_run:
		_scope_label.text = "Stale"
	else:
		_scope_label.text = str(metrics.get("scope_label", "All tests"))
	summary_parts.append(_scope_label.text)

	if (
			run_state != JsonlStreamParser.BridgeState.IDLE
			and run_state != JsonlStreamParser.BridgeState.EMPTY
	):
		var success_color: Color = EditorThemeHelper.success_color(self)
		var error_color: Color = EditorThemeHelper.error_color(self)
		var warning_color: Color = EditorThemeHelper.warning_color(self)
		if passed > 0 or failed == 0 and errored == 0 and not p_is_running:
			_add_metric_chip(&"StatusSuccess", "%d passed" % passed, success_color)
			summary_parts.append("%d passed" % passed)
		if failed > 0:
			_add_metric_chip(&"StatusError", "%d failed" % failed, error_color)
			summary_parts.append("%d failed" % failed)
		if errored > 0:
			var error_text: String = "%d error%s" % [errored, "" if errored == 1 else "s"]
			_add_metric_chip(&"StatusError", error_text, error_color)
			summary_parts.append(error_text)
		if skipped > 0:
			_add_metric_chip(&"Forward", "%d skipped" % skipped, warning_color)
			summary_parts.append("%d skipped" % skipped)
		if todo_count > 0:
			_add_metric_chip(&"Edit", "%d todo" % todo_count, warning_color)
			summary_parts.append("%d todo" % todo_count)
		if void_count > 0:
			_add_metric_chip(&"StatusWarning", "%d void" % void_count, warning_color)
			summary_parts.append("%d void" % void_count)
		if canceled > 0:
			_add_metric_chip(&"Stop", "%d canceled" % canceled, warning_color)
			summary_parts.append("%d canceled" % canceled)
		if stale_count > 0:
			_add_metric_chip(&"StatusWarning", "%d stale" % stale_count, warning_color)
			summary_parts.append("%d stale" % stale_count)

	var duration_ns: int = int(metrics.get("duration_ns", _view_model.run_duration_ns))
	var show_duration: bool = (
			not p_is_running
			and run_state != JsonlStreamParser.BridgeState.IDLE
			and run_state != JsonlStreamParser.BridgeState.CANCELED
			and duration_ns > 0
	)
	_duration_label.visible = show_duration
	if show_duration:
		_duration_label.text = Framing.format_duration_ns(duration_ns)
		summary_parts.append(_duration_label.text)

	_summary_metrics_snapshot = "  ·  ".join(summary_parts)


func _add_metric_chip(p_icon_name: StringName, p_text: String, p_color: Color) -> void:
	var chip: HBoxContainer = HBoxContainer.new()
	chip.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(4.0, _ui_scale))
	var icon_rect: TextureRect = TextureRect.new()
	var texture: Texture2D = EditorThemeHelper.editor_icon(self, p_icon_name)
	icon_rect.texture = texture
	icon_rect.visible = texture != null
	icon_rect.modulate = p_color
	icon_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	var icon_dimension: float = float(
			maxi(
					EditorThemeHelper.relative_font_size(self, _ui_scale, 0.88),
					EditorThemeHelper.scaled_int(13.0, _ui_scale)
			)
	)
	icon_rect.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	icon_rect.custom_minimum_size = Vector2(icon_dimension, icon_dimension)
	chip.add_child(icon_rect)

	var label: Label = Label.new()
	label.text = p_text
	label.add_theme_color_override(&"font_color", p_color)
	label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.88)
	)
	chip.add_child(label)
	_metrics_row.add_child(chip)


func _apply_run_all_button_theme(
		p_is_running: bool,
		p_button_height: float,
		p_font_size: int
) -> void:
	_run_all_button.icon = EditorThemeHelper.editor_icon(self, &"Stop" if p_is_running else &"Play")
	_run_all_button.custom_minimum_size = Vector2(0.0, p_button_height)
	_run_all_button.add_theme_font_size_override(&"font_size", p_font_size)
	if p_is_running:
		var stop_normal: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
				self,
				_ui_scale,
				false,
				false
		)
		var stop_hover: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
				self,
				_ui_scale,
				false,
				true
		)
		_run_all_button.add_theme_stylebox_override(&"normal", stop_normal)
		_run_all_button.add_theme_stylebox_override(&"hover", stop_hover)
		_run_all_button.add_theme_stylebox_override(&"pressed", stop_normal)
		_run_all_button.add_theme_stylebox_override(&"disabled", stop_normal)
		var primary_text: Color = EditorThemeHelper.primary_text_color(self)
		_run_all_button.add_theme_color_override(&"font_color", primary_text)
		_run_all_button.add_theme_color_override(&"font_hover_color", primary_text)
		_run_all_button.add_theme_color_override(
				&"icon_normal_color",
				EditorThemeHelper.error_color(self)
		)
		_run_all_button.add_theme_color_override(
				&"icon_hover_color",
				EditorThemeHelper.error_color(self)
		)
	else:
		var primary_normal: StyleBoxFlat = EditorThemeHelper.make_primary_button_style(
				self,
				_ui_scale,
				false,
				false
		)
		var primary_hover: StyleBoxFlat = EditorThemeHelper.make_primary_button_style(
				self,
				_ui_scale,
				true,
				false
		)
		var primary_disabled: StyleBoxFlat = EditorThemeHelper.make_primary_button_style(
				self,
				_ui_scale,
				false,
				true
		)
		var foreground: Color = EditorThemeHelper.primary_button_foreground(self)
		_run_all_button.add_theme_stylebox_override(&"normal", primary_normal)
		_run_all_button.add_theme_stylebox_override(&"hover", primary_hover)
		_run_all_button.add_theme_stylebox_override(&"pressed", primary_normal)
		_run_all_button.add_theme_stylebox_override(&"disabled", primary_disabled)
		_run_all_button.add_theme_color_override(&"font_color", foreground)
		_run_all_button.add_theme_color_override(&"font_hover_color", foreground)
		_run_all_button.add_theme_color_override(&"font_pressed_color", foreground)
		_run_all_button.add_theme_color_override(&"icon_normal_color", foreground)
		_run_all_button.add_theme_color_override(&"icon_hover_color", foreground)


func _apply_secondary_toolbar_button_theme(
		p_button: Button,
		p_icon_name: StringName,
		p_icon_tint: Color,
		p_button_height: float,
		p_font_size: int
) -> void:
	p_button.icon = EditorThemeHelper.editor_icon(self, p_icon_name)
	p_button.custom_minimum_size = Vector2(0.0, p_button_height)
	p_button.add_theme_font_size_override(&"font_size", p_font_size)
	var flat_normal: StyleBoxFlat = EditorThemeHelper.make_flat_button_style(self, _ui_scale, false)
	var flat_hover: StyleBoxFlat = EditorThemeHelper.make_flat_button_style(self, _ui_scale, true)
	p_button.add_theme_stylebox_override(&"normal", flat_normal)
	p_button.add_theme_stylebox_override(&"pressed", flat_hover)
	p_button.add_theme_stylebox_override(&"hover", flat_hover)
	p_button.add_theme_stylebox_override(&"disabled", flat_normal)
	p_button.add_theme_color_override(&"icon_normal_color", p_icon_tint)
	p_button.add_theme_color_override(&"icon_hover_color", p_icon_tint)


func _update_progress_bar_geometry() -> void:
	if _progress_bar_track == null or _progress_bar_pass_fill == null:
		return
	var track_width: float = _progress_bar_track.size.x
	var track_height: float = _progress_bar_track.size.y
	if track_width <= 0.0:
		return
	_progress_bar_pass_fill.position = Vector2.ZERO
	_progress_bar_pass_fill.size = Vector2(0.0, track_height)
	_progress_bar_fail_fill.position = Vector2.ZERO
	_progress_bar_fail_fill.size = Vector2(0.0, track_height)
	_progress_bar_warning_fill.position = Vector2.ZERO
	_progress_bar_warning_fill.size = Vector2(0.0, track_height)
	if _view_model == null:
		return
	if not _view_model.is_runtime_healthy() or _view_model.should_show_cli_diagnosis():
		_progress_bar_warning_fill.size = Vector2(track_width, track_height)
		return
	var run_state: int = _view_model.run_state
	if run_state != JsonlStreamParser.BridgeState.IDLE:
		_apply_run_progress_segments(run_state, track_width, track_height)


func _apply_run_progress_segments(
		p_run_state: int,
		p_track_width: float,
		p_track_height: float
) -> void:
	var metrics: Dictionary[String, Variant] = _view_model.get_result_store().get_summary_metrics()
	var passed: int = int(metrics.get("passed", 0))
	var failed_total: int = int(metrics.get("failed", 0)) + int(metrics.get("errored", 0))
	var warning_total: int = int(
			metrics.get("skipped", 0)
	) + int(
			metrics.get("todo", 0)
	) + int(metrics.get("void", 0)) + int(metrics.get("canceled", 0)) + int(metrics.get("stale", 0))
	var denominator: int = maxi(
			int(metrics.get("selected", 0)),
			passed + failed_total + warning_total
	)
	if (
			p_run_state == JsonlStreamParser.BridgeState.STRICT_FAILED
			or p_run_state == JsonlStreamParser.BridgeState.STALE
	):
		_progress_bar_warning_fill.size = Vector2(p_track_width, p_track_height)
	elif p_run_state == JsonlStreamParser.BridgeState.ERROR and failed_total == 0:
		_progress_bar_fail_fill.size = Vector2(p_track_width, p_track_height)
	elif denominator <= 0:
		if p_run_state == JsonlStreamParser.BridgeState.RUNNING:
			_progress_bar_pass_fill.size = Vector2(p_track_width * 0.18, p_track_height)
		elif p_run_state == JsonlStreamParser.BridgeState.PASSED:
			_progress_bar_pass_fill.size = Vector2(p_track_width, p_track_height)
		elif p_run_state == JsonlStreamParser.BridgeState.CANCELED:
			_progress_bar_warning_fill.size = Vector2(p_track_width, p_track_height)
	else:
		var pass_width: float = p_track_width * (float(passed) / float(denominator))
		var fail_width: float = p_track_width * (float(failed_total) / float(denominator))
		var warning_width: float = p_track_width * (float(warning_total) / float(denominator))
		if p_run_state == JsonlStreamParser.BridgeState.RUNNING and pass_width + fail_width < 6.0:
			pass_width = maxf(pass_width, p_track_width * 0.12)
		_progress_bar_pass_fill.position = Vector2(0.0, 0.0)
		_progress_bar_pass_fill.size = Vector2(pass_width, p_track_height)
		_progress_bar_fail_fill.position = Vector2(pass_width, 0.0)
		_progress_bar_fail_fill.size = Vector2(fail_width, p_track_height)
		_progress_bar_warning_fill.position = Vector2(pass_width + fail_width, 0.0)
		_progress_bar_warning_fill.size = Vector2(warning_width, p_track_height)


func _build_layout() -> void:
	_toolbar_panel = PanelContainer.new()
	_toolbar_panel.name = "CompactToolbar"
	_toolbar_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_toolbar_panel.clip_contents = true
	add_child(_toolbar_panel)

	_toolbar_row = HBoxContainer.new()
	_toolbar_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_toolbar_panel.add_child(_toolbar_row)

	_run_all_button = Button.new()
	_run_all_button.name = "RunAllButton"
	_run_all_button.text = "Run all"
	_run_all_button.disabled = true
	_run_all_button.focus_mode = Control.FOCUS_ALL
	_run_all_button.pressed.connect(_on_run_or_stop_pressed)
	_toolbar_row.add_child(_run_all_button)

	_run_file_button = Button.new()
	_run_file_button.name = "RunFileButton"
	_run_file_button.text = "Run file"
	_run_file_button.disabled = true
	_run_file_button.focus_mode = Control.FOCUS_ALL
	_run_file_button.pressed.connect(_on_run_file_pressed)
	_toolbar_row.add_child(_run_file_button)

	_rerun_failed_button = Button.new()
	_rerun_failed_button.name = "RerunFailedButton"
	_rerun_failed_button.text = "Rerun failed"
	_rerun_failed_button.disabled = true
	_rerun_failed_button.focus_mode = Control.FOCUS_ALL
	_rerun_failed_button.pressed.connect(_on_rerun_failed_pressed)
	_toolbar_row.add_child(_rerun_failed_button)

	_focus_badge_panel = PanelContainer.new()
	_focus_badge_panel.name = "FocusPolicyBadge"
	_focus_badge_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_focus_badge_panel.visible = false
	_toolbar_row.add_child(_focus_badge_panel)

	_focus_badge_label = Label.new()
	_focus_badge_label.name = "FocusPolicyBadgeLabel"
	_focus_badge_panel.add_child(_focus_badge_label)

	_scope_label = Label.new()
	_scope_label.name = "ScopeSummaryLabel"
	_scope_label.text = "No runs yet"
	_scope_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scope_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_scope_label.clip_text = true
	_scope_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_toolbar_row.add_child(_scope_label)

	_metrics_row = HBoxContainer.new()
	_metrics_row.name = "OutcomeMetricsRow"
	_metrics_row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_toolbar_row.add_child(_metrics_row)

	_duration_label = Label.new()
	_duration_label.name = "RunDurationLabel"
	_duration_label.visible = false
	_toolbar_row.add_child(_duration_label)

	_expand_button = Button.new()
	_expand_button.name = "ExpandDockButton"
	_expand_button.text = "Expand"
	_expand_button.focus_mode = Control.FOCUS_ALL
	_expand_button.tooltip_text = "Switch to the expanded gdtest workspace."
	_expand_button.pressed.connect(_on_expand_pressed)
	_toolbar_row.add_child(_expand_button)
	_build_progress_and_split()


func _update_responsive_toolbar() -> void:
	if _toolbar_row == null or _expand_button == null:
		return
	var available_width: float = size.x
	var compact_threshold: float = float(EditorThemeHelper.scaled_int(460.0, _ui_scale))
	var ultra_narrow: bool = available_width > 0.0 and available_width < compact_threshold
	_expand_button.text = "" if ultra_narrow else "Expand"
	_run_file_button.clip_text = ultra_narrow
	_run_file_button.text_overrun_behavior = (
			TextServer.OVERRUN_TRIM_ELLIPSIS if ultra_narrow
			else TextServer.OVERRUN_NO_TRIMMING
	)
	_rerun_failed_button.clip_text = ultra_narrow
	_rerun_failed_button.text_overrun_behavior = (
			TextServer.OVERRUN_TRIM_ELLIPSIS if ultra_narrow
			else TextServer.OVERRUN_NO_TRIMMING
	)
	if ultra_narrow:
		var max_secondary: float = maxf(64.0, available_width * 0.14)
		_run_file_button.custom_minimum_size.x = minf(
				max_secondary,
				_run_file_button.custom_minimum_size.x
		)
		_rerun_failed_button.custom_minimum_size.x = minf(
				max_secondary,
				_rerun_failed_button.custom_minimum_size.x
		)
		_run_file_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_rerun_failed_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	else:
		_run_file_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		_rerun_failed_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN


func _build_progress_and_split() -> void:
	_progress_bar_track = Control.new()
	_progress_bar_track.name = "StatusAccentBar"
	_progress_bar_track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_progress_bar_track.clip_contents = true
	add_child(_progress_bar_track)

	_progress_bar_background = ColorRect.new()
	_progress_bar_background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_progress_bar_track.add_child(_progress_bar_background)

	_progress_bar_pass_fill = ColorRect.new()
	_progress_bar_pass_fill.name = "ProgressPassFill"
	_progress_bar_track.add_child(_progress_bar_pass_fill)

	_progress_bar_fail_fill = ColorRect.new()
	_progress_bar_fail_fill.name = "ProgressFailFill"
	_progress_bar_track.add_child(_progress_bar_fail_fill)

	_progress_bar_warning_fill = ColorRect.new()
	_progress_bar_warning_fill.name = "ProgressWarningFill"
	_progress_bar_track.add_child(_progress_bar_warning_fill)

	_split_container = HSplitContainer.new()
	_split_container.name = "CompactSplit"
	_split_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_split_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_split_container.clip_contents = true
	_split_container.dragged.connect(_on_split_dragged)
	add_child(_split_container)

	_left_panel = PanelContainer.new()
	_left_panel.name = "CompactTestListPane"
	_left_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_left_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_left_panel.size_flags_stretch_ratio = 0.38
	_left_panel.clip_contents = true
	_split_container.add_child(_left_panel)

	_test_tree = CompactTestTree.new()
	_test_tree.case_selected.connect(_on_tree_case_selected)
	_test_tree.file_selected.connect(_on_tree_file_selected)
	_test_tree.case_activated.connect(_on_tree_case_activated)
	_test_tree.filter_text_changed.connect(_on_tree_filter_text_changed)
	_test_tree.failed_only_toggled.connect(_on_tree_failed_only_toggled)
	_left_panel.add_child(_test_tree)

	_right_panel = PanelContainer.new()
	_right_panel.name = "CompactDetailPane"
	_right_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_right_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_right_panel.size_flags_stretch_ratio = 0.62
	_right_panel.clip_contents = true
	_split_container.add_child(_right_panel)

	_right_scroll = ScrollContainer.new()
	_right_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_right_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_right_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_right_panel.add_child(_right_scroll)

	_right_column = VBoxContainer.new()
	_right_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_right_scroll.add_child(_right_column)

	_setup_guidance = SetupGuidancePanel.new()
	_setup_guidance.recheck_requested.connect(_on_recheck_requested)
	_right_column.add_child(_setup_guidance)

	_cli_diagnosis = CliDiagnosisBanner.new()
	_cli_diagnosis.retry_requested.connect(_on_retry_cli_requested)
	_right_column.add_child(_cli_diagnosis)

	_failure_inspector = FailureInspectorPanel.new()
	_failure_inspector.run_case_requested.connect(_on_run_case_requested)
	_failure_inspector.open_source_requested.connect(_on_open_source_requested)
	_failure_inspector.expand_requested.connect(_on_expand_pressed)
	_right_column.add_child(_failure_inspector)


func _on_run_or_stop_pressed() -> void:
	if _view_model != null and _view_model.is_running():
		stop_requested.emit()
	else:
		run_all_requested.emit()


func _on_run_file_pressed() -> void:
	if _view_model == null:
		return
	var target_file: String = _view_model.resolve_run_file_target()
	if target_file.is_empty():
		return
	run_file_requested.emit(target_file)


func _on_rerun_failed_pressed() -> void:
	if _view_model == null:
		return
	var failed_ids: PackedStringArray = _view_model.get_failed_case_ids()
	if failed_ids.is_empty():
		return
	rerun_failed_requested.emit(failed_ids)


func _on_run_case_requested(p_case_id: String) -> void:
	if not p_case_id.is_empty():
		run_case_requested.emit(p_case_id)


func _on_open_source_requested(p_location: Dictionary[String, Variant]) -> void:
	open_source_requested.emit(p_location)


func _on_tree_case_selected(p_case_id: String) -> void:
	if _view_model != null:
		_view_model.set_selected_case_id(p_case_id)


func _on_tree_file_selected(p_file_path: String) -> void:
	if _view_model != null:
		_view_model.set_selected_file_path(p_file_path)


func _on_tree_case_activated(p_case_id: String) -> void:
	if _view_model == null:
		return
	_view_model.set_selected_case_id(p_case_id)
	var case_entry: Dictionary[String, Variant] = _view_model.get_result_store().get_case(p_case_id)
	if case_entry.is_empty():
		return
	var failures: Array[Variant] = Framing.array_field(case_entry, "failures")
	var target_file: String = str(case_entry.get("file", ""))
	var target_line: int = int(case_entry.get("line", 0))
	var target_column: int = int(case_entry.get("column", 0))
	if not failures.is_empty() and typeof(failures[0]) == TYPE_DICTIONARY:
		var failure_location: Dictionary[String, Variant] = Framing.to_string_dict(
				Framing.to_string_dict(failures[0]).get("location")
		)
		if not str(failure_location.get("file", "")).is_empty():
			target_file = str(failure_location["file"])
			target_line = int(failure_location.get("line", 0))
			target_column = int(failure_location.get("column", 0))
	if not target_file.is_empty():
		open_source_requested.emit(
				{ "file": target_file, "line": target_line, "column": target_column }
		)


func _on_tree_filter_text_changed(p_query: String) -> void:
	if _view_model != null:
		_view_model.set_filter_text(p_query)


func _on_tree_failed_only_toggled(p_enabled: bool) -> void:
	if _view_model != null:
		_view_model.set_failed_only(p_enabled)


func _on_expand_pressed() -> void:
	expand_requested.emit()


func _on_recheck_requested() -> void:
	recheck_runtime_requested.emit()


func _on_retry_cli_requested() -> void:
	retry_cli_requested.emit()


func _on_split_dragged(p_offset: int) -> void:
	split_offset_changed.emit(p_offset)


static func _clear_children(p_container: Node) -> void:
	for child: Node in p_container.get_children():
		p_container.remove_child(child)
		child.queue_free()
