## Native Godot 4.7 measured-sample bar chart with dashed baseline median line and keyboard focus.
@tool
extends Control

## Emitted when the user hovers or focuses a specific measured sample bar (`-1` when cleared).
signal sample_inspected(sample_index: int, duration_ns: int)

## Pure benchmark state model script for duration formatting.
const BenchmarkViewModel = preload("res://addons/gdtest_editor/benchmark_view_model.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")

var _ui_scale: float = 1.0
var _raw_samples_ns: PackedInt64Array = PackedInt64Array()
var _baseline_median_ns: int = 0
var _show_baseline: bool = false
var _hovered_index: int = -1
var _focused_index: int = -1
var _bar_rects: Array[Rect2] = []


func _init() -> void:
	name = "BenchmarkSampleChart"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	focus_mode = Control.FOCUS_ALL
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	_update_minimum_height()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_MOUSE_EXIT:
		if _hovered_index != -1:
			_hovered_index = -1
			_emit_active_sample()
			queue_redraw()
	elif p_what == NOTIFICATION_FOCUS_ENTER:
		if _focused_index < 0 and not _raw_samples_ns.is_empty():
			_focused_index = 0
			_emit_active_sample()
		queue_redraw()
	elif p_what == NOTIFICATION_FOCUS_EXIT:
		if _focused_index != -1:
			_focused_index = -1
			_emit_active_sample()
		queue_redraw()
	elif p_what == NOTIFICATION_THEME_CHANGED and is_node_ready():
		queue_redraw()


func _gui_input(p_event: InputEvent) -> void:
	if _raw_samples_ns.is_empty():
		return
	if p_event is InputEventMouseMotion:
		var motion: InputEventMouseMotion = p_event as InputEventMouseMotion
		var hit_index: int = _hit_test_bar(motion.position)
		if hit_index != _hovered_index:
			_hovered_index = hit_index
			_emit_active_sample()
			queue_redraw()
	elif p_event is InputEventKey:
		var key_event: InputEventKey = p_event as InputEventKey
		if not key_event.pressed:
			return
		var count: int = _raw_samples_ns.size()
		var current: int = _focused_index if _focused_index >= 0 else 0
		if key_event.keycode == KEY_LEFT:
			_focused_index = maxi(0, current - 1)
			_emit_active_sample()
			queue_redraw()
			accept_event()
		elif key_event.keycode == KEY_RIGHT:
			_focused_index = mini(count - 1, current + 1)
			_emit_active_sample()
			queue_redraw()
			accept_event()
		elif key_event.keycode == KEY_HOME:
			_focused_index = 0
			_emit_active_sample()
			queue_redraw()
			accept_event()
		elif key_event.keycode == KEY_END:
			_focused_index = count - 1
			_emit_active_sample()
			queue_redraw()
			accept_event()


func _draw() -> void:
	_bar_rects.clear()
	var chart_size: Vector2 = size
	if chart_size.x <= 4.0 or chart_size.y <= 4.0:
		return

	var border_color: Color = EditorThemeHelper.border_color(self)
	var grid_color: Color = Color(border_color.r, border_color.g, border_color.b, 0.42)
	var axis_color: Color = border_color.lightened(0.18)
	var accent_color: Color = EditorThemeHelper.accent_color(self)
	var bar_color: Color = accent_color.lerp(Color(0.51, 0.72, 0.93, 1.0), 0.35)
	var bar_highlight: Color = bar_color.lightened(0.20)
	var baseline_color: Color = EditorThemeHelper.warning_color(self)

	var top_padding: float = float(EditorThemeHelper.scaled_int(8.0, _ui_scale))
	var bottom_axis_y: float = chart_size.y - float(EditorThemeHelper.scaled_int(2.0, _ui_scale))
	var plot_height: float = maxf(16.0, bottom_axis_y - top_padding)
	var grid_lines: int = 4
	for step_index: int in range(grid_lines):
		var ratio: float = float(step_index) / float(grid_lines)
		var grid_y: float = top_padding + plot_height * ratio
		draw_line(
				Vector2(0.0, grid_y),
				Vector2(chart_size.x, grid_y),
				grid_color,
				maxf(1.0, _ui_scale)
		)

	draw_line(
			Vector2(0.0, bottom_axis_y),
			Vector2(chart_size.x, bottom_axis_y),
			axis_color,
			maxf(1.0, _ui_scale)
	)

	var sample_count: int = _raw_samples_ns.size()
	if sample_count <= 0:
		var muted: Color = EditorThemeHelper.muted_text_color(self)
		var label_font: Font = get_theme_default_font()
		var font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
		if label_font != null:
			var empty_text: String = "Run a benchmark to plot measured sample timings."
			var text_size: Vector2 = label_font.get_string_size(
					empty_text,
					HORIZONTAL_ALIGNMENT_CENTER,
					-1.0,
					font_size
			)
			draw_string(
					label_font,
					Vector2((chart_size.x - text_size.x) * 0.5, chart_size.y * 0.55),
					empty_text,
					HORIZONTAL_ALIGNMENT_LEFT,
					-1.0,
					font_size,
					muted
			)
		return

	var maximum_ns: float = _compute_scale_maximum_ns()
	var slot_width: float = chart_size.x / float(sample_count)
	var preferred_gap: float = float(EditorThemeHelper.scaled_int(4.0, _ui_scale))
	var gap_pixels: float = minf(
			preferred_gap,
			slot_width * 0.25
	) if sample_count > 1 and slot_width > 2.5 else 0.0
	var total_gap: float = gap_pixels * float(maxi(0, sample_count - 1))
	var step_bar_width: float = maxf(0.0, (chart_size.x - total_gap) / float(sample_count))
	var active_index: int = _hovered_index if _hovered_index >= 0 else _focused_index

	for index: int in range(sample_count):
		var value_ns: float = float(maxi(0, _raw_samples_ns[index]))
		var height_ratio: float = clampf(value_ns / maximum_ns, 0.0, 1.0)
		var bar_height: float = maxf(2.0, plot_height * height_ratio)
		var bar_x: float = float(index) * (step_bar_width + gap_pixels)
		var bar_width: float = minf(maxf(1.0, step_bar_width), maxf(0.0, chart_size.x - bar_x))
		var bar_y: float = bottom_axis_y - bar_height
		var bar_rect: Rect2 = Rect2(bar_x, bar_y, bar_width, bar_height)
		_bar_rects.append(bar_rect)
		var is_active: bool = index == active_index
		var fill: Color = bar_highlight if is_active else bar_color
		draw_rect(bar_rect, fill, true)
		if is_active:
			draw_rect(bar_rect, accent_color.lightened(0.35), false, maxf(1.5, _ui_scale))

	if _show_baseline and _baseline_median_ns > 0:
		var baseline_ratio: float = clampf(float(_baseline_median_ns) / maximum_ns, 0.0, 1.0)
		var baseline_y: float = bottom_axis_y - plot_height * baseline_ratio
		_draw_dashed_horizontal_line(
				0.0,
				chart_size.x,
				baseline_y,
				baseline_color,
				maxf(1.8, 1.8 * _ui_scale),
				float(EditorThemeHelper.scaled_int(6.0, _ui_scale)),
				float(EditorThemeHelper.scaled_int(4.0, _ui_scale))
		)

	if has_focus():
		draw_rect(
				Rect2(Vector2.ZERO, chart_size),
				Color(accent_color.r, accent_color.g, accent_color.b, 0.45),
				false,
				maxf(1.0, _ui_scale)
		)


## Configures the measured sample timings, optional baseline median, and active UI scale.
func set_chart_data(
		p_raw_samples_ns: PackedInt64Array,
		p_baseline_median_ns: int = 0,
		p_show_baseline: bool = false,
		p_scale: float = 1.0
) -> void:
	_raw_samples_ns = p_raw_samples_ns.duplicate()
	_baseline_median_ns = maxi(0, p_baseline_median_ns)
	_show_baseline = p_show_baseline and _baseline_median_ns > 0
	_ui_scale = maxf(0.5, p_scale)
	if _hovered_index >= _raw_samples_ns.size():
		_hovered_index = -1
	if _focused_index >= _raw_samples_ns.size():
		_focused_index = -1
	_update_minimum_height()
	_update_tooltip()
	queue_redraw()


## Applies active UI scale and refreshes chart height and theme colors.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	_update_minimum_height()
	queue_redraw()


## Returns the number of measured samples currently plotted (excluding warmups).
func get_plotted_sample_count() -> int:
	return _raw_samples_ns.size()


## Returns whether the dashed baseline median reference line is currently enabled.
func is_baseline_line_visible() -> bool:
	return _show_baseline and _baseline_median_ns > 0


## Returns the currently plotted baseline median duration in nanoseconds.
func get_baseline_median_ns() -> int:
	return _baseline_median_ns


## Returns the recommended axis unit label (`ns`, `µs`, `ms`, or `s`) for the plotted scale.
func get_axis_unit_label() -> String:
	var maximum_ns: float = _compute_scale_maximum_ns()
	if maximum_ns < 1000.0:
		return "ns"
	if maximum_ns < 10000000.0:
		return "µs"
	if maximum_ns < 1000000000.0:
		return "ms"
	return "s"


func _compute_scale_maximum_ns() -> float:
	var maximum_ns: int = _baseline_median_ns if _show_baseline else 0
	for sample_value: int in _raw_samples_ns:
		if sample_value > maximum_ns:
			maximum_ns = sample_value
	if maximum_ns <= 0:
		return 1.0
	return float(maximum_ns) * 1.12


func _hit_test_bar(p_position: Vector2) -> int:
	for index: int in range(_bar_rects.size()):
		var rect: Rect2 = _bar_rects[index]
		if p_position.x >= rect.position.x and p_position.x <= rect.position.x + rect.size.x:
			return index
	return -1


func _emit_active_sample() -> void:
	_update_tooltip()
	var active_index: int = _hovered_index if _hovered_index >= 0 else _focused_index
	if active_index >= 0 and active_index < _raw_samples_ns.size():
		sample_inspected.emit(active_index, _raw_samples_ns[active_index])
	else:
		sample_inspected.emit(-1, 0)


func _update_tooltip() -> void:
	var active_index: int = _hovered_index if _hovered_index >= 0 else _focused_index
	if active_index >= 0 and active_index < _raw_samples_ns.size():
		var sample_duration: String = BenchmarkViewModel.format_duration_ns(
				_raw_samples_ns[active_index]
		)
		var text: String = "Sample %d of %d · %s" % [
			active_index + 1,
			_raw_samples_ns.size(),
			sample_duration,
		]
		if _show_baseline and _baseline_median_ns > 0:
			text += "\nBaseline median: %s" % BenchmarkViewModel.format_duration_ns(
					_baseline_median_ns
			)
		tooltip_text = text
	elif not _raw_samples_ns.is_empty():
		tooltip_text = (
				"%d measured samples (warmups excluded). Hover or focus and press Left/Right "
				+ "arrows to inspect individual samples."
		) % _raw_samples_ns.size()
	else:
		tooltip_text = "No measured benchmark samples yet."


func _update_minimum_height() -> void:
	custom_minimum_size = Vector2(0.0, float(EditorThemeHelper.scaled_int(134.0, _ui_scale)))


func _draw_dashed_horizontal_line(
		p_start_x: float,
		p_end_x: float,
		p_y: float,
		p_color: Color,
		p_width: float,
		p_dash_length: float,
		p_gap_length: float
) -> void:
	var cursor_x: float = p_start_x
	var stride: float = maxf(2.0, p_dash_length + p_gap_length)
	while cursor_x < p_end_x:
		var segment_end: float = minf(p_end_x, cursor_x + p_dash_length)
		draw_line(Vector2(cursor_x, p_y), Vector2(segment_end, p_y), p_color, p_width)
		cursor_x += stride
