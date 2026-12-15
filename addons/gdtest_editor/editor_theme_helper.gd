## Theme, color, icon, typography, and scale helpers for native Godot 4.7 editor controls.
@tool
extends RefCounted

## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")

## Fallback dark editor base color when no EditorTheme is attached.
const FALLBACK_BASE_COLOR: Color = Color(0.161, 0.184, 0.224, 1.0)
## Fallback dark surface color for recessed rails and containers.
const FALLBACK_DARK_COLOR: Color = Color(0.118, 0.137, 0.173, 1.0)
## Fallback muted separator/border color.
const FALLBACK_BORDER_COLOR: Color = Color(0.28, 0.33, 0.41, 1.0)
## Fallback editor accent color.
const FALLBACK_ACCENT_COLOR: Color = Color(0.38, 0.68, 1.0, 1.0)
## Fallback primary text color.
const FALLBACK_FONT_COLOR: Color = Color(0.86, 0.90, 0.96, 1.0)
## Fallback secondary/muted text color.
const FALLBACK_MUTED_FONT_COLOR: Color = Color(0.62, 0.69, 0.79, 1.0)
## Fallback error status color.
const FALLBACK_ERROR_COLOR: Color = Color(1.0, 0.47, 0.45, 1.0)
## Fallback warning status color.
const FALLBACK_WARNING_COLOR: Color = Color(0.95, 0.77, 0.47, 1.0)
## Fallback success status color.
const FALLBACK_SUCCESS_COLOR: Color = Color(0.49, 0.89, 0.68, 1.0)


## Returns the active Godot editor scale, or `1.0` when running outside the editor.
static func resolve_editor_scale() -> float:
	if Engine.is_editor_hint() and EditorInterface != null:
		return maxf(0.5, EditorInterface.get_editor_scale())
	return 1.0


## Expands `p_dock`'s bottom split container while saving prior offsets into `p_state`.
static func apply_expanded_bottom_split(
		p_dock: Control,
		p_state: Dictionary[String, Variant],
		p_min_height_logical: float,
		p_height_ratio: float,
		p_min_upper_logical: float
) -> void:
	if not is_instance_valid(p_dock):
		return
	var ui_scale: float = resolve_editor_scale()
	if not bool(p_state.get("applied", false)):
		p_state["saved_min_height"] = p_dock.custom_minimum_size.y
	var saved_minimum_height: float = float(p_state.get("saved_min_height", 0.0))
	p_dock.custom_minimum_size.y = maxf(
			saved_minimum_height,
			float(scaled_int(p_min_height_logical, ui_scale))
	)
	var bottom_split: SplitContainer = find_bottom_split_container(p_dock)
	if bottom_split != null:
		if not bool(p_state.get("has_saved_offset", false)):
			p_state["saved_offset"] = bottom_split.split_offset
			p_state["has_saved_offset"] = true
		var total_height: float = bottom_split.size.y
		if total_height > 0.0:
			var minimum_upper: float = float(scaled_int(p_min_upper_logical, ui_scale))
			var desired_dock_height: float = minf(
					total_height * p_height_ratio,
					maxf(0.0, total_height - minimum_upper)
			)
			bottom_split.split_offset = mini(
					bottom_split.split_offset,
					-roundi(desired_dock_height)
			)
	p_state["applied"] = true


## Restores `p_dock`'s bottom split container height and offset from `p_state`.
static func restore_bottom_split(p_dock: Control, p_state: Dictionary[String, Variant]) -> void:
	if is_instance_valid(p_dock) and bool(p_state.get("applied", false)):
		p_dock.custom_minimum_size.y = float(p_state.get("saved_min_height", 0.0))
	if bool(p_state.get("has_saved_offset", false)):
		var bottom_split: SplitContainer = find_bottom_split_container(p_dock)
		if bottom_split != null:
			bottom_split.split_offset = int(p_state.get("saved_offset", 0))
	p_state["has_saved_offset"] = false
	p_state["saved_offset"] = 0
	p_state["saved_min_height"] = 0.0
	p_state["applied"] = false


## Returns the parent SplitContainer hosting `p_dock`'s EditorBottomPanel, or null.
static func find_bottom_split_container(p_dock: Control) -> SplitContainer:
	if not is_instance_valid(p_dock):
		return null
	var dock_host: Node = p_dock.get_parent()
	if dock_host == null or dock_host.get_class() != "EditorBottomPanel":
		return null
	var parent_split: Node = dock_host.get_parent()
	if parent_split is SplitContainer:
		return parent_split as SplitContainer
	return null


## Scales a logical pixel measurement by `p_scale` and rounds to an integer pixel count.
static func scaled_int(p_pixels: float, p_scale: float) -> int:
	return maxi(1, roundi(p_pixels * maxf(0.5, p_scale)))


## Scales a logical pixel measurement by `p_scale`, allowing zero.
static func scaled_non_negative(p_pixels: float, p_scale: float) -> int:
	return maxi(0, roundi(p_pixels * maxf(0.5, p_scale)))


## Reads a color from the Control's inherited Editor theme with a safe fallback.
static func editor_color(p_control: Control, p_name: StringName, p_fallback: Color) -> Color:
	if p_control != null and p_control.has_theme_color(p_name, &"Editor"):
		return p_control.get_theme_color(p_name, &"Editor")
	return p_fallback


## Reads an icon from the Control's inherited EditorIcons theme type, or null if absent.
static func editor_icon(p_control: Control, p_name: StringName) -> Texture2D:
	if p_control != null and p_control.has_theme_icon(p_name, &"EditorIcons"):
		return p_control.get_theme_icon(p_name, &"EditorIcons")
	return null


## Returns the native Godot TabBar font (matching Inspector / Signals tabs), or null if default.
static func tab_font(p_control: Control) -> Font:
	if p_control == null:
		return null
	if p_control.has_theme_font(&"font", &"TabBar"):
		return p_control.get_theme_font(&"font", &"TabBar")
	if p_control.has_theme_font(&"main", &"EditorFonts"):
		return p_control.get_theme_font(&"main", &"EditorFonts")
	return p_control.get_theme_default_font()


## Returns the native Godot TabBar font size (already editor-scaled inside Godot).
static func tab_font_size(p_control: Control, p_scale: float) -> int:
	if p_control != null and p_control.has_theme_font_size(&"font_size", &"TabBar"):
		var themed_tab_size: int = p_control.get_theme_font_size(&"font_size", &"TabBar")
		if themed_tab_size > 0:
			return themed_tab_size
	return main_font_size(p_control, p_scale)


## Returns the native editor main font size without artificial HiDPI caps.
static func main_font_size(p_control: Control, p_scale: float) -> int:
	if p_control != null:
		if p_control.has_theme_font_size(&"main_size", &"EditorFonts"):
			var editor_main: int = p_control.get_theme_font_size(&"main_size", &"EditorFonts")
			if editor_main > 0:
				return editor_main
		if Engine.is_editor_hint() and p_control.has_theme_font_size(&"font_size", &"Label"):
			var label_size: int = p_control.get_theme_font_size(&"font_size", &"Label")
			if label_size > 0:
				return label_size
	return scaled_int(14.0, p_scale)


## Computes a proportional font size relative to the native editor main font size.
static func relative_font_size(p_control: Control, p_scale: float, p_ratio: float) -> int:
	var base_size: int = main_font_size(p_control, p_scale)
	return maxi(10, roundi(float(base_size) * p_ratio))


## Returns whether the control's active EditorTheme uses a light surface palette.
static func is_light_theme(p_control: Control) -> bool:
	var base: Color = editor_color(p_control, &"base_color", FALLBACK_BASE_COLOR)
	return base.get_luminance() > 0.5


## Computes the main workspace surface color for the current dark or light theme.
static func surface_color(p_control: Control) -> Color:
	return editor_color(p_control, &"base_color", FALLBACK_BASE_COLOR)


## Computes a recessed surface color for left rails and sub-panels.
static func rail_surface_color(p_control: Control) -> Color:
	var base: Color = surface_color(p_control)
	if is_light_theme(p_control):
		return base.darkened(0.05)
	return editor_color(p_control, &"dark_color_3", base.darkened(0.14))


## Computes a slightly elevated strip color for navigation bars and toolbars.
static func header_surface_color(p_control: Control) -> Color:
	var base: Color = surface_color(p_control)
	if is_light_theme(p_control):
		return base.darkened(0.08)
	return base.lightened(0.06)


## Computes a subtle divider/border color that maintains contrast on dark and light themes.
static func border_color(p_control: Control) -> Color:
	var base: Color = surface_color(p_control)
	if is_light_theme(p_control):
		return base.darkened(0.18)
	var contrast: Color = editor_color(p_control, &"contrast_color_1", FALLBACK_BORDER_COLOR)
	return base.lerp(contrast, 0.45)


## Computes the primary foreground text color with strong readability on dark and light themes.
static func primary_text_color(p_control: Control) -> Color:
	return editor_color(p_control, &"font_color", FALLBACK_FONT_COLOR)


## Computes a secondary muted text color that remains legible on dark and light themes.
static func muted_text_color(p_control: Control) -> Color:
	var primary: Color = primary_text_color(p_control)
	var fallback_muted: Color = Color(primary.r, primary.g, primary.b, 0.68)
	return editor_color(p_control, &"readonly_font_color", fallback_muted)


## Computes the editor accent color.
static func accent_color(p_control: Control) -> Color:
	return editor_color(p_control, &"accent_color", FALLBACK_ACCENT_COLOR)


## Computes the editor error status color.
static func error_color(p_control: Control) -> Color:
	return editor_color(p_control, &"error_color", FALLBACK_ERROR_COLOR)


## Computes the editor warning status color.
static func warning_color(p_control: Control) -> Color:
	return editor_color(p_control, &"warning_color", FALLBACK_WARNING_COLOR)


## Computes the editor success status color.
static func success_color(p_control: Control) -> Color:
	return editor_color(p_control, &"success_color", FALLBACK_SUCCESS_COLOR)


## Creates a flat panel StyleBox with explicit padding and optional edge borders.
static func make_panel_style(
		p_background: Color,
		p_border: Color,
		p_scale: float,
		p_padding_horizontal: float = 12.0,
		p_padding_vertical: float = 8.0,
		p_border_bottom: float = 0.0,
		p_border_all: float = 0.0,
		p_corner_radius: float = 0.0
) -> StyleBoxFlat:
	var style: StyleBoxFlat = StyleBoxFlat.new()
	style.bg_color = p_background
	style.border_color = p_border
	var radius: int = scaled_non_negative(p_corner_radius, p_scale)
	style.corner_radius_top_left = radius
	style.corner_radius_top_right = radius
	style.corner_radius_bottom_left = radius
	style.corner_radius_bottom_right = radius
	if p_border_all > 0.0:
		var all_width: int = scaled_int(p_border_all, p_scale)
		style.border_width_left = all_width
		style.border_width_top = all_width
		style.border_width_right = all_width
		style.border_width_bottom = all_width
	if p_border_bottom > 0.0:
		style.border_width_bottom = scaled_int(p_border_bottom, p_scale)
	var horizontal_margin: int = scaled_non_negative(p_padding_horizontal, p_scale)
	var vertical_margin: int = scaled_non_negative(p_padding_vertical, p_scale)
	style.content_margin_left = horizontal_margin
	style.content_margin_right = horizontal_margin
	style.content_margin_top = vertical_margin
	style.content_margin_bottom = vertical_margin
	return style


## Creates a top navigation tab button StyleBox with active bottom accent underline when selected.
static func make_nav_tab_style(
		p_control: Control,
		p_active: bool,
		p_hovered: bool,
		p_scale: float
) -> StyleBoxFlat:
	var background: Color = Color(0.0, 0.0, 0.0, 0.0)
	if p_active:
		background = surface_color(p_control)
	elif p_hovered:
		background = header_surface_color(p_control).lerp(primary_text_color(p_control), 0.08)
	var style: StyleBoxFlat = StyleBoxFlat.new()
	style.bg_color = background
	style.border_color = accent_color(p_control) if p_active else Color(0.0, 0.0, 0.0, 0.0)
	style.border_width_bottom = scaled_int(2.0, p_scale) if p_active else 0
	var top_radius: int = scaled_non_negative(4.0, p_scale)
	style.corner_radius_top_left = top_radius
	style.corner_radius_top_right = top_radius
	var horizontal_padding: int = scaled_int(10.0, p_scale)
	style.content_margin_left = horizontal_padding
	style.content_margin_right = horizontal_padding
	style.content_margin_top = scaled_int(6.0, p_scale)
	style.content_margin_bottom = scaled_int(6.0, p_scale)
	return style


## Creates a subtle bordered pill badge Control with label for status indicators.
static func make_pill_badge(
		p_host: Control,
		p_text: String,
		p_accent: Color,
		p_scale: float
) -> PanelContainer:
	var badge: PanelContainer = PanelContainer.new()
	var surface: Color = surface_color(p_host)
	badge.add_theme_stylebox_override(
			&"panel",
			make_badge_style(surface.lerp(p_accent, 0.16), surface.lerp(p_accent, 0.52), p_scale)
	)
	var label: Label = Label.new()
	label.text = p_text
	label.add_theme_color_override(&"font_color", p_accent)
	label.add_theme_font_size_override(&"font_size", relative_font_size(p_host, p_scale, 0.82))
	badge.add_child(label)
	return badge


## Applies outline button styleboxes (`normal`, `pressed`, `hover`) to `p_button`.
static func apply_outline_button_styles(
		p_host: Control,
		p_button: Button,
		p_scale: float,
		p_active: bool = false
) -> void:
	var normal: StyleBoxFlat = make_outline_button_style(p_host, p_scale, p_active, false)
	var hover: StyleBoxFlat = make_outline_button_style(p_host, p_scale, p_active, true)
	p_button.add_theme_stylebox_override(&"normal", normal)
	p_button.add_theme_stylebox_override(&"pressed", normal)
	p_button.add_theme_stylebox_override(&"hover", hover)


## Creates a subtle bordered pill badge StyleBox for status indicators.
static func make_badge_style(p_background: Color, p_border: Color, p_scale: float) -> StyleBoxFlat:
	return make_panel_style(p_background, p_border, p_scale, 8.0, 3.0, 0.0, 1.0, 4.0)


## Returns the native editor monospace code font, or default font when unavailable.
static func code_font(p_control: Control) -> Font:
	if p_control == null:
		return null
	if p_control.has_theme_font(&"source", &"EditorFonts"):
		return p_control.get_theme_font(&"source", &"EditorFonts")
	return p_control.get_theme_default_font()


## Returns the native editor bold font, or default font when unavailable.
static func bold_font(p_control: Control) -> Font:
	if p_control == null:
		return null
	if p_control.has_theme_font(&"bold", &"EditorFonts"):
		return p_control.get_theme_font(&"bold", &"EditorFonts")
	return p_control.get_theme_default_font()


## Creates a high-contrast accent-filled primary button StyleBox for the `Run all` action.
static func make_primary_button_style(
		p_control: Control,
		p_scale: float,
		p_hovered: bool = false,
		p_disabled: bool = false
) -> StyleBoxFlat:
	var accent: Color = accent_color(p_control)
	var fill: Color = accent.lightened(0.14) if p_hovered else accent
	if p_disabled:
		fill = surface_color(p_control).lerp(accent, 0.25)
	return make_panel_style(fill, fill, p_scale, 12.0, 5.0, 0.0, 0.0, 4.0)


## Computes high-contrast foreground text/icon color for primary accent buttons.
static func primary_button_foreground(p_control: Control) -> Color:
	var accent: Color = accent_color(p_control)
	if accent.get_luminance() > 0.42:
		return Color(0.08, 0.13, 0.20, 1.0)
	return Color(0.96, 0.98, 1.0, 1.0)


## Creates a subtle bordered outline button StyleBox for `Stop`, `Failed only`, and `Run test`.
static func make_outline_button_style(
		p_control: Control,
		p_scale: float,
		p_active: bool = false,
		p_hovered: bool = false
) -> StyleBoxFlat:
	var surface: Color = surface_color(p_control)
	var accent: Color = accent_color(p_control)
	var border: Color = border_color(p_control)
	var background: Color = Color(0.0, 0.0, 0.0, 0.0)
	var outline: Color = border.lightened(0.10)
	if p_active:
		background = surface.lerp(accent, 0.26)
		outline = surface.lerp(accent, 0.65)
	elif p_hovered:
		background = surface.lerp(primary_text_color(p_control), 0.10)
		outline = border.lightened(0.22)
	return make_panel_style(background, outline, p_scale, 10.0, 4.0, 0.0, 1.0, 4.0)


## Creates a flat toolbar or inline link button StyleBox with hover highlight.
static func make_flat_button_style(
		p_control: Control,
		p_scale: float,
		p_hovered: bool = false,
		p_padding_horizontal: float = 8.0
) -> StyleBoxFlat:
	var background: Color = Color(0.0, 0.0, 0.0, 0.0)
	if p_hovered:
		background = surface_color(p_control).lerp(primary_text_color(p_control), 0.10)
	return make_panel_style(
			background,
			Color(0.0, 0.0, 0.0, 0.0),
			p_scale,
			p_padding_horizontal,
			4.0,
			0.0,
			0.0,
			4.0
	)


## Returns the semantic theme color for a test case status string.
static func status_color(p_control: Control, p_status: String) -> Color:
	match p_status:
		"pass":
			return success_color(p_control)
		"fail", "error":
			return error_color(p_control)
		"skip", "todo", "void", "canceled", "stale":
			return warning_color(p_control)
		"pending":
			return accent_color(p_control)
	return muted_text_color(p_control)


## Returns the native EditorIcons icon name for the Tests dock tab given bridge run state.
static func dock_tab_icon_name(
		p_runtime_healthy: bool,
		p_cli_diagnosis_visible: bool,
		p_run_state: int
) -> StringName:
	if not p_runtime_healthy or p_cli_diagnosis_visible:
		return &"StatusWarning"
	if p_run_state == JsonlStreamParser.BridgeState.RUNNING:
		return &"Play"
	if (
			p_run_state == JsonlStreamParser.BridgeState.FAILED
			or p_run_state == JsonlStreamParser.BridgeState.ERROR
			or p_run_state == JsonlStreamParser.BridgeState.INCOMPLETE
	):
		return &"StatusError"
	if (
			p_run_state == JsonlStreamParser.BridgeState.STRICT_FAILED
			or p_run_state == JsonlStreamParser.BridgeState.STALE
			or p_run_state == JsonlStreamParser.BridgeState.CANCELED
	):
		return &"StatusWarning"
	return &"StatusSuccess"


## Returns the native Godot EditorIcons name for a test case status string.
static func status_icon_name(p_status: String) -> StringName:
	match p_status:
		"pass":
			return &"StatusSuccess"
		"fail", "error":
			return &"StatusError"
		"skip":
			return &"Forward"
		"todo":
			return &"Edit"
		"void", "stale":
			return &"StatusWarning"
		"canceled":
			return &"Stop"
		"pending":
			return &"Timer"
	return &"GuiRadioUnchecked"


## Returns a clear human-readable label for a test case status string.
static func status_display_name(p_status: String) -> String:
	match p_status:
		"pass":
			return "Passed"
		"fail":
			return "Failed"
		"skip":
			return "Skipped"
		"todo":
			return "Todo"
		"void":
			return "Void"
		"error":
			return "Error"
		"canceled":
			return "Canceled"
		"stale":
			return "Stale"
		"pending":
			return "Pending"
	return "Not run"


## Estimates unclipped horizontal width required by workspace navigation tabs and Restore button.
static func estimate_navigation_bar_width(
		p_control: Control,
		p_tab_buttons: Array[Button],
		p_restore_button: Button,
		p_scale: float
) -> float:
	var estimated_width: float = 0.0
	var navigation_font: Font = tab_font(p_control)
	var navigation_font_size: int = tab_font_size(p_control, p_scale)
	var tab_padding: float = float(scaled_int(22.0, p_scale))
	var gap_width: float = float(scaled_int(4.0, p_scale))
	for tab_button: Button in p_tab_buttons:
		var text_width: float = navigation_font.get_string_size(
				tab_button.text,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1.0,
				navigation_font_size
		).x if navigation_font != null else float(
				tab_button.text.length() * navigation_font_size
		) * 0.6
		estimated_width += text_width + tab_padding + gap_width
	var restore_text_width: float = navigation_font.get_string_size(
			p_restore_button.text,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			main_font_size(p_control, p_scale)
	).x if navigation_font != null else 100.0
	return estimated_width + restore_text_width + float(scaled_int(60.0, p_scale))


## Applies primary Run or outline Stop button styling to `p_button`.
static func apply_primary_or_stop_button_theme(
		p_button: Button,
		p_owner: Control,
		p_scale: float,
		p_is_running: bool,
		p_button_height: float,
		p_font_size: int
) -> void:
	p_button.icon = editor_icon(p_owner, &"Stop" if p_is_running else &"Play")
	p_button.custom_minimum_size = Vector2(0.0, p_button_height)
	p_button.add_theme_font_size_override(&"font_size", p_font_size)
	if p_is_running:
		var stop_normal: StyleBoxFlat = make_outline_button_style(p_owner, p_scale, false, false)
		var stop_hover: StyleBoxFlat = make_outline_button_style(p_owner, p_scale, false, true)
		p_button.add_theme_stylebox_override(&"normal", stop_normal)
		p_button.add_theme_stylebox_override(&"hover", stop_hover)
		p_button.add_theme_stylebox_override(&"pressed", stop_normal)
		p_button.add_theme_stylebox_override(&"disabled", stop_normal)
		var primary_text: Color = primary_text_color(p_owner)
		p_button.add_theme_color_override(&"font_color", primary_text)
		p_button.add_theme_color_override(&"font_hover_color", primary_text)
		p_button.add_theme_color_override(&"icon_normal_color", error_color(p_owner))
		p_button.add_theme_color_override(&"icon_hover_color", error_color(p_owner))
		return
	var primary_normal: StyleBoxFlat = make_primary_button_style(p_owner, p_scale, false, false)
	var primary_hover: StyleBoxFlat = make_primary_button_style(p_owner, p_scale, true, false)
	var primary_disabled: StyleBoxFlat = make_primary_button_style(p_owner, p_scale, false, true)
	var foreground: Color = primary_button_foreground(p_owner)
	p_button.add_theme_stylebox_override(&"normal", primary_normal)
	p_button.add_theme_stylebox_override(&"hover", primary_hover)
	p_button.add_theme_stylebox_override(&"pressed", primary_normal)
	p_button.add_theme_stylebox_override(&"disabled", primary_disabled)
	p_button.add_theme_color_override(&"font_color", foreground)
	p_button.add_theme_color_override(&"font_hover_color", foreground)
	p_button.add_theme_color_override(&"font_pressed_color", foreground)
	p_button.add_theme_color_override(&"icon_normal_color", foreground)
	p_button.add_theme_color_override(&"icon_hover_color", foreground)


## Applies flat secondary toolbar button styling and icon tinting to `p_button`.
static func apply_secondary_toolbar_button_theme(
		p_button: Button,
		p_owner: Control,
		p_scale: float,
		p_icon_name: StringName,
		p_icon_tint: Color,
		p_button_height: float,
		p_font_size: int
) -> void:
	p_button.icon = editor_icon(p_owner, p_icon_name)
	p_button.custom_minimum_size = Vector2(0.0, p_button_height)
	p_button.add_theme_font_size_override(&"font_size", p_font_size)
	var flat_normal: StyleBoxFlat = make_flat_button_style(p_owner, p_scale, false)
	var flat_hover: StyleBoxFlat = make_flat_button_style(p_owner, p_scale, true)
	p_button.add_theme_stylebox_override(&"normal", flat_normal)
	p_button.add_theme_stylebox_override(&"pressed", flat_hover)
	p_button.add_theme_stylebox_override(&"hover", flat_hover)
	p_button.add_theme_stylebox_override(&"disabled", flat_normal)
	p_button.add_theme_color_override(&"icon_normal_color", p_icon_tint)
	p_button.add_theme_color_override(&"icon_hover_color", p_icon_tint)
