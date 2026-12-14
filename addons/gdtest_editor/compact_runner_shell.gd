## Compact bottom-dock test runner shell keeping the Script Editor visible above.
@tool
extends VBoxContainer

## Emitted when the user requests running all tests from the compact toolbar.
signal run_all_requested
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
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Actionable setup guidance panel script.
const SetupGuidancePanel = preload("res://addons/gdtest_editor/setup_guidance_panel.gd")

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _view_model: EditorViewModel

var _toolbar_panel: PanelContainer
var _toolbar_row: HBoxContainer
var _run_all_button: Button
var _status_badge_panel: PanelContainer
var _status_badge_label: Label
var _scope_summary_label: Label
var _expand_button: Button

var _progress_bar_track: Control
var _progress_bar_background: ColorRect
var _progress_bar_fill: ColorRect
var _split_container: HSplitContainer

var _left_panel: PanelContainer
var _left_column: VBoxContainer
var _filter_input: LineEdit
var _list_empty_box: VBoxContainer
var _list_empty_title: Label
var _list_empty_subtitle: Label

var _right_panel: PanelContainer
var _right_scroll: ScrollContainer
var _right_column: VBoxContainer
var _setup_guidance: SetupGuidancePanel
var _cli_diagnosis: CliDiagnosisBanner
var _status_card_panel: PanelContainer
var _status_card_box: VBoxContainer
var _status_header_row: HBoxContainer
var _status_card_icon: TextureRect
var _status_card_kicker: Label
var _status_heading_label: Label
var _status_description_label: Label
var _status_detail_label: Label
var _open_workspace_button: Button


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
		_update_progress_bar_geometry()


## Synchronizes compact shell controls with the latest view model state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var runtime_healthy: bool = _view_model.is_runtime_healthy()
	var cli_diagnosis_visible: bool = _view_model.should_show_cli_diagnosis()
	var can_run: bool = _view_model.can_execute_tests()
	var is_running: bool = _view_model.is_running()

	if is_running:
		_run_all_button.text = "Stopping..." if _view_model.cancel_pending else "Stop"
		_run_all_button.disabled = _view_model.cancel_pending
		_run_all_button.tooltip_text = (
				"Waiting for the active gdtest request to stop cleanly." if _view_model.cancel_pending
				else "Gracefully stop only this editor test run."
		)
	else:
		_run_all_button.text = "Run all"
		_run_all_button.disabled = not can_run
		_run_all_button.tooltip_text = (
				"Run all tests in this project asynchronously via gdtest." if can_run
				else _view_model.execution_disabled_reason()
		)

	_filter_input.editable = false
	_filter_input.tooltip_text = (
			"Test discovery filter becomes active once tests are loaded "
			+ "from the CLI runner."
	)

	_setup_guidance.bind_view_model(_view_model)
	_cli_diagnosis.bind_view_model(_view_model)
	_status_card_panel.visible = runtime_healthy and not cli_diagnosis_visible

	if not runtime_healthy:
		_status_badge_label.text = "Setup required"
		_scope_summary_label.text = _view_model.runtime_summary
		_list_empty_title.text = "Runtime setup required"
		_list_empty_subtitle.text = (
				"Resolve the runtime issue in the details pane to enable discovery "
				+ "and execution."
		)
	elif cli_diagnosis_visible:
		_status_badge_label.text = "CLI error"
		_scope_summary_label.text = _view_model.cli_summary
		_list_empty_title.text = "CLI setup required"
		_list_empty_subtitle.text = "Resolve the gdtest CLI issue in the details pane and click Retry."
	else:
		_status_badge_label.text = JsonlStreamParser.state_label(_view_model.run_state)
		_scope_summary_label.text = _view_model.format_run_summary()
		_update_ready_and_live_copy()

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
	var is_running: bool = _view_model != null and _view_model.is_running()
	var semantic_color: Color = _resolve_semantic_color()
	var body_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84)
	var heading_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.15)

	_toolbar_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(header_surface, border, _ui_scale, 12.0, 6.0, 1.0)
	)
	_toolbar_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
	_run_all_button.icon = EditorThemeHelper.editor_icon(self, &"Stop" if is_running else &"Play")
	_run_all_button.custom_minimum_size = Vector2(0.0, button_height)
	_run_all_button.add_theme_font_size_override(&"font_size", body_size)
	if is_running:
		_run_all_button.add_theme_color_override(
				&"icon_normal_color",
				EditorThemeHelper.error_color(self)
		)
	else:
		_run_all_button.remove_theme_color_override(&"icon_normal_color")

	_expand_button.icon = EditorThemeHelper.editor_icon(self, &"ExpandBottomDock")
	_expand_button.custom_minimum_size = Vector2(0.0, button_height)
	_expand_button.add_theme_font_size_override(&"font_size", body_size)

	var badge_background: Color = surface.lerp(semantic_color, 0.14)
	var badge_border: Color = surface.lerp(semantic_color, 0.48)
	_status_badge_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(badge_background, badge_border, _ui_scale)
	)
	_status_badge_label.add_theme_color_override(&"font_color", semantic_color)
	_status_badge_label.add_theme_font_size_override(&"font_size", caption_size)

	var show_muted_summary: bool = (
			_view_model != null
			and _view_model.is_runtime_healthy()
			and not _view_model.should_show_cli_diagnosis()
			and _view_model.run_state == JsonlStreamParser.BridgeState.IDLE
	)
	_scope_summary_label.add_theme_color_override(
			&"font_color",
			muted_text if show_muted_summary else primary_text
	)
	_scope_summary_label.add_theme_font_size_override(&"font_size", compact_size)

	var bar_height: float = float(EditorThemeHelper.scaled_int(3.0, _ui_scale))
	_progress_bar_track.custom_minimum_size = Vector2(0.0, bar_height)
	_progress_bar_background.color = border
	_progress_bar_fill.color = semantic_color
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
			10.0,
			10.0
	)
	left_style.border_width_right = EditorThemeHelper.scaled_int(1.0, _ui_scale)
	_left_panel.add_theme_stylebox_override(&"panel", left_style)
	_left_panel.custom_minimum_size = Vector2(
			minf(float(EditorThemeHelper.scaled_int(140.0, _ui_scale)), 180.0),
			0.0
	)
	_left_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	_filter_input.right_icon = EditorThemeHelper.editor_icon(self, &"Search")
	_filter_input.custom_minimum_size = Vector2(0.0, button_height)
	_filter_input.add_theme_font_size_override(&"font_size", compact_size)

	_list_empty_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(4.0, _ui_scale)
	)
	_list_empty_title.add_theme_color_override(&"font_color", primary_text)
	_list_empty_title.add_theme_font_size_override(&"font_size", body_size)
	_list_empty_subtitle.add_theme_color_override(&"font_color", muted_text)
	_list_empty_subtitle.add_theme_font_size_override(&"font_size", compact_size)

	_right_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(surface, border, _ui_scale, 18.0, 14.0)
	)
	_right_panel.custom_minimum_size = Vector2(
			minf(float(EditorThemeHelper.scaled_int(180.0, _ui_scale)), 220.0),
			0.0
	)
	_right_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)

	_status_card_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border,
					_ui_scale,
					16.0,
					14.0,
					0.0,
					1.0,
					5.0
			)
	)
	_status_card_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_status_header_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	var status_icon: Texture2D = EditorThemeHelper.editor_icon(self, _resolve_status_icon_name())
	_status_card_icon.texture = status_icon
	_status_card_icon.visible = status_icon != null
	var icon_dimension: float = float(EditorThemeHelper.scaled_int(15.0, _ui_scale))
	_status_card_icon.custom_minimum_size = Vector2(icon_dimension, icon_dimension)
	_status_card_kicker.add_theme_color_override(&"font_color", semantic_color)
	_status_card_kicker.add_theme_font_size_override(&"font_size", compact_size)
	_status_heading_label.add_theme_color_override(&"font_color", primary_text)
	_status_heading_label.add_theme_font_size_override(&"font_size", heading_size)
	_status_description_label.add_theme_color_override(&"font_color", muted_text)
	_status_description_label.add_theme_font_size_override(&"font_size", body_size)
	_status_detail_label.add_theme_color_override(&"font_color", muted_text)
	_status_detail_label.add_theme_font_size_override(&"font_size", caption_size)
	_open_workspace_button.icon = EditorThemeHelper.editor_icon(self, &"ExpandBottomDock")
	_open_workspace_button.custom_minimum_size = Vector2(0.0, button_height)
	_open_workspace_button.add_theme_font_size_override(&"font_size", body_size)

	_setup_guidance.apply_theme(_ui_scale)
	_cli_diagnosis.apply_theme(_ui_scale)
	_applying_theme = false


## Returns whether the setup guidance banner is currently visible.
func is_setup_guidance_visible() -> bool:
	return _setup_guidance.visible


## Returns whether the CLI error diagnosis banner is currently visible.
func is_cli_diagnosis_visible() -> bool:
	return _cli_diagnosis.visible


## Returns whether all test execution triggers in the compact shell are disabled.
func are_execution_actions_disabled() -> bool:
	return _run_all_button.disabled


## Returns the expand toggle button for keyboard and harness testing.
func get_expand_button() -> Button:
	return _expand_button


## Returns the primary run/stop button for harness inspection.
func get_run_all_button() -> Button:
	return _run_all_button


## Returns the CLI error diagnosis banner for harness inspection.
func get_cli_diagnosis_banner() -> CliDiagnosisBanner:
	return _cli_diagnosis


## Returns the horizontal split container separating list and detail panes.
func get_split_container() -> HSplitContainer:
	return _split_container


func _update_ready_and_live_copy() -> void:
	var current_state: int = _view_model.run_state
	_status_card_kicker.text = JsonlStreamParser.state_label(current_state)
	match current_state:
		JsonlStreamParser.BridgeState.IDLE:
			_list_empty_title.text = "No tests loaded yet"
			_list_empty_subtitle.text = (
					"No tests are run automatically on activation. Press Run all to "
					+ "stream live results from gdtest."
			)
			_status_heading_label.text = "Tests dock ready"
			_status_description_label.text = (
					"The compact runner stays docked beside Output so your Script Editor "
					+ "remains visible above. Press Run all to execute tests asynchronously."
			)
			var cli_metadata: String = (
					(
							"gdtest CLI %s ready"
							% _view_model.cli_version
					) if not _view_model.cli_version.is_empty()
					else "gdtest %s" % _view_model.runtime_product_version
			)
			_status_detail_label.text = cli_metadata
			_status_detail_label.visible = true
		JsonlStreamParser.BridgeState.RUNNING:
			_list_empty_title.text = "Live run in progress"
			_list_empty_subtitle.text = "%d started  ·  %d finished  ·  %d passed  ·  %d failed" % [
				_view_model.cases_started,
				_view_model.cases_finished,
				_view_model.passed_count,
				_view_model.failed_count,
			]
			var active_case: String = (
					_view_model.current_case_name if not _view_model.current_case_name.is_empty()
					else "Preparing test workers..."
			)
			_status_heading_label.text = active_case
			_status_description_label.text = (
					_view_model.current_case_id if not _view_model.current_case_id.is_empty()
					else "Streaming JSONL progress from gdtest without blocking the editor."
			)
			_status_detail_label.text = "Request: %s  ·  %s" % [
				_view_model.active_request_id,
				_view_model.format_run_summary(),
			]
			_status_detail_label.visible = true
		_:
			_list_empty_title.text = JsonlStreamParser.state_label(current_state)
			_list_empty_subtitle.text = _view_model.format_run_summary()
			_status_heading_label.text = _view_model.format_run_summary()
			var message: String = _view_model.last_status_message
			if message.is_empty():
				message = "Executed %d case(s): %d passed, %d failed, %d skipped, %d errored." % [
					_view_model.cases_finished,
					_view_model.passed_count,
					_view_model.failed_count,
					_view_model.skipped_count,
					_view_model.errored_count,
				]
			_status_description_label.text = message
			var detail_text: String = _format_diagnostic_excerpt()
			_status_detail_label.text = detail_text
			_status_detail_label.visible = not detail_text.is_empty()


func _format_diagnostic_excerpt() -> String:
	var parts: PackedStringArray = PackedStringArray()
	if not _view_model.active_request_id.is_empty():
		parts.append("Request: %s" % _view_model.active_request_id)
	var diagnostics: Array[Dictionary] = _view_model.last_diagnostics
	if not diagnostics.is_empty():
		var first_diagnostic: Dictionary[String, Variant] = diagnostics[0]
		parts.append(
				"[%s] %s" % [
					str(first_diagnostic.get("code", "diagnostic")),
					str(first_diagnostic.get("message", "")),
				]
		)
	var stderr_excerpt: String = _view_model.last_stderr_tail.strip_edges()
	if not stderr_excerpt.is_empty():
		parts.append(stderr_excerpt.left(240))
	return "  ·  ".join(parts)


func _resolve_semantic_color() -> Color:
	var resolved: Color = EditorThemeHelper.muted_text_color(self)
	if _view_model == null:
		return resolved
	if not _view_model.is_runtime_healthy():
		return EditorThemeHelper.warning_color(self)
	if _view_model.should_show_cli_diagnosis():
		var code: String = _view_model.cli_status_code
		var is_missing: bool = code == "missing_executable" or code == "override_missing"
		return EditorThemeHelper.warning_color(
				self
		) if is_missing else EditorThemeHelper.error_color(self)
	match _view_model.run_state:
		JsonlStreamParser.BridgeState.RUNNING, JsonlStreamParser.BridgeState.EMPTY:
			resolved = EditorThemeHelper.accent_color(self)
		JsonlStreamParser.BridgeState.PASSED:
			resolved = EditorThemeHelper.success_color(self)
		JsonlStreamParser.BridgeState.FAILED, \
		JsonlStreamParser.BridgeState.ERROR, \
		JsonlStreamParser.BridgeState.INCOMPLETE:
			resolved = EditorThemeHelper.error_color(self)
		JsonlStreamParser.BridgeState.STRICT_FAILED, \
		JsonlStreamParser.BridgeState.STALE, \
		JsonlStreamParser.BridgeState.CANCELED:
			resolved = EditorThemeHelper.warning_color(self)
	return resolved


func _resolve_status_icon_name() -> StringName:
	if _view_model == null:
		return &"StatusSuccess"
	match _view_model.run_state:
		JsonlStreamParser.BridgeState.RUNNING:
			return &"Play"
		JsonlStreamParser.BridgeState.PASSED, JsonlStreamParser.BridgeState.IDLE:
			return &"StatusSuccess"
		JsonlStreamParser.BridgeState.FAILED, \
		JsonlStreamParser.BridgeState.ERROR, \
		JsonlStreamParser.BridgeState.INCOMPLETE:
			return &"StatusError"
		JsonlStreamParser.BridgeState.STRICT_FAILED, \
		JsonlStreamParser.BridgeState.STALE, \
		JsonlStreamParser.BridgeState.CANCELED:
			return &"StatusWarning"
	return &"StatusSuccess"


func _update_progress_bar_geometry() -> void:
	if _progress_bar_track == null or _progress_bar_fill == null:
		return
	var track_width: float = _progress_bar_track.size.x
	var track_height: float = _progress_bar_track.size.y
	if track_width <= 0.0:
		return
	if _view_model == null:
		_progress_bar_fill.size = Vector2(0.0, track_height)
		return
	if not _view_model.is_runtime_healthy() or _view_model.should_show_cli_diagnosis():
		_progress_bar_fill.size = Vector2(track_width, track_height)
		return
	if _view_model.run_state == JsonlStreamParser.BridgeState.IDLE:
		_progress_bar_fill.size = Vector2(0.0, track_height)
		return
	if _view_model.run_state == JsonlStreamParser.BridgeState.RUNNING:
		var fraction: float = 0.22
		if _view_model.selected_count > 0:
			fraction = clampf(
					float(_view_model.cases_finished) / float(_view_model.selected_count),
					0.12,
					0.96
			)
		elif _view_model.cases_started > 0:
			fraction = clampf(0.20 + float(_view_model.cases_finished) * 0.12, 0.20, 0.88)
		_progress_bar_fill.size = Vector2(track_width * fraction, track_height)
		return
	_progress_bar_fill.size = Vector2(track_width, track_height)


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

	_status_badge_panel = PanelContainer.new()
	_status_badge_panel.name = "StatusBadge"
	_status_badge_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_toolbar_row.add_child(_status_badge_panel)

	_status_badge_label = Label.new()
	_status_badge_label.name = "StatusBadgeLabel"
	_status_badge_label.text = "Idle"
	_status_badge_panel.add_child(_status_badge_label)

	_scope_summary_label = Label.new()
	_scope_summary_label.name = "ScopeSummaryLabel"
	_scope_summary_label.text = "No runs yet"
	_scope_summary_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scope_summary_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_scope_summary_label.clip_text = true
	_scope_summary_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_toolbar_row.add_child(_scope_summary_label)

	_expand_button = Button.new()
	_expand_button.name = "ExpandDockButton"
	_expand_button.text = "Expand"
	_expand_button.focus_mode = Control.FOCUS_ALL
	_expand_button.tooltip_text = "Switch to the expanded gdtest workspace."
	_expand_button.pressed.connect(_on_expand_pressed)
	_toolbar_row.add_child(_expand_button)

	_progress_bar_track = Control.new()
	_progress_bar_track.name = "StatusAccentBar"
	_progress_bar_track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_progress_bar_track.clip_contents = true
	add_child(_progress_bar_track)

	_progress_bar_background = ColorRect.new()
	_progress_bar_background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_progress_bar_track.add_child(_progress_bar_background)

	_progress_bar_fill = ColorRect.new()
	_progress_bar_fill.name = "ProgressFill"
	_progress_bar_fill.position = Vector2.ZERO
	_progress_bar_track.add_child(_progress_bar_fill)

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

	_left_column = VBoxContainer.new()
	_left_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_left_column.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_left_panel.add_child(_left_column)

	_filter_input = LineEdit.new()
	_filter_input.name = "CompactFilterInput"
	_filter_input.placeholder_text = "Filter tests..."
	_filter_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_filter_input.editable = false
	_left_column.add_child(_filter_input)

	_list_empty_box = VBoxContainer.new()
	_list_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_empty_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_left_column.add_child(_list_empty_box)

	_list_empty_title = Label.new()
	_list_empty_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_list_empty_box.add_child(_list_empty_title)

	_list_empty_subtitle = Label.new()
	_list_empty_subtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_list_empty_box.add_child(_list_empty_subtitle)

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

	_status_card_panel = PanelContainer.new()
	_status_card_panel.name = "CompactReadyPanel"
	_status_card_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_right_column.add_child(_status_card_panel)

	_status_card_box = VBoxContainer.new()
	_status_card_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_card_panel.add_child(_status_card_box)

	_status_header_row = HBoxContainer.new()
	_status_card_box.add_child(_status_header_row)

	_status_card_icon = TextureRect.new()
	_status_card_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_status_card_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_status_header_row.add_child(_status_card_icon)

	_status_card_kicker = Label.new()
	_status_card_kicker.text = "Idle"
	_status_header_row.add_child(_status_card_kicker)

	_status_heading_label = Label.new()
	_status_heading_label.text = "Tests dock ready"
	_status_heading_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_card_box.add_child(_status_heading_label)

	_status_description_label = Label.new()
	_status_description_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_card_box.add_child(_status_description_label)

	_status_detail_label = Label.new()
	_status_detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_card_box.add_child(_status_detail_label)

	var action_row: HBoxContainer = HBoxContainer.new()
	_status_card_box.add_child(action_row)

	_open_workspace_button = Button.new()
	_open_workspace_button.name = "OpenWorkspaceButton"
	_open_workspace_button.text = "Open expanded workspace"
	_open_workspace_button.focus_mode = Control.FOCUS_ALL
	_open_workspace_button.pressed.connect(_on_expand_pressed)
	action_row.add_child(_open_workspace_button)


func _on_run_or_stop_pressed() -> void:
	if _view_model != null and _view_model.is_running():
		stop_requested.emit()
	else:
		run_all_requested.emit()


func _on_expand_pressed() -> void:
	expand_requested.emit()


func _on_recheck_requested() -> void:
	recheck_runtime_requested.emit()


func _on_retry_cli_requested() -> void:
	retry_cli_requested.emit()


func _on_split_dragged(p_offset: int) -> void:
	split_offset_changed.emit(p_offset)
