## Expanded testing workspace shell with navigation tabs, left rail, and flexible details pane.
@tool
extends VBoxContainer

## Emitted when the user requests returning from expanded mode to the compact bottom dock.
signal restore_dock_requested
## Emitted when the user selects one of the top navigation workspace views.
signal view_selected(view: int)
## Emitted when the user requests re-checking the gdtest runtime installation.
signal recheck_runtime_requested
## Emitted when the user drags the expanded rail/content divider.
signal split_offset_changed(offset: int)

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Actionable setup guidance panel script.
const SetupGuidancePanel = preload("res://addons/gdtest_editor/setup_guidance_panel.gd")

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _view_model: EditorViewModel

var _navigation_panel: PanelContainer
var _navigation_row: HBoxContainer
var _navigation_button_group: ButtonGroup
var _navigation_buttons: Array[Button] = []
var _project_label: Label
var _restore_button: Button

var _subtoolbar_panel: PanelContainer
var _subtoolbar_row: HBoxContainer
var _view_title_label: Label
var _view_subtitle_label: Label
var _primary_action_button: Button

var _split_container: HSplitContainer
var _rail_panel: PanelContainer
var _rail_scroll: ScrollContainer
var _rail_column: VBoxContainer
var _rail_section_label: Label
var _rail_body_label: Label
var _rail_secondary_separator: HSeparator
var _rail_secondary_label: Label
var _rail_secondary_body: Label

var _content_panel: PanelContainer
var _content_scroll: ScrollContainer
var _content_column: VBoxContainer
var _setup_guidance: SetupGuidancePanel
var _empty_card_panel: PanelContainer
var _empty_card_box: VBoxContainer
var _empty_kicker_label: Label
var _empty_heading_label: Label
var _empty_description_label: Label


func _init() -> void:
	name = "ExpandedWorkspaceShell"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	clip_contents = true
	add_theme_constant_override(&"separation", 0)
	_build_layout()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _applying_theme:
		apply_theme(_ui_scale)


## Synchronizes expanded workspace controls with the latest view model state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var active_view: int = _view_model.active_view
	if active_view >= 0 and active_view < _navigation_buttons.size():
		_navigation_buttons[active_view].set_pressed_no_signal(true)
	for index: int in range(_navigation_buttons.size()):
		if index != active_view:
			_navigation_buttons[index].set_pressed_no_signal(false)

	_project_label.text = "res://  %s" % _view_model.project_display_name
	_setup_guidance.bind_view_model(_view_model)
	_apply_view_copy(active_view)

	var can_run: bool = _view_model.can_execute_tests()
	_primary_action_button.disabled = not can_run
	_primary_action_button.tooltip_text = _view_model.execution_disabled_reason()

	if _split_container.split_offset != _view_model.expanded_split_offset:
		_split_container.split_offset = _view_model.expanded_split_offset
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
	var active_view: int = (
			_view_model.active_view if _view_model != null
			else EditorViewModel.WorkspaceView.EXPLORER
	)

	var nav_padding: float = minf(10.0 * _ui_scale, 12.0) / _ui_scale
	_navigation_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					header_surface,
					border,
					_ui_scale,
					nav_padding,
					0.0,
					1.0
			)
	)
	_navigation_row.add_theme_constant_override(
			&"separation",
			mini(EditorThemeHelper.scaled_int(4.0, _ui_scale), 4)
	)
	var tab_height: float = float(EditorThemeHelper.scaled_int(34.0, _ui_scale))
	var nav_font_size: int = mini(EditorThemeHelper.scaled_int(13.0, _ui_scale), 16)
	for index: int in range(_navigation_buttons.size()):
		var tab_button: Button = _navigation_buttons[index]
		var is_active: bool = index == active_view
		var normal_style: StyleBoxFlat = EditorThemeHelper.make_nav_tab_style(
				self,
				is_active,
				false,
				_ui_scale
		)
		var hover_style: StyleBoxFlat = EditorThemeHelper.make_nav_tab_style(
				self,
				is_active,
				true,
				_ui_scale
		)
		tab_button.add_theme_stylebox_override(&"normal", normal_style)
		tab_button.add_theme_stylebox_override(&"pressed", normal_style)
		tab_button.add_theme_stylebox_override(&"hover", hover_style)
		tab_button.add_theme_stylebox_override(&"hover_pressed", hover_style)
		var tab_text_color: Color = accent if is_active else primary_text
		tab_button.add_theme_color_override(&"font_color", tab_text_color)
		tab_button.add_theme_color_override(&"font_pressed_color", accent)
		tab_button.add_theme_color_override(&"font_hover_color", primary_text)
		tab_button.add_theme_font_size_override(&"font_size", nav_font_size)
		tab_button.custom_minimum_size = Vector2(0.0, tab_height)

	_project_label.add_theme_color_override(&"font_color", muted_text)
	_project_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
	_restore_button.icon = EditorThemeHelper.editor_icon(self, &"MoveDown")
	_restore_button.custom_minimum_size = Vector2(0.0, button_height)
	_restore_button.add_theme_font_size_override(
			&"font_size",
			mini(EditorThemeHelper.scaled_int(12.0, _ui_scale), 15)
	)

	_split_container.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(1.0, _ui_scale)
	)
	_split_container.add_theme_stylebox_override(
			&"split_bar_background",
			EditorThemeHelper.make_panel_style(border, border, _ui_scale, 0.0, 0.0)
	)

	_subtoolbar_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(surface, border, _ui_scale, 14.0, 8.0, 1.0)
	)
	_subtoolbar_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	_view_title_label.add_theme_color_override(&"font_color", primary_text)
	_view_title_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(14.0, _ui_scale)
	)
	_view_subtitle_label.add_theme_color_override(&"font_color", muted_text)
	_view_subtitle_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)
	_primary_action_button.icon = EditorThemeHelper.editor_icon(self, &"Play")
	_primary_action_button.custom_minimum_size = Vector2(0.0, button_height)

	var rail_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			rail_surface,
			border,
			_ui_scale,
			14.0,
			14.0
	)
	rail_style.border_width_right = EditorThemeHelper.scaled_int(1.0, _ui_scale)
	_rail_panel.add_theme_stylebox_override(&"panel", rail_style)
	_rail_panel.custom_minimum_size = Vector2(
			minf(float(EditorThemeHelper.scaled_int(150.0, _ui_scale)), 180.0),
			0.0
	)
	_rail_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	var caption_font_size: int = EditorThemeHelper.scaled_int(11.0, _ui_scale)
	var body_font_size: int = EditorThemeHelper.scaled_int(12.0, _ui_scale)
	_rail_section_label.add_theme_color_override(&"font_color", muted_text)
	_rail_section_label.add_theme_font_size_override(&"font_size", caption_font_size)
	_rail_body_label.add_theme_color_override(&"font_color", primary_text)
	_rail_body_label.add_theme_font_size_override(&"font_size", body_font_size)
	_rail_secondary_label.add_theme_color_override(&"font_color", muted_text)
	_rail_secondary_label.add_theme_font_size_override(&"font_size", caption_font_size)
	_rail_secondary_body.add_theme_color_override(&"font_color", muted_text)
	_rail_secondary_body.add_theme_font_size_override(&"font_size", body_font_size)

	_content_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(surface, border, _ui_scale, 22.0, 18.0)
	)
	_content_panel.custom_minimum_size = Vector2(
			minf(float(EditorThemeHelper.scaled_int(200.0, _ui_scale)), 240.0),
			0.0
	)
	_content_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(14.0, _ui_scale)
	)

	_empty_card_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border,
					_ui_scale,
					18.0,
					16.0,
					0.0,
					1.0,
					5.0
			)
	)
	_empty_card_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_empty_kicker_label.add_theme_color_override(&"font_color", accent)
	_empty_kicker_label.add_theme_font_size_override(&"font_size", caption_font_size)
	_empty_heading_label.add_theme_color_override(&"font_color", primary_text)
	_empty_heading_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(18.0, _ui_scale)
	)
	_empty_description_label.add_theme_color_override(&"font_color", muted_text)
	_empty_description_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(13.0, _ui_scale)
	)

	_setup_guidance.apply_theme(_ui_scale)
	_applying_theme = false


## Returns whether the setup guidance banner is currently visible.
func is_setup_guidance_visible() -> bool:
	return _setup_guidance.visible


## Returns whether all execution triggers in the expanded shell are disabled.
func are_execution_actions_disabled() -> bool:
	return _primary_action_button.disabled


## Returns the Restore dock button for accessibility and harness testing.
func get_restore_button() -> Button:
	return _restore_button


## Returns a copy of the four top navigation tab buttons in tab order.
func get_navigation_buttons() -> Array[Button]:
	return _navigation_buttons.duplicate()


## Returns the horizontal split container separating the left scope rail and details pane.
func get_split_container() -> HSplitContainer:
	return _split_container


func _build_layout() -> void:
	_navigation_panel = PanelContainer.new()
	_navigation_panel.name = "WorkspaceNavigationBar"
	_navigation_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_navigation_panel.clip_contents = true
	add_child(_navigation_panel)

	_navigation_row = HBoxContainer.new()
	_navigation_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_navigation_panel.add_child(_navigation_row)

	_navigation_button_group = ButtonGroup.new()
	_navigation_button_group.allow_unpress = false

	var views: Array[int] = [
		EditorViewModel.WorkspaceView.EXPLORER,
		EditorViewModel.WorkspaceView.SUMMARY,
		EditorViewModel.WorkspaceView.BENCHMARKS,
		EditorViewModel.WorkspaceView.SETTINGS,
	]
	for view_value: int in views:
		var tab_button: Button = Button.new()
		var title: String = EditorViewModel.view_title(view_value)
		tab_button.name = "%sTabButton" % title
		tab_button.text = title
		tab_button.toggle_mode = true
		tab_button.button_group = _navigation_button_group
		tab_button.flat = false
		tab_button.focus_mode = Control.FOCUS_ALL
		tab_button.pressed.connect(_on_navigation_tab_pressed.bind(view_value))
		_navigation_row.add_child(tab_button)
		_navigation_buttons.append(tab_button)

	_project_label = Label.new()
	_project_label.name = "ProjectDisplayNameLabel"
	_project_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_project_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_project_label.clip_text = true
	_project_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_navigation_row.add_child(_project_label)

	var project_gap: Control = Control.new()
	project_gap.custom_minimum_size = Vector2(4.0, 0.0)
	_navigation_row.add_child(project_gap)

	_restore_button = Button.new()
	_restore_button.name = "RestoreDockButton"
	_restore_button.text = "Restore dock"
	_restore_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_restore_button.focus_mode = Control.FOCUS_ALL
	_restore_button.tooltip_text = "Return to the compact bottom Tests dock."
	_restore_button.pressed.connect(_on_restore_pressed)
	_navigation_row.add_child(_restore_button)

	_subtoolbar_panel = PanelContainer.new()
	_subtoolbar_panel.name = "WorkspaceSubToolbar"
	_subtoolbar_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_subtoolbar_panel.clip_contents = true
	add_child(_subtoolbar_panel)

	_subtoolbar_row = HBoxContainer.new()
	_subtoolbar_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_subtoolbar_panel.add_child(_subtoolbar_row)

	_view_title_label = Label.new()
	_view_title_label.name = "ActiveViewTitleLabel"
	_subtoolbar_row.add_child(_view_title_label)

	_view_subtitle_label = Label.new()
	_view_subtitle_label.name = "ActiveViewSubtitleLabel"
	_view_subtitle_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_view_subtitle_label.clip_text = true
	_view_subtitle_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_subtoolbar_row.add_child(_view_subtitle_label)

	_primary_action_button = Button.new()
	_primary_action_button.name = "WorkspaceRunButton"
	_primary_action_button.text = "Run tests"
	_primary_action_button.disabled = true
	_primary_action_button.focus_mode = Control.FOCUS_ALL
	_subtoolbar_row.add_child(_primary_action_button)

	_split_container = HSplitContainer.new()
	_split_container.name = "ExpandedSplit"
	_split_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_split_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_split_container.clip_contents = true
	_split_container.dragged.connect(_on_split_dragged)
	add_child(_split_container)

	_rail_panel = PanelContainer.new()
	_rail_panel.name = "WorkspaceScopeRail"
	_rail_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rail_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rail_panel.size_flags_stretch_ratio = 0.24
	_rail_panel.clip_contents = true
	_split_container.add_child(_rail_panel)

	_rail_scroll = ScrollContainer.new()
	_rail_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rail_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rail_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_rail_panel.add_child(_rail_scroll)

	_rail_column = VBoxContainer.new()
	_rail_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rail_scroll.add_child(_rail_column)

	_rail_section_label = Label.new()
	_rail_section_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rail_column.add_child(_rail_section_label)

	_rail_body_label = Label.new()
	_rail_body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rail_column.add_child(_rail_body_label)

	_rail_secondary_separator = HSeparator.new()
	_rail_column.add_child(_rail_secondary_separator)

	_rail_secondary_label = Label.new()
	_rail_secondary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rail_column.add_child(_rail_secondary_label)

	_rail_secondary_body = Label.new()
	_rail_secondary_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rail_column.add_child(_rail_secondary_body)

	_content_panel = PanelContainer.new()
	_content_panel.name = "WorkspaceDetailsPane"
	_content_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_content_panel.size_flags_stretch_ratio = 0.76
	_content_panel.clip_contents = true
	_split_container.add_child(_content_panel)

	_content_scroll = ScrollContainer.new()
	_content_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_content_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_content_panel.add_child(_content_scroll)

	_content_column = VBoxContainer.new()
	_content_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_scroll.add_child(_content_column)

	_setup_guidance = SetupGuidancePanel.new()
	_setup_guidance.recheck_requested.connect(_on_recheck_requested)
	_content_column.add_child(_setup_guidance)

	_empty_card_panel = PanelContainer.new()
	_empty_card_panel.name = "WorkspaceEmptyStatePanel"
	_empty_card_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_column.add_child(_empty_card_panel)

	_empty_card_box = VBoxContainer.new()
	_empty_card_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_card_panel.add_child(_empty_card_box)

	_empty_kicker_label = Label.new()
	_empty_kicker_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_card_box.add_child(_empty_kicker_label)

	_empty_heading_label = Label.new()
	_empty_heading_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_card_box.add_child(_empty_heading_label)

	_empty_description_label = Label.new()
	_empty_description_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_card_box.add_child(_empty_description_label)


func _apply_view_copy(p_active_view: int) -> void:
	match p_active_view:
		EditorViewModel.WorkspaceView.SUMMARY:
			_view_title_label.text = "Run summary"
			_view_subtitle_label.text = "Session history"
			_primary_action_button.text = "Rerun selection"
			_rail_section_label.text = "RECENT RUNS"
			_rail_body_label.text = "No runs recorded in this editor session."
			_rail_secondary_separator.visible = false
			_rail_secondary_label.visible = false
			_rail_secondary_body.visible = false
			_empty_kicker_label.text = "SUMMARY"
			_empty_heading_label.text = "No run history yet"
			_empty_description_label.text = (
					"Outcome totals, slowest cases, and phase timings appear here once test runs "
					+ "complete."
			)
		EditorViewModel.WorkspaceView.BENCHMARKS:
			_view_title_label.text = "Benchmarks"
			_view_subtitle_label.text = "Sample distributions and baseline comparisons"
			_primary_action_button.text = "Run benchmark"
			_rail_section_label.text = "BENCHMARKS"
			_rail_body_label.text = "No benchmarks loaded yet."
			_rail_secondary_separator.visible = true
			_rail_secondary_label.visible = true
			_rail_secondary_body.visible = true
			_rail_secondary_label.text = "BASELINE"
			_rail_secondary_body.text = (
					"Positive deltas indicate slower execution. "
					+ "Comparisons are informational."
			)
			_empty_kicker_label.text = "BENCHMARKS"
			_empty_heading_label.text = "No benchmark samples yet"
			_empty_description_label.text = (
					"Select a discovered benchmark to inspect per-iteration timings and compare "
					+ "against a saved baseline."
			)
		EditorViewModel.WorkspaceView.SETTINGS:
			_view_title_label.text = "Project settings"
			_view_subtitle_label.text = "gdtest.json"
			_primary_action_button.text = "Run tests"
			_rail_section_label.text = "CONFIGURATION"
			_rail_body_label.text = (
					"Project settings live in gdtest.json and are shared with the team and CI when "
					+ "committed."
			)
			_rail_secondary_separator.visible = true
			_rail_secondary_label.visible = true
			_rail_secondary_body.visible = true
			_rail_secondary_label.text = "PRECEDENCE"
			_rail_secondary_body.text = (
					"1  Run flags\n2  Project settings\n"
					+ "3  User settings\n4  Built-in defaults"
			)
			_empty_kicker_label.text = "SETTINGS"
			_empty_heading_label.text = "Project configuration"
			_empty_description_label.text = (
					"Discovery patterns, execution limits, and focus policy editing will connect "
					+ "directly to gdtest.json through the validated config bridge."
			)
		_:
			_view_title_label.text = "Explorer"
			_view_subtitle_label.text = "Directories, suites, and tags"
			_primary_action_button.text = "Run all"
			_rail_section_label.text = "SCOPE"
			_rail_body_label.text = "Directory, suite, and tag filters populate from project discovery."
			_rail_secondary_separator.visible = true
			_rail_secondary_label.visible = true
			_rail_secondary_body.visible = true
			_rail_secondary_label.text = "TAGS"
			_rail_secondary_body.text = "No discovered tags yet."
			_empty_kicker_label.text = "EXPLORER"
			_empty_heading_label.text = "No tests discovered yet"
			_empty_description_label.text = (
					"Enabling the plugin never launches tests automatically. Once discovery runs, "
					+ "suites, cases, and tags appear here with exact scope counts."
			)


func _on_navigation_tab_pressed(p_view: int) -> void:
	view_selected.emit(p_view)


func _on_restore_pressed() -> void:
	restore_dock_requested.emit()


func _on_recheck_requested() -> void:
	recheck_runtime_requested.emit()


func _on_split_dragged(p_offset: int) -> void:
	split_offset_changed.emit(p_offset)
