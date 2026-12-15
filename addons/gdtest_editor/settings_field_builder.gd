## Reusable builder for styled Settings form fields with provenance badges, Reset, and errors.
@tool
extends RefCounted

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")


## Strongly typed widget references and cached theme state for one Settings form field.
class FieldRow extends RefCounted:
	## Project configuration field key (e.g. `case_timeout`, `leak_check.policy`).
	var key: String = ""
	## Outer vertical container for this field.
	var container: VBoxContainer
	## Header row holding title, provenance badge, and Reset button.
	var header_row: HBoxContainer
	## Label displaying the field title and unit hint.
	var title_label: Label
	## Pill container wrapping the provenance badge text.
	var badge_panel: PanelContainer
	## Text label inside the provenance pill badge.
	var badge_label: Label
	## Inline Reset override button shown when an override or draft edit exists.
	var reset_button: Button
	## Editable LineEdit control for text, integer, duration, and comma-list fields.
	var line_edit: LineEdit
	## Editable OptionButton control for enum fields.
	var option_button: OptionButton
	## Inline error label shown directly beneath the input when invalid.
	var error_label: Label
	## Whether this field uses an `OptionButton` instead of a `LineEdit`.
	var is_enum: bool = false
	## Cached enum option values matching `option_button` indices.
	var options: PackedStringArray = PackedStringArray()
	## Last themed provenance string applied to `badge_panel`.
	var styled_provenance: String = ""
	## Last themed error border state applied to `line_edit`.
	var styled_has_error: bool = false


## Creates a complete project setting field container (`LineEdit` or `OptionButton`).
static func create_field(
		p_field_key: String,
		p_title: String,
		p_placeholder: String,
		p_is_enum: bool,
		p_on_text_changed: Callable,
		p_on_enum_selected: Callable,
		p_on_reset_pressed: Callable
) -> FieldRow:
	var row: FieldRow = FieldRow.new()
	row.key = p_field_key
	row.is_enum = p_is_enum

	row.container = VBoxContainer.new()
	row.container.name = "Field_%s" % p_field_key.replace(".", "_")
	row.container.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	row.header_row = HBoxContainer.new()
	row.header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.container.add_child(row.header_row)

	row.title_label = Label.new()
	row.title_label.name = "Label_%s" % p_field_key.replace(".", "_")
	row.title_label.text = p_title
	row.title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.title_label.clip_text = true
	row.title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	row.header_row.add_child(row.title_label)

	row.badge_panel = PanelContainer.new()
	row.badge_panel.name = "Provenance_%s" % p_field_key.replace(".", "_")
	row.header_row.add_child(row.badge_panel)

	row.badge_label = Label.new()
	row.badge_label.text = "Default"
	row.badge_panel.add_child(row.badge_label)

	row.reset_button = Button.new()
	row.reset_button.name = "Reset_%s" % p_field_key.replace(".", "_")
	row.reset_button.text = "Reset"
	row.reset_button.focus_mode = Control.FOCUS_ALL
	row.reset_button.visible = false
	row.reset_button.tooltip_text = (
			"Reset '%s' to its inherited user or default value."
			% p_field_key
	)
	row.reset_button.pressed.connect(p_on_reset_pressed.bind(p_field_key))
	row.header_row.add_child(row.reset_button)

	if p_is_enum:
		row.option_button = OptionButton.new()
		row.option_button.name = "Input_%s" % p_field_key.replace(".", "_")
		row.option_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.option_button.clip_text = true
		row.option_button.focus_mode = Control.FOCUS_ALL
		row.option_button.item_selected.connect(p_on_enum_selected.bind(p_field_key))
		row.container.add_child(row.option_button)
	else:
		row.line_edit = LineEdit.new()
		row.line_edit.name = "Input_%s" % p_field_key.replace(".", "_")
		row.line_edit.placeholder_text = p_placeholder
		row.line_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.line_edit.focus_mode = Control.FOCUS_ALL
		row.line_edit.text_changed.connect(p_on_text_changed.bind(p_field_key))
		row.container.add_child(row.line_edit)

	row.error_label = Label.new()
	row.error_label.name = "Error_%s" % p_field_key.replace(".", "_")
	row.error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	row.error_label.visible = false
	row.container.add_child(row.error_label)

	return row


## Applies theme colors, font sizes, and spacing to a field created by `create_field`.
static func apply_field_theme(p_host: Control, p_row: FieldRow, p_scale: float) -> void:
	var primary_text: Color = EditorThemeHelper.primary_text_color(p_host)
	var muted_text: Color = EditorThemeHelper.muted_text_color(p_host)
	var error_color: Color = EditorThemeHelper.error_color(p_host)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(p_host, p_scale, 0.90)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(p_host, p_scale, 0.78)
	var input_height: float = float(EditorThemeHelper.scaled_int(32.0, p_scale))

	p_row.container.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(5.0, p_scale)
	)
	p_row.header_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, p_scale)
	)

	p_row.title_label.add_theme_color_override(&"font_color", muted_text)
	p_row.title_label.add_theme_font_size_override(&"font_size", compact_font_size)
	p_row.badge_label.add_theme_font_size_override(&"font_size", caption_font_size)

	p_row.reset_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(p_host, p_scale, false, 6.0)
	)
	p_row.reset_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(p_host, p_scale, true, 6.0)
	)
	p_row.reset_button.add_theme_color_override(
			&"font_color",
			EditorThemeHelper.accent_color(p_host)
	)
	p_row.reset_button.add_theme_color_override(&"font_hover_color", primary_text)
	p_row.reset_button.add_theme_font_size_override(&"font_size", caption_font_size)

	p_row.error_label.add_theme_color_override(&"font_color", error_color)
	p_row.error_label.add_theme_font_size_override(&"font_size", caption_font_size)

	if p_row.is_enum:
		p_row.option_button.custom_minimum_size = Vector2(0.0, input_height)
		p_row.option_button.add_theme_font_size_override(&"font_size", compact_font_size)
	else:
		p_row.line_edit.custom_minimum_size = Vector2(0.0, input_height)
		p_row.line_edit.add_theme_font_size_override(&"font_size", compact_font_size)
		p_row.line_edit.add_theme_color_override(&"font_color", primary_text)
		p_row.line_edit.add_theme_color_override(&"font_placeholder_color", muted_text)

	var current_provenance: String = (
			p_row.styled_provenance if not p_row.styled_provenance.is_empty()
			else "default"
	)
	style_provenance_badge(p_host, p_row, current_provenance, p_scale)
	style_input_border(p_host, p_row, p_row.styled_has_error, p_scale)


## Updates the provenance badge label text and semantic pill colors for one field.
static func style_provenance_badge(
		p_host: Control,
		p_row: FieldRow,
		p_provenance: String,
		p_scale: float
) -> void:
	p_row.styled_provenance = p_provenance
	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var muted: Color = EditorThemeHelper.muted_text_color(p_host)
	var accent: Color = EditorThemeHelper.accent_color(p_host)
	var warning: Color = EditorThemeHelper.warning_color(p_host)
	var success: Color = EditorThemeHelper.success_color(p_host)

	var display_text: String = "Default"
	var foreground: Color = muted
	var background: Color = surface.lerp(border, 0.18)
	var outline: Color = border
	match p_provenance:
		"project":
			display_text = "Project"
			foreground = accent
			background = surface.lerp(accent, 0.16)
			outline = surface.lerp(accent, 0.52)
		"user":
			display_text = "User"
			foreground = success
			background = surface.lerp(success, 0.15)
			outline = surface.lerp(success, 0.48)
		"invocation":
			display_text = "Run flag"
			foreground = warning
			background = surface.lerp(warning, 0.16)
			outline = surface.lerp(warning, 0.50)
		"draft":
			display_text = "Modified"
			foreground = warning
			background = surface.lerp(warning, 0.18)
			outline = surface.lerp(warning, 0.58)
		"reset":
			display_text = "Reset"
			foreground = warning
			background = surface.lerp(warning, 0.14)
			outline = surface.lerp(warning, 0.48)
	p_row.badge_label.text = display_text
	p_row.badge_label.add_theme_color_override(&"font_color", foreground)
	p_row.badge_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					background,
					outline,
					p_scale,
					7.0,
					2.0,
					0.0,
					1.0,
					4.0
			)
	)


## Applies normal or error-highlighted border styling to a field's `LineEdit`.
static func style_input_border(
		p_host: Control,
		p_row: FieldRow,
		p_has_error: bool,
		p_scale: float
) -> void:
	p_row.styled_has_error = p_has_error
	if p_row.is_enum or p_row.line_edit == null:
		return
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var accent: Color = EditorThemeHelper.accent_color(p_host)
	var error_color: Color = EditorThemeHelper.error_color(p_host)

	var normal_border: Color = error_color if p_has_error else border
	var focus_border: Color = error_color if p_has_error else accent
	var normal_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			rail_surface,
			normal_border,
			p_scale,
			10.0,
			6.0,
			0.0,
			1.0,
			4.0
	)
	var focus_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			rail_surface,
			focus_border,
			p_scale,
			10.0,
			6.0,
			0.0,
			1.0,
			4.0
	)
	p_row.line_edit.add_theme_stylebox_override(&"normal", normal_style)
	p_row.line_edit.add_theme_stylebox_override(&"focus", focus_style)
	p_row.line_edit.add_theme_stylebox_override(&"read_only", normal_style)
