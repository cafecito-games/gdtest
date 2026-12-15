## Benchmarks left rail displaying grouped benchmark methods, scope selector, and baseline info.
@tool
extends VBoxContainer

## Emitted when the user selects one benchmark method by stable ID.
signal benchmark_selected(benchmark_id: String)
## Emitted when the user filters the rail by directory or file scope (empty means all).
signal scope_path_selected(scope_path: String)
## Emitted when the user requests choosing a baseline artifact JSON file.
signal choose_baseline_requested
## Emitted when the user requests running a specific directory or file scope directly.
signal run_scope_requested(scope_path: String)

## Pure benchmark state model script.
const BenchmarkViewModel = preload("res://addons/gdtest_editor/benchmark_view_model.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

var _ui_scale: float = 1.0
var _syncing_controls: bool = false
var _view_model: EditorViewModel
var _scope_option_paths: PackedStringArray = PackedStringArray()
var _row_buttons: Dictionary[String, Button] = {}

var _scope_row: HBoxContainer
var _scope_option: OptionButton
var _run_scope_button: Button
var _list_box: VBoxContainer
var _empty_label: Label
var _footer_separator: HSeparator
var _baseline_caption: Label
var _baseline_row: HBoxContainer
var _baseline_path_label: Label
var _choose_baseline_button: Button
var _info_notice_label: Label


func _init() -> void:
	name = "BenchmarkRail"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_build_layout()


## Synchronizes discovered benchmarks, latest medians/deltas, and baseline footer state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var benchmark_model: BenchmarkViewModel = _view_model.get_benchmark_view_model()
	_rebuild_scope_options(benchmark_model)
	_rebuild_benchmark_rows(benchmark_model)

	var display_baseline: String = benchmark_model.baseline_path.strip_edges()
	if display_baseline.is_empty():
		display_baseline = "No baseline selected"
	_baseline_path_label.text = display_baseline
	_baseline_path_label.tooltip_text = display_baseline
	_choose_baseline_button.disabled = benchmark_model.is_running()
	_run_scope_button.disabled = (
			not _view_model.can_execute_tests()
			or benchmark_model.is_running()
			or benchmark_model.selected_scope_path.is_empty()
	)
	_run_scope_button.visible = not benchmark_model.selected_scope_path.is_empty()
	_apply_static_theme()


## Refreshes typography, spacing, and row colors for the active Godot editor theme.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	_apply_static_theme()
	if _view_model != null:
		_rebuild_benchmark_rows(_view_model.get_benchmark_view_model())


func _apply_static_theme() -> void:
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.82)
	var button_height: float = float(EditorThemeHelper.scaled_int(26.0, _ui_scale))

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(8.0, _ui_scale))
	_list_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(4.0, _ui_scale)
	)
	_scope_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	_scope_option.add_theme_font_size_override(&"font_size", caption_font_size)
	_scope_option.custom_minimum_size = Vector2(0.0, button_height)

	_run_scope_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 6.0)
	)
	_run_scope_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 6.0)
	)
	_run_scope_button.add_theme_color_override(&"font_color", EditorThemeHelper.accent_color(self))
	_run_scope_button.add_theme_font_size_override(&"font_size", caption_font_size)

	_empty_label.add_theme_color_override(&"font_color", muted_text)
	_empty_label.add_theme_font_size_override(&"font_size", compact_font_size)

	_baseline_caption.add_theme_color_override(&"font_color", muted_text)
	_baseline_caption.add_theme_font_size_override(&"font_size", caption_font_size)
	_baseline_path_label.add_theme_color_override(&"font_color", primary_text)
	_baseline_path_label.add_theme_font_size_override(&"font_size", compact_font_size)

	_choose_baseline_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, false)
	)
	_choose_baseline_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, true)
	)
	_choose_baseline_button.add_theme_color_override(&"font_color", primary_text)
	_choose_baseline_button.add_theme_font_size_override(&"font_size", caption_font_size)
	_choose_baseline_button.custom_minimum_size = Vector2(0.0, button_height)

	_info_notice_label.add_theme_color_override(&"font_color", muted_text)
	_info_notice_label.add_theme_font_size_override(&"font_size", caption_font_size)


## Returns the clickable rail button for a given benchmark ID, or null if absent.
func get_benchmark_button(p_benchmark_id: String) -> Button:
	if _row_buttons.has(p_benchmark_id):
		return _row_buttons[p_benchmark_id]
	return null


## Returns the baseline Choose button for automated verification.
func get_choose_baseline_button() -> Button:
	return _choose_baseline_button


## Returns the scope filter OptionButton for automated verification.
func get_scope_option_button() -> OptionButton:
	return _scope_option


func _build_layout() -> void:
	_scope_row = HBoxContainer.new()
	_scope_row.name = "BenchmarkScopeRow"
	_scope_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scope_row.visible = false
	add_child(_scope_row)

	_scope_option = OptionButton.new()
	_scope_option.name = "BenchmarkScopeOption"
	_scope_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scope_option.clip_text = true
	_scope_option.item_selected.connect(_on_scope_item_selected)
	_scope_row.add_child(_scope_option)

	_run_scope_button = Button.new()
	_run_scope_button.name = "BenchmarkRunScopeButton"
	_run_scope_button.text = "▷"
	_run_scope_button.tooltip_text = "Run all benchmarks in this selected scope."
	_run_scope_button.visible = false
	_run_scope_button.pressed.connect(_on_run_scope_pressed)
	_scope_row.add_child(_run_scope_button)

	_list_box = VBoxContainer.new()
	_list_box.name = "BenchmarkListBox"
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_list_box)

	_empty_label = Label.new()
	_empty_label.name = "BenchmarkRailEmptyLabel"
	_empty_label.text = "No *.bench.gd benchmarks discovered yet."
	_empty_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_label.visible = false
	add_child(_empty_label)

	_footer_separator = HSeparator.new()
	add_child(_footer_separator)

	_baseline_caption = Label.new()
	_baseline_caption.name = "BenchmarkBaselineCaption"
	_baseline_caption.text = "Baseline"
	add_child(_baseline_caption)

	_baseline_row = HBoxContainer.new()
	_baseline_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_baseline_row)

	_baseline_path_label = Label.new()
	_baseline_path_label.name = "BenchmarkBaselinePathLabel"
	_baseline_path_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_baseline_path_label.clip_text = true
	_baseline_path_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_baseline_path_label.text = BenchmarkViewModel.DEFAULT_BASELINE_FILENAME
	_baseline_row.add_child(_baseline_path_label)

	_choose_baseline_button = Button.new()
	_choose_baseline_button.name = "BenchmarkChooseBaselineButton"
	_choose_baseline_button.text = "Choose..."
	_choose_baseline_button.focus_mode = Control.FOCUS_ALL
	_choose_baseline_button.tooltip_text = "Choose a benchmark baseline JSON artifact."
	_choose_baseline_button.pressed.connect(_on_choose_baseline_pressed)
	_baseline_row.add_child(_choose_baseline_button)

	_info_notice_label = Label.new()
	_info_notice_label.name = "BenchmarkInformationalNoticeLabel"
	_info_notice_label.text = "Positive deltas mean slower execution. Comparisons are informational."
	_info_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_info_notice_label)


func _rebuild_scope_options(p_model: BenchmarkViewModel) -> void:
	var directories: PackedStringArray = p_model.get_directories()
	var files: Array[Dictionary] = p_model.get_discovered_files()
	var show_picker: bool = directories.size() > 1 or files.size() > 1
	_scope_row.visible = show_picker
	if not show_picker:
		return

	_syncing_controls = true
	_scope_option.clear()
	_scope_option_paths = PackedStringArray()
	_scope_option.add_item("All benchmarks")
	_scope_option_paths.append("")
	var selected_index: int = 0
	for directory_name: String in directories:
		_scope_option.add_item("%s/" % directory_name)
		_scope_option_paths.append(directory_name)
		if p_model.selected_scope_path == directory_name:
			selected_index = _scope_option_paths.size() - 1
	for file_variant: Variant in files:
		var file_entry: Dictionary[String, Variant] = Framing.to_string_dict(file_variant)
		var file_path: String = str(file_entry.get("path", ""))
		if file_path.is_empty():
			continue
		_scope_option.add_item(file_path)
		_scope_option_paths.append(file_path)
		if p_model.selected_scope_path == file_path:
			selected_index = _scope_option_paths.size() - 1
	_scope_option.select(selected_index)
	_syncing_controls = false


func _rebuild_benchmark_rows(p_model: BenchmarkViewModel) -> void:
	for child: Node in _list_box.get_children():
		_list_box.remove_child(child)
		child.queue_free()
	_row_buttons.clear()

	var entries: Array[Dictionary] = p_model.get_visible_benchmarks()
	_empty_label.visible = entries.is_empty()
	if entries.is_empty():
		return

	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var surface: Color = EditorThemeHelper.rail_surface_color(self)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var bold_font: Font = EditorThemeHelper.bold_font(self)
	var added_ids: PackedStringArray = p_model.get_added_ids()

	var has_group: bool = false
	var current_group: String = ""
	for entry_variant: Variant in entries:
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		var directory_name: String = str(entry.get("directory", ""))
		var group_title: String = (
				"%s/" % directory_name.to_upper() if not directory_name.is_empty()
				else "BENCHMARKS"
		)
		if not has_group or group_title != current_group:
			has_group = true
			current_group = group_title
			var header: Label = Label.new()
			header.text = group_title
			header.add_theme_color_override(&"font_color", muted_text)
			header.add_theme_font_size_override(&"font_size", caption_font_size)
			if bold_font != null:
				header.add_theme_font_override(&"font", bold_font)
			if _list_box.get_child_count() > 0:
				var top_spacer: Control = Control.new()
				top_spacer.custom_minimum_size = Vector2(
						0.0,
						float(EditorThemeHelper.scaled_int(6.0, _ui_scale))
				)
				_list_box.add_child(top_spacer)
			_list_box.add_child(header)

		var benchmark_id: String = str(entry.get("id", ""))
		var is_selected: bool = benchmark_id == p_model.selected_benchmark_id
		var row_button: Button = _create_benchmark_row_button(
				entry,
				p_model,
				is_selected,
				added_ids.has(benchmark_id),
				surface,
				primary_text,
				muted_text,
				accent,
				compact_font_size,
				caption_font_size
		)
		_list_box.add_child(row_button)
		_row_buttons[benchmark_id] = row_button


func _create_benchmark_row_button(
		p_entry: Dictionary[String, Variant],
		p_model: BenchmarkViewModel,
		p_selected: bool,
		p_is_added: bool,
		p_surface: Color,
		p_primary_text: Color,
		p_muted_text: Color,
		p_accent: Color,
		p_title_font_size: int,
		p_meta_font_size: int
) -> Button:
	var benchmark_id: String = str(p_entry.get("id", ""))
	var display_slug: String = str(p_entry.get("display_slug", benchmark_id))
	var row_button: Button = Button.new()
	row_button.name = "BenchmarkRow_%s" % display_slug
	row_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row_button.focus_mode = Control.FOCUS_ALL
	row_button.custom_minimum_size = Vector2(
			0.0,
			float(EditorThemeHelper.scaled_int(46.0, _ui_scale))
	)
	row_button.tooltip_text = "%s\n%s" % [str(p_entry.get("file", "")), benchmark_id]

	var active_fill: Color = p_surface.lerp(p_accent, 0.22)
	var hover_fill: Color = p_surface.lerp(p_primary_text, 0.08)
	var normal_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			active_fill if p_selected else Color(0.0, 0.0, 0.0, 0.0),
			Color(0.0, 0.0, 0.0, 0.0),
			_ui_scale,
			9.0,
			6.0,
			0.0,
			0.0,
			4.0
	)
	var hover_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			active_fill.lightened(0.06) if p_selected else hover_fill,
			Color(0.0, 0.0, 0.0, 0.0),
			_ui_scale,
			9.0,
			6.0,
			0.0,
			0.0,
			4.0
	)
	row_button.add_theme_stylebox_override(&"normal", normal_style)
	row_button.add_theme_stylebox_override(&"pressed", normal_style)
	row_button.add_theme_stylebox_override(&"hover", hover_style)
	row_button.pressed.connect(_on_benchmark_row_pressed.bind(benchmark_id))

	var margin: MarginContainer = MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var horizontal_padding: int = EditorThemeHelper.scaled_int(9.0, _ui_scale)
	var vertical_padding: int = EditorThemeHelper.scaled_int(5.0, _ui_scale)
	margin.add_theme_constant_override(&"margin_left", horizontal_padding)
	margin.add_theme_constant_override(&"margin_right", horizontal_padding)
	margin.add_theme_constant_override(&"margin_top", vertical_padding)
	margin.add_theme_constant_override(&"margin_bottom", vertical_padding)
	row_button.add_child(margin)

	var column: VBoxContainer = VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(2.0, _ui_scale))
	margin.add_child(column)

	var title_label: Label = Label.new()
	title_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_label.text = display_slug
	title_label.clip_text = true
	title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_label.add_theme_color_override(&"font_color", p_accent if p_selected else p_primary_text)
	title_label.add_theme_font_size_override(&"font_size", p_title_font_size)
	column.add_child(title_label)

	var meta_row: HBoxContainer = HBoxContainer.new()
	meta_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	meta_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	column.add_child(meta_row)

	var result_entry: Dictionary[String, Variant] = p_model.get_result_for_id(benchmark_id)
	var median_label: Label = Label.new()
	median_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	median_label.add_theme_color_override(&"font_color", p_muted_text)
	median_label.add_theme_font_size_override(&"font_size", p_meta_font_size)
	if result_entry.is_empty():
		median_label.text = "Not run"
	else:
		var samples_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(
				result_entry.get("samples")
		)
		median_label.text = BenchmarkViewModel.format_duration_ns(
				int(samples_dictionary.get("median_ns", 0))
		)
	meta_row.add_child(median_label)

	if p_model.compare_enabled and p_model.has_comparison and not result_entry.is_empty():
		var delta_entry: Dictionary[String, Variant] = p_model.get_comparison_for_id(benchmark_id)
		var delta_label: Label = Label.new()
		delta_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		delta_label.add_theme_font_size_override(&"font_size", p_meta_font_size)
		if not delta_entry.is_empty():
			var delta_ns: int = int(delta_entry.get("delta_ns", 0))
			var delta_percent: float = float(delta_entry.get("delta_percent", 0.0))
			var polarity: String = BenchmarkViewModel.classify_delta(delta_ns, delta_percent)
			delta_label.text = BenchmarkViewModel.format_delta_percent(delta_percent)
			delta_label.add_theme_color_override(
					&"font_color",
					EditorThemeHelper.warning_color(
							self
					) if polarity == "slower" else EditorThemeHelper.success_color(
							self
					) if polarity == "faster" else p_muted_text
			)
			meta_row.add_child(delta_label)
		elif p_is_added:
			delta_label.text = "New"
			delta_label.add_theme_color_override(&"font_color", p_accent)
			meta_row.add_child(delta_label)

	return row_button


func _on_benchmark_row_pressed(p_benchmark_id: String) -> void:
	benchmark_selected.emit(p_benchmark_id)


func _on_scope_item_selected(p_index: int) -> void:
	if _syncing_controls:
		return
	if p_index >= 0 and p_index < _scope_option_paths.size():
		scope_path_selected.emit(_scope_option_paths[p_index])


func _on_run_scope_pressed() -> void:
	if _view_model == null:
		return
	var scope_path: String = _view_model.get_benchmark_view_model().selected_scope_path
	if not scope_path.is_empty():
		run_scope_requested.emit(scope_path)


func _on_choose_baseline_pressed() -> void:
	choose_baseline_requested.emit()
