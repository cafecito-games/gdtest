## Actionable CLI error diagnosis banner with Retry displayed when gdtest CLI fails to resolve.
@tool
extends PanelContainer

## Emitted when the user requests re-probing the gdtest CLI executable.
signal retry_requested

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _is_missing_warning: bool = true
var _content_box: VBoxContainer
var _header_row: HBoxContainer
var _status_icon: TextureRect
var _title_label: Label
var _detail_label: Label
var _guidance_label: Label
var _action_row: HBoxContainer
var _retry_button: Button


func _init() -> void:
	name = "CliDiagnosisBanner"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	clip_contents = true
	visible = false
	_build_layout()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _applying_theme:
		apply_theme(_ui_scale)


## Updates the CLI diagnosis content from the current editor view model state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	if p_view_model == null:
		visible = false
		return
	visible = p_view_model.should_show_cli_diagnosis()
	if not visible:
		return
	var code: String = p_view_model.cli_status_code
	_is_missing_warning = code == "missing_executable" or code == "override_missing"
	_title_label.text = p_view_model.cli_summary
	var detail_parts: PackedStringArray = PackedStringArray()
	if not p_view_model.cli_executable_path.is_empty():
		detail_parts.append("Path: %s" % p_view_model.cli_executable_path)
	if not p_view_model.cli_detail.is_empty():
		detail_parts.append(p_view_model.cli_detail)
	_detail_label.text = "  ·  ".join(detail_parts)
	_detail_label.visible = not _detail_label.text.is_empty()
	_guidance_label.text = p_view_model.cli_guidance
	apply_theme(_ui_scale)


## Refreshes banner colors, icons, typography, and spacing for the active theme and scale.
func apply_theme(p_scale: float) -> void:
	if _applying_theme:
		return
	_applying_theme = true
	_ui_scale = maxf(0.5, p_scale)
	var accent: Color = EditorThemeHelper.warning_color(
			self
	) if _is_missing_warning else EditorThemeHelper.error_color(self)
	var base: Color = EditorThemeHelper.surface_color(self)
	var fill_weight: float = 0.14 if not EditorThemeHelper.is_light_theme(self) else 0.10
	var banner_background: Color = base.lerp(accent, fill_weight)
	var banner_border: Color = base.lerp(accent, 0.55)
	var panel_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			banner_background,
			banner_border,
			_ui_scale,
			16.0,
			14.0,
			0.0,
			1.0,
			5.0
	)
	panel_style.border_width_left = EditorThemeHelper.scaled_int(3.0, _ui_scale)
	add_theme_stylebox_override(&"panel", panel_style)

	_content_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_header_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_action_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)

	var icon_name: StringName = &"StatusWarning" if _is_missing_warning else &"StatusError"
	var icon_texture: Texture2D = EditorThemeHelper.editor_icon(self, icon_name)
	_status_icon.texture = icon_texture
	_status_icon.visible = icon_texture != null
	var icon_dimension: float = float(EditorThemeHelper.scaled_int(16.0, _ui_scale))
	_status_icon.custom_minimum_size = Vector2(icon_dimension, icon_dimension)

	_title_label.add_theme_color_override(&"font_color", accent)
	_title_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 1.05)
	)
	_detail_label.add_theme_color_override(&"font_color", EditorThemeHelper.muted_text_color(self))
	_detail_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.88)
	)
	_guidance_label.add_theme_color_override(
			&"font_color",
			EditorThemeHelper.primary_text_color(self)
	)
	_guidance_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.96)
	)
	_retry_button.icon = EditorThemeHelper.editor_icon(self, &"Reload")
	_retry_button.custom_minimum_size = Vector2(
			0.0,
			float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
	)
	_retry_button.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.main_font_size(self, _ui_scale)
	)
	_applying_theme = false


## Returns the Retry button for accessibility and harness inspection.
func get_retry_button() -> Button:
	return _retry_button


func _build_layout() -> void:
	_content_box = VBoxContainer.new()
	_content_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_content_box)

	_header_row = HBoxContainer.new()
	_header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_header_row)

	_status_icon = TextureRect.new()
	_status_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_status_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_header_row.add_child(_status_icon)

	_title_label = Label.new()
	_title_label.name = "CliDiagnosisTitle"
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_header_row.add_child(_title_label)

	_detail_label = Label.new()
	_detail_label.name = "CliDiagnosisDetail"
	_detail_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_content_box.add_child(_detail_label)

	_guidance_label = Label.new()
	_guidance_label.name = "CliDiagnosisGuidance"
	_guidance_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_guidance_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_content_box.add_child(_guidance_label)

	_action_row = HBoxContainer.new()
	_action_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_action_row)

	_retry_button = Button.new()
	_retry_button.name = "RetryCliButton"
	_retry_button.text = "Retry"
	_retry_button.focus_mode = Control.FOCUS_ALL
	_retry_button.tooltip_text = "Re-locate the gdtest CLI executable and verify its version."
	_retry_button.pressed.connect(_on_retry_pressed)
	_action_row.add_child(_retry_button)


func _on_retry_pressed() -> void:
	retry_requested.emit()
