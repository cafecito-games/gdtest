## Subheader action bar for the expanded Summary view (`Run summary / Session history`).
@tool
extends HBoxContainer

## Emitted when the user clicks `Explore tests` to switch back to the Explorer view.
signal explore_tests_requested
## Emitted when the user clicks `Rerun selection` for the currently selected historical run.
signal rerun_selection_requested
## Emitted when the user clicks `Stop` while a test run is actively executing.
signal stop_requested

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure formatting and run-eligibility helpers for run history.
const RunHistoryFormatter = preload("res://addons/gdtest_editor/run_history_formatter.gd")
## Immutable bounded session run history store script.
const RunHistoryStore = preload("res://addons/gdtest_editor/run_history_store.gd")

var _ui_scale: float = 1.0
var _view_model: EditorViewModel
var _is_running: bool = false

var _title_label: Label
var _slash_label: Label
var _subtitle_label: Label
var _explore_button: Button
var _rerun_button: Button


func _init() -> void:
	name = "SummaryActionBar"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	clip_contents = true
	_build_layout()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_RESIZED and is_node_ready():
		_update_responsive_layout()


## Synchronizes Summary subheader buttons with the latest view model and selected run.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var history_store: RunHistoryStore = _view_model.get_run_history_store()
	var selected_run: Dictionary[String, Variant] = history_store.get_selected_run()
	var can_execute: bool = _view_model.can_execute_tests()
	var is_running: bool = _view_model.is_running()
	var runnable: bool = RunHistoryFormatter.is_run_rerunnable(selected_run)
	_is_running = is_running

	if is_running:
		_rerun_button.text = "Stopping..." if _view_model.cancel_pending else "Stop"
		_rerun_button.disabled = _view_model.cancel_pending
		_rerun_button.tooltip_text = (
				"Waiting for the active gdtest request to stop cleanly." if _view_model.cancel_pending
				else "Gracefully stop only this editor test run."
		)
	else:
		_rerun_button.text = "Rerun selection"
		_rerun_button.disabled = not can_execute or not runnable
		if not can_execute:
			_rerun_button.tooltip_text = _view_model.execution_disabled_reason()
		elif selected_run.is_empty():
			_rerun_button.tooltip_text = "Run tests first to record a selection in session history."
		elif not runnable:
			_rerun_button.tooltip_text = "Selected run has no runnable target selection."
		else:
			_rerun_button.tooltip_text = "Verify targets and rerun selection from RUN #%d (%s)." % [
				int(selected_run.get("run_number", 0)),
				str(selected_run.get("scope_label", "All tests")),
			]
	update_running_style(is_running)


## Applies native Godot 4.7 theme typography, colors, and button styles.
func apply_theme(p_scale: float, p_is_running: bool) -> void:
	_ui_scale = maxf(0.5, p_scale)
	_is_running = p_is_running
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var body_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var button_height: float = float(EditorThemeHelper.scaled_int(30.0, _ui_scale))
	var bold_font: Font = EditorThemeHelper.bold_font(self)

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, _ui_scale))
	_title_label.add_theme_color_override(&"font_color", primary_text)
	_title_label.add_theme_font_size_override(&"font_size", body_size)
	if bold_font != null:
		_title_label.add_theme_font_override(&"font", bold_font)
	_slash_label.add_theme_color_override(&"font_color", muted_text)
	_slash_label.add_theme_font_size_override(&"font_size", body_size)
	_subtitle_label.add_theme_color_override(&"font_color", muted_text)
	_subtitle_label.add_theme_font_size_override(&"font_size", body_size)

	_explore_button.custom_minimum_size = Vector2(0.0, button_height)
	_explore_button.add_theme_font_size_override(&"font_size", body_size)
	_explore_button.add_theme_color_override(&"font_color", primary_text)
	_explore_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, false)
	)
	_explore_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, true)
	)
	_explore_button.add_theme_stylebox_override(
			&"pressed",
			EditorThemeHelper.make_outline_button_style(self, _ui_scale, true, false)
	)

	_rerun_button.custom_minimum_size = Vector2(0.0, button_height)
	_rerun_button.add_theme_font_size_override(&"font_size", body_size)
	if bold_font != null:
		_rerun_button.add_theme_font_override(&"font", bold_font)
	update_running_style(_is_running)
	_update_responsive_layout()


## Updates the primary `Rerun selection` / `Stop` button icon and accent styling.
func update_running_style(p_is_running: bool) -> void:
	_is_running = p_is_running
	if p_is_running:
		var error_color: Color = EditorThemeHelper.error_color(self)
		_rerun_button.icon = EditorThemeHelper.editor_icon(self, &"Stop")
		_rerun_button.add_theme_color_override(&"icon_normal_color", error_color)
		_rerun_button.add_theme_color_override(&"font_color", error_color)
		_rerun_button.add_theme_stylebox_override(
				&"normal",
				EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, false)
		)
		_rerun_button.add_theme_stylebox_override(
				&"hover",
				EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, true)
		)
		_rerun_button.add_theme_stylebox_override(
				&"disabled",
				EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, false)
		)
		return
	var foreground: Color = EditorThemeHelper.primary_button_foreground(self)
	_rerun_button.icon = EditorThemeHelper.editor_icon(self, &"Play")
	_rerun_button.add_theme_color_override(&"font_color", foreground)
	_rerun_button.add_theme_color_override(&"font_hover_color", foreground)
	_rerun_button.add_theme_color_override(&"font_pressed_color", foreground)
	_rerun_button.add_theme_color_override(
			&"font_disabled_color",
			EditorThemeHelper.muted_text_color(self)
	)
	_rerun_button.add_theme_color_override(&"icon_normal_color", foreground)
	_rerun_button.add_theme_color_override(&"icon_hover_color", foreground)
	_rerun_button.add_theme_color_override(
			&"icon_disabled_color",
			EditorThemeHelper.muted_text_color(self)
	)
	_rerun_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, false, false)
	)
	_rerun_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, true, false)
	)
	_rerun_button.add_theme_stylebox_override(
			&"pressed",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, true, false)
	)
	_rerun_button.add_theme_stylebox_override(
			&"disabled",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, false, true)
	)


## Returns whether execution triggers on the Summary bar are currently disabled.
func are_execution_actions_disabled() -> bool:
	return _rerun_button.disabled


## Returns the `Explore tests` navigation button for automated harness testing.
func get_explore_button() -> Button:
	return _explore_button


## Returns the primary `Rerun selection` / `Stop` button for automated harness testing.
func get_rerun_button() -> Button:
	return _rerun_button


func _build_layout() -> void:
	_title_label = Label.new()
	_title_label.name = "SummaryBarTitleLabel"
	_title_label.text = "Run summary"
	add_child(_title_label)

	_slash_label = Label.new()
	_slash_label.text = "/"
	add_child(_slash_label)

	_subtitle_label = Label.new()
	_subtitle_label.name = "SummaryBarSubtitleLabel"
	_subtitle_label.text = "Session history"
	_subtitle_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_subtitle_label.clip_text = true
	_subtitle_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(_subtitle_label)

	_explore_button = Button.new()
	_explore_button.name = "SummaryExploreTestsButton"
	_explore_button.text = "Explore tests"
	_explore_button.focus_mode = Control.FOCUS_ALL
	_explore_button.tooltip_text = "Return to the Explorer view to filter and pick tests."
	_explore_button.pressed.connect(func() -> void: explore_tests_requested.emit())
	add_child(_explore_button)

	_rerun_button = Button.new()
	_rerun_button.name = "SummaryRerunSelectionButton"
	_rerun_button.text = "Rerun selection"
	_rerun_button.disabled = true
	_rerun_button.focus_mode = Control.FOCUS_ALL
	_rerun_button.pressed.connect(_on_rerun_pressed)
	add_child(_rerun_button)


func _update_responsive_layout() -> void:
	if _explore_button == null or _rerun_button == null:
		return
	var compact_bar: bool = size.x > 0.0 and size.x < 560.0 * _ui_scale
	_slash_label.visible = not compact_bar
	_subtitle_label.visible = not compact_bar
	_title_label.clip_text = compact_bar
	_title_label.text_overrun_behavior = (
			TextServer.OVERRUN_TRIM_ELLIPSIS if compact_bar
			else TextServer.OVERRUN_NO_TRIMMING
	)
	_title_label.size_flags_horizontal = (
			Control.SIZE_EXPAND_FILL if compact_bar
			else Control.SIZE_SHRINK_BEGIN
	)
	for button: Button in [_explore_button, _rerun_button]:
		button.clip_text = compact_bar
		button.text_overrun_behavior = (
				TextServer.OVERRUN_TRIM_ELLIPSIS if compact_bar
				else TextServer.OVERRUN_NO_TRIMMING
		)
		button.size_flags_horizontal = (
				Control.SIZE_EXPAND_FILL if compact_bar
				else Control.SIZE_SHRINK_END
		)


func _on_rerun_pressed() -> void:
	if _view_model != null and _view_model.is_running():
		stop_requested.emit()
	else:
		rerun_selection_requested.emit()
