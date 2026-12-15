## Compact watch status strip showing mode selector, scope, cycle status, widening, and shortcuts.
@tool
extends PanelContainer

## Emitted when the user chooses a watch mode (`WatchStateModel.WatchMode`).
signal watch_mode_selected(mode: int)
## Emitted when the user clicks the explicit Stop button on the watch strip.
signal watch_stop_requested
## Emitted when the user clicks the Shortcuts button to inspect or resolve shortcut conflicts.
signal shortcuts_requested

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Project-scoped watch state machine script.
const WatchStateModel = preload("res://addons/gdtest_editor/watch_state_model.gd")

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _view_model: EditorViewModel

var _root_column: VBoxContainer
var _primary_row: HBoxContainer
var _watch_label: Label
var _mode_option: OptionButton
var _stop_button: Button
var _scope_panel: PanelContainer
var _scope_label: Label
var _status_panel: PanelContainer
var _status_row: HBoxContainer
var _status_icon: TextureRect
var _status_label: Label
var _spacer: Control
var _shortcuts_button: Button

var _detail_panel: PanelContainer
var _detail_row: HBoxContainer
var _detail_icon: TextureRect
var _detail_label: Label


func _init() -> void:
	name = "WatchStatusBar"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	clip_contents = true
	_build_layout()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _applying_theme:
		apply_theme(_ui_scale)
	elif p_what == NOTIFICATION_RESIZED and is_node_ready():
		_update_responsive_layout()


## Synchronizes mode selector, scope chip, cycle status pill, detail banner, and shortcuts badge.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var watch_state: WatchStateModel = _view_model.watch_state
	var can_run: bool = _view_model.can_execute_tests()
	var is_watching: bool = watch_state.is_watching()

	_mode_option.disabled = not can_run and not is_watching
	var selected_index: int = _mode_option.get_item_index(watch_state.active_mode)
	if selected_index >= 0 and _mode_option.selected != selected_index:
		_mode_option.select(selected_index)

	var is_stopping: bool = (
			watch_state.cycle_status == WatchStateModel.CycleStatus.STOPPING
			and not watch_state.suspended_for_manual_run
	)
	_stop_button.visible = is_watching
	_stop_button.disabled = is_stopping
	_stop_button.text = "Stopping..." if is_stopping else "Stop"

	_scope_label.text = "Scope: %s" % watch_state.scope_label
	_scope_panel.tooltip_text = "Active watch scope: %s" % watch_state.scope_label
	_status_label.text = watch_state.format_cycle_status_label()

	var conflict_count: int = watch_state.shortcut_conflict_count
	if conflict_count > 0:
		_shortcuts_button.text = "Shortcuts (%d conflict%s)" % [
			conflict_count,
			"" if conflict_count == 1 else "s",
		]
		_shortcuts_button.tooltip_text = (
				"%d gdtest shortcut conflict%s detected. Click to rebind or reset."
				% [conflict_count, "" if conflict_count == 1 else "s"]
		)
	else:
		_shortcuts_button.text = "Shortcuts"
		_shortcuts_button.tooltip_text = "Configure gdtest editor shortcuts and inspect conflicts."

	var detail_text: String = watch_state.format_detail_line()
	_detail_panel.visible = not detail_text.is_empty()
	_detail_label.text = detail_text

	apply_theme(_ui_scale)


## Refreshes theme surfaces, semantic status pill colors, icons, and scaled typography.
func apply_theme(p_scale: float) -> void:
	if _applying_theme:
		return
	_applying_theme = true
	_ui_scale = maxf(0.5, p_scale)

	var surface: Color = EditorThemeHelper.surface_color(self)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var success_color: Color = EditorThemeHelper.success_color(self)
	var warning_color: Color = EditorThemeHelper.warning_color(self)
	var error_color: Color = EditorThemeHelper.error_color(self)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.88)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84)
	var control_height: float = float(EditorThemeHelper.scaled_int(24.0, _ui_scale))

	add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(rail_surface, border, _ui_scale, 10.0, 5.0, 1.0)
	)
	_root_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(5.0, _ui_scale)
	)
	_primary_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)

	_watch_label.add_theme_color_override(&"font_color", muted_text)
	_watch_label.add_theme_font_size_override(&"font_size", caption_size)

	_mode_option.custom_minimum_size = Vector2(
			float(EditorThemeHelper.scaled_int(104.0, _ui_scale)),
			control_height
	)
	_mode_option.add_theme_font_size_override(&"font_size", compact_size)

	_stop_button.icon = EditorThemeHelper.editor_icon(self, &"Stop")
	_stop_button.custom_minimum_size = Vector2(0.0, control_height)
	_stop_button.add_theme_font_size_override(&"font_size", compact_size)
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
	_stop_button.add_theme_stylebox_override(&"normal", stop_normal)
	_stop_button.add_theme_stylebox_override(&"hover", stop_hover)
	_stop_button.add_theme_stylebox_override(&"pressed", stop_normal)
	_stop_button.add_theme_stylebox_override(&"disabled", stop_normal)
	_stop_button.add_theme_color_override(&"font_color", primary_text)
	_stop_button.add_theme_color_override(&"icon_normal_color", error_color)
	_stop_button.add_theme_color_override(&"icon_hover_color", error_color)

	_scope_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(surface, border, _ui_scale)
	)
	_scope_label.add_theme_color_override(&"font_color", muted_text)
	_scope_label.add_theme_font_size_override(&"font_size", caption_size)

	var watch_state: WatchStateModel = _view_model.watch_state if _view_model != null else null
	var status_tone: Color = muted_text
	var status_icon_name: StringName = &"AutoPlay"
	var detail_tone: Color = muted_text
	var detail_icon_name: StringName = &"NodeInfo"
	if watch_state != null:
		match watch_state.cycle_status:
			WatchStateModel.CycleStatus.STARTING, \
			WatchStateModel.CycleStatus.WATCHING_IDLE, \
			WatchStateModel.CycleStatus.RUNNING_CYCLE:
				status_tone = accent
				status_icon_name = &"AutoPlay"
				detail_tone = accent
				detail_icon_name = &"AutoPlay"
			WatchStateModel.CycleStatus.PASSED:
				status_tone = success_color
				status_icon_name = &"StatusSuccess"
				detail_tone = success_color
				detail_icon_name = &"StatusSuccess"
			WatchStateModel.CycleStatus.FAILED, WatchStateModel.CycleStatus.ERROR:
				status_tone = error_color
				status_icon_name = &"StatusError"
				detail_tone = error_color
				detail_icon_name = &"StatusError"
			WatchStateModel.CycleStatus.WIDENED, WatchStateModel.CycleStatus.STALE:
				status_tone = warning_color
				status_icon_name = &"StatusWarning"
				detail_tone = warning_color
				detail_icon_name = &"StatusWarning"
			WatchStateModel.CycleStatus.EMPTY_CHANGE:
				status_tone = accent
				status_icon_name = &"NodeInfo"
				detail_tone = primary_text
				detail_icon_name = &"NodeInfo"
			WatchStateModel.CycleStatus.INCOMPLETE:
				status_tone = error_color
				status_icon_name = &"StatusWarning"
				detail_tone = error_color
				detail_icon_name = &"StatusWarning"
			_:
				status_tone = muted_text
				status_icon_name = &"AutoPlay"
		if not watch_state.integrity_error.is_empty():
			detail_tone = error_color
			detail_icon_name = &"StatusError"
		elif not watch_state.status_notice.is_empty():
			if watch_state.status_notice_tone == "error":
				detail_tone = error_color
				detail_icon_name = &"StatusError"
			elif watch_state.status_notice_tone == "warning":
				detail_tone = warning_color
				detail_icon_name = &"StatusWarning"
			else:
				detail_tone = accent
				detail_icon_name = &"NodeInfo"

	var is_manual_pill: bool = (
			watch_state == null
			or watch_state.cycle_status == WatchStateModel.CycleStatus.MANUAL
	)
	_status_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(
					surface if is_manual_pill else surface.lerp(status_tone, 0.16),
					border if is_manual_pill else surface.lerp(status_tone, 0.56),
					_ui_scale
			)
	)
	_status_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(4.0, _ui_scale)
	)
	var icon_dimension: float = float(EditorThemeHelper.scaled_int(13.0, _ui_scale))
	_status_icon.texture = EditorThemeHelper.editor_icon(self, status_icon_name)
	_status_icon.visible = _status_icon.texture != null
	_status_icon.modulate = status_tone
	_status_icon.custom_minimum_size = Vector2(icon_dimension, icon_dimension)
	_status_label.add_theme_color_override(&"font_color", status_tone)
	_status_label.add_theme_font_size_override(&"font_size", caption_size)

	var has_conflicts: bool = watch_state != null and watch_state.shortcut_conflict_count > 0
	var shortcut_tint: Color = warning_color if has_conflicts else muted_text
	_shortcuts_button.icon = EditorThemeHelper.editor_icon(
			self,
			&"StatusWarning" if has_conflicts else &"Keyboard"
	)
	_shortcuts_button.custom_minimum_size = Vector2(0.0, control_height)
	_shortcuts_button.add_theme_font_size_override(&"font_size", caption_size)
	var flat_normal: StyleBoxFlat = EditorThemeHelper.make_flat_button_style(self, _ui_scale, false)
	var flat_hover: StyleBoxFlat = EditorThemeHelper.make_flat_button_style(self, _ui_scale, true)
	_shortcuts_button.add_theme_stylebox_override(&"normal", flat_normal)
	_shortcuts_button.add_theme_stylebox_override(&"hover", flat_hover)
	_shortcuts_button.add_theme_stylebox_override(&"pressed", flat_hover)
	_shortcuts_button.add_theme_color_override(
			&"font_color",
			warning_color if has_conflicts else muted_text
	)
	_shortcuts_button.add_theme_color_override(&"icon_normal_color", shortcut_tint)
	_shortcuts_button.add_theme_color_override(&"icon_hover_color", shortcut_tint)

	_detail_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(detail_tone, 0.11),
					surface.lerp(detail_tone, 0.42),
					_ui_scale,
					8.0,
					4.0,
					0.0,
					1.0,
					4.0
			)
	)
	_detail_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	_detail_icon.texture = EditorThemeHelper.editor_icon(self, detail_icon_name)
	_detail_icon.visible = _detail_icon.texture != null
	_detail_icon.modulate = detail_tone
	_detail_icon.custom_minimum_size = Vector2(icon_dimension, icon_dimension)
	_detail_label.add_theme_color_override(&"font_color", primary_text)
	_detail_label.add_theme_font_size_override(&"font_size", caption_size)

	_update_responsive_layout()
	_applying_theme = false


## Returns the watch mode `OptionButton` for automated testing.
func get_mode_option() -> OptionButton:
	return _mode_option


## Returns the explicit watch `Stop` button for automated testing.
func get_stop_button() -> Button:
	return _stop_button


## Returns the Shortcuts trigger button for automated testing.
func get_shortcuts_button() -> Button:
	return _shortcuts_button


## Returns the current watch cycle status pill text for automated testing.
func get_status_text() -> String:
	return _status_label.text


## Returns the current watch scope badge text for automated testing.
func get_scope_text() -> String:
	return _scope_label.text


## Returns the current detail banner text (empty when hidden) for automated testing.
func get_detail_text() -> String:
	return _detail_label.text if _detail_panel.visible else ""


func _build_layout() -> void:
	_root_column = VBoxContainer.new()
	_root_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_root_column)

	_primary_row = HBoxContainer.new()
	_primary_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_column.add_child(_primary_row)

	_watch_label = Label.new()
	_watch_label.name = "WatchModeLabel"
	_watch_label.text = "Watch"
	_watch_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_primary_row.add_child(_watch_label)

	_mode_option = OptionButton.new()
	_mode_option.name = "WatchModeSelector"
	_mode_option.focus_mode = Control.FOCUS_ALL
	_mode_option.fit_to_longest_item = false
	_mode_option.add_item("Manual", WatchStateModel.WatchMode.MANUAL)
	_mode_option.add_item("Watch affected", WatchStateModel.WatchMode.WATCH_AFFECTED)
	_mode_option.add_item("Watch all", WatchStateModel.WatchMode.WATCH_ALL)
	_mode_option.select(0)
	_mode_option.item_selected.connect(_on_mode_item_selected)
	_primary_row.add_child(_mode_option)

	_stop_button = Button.new()
	_stop_button.name = "WatchStopButton"
	_stop_button.text = "Stop"
	_stop_button.visible = false
	_stop_button.focus_mode = Control.FOCUS_ALL
	_stop_button.tooltip_text = "Stop the active gdtest watch process and return to Manual mode."
	_stop_button.pressed.connect(_on_stop_pressed)
	_primary_row.add_child(_stop_button)

	_scope_panel = PanelContainer.new()
	_scope_panel.name = "WatchScopePill"
	_scope_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_primary_row.add_child(_scope_panel)

	_scope_label = Label.new()
	_scope_label.name = "WatchScopeLabel"
	_scope_label.text = "Scope: All tests"
	_scope_label.clip_text = false
	_scope_label.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	_scope_panel.add_child(_scope_label)

	_status_panel = PanelContainer.new()
	_status_panel.name = "WatchStatusPill"
	_status_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_primary_row.add_child(_status_panel)

	_status_row = HBoxContainer.new()
	_status_panel.add_child(_status_row)

	_status_icon = TextureRect.new()
	_status_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_status_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_status_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_status_row.add_child(_status_icon)

	_status_label = Label.new()
	_status_label.name = "WatchStatusLabel"
	_status_label.text = "Manual"
	_status_row.add_child(_status_label)

	_spacer = Control.new()
	_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_primary_row.add_child(_spacer)

	_shortcuts_button = Button.new()
	_shortcuts_button.name = "ShortcutsButton"
	_shortcuts_button.text = "Shortcuts"
	_shortcuts_button.focus_mode = Control.FOCUS_ALL
	_shortcuts_button.pressed.connect(_on_shortcuts_pressed)
	_primary_row.add_child(_shortcuts_button)

	_detail_panel = PanelContainer.new()
	_detail_panel.name = "WatchDetailBanner"
	_detail_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail_panel.visible = false
	_root_column.add_child(_detail_panel)

	_detail_row = HBoxContainer.new()
	_detail_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail_panel.add_child(_detail_row)

	_detail_icon = TextureRect.new()
	_detail_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_detail_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_detail_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_detail_row.add_child(_detail_icon)

	_detail_label = Label.new()
	_detail_label.name = "WatchDetailLabel"
	_detail_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_detail_row.add_child(_detail_label)


func _update_responsive_layout() -> void:
	if _primary_row == null or _scope_panel == null:
		return
	var width: float = size.x
	var narrow: bool = width > 0.0 and width < float(EditorThemeHelper.scaled_int(620.0, _ui_scale))
	var ultra_narrow: bool = (
			width > 0.0
			and width < float(EditorThemeHelper.scaled_int(460.0, _ui_scale))
	)
	var is_watching: bool = _view_model != null and _view_model.watch_state.is_watching()
	_watch_label.visible = not narrow
	_scope_panel.visible = not narrow or is_watching and not ultra_narrow
	_scope_label.clip_text = narrow
	_scope_label.text_overrun_behavior = (
			TextServer.OVERRUN_TRIM_ELLIPSIS if narrow
			else TextServer.OVERRUN_NO_TRIMMING
	)
	_scope_label.custom_minimum_size = Vector2(
			minf(
					float(EditorThemeHelper.scaled_int(120.0, _ui_scale)),
					maxf(float(EditorThemeHelper.scaled_int(56.0, _ui_scale)), width * 0.16)
			) if narrow else 0.0,
			0.0
	)
	_mode_option.clip_text = ultra_narrow
	if ultra_narrow:
		_mode_option.custom_minimum_size.x = minf(
				float(EditorThemeHelper.scaled_int(96.0, _ui_scale)),
				maxf(float(EditorThemeHelper.scaled_int(64.0, _ui_scale)), width * 0.22)
		)
	else:
		_mode_option.custom_minimum_size.x = float(EditorThemeHelper.scaled_int(104.0, _ui_scale))
	var conflict_count: int = (
			_view_model.watch_state.shortcut_conflict_count if _view_model != null
			else 0
	)
	if ultra_narrow:
		_shortcuts_button.text = "(%d)" % conflict_count if conflict_count > 0 else ""
	elif conflict_count > 0:
		_shortcuts_button.text = "Shortcuts (%d conflict%s)" % [
			conflict_count,
			"" if conflict_count == 1 else "s",
		]
	else:
		_shortcuts_button.text = "Shortcuts"


func _on_mode_item_selected(p_index: int) -> void:
	var mode_id: int = _mode_option.get_item_id(p_index)
	watch_mode_selected.emit(mode_id)


func _on_stop_pressed() -> void:
	watch_stop_requested.emit()


func _on_shortcuts_pressed() -> void:
	shortcuts_requested.emit()
