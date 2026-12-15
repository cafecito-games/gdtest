## Pure UI row and tag pill builders for the expanded Explorer test cases table.
@tool
extends RefCounted

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")


## Builds a suite group header row with collapse toggle, filter link, file path, and `Run shown`.
static func build_suite_header_row(
		p_host: Control,
		p_ui_scale: float,
		p_group: Dictionary[String, Variant],
		p_collapsed: bool,
		p_can_run_shown: bool,
		p_callbacks: Dictionary[String, Callable],
		p_suite_run_buttons: Dictionary[String, Button]
) -> PanelContainer:
	var suite_id: String = str(p_group["suite_id"])
	var suite_display: String = str(p_group["suite_display"])
	var file_path: String = str(p_group["file"])
	var shown_count: int = p_group["cases"].size()
	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var accent: Color = EditorThemeHelper.accent_color(p_host)
	var muted_text: Color = EditorThemeHelper.muted_text_color(p_host)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.94)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.84)

	var panel: PanelContainer = PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface,
					border.darkened(0.15),
					p_ui_scale,
					10.0,
					7.0,
					1.0
			)
	)
	panel.gui_input.connect((p_callbacks["header_gui_input"] as Callable).bind(suite_id))

	var row: HBoxContainer = HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(8.0, p_ui_scale))
	panel.add_child(row)

	var collapse_button: Button = Button.new()
	collapse_button.text = "▸" if p_collapsed else "▾"
	collapse_button.flat = true
	collapse_button.add_theme_color_override(&"font_color", muted_text)
	collapse_button.add_theme_font_size_override(&"font_size", caption_font_size)
	collapse_button.pressed.connect((p_callbacks["collapse_toggled"] as Callable).bind(suite_id))
	row.add_child(collapse_button)

	var suite_button: Button = Button.new()
	suite_button.text = suite_display
	suite_button.clip_text = true
	suite_button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	suite_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	suite_button.size_flags_stretch_ratio = 1.5
	suite_button.flat = true
	suite_button.tooltip_text = "%s (%s) — click to filter, right-click for suite run actions" % [
		suite_display,
		file_path,
	]
	suite_button.add_theme_color_override(&"font_color", accent)
	suite_button.add_theme_color_override(&"font_hover_color", accent.lightened(0.18))
	suite_button.add_theme_font_size_override(&"font_size", compact_font_size)
	apply_flat_styles(p_host, p_ui_scale, suite_button, 2.0)
	suite_button.pressed.connect((p_callbacks["suite_selected"] as Callable).bind(suite_id))
	suite_button.gui_input.connect((p_callbacks["header_gui_input"] as Callable).bind(suite_id))
	row.add_child(suite_button)

	var file_label: Label = Label.new()
	file_label.text = file_path
	file_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	file_label.clip_text = true
	file_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	file_label.add_theme_color_override(&"font_color", muted_text)
	file_label.add_theme_font_size_override(&"font_size", caption_font_size)
	row.add_child(file_label)

	var run_shown_button: Button = Button.new()
	run_shown_button.name = "RunShownButton_%s" % suite_id.replace("/", "_").replace("::", "__")
	run_shown_button.text = "▷ Run shown"
	run_shown_button.disabled = not p_can_run_shown or shown_count == 0
	run_shown_button.tooltip_text = (
			"Run the %d visible matching test(s) in this suite."
			% shown_count
	)
	run_shown_button.add_theme_color_override(&"font_color", accent)
	run_shown_button.add_theme_color_override(&"font_hover_color", accent.lightened(0.16))
	run_shown_button.add_theme_font_size_override(&"font_size", compact_font_size)
	apply_flat_styles(p_host, p_ui_scale, run_shown_button, 6.0)
	run_shown_button.pressed.connect((p_callbacks["run_subset"] as Callable).bind(suite_id))
	row.add_child(run_shown_button)
	p_suite_run_buttons[suite_id] = run_shown_button
	return panel


## Builds one case row with status, title, tag pills, duration, and run button.
static func build_case_row(
		p_host: Control,
		p_ui_scale: float,
		p_case_row: Dictionary[String, Variant],
		p_filter_model: ExplorerFilterModel,
		p_selected_case_id: String,
		p_can_execute: bool,
		p_show_suite_inline: bool,
		p_callbacks: Dictionary[String, Callable],
		p_case_run_buttons: Dictionary[String, Button]
) -> PanelContainer:
	var case_id: String = str(p_case_row.get("id", ""))
	var case_name: String = str(p_case_row.get("name", case_id))
	var suite_display: String = str(p_case_row.get("suite_display", ""))
	var status: String = str(p_case_row.get("status", "unrun"))
	var is_prior: bool = bool(p_case_row.get("is_prior", false))
	var duration_ns: int = int(p_case_row.get("duration_ns", 0))
	var is_selected: bool = case_id == p_selected_case_id

	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var primary_text: Color = EditorThemeHelper.primary_text_color(p_host)
	var muted_text: Color = EditorThemeHelper.muted_text_color(p_host)
	var accent: Color = EditorThemeHelper.accent_color(p_host)
	var status_color: Color = EditorThemeHelper.status_color(p_host, status)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.92)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.80)
	var code_font: Font = EditorThemeHelper.code_font(p_host)

	var panel: PanelContainer = PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(accent, 0.14) if is_selected else surface,
					border.darkened(0.22),
					p_ui_scale,
					12.0,
					7.0,
					1.0
			)
	)
	panel.gui_input.connect((p_callbacks["case_gui_input"] as Callable).bind(p_case_row))

	var row: HBoxContainer = HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(12.0, p_ui_scale))
	panel.add_child(row)

	var test_column: HBoxContainer = HBoxContainer.new()
	test_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	test_column.size_flags_stretch_ratio = 0.50
	test_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, p_ui_scale)
	)
	row.add_child(test_column)

	if not p_show_suite_inline:
		var indent_spacer: Control = Control.new()
		indent_spacer.custom_minimum_size = Vector2(
				float(EditorThemeHelper.scaled_int(10.0, p_ui_scale)),
				0.0
		)
		test_column.add_child(indent_spacer)

	var status_label: Label = Label.new()
	status_label.text = status_glyph(status)
	status_label.tooltip_text = EditorThemeHelper.status_display_name(status)
	status_label.add_theme_color_override(
			&"font_color",
			status_color.darkened(0.22) if is_prior else status_color
	)
	status_label.add_theme_font_size_override(&"font_size", compact_font_size)
	test_column.add_child(status_label)

	var name_label: Label = Label.new()
	name_label.text = case_name
	name_label.size_flags_horizontal = (
			Control.SIZE_SHRINK_BEGIN if p_show_suite_inline
			else Control.SIZE_EXPAND_FILL
	)
	name_label.clip_text = not p_show_suite_inline
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.add_theme_color_override(&"font_color", muted_text if is_prior else primary_text)
	name_label.add_theme_font_size_override(&"font_size", compact_font_size)
	test_column.add_child(name_label)

	if p_show_suite_inline and not suite_display.is_empty():
		var inline_suite_label: Label = Label.new()
		inline_suite_label.text = suite_display
		inline_suite_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		inline_suite_label.clip_text = true
		inline_suite_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		inline_suite_label.add_theme_color_override(&"font_color", muted_text)
		inline_suite_label.add_theme_font_size_override(&"font_size", caption_font_size)
		test_column.add_child(inline_suite_label)

	var tags_column: HFlowContainer = HFlowContainer.new()
	tags_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tags_column.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	tags_column.size_flags_stretch_ratio = 0.30
	tags_column.add_theme_constant_override(
			&"h_separation",
			EditorThemeHelper.scaled_int(5.0, p_ui_scale)
	)
	tags_column.add_theme_constant_override(
			&"v_separation",
			EditorThemeHelper.scaled_int(3.0, p_ui_scale)
	)
	var inherited_origins: Dictionary[String, Variant] = Framing.to_string_dict(
			p_case_row.get("inherited_tag_origins")
	)
	for tag_variant: Variant in Framing.array_field(p_case_row, "tags"):
		var tag_name: String = str(tag_variant).strip_edges()
		if tag_name.is_empty():
			continue
		var is_included: bool = p_filter_model.get_tag_state(
				tag_name
		) == ExplorerFilterModel.TagState.INCLUDE
		tags_column.add_child(
				build_tag_pill(
						p_host,
						p_ui_scale,
						tag_name,
						is_included,
						str(inherited_origins.get(tag_name, ""))
				)
		)
	row.add_child(tags_column)

	var duration_label: Label = Label.new()
	duration_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	duration_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	duration_label.size_flags_stretch_ratio = 0.14
	duration_label.text = format_case_duration(status, duration_ns)
	duration_label.add_theme_color_override(
			&"font_color",
			status_color if status == "skip" else muted_text if duration_ns <= 0 else primary_text
	)
	duration_label.add_theme_font_size_override(&"font_size", caption_font_size)
	if code_font != null:
		duration_label.add_theme_font_override(&"font", code_font)
	row.add_child(duration_label)

	var run_button: Button = Button.new()
	run_button.name = "RunCaseButton_%s" % case_id.replace("/", "_").replace("::", "__")
	run_button.text = "▷"
	run_button.disabled = not p_can_execute
	run_button.tooltip_text = "Run test '%s'" % case_name
	run_button.custom_minimum_size = Vector2(
			float(EditorThemeHelper.scaled_int(32.0, p_ui_scale)),
			float(EditorThemeHelper.scaled_int(24.0, p_ui_scale))
	)
	run_button.add_theme_color_override(&"font_color", muted_text)
	run_button.add_theme_color_override(&"font_hover_color", primary_text)
	run_button.add_theme_font_size_override(&"font_size", compact_font_size)
	apply_flat_styles(p_host, p_ui_scale, run_button, 4.0)
	run_button.pressed.connect((p_callbacks["run_case"] as Callable).bind(case_id))
	row.add_child(run_button)
	p_case_run_buttons[case_id] = run_button
	return panel


## Builds one tag pill badge distinguishing active included tags, direct tags, and inherited tags.
static func build_tag_pill(
		p_host: Control,
		p_ui_scale: float,
		p_tag_name: String,
		p_is_included: bool,
		p_inherited_origin: String
) -> PanelContainer:
	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var accent: Color = EditorThemeHelper.accent_color(p_host)
	var primary_text: Color = EditorThemeHelper.primary_text_color(p_host)
	var muted_text: Color = EditorThemeHelper.muted_text_color(p_host)
	var is_inherited: bool = not p_inherited_origin.is_empty()

	var pill_background: Color = surface.lerp(
			accent,
			0.28
	) if p_is_included else surface.lerp(
			primary_text,
			0.06
	) if is_inherited else surface.lerp(primary_text, 0.11)
	var pill_border: Color = surface.lerp(
			accent,
			0.60
	) if p_is_included else border.lightened(0.08) if is_inherited else Color(0.0, 0.0, 0.0, 0.0)
	var pill_text_color: Color = accent if p_is_included else muted_text.lerp(
			primary_text,
			0.45
	) if is_inherited else primary_text.lerp(accent, 0.25)

	var pill: PanelContainer = PanelContainer.new()
	pill.tooltip_text = (
			"Inherited tag from %s" % p_inherited_origin if is_inherited
			else "Direct tag on case"
	)
	pill.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					pill_background,
					pill_border,
					p_ui_scale,
					7.0,
					2.0,
					0.0,
					1.0 if is_inherited or p_is_included else 0.0,
					4.0
			)
	)
	var label: Label = Label.new()
	label.text = p_tag_name
	label.add_theme_color_override(&"font_color", pill_text_color)
	label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.78)
	)
	pill.add_child(label)
	return pill


## Applies flat hover button StyleBoxes to `p_button`.
static func apply_flat_styles(
		p_host: Control,
		p_ui_scale: float,
		p_button: Button,
		p_padding: float
) -> void:
	p_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(p_host, p_ui_scale, false, p_padding)
	)
	p_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(p_host, p_ui_scale, true, p_padding)
	)


## Returns the compact status glyph for one test case status string.
static func status_glyph(p_status: String) -> String:
	match p_status:
		"pass":
			return "✓"
		"fail", "error":
			return "×"
		"skip":
			return "–"
		"todo":
			return "…"
		"pending":
			return "◌"
	return "○"


## Formats one case's duration or skipped indicator for the Duration column.
static func format_case_duration(p_status: String, p_duration_ns: int) -> String:
	if p_status == "skip":
		return "Skipped"
	if p_duration_ns <= 0:
		return "—"
	var milliseconds: float = float(p_duration_ns) / 1000000.0
	if milliseconds < 1.0:
		return "<1 ms"
	if milliseconds < 1000.0:
		return "%d ms" % roundi(milliseconds)
	return "%.2f s" % (milliseconds / 1000.0)
