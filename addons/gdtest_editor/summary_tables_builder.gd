## Pure native UI builders for Summary KPI strip, proportional bars, and timing/result tables.
@tool
extends RefCounted

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Pure formatting and timing projection helpers for run history.
const RunHistoryFormatter = preload("res://addons/gdtest_editor/run_history_formatter.gd")


## Builds one KPI cell (`Label` caption above large bold metric value).
static func build_kpi_item(
		p_host: Control,
		p_ui_scale: float,
		p_node_name: String,
		p_label_text: String,
		p_value_text: String,
		p_value_color: Color
) -> VBoxContainer:
	var muted_text: Color = EditorThemeHelper.muted_text_color(p_host)
	var label_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.88)
	var value_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 1.72)
	var bold_font: Font = EditorThemeHelper.bold_font(p_host)

	var cell: VBoxContainer = VBoxContainer.new()
	cell.name = p_node_name
	cell.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(4.0, p_ui_scale))

	var caption: Label = Label.new()
	caption.name = "%sCaption" % p_node_name
	caption.text = p_label_text
	caption.add_theme_color_override(&"font_color", muted_text)
	caption.add_theme_font_size_override(&"font_size", label_size)
	cell.add_child(caption)

	var value: Label = Label.new()
	value.name = "%sValue" % p_node_name
	value.text = p_value_text
	value.add_theme_color_override(&"font_color", p_value_color)
	value.add_theme_font_size_override(&"font_size", value_size)
	if bold_font != null:
		value.add_theme_font_override(&"font", bold_font)
	cell.add_child(value)
	return cell


## Builds the proportional outcome bar across passed, failed, skipped, and unfinished cases.
static func build_proportional_outcome_bar(
		p_host: Control,
		p_ui_scale: float,
		p_run: Dictionary[String, Variant]
) -> PanelContainer:
	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var track_color: Color = surface.lerp(border, 0.55)
	var bar_height: float = float(EditorThemeHelper.scaled_int(6.0, p_ui_scale))

	var track: PanelContainer = PanelContainer.new()
	track.name = "OutcomeProportionalBar"
	track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	track.custom_minimum_size = Vector2(0.0, bar_height)
	track.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	track.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					track_color,
					track_color,
					p_ui_scale,
					0.0,
					0.0,
					0.0,
					0.0,
					3.0
			)
	)

	var passed: int = int(p_run.get("passed", 0))
	var failed_total: int = int(p_run.get("failed", 0)) + int(p_run.get("errored", 0))
	var warning_total: int = int(
			p_run.get("skipped", 0)
	) + int(p_run.get("todo", 0)) + int(p_run.get("void", 0))
	var unfinished_total: int = int(
			p_run.get("canceled", 0)
	) + int(p_run.get("stale_cases", 0)) + int(p_run.get("not_executed", 0))
	var total: int = passed + failed_total + warning_total + unfinished_total
	if total <= 0:
		return track

	var row: HBoxContainer = HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override(&"separation", 0)
	track.add_child(row)

	var segments: Array[Array] = [
		[passed, EditorThemeHelper.success_color(p_host)],
		[failed_total, EditorThemeHelper.error_color(p_host)],
		[warning_total, EditorThemeHelper.warning_color(p_host)],
		[unfinished_total, EditorThemeHelper.muted_text_color(p_host)],
	]
	for segment_variant: Variant in segments:
		var segment: Array[Variant] = Framing.to_variant_array(segment_variant)
		var count: int = int(segment[0])
		if count <= 0:
			continue
		var rect: ColorRect = ColorRect.new()
		rect.color = segment[1] as Color
		rect.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		rect.size_flags_vertical = Control.SIZE_EXPAND_FILL
		rect.size_flags_stretch_ratio = float(count)
		rect.custom_minimum_size = Vector2(0.0, bar_height)
		row.add_child(rect)
	return track


## Builds a recessed table header row with weighted column titles.
static func build_table_header(
		p_host: Control,
		p_ui_scale: float,
		p_columns: Array[Array]
) -> PanelContainer:
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var muted_text: Color = EditorThemeHelper.muted_text_color(p_host)
	var caption_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.84)

	var panel: PanelContainer = PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border.darkened(0.10),
					p_ui_scale,
					12.0,
					8.0,
					1.0
			)
	)
	var row: HBoxContainer = HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, p_ui_scale))
	panel.add_child(row)

	for column_variant: Variant in p_columns:
		var column: Array[Variant] = Framing.to_variant_array(column_variant)
		var title_label: Label = Label.new()
		title_label.text = str(column[0])
		title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		title_label.size_flags_stretch_ratio = float(column[1])
		if bool(column[2]):
			title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		title_label.add_theme_color_override(&"font_color", muted_text)
		title_label.add_theme_font_size_override(&"font_size", caption_size)
		row.add_child(title_label)
	return panel


## Builds one clickable row in the `Slowest tests` table with a proportional duration bar.
static func build_slowest_case_row(
		p_host: Control,
		p_ui_scale: float,
		p_case_entry: Dictionary[String, Variant],
		p_max_duration_ns: int,
		p_selected: bool,
		p_on_clicked: Callable
) -> PanelContainer:
	var case_id: String = str(p_case_entry.get("id", ""))
	var case_name: String = str(p_case_entry.get("name", case_id))
	var duration_ns: int = int(p_case_entry.get("duration_ns", 0))
	var ratio: float = clampf(float(duration_ns) / float(maxi(1, p_max_duration_ns)), 0.02, 1.0)
	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var accent: Color = EditorThemeHelper.accent_color(p_host)
	var primary_text: Color = EditorThemeHelper.primary_text_color(p_host)
	var body_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.94)
	var code_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.88)
	var code_font: Font = EditorThemeHelper.code_font(p_host)

	var panel: PanelContainer = PanelContainer.new()
	panel.name = "SlowestRow_%s" % case_id.replace("/", "_").replace("::", "__")
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(accent, 0.14) if p_selected else surface,
					border.darkened(0.20),
					p_ui_scale,
					12.0,
					10.0,
					1.0
			)
	)
	panel.gui_input.connect(
			func(p_event: InputEvent) -> void:
				if p_event is InputEventMouseButton:
					var mouse_event: InputEventMouseButton = p_event as InputEventMouseButton
					if mouse_event.button_index == MOUSE_BUTTON_LEFT and mouse_event.pressed:
						p_on_clicked.call(case_id)
	)

	var row: HBoxContainer = HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(14.0, p_ui_scale))
	panel.add_child(row)

	var left_column: VBoxContainer = VBoxContainer.new()
	left_column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	left_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_column.size_flags_stretch_ratio = 0.78
	left_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, p_ui_scale)
	)
	row.add_child(left_column)

	var name_label: Label = Label.new()
	name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_label.text = case_name
	name_label.clip_text = true
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.add_theme_color_override(&"font_color", primary_text)
	name_label.add_theme_font_size_override(&"font_size", body_size)
	left_column.add_child(name_label)

	var bar_height: float = float(EditorThemeHelper.scaled_int(4.0, p_ui_scale))
	var bar_track: PanelContainer = PanelContainer.new()
	bar_track.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar_track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar_track.custom_minimum_size = Vector2(0.0, bar_height)
	bar_track.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	bar_track.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(border, 0.50),
					surface.lerp(border, 0.50),
					p_ui_scale,
					0.0,
					0.0,
					0.0,
					0.0,
					2.0
			)
	)
	left_column.add_child(bar_track)

	var bar_row: HBoxContainer = HBoxContainer.new()
	bar_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	bar_row.add_theme_constant_override(&"separation", 0)
	bar_track.add_child(bar_row)

	var fill_rect: ColorRect = ColorRect.new()
	fill_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fill_rect.color = accent
	fill_rect.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	fill_rect.size_flags_vertical = Control.SIZE_EXPAND_FILL
	fill_rect.size_flags_stretch_ratio = ratio
	fill_rect.custom_minimum_size = Vector2(0.0, bar_height)
	bar_row.add_child(fill_rect)

	if ratio < 1.0:
		var empty_spacer: Control = Control.new()
		empty_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		empty_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		empty_spacer.size_flags_stretch_ratio = maxf(0.001, 1.0 - ratio)
		bar_row.add_child(empty_spacer)

	var duration_label: Label = Label.new()
	duration_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	duration_label.text = RunHistoryFormatter.format_precise_duration_ns(duration_ns)
	duration_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	duration_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	duration_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	duration_label.size_flags_stretch_ratio = 0.22
	duration_label.add_theme_color_override(&"font_color", primary_text)
	duration_label.add_theme_font_size_override(&"font_size", code_size)
	if code_font != null:
		duration_label.add_theme_font_override(&"font", code_font)
	row.add_child(duration_label)
	return panel


## Builds one row in the `Time by phase` table (`Phase | Elapsed`).
static func build_phase_row(
		p_host: Control,
		p_ui_scale: float,
		p_phase: Dictionary[String, Variant]
) -> PanelContainer:
	var label_text: String = str(p_phase.get("label", "Phase"))
	var duration_ns: int = int(p_phase.get("duration_ns", -1))
	var overlapping: bool = bool(p_phase.get("overlapping", false))
	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var primary_text: Color = EditorThemeHelper.primary_text_color(p_host)
	var muted_text: Color = EditorThemeHelper.muted_text_color(p_host)
	var body_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.94)
	var code_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.88)
	var code_font: Font = EditorThemeHelper.code_font(p_host)

	var panel: PanelContainer = PanelContainer.new()
	panel.name = "PhaseRow_%s" % str(p_phase.get("key", "phase"))
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface,
					border.darkened(0.20),
					p_ui_scale,
					12.0,
					10.0,
					1.0
			)
	)
	var row: HBoxContainer = HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, p_ui_scale))
	panel.add_child(row)

	var phase_label: Label = Label.new()
	phase_label.text = "  ↳ %s" % label_text if overlapping else label_text
	phase_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	phase_label.size_flags_stretch_ratio = 0.68
	phase_label.clip_text = true
	phase_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	phase_label.add_theme_color_override(&"font_color", muted_text if overlapping else primary_text)
	phase_label.add_theme_font_size_override(&"font_size", body_size)
	row.add_child(phase_label)

	var duration_label: Label = Label.new()
	duration_label.text = RunHistoryFormatter.format_precise_duration_ns(duration_ns)
	duration_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	duration_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	duration_label.size_flags_stretch_ratio = 0.32
	duration_label.add_theme_color_override(
			&"font_color",
			muted_text if overlapping else primary_text
	)
	duration_label.add_theme_font_size_override(&"font_size", code_size)
	if code_font != null:
		duration_label.add_theme_font_override(&"font", code_font)
	row.add_child(duration_label)
	return panel


## Builds one clickable case row in the `All results` table (`Suite | Test | Outcome | Duration`).
static func build_all_results_row(
		p_host: Control,
		p_ui_scale: float,
		p_case_entry: Dictionary[String, Variant],
		p_selected: bool,
		p_on_clicked: Callable
) -> PanelContainer:
	var case_id: String = str(p_case_entry.get("id", ""))
	var case_name: String = str(p_case_entry.get("name", case_id))
	var suite_display: String = RunHistoryFormatter.format_case_suite_display(p_case_entry)
	var status: String = str(p_case_entry.get("status", "unrun"))
	var duration_ns: int = int(p_case_entry.get("duration_ns", 0))
	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var accent: Color = EditorThemeHelper.accent_color(p_host)
	var primary_text: Color = EditorThemeHelper.primary_text_color(p_host)
	var muted_text: Color = EditorThemeHelper.muted_text_color(p_host)
	var body_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.94)
	var code_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.88)
	var code_font: Font = EditorThemeHelper.code_font(p_host)
	var outcome_color: Color = muted_text if (
			status
			== "not_executed"
	) else EditorThemeHelper.status_color(p_host, status)
	var outcome_text: String = "not executed" if status == "not_executed" else status

	var panel: PanelContainer = PanelContainer.new()
	panel.name = "ResultRow_%s" % case_id.replace("/", "_").replace("::", "__")
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(accent, 0.16) if p_selected else surface,
					border.darkened(0.20),
					p_ui_scale,
					12.0,
					10.0,
					1.0
			)
	)
	panel.gui_input.connect(
			func(p_event: InputEvent) -> void:
				if p_event is InputEventMouseButton:
					var mouse_event: InputEventMouseButton = p_event as InputEventMouseButton
					if mouse_event.button_index == MOUSE_BUTTON_LEFT and mouse_event.pressed:
						p_on_clicked.call(case_id)
	)

	var row: HBoxContainer = HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, p_ui_scale))
	panel.add_child(row)

	var suite_label: Label = Label.new()
	suite_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	suite_label.text = suite_display
	suite_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	suite_label.size_flags_stretch_ratio = 0.30
	suite_label.clip_text = true
	suite_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	suite_label.add_theme_color_override(&"font_color", primary_text)
	suite_label.add_theme_font_size_override(&"font_size", body_size)
	row.add_child(suite_label)

	var test_label: Label = Label.new()
	test_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	test_label.text = case_name
	test_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	test_label.size_flags_stretch_ratio = 0.40
	test_label.clip_text = true
	test_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	test_label.add_theme_color_override(&"font_color", primary_text)
	test_label.add_theme_font_size_override(&"font_size", body_size)
	row.add_child(test_label)

	var outcome_label: Label = Label.new()
	outcome_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	outcome_label.text = outcome_text
	outcome_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	outcome_label.size_flags_stretch_ratio = 0.16
	outcome_label.add_theme_color_override(&"font_color", outcome_color)
	outcome_label.add_theme_font_size_override(&"font_size", body_size)
	row.add_child(outcome_label)

	var duration_label: Label = Label.new()
	duration_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	duration_label.text = RunHistoryFormatter.format_case_table_duration(status, duration_ns)
	duration_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	duration_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	duration_label.size_flags_stretch_ratio = 0.14
	duration_label.add_theme_color_override(
			&"font_color",
			(
					muted_text if duration_label.text == RunHistoryFormatter.NO_DURATION_PLACEHOLDER
					else primary_text
			)
	)
	duration_label.add_theme_font_size_override(&"font_size", code_size)
	if code_font != null:
		duration_label.add_theme_font_override(&"font", code_font)
	row.add_child(duration_label)
	return panel


## Builds a compact pill badge for generation or special terminal run status.
static func build_status_badge(
		p_host: Control,
		p_ui_scale: float,
		p_text: String,
		p_accent: Color
) -> PanelContainer:
	return EditorThemeHelper.make_pill_badge(p_host, p_text, p_accent, p_ui_scale)


## Populates the Summary empty-history card with a call to action back to Explorer.
static func populate_empty_state_card(
		p_host: Control,
		p_card: PanelContainer,
		p_ui_scale: float,
		p_on_explore: Callable
) -> void:
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(p_host)
	var border: Color = EditorThemeHelper.border_color(p_host)
	var accent: Color = EditorThemeHelper.accent_color(p_host)
	var primary_text: Color = EditorThemeHelper.primary_text_color(p_host)
	var muted_text: Color = EditorThemeHelper.muted_text_color(p_host)
	p_card.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border,
					p_ui_scale,
					20.0,
					18.0,
					0.0,
					1.0,
					5.0
			)
	)
	var box: VBoxContainer = VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(8.0, p_ui_scale))
	p_card.add_child(box)

	var kicker: Label = Label.new()
	kicker.text = "SUMMARY"
	kicker.add_theme_color_override(&"font_color", accent)
	kicker.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.82)
	)
	box.add_child(kicker)

	var heading: Label = Label.new()
	heading.text = "No run history yet"
	heading.add_theme_color_override(&"font_color", primary_text)
	heading.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 1.32)
	)
	var bold_font: Font = EditorThemeHelper.bold_font(p_host)
	if bold_font != null:
		heading.add_theme_font_override(&"font", bold_font)
	box.add_child(heading)

	var description: Label = Label.new()
	description.text = (
			"Outcome totals, slowest cases, phase timings, and immutable session snapshots "
			+ "appear here once test runs finish."
	)
	description.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	description.add_theme_color_override(&"font_color", muted_text)
	description.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.main_font_size(p_host, p_ui_scale)
	)
	box.add_child(description)

	var explore_button: Button = Button.new()
	explore_button.text = "Explore tests"
	explore_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	explore_button.focus_mode = Control.FOCUS_ALL
	EditorThemeHelper.apply_outline_button_styles(p_host, explore_button, p_ui_scale, false)
	explore_button.pressed.connect(p_on_explore)
	box.add_child(explore_button)


## Populates the fail-closed historical rerun mismatch banner and returns its message Label.
static func populate_mismatch_banner(
		p_host: Control,
		p_banner: PanelContainer,
		p_ui_scale: float,
		p_message: String,
		p_on_explore: Callable,
		p_on_dismiss: Callable
) -> Label:
	var accent: Color = EditorThemeHelper.warning_color(p_host)
	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			surface.lerp(accent, 0.14),
			surface.lerp(accent, 0.55),
			p_ui_scale,
			14.0,
			10.0,
			0.0,
			1.0,
			5.0
	)
	style.border_width_left = EditorThemeHelper.scaled_int(3.0, p_ui_scale)
	p_banner.add_theme_stylebox_override(&"panel", style)

	var box: VBoxContainer = VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(6.0, p_ui_scale))
	p_banner.add_child(box)

	var title_label: Label = Label.new()
	title_label.text = "Historical selection no longer matches workspace"
	title_label.add_theme_color_override(&"font_color", accent)
	title_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 1.00)
	)
	var bold_font: Font = EditorThemeHelper.bold_font(p_host)
	if bold_font != null:
		title_label.add_theme_font_override(&"font", bold_font)
	box.add_child(title_label)

	var message_label: Label = Label.new()
	message_label.name = "HistoricalMismatchMessageLabel"
	message_label.text = p_message
	message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message_label.add_theme_color_override(
			&"font_color",
			EditorThemeHelper.primary_text_color(p_host)
	)
	message_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.92)
	)
	box.add_child(message_label)

	var actions: HBoxContainer = HBoxContainer.new()
	actions.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, p_ui_scale)
	)
	box.add_child(actions)

	var button_font_size: int = EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.90)
	var explore_button: Button = Button.new()
	explore_button.name = "MismatchExploreButton"
	explore_button.text = "Explore tests"
	explore_button.focus_mode = Control.FOCUS_ALL
	explore_button.add_theme_color_override(
			&"font_color",
			EditorThemeHelper.primary_text_color(p_host)
	)
	explore_button.add_theme_font_size_override(&"font_size", button_font_size)
	EditorThemeHelper.apply_outline_button_styles(p_host, explore_button, p_ui_scale, false)
	explore_button.pressed.connect(p_on_explore)
	actions.add_child(explore_button)

	var dismiss_button: Button = Button.new()
	dismiss_button.name = "MismatchDismissButton"
	dismiss_button.text = "Dismiss"
	dismiss_button.focus_mode = Control.FOCUS_ALL
	dismiss_button.add_theme_color_override(
			&"font_color",
			EditorThemeHelper.muted_text_color(p_host)
	)
	dismiss_button.add_theme_font_size_override(&"font_size", button_font_size)
	dismiss_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(p_host, p_ui_scale, false, 8.0)
	)
	dismiss_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(p_host, p_ui_scale, true, 8.0)
	)
	dismiss_button.pressed.connect(p_on_dismiss)
	actions.add_child(dismiss_button)
	return message_label


## Populates an informational banner explaining an empty or empty-affected run.
static func populate_empty_notice_panel(
		p_host: Control,
		p_panel: PanelContainer,
		p_ui_scale: float,
		p_status_key: String,
		p_raw_message: String
) -> void:
	var accent: Color = EditorThemeHelper.accent_color(p_host)
	var surface: Color = EditorThemeHelper.surface_color(p_host)
	var style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			surface.lerp(accent, 0.10),
			surface.lerp(accent, 0.45),
			p_ui_scale,
			14.0,
			10.0,
			0.0,
			1.0,
			5.0
	)
	style.border_width_left = EditorThemeHelper.scaled_int(3.0, p_ui_scale)
	p_panel.add_theme_stylebox_override(&"panel", style)
	var notice_box: VBoxContainer = VBoxContainer.new()
	notice_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	notice_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(4.0, p_ui_scale)
	)
	p_panel.add_child(notice_box)
	var notice_title: Label = Label.new()
	notice_title.text = (
			"No tests affected" if p_status_key == "empty_affected"
			else "Empty test selection"
	)
	notice_title.add_theme_color_override(&"font_color", accent)
	notice_title.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.98)
	)
	notice_box.add_child(notice_title)
	var notice_body: Label = Label.new()
	notice_body.text = (
			p_raw_message if not p_raw_message.is_empty()
			else "No tests were affected by the changed paths in this run." if (
					p_status_key
					== "empty_affected"
			)
			else "The selection matched zero tests."
	)
	notice_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	notice_body.add_theme_color_override(
			&"font_color",
			EditorThemeHelper.primary_text_color(p_host)
	)
	notice_body.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(p_host, p_ui_scale, 0.92)
	)
	notice_box.add_child(notice_body)
