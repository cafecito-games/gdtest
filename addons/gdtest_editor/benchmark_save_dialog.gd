## Native Godot 4.7 dialog for running and atomically saving a trusted benchmark baseline.
@tool
extends ConfirmationDialog

## Emitted when the user confirms executing a fresh run to publish a benchmark baseline JSON.
signal save_confirmed(target_path: String, run_all: bool, overwrite_confirmed: bool)
## Emitted when the user clicks Browse to pick a baseline file path via file dialog.
signal browse_path_requested(current_path: String)
## Emitted when the user cancels the dialog while a baseline save run is executing.
signal cancel_saving_requested

## Pure benchmark state model script.
const BenchmarkViewModel = preload("res://addons/gdtest_editor/benchmark_view_model.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")

var _ui_scale: float = 1.0
var _exists_checker: Callable = Callable()
var _saving: bool = false

var _content_box: VBoxContainer
var _path_label: Label
var _path_row: HBoxContainer
var _path_edit: LineEdit
var _browse_button: Button
var _scope_label: Label
var _scope_option: OptionButton
var _disclosure_panel: PanelContainer
var _disclosure_label: Label
var _overwrite_panel: PanelContainer
var _overwrite_box: VBoxContainer
var _overwrite_label: Label
var _overwrite_checkbox: CheckBox
var _error_panel: PanelContainer
var _error_label: Label


func _init() -> void:
	name = "GDTestSaveBaselineDialog"
	title = "Save Benchmark Baseline"
	ok_button_text = "Run & Save Baseline"
	cancel_button_text = "Cancel"
	dialog_hide_on_ok = false
	_build_content()
	confirmed.connect(_on_confirmed)
	canceled.connect(_on_canceled)


## Configures the Save Baseline dialog with path, scope, settings, existence checker, and scale.
func configure_dialog(
		p_default_path: String,
		p_selected_benchmark_label: String,
		p_warmup: int,
		p_samples: int,
		p_iterations: int,
		p_exists_checker: Callable,
		p_scale: float = 1.0
) -> void:
	_ui_scale = maxf(0.5, p_scale)
	_exists_checker = p_exists_checker
	_saving = false
	var suggested: String = (
			p_default_path.strip_edges() if not p_default_path.strip_edges().is_empty()
			else BenchmarkViewModel.DEFAULT_BASELINE_FILENAME
	)
	_path_edit.text = suggested
	_path_edit.editable = true
	_browse_button.disabled = false
	_overwrite_checkbox.set_pressed_no_signal(false)
	_overwrite_checkbox.disabled = false
	_error_panel.visible = false
	_error_label.text = ""
	ok_button_text = "Run & Save Baseline"

	_scope_option.clear()
	_scope_option.add_item("All discovered benchmarks (recommended)")
	if not p_selected_benchmark_label.is_empty():
		_scope_option.add_item("Selected benchmark only (%s)" % p_selected_benchmark_label)
	_scope_option.select(0)
	_scope_option.disabled = false

	_disclosure_label.text = (
			"Saving a baseline executes a fresh benchmark run "
			+ "(gdtest bench --json --write-baseline) with %d warmup(s), %d measured sample(s), "
			+ "and %d iteration(s) per sample.\n\n"
			+ "The artifact is written atomically only after every sample completes cleanly. "
			+ "Stopping or encountering an error preserves any existing baseline untouched."
	) % [p_warmup, p_samples, p_iterations]

	_apply_styling()
	_refresh_validation_state()


## Updates the target path (for example after returning from a native file picker).
func set_target_path(p_path: String) -> void:
	_path_edit.text = p_path.strip_edges()
	_overwrite_checkbox.set_pressed_no_signal(false)
	_error_panel.visible = false
	_refresh_validation_state()


## Opens the dialog centered with scale-appropriate minimum width.
func popup_prompt() -> void:
	var width: int = EditorThemeHelper.scaled_int(500.0, _ui_scale)
	min_size = Vector2i(width, 0)
	reset_size()
	popup_centered(Vector2i(width, 0))
	_path_edit.grab_focus()


## Updates busy state while `gdtest bench --write-baseline` is executing.
func set_saving(p_saving: bool) -> void:
	_saving = p_saving
	_path_edit.editable = not p_saving
	_browse_button.disabled = p_saving
	_scope_option.disabled = p_saving
	_overwrite_checkbox.disabled = p_saving
	ok_button_text = "Running..." if p_saving else "Run & Save Baseline"
	_refresh_validation_state()


## Displays an actionable validation or execution error inside the dialog without closing.
func show_error(p_message: String) -> void:
	set_saving(false)
	_error_label.text = p_message.strip_edges()
	_error_panel.visible = not _error_label.text.is_empty()


## Closes the dialog cleanly after the baseline artifact is published.
func complete_save() -> void:
	_saving = false
	_error_panel.visible = false
	hide()


## Returns the baseline target path LineEdit for automated verification.
func get_path_edit() -> LineEdit:
	return _path_edit


## Returns the explicit overwrite confirmation CheckBox for automated verification.
func get_overwrite_checkbox() -> CheckBox:
	return _overwrite_checkbox


## Returns whether the overwrite confirmation warning panel is currently visible.
func is_overwrite_warning_visible() -> bool:
	return _overwrite_panel.visible


## Returns whether a baseline save execution is currently in flight.
func is_saving() -> bool:
	return _saving


## Returns whether the inline error banner is currently visible.
func is_error_visible() -> bool:
	return _error_panel.visible


## Returns the main content VBoxContainer (used by headless screenshot harnesses).
func get_content_box() -> VBoxContainer:
	return _content_box


func _build_content() -> void:
	_content_box = VBoxContainer.new()
	_content_box.name = "SaveBaselineContent"
	_content_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	add_child(_content_box)

	_path_label = Label.new()
	_path_label.text = "Baseline artifact path (project-relative or absolute JSON file)"
	_content_box.add_child(_path_label)

	_path_row = HBoxContainer.new()
	_path_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_path_row)

	_path_edit = LineEdit.new()
	_path_edit.name = "SaveBaselinePathEdit"
	_path_edit.placeholder_text = BenchmarkViewModel.DEFAULT_BASELINE_FILENAME
	_path_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_path_edit.text_changed.connect(_on_path_changed)
	_path_row.add_child(_path_edit)

	_browse_button = Button.new()
	_browse_button.name = "SaveBaselineBrowseButton"
	_browse_button.text = "Browse..."
	_browse_button.focus_mode = Control.FOCUS_ALL
	_browse_button.pressed.connect(_on_browse_pressed)
	_path_row.add_child(_browse_button)

	_scope_label = Label.new()
	_scope_label.text = "Execution scope"
	_content_box.add_child(_scope_label)

	_scope_option = OptionButton.new()
	_scope_option.name = "SaveBaselineScopeOption"
	_scope_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_scope_option)

	_disclosure_panel = PanelContainer.new()
	_disclosure_panel.name = "SaveBaselineDisclosurePanel"
	_disclosure_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_disclosure_panel)

	_disclosure_label = Label.new()
	_disclosure_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_disclosure_panel.add_child(_disclosure_label)

	_overwrite_panel = PanelContainer.new()
	_overwrite_panel.name = "SaveBaselineOverwritePanel"
	_overwrite_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_overwrite_panel.visible = false
	_content_box.add_child(_overwrite_panel)

	_overwrite_box = VBoxContainer.new()
	_overwrite_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_overwrite_panel.add_child(_overwrite_box)

	_overwrite_label = Label.new()
	_overwrite_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_overwrite_box.add_child(_overwrite_label)

	_overwrite_checkbox = CheckBox.new()
	_overwrite_checkbox.name = "SaveBaselineOverwriteCheckBox"
	_overwrite_checkbox.text = "Overwrite existing baseline"
	_overwrite_checkbox.toggled.connect(_on_overwrite_toggled)
	_overwrite_box.add_child(_overwrite_checkbox)

	_error_panel = PanelContainer.new()
	_error_panel.name = "SaveBaselineErrorPanel"
	_error_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_error_panel.visible = false
	_content_box.add_child(_error_panel)

	_error_label = Label.new()
	_error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error_panel.add_child(_error_label)


func _apply_styling() -> void:
	var content_width: float = float(EditorThemeHelper.scaled_int(460.0, _ui_scale))
	_content_box.custom_minimum_size = Vector2(content_width, 0.0)
	_content_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_path_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	var surface: Color = EditorThemeHelper.surface_color(_content_box)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(_content_box)
	var border: Color = EditorThemeHelper.border_color(_content_box)
	var primary_text: Color = EditorThemeHelper.primary_text_color(_content_box)
	var muted_text: Color = EditorThemeHelper.muted_text_color(_content_box)
	var warning: Color = EditorThemeHelper.warning_color(_content_box)
	var error: Color = EditorThemeHelper.error_color(_content_box)
	var compact_size: int = EditorThemeHelper.relative_font_size(_content_box, _ui_scale, 0.90)
	var caption_size: int = EditorThemeHelper.relative_font_size(_content_box, _ui_scale, 0.82)

	_path_label.add_theme_color_override(&"font_color", primary_text)
	_path_label.add_theme_font_size_override(&"font_size", compact_size)
	_scope_label.add_theme_color_override(&"font_color", primary_text)
	_scope_label.add_theme_font_size_override(&"font_size", compact_size)

	_disclosure_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border,
					_ui_scale,
					10.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_disclosure_label.add_theme_color_override(&"font_color", muted_text)
	_disclosure_label.add_theme_font_size_override(&"font_size", caption_size)

	_overwrite_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(warning, 0.14),
					warning,
					_ui_scale,
					10.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_overwrite_label.add_theme_color_override(&"font_color", warning)
	_overwrite_label.add_theme_font_size_override(&"font_size", compact_size)
	_overwrite_checkbox.add_theme_color_override(&"font_color", primary_text)
	_overwrite_checkbox.add_theme_font_size_override(&"font_size", compact_size)

	_error_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(error, 0.16),
					error,
					_ui_scale,
					10.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_error_label.add_theme_color_override(&"font_color", error)
	_error_label.add_theme_font_size_override(&"font_size", compact_size)


func _target_exists(p_candidate_path: String) -> bool:
	if p_candidate_path.is_empty():
		return false
	if _exists_checker.is_valid():
		return bool(_exists_checker.call(p_candidate_path))
	return FileAccess.file_exists(p_candidate_path)


func _refresh_validation_state() -> void:
	var candidate: String = _path_edit.text.strip_edges()
	var path_valid: bool = not candidate.is_empty() and not candidate.ends_with("/")
	var already_exists: bool = path_valid and _target_exists(candidate)
	_overwrite_panel.visible = already_exists
	if already_exists:
		_overwrite_label.text = (
				"Baseline file '%s' already exists. Explicit confirmation is required to "
				+ "overwrite it after the fresh run completes."
		) % candidate
		_overwrite_checkbox.text = "Overwrite existing baseline '%s'" % candidate
	else:
		_overwrite_checkbox.set_pressed_no_signal(false)

	var ok_button: Button = get_ok_button()
	if ok_button != null:
		var can_confirm: bool = (
				not _saving
				and path_valid
				and (not already_exists or _overwrite_checkbox.button_pressed)
		)
		ok_button.disabled = not can_confirm
		ok_button.tooltip_text = (
				"Enter a target JSON file path." if not path_valid
				else "Check overwrite confirmation before replacing '%s'." % candidate if (
						already_exists
						and not _overwrite_checkbox.button_pressed
				)
				else "Run a fresh benchmark execution and atomically write the baseline."
		)


func _on_path_changed(_new_text: String) -> void:
	_error_panel.visible = false
	_overwrite_checkbox.set_pressed_no_signal(false)
	_refresh_validation_state()


func _on_overwrite_toggled(_pressed: bool) -> void:
	_refresh_validation_state()


func _on_browse_pressed() -> void:
	browse_path_requested.emit(_path_edit.text.strip_edges())


func _on_confirmed() -> void:
	var candidate: String = _path_edit.text.strip_edges()
	if candidate.is_empty() or candidate.ends_with("/"):
		show_error("Enter a valid JSON file path for the benchmark baseline.")
		return
	var already_exists: bool = _target_exists(candidate)
	if already_exists and not _overwrite_checkbox.button_pressed:
		show_error("Confirm overwrite before replacing existing baseline '%s'." % candidate)
		return
	var run_all: bool = _scope_option.selected <= 0
	save_confirmed.emit(candidate, run_all, already_exists and _overwrite_checkbox.button_pressed)


func _on_canceled() -> void:
	if _saving:
		set_saving(false)
		cancel_saving_requested.emit()
