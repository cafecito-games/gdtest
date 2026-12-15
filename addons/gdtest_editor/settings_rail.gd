## Left configuration ownership rail, precedence guide, and default-preview controls for Settings.
@tool
extends VBoxContainer

## Emitted when the user switches ownership scope (`OwnershipScope.PROJECT`, `USER`, or `EDITOR`).
signal scope_selected(scope: int)
## Emitted when the user requests previewing built-in defaults without writing to disk.
signal preview_defaults_requested
## Emitted when the user requests reloading configuration from disk.
signal reload_requested

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure Settings state, provenance, and minimal-patch model script.
const SettingsModel = preload("res://addons/gdtest_editor/settings_model.gd")

var _ui_scale: float = 1.0
var _has_applied_theme: bool = false
var _styled_active_scope: int = -1

var _configuration_caption: Label
var _scope_buttons: Array[Button] = []
var _ownership_caption_label: Label
var _precedence_separator: HSeparator
var _precedence_caption: Label
var _precedence_list_label: Label
var _actions_separator: HSeparator
var _preview_defaults_button: Button
var _reload_button: Button


func _init() -> void:
	name = "SettingsRail"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_build_layout()


## Synchronizes active ownership selection, caption copy, and rail button states from view model.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	if p_view_model == null:
		return
	var settings_model: SettingsModel = p_view_model.settings_model
	var active_scope: int = settings_model.active_scope
	for index: int in range(_scope_buttons.size()):
		_scope_buttons[index].set_pressed_no_signal(index == active_scope)
	if _has_applied_theme and active_scope != _styled_active_scope:
		_apply_scope_button_styles(active_scope)

	match active_scope:
		SettingsModel.OwnershipScope.USER:
			_ownership_caption_label.text = (
					"Machine-wide daemon bounds and cache retention. "
					+ "Displayed read-only; never modified by this panel."
			)
		SettingsModel.OwnershipScope.EDITOR:
			_ownership_caption_label.text = (
					"Stored locally in Godot's editor layout. "
					+ "Never written to gdtest.json or shared with CI."
			)
		_:
			_ownership_caption_label.text = "Shared with the team and CI when committed."

	var is_project_scope: bool = active_scope == SettingsModel.OwnershipScope.PROJECT
	_preview_defaults_button.visible = is_project_scope
	_preview_defaults_button.disabled = (
			settings_model.applying
			or not settings_model.disk_load_error.is_empty()
	)
	_reload_button.disabled = (
			settings_model.applying
			or settings_model.loading
			or not p_view_model.can_execute_tests()
	)
	_reload_button.text = "Reloading..." if settings_model.loading else "Reload from disk"


## Refreshes colors, typography, spacing, and scale-aware minimum sizes.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var control_height: float = float(EditorThemeHelper.scaled_int(30.0, _ui_scale))

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, _ui_scale))
	_configuration_caption.add_theme_color_override(&"font_color", muted_text)
	_configuration_caption.add_theme_font_size_override(&"font_size", caption_font_size)
	_ownership_caption_label.add_theme_color_override(&"font_color", muted_text)
	_ownership_caption_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_precedence_caption.add_theme_color_override(&"font_color", muted_text)
	_precedence_caption.add_theme_font_size_override(&"font_size", caption_font_size)
	_precedence_list_label.add_theme_color_override(&"font_color", muted_text)
	_precedence_list_label.add_theme_font_size_override(&"font_size", compact_font_size)

	var active_scope: int = _styled_active_scope if _styled_active_scope >= 0 else 0
	_apply_scope_button_styles(active_scope)

	for action_button: Button in [_preview_defaults_button, _reload_button]:
		action_button.custom_minimum_size = Vector2(0.0, control_height)
		action_button.add_theme_font_size_override(&"font_size", compact_font_size)
		action_button.add_theme_color_override(&"font_color", primary_text)
		action_button.add_theme_color_override(&"font_disabled_color", muted_text)
		var normal_style: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
				self,
				_ui_scale,
				false,
				false
		)
		var hover_style: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
				self,
				_ui_scale,
				false,
				true
		)
		action_button.add_theme_stylebox_override(&"normal", normal_style)
		action_button.add_theme_stylebox_override(&"hover", hover_style)
		action_button.add_theme_stylebox_override(&"pressed", hover_style)
		action_button.add_theme_stylebox_override(&"disabled", normal_style)
	_has_applied_theme = true


## Returns the ownership switcher button for `p_scope` (`OwnershipScope`), or null.
func get_scope_button(p_scope: int) -> Button:
	if p_scope < 0 or p_scope >= _scope_buttons.size():
		return null
	return _scope_buttons[p_scope]


## Returns the `Preview defaults` button for automated verification.
func get_preview_defaults_button() -> Button:
	return _preview_defaults_button


## Returns the `Reload from disk` button for automated verification.
func get_reload_button() -> Button:
	return _reload_button


func _build_layout() -> void:
	_configuration_caption = Label.new()
	_configuration_caption.text = "CONFIGURATION"
	_configuration_caption.clip_text = true
	add_child(_configuration_caption)

	var scope_names: PackedStringArray = PackedStringArray(
			["ProjectScopeButton", "UserScopeButton", "EditorScopeButton"]
	)
	var scope_labels: PackedStringArray = PackedStringArray(
			["Project  ·  gdtest.json", "User  ·  read-only", "Editor  ·  local"]
	)
	var scope_values: PackedInt32Array = PackedInt32Array(
			[
				SettingsModel.OwnershipScope.PROJECT,
				SettingsModel.OwnershipScope.USER,
				SettingsModel.OwnershipScope.EDITOR,
			]
	)
	for index: int in range(scope_values.size()):
		var button: Button = Button.new()
		button.name = scope_names[index]
		button.text = scope_labels[index]
		button.toggle_mode = true
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.clip_text = true
		button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.focus_mode = Control.FOCUS_ALL
		var scope_value: int = scope_values[index]
		button.pressed.connect(_on_scope_button_pressed.bind(scope_value))
		add_child(button)
		_scope_buttons.append(button)

	_ownership_caption_label = Label.new()
	_ownership_caption_label.name = "OwnershipCaptionLabel"
	_ownership_caption_label.text = "Shared with the team and CI when committed."
	_ownership_caption_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_ownership_caption_label)

	_precedence_separator = HSeparator.new()
	add_child(_precedence_separator)

	_precedence_caption = Label.new()
	_precedence_caption.text = "PRECEDENCE"
	_precedence_caption.clip_text = true
	add_child(_precedence_caption)

	_precedence_list_label = Label.new()
	_precedence_list_label.name = "PrecedenceListLabel"
	_precedence_list_label.text = (
			"1  Run flags\n2  Project settings\n"
			+ "3  User settings\n4  Built-in defaults"
	)
	_precedence_list_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_precedence_list_label)

	_actions_separator = HSeparator.new()
	add_child(_actions_separator)

	_preview_defaults_button = Button.new()
	_preview_defaults_button.name = "PreviewDefaultsButton"
	_preview_defaults_button.text = "Preview defaults"
	_preview_defaults_button.clip_text = true
	_preview_defaults_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_preview_defaults_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview_defaults_button.focus_mode = Control.FOCUS_ALL
	_preview_defaults_button.tooltip_text = "Preview built-in defaults without writing to disk."
	_preview_defaults_button.pressed.connect(_on_preview_defaults_pressed)
	add_child(_preview_defaults_button)

	_reload_button = Button.new()
	_reload_button.name = "ReloadSettingsButton"
	_reload_button.text = "Reload from disk"
	_reload_button.clip_text = true
	_reload_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_reload_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_reload_button.focus_mode = Control.FOCUS_ALL
	_reload_button.tooltip_text = "Reload project and user settings from disk."
	_reload_button.pressed.connect(_on_reload_pressed)
	add_child(_reload_button)


func _apply_scope_button_styles(p_active_scope: int) -> void:
	_styled_active_scope = p_active_scope
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.92)
	var row_height: float = float(EditorThemeHelper.scaled_int(30.0, _ui_scale))

	for index: int in range(_scope_buttons.size()):
		var button: Button = _scope_buttons[index]
		var is_active: bool = index == p_active_scope
		var normal_background: Color = rail_surface.lerp(
				accent,
				0.24
		) if is_active else Color(0.0, 0.0, 0.0, 0.0)
		var hover_background: Color = rail_surface.lerp(
				accent,
				0.32
		) if is_active else rail_surface.lerp(primary_text, 0.10)
		var normal_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
				normal_background,
				Color(0.0, 0.0, 0.0, 0.0),
				_ui_scale,
				10.0,
				6.0,
				0.0,
				0.0,
				4.0
		)
		var hover_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
				hover_background,
				Color(0.0, 0.0, 0.0, 0.0),
				_ui_scale,
				10.0,
				6.0,
				0.0,
				0.0,
				4.0
		)
		button.add_theme_stylebox_override(&"normal", normal_style)
		button.add_theme_stylebox_override(&"pressed", normal_style)
		button.add_theme_stylebox_override(&"hover", hover_style)
		button.add_theme_stylebox_override(&"hover_pressed", hover_style)
		button.add_theme_color_override(&"font_color", accent if is_active else primary_text)
		button.add_theme_color_override(&"font_pressed_color", accent)
		button.add_theme_color_override(&"font_hover_color", accent if is_active else primary_text)
		button.add_theme_font_size_override(&"font_size", compact_font_size)
		button.custom_minimum_size = Vector2(0.0, row_height)


func _on_scope_button_pressed(p_scope: int) -> void:
	scope_selected.emit(p_scope)


func _on_preview_defaults_pressed() -> void:
	preview_defaults_requested.emit()


func _on_reload_pressed() -> void:
	reload_requested.emit()
