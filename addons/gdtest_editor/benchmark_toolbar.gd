## Benchmarks top control bar with sample settings, baseline actions, and Run/Stop triggers.
@tool
extends HBoxContainer

## Emitted when the user adjusts warmup, measured sample, or iteration settings.
signal sample_settings_changed(warmup: int, samples: int, iterations: int)
## Emitted when the user toggles informational baseline comparison.
signal compare_baseline_toggled(enabled: bool)
## Emitted when the user requests opening the Save Baseline confirmation dialog.
signal save_baseline_requested
## Emitted when the user clicks `Run all` to execute every discovered benchmark.
signal run_all_requested
## Emitted when the user clicks `Run benchmark` (selected scope) or `Stop` while running.
signal run_selected_or_stop_requested

## Pure benchmark state model script.
const BenchmarkViewModel = preload("res://addons/gdtest_editor/benchmark_view_model.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")

var _ui_scale: float = 1.0
var _syncing_controls: bool = false
var _has_applied_theme: bool = false
var _styled_compare_active: bool = false
var _styled_is_running: bool = false

var _title_label: Label
var _settings_row: HBoxContainer
var _warmup_spin: SpinBox
var _warmup_unit_label: Label
var _warmup_dot: Label
var _samples_spin: SpinBox
var _samples_unit_label: Label
var _samples_dot: Label
var _iterations_spin: SpinBox
var _iterations_unit_label: Label
var _progress_label: Label
var _spacer: Control
var _compare_button: Button
var _save_baseline_button: Button
var _run_all_button: Button
var _run_primary_button: Button


func _init() -> void:
	name = "BenchmarkToolbar"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	clip_contents = true
	_build_layout()


func _notification(p_what: int) -> void:
	if (
			(p_what == NOTIFICATION_RESIZED or p_what == NOTIFICATION_VISIBILITY_CHANGED)
			and is_node_ready()
	):
		_update_responsive_layout()


## Synchronizes sample controls, comparison toggle, and run/stop button states with the view model.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	if p_view_model == null:
		return
	var benchmark_model: BenchmarkViewModel = p_view_model.get_benchmark_view_model()
	var can_execute: bool = p_view_model.can_execute_tests()
	var is_running: bool = benchmark_model.is_running()
	var has_benchmarks: bool = not benchmark_model.get_visible_benchmarks().is_empty()

	_syncing_controls = true
	if roundi(_warmup_spin.value) != benchmark_model.warmup:
		_warmup_spin.value = float(benchmark_model.warmup)
	if roundi(_samples_spin.value) != benchmark_model.samples:
		_samples_spin.value = float(benchmark_model.samples)
	if roundi(_iterations_spin.value) != benchmark_model.iterations:
		_iterations_spin.value = float(benchmark_model.iterations)
	_warmup_unit_label.text = "warmup" if benchmark_model.warmup == 1 else "warmups"
	_samples_unit_label.text = "sample" if benchmark_model.samples == 1 else "samples"
	_iterations_unit_label.text = "iteration" if benchmark_model.iterations == 1 else "iterations"
	_compare_button.set_pressed_no_signal(benchmark_model.compare_enabled)
	_syncing_controls = false

	_warmup_spin.editable = not is_running
	_samples_spin.editable = not is_running
	_iterations_spin.editable = not is_running

	_compare_button.text = (
			"✓ Compare baseline" if benchmark_model.compare_enabled
			else "Compare baseline"
	)
	_compare_button.disabled = is_running
	_compare_button.tooltip_text = (
			(
					"Informational baseline comparison enabled (--compare %s)."
					% benchmark_model.baseline_path
			) if benchmark_model.compare_enabled
			else "Enable informational comparison against the selected baseline JSON file."
	)

	_save_baseline_button.disabled = not can_execute or is_running or not has_benchmarks
	_save_baseline_button.tooltip_text = _save_baseline_tooltip(
			p_view_model,
			can_execute,
			is_running,
			has_benchmarks
	)

	_run_all_button.disabled = not can_execute or is_running or not has_benchmarks
	_run_all_button.tooltip_text = _run_all_tooltip(
			p_view_model,
			can_execute,
			is_running,
			has_benchmarks
	)

	if is_running:
		_run_primary_button.text = "Stopping..." if benchmark_model.cancel_pending else "Stop"
		_run_primary_button.disabled = benchmark_model.cancel_pending
		_run_primary_button.tooltip_text = (
				"Waiting for the active benchmark run to stop cleanly." if benchmark_model.cancel_pending
				else "Stop the active benchmark run without modifying any saved baseline."
		)
		_progress_label.visible = true
		_progress_label.text = _format_live_progress(benchmark_model)
	else:
		var selected: Dictionary[String, Variant] = benchmark_model.get_selected_benchmark()
		_run_primary_button.text = "▷  Run benchmark"
		_run_primary_button.disabled = not can_execute or not has_benchmarks
		_run_primary_button.tooltip_text = _run_primary_tooltip(
				p_view_model,
				selected,
				can_execute,
				has_benchmarks
		)
		_progress_label.visible = false
		_progress_label.text = ""

	if _has_applied_theme:
		if benchmark_model.compare_enabled != _styled_compare_active:
			_apply_compare_button_style(benchmark_model.compare_enabled)
		if is_running != _styled_is_running:
			_apply_primary_button_style(is_running)


## Applies Godot editor theme tokens, typography, and scale to all toolbar controls.
func apply_theme(p_scale: float, p_is_running: bool) -> void:
	_ui_scale = maxf(0.5, p_scale)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var bold_font: Font = EditorThemeHelper.bold_font(self)
	var body_font_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, _ui_scale))
	_settings_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	_title_label.add_theme_color_override(&"font_color", primary_text)
	_title_label.add_theme_font_size_override(&"font_size", body_font_size)
	if bold_font != null:
		_title_label.add_theme_font_override(&"font", bold_font)

	for unit_label: Label in [
		_warmup_unit_label,
		_warmup_dot,
		_samples_unit_label,
		_samples_dot,
		_iterations_unit_label,
	]:
		unit_label.add_theme_color_override(&"font_color", muted_text)
		unit_label.add_theme_font_size_override(&"font_size", compact_font_size)

	_style_spin_box(_warmup_spin, compact_font_size, button_height)
	_style_spin_box(_samples_spin, compact_font_size, button_height)
	_style_spin_box(_iterations_spin, compact_font_size, button_height)

	_progress_label.add_theme_color_override(&"font_color", EditorThemeHelper.accent_color(self))
	_progress_label.add_theme_font_size_override(&"font_size", compact_font_size)

	_apply_compare_button_style(_compare_button.button_pressed)
	_compare_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_compare_button.custom_minimum_size = Vector2(0.0, button_height)

	_save_baseline_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, false)
	)
	_save_baseline_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, true)
	)
	_save_baseline_button.add_theme_color_override(&"font_color", primary_text)
	_save_baseline_button.add_theme_color_override(&"font_disabled_color", muted_text)
	_save_baseline_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_save_baseline_button.custom_minimum_size = Vector2(0.0, button_height)

	_run_all_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 8.0)
	)
	_run_all_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 8.0)
	)
	_run_all_button.add_theme_color_override(&"font_color", primary_text)
	_run_all_button.add_theme_color_override(&"font_disabled_color", muted_text)
	_run_all_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_run_all_button.custom_minimum_size = Vector2(0.0, button_height)

	_run_primary_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_run_primary_button.custom_minimum_size = Vector2(0.0, button_height)
	_apply_primary_button_style(p_is_running)

	_has_applied_theme = true
	_update_responsive_layout()


## Returns whether all benchmark execution buttons are currently disabled.
func are_execution_actions_disabled() -> bool:
	return _run_primary_button.disabled and _run_all_button.disabled


## Returns the Warmups SpinBox for automated verification.
func get_warmup_spin_box() -> SpinBox:
	return _warmup_spin


## Returns the Samples SpinBox for automated verification.
func get_samples_spin_box() -> SpinBox:
	return _samples_spin


## Returns the Iterations SpinBox for automated verification.
func get_iterations_spin_box() -> SpinBox:
	return _iterations_spin


## Returns the Compare baseline toggle button for automated verification.
func get_compare_button() -> Button:
	return _compare_button


## Returns the Save baseline button for automated verification.
func get_save_baseline_button() -> Button:
	return _save_baseline_button


## Returns the Run all benchmarks button for automated verification.
func get_run_all_button() -> Button:
	return _run_all_button


## Returns the primary Run benchmark / Stop button for automated verification.
func get_run_primary_button() -> Button:
	return _run_primary_button


func _style_spin_box(p_spin: SpinBox, p_font_size: int, p_height: float) -> void:
	p_spin.custom_minimum_size = Vector2(0.0, p_height)
	var line_edit: LineEdit = p_spin.get_line_edit()
	if line_edit != null:
		line_edit.add_theme_font_size_override(&"font_size", p_font_size)
		line_edit.add_theme_color_override(
				&"font_color",
				EditorThemeHelper.primary_text_color(self)
		)


func _apply_compare_button_style(p_active: bool) -> void:
	_styled_compare_active = p_active
	var accent: Color = EditorThemeHelper.accent_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var normal_style: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			p_active,
			false
	)
	var hover_style: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			p_active,
			true
	)
	_compare_button.add_theme_stylebox_override(&"normal", normal_style)
	_compare_button.add_theme_stylebox_override(&"pressed", normal_style)
	_compare_button.add_theme_stylebox_override(&"hover", hover_style)
	_compare_button.add_theme_stylebox_override(&"hover_pressed", hover_style)
	_compare_button.add_theme_color_override(&"font_color", accent if p_active else primary_text)
	_compare_button.add_theme_color_override(&"font_pressed_color", accent)


func _apply_primary_button_style(p_is_running: bool) -> void:
	_styled_is_running = p_is_running
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	if p_is_running:
		var error_color: Color = EditorThemeHelper.error_color(self)
		var surface: Color = EditorThemeHelper.surface_color(self)
		var stop_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
				surface.lerp(error_color, 0.22),
				error_color,
				_ui_scale,
				12.0,
				5.0,
				0.0,
				1.0,
				4.0
		)
		_run_primary_button.add_theme_stylebox_override(&"normal", stop_style)
		_run_primary_button.add_theme_stylebox_override(&"hover", stop_style)
		_run_primary_button.add_theme_stylebox_override(&"pressed", stop_style)
		_run_primary_button.add_theme_stylebox_override(&"disabled", stop_style)
		_run_primary_button.add_theme_color_override(&"font_color", error_color)
		_run_primary_button.add_theme_color_override(&"font_hover_color", error_color)
		_run_primary_button.add_theme_color_override(&"font_pressed_color", error_color)
		_run_primary_button.add_theme_color_override(&"font_disabled_color", muted_text)
		return
	var foreground: Color = EditorThemeHelper.primary_button_foreground(self)
	_run_primary_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, false, false)
	)
	_run_primary_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, true, false)
	)
	_run_primary_button.add_theme_stylebox_override(
			&"pressed",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, true, false)
	)
	_run_primary_button.add_theme_stylebox_override(
			&"disabled",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, false, true)
	)
	_run_primary_button.add_theme_color_override(&"font_color", foreground)
	_run_primary_button.add_theme_color_override(&"font_hover_color", foreground)
	_run_primary_button.add_theme_color_override(&"font_pressed_color", foreground)
	_run_primary_button.add_theme_color_override(&"font_disabled_color", muted_text)


func _build_layout() -> void:
	_title_label = Label.new()
	_title_label.name = "BenchmarksTitleLabel"
	_title_label.text = "Benchmarks"
	add_child(_title_label)

	_settings_row = HBoxContainer.new()
	_settings_row.name = "BenchmarkSettingsRow"
	add_child(_settings_row)

	_warmup_spin = SpinBox.new()
	_warmup_spin.name = "BenchmarkWarmupSpinBox"
	_warmup_spin.min_value = 0.0
	_warmup_spin.max_value = 1000.0
	_warmup_spin.step = 1.0
	_warmup_spin.rounded = true
	_warmup_spin.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_warmup_spin.value = float(BenchmarkViewModel.DEFAULT_WARMUP)
	_warmup_spin.tooltip_text = "Discarded warmups before timed samples (--warmup)."
	_warmup_spin.value_changed.connect(_on_setting_changed)
	_settings_row.add_child(_warmup_spin)

	_warmup_unit_label = Label.new()
	_warmup_unit_label.text = "warmups"
	_settings_row.add_child(_warmup_unit_label)

	_warmup_dot = Label.new()
	_warmup_dot.text = "·"
	_settings_row.add_child(_warmup_dot)

	_samples_spin = SpinBox.new()
	_samples_spin.name = "BenchmarkSamplesSpinBox"
	_samples_spin.min_value = 1.0
	_samples_spin.max_value = 10000.0
	_samples_spin.step = 1.0
	_samples_spin.rounded = true
	_samples_spin.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_samples_spin.value = float(BenchmarkViewModel.DEFAULT_SAMPLES)
	_samples_spin.tooltip_text = "Measured samples plotted in chart and stats (--samples)."
	_samples_spin.value_changed.connect(_on_setting_changed)
	_settings_row.add_child(_samples_spin)

	_samples_unit_label = Label.new()
	_samples_unit_label.text = "samples"
	_settings_row.add_child(_samples_unit_label)

	_samples_dot = Label.new()
	_samples_dot.text = "·"
	_settings_row.add_child(_samples_dot)

	_iterations_spin = SpinBox.new()
	_iterations_spin.name = "BenchmarkIterationsSpinBox"
	_iterations_spin.min_value = 1.0
	_iterations_spin.max_value = 1000000.0
	_iterations_spin.step = 1.0
	_iterations_spin.rounded = true
	_iterations_spin.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_iterations_spin.value = float(BenchmarkViewModel.DEFAULT_ITERATIONS)
	_iterations_spin.tooltip_text = "Method invocations normalized per measured sample (--iterations)."
	_iterations_spin.value_changed.connect(_on_setting_changed)
	_settings_row.add_child(_iterations_spin)

	_iterations_unit_label = Label.new()
	_iterations_unit_label.text = "iteration"
	_settings_row.add_child(_iterations_unit_label)

	_progress_label = Label.new()
	_progress_label.name = "BenchmarkProgressLabel"
	_progress_label.visible = false
	_progress_label.clip_text = true
	_progress_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(_progress_label)

	_spacer = Control.new()
	_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_spacer)

	_compare_button = Button.new()
	_compare_button.name = "BenchmarkCompareToggle"
	_compare_button.text = "✓ Compare baseline"
	_compare_button.toggle_mode = true
	_compare_button.button_pressed = true
	_compare_button.focus_mode = Control.FOCUS_ALL
	_compare_button.toggled.connect(_on_compare_toggled)
	add_child(_compare_button)

	_save_baseline_button = Button.new()
	_save_baseline_button.name = "BenchmarkSaveBaselineButton"
	_save_baseline_button.text = "Save baseline..."
	_save_baseline_button.focus_mode = Control.FOCUS_ALL
	_save_baseline_button.pressed.connect(_on_save_baseline_pressed)
	add_child(_save_baseline_button)

	_run_all_button = Button.new()
	_run_all_button.name = "BenchmarkRunAllButton"
	_run_all_button.text = "▷  Run all"
	_run_all_button.focus_mode = Control.FOCUS_ALL
	_run_all_button.pressed.connect(_on_run_all_pressed)
	add_child(_run_all_button)

	_run_primary_button = Button.new()
	_run_primary_button.name = "BenchmarkRunPrimaryButton"
	_run_primary_button.text = "▷  Run benchmark"
	_run_primary_button.focus_mode = Control.FOCUS_ALL
	_run_primary_button.pressed.connect(_on_run_primary_pressed)
	add_child(_run_primary_button)


func _update_responsive_layout() -> void:
	if _settings_row == null or _run_primary_button == null:
		return
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
	var parent_control: Control = get_parent_control()
	var available_width: float = (
			parent_control.size.x if parent_control != null and parent_control.size.x > 0.0
			else size.x
	)
	var wide_threshold: float = float(EditorThemeHelper.scaled_int(960.0, _ui_scale))
	var medium_threshold: float = float(EditorThemeHelper.scaled_int(760.0, _ui_scale))
	var is_wide: bool = available_width >= wide_threshold
	var is_medium: bool = available_width >= medium_threshold and not is_wide
	var is_narrow: bool = available_width < medium_threshold

	_title_label.visible = is_wide
	_run_all_button.visible = not is_narrow
	_spacer.visible = is_wide
	_settings_row.visible = not is_narrow
	_warmup_dot.visible = is_wide
	_samples_dot.visible = is_wide

	if is_wide:
		_warmup_spin.custom_minimum_size = Vector2(
				float(EditorThemeHelper.scaled_int(56.0, _ui_scale)),
				button_height
		)
		_samples_spin.custom_minimum_size = Vector2(
				float(EditorThemeHelper.scaled_int(64.0, _ui_scale)),
				button_height
		)
		_iterations_spin.custom_minimum_size = Vector2(
				float(EditorThemeHelper.scaled_int(56.0, _ui_scale)),
				button_height
		)
	elif is_medium:
		var compact_spin: float = float(EditorThemeHelper.scaled_int(46.0, _ui_scale))
		_warmup_spin.custom_minimum_size = Vector2(compact_spin, button_height)
		_samples_spin.custom_minimum_size = Vector2(compact_spin, button_height)
		_iterations_spin.custom_minimum_size = Vector2(compact_spin, button_height)
	else:
		_warmup_spin.custom_minimum_size = Vector2(0.0, button_height)
		_samples_spin.custom_minimum_size = Vector2(0.0, button_height)
		_iterations_spin.custom_minimum_size = Vector2(0.0, button_height)

	for button: Button in [
		_compare_button,
		_save_baseline_button,
		_run_all_button,
		_run_primary_button,
	]:
		button.clip_text = not is_wide
		button.text_overrun_behavior = (
				TextServer.OVERRUN_NO_TRIMMING if is_wide
				else TextServer.OVERRUN_TRIM_ELLIPSIS
		)
		button.size_flags_horizontal = (
				Control.SIZE_SHRINK_BEGIN if is_wide
				else Control.SIZE_EXPAND_FILL
		)


static func _save_baseline_tooltip(
		p_view_model: EditorViewModel,
		p_can_execute: bool,
		p_is_running: bool,
		p_has_benchmarks: bool
) -> String:
	if not p_can_execute:
		return p_view_model.execution_disabled_reason()
	if p_is_running:
		return "Wait for the active benchmark run to finish."
	if not p_has_benchmarks:
		return "Discover at least one *.bench.gd file before saving a baseline."
	return "Run a fresh benchmark execution and atomically write a trusted baseline JSON."


static func _run_all_tooltip(
		p_view_model: EditorViewModel,
		p_can_execute: bool,
		p_is_running: bool,
		p_has_benchmarks: bool
) -> String:
	if not p_can_execute:
		return p_view_model.execution_disabled_reason()
	if p_is_running:
		return "A benchmark run is already active."
	if not p_has_benchmarks:
		return "No discovered benchmarks available."
	return "Run all discovered benchmarks with current warmup, sample, and iteration counts."


static func _run_primary_tooltip(
		p_view_model: EditorViewModel,
		p_selected: Dictionary[String, Variant],
		p_can_execute: bool,
		p_has_benchmarks: bool
) -> String:
	if not p_can_execute:
		return p_view_model.execution_disabled_reason()
	if not p_has_benchmarks:
		return "No discovered benchmarks available."
	if not p_selected.is_empty():
		return "Run '%s' via gdtest bench." % str(p_selected.get("display_slug", "benchmark"))
	return "Run benchmarks via gdtest bench."


static func _format_live_progress(p_model: BenchmarkViewModel) -> String:
	if p_model.cancel_pending:
		return "Stopping benchmark..."
	var label: String = p_model.current_benchmark_name
	if label.is_empty():
		return "Running benchmarks..."
	if p_model.current_sample_index > 0:
		var phase: String = "warmup" if p_model.current_sample_warmup else "sample"
		var total: int = p_model.warmup if p_model.current_sample_warmup else p_model.samples
		return "%s · %s %d/%d" % [label, phase, p_model.current_sample_index, maxi(1, total)]
	return "Running %s..." % label


func _on_setting_changed(_value: float) -> void:
	if _syncing_controls:
		return
	sample_settings_changed.emit(
			maxi(0, roundi(_warmup_spin.value)),
			maxi(1, roundi(_samples_spin.value)),
			maxi(1, roundi(_iterations_spin.value))
	)


func _on_compare_toggled(p_pressed: bool) -> void:
	if _syncing_controls:
		return
	compare_baseline_toggled.emit(p_pressed)


func _on_save_baseline_pressed() -> void:
	save_baseline_requested.emit()


func _on_run_all_pressed() -> void:
	run_all_requested.emit()


func _on_run_primary_pressed() -> void:
	run_selected_or_stop_requested.emit()
