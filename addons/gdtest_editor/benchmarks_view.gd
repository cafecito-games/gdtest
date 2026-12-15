## Main Benchmarks details pane showing KPIs, sample bar chart, results table, and warnings.
@tool
extends VBoxContainer

## Emitted when the user clicks a benchmark row in the results table.
signal benchmark_selected(benchmark_id: String)
## Emitted when the user activates a validated benchmark source location link.
signal open_source_requested(location: Dictionary[String, Variant])

## Benchmarks results table, added/removed IDs, and environment comparison card script.
const BenchmarkResultsTable = preload("res://addons/gdtest_editor/benchmark_results_table.gd")
## Custom native measured-sample bar chart script.
const BenchmarkSampleChart = preload("res://addons/gdtest_editor/benchmark_sample_chart.gd")
## Pure benchmark state model script.
const BenchmarkViewModel = preload("res://addons/gdtest_editor/benchmark_view_model.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

var _ui_scale: float = 1.0
var _view_model: EditorViewModel
var _active_location: Dictionary[String, Variant] = {}
var _kpi_change_tone: String = "muted"

var _error_banner_panel: PanelContainer
var _error_banner_box: VBoxContainer
var _error_title_label: Label
var _error_body_label: Label
var _error_retention_label: Label

var _warning_banner_panel: PanelContainer
var _warning_banner_box: VBoxContainer
var _warning_title_label: Label
var _warning_body_label: Label

var _save_notice_panel: PanelContainer
var _save_notice_label: Label

var _empty_panel: PanelContainer
var _empty_box: VBoxContainer
var _empty_kicker: Label
var _empty_heading: Label
var _empty_description: Label

var _detail_box: VBoxContainer
var _eyebrow_row: HBoxContainer
var _eyebrow_label: Label
var _source_link_button: Button
var _method_title_label: Label

var _pre_run_panel: PanelContainer
var _pre_run_label: Label

var _metrics_section: VBoxContainer
var _kpi_row: HFlowContainer
var _kpi_median_value: Label
var _kpi_p95_value: Label
var _kpi_min_value: Label
var _kpi_max_value: Label
var _kpi_change_box: VBoxContainer
var _kpi_change_value: Label
var _kpi_captions: Array[Label] = []

var _chart_header_row: HBoxContainer
var _chart_title_label: Label
var _chart_unit_label: Label
var _chart_warmup_note_label: Label
var _sample_chart: BenchmarkSampleChart
var _chart_axis_row: HBoxContainer
var _axis_start_label: Label
var _axis_legend_label: Label
var _axis_inspect_label: Label
var _axis_end_label: Label

var _results_table: BenchmarkResultsTable


func _init() -> void:
	name = "BenchmarksView"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_build_layout()


## Synchronizes KPI cards, sample chart, results table, diffs, and banners with the view model.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	_bind_banners(benchmark_model)

	var selected: Dictionary[String, Variant] = benchmark_model.get_selected_benchmark()
	var visible_benchmarks: Array[Dictionary] = benchmark_model.get_visible_benchmarks()
	if selected.is_empty() and visible_benchmarks.is_empty():
		_empty_panel.visible = true
		_detail_box.visible = false
		_empty_heading.text = (
				"No benchmarks discovered" if benchmark_model.discovery_loaded
				else "Discovering benchmarks..."
		)
		_empty_description.text = (
				"Add a *.bench.gd script extending GDTestBenchmark with typed benchmark_*() "
				+ "methods to measure per-iteration distributions and compare baselines."
		)
		apply_theme(_ui_scale)
		return

	_empty_panel.visible = false
	_detail_box.visible = true

	var selected_id: String = str(selected.get("id", ""))
	var display_slug: String = str(selected.get("display_slug", selected_id))
	var file_path: String = str(selected.get("file", ""))
	var file_basename: String = (
			file_path.get_file().to_upper() if not file_path.is_empty()
			else "BENCHMARK"
	)
	var run_tag: String = (
			"LATEST SAMPLE SET" if benchmark_model.has_results
			else "DISCOVERED  ·  NOT RUN YET"
	)
	_eyebrow_label.text = "%s  /  %s" % [file_basename, run_tag]
	_method_title_label.text = display_slug

	_active_location = Framing.to_string_dict(selected.get("location"))
	var has_location: bool = not str(_active_location.get("file", "")).is_empty()
	_source_link_button.visible = has_location
	if has_location:
		var line_number: int = int(_active_location.get("line", 0))
		_source_link_button.text = "%s:%d" % [
			file_path.get_file(),
			line_number,
		] if line_number >= 1 else file_path.get_file()
		_source_link_button.tooltip_text = "Open %s in ScriptEditor." % file_path

	var selected_result: Dictionary[String, Variant] = benchmark_model.get_result_for_id(
			selected_id
	)
	var show_compare: bool = benchmark_model.compare_enabled and benchmark_model.has_comparison
	var selected_comparison: Dictionary[String, Variant] = {}
	if show_compare:
		selected_comparison = benchmark_model.get_comparison_for_id(selected_id)

	if selected_result.is_empty():
		_pre_run_panel.visible = true
		_metrics_section.visible = false
		_pre_run_label.text = (
				"No measured samples recorded for '%s' yet. Configured for %d warmup(s), "
				+ "%d measured sample(s), and %d iteration(s) per sample. Click Run benchmark "
				+ "or Run all to measure."
		) % [
			display_slug,
			benchmark_model.warmup,
			benchmark_model.samples,
			benchmark_model.iterations,
		]
	else:
		_pre_run_panel.visible = false
		_metrics_section.visible = true
		_bind_metrics_and_chart(benchmark_model, selected_id, selected_result, selected_comparison)

	_results_table.bind_benchmark_model(benchmark_model, show_compare)
	_apply_theme_styles(false)


## Refreshes typography, colors, and spacing for the active Godot editor theme and scale.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	_apply_theme_styles(true)


func _apply_theme_styles(p_refresh_dynamic_children: bool) -> void:
	var surface: Color = EditorThemeHelper.surface_color(self)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var warning: Color = EditorThemeHelper.warning_color(self)
	var error: Color = EditorThemeHelper.error_color(self)
	var success: Color = EditorThemeHelper.success_color(self)
	var bold_font: Font = EditorThemeHelper.bold_font(self)
	var code_font: Font = EditorThemeHelper.code_font(self)
	var body_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var title_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.50)
	var kpi_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.68)
	var section_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.04)

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(14.0, _ui_scale))
	_detail_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(14.0, _ui_scale)
	)
	_metrics_section.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)
	_kpi_row.add_theme_constant_override(
			&"h_separation",
			EditorThemeHelper.scaled_int(30.0, _ui_scale)
	)
	_kpi_row.add_theme_constant_override(
			&"v_separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)

	_error_banner_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(error, 0.14),
					error,
					_ui_scale,
					12.0,
					10.0,
					0.0,
					1.0,
					5.0
			)
	)
	_error_title_label.add_theme_color_override(&"font_color", error)
	_error_title_label.add_theme_font_size_override(&"font_size", compact_size)
	if bold_font != null:
		_error_title_label.add_theme_font_override(&"font", bold_font)
	_error_body_label.add_theme_color_override(&"font_color", primary_text)
	_error_body_label.add_theme_font_size_override(&"font_size", compact_size)
	_error_retention_label.add_theme_color_override(&"font_color", success)
	_error_retention_label.add_theme_font_size_override(&"font_size", caption_size)

	_warning_banner_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(warning, 0.14),
					warning,
					_ui_scale,
					12.0,
					10.0,
					0.0,
					1.0,
					5.0
			)
	)
	_warning_title_label.add_theme_color_override(&"font_color", warning)
	_warning_title_label.add_theme_font_size_override(&"font_size", compact_size)
	if bold_font != null:
		_warning_title_label.add_theme_font_override(&"font", bold_font)
	_warning_body_label.add_theme_color_override(&"font_color", primary_text)
	_warning_body_label.add_theme_font_size_override(&"font_size", caption_size)

	_save_notice_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(success, 0.12),
					success,
					_ui_scale,
					12.0,
					8.0,
					0.0,
					1.0,
					5.0
			)
	)
	_save_notice_label.add_theme_color_override(&"font_color", success)
	_save_notice_label.add_theme_font_size_override(&"font_size", compact_size)

	var card_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			rail_surface,
			border,
			_ui_scale,
			16.0,
			14.0,
			0.0,
			1.0,
			5.0
	)
	_empty_panel.add_theme_stylebox_override(&"panel", card_style)
	_empty_kicker.add_theme_color_override(&"font_color", accent)
	_empty_kicker.add_theme_font_size_override(&"font_size", caption_size)
	_empty_heading.add_theme_color_override(&"font_color", primary_text)
	_empty_heading.add_theme_font_size_override(&"font_size", title_size)
	_empty_description.add_theme_color_override(&"font_color", muted_text)
	_empty_description.add_theme_font_size_override(&"font_size", body_size)

	_eyebrow_label.add_theme_color_override(&"font_color", muted_text)
	_eyebrow_label.add_theme_font_size_override(&"font_size", caption_size)
	if bold_font != null:
		_eyebrow_label.add_theme_font_override(&"font", bold_font)
	_source_link_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 4.0)
	)
	_source_link_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 4.0)
	)
	_source_link_button.add_theme_color_override(&"font_color", accent)
	_source_link_button.add_theme_font_size_override(&"font_size", caption_size)
	if code_font != null:
		_source_link_button.add_theme_font_override(&"font", code_font)

	_method_title_label.add_theme_color_override(&"font_color", primary_text)
	_method_title_label.add_theme_font_size_override(&"font_size", title_size)
	if bold_font != null:
		_method_title_label.add_theme_font_override(&"font", bold_font)

	_pre_run_panel.add_theme_stylebox_override(&"panel", card_style)
	_pre_run_label.add_theme_color_override(&"font_color", muted_text)
	_pre_run_label.add_theme_font_size_override(&"font_size", compact_size)

	for caption_label: Label in _kpi_captions:
		caption_label.add_theme_color_override(&"font_color", muted_text)
		caption_label.add_theme_font_size_override(&"font_size", compact_size)
	for value_label: Label in [_kpi_median_value, _kpi_p95_value, _kpi_min_value, _kpi_max_value]:
		value_label.add_theme_color_override(&"font_color", primary_text)
		value_label.add_theme_font_size_override(&"font_size", kpi_size)
		if bold_font != null:
			value_label.add_theme_font_override(&"font", bold_font)
	_kpi_change_value.add_theme_font_size_override(&"font_size", kpi_size)
	_kpi_change_value.add_theme_color_override(
			&"font_color",
			(
					warning if _kpi_change_tone == "slower"
					else success if _kpi_change_tone == "faster"
					else accent if _kpi_change_tone == "added"
					else muted_text
			)
	)
	if bold_font != null:
		_kpi_change_value.add_theme_font_override(&"font", bold_font)

	_chart_title_label.add_theme_color_override(&"font_color", primary_text)
	_chart_title_label.add_theme_font_size_override(&"font_size", section_size)
	if bold_font != null:
		_chart_title_label.add_theme_font_override(&"font", bold_font)
	_chart_unit_label.add_theme_color_override(&"font_color", muted_text)
	_chart_unit_label.add_theme_font_size_override(&"font_size", caption_size)
	_chart_warmup_note_label.add_theme_color_override(&"font_color", muted_text)
	_chart_warmup_note_label.add_theme_font_size_override(&"font_size", caption_size)
	_sample_chart.apply_theme(_ui_scale)
	_axis_start_label.add_theme_color_override(&"font_color", muted_text)
	_axis_start_label.add_theme_font_size_override(&"font_size", caption_size)
	_axis_legend_label.add_theme_color_override(&"font_color", warning)
	_axis_legend_label.add_theme_font_size_override(&"font_size", compact_size)
	_axis_inspect_label.add_theme_color_override(&"font_color", accent)
	_axis_inspect_label.add_theme_font_size_override(&"font_size", caption_size)
	_axis_end_label.add_theme_color_override(&"font_color", muted_text)
	_axis_end_label.add_theme_font_size_override(&"font_size", caption_size)
	if p_refresh_dynamic_children:
		_results_table.apply_theme(_ui_scale)


## Returns the measured-sample bar chart control for automated verification.
func get_sample_chart() -> BenchmarkSampleChart:
	return _sample_chart


## Returns whether the actionable error banner is currently visible.
func is_error_banner_visible() -> bool:
	return _error_banner_panel.visible


## Returns whether the environment/settings comparability warning banner is currently visible.
func is_warning_banner_visible() -> bool:
	return _warning_banner_panel.visible


## Returns whether the added/removed benchmark IDs section is currently visible.
func is_diff_section_visible() -> bool:
	return _results_table.is_diff_section_visible()


## Returns the displayed text of the Median KPI label for automated verification.
func get_median_kpi_text() -> String:
	return _kpi_median_value.text


## Returns the displayed text of the Median change KPI label for automated verification.
func get_median_change_kpi_text() -> String:
	return _kpi_change_value.text


## Returns the clickable results table row button for `p_benchmark_id`, or null if absent.
func get_table_row_button(p_benchmark_id: String) -> Button:
	return _results_table.get_table_row_button(p_benchmark_id)


func _bind_banners(p_model: BenchmarkViewModel) -> void:
	var active_error: String = (
			p_model.last_error_message if not p_model.last_error_message.is_empty()
			else p_model.discovery_error
	)
	_error_banner_panel.visible = not active_error.is_empty()
	if _error_banner_panel.visible:
		if p_model.last_error_code == "benchmark.baseline_invalid":
			_error_title_label.text = "Baseline validation failed"
		elif p_model.last_error_code == "benchmark.canceled":
			_error_title_label.text = "Benchmark run canceled"
		elif not p_model.discovery_error.is_empty() and p_model.last_error_message.is_empty():
			_error_title_label.text = "Benchmark discovery failed"
		else:
			_error_title_label.text = "Benchmark execution failed"
		_error_body_label.text = active_error
		var retained_path: String = p_model.get_trusted_baseline_path()
		_error_retention_label.visible = (
				p_model.error_retained_baseline
				and not retained_path.is_empty()
		)
		if _error_retention_label.visible:
			_error_retention_label.text = (
					"Prior valid baseline retained: %s (not modified or replaced)."
					% retained_path
			)

	var warnings: Array[Dictionary] = p_model.get_comparability_warnings()
	_warning_banner_panel.visible = (
			p_model.compare_enabled
			and p_model.has_comparison
			and not warnings.is_empty()
	)
	if _warning_banner_panel.visible:
		var lines: PackedStringArray = PackedStringArray()
		for index: int in range(mini(warnings.size(), 6)):
			lines.append("• %s" % str(warnings[index].get("message", "")))
		if warnings.size() > 6:
			lines.append("• +%d additional comparability difference(s)" % (warnings.size() - 6))
		_warning_body_label.text = "\n".join(lines)

	_save_notice_panel.visible = not p_model.save_notice.is_empty()
	_save_notice_label.text = p_model.save_notice


func _bind_metrics_and_chart(
		p_model: BenchmarkViewModel,
		p_selected_id: String,
		p_result: Dictionary[String, Variant],
		p_comparison: Dictionary[String, Variant]
) -> void:
	var samples_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(
			p_result.get("samples")
	)
	_kpi_median_value.text = BenchmarkViewModel.format_duration_ns(
			int(samples_dictionary.get("median_ns", 0))
	)
	_kpi_p95_value.text = BenchmarkViewModel.format_duration_ns(
			int(samples_dictionary.get("p95_ns", 0))
	)
	_kpi_min_value.text = BenchmarkViewModel.format_duration_ns(
			int(samples_dictionary.get("min_ns", 0))
	)
	_kpi_max_value.text = BenchmarkViewModel.format_duration_ns(
			int(samples_dictionary.get("max_ns", 0))
	)

	var show_compare: bool = p_model.compare_enabled and p_model.has_comparison
	_kpi_change_box.visible = show_compare
	if show_compare:
		if not p_comparison.is_empty():
			var delta_ns: int = int(p_comparison.get("delta_ns", 0))
			var delta_percent: float = float(p_comparison.get("delta_percent", 0.0))
			var polarity: String = BenchmarkViewModel.classify_delta(delta_ns, delta_percent)
			_kpi_change_value.text = BenchmarkViewModel.format_delta_percent(delta_percent)
			_kpi_change_tone = polarity
		elif p_model.get_added_ids().has(p_selected_id):
			_kpi_change_value.text = "New"
			_kpi_change_tone = "added"
		else:
			_kpi_change_value.text = "—"
			_kpi_change_tone = "muted"

	var raw_samples: PackedInt64Array = PackedInt64Array()
	for value_variant: Variant in Framing.array_field(samples_dictionary, "raw_samples_ns"):
		raw_samples.append(int(value_variant))
	var baseline_median_ns: int = int(p_comparison.get("baseline_ns", 0))
	var show_baseline_line: bool = (
			show_compare
			and not p_comparison.is_empty()
			and baseline_median_ns > 0
	)
	_sample_chart.set_chart_data(raw_samples, baseline_median_ns, show_baseline_line, _ui_scale)
	_chart_unit_label.text = _sample_chart.get_axis_unit_label()
	var recorded_warmups: int = int(p_result.get("warmup", p_model.warmup))
	_chart_warmup_note_label.text = (
			"Warmups excluded from measured samples (%d warmup%s discarded)"
			% [recorded_warmups, "" if recorded_warmups == 1 else "s"]
	)
	_axis_start_label.text = "Sample 1" if not raw_samples.is_empty() else ""
	_axis_end_label.text = str(raw_samples.size()) if not raw_samples.is_empty() else ""
	_axis_legend_label.visible = show_baseline_line
	if show_baseline_line:
		_axis_legend_label.text = (
				"---  Baseline median  %s"
				% BenchmarkViewModel.format_duration_ns(baseline_median_ns)
		)
	_axis_inspect_label.visible = false
	_axis_inspect_label.text = ""


func _build_layout() -> void:
	_error_banner_panel = PanelContainer.new()
	_error_banner_panel.name = "BenchmarkErrorBanner"
	_error_banner_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_error_banner_panel.visible = false
	add_child(_error_banner_panel)

	_error_banner_box = VBoxContainer.new()
	_error_banner_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_error_banner_panel.add_child(_error_banner_box)

	_error_title_label = Label.new()
	_error_title_label.name = "BenchmarkErrorTitle"
	_error_banner_box.add_child(_error_title_label)

	_error_body_label = Label.new()
	_error_body_label.name = "BenchmarkErrorBody"
	_error_body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error_banner_box.add_child(_error_body_label)

	_error_retention_label = Label.new()
	_error_retention_label.name = "BenchmarkErrorRetentionLabel"
	_error_retention_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error_retention_label.visible = false
	_error_banner_box.add_child(_error_retention_label)

	_warning_banner_panel = PanelContainer.new()
	_warning_banner_panel.name = "BenchmarkComparabilityWarningBanner"
	_warning_banner_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_warning_banner_panel.visible = false
	add_child(_warning_banner_panel)

	_warning_banner_box = VBoxContainer.new()
	_warning_banner_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_warning_banner_panel.add_child(_warning_banner_box)

	_warning_title_label = Label.new()
	_warning_title_label.name = "BenchmarkWarningTitle"
	_warning_title_label.text = (
			"Comparison limitations — environments or settings differ "
			+ "(not equivalent)"
	)
	_warning_banner_box.add_child(_warning_title_label)

	_warning_body_label = Label.new()
	_warning_body_label.name = "BenchmarkWarningBody"
	_warning_body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_warning_banner_box.add_child(_warning_body_label)

	_save_notice_panel = PanelContainer.new()
	_save_notice_panel.name = "BenchmarkSaveNoticeBanner"
	_save_notice_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_save_notice_panel.visible = false
	add_child(_save_notice_panel)

	_save_notice_label = Label.new()
	_save_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_save_notice_panel.add_child(_save_notice_label)

	_empty_panel = PanelContainer.new()
	_empty_panel.name = "BenchmarksEmptyPanel"
	_empty_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_empty_panel)

	_empty_box = VBoxContainer.new()
	_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_panel.add_child(_empty_box)

	_empty_kicker = Label.new()
	_empty_kicker.text = "BENCHMARKS"
	_empty_box.add_child(_empty_kicker)

	_empty_heading = Label.new()
	_empty_heading.text = "No benchmarks discovered"
	_empty_box.add_child(_empty_heading)

	_empty_description = Label.new()
	_empty_description.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_box.add_child(_empty_description)

	_detail_box = VBoxContainer.new()
	_detail_box.name = "BenchmarkDetailsBox"
	_detail_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail_box.visible = false
	add_child(_detail_box)

	_eyebrow_row = HBoxContainer.new()
	_eyebrow_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail_box.add_child(_eyebrow_row)

	_eyebrow_label = Label.new()
	_eyebrow_label.name = "BenchmarkEyebrowLabel"
	_eyebrow_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_eyebrow_row.add_child(_eyebrow_label)

	_source_link_button = Button.new()
	_source_link_button.name = "BenchmarkSourceLinkButton"
	_source_link_button.focus_mode = Control.FOCUS_ALL
	_source_link_button.visible = false
	_source_link_button.pressed.connect(_on_source_link_pressed)
	_eyebrow_row.add_child(_source_link_button)

	_method_title_label = Label.new()
	_method_title_label.name = "BenchmarkMethodTitleLabel"
	_detail_box.add_child(_method_title_label)

	_pre_run_panel = PanelContainer.new()
	_pre_run_panel.name = "BenchmarkPreRunPanel"
	_pre_run_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_pre_run_panel.visible = false
	_detail_box.add_child(_pre_run_panel)

	_pre_run_label = Label.new()
	_pre_run_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_pre_run_panel.add_child(_pre_run_label)

	_metrics_section = VBoxContainer.new()
	_metrics_section.name = "BenchmarkMetricsSection"
	_metrics_section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail_box.add_child(_metrics_section)

	_kpi_row = HFlowContainer.new()
	_kpi_row.name = "BenchmarkKpiStrip"
	_kpi_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_metrics_section.add_child(_kpi_row)

	_kpi_median_value = _add_kpi_column("Median")
	_kpi_p95_value = _add_kpi_column("p95")
	_kpi_min_value = _add_kpi_column("Minimum")
	_kpi_max_value = _add_kpi_column("Maximum")
	_kpi_change_box = VBoxContainer.new()
	_kpi_change_box.name = "BenchmarkKpiMedianChange"
	_kpi_row.add_child(_kpi_change_box)
	var change_caption: Label = Label.new()
	change_caption.text = "Median change"
	_kpi_captions.append(change_caption)
	_kpi_change_box.add_child(change_caption)
	_kpi_change_value = Label.new()
	_kpi_change_value.name = "BenchmarkKpiChangeValue"
	_kpi_change_box.add_child(_kpi_change_value)

	_chart_header_row = HBoxContainer.new()
	_chart_header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_metrics_section.add_child(_chart_header_row)

	_chart_title_label = Label.new()
	_chart_title_label.text = "Time per iteration"
	_chart_header_row.add_child(_chart_title_label)

	_chart_unit_label = Label.new()
	_chart_unit_label.text = "µs"
	_chart_header_row.add_child(_chart_unit_label)

	var header_spacer: Control = Control.new()
	header_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_chart_header_row.add_child(header_spacer)

	_chart_warmup_note_label = Label.new()
	_chart_warmup_note_label.name = "BenchmarkWarmupNoteLabel"
	_chart_warmup_note_label.text = "Warmups excluded from measured samples"
	_chart_header_row.add_child(_chart_warmup_note_label)

	_sample_chart = BenchmarkSampleChart.new()
	_sample_chart.sample_inspected.connect(_on_sample_inspected)
	_metrics_section.add_child(_sample_chart)

	_chart_axis_row = HBoxContainer.new()
	_chart_axis_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_metrics_section.add_child(_chart_axis_row)

	_axis_start_label = Label.new()
	_axis_start_label.text = "Sample 1"
	_chart_axis_row.add_child(_axis_start_label)

	var left_spacer: Control = Control.new()
	left_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_chart_axis_row.add_child(left_spacer)

	_axis_legend_label = Label.new()
	_axis_legend_label.name = "BenchmarkBaselineLegendLabel"
	_chart_axis_row.add_child(_axis_legend_label)

	_axis_inspect_label = Label.new()
	_axis_inspect_label.name = "BenchmarkSampleInspectLabel"
	_axis_inspect_label.visible = false
	_chart_axis_row.add_child(_axis_inspect_label)

	var right_spacer: Control = Control.new()
	right_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_chart_axis_row.add_child(right_spacer)

	_axis_end_label = Label.new()
	_chart_axis_row.add_child(_axis_end_label)

	_results_table = BenchmarkResultsTable.new()
	_results_table.benchmark_selected.connect(_on_table_row_pressed)
	_detail_box.add_child(_results_table)


func _add_kpi_column(p_caption: String) -> Label:
	var box: VBoxContainer = VBoxContainer.new()
	_kpi_row.add_child(box)
	var caption: Label = Label.new()
	caption.text = p_caption
	_kpi_captions.append(caption)
	box.add_child(caption)
	var value_label: Label = Label.new()
	box.add_child(value_label)
	return value_label


func _on_table_row_pressed(p_benchmark_id: String) -> void:
	benchmark_selected.emit(p_benchmark_id)


func _on_source_link_pressed() -> void:
	if not _active_location.is_empty():
		open_source_requested.emit(Framing.clone_dict(_active_location))


func _on_sample_inspected(p_sample_index: int, p_duration_ns: int) -> void:
	if p_sample_index < 0:
		_axis_inspect_label.visible = false
		_axis_inspect_label.text = ""
		return
	_axis_inspect_label.visible = true
	_axis_inspect_label.text = "  ·  Sample %d: %s" % [
		p_sample_index + 1,
		BenchmarkViewModel.format_duration_ns(p_duration_ns),
	]
