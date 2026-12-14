## Compact bottom-dock test runner shell keeping the Script Editor visible above.
@tool
extends VBoxContainer

## Emitted when the user requests switching from compact mode to the expanded workspace.
signal expand_requested
## Emitted when the user requests re-checking the gdtest runtime installation.
signal recheck_runtime_requested
## Emitted when the user drags the compact horizontal split divider.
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

var _toolbar_panel: PanelContainer
var _toolbar_row: HBoxContainer
var _run_all_button: Button
var _scope_summary_label: Label
var _runtime_badge_panel: PanelContainer
var _runtime_badge_label: Label
var _expand_button: Button

var _accent_bar: ColorRect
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
var _ready_empty_panel: PanelContainer
var _ready_empty_box: VBoxContainer
var _ready_status_row: HBoxContainer
var _ready_status_icon: TextureRect
var _ready_status_label: Label
var _ready_heading_label: Label
var _ready_description_label: Label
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


## Synchronizes compact shell controls with the latest view model state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var runtime_healthy: bool = _view_model.is_runtime_healthy()
	var can_run: bool = _view_model.can_execute_tests()

	_run_all_button.disabled = not can_run
	_run_all_button.tooltip_text = _view_model.execution_disabled_reason()

	_filter_input.editable = false
	_filter_input.tooltip_text = (
			"Test discovery filter becomes active once tests are loaded "
			+ "from the CLI runner."
	)

	if runtime_healthy:
		_runtime_badge_label.text = "gdtest %s" % _view_model.runtime_product_version
		_scope_summary_label.text = "No runs yet"
		_list_empty_title.text = "No tests loaded yet"
		_list_empty_subtitle.text = (
				"No tests are run automatically on activation. Discovered suites and cases will "
				+ "appear here."
		)
	else:
		_runtime_badge_label.text = "Setup required"
		_scope_summary_label.text = _view_model.runtime_summary
		_list_empty_title.text = "Runtime setup required"
		_list_empty_subtitle.text = (
				"Resolve the runtime issue in the details pane to enable discovery "
				+ "and execution."
		)

	_setup_guidance.bind_view_model(_view_model)
	_ready_empty_panel.visible = runtime_healthy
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
	var runtime_healthy: bool = _view_model != null and _view_model.is_runtime_healthy()

	_toolbar_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(header_surface, border, _ui_scale, 12.0, 6.0, 1.0)
	)
	_toolbar_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
	_run_all_button.icon = EditorThemeHelper.editor_icon(self, &"Play")
	_run_all_button.custom_minimum_size = Vector2(0.0, button_height)
	_expand_button.icon = EditorThemeHelper.editor_icon(self, &"ExpandBottomDock")
	_expand_button.custom_minimum_size = Vector2(0.0, button_height)

	var status_color: Color = EditorThemeHelper.success_color(
			self
	) if runtime_healthy else EditorThemeHelper.warning_color(self)
	var badge_background: Color = surface.lerp(status_color, 0.14)
	var badge_border: Color = surface.lerp(status_color, 0.45)
	_runtime_badge_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(badge_background, badge_border, _ui_scale)
	)
	_runtime_badge_label.add_theme_color_override(&"font_color", status_color)
	_runtime_badge_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(11.0, _ui_scale)
	)

	_scope_summary_label.add_theme_color_override(
			&"font_color",
			muted_text if runtime_healthy else status_color
	)
	_scope_summary_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)

	_accent_bar.custom_minimum_size = Vector2(
			0.0,
			float(EditorThemeHelper.scaled_int(3.0, _ui_scale))
	)
	_accent_bar.color = border if runtime_healthy else status_color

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

	_list_empty_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(4.0, _ui_scale)
	)
	_list_empty_title.add_theme_color_override(&"font_color", primary_text)
	_list_empty_title.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(13.0, _ui_scale)
	)
	_list_empty_subtitle.add_theme_color_override(&"font_color", muted_text)
	_list_empty_subtitle.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)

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

	_ready_empty_panel.add_theme_stylebox_override(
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
	_ready_empty_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_ready_status_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	var ready_icon: Texture2D = EditorThemeHelper.editor_icon(self, &"StatusSuccess")
	_ready_status_icon.texture = ready_icon
	_ready_status_icon.visible = ready_icon != null
	var icon_dimension: float = float(EditorThemeHelper.scaled_int(15.0, _ui_scale))
	_ready_status_icon.custom_minimum_size = Vector2(icon_dimension, icon_dimension)
	_ready_status_label.add_theme_color_override(&"font_color", accent)
	_ready_status_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)
	_ready_heading_label.add_theme_color_override(&"font_color", primary_text)
	_ready_heading_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(16.0, _ui_scale)
	)
	_ready_description_label.add_theme_color_override(&"font_color", muted_text)
	_ready_description_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.scaled_int(13.0, _ui_scale)
	)
	_open_workspace_button.icon = EditorThemeHelper.editor_icon(self, &"ExpandBottomDock")
	_open_workspace_button.custom_minimum_size = Vector2(0.0, button_height)

	_setup_guidance.apply_theme(_ui_scale)
	_applying_theme = false


## Returns whether the setup guidance banner is currently visible.
func is_setup_guidance_visible() -> bool:
	return _setup_guidance.visible


## Returns whether all test execution triggers in the compact shell are disabled.
func are_execution_actions_disabled() -> bool:
	return _run_all_button.disabled


## Returns the expand toggle button for keyboard and harness testing.
func get_expand_button() -> Button:
	return _expand_button


## Returns the primary run button for harness inspection.
func get_run_all_button() -> Button:
	return _run_all_button


## Returns the horizontal split container separating list and detail panes.
func get_split_container() -> HSplitContainer:
	return _split_container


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
	_toolbar_row.add_child(_run_all_button)

	_runtime_badge_panel = PanelContainer.new()
	_runtime_badge_panel.name = "RuntimeBadge"
	_runtime_badge_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_toolbar_row.add_child(_runtime_badge_panel)

	_runtime_badge_label = Label.new()
	_runtime_badge_label.text = "Checking..."
	_runtime_badge_panel.add_child(_runtime_badge_label)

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

	_accent_bar = ColorRect.new()
	_accent_bar.name = "StatusAccentBar"
	_accent_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_accent_bar)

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

	_ready_empty_panel = PanelContainer.new()
	_ready_empty_panel.name = "CompactReadyPanel"
	_ready_empty_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_right_column.add_child(_ready_empty_panel)

	_ready_empty_box = VBoxContainer.new()
	_ready_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ready_empty_panel.add_child(_ready_empty_box)

	_ready_status_row = HBoxContainer.new()
	_ready_empty_box.add_child(_ready_status_row)

	_ready_status_icon = TextureRect.new()
	_ready_status_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_ready_status_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_ready_status_row.add_child(_ready_status_icon)

	_ready_status_label = Label.new()
	_ready_status_label.text = "Idle"
	_ready_status_row.add_child(_ready_status_label)

	_ready_heading_label = Label.new()
	_ready_heading_label.text = "Tests dock ready"
	_ready_heading_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_ready_empty_box.add_child(_ready_heading_label)

	_ready_description_label = Label.new()
	_ready_description_label.text = (
			"The compact runner stays docked beside Output so your Script Editor remains visible "
			+ "above. No tests are launched when enabling the plugin."
	)
	_ready_description_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_ready_empty_box.add_child(_ready_description_label)

	var action_row: HBoxContainer = HBoxContainer.new()
	_ready_empty_box.add_child(action_row)

	_open_workspace_button = Button.new()
	_open_workspace_button.name = "OpenWorkspaceButton"
	_open_workspace_button.text = "Open expanded workspace"
	_open_workspace_button.focus_mode = Control.FOCUS_ALL
	_open_workspace_button.pressed.connect(_on_expand_pressed)
	action_row.add_child(_open_workspace_button)


func _on_expand_pressed() -> void:
	expand_requested.emit()


func _on_recheck_requested() -> void:
	recheck_runtime_requested.emit()


func _on_split_dragged(p_offset: int) -> void:
	split_offset_changed.emit(p_offset)
