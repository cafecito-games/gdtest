## Benchmarks results table, added/removed IDs summary, and environment comparison card.
@tool
extends VBoxContainer

## Emitted when the user clicks a benchmark row in the results table.
signal benchmark_selected(benchmark_id: String)

## Pure benchmark state model script.
const BenchmarkViewModel = preload("res://addons/gdtest_editor/benchmark_view_model.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

var _ui_scale: float = 1.0
var _bound_model: BenchmarkViewModel
var _bound_show_compare: bool = false
var _table_row_buttons: Dictionary[String, Button] = {}

var _results_heading_label: Label
var _results_table_box: VBoxContainer

var _diff_section: PanelContainer
var _diff_box: VBoxContainer
var _diff_heading_label: Label
var _added_heading_label: Label
var _added_body_label: Label
var _removed_heading_label: Label
var _removed_body_label: Label

var _environment_panel: PanelContainer
var _environment_box: VBoxContainer
var _environment_heading_label: Label
var _environment_grid: GridContainer


func _init() -> void:
	name = "BenchmarkResultsSections"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_build_layout()


## Synchronizes the results table, added/removed ID lists, and environment card with the model.
func bind_benchmark_model(p_model: BenchmarkViewModel, p_show_compare: bool) -> void:
	_bound_model = p_model
	_bound_show_compare = p_show_compare
	if p_model == null:
		return
	_rebuild_results_table(p_model, p_show_compare)
	_bind_added_removed(p_model, p_show_compare)
	_bind_environment_card(p_model, p_show_compare)
	_apply_static_theme()


## Refreshes typography, borders, and spacing for the active Godot editor theme and scale.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	_apply_static_theme()
	if _bound_model != null:
		_rebuild_results_table(_bound_model, _bound_show_compare)
		_bind_environment_card(_bound_model, _bound_show_compare)


func _apply_static_theme() -> void:
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var warning: Color = EditorThemeHelper.warning_color(self)
	var bold_font: Font = EditorThemeHelper.bold_font(self)
	var code_font: Font = EditorThemeHelper.code_font(self)
	var section_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.04)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(14.0, _ui_scale))
	_results_heading_label.add_theme_color_override(&"font_color", primary_text)
	_results_heading_label.add_theme_font_size_override(&"font_size", section_size)
	if bold_font != null:
		_results_heading_label.add_theme_font_override(&"font", bold_font)

	var card_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			rail_surface,
			border,
			_ui_scale,
			12.0,
			10.0,
			0.0,
			1.0,
			5.0
	)
	_diff_section.add_theme_stylebox_override(&"panel", card_style)
	_diff_heading_label.add_theme_color_override(&"font_color", primary_text)
	_diff_heading_label.add_theme_font_size_override(&"font_size", compact_size)
	if bold_font != null:
		_diff_heading_label.add_theme_font_override(&"font", bold_font)
	_added_heading_label.add_theme_color_override(&"font_color", accent)
	_added_heading_label.add_theme_font_size_override(&"font_size", caption_size)
	_added_body_label.add_theme_color_override(&"font_color", primary_text)
	_added_body_label.add_theme_font_size_override(&"font_size", caption_size)
	if code_font != null:
		_added_body_label.add_theme_font_override(&"font", code_font)
	_removed_heading_label.add_theme_color_override(&"font_color", warning)
	_removed_heading_label.add_theme_font_size_override(&"font_size", caption_size)
	_removed_body_label.add_theme_color_override(&"font_color", muted_text)
	_removed_body_label.add_theme_font_size_override(&"font_size", caption_size)
	if code_font != null:
		_removed_body_label.add_theme_font_override(&"font", code_font)

	_environment_panel.add_theme_stylebox_override(&"panel", card_style)
	_environment_heading_label.add_theme_color_override(&"font_color", muted_text)
	_environment_heading_label.add_theme_font_size_override(&"font_size", caption_size)
	if bold_font != null:
		_environment_heading_label.add_theme_font_override(&"font", bold_font)


## Returns whether the added/removed benchmark IDs section is currently visible.
func is_diff_section_visible() -> bool:
	return _diff_section.visible


## Returns the clickable table row button for `p_benchmark_id`, or null if absent.
func get_table_row_button(p_benchmark_id: String) -> Button:
	if _table_row_buttons.has(p_benchmark_id):
		return _table_row_buttons[p_benchmark_id]
	return null


func _rebuild_results_table(p_model: BenchmarkViewModel, p_show_compare: bool) -> void:
	for child: Node in _results_table_box.get_children():
		_results_table_box.remove_child(child)
		child.queue_free()
	_table_row_buttons.clear()

	var rows: Array[Dictionary] = p_model.get_result_rows()
	_results_heading_label.visible = not rows.is_empty()
	_results_table_box.visible = not rows.is_empty()
	if rows.is_empty():
		return

	var header_background: Color = EditorThemeHelper.rail_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)

	var header_panel: PanelContainer = PanelContainer.new()
	header_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(header_background, border, _ui_scale, 12.0, 7.0, 1.0)
	)
	_results_table_box.add_child(header_panel)

	var header_row: HBoxContainer = HBoxContainer.new()
	header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_panel.add_child(header_row)
	_add_cell(
			header_row,
			"Benchmark",
			3.0,
			HORIZONTAL_ALIGNMENT_LEFT,
			muted_text,
			caption_size,
			null
	)
	_add_cell(header_row, "Median", 1.2, HORIZONTAL_ALIGNMENT_LEFT, muted_text, caption_size, null)
	if p_show_compare:
		_add_cell(
				header_row,
				"Baseline",
				1.2,
				HORIZONTAL_ALIGNMENT_LEFT,
				muted_text,
				caption_size,
				null
		)
		_add_cell(
				header_row,
				"Change",
				0.9,
				HORIZONTAL_ALIGNMENT_RIGHT,
				muted_text,
				caption_size,
				null
		)

	for row_variant: Variant in rows:
		var row: Dictionary[String, Variant] = Framing.to_string_dict(row_variant)
		var benchmark_id: String = str(row.get("id", ""))
		var is_selected: bool = benchmark_id == p_model.selected_benchmark_id
		var row_button: Button = _build_row_button(row, benchmark_id, is_selected, p_show_compare)
		_results_table_box.add_child(row_button)
		_table_row_buttons[benchmark_id] = row_button


func _build_row_button(
		p_row: Dictionary[String, Variant],
		p_benchmark_id: String,
		p_selected: bool,
		p_show_compare: bool
) -> Button:
	var surface: Color = EditorThemeHelper.surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var code_font: Font = EditorThemeHelper.code_font(self)
	var row_button: Button = Button.new()
	row_button.name = "BenchmarkTableRow_%s" % str(p_row.get("display_slug", p_benchmark_id))
	row_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row_button.focus_mode = Control.FOCUS_ALL
	row_button.custom_minimum_size = Vector2(
			0.0,
			float(EditorThemeHelper.scaled_int(38.0, _ui_scale))
	)
	var selected_background: Color = surface.lerp(accent, 0.22)
	var hover_background: Color = surface.lerp(primary_text, 0.08)
	row_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_panel_style(
					selected_background if p_selected else Color(0.0, 0.0, 0.0, 0.0),
					border,
					_ui_scale,
					12.0,
					8.0,
					1.0
			)
	)
	row_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_panel_style(
					selected_background.lightened(0.05) if p_selected else hover_background,
					border,
					_ui_scale,
					12.0,
					8.0,
					1.0
			)
	)
	row_button.pressed.connect(_on_row_pressed.bind(p_benchmark_id))

	var margin: MarginContainer = MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var horizontal_padding: int = EditorThemeHelper.scaled_int(12.0, _ui_scale)
	margin.add_theme_constant_override(&"margin_left", horizontal_padding)
	margin.add_theme_constant_override(&"margin_right", horizontal_padding)
	row_button.add_child(margin)

	var row_box: HBoxContainer = HBoxContainer.new()
	row_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_child(row_box)

	_add_cell(
			row_box,
			str(p_row.get("display_slug", p_benchmark_id)),
			3.0,
			HORIZONTAL_ALIGNMENT_LEFT,
			primary_text,
			font_size,
			null
	)
	_add_cell(
			row_box,
			BenchmarkViewModel.format_duration_ns(int(p_row.get("median_ns", 0))),
			1.2,
			HORIZONTAL_ALIGNMENT_LEFT,
			primary_text,
			font_size,
			code_font
	)
	if p_show_compare:
		var has_baseline: bool = bool(p_row.get("has_baseline", false))
		var baseline_text: String = BenchmarkViewModel.format_duration_ns(
				int(p_row.get("baseline_ns", 0))
		) if has_baseline else "—"
		var change_text: String = "—"
		var change_color: Color = muted_text
		if has_baseline:
			var delta_ns: int = int(p_row.get("delta_ns", 0))
			var delta_percent: float = float(p_row.get("delta_percent", 0.0))
			var polarity: String = BenchmarkViewModel.classify_delta(delta_ns, delta_percent)
			change_text = BenchmarkViewModel.format_delta_percent(delta_percent)
			if polarity == "slower":
				change_color = EditorThemeHelper.warning_color(self)
			elif polarity == "faster":
				change_color = EditorThemeHelper.success_color(self)
		elif bool(p_row.get("is_added", false)):
			change_text = "New"
			change_color = accent
		_add_cell(
				row_box,
				baseline_text,
				1.2,
				HORIZONTAL_ALIGNMENT_LEFT,
				primary_text if has_baseline else muted_text,
				font_size,
				code_font
		)
		_add_cell(
				row_box,
				change_text,
				0.9,
				HORIZONTAL_ALIGNMENT_RIGHT,
				change_color,
				font_size,
				code_font
		)
	return row_button


func _bind_added_removed(p_model: BenchmarkViewModel, p_show_compare: bool) -> void:
	var added: PackedStringArray = p_model.get_added_ids()
	var removed: PackedStringArray = p_model.get_removed_ids()
	_diff_section.visible = p_show_compare and (not added.is_empty() or not removed.is_empty())
	if not _diff_section.visible:
		return
	_added_heading_label.visible = not added.is_empty()
	_added_body_label.visible = not added.is_empty()
	if not added.is_empty():
		_added_heading_label.text = "Added benchmarks not in baseline (%d)" % added.size()
		_added_body_label.text = "\n".join(added)
	_removed_heading_label.visible = not removed.is_empty()
	_removed_body_label.visible = not removed.is_empty()
	if not removed.is_empty():
		_removed_heading_label.text = "Removed benchmarks present in baseline (%d)" % removed.size()
		_removed_body_label.text = "\n".join(removed)


func _bind_environment_card(p_model: BenchmarkViewModel, p_show_compare: bool) -> void:
	var current_environment: Dictionary[String, Variant] = p_model.get_environment()
	_environment_panel.visible = not current_environment.is_empty()
	if not _environment_panel.visible:
		return
	for child: Node in _environment_grid.get_children():
		_environment_grid.remove_child(child)
		child.queue_free()

	var baseline_environment: Dictionary[String, Variant] = {}
	if p_show_compare:
		baseline_environment = p_model.get_baseline_environment()
	var show_baseline_column: bool = not baseline_environment.is_empty()
	_environment_grid.columns = 3 if show_baseline_column else 2

	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var warning: Color = EditorThemeHelper.warning_color(self)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var code_font: Font = EditorThemeHelper.code_font(self)

	_add_grid_label("Field", muted_text, caption_size, null)
	_add_grid_label("Current run", muted_text, caption_size, null)
	if show_baseline_column:
		_add_grid_label("Baseline", muted_text, caption_size, null)

	var fields: Array[PackedStringArray] = [
		PackedStringArray(["Godot", "godot_version"]),
		PackedStringArray(["OS / Arch", "__os_arch"]),
		PackedStringArray(["CPU", "cpu_model"]),
		PackedStringArray(["Logical CPUs", "logical_cpu_count"]),
		PackedStringArray(["Dirty worktree", "dirty_worktree"]),
		PackedStringArray(["Sample settings", "__settings"]),
	]
	for pair: PackedStringArray in fields:
		var title: String = pair[0]
		var key: String = pair[1]
		var current_value: String = _format_environment_field(
				key,
				current_environment,
				p_model,
				false
		)
		var baseline_value: String = _format_environment_field(
				key,
				baseline_environment,
				p_model,
				true
		) if show_baseline_column else ""
		var differs: bool = show_baseline_column and current_value != baseline_value
		_add_grid_label(title, muted_text, caption_size, null)
		_add_grid_label(
				current_value,
				warning if differs else primary_text,
				caption_size,
				code_font
		)
		if show_baseline_column:
			_add_grid_label(
					baseline_value,
					warning if differs else muted_text,
					caption_size,
					code_font
			)


func _format_environment_field(
		p_key: String,
		p_environment: Dictionary[String, Variant],
		p_model: BenchmarkViewModel,
		p_is_baseline: bool
) -> String:
	if p_key == "__os_arch":
		return "%s / %s" % [
			str(p_environment.get("os", "unknown")),
			str(p_environment.get("architecture", "unknown")),
		]
	if p_key == "__settings":
		var selected_id: String = p_model.selected_benchmark_id
		if p_is_baseline:
			var delta: Dictionary[String, Variant] = p_model.get_comparison_for_id(selected_id)
			if not delta.is_empty() and int(delta.get("baseline_sample_count", 0)) > 0:
				return "%d warmups · %d samples · %d iter" % [
					int(delta.get("baseline_warmup", 0)),
					int(delta.get("baseline_sample_count", 0)),
					int(delta.get("baseline_iterations", 1)),
				]
			return "—"
		var result: Dictionary[String, Variant] = p_model.get_result_for_id(selected_id)
		return "%d warmups · %d samples · %d iter" % [
			int(result.get("warmup", p_model.warmup)),
			int(result.get("sample_count", p_model.samples)),
			int(result.get("iterations", p_model.iterations)),
		]
	var text: String = str(p_environment.get(p_key, "")).strip_edges()
	return text if not text.is_empty() else "—"


func _add_grid_label(p_text: String, p_color: Color, p_font_size: int, p_font: Font) -> void:
	var label: Label = Label.new()
	label.text = p_text
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.add_theme_color_override(&"font_color", p_color)
	label.add_theme_font_size_override(&"font_size", p_font_size)
	if p_font != null:
		label.add_theme_font_override(&"font", p_font)
	_environment_grid.add_child(label)


func _add_cell(
		p_parent: HBoxContainer,
		p_text: String,
		p_stretch: float,
		p_alignment: HorizontalAlignment,
		p_color: Color,
		p_font_size: int,
		p_font: Font
) -> void:
	var label: Label = Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.text = p_text
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.size_flags_stretch_ratio = p_stretch
	label.horizontal_alignment = p_alignment
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.add_theme_color_override(&"font_color", p_color)
	label.add_theme_font_size_override(&"font_size", p_font_size)
	if p_font != null:
		label.add_theme_font_override(&"font", p_font)
	p_parent.add_child(label)


func _build_layout() -> void:
	_results_heading_label = Label.new()
	_results_heading_label.text = "Benchmark results"
	add_child(_results_heading_label)

	_results_table_box = VBoxContainer.new()
	_results_table_box.name = "BenchmarkResultsTable"
	_results_table_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_results_table_box.add_theme_constant_override(&"separation", 0)
	add_child(_results_table_box)

	_diff_section = PanelContainer.new()
	_diff_section.name = "BenchmarkAddedRemovedPanel"
	_diff_section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_diff_section.visible = false
	add_child(_diff_section)

	_diff_box = VBoxContainer.new()
	_diff_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_diff_section.add_child(_diff_box)

	_diff_heading_label = Label.new()
	_diff_heading_label.text = "Baseline ID changes"
	_diff_box.add_child(_diff_heading_label)

	_added_heading_label = Label.new()
	_diff_box.add_child(_added_heading_label)

	_added_body_label = Label.new()
	_added_body_label.name = "BenchmarkAddedIdsLabel"
	_added_body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_diff_box.add_child(_added_body_label)

	_removed_heading_label = Label.new()
	_diff_box.add_child(_removed_heading_label)

	_removed_body_label = Label.new()
	_removed_body_label.name = "BenchmarkRemovedIdsLabel"
	_removed_body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_diff_box.add_child(_removed_body_label)

	_environment_panel = PanelContainer.new()
	_environment_panel.name = "BenchmarkEnvironmentPanel"
	_environment_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_environment_panel.visible = false
	add_child(_environment_panel)

	_environment_box = VBoxContainer.new()
	_environment_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_environment_panel.add_child(_environment_box)

	_environment_heading_label = Label.new()
	_environment_heading_label.text = "ENVIRONMENT & SAMPLE SETTINGS"
	_environment_box.add_child(_environment_heading_label)

	_environment_grid = GridContainer.new()
	_environment_grid.columns = 2
	_environment_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_environment_box.add_child(_environment_grid)


func _on_row_pressed(p_benchmark_id: String) -> void:
	benchmark_selected.emit(p_benchmark_id)
