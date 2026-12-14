## Explorer top action bar hosting search, Failed-only, Clear filters, Run all, and Run matching.
@tool
extends HBoxContainer

## Emitted when the user modifies the search query.
signal search_text_changed(query: String)
## Emitted when the user toggles the Failed-only filter.
signal failed_only_toggled(enabled: bool)
## Emitted when the user requests clearing all Explorer filters.
signal clear_filters_requested
## Emitted when the user clicks `Run all N` (or `Stop` while running).
signal run_all_or_stop_requested
## Emitted when the user clicks `[▷ Run M matching]`.
signal run_matching_requested

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

var _ui_scale: float = 1.0
var _syncing_controls: bool = false
var _has_applied_theme: bool = false
var _styled_failed_active: bool = false
var _styled_is_running: bool = false
var _search_edit: LineEdit
var _failed_only_button: Button
var _clear_filters_button: Button
var _spacer: Control
var _run_all_button: Button
var _run_matching_button: Button


func _init() -> void:
	name = "ExplorerActionBar"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	clip_contents = true
	_build_layout()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_RESIZED and is_node_ready():
		_update_responsive_layout()


## Synchronizes search text, toggle states, counts, and button enabled states with the view model.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	if p_view_model == null:
		return
	var filter_model: ExplorerFilterModel = p_view_model.get_explorer_filter_model()
	var result_store: TestResultStore = p_view_model.get_result_store()
	var visible_cases: Array[Dictionary] = filter_model.get_visible_cases(
			result_store,
			p_view_model.filter_text,
			p_view_model.failed_only
	)
	var total_count: int = result_store.get_all_case_ids().size()
	var matching_count: int = visible_cases.size()
	var can_run: bool = p_view_model.can_execute_tests()
	var is_running: bool = p_view_model.is_running()
	var preview_ready: bool = filter_model.is_preview_ready(result_store)

	_syncing_controls = true
	if _search_edit.text != p_view_model.filter_text:
		_search_edit.text = p_view_model.filter_text
	_failed_only_button.set_pressed_no_signal(p_view_model.failed_only)
	_syncing_controls = false

	var has_any_filter: bool = (
			filter_model.has_cli_filters()
			or not p_view_model.filter_text.strip_edges().is_empty()
			or p_view_model.failed_only
	)
	_clear_filters_button.disabled = not has_any_filter

	if is_running:
		_run_all_button.text = "Stopping..." if p_view_model.cancel_pending else "Stop"
		_run_all_button.disabled = p_view_model.cancel_pending
		_run_all_button.tooltip_text = (
				"Waiting for the active gdtest request to stop cleanly." if p_view_model.cancel_pending
				else "Gracefully stop only this editor test run."
		)
	else:
		_run_all_button.text = "▷  Run all %d" % total_count if total_count > 0 else "▷  Run all"
		_run_all_button.disabled = not can_run
		_run_all_button.tooltip_text = (
				"Run all discovered tests in this project." if can_run
				else p_view_model.execution_disabled_reason()
		)

	_run_matching_button.text = (
			"▷  Previewing..." if filter_model.preview_pending
			else "▷  Run %d matching" % matching_count
	)
	var can_run_matching: bool = can_run and not is_running and preview_ready and matching_count > 0
	_run_matching_button.disabled = not can_run_matching
	_run_matching_button.tooltip_text = _resolve_matching_tooltip(
			p_view_model,
			can_run,
			is_running,
			preview_ready,
			matching_count,
			filter_model
	)
	if _has_applied_theme:
		if p_view_model.failed_only != _styled_failed_active:
			_apply_failed_only_style(p_view_model.failed_only)
		if is_running != _styled_is_running:
			update_running_style(is_running)


## Lightweight update for the Run all / Stop button color when run state transitions.
func update_running_style(p_is_running: bool) -> void:
	_styled_is_running = p_is_running
	_run_all_button.add_theme_color_override(
			&"font_color",
			EditorThemeHelper.error_color(
					self
			) if p_is_running else EditorThemeHelper.primary_text_color(self)
	)


## Applies active Godot editor theme tokens, fonts, and scale to all action bar controls.
func apply_theme(p_scale: float, p_is_running: bool) -> void:
	_ui_scale = maxf(0.5, p_scale)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(8.0, _ui_scale))
	_search_edit.custom_minimum_size = Vector2(0.0, button_height)
	_search_edit.add_theme_font_size_override(&"font_size", compact_font_size)

	var failed_active: bool = _failed_only_button.button_pressed
	_apply_failed_only_style(failed_active)
	_failed_only_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_failed_only_button.custom_minimum_size = Vector2(0.0, button_height)

	_clear_filters_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 8.0)
	)
	_clear_filters_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 8.0)
	)
	_clear_filters_button.add_theme_color_override(&"font_color", primary_text)
	_clear_filters_button.add_theme_color_override(&"font_disabled_color", muted_text)
	_clear_filters_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_clear_filters_button.custom_minimum_size = Vector2(0.0, button_height)

	_run_all_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 10.0)
	)
	_run_all_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 10.0)
	)
	_run_all_button.add_theme_color_override(
			&"font_color",
			EditorThemeHelper.error_color(self) if p_is_running else primary_text
	)
	_run_all_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_run_all_button.custom_minimum_size = Vector2(0.0, button_height)

	var matching_foreground: Color = EditorThemeHelper.primary_button_foreground(self)
	_run_matching_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, false, false)
	)
	_run_matching_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, true, false)
	)
	_run_matching_button.add_theme_stylebox_override(
			&"pressed",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, true, false)
	)
	_run_matching_button.add_theme_stylebox_override(
			&"disabled",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, false, true)
	)
	_run_matching_button.add_theme_color_override(&"font_color", matching_foreground)
	_run_matching_button.add_theme_color_override(&"font_hover_color", matching_foreground)
	_run_matching_button.add_theme_color_override(&"font_pressed_color", matching_foreground)
	_run_matching_button.add_theme_color_override(&"font_disabled_color", muted_text)
	_run_matching_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_run_matching_button.custom_minimum_size = Vector2(0.0, button_height)
	_styled_is_running = p_is_running
	_has_applied_theme = true
	_update_responsive_layout()


func _apply_failed_only_style(p_failed_active: bool) -> void:
	_styled_failed_active = p_failed_active
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var failed_normal: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			p_failed_active,
			false
	)
	var failed_hover: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			p_failed_active,
			true
	)
	_failed_only_button.add_theme_stylebox_override(&"normal", failed_normal)
	_failed_only_button.add_theme_stylebox_override(&"pressed", failed_normal)
	_failed_only_button.add_theme_stylebox_override(&"hover", failed_hover)
	_failed_only_button.add_theme_stylebox_override(&"hover_pressed", failed_hover)
	_failed_only_button.add_theme_color_override(
			&"font_color",
			accent if p_failed_active else primary_text
	)
	_failed_only_button.add_theme_color_override(&"font_pressed_color", accent)


## Returns whether both execution buttons in the Explorer action bar are disabled.
func are_execution_actions_disabled() -> bool:
	return _run_all_button.disabled and _run_matching_button.disabled


## Returns the search LineEdit for automated verification.
func get_search_edit() -> LineEdit:
	return _search_edit


## Returns the Failed-only toggle button for automated verification.
func get_failed_only_button() -> Button:
	return _failed_only_button


## Returns the Clear filters button for automated verification.
func get_clear_filters_button() -> Button:
	return _clear_filters_button


## Returns the Run all / Stop button for automated verification.
func get_run_all_button() -> Button:
	return _run_all_button


## Returns the primary Run M matching button for automated verification.
func get_run_matching_button() -> Button:
	return _run_matching_button


func _build_layout() -> void:
	_search_edit = LineEdit.new()
	_search_edit.name = "ExplorerSearchEdit"
	_search_edit.placeholder_text = "Search tests or suites..."
	_search_edit.clear_button_enabled = true
	_search_edit.text_changed.connect(_on_search_changed)
	add_child(_search_edit)

	_failed_only_button = Button.new()
	_failed_only_button.name = "ExplorerFailedOnlyButton"
	_failed_only_button.text = "Failed only"
	_failed_only_button.toggle_mode = true
	_failed_only_button.focus_mode = Control.FOCUS_ALL
	_failed_only_button.toggled.connect(_on_failed_only_toggled)
	add_child(_failed_only_button)

	_clear_filters_button = Button.new()
	_clear_filters_button.name = "ExplorerClearFiltersButton"
	_clear_filters_button.text = "Clear filters"
	_clear_filters_button.focus_mode = Control.FOCUS_ALL
	_clear_filters_button.pressed.connect(_on_clear_filters_pressed)
	add_child(_clear_filters_button)

	_spacer = Control.new()
	_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_spacer)

	_run_all_button = Button.new()
	_run_all_button.name = "ExplorerRunAllButton"
	_run_all_button.text = "▷  Run all"
	_run_all_button.disabled = true
	_run_all_button.focus_mode = Control.FOCUS_ALL
	_run_all_button.pressed.connect(_on_run_all_pressed)
	add_child(_run_all_button)

	_run_matching_button = Button.new()
	_run_matching_button.name = "ExplorerRunMatchingButton"
	_run_matching_button.text = "▷  Run 0 matching"
	_run_matching_button.disabled = true
	_run_matching_button.focus_mode = Control.FOCUS_ALL
	_run_matching_button.pressed.connect(_on_run_matching_pressed)
	add_child(_run_matching_button)
	_update_responsive_layout()


func _update_responsive_layout() -> void:
	if _search_edit == null or _run_matching_button == null:
		return
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
	var wide_threshold: float = float(EditorThemeHelper.scaled_int(760.0, _ui_scale))
	var compact_bar: bool = size.x <= 0.0 or size.x < wide_threshold
	_spacer.visible = not compact_bar
	if compact_bar:
		_search_edit.custom_minimum_size = Vector2(0.0, button_height)
		_search_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_search_edit.size_flags_stretch_ratio = 1.4
	else:
		_search_edit.custom_minimum_size = Vector2(
				minf(float(EditorThemeHelper.scaled_int(220.0, _ui_scale)), 280.0),
				button_height
		)
		_search_edit.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		_search_edit.size_flags_stretch_ratio = 1.0
	var buttons: Array[Button] = [
		_failed_only_button,
		_clear_filters_button,
		_run_all_button,
		_run_matching_button,
	]
	for button: Button in buttons:
		button.clip_text = compact_bar
		button.text_overrun_behavior = (
				TextServer.OVERRUN_TRIM_ELLIPSIS if compact_bar
				else TextServer.OVERRUN_NO_TRIMMING
		)
		button.size_flags_horizontal = (
				Control.SIZE_EXPAND_FILL if compact_bar
				else Control.SIZE_SHRINK_BEGIN
		)


func _resolve_matching_tooltip(
		p_view_model: EditorViewModel,
		p_can_run: bool,
		p_is_running: bool,
		p_preview_ready: bool,
		p_matching_count: int,
		p_filter_model: ExplorerFilterModel
) -> String:
	var tooltip: String = (
			"Run the %d matching test(s) verified by gdtest list --json."
			% p_matching_count
	)
	if not p_can_run:
		tooltip = p_view_model.execution_disabled_reason()
	elif p_is_running:
		tooltip = "Wait for or stop the current run before launching another."
	elif p_filter_model.preview_pending:
		tooltip = "Waiting for authoritative gdtest list --json preview."
	elif not p_filter_model.preview_error.is_empty():
		tooltip = p_filter_model.preview_error
	elif not p_preview_ready:
		tooltip = "Preview is out of date — refresh preview before running."
	elif p_matching_count <= 0:
		tooltip = "No matching tests to run."
	return tooltip


func _on_search_changed(p_new_text: String) -> void:
	if not _syncing_controls:
		search_text_changed.emit(p_new_text)


func _on_failed_only_toggled(p_pressed: bool) -> void:
	if not _syncing_controls:
		failed_only_toggled.emit(p_pressed)


func _on_clear_filters_pressed() -> void:
	clear_filters_requested.emit()


func _on_run_all_pressed() -> void:
	run_all_or_stop_requested.emit()


func _on_run_matching_pressed() -> void:
	run_matching_requested.emit()
