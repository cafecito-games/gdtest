## Expanded testing workspace shell with navigation tabs, Explorer rail, and flexible details pane.
@tool
extends VBoxContainer

## Emitted when the user requests running all tests from the expanded workspace toolbar.
signal run_all_requested
## Emitted when the user requests running the currently matching Explorer tests.
signal run_matching_requested
## Emitted when the user requests running every test in a directory regardless of active filters.
signal run_entire_directory_requested(directory_path: String)
## Emitted when the user requests running only the visible filtered subset inside a directory.
signal run_directory_subset_requested(directory_path: String)
## Emitted when the user requests running an entire suite regardless of active filters.
signal run_entire_suite_requested(suite_id: String)
## Emitted when the user requests running only the visible filtered subset of a suite.
signal run_suite_subset_requested(suite_id: String)
## Emitted when the user requests running one single test case by stable ID.
signal run_case_requested(case_id: String)
## Emitted when the user requests rerunning the currently selected historical run in Summary.
signal rerun_historical_selection_requested
## Emitted when the user requests rerunning one case from a historical Summary run inspector.
signal rerun_historical_case_requested(run_number: int, case_id: String)
## Emitted when the user activates a validated source location link.
signal open_source_requested(location: Dictionary[String, Variant])
## Emitted when the user requests refreshing the authoritative CLI preview.
signal refresh_preview_requested
## Emitted when the user requests opening the Save Profile dialog.
signal save_profile_requested
## Emitted when the user triggers a Benchmarks workspace action.
signal benchmark_action_requested(action: String, payload: Dictionary[String, Variant])
## Emitted when the user requests stopping the currently active test run.
signal stop_requested
## Emitted when the user requests returning from expanded mode to the compact bottom dock.
signal restore_dock_requested
## Emitted when the user selects one of the top navigation workspace views.
signal view_selected(view: int)
## Emitted when the user requests re-checking the gdtest runtime installation.
signal recheck_runtime_requested
## Emitted when the user requests re-probing the gdtest CLI executable.
signal retry_cli_requested
## Emitted when the user drags the expanded rail/content divider.
signal split_offset_changed(offset: int)

## Benchmarks left scope and baseline rail script.
const BenchmarkRail = preload("res://addons/gdtest_editor/benchmark_rail.gd")
## Benchmarks top control bar script.
const BenchmarkToolbar = preload("res://addons/gdtest_editor/benchmark_toolbar.gd")
## Benchmarks main details pane script.
const BenchmarksView = preload("res://addons/gdtest_editor/benchmarks_view.gd")
## CLI error diagnosis banner script.
const CliDiagnosisBanner = preload("res://addons/gdtest_editor/cli_diagnosis_banner.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Explorer top filter and action bar script.
const ExplorerActionBar = preload("res://addons/gdtest_editor/explorer_action_bar.gd")
## Explorer main suite-grouped table view script.
const ExplorerCasesView = preload("res://addons/gdtest_editor/explorer_cases_view.gd")
## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Explorer left filter rail script.
const ExplorerFilterRail = preload("res://addons/gdtest_editor/explorer_filter_rail.gd")
## Actionable setup guidance panel script.
const SetupGuidancePanel = preload("res://addons/gdtest_editor/setup_guidance_panel.gd")
## Summary view subheader action bar script.
const SummaryActionBar = preload("res://addons/gdtest_editor/summary_action_bar.gd")
## Summary view left recent runs rail script.
const SummaryRecentRunsRail = preload("res://addons/gdtest_editor/summary_recent_runs_rail.gd")
## Summary view scrollable details pane script.
const SummaryView = preload("res://addons/gdtest_editor/summary_view.gd")

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _has_applied_theme: bool = false
var _themed_active_view: int = -1
var _themed_is_running: bool = false
var _view_model: EditorViewModel

var _navigation_panel: PanelContainer
var _navigation_row: HBoxContainer
var _navigation_button_group: ButtonGroup
var _navigation_buttons: Array[Button] = []
var _project_label: Label
var _project_gap: Control
var _restore_button: Button

var _subtoolbar_panel: PanelContainer
var _subtoolbar_stack: VBoxContainer
var _explorer_action_bar: ExplorerActionBar
var _summary_action_bar: SummaryActionBar
var _benchmark_toolbar: BenchmarkToolbar
var _generic_toolbar_row: HBoxContainer
var _view_title_label: Label
var _view_subtitle_label: Label
var _primary_action_button: Button

var _split_container: HSplitContainer
var _rail_panel: PanelContainer
var _rail_scroll: ScrollContainer
var _rail_column: VBoxContainer
var _explorer_filter_rail: ExplorerFilterRail
var _summary_recent_runs_rail: SummaryRecentRunsRail
var _benchmark_rail: BenchmarkRail
var _placeholder_rail_box: VBoxContainer
var _rail_section_label: Label
var _rail_body_label: Label
var _rail_secondary_separator: HSeparator
var _rail_secondary_label: Label
var _rail_secondary_body: Label

var _content_panel: PanelContainer
var _content_scroll: ScrollContainer
var _content_column: VBoxContainer
var _setup_guidance: SetupGuidancePanel
var _cli_diagnosis: CliDiagnosisBanner
var _explorer_cases_view: ExplorerCasesView
var _summary_view: SummaryView
var _benchmarks_view: BenchmarksView
var _empty_card_panel: PanelContainer
var _empty_card_box: VBoxContainer
var _empty_kicker_label: Label
var _empty_heading_label: Label
var _empty_description_label: Label


func _init() -> void:
	name = "ExpandedWorkspaceShell"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	clip_contents = true
	add_theme_constant_override(&"separation", 0)
	_build_layout()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _applying_theme:
		apply_theme(_ui_scale)
	elif p_what == NOTIFICATION_RESIZED and is_node_ready():
		_update_responsive_navigation()
	elif p_what == NOTIFICATION_VISIBILITY_CHANGED and visible and _view_model != null:
		bind_view_model(_view_model)


## Synchronizes expanded workspace controls with the latest view model state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var active_view: int = _view_model.active_view
	var is_explorer: bool = active_view == EditorViewModel.WorkspaceView.EXPLORER
	var is_summary: bool = active_view == EditorViewModel.WorkspaceView.SUMMARY
	var is_benchmarks: bool = active_view == EditorViewModel.WorkspaceView.BENCHMARKS
	var is_settings: bool = not is_explorer and not is_summary and not is_benchmarks
	var is_running: bool = _view_model.is_running()
	if active_view >= 0 and active_view < _navigation_buttons.size():
		_navigation_buttons[active_view].set_pressed_no_signal(true)
	for index: int in range(_navigation_buttons.size()):
		if index != active_view:
			_navigation_buttons[index].set_pressed_no_signal(false)

	_project_label.text = "res://  %s" % _view_model.project_display_name
	_setup_guidance.bind_view_model(_view_model)
	_cli_diagnosis.bind_view_model(_view_model)

	var healthy_and_ready: bool = (
			_view_model.is_runtime_healthy()
			and not _view_model.should_show_cli_diagnosis()
	)
	_explorer_action_bar.visible = is_explorer
	_summary_action_bar.visible = is_summary
	_benchmark_toolbar.visible = is_benchmarks
	_generic_toolbar_row.visible = is_settings
	_explorer_filter_rail.visible = is_explorer
	_summary_recent_runs_rail.visible = is_summary
	_benchmark_rail.visible = is_benchmarks
	_placeholder_rail_box.visible = is_settings
	_explorer_cases_view.visible = is_explorer and healthy_and_ready
	_summary_view.visible = is_summary and healthy_and_ready
	_benchmarks_view.visible = is_benchmarks and healthy_and_ready
	_empty_card_panel.visible = is_settings and healthy_and_ready

	if is_explorer:
		_explorer_action_bar.bind_view_model(_view_model)
		if visible:
			_explorer_filter_rail.bind_view_model(_view_model)
			_explorer_cases_view.bind_view_model(_view_model)
	elif is_summary:
		_summary_action_bar.bind_view_model(_view_model)
		if visible:
			_summary_recent_runs_rail.bind_view_model(_view_model)
			_summary_view.bind_view_model(_view_model)
	elif is_benchmarks:
		_benchmark_toolbar.bind_view_model(_view_model)
		if visible:
			_benchmark_rail.bind_view_model(_view_model)
			_benchmarks_view.bind_view_model(_view_model)
	else:
		_apply_settings_placeholder_copy()
		_bind_generic_primary_action()

	if _split_container.split_offset != _view_model.expanded_split_offset:
		_split_container.split_offset = _view_model.expanded_split_offset
	if not _has_applied_theme:
		apply_theme(_ui_scale)
	else:
		if active_view != _themed_active_view:
			_apply_navigation_tab_styles(active_view)
		if is_running != _themed_is_running:
			_apply_running_action_styles(is_running)


## Refreshes colors, icons, typography, and minimum sizes for the active theme and scale.
func apply_theme(p_scale: float) -> void:
	if _applying_theme:
		return
	_applying_theme = true
	_ui_scale = maxf(0.5, p_scale)
	var surface: Color = EditorThemeHelper.surface_color(self)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var header_surface: Color = EditorThemeHelper.header_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var is_running: bool = _view_model != null and _view_model.is_running()
	var active_view: int = (
			_view_model.active_view if _view_model != null
			else EditorViewModel.WorkspaceView.EXPLORER
	)

	var body_font_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84)
	var heading_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.25)
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))

	_navigation_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(header_surface, border, _ui_scale, 10.0, 0.0, 1.0)
	)
	_navigation_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(4.0, _ui_scale)
	)
	_apply_navigation_tab_styles(active_view)

	_project_label.add_theme_color_override(&"font_color", muted_text)
	_project_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_restore_button.icon = EditorThemeHelper.editor_icon(self, &"MoveDown")
	_restore_button.custom_minimum_size = Vector2(0.0, button_height)
	_restore_button.add_theme_font_size_override(&"font_size", body_font_size)
	_update_responsive_navigation()

	_subtoolbar_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(surface, border, _ui_scale, 14.0, 9.0, 1.0)
	)
	_generic_toolbar_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	_view_title_label.add_theme_color_override(&"font_color", primary_text)
	_view_title_label.add_theme_font_size_override(&"font_size", body_font_size)
	_view_subtitle_label.add_theme_color_override(&"font_color", muted_text)
	_view_subtitle_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_primary_action_button.custom_minimum_size = Vector2(0.0, button_height)
	_primary_action_button.add_theme_font_size_override(&"font_size", body_font_size)
	_apply_running_action_styles(is_running)

	_split_container.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(1.0, _ui_scale)
	)
	_split_container.add_theme_stylebox_override(
			&"split_bar_background",
			EditorThemeHelper.make_panel_style(border, border, _ui_scale, 0.0, 0.0)
	)

	var rail_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			rail_surface,
			border,
			_ui_scale,
			14.0,
			14.0
	)
	rail_style.border_width_right = EditorThemeHelper.scaled_int(1.0, _ui_scale)
	_rail_panel.add_theme_stylebox_override(&"panel", rail_style)
	_rail_panel.custom_minimum_size = Vector2(
			minf(float(EditorThemeHelper.scaled_int(150.0, _ui_scale)), 180.0),
			0.0
	)
	_rail_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_rail_section_label.add_theme_color_override(&"font_color", muted_text)
	_rail_section_label.add_theme_font_size_override(&"font_size", caption_font_size)
	_rail_body_label.add_theme_color_override(&"font_color", primary_text)
	_rail_body_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_rail_secondary_label.add_theme_color_override(&"font_color", muted_text)
	_rail_secondary_label.add_theme_font_size_override(&"font_size", caption_font_size)
	_rail_secondary_body.add_theme_color_override(&"font_color", muted_text)
	_rail_secondary_body.add_theme_font_size_override(&"font_size", compact_font_size)

	_content_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(surface, border, _ui_scale, 22.0, 18.0)
	)
	_content_panel.custom_minimum_size = Vector2(
			minf(float(EditorThemeHelper.scaled_int(200.0, _ui_scale)), 240.0),
			0.0
	)
	_content_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(14.0, _ui_scale)
	)

	_empty_card_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border,
					_ui_scale,
					18.0,
					16.0,
					0.0,
					1.0,
					5.0
			)
	)
	_empty_card_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_empty_kicker_label.add_theme_color_override(&"font_color", accent)
	_empty_kicker_label.add_theme_font_size_override(&"font_size", caption_font_size)
	_empty_heading_label.add_theme_color_override(&"font_color", primary_text)
	_empty_heading_label.add_theme_font_size_override(&"font_size", heading_font_size)
	_empty_description_label.add_theme_color_override(&"font_color", muted_text)
	_empty_description_label.add_theme_font_size_override(&"font_size", body_font_size)

	_explorer_action_bar.apply_theme(_ui_scale, is_running)
	_summary_action_bar.apply_theme(_ui_scale, is_running)
	_explorer_filter_rail.apply_theme(_ui_scale)
	_summary_recent_runs_rail.apply_theme(_ui_scale)
	_explorer_cases_view.apply_theme(_ui_scale)
	_summary_view.apply_theme(_ui_scale)
	var benchmark_running: bool = (
			_view_model != null
			and _view_model.get_benchmark_view_model().is_running()
	)
	_benchmark_toolbar.apply_theme(_ui_scale, benchmark_running)
	_benchmark_rail.apply_theme(_ui_scale)
	_benchmarks_view.apply_theme(_ui_scale)
	_setup_guidance.apply_theme(_ui_scale)
	_cli_diagnosis.apply_theme(_ui_scale)
	_has_applied_theme = true
	_applying_theme = false


func _apply_navigation_tab_styles(p_active_view: int) -> void:
	_themed_active_view = p_active_view
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var native_tab_font: Font = EditorThemeHelper.tab_font(self)
	var navigation_font_size: int = EditorThemeHelper.tab_font_size(self, _ui_scale)
	var tab_height: float = float(EditorThemeHelper.scaled_int(34.0, _ui_scale))
	for index: int in range(_navigation_buttons.size()):
		var tab_button: Button = _navigation_buttons[index]
		var is_active: bool = index == p_active_view
		var normal_style: StyleBoxFlat = EditorThemeHelper.make_nav_tab_style(
				self,
				is_active,
				false,
				_ui_scale
		)
		var hover_style: StyleBoxFlat = EditorThemeHelper.make_nav_tab_style(
				self,
				is_active,
				true,
				_ui_scale
		)
		tab_button.add_theme_stylebox_override(&"normal", normal_style)
		tab_button.add_theme_stylebox_override(&"pressed", normal_style)
		tab_button.add_theme_stylebox_override(&"hover", hover_style)
		tab_button.add_theme_stylebox_override(&"hover_pressed", hover_style)
		tab_button.add_theme_color_override(&"font_color", accent if is_active else primary_text)
		tab_button.add_theme_color_override(&"font_pressed_color", accent)
		tab_button.add_theme_color_override(&"font_hover_color", primary_text)
		if native_tab_font != null:
			tab_button.add_theme_font_override(&"font", native_tab_font)
		tab_button.add_theme_font_size_override(&"font_size", navigation_font_size)
		tab_button.custom_minimum_size = Vector2(0.0, tab_height)


func _apply_running_action_styles(p_is_running: bool) -> void:
	_themed_is_running = p_is_running
	_primary_action_button.icon = EditorThemeHelper.editor_icon(
			self,
			&"Stop" if p_is_running else &"Play"
	)
	if p_is_running:
		_primary_action_button.add_theme_color_override(
				&"icon_normal_color",
				EditorThemeHelper.error_color(self)
		)
	else:
		_primary_action_button.remove_theme_color_override(&"icon_normal_color")
	_explorer_action_bar.update_running_style(p_is_running)
	_summary_action_bar.update_running_style(p_is_running)


## Returns whether the setup guidance banner is currently visible.
func is_setup_guidance_visible() -> bool:
	return _setup_guidance.visible


## Returns whether the CLI error diagnosis banner is currently visible.
func is_cli_diagnosis_visible() -> bool:
	return _cli_diagnosis.visible


## Returns whether all execution triggers in the expanded shell are disabled.
func are_execution_actions_disabled() -> bool:
	if _view_model != null:
		if _view_model.active_view == EditorViewModel.WorkspaceView.EXPLORER:
			return _explorer_action_bar.are_execution_actions_disabled()
		if _view_model.active_view == EditorViewModel.WorkspaceView.SUMMARY:
			return _summary_action_bar.are_execution_actions_disabled()
		if _view_model.active_view == EditorViewModel.WorkspaceView.BENCHMARKS:
			return _benchmark_toolbar.are_execution_actions_disabled()
	return _primary_action_button.disabled


## Returns the Restore dock button for accessibility and harness testing.
func get_restore_button() -> Button:
	return _restore_button


## Returns the primary run/stop button for harness testing.
func get_primary_action_button() -> Button:
	if _view_model != null and _view_model.active_view == EditorViewModel.WorkspaceView.EXPLORER:
		return _explorer_action_bar.get_run_matching_button()
	if _view_model != null and _view_model.active_view == EditorViewModel.WorkspaceView.SUMMARY:
		return _summary_action_bar.get_rerun_button()
	return _primary_action_button


## Returns the Explorer top action bar control for automated testing.
func get_explorer_action_bar() -> ExplorerActionBar:
	return _explorer_action_bar


## Returns the Explorer left filter rail control for automated testing.
func get_explorer_filter_rail() -> ExplorerFilterRail:
	return _explorer_filter_rail


## Returns the Explorer main cases table view control for automated testing.
func get_explorer_cases_view() -> ExplorerCasesView:
	return _explorer_cases_view


## Returns the Summary top subheader action bar control for automated testing.
func get_summary_action_bar() -> SummaryActionBar:
	return _summary_action_bar


## Returns the Summary left `RECENT RUNS` rail control for automated testing.
func get_summary_recent_runs_rail() -> SummaryRecentRunsRail:
	return _summary_recent_runs_rail


## Returns the Summary main details pane view control for automated testing.
func get_summary_view() -> SummaryView:
	return _summary_view


## Returns the Benchmarks top toolbar control for automated testing.
func get_benchmark_toolbar() -> BenchmarkToolbar:
	return _benchmark_toolbar


## Returns the Benchmarks left rail control for automated testing.
func get_benchmark_rail() -> BenchmarkRail:
	return _benchmark_rail


## Returns the Benchmarks main details pane control for automated testing.
func get_benchmarks_view() -> BenchmarksView:
	return _benchmarks_view


## Returns a copy of the four top navigation tab buttons in tab order.
func get_navigation_buttons() -> Array[Button]:
	return _navigation_buttons.duplicate()


## Returns the horizontal split container separating the left scope rail and details pane.
func get_split_container() -> HSplitContainer:
	return _split_container


func _bind_generic_primary_action() -> void:
	var can_run: bool = _view_model.can_execute_tests()
	var is_running: bool = _view_model.is_running()
	if is_running:
		_primary_action_button.text = "Stopping..." if _view_model.cancel_pending else "Stop"
		_primary_action_button.disabled = _view_model.cancel_pending
		_primary_action_button.tooltip_text = (
				"Waiting for the active gdtest request to stop cleanly." if _view_model.cancel_pending
				else "Gracefully stop only this editor test run."
		)
	else:
		_primary_action_button.disabled = not can_run
		_primary_action_button.tooltip_text = (
				"Run tests asynchronously via gdtest." if can_run
				else _view_model.execution_disabled_reason()
		)


func _update_responsive_navigation() -> void:
	if _navigation_buttons.is_empty() or _restore_button == null:
		return
	var estimated_width: float = EditorThemeHelper.estimate_navigation_bar_width(
			self,
			_navigation_buttons,
			_restore_button,
			_ui_scale
	)
	var compact_navigation: bool = size.x > 0.0 and size.x < estimated_width
	var overrun: TextServer.OverrunBehavior = (
			TextServer.OVERRUN_TRIM_ELLIPSIS if compact_navigation
			else TextServer.OVERRUN_NO_TRIMMING
	)
	for tab_button: Button in _navigation_buttons:
		tab_button.clip_text = compact_navigation
		tab_button.text_overrun_behavior = overrun
		tab_button.size_flags_horizontal = (
				Control.SIZE_EXPAND_FILL if compact_navigation
				else Control.SIZE_SHRINK_BEGIN
		)
	_restore_button.clip_text = compact_navigation
	_restore_button.text_overrun_behavior = overrun
	_restore_button.size_flags_horizontal = (
			Control.SIZE_EXPAND_FILL if compact_navigation
			else Control.SIZE_SHRINK_END
	)
	_project_label.visible = not compact_navigation
	_project_gap.visible = not compact_navigation


func _build_layout() -> void:
	_navigation_panel = PanelContainer.new()
	_navigation_panel.name = "WorkspaceNavigationBar"
	_navigation_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_navigation_panel.clip_contents = true
	add_child(_navigation_panel)

	_navigation_row = HBoxContainer.new()
	_navigation_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_navigation_panel.add_child(_navigation_row)

	_navigation_button_group = ButtonGroup.new()
	_navigation_button_group.allow_unpress = false

	var views: Array[int] = [
		EditorViewModel.WorkspaceView.EXPLORER,
		EditorViewModel.WorkspaceView.SUMMARY,
		EditorViewModel.WorkspaceView.BENCHMARKS,
		EditorViewModel.WorkspaceView.SETTINGS,
	]
	for view_value: int in views:
		var tab_button: Button = Button.new()
		var title: String = EditorViewModel.view_title(view_value)
		tab_button.name = "%sTabButton" % title
		tab_button.text = title
		tab_button.toggle_mode = true
		tab_button.button_group = _navigation_button_group
		tab_button.flat = false
		tab_button.focus_mode = Control.FOCUS_ALL
		tab_button.pressed.connect(view_selected.emit.bind(view_value))
		_navigation_row.add_child(tab_button)
		_navigation_buttons.append(tab_button)

	_project_label = Label.new()
	_project_label.name = "ProjectDisplayNameLabel"
	_project_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_project_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_project_label.clip_text = true
	_project_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_navigation_row.add_child(_project_label)

	_project_gap = Control.new()
	_project_gap.custom_minimum_size = Vector2(4.0, 0.0)
	_navigation_row.add_child(_project_gap)

	_restore_button = Button.new()
	_restore_button.name = "RestoreDockButton"
	_restore_button.text = "Restore dock"
	_restore_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_restore_button.focus_mode = Control.FOCUS_ALL
	_restore_button.tooltip_text = "Return to the compact bottom Tests dock."
	_restore_button.pressed.connect(restore_dock_requested.emit)
	_navigation_row.add_child(_restore_button)

	_subtoolbar_panel = PanelContainer.new()
	_subtoolbar_panel.name = "WorkspaceSubToolbar"
	_subtoolbar_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_subtoolbar_panel.clip_contents = true
	add_child(_subtoolbar_panel)

	_subtoolbar_stack = VBoxContainer.new()
	_subtoolbar_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_subtoolbar_stack.add_theme_constant_override(&"separation", 0)
	_subtoolbar_panel.add_child(_subtoolbar_stack)

	_explorer_action_bar = ExplorerActionBar.new()
	_explorer_action_bar.search_text_changed.connect(_on_explorer_search_changed)
	_explorer_action_bar.failed_only_toggled.connect(_on_explorer_failed_only_toggled)
	_explorer_action_bar.clear_filters_requested.connect(_on_explorer_clear_filters_pressed)
	_explorer_action_bar.run_all_or_stop_requested.connect(_on_primary_action_pressed)
	_explorer_action_bar.run_matching_requested.connect(run_matching_requested.emit)
	_subtoolbar_stack.add_child(_explorer_action_bar)

	_summary_action_bar = SummaryActionBar.new()
	_summary_action_bar.visible = false
	_summary_action_bar.explore_tests_requested.connect(
			view_selected.emit.bind(EditorViewModel.WorkspaceView.EXPLORER)
	)
	_summary_action_bar.rerun_selection_requested.connect(rerun_historical_selection_requested.emit)
	_summary_action_bar.stop_requested.connect(stop_requested.emit)
	_subtoolbar_stack.add_child(_summary_action_bar)

	_benchmark_toolbar = BenchmarkToolbar.new()
	_benchmark_toolbar.visible = false
	_benchmark_toolbar.sample_settings_changed.connect(_on_benchmark_settings_changed)
	_benchmark_toolbar.compare_baseline_toggled.connect(_on_benchmark_compare_toggled)
	_benchmark_toolbar.save_baseline_requested.connect(
			benchmark_action_requested.emit.bind("save_baseline", {})
	)
	_benchmark_toolbar.run_all_requested.connect(
			benchmark_action_requested.emit.bind("run_all", {})
	)
	_benchmark_toolbar.run_selected_or_stop_requested.connect(_on_benchmark_run_or_stop_requested)
	_subtoolbar_stack.add_child(_benchmark_toolbar)

	_generic_toolbar_row = HBoxContainer.new()
	_generic_toolbar_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_generic_toolbar_row.visible = false
	_subtoolbar_stack.add_child(_generic_toolbar_row)

	_view_title_label = Label.new()
	_view_title_label.name = "ActiveViewTitleLabel"
	_generic_toolbar_row.add_child(_view_title_label)

	_view_subtitle_label = Label.new()
	_view_subtitle_label.name = "ActiveViewSubtitleLabel"
	_view_subtitle_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_view_subtitle_label.clip_text = true
	_view_subtitle_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_generic_toolbar_row.add_child(_view_subtitle_label)

	_primary_action_button = Button.new()
	_primary_action_button.name = "WorkspaceRunButton"
	_primary_action_button.text = "Run tests"
	_primary_action_button.disabled = true
	_primary_action_button.focus_mode = Control.FOCUS_ALL
	_primary_action_button.pressed.connect(_on_primary_action_pressed)
	_generic_toolbar_row.add_child(_primary_action_button)

	_split_container = HSplitContainer.new()
	_split_container.name = "ExpandedSplit"
	_split_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_split_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_split_container.clip_contents = true
	_split_container.dragged.connect(split_offset_changed.emit)
	add_child(_split_container)

	_rail_panel = PanelContainer.new()
	_rail_panel.name = "WorkspaceScopeRail"
	_rail_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rail_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rail_panel.size_flags_stretch_ratio = 0.22
	_rail_panel.clip_contents = true
	_split_container.add_child(_rail_panel)

	_rail_scroll = ScrollContainer.new()
	_rail_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rail_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rail_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_rail_panel.add_child(_rail_scroll)

	_rail_column = VBoxContainer.new()
	_rail_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rail_scroll.add_child(_rail_column)

	_explorer_filter_rail = ExplorerFilterRail.new()
	_explorer_filter_rail.directory_selected.connect(_on_explorer_directory_selected)
	_explorer_filter_rail.run_entire_directory_requested.connect(
			run_entire_directory_requested.emit
	)
	_explorer_filter_rail.run_directory_subset_requested.connect(
			run_directory_subset_requested.emit
	)
	_explorer_filter_rail.suite_selected.connect(_on_explorer_suite_selected)
	_explorer_filter_rail.profile_selected.connect(_on_explorer_profile_selected)
	_explorer_filter_rail.save_profile_requested.connect(save_profile_requested.emit)
	_explorer_filter_rail.tag_cycled.connect(_on_explorer_tag_cycled)
	_explorer_filter_rail.tag_match_mode_selected.connect(_on_explorer_tag_match_mode_selected)
	_rail_column.add_child(_explorer_filter_rail)

	_summary_recent_runs_rail = SummaryRecentRunsRail.new()
	_summary_recent_runs_rail.visible = false
	_summary_recent_runs_rail.run_selected.connect(_on_summary_run_selected)
	_rail_column.add_child(_summary_recent_runs_rail)

	_benchmark_rail = BenchmarkRail.new()
	_benchmark_rail.visible = false
	_benchmark_rail.benchmark_selected.connect(_on_benchmark_selected)
	_benchmark_rail.scope_path_selected.connect(_on_benchmark_scope_selected)
	_benchmark_rail.choose_baseline_requested.connect(
			benchmark_action_requested.emit.bind("choose_baseline", {})
	)
	_benchmark_rail.run_scope_requested.connect(_on_benchmark_run_scope_requested)
	_rail_column.add_child(_benchmark_rail)

	_placeholder_rail_box = VBoxContainer.new()
	_placeholder_rail_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_placeholder_rail_box.visible = false
	_rail_column.add_child(_placeholder_rail_box)

	_rail_section_label = _add_wrapped_label(_placeholder_rail_box)
	_rail_body_label = _add_wrapped_label(_placeholder_rail_box)
	_rail_secondary_separator = HSeparator.new()
	_placeholder_rail_box.add_child(_rail_secondary_separator)
	_rail_secondary_label = _add_wrapped_label(_placeholder_rail_box)
	_rail_secondary_body = _add_wrapped_label(_placeholder_rail_box)

	_content_panel = PanelContainer.new()
	_content_panel.name = "WorkspaceDetailsPane"
	_content_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_content_panel.size_flags_stretch_ratio = 0.78
	_content_panel.clip_contents = true
	_split_container.add_child(_content_panel)

	_content_scroll = ScrollContainer.new()
	_content_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_content_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_content_panel.add_child(_content_scroll)

	_content_column = VBoxContainer.new()
	_content_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_scroll.add_child(_content_column)

	_setup_guidance = SetupGuidancePanel.new()
	_setup_guidance.recheck_requested.connect(recheck_runtime_requested.emit)
	_content_column.add_child(_setup_guidance)

	_cli_diagnosis = CliDiagnosisBanner.new()
	_cli_diagnosis.retry_requested.connect(retry_cli_requested.emit)
	_content_column.add_child(_cli_diagnosis)

	_explorer_cases_view = ExplorerCasesView.new()
	_explorer_cases_view.sort_slowest_toggled.connect(_on_explorer_sort_toggled)
	_explorer_cases_view.refresh_preview_requested.connect(refresh_preview_requested.emit)
	_explorer_cases_view.suite_selected.connect(_on_explorer_suite_selected)
	_explorer_cases_view.run_suite_subset_requested.connect(run_suite_subset_requested.emit)
	_explorer_cases_view.run_entire_suite_requested.connect(run_entire_suite_requested.emit)
	_explorer_cases_view.run_case_requested.connect(run_case_requested.emit)
	_explorer_cases_view.case_selected.connect(_on_explorer_case_selected)
	_explorer_cases_view.open_source_requested.connect(open_source_requested.emit)
	_explorer_cases_view.clear_filters_requested.connect(_on_explorer_clear_filters_pressed)
	_content_column.add_child(_explorer_cases_view)

	_summary_view = SummaryView.new()
	_summary_view.visible = false
	_summary_view.explore_tests_requested.connect(
			view_selected.emit.bind(EditorViewModel.WorkspaceView.EXPLORER)
	)
	_summary_view.rerun_historical_case_requested.connect(rerun_historical_case_requested.emit)
	_summary_view.open_source_requested.connect(open_source_requested.emit)
	_content_column.add_child(_summary_view)

	_benchmarks_view = BenchmarksView.new()
	_benchmarks_view.visible = false
	_benchmarks_view.benchmark_selected.connect(_on_benchmark_selected)
	_benchmarks_view.open_source_requested.connect(open_source_requested.emit)
	_content_column.add_child(_benchmarks_view)

	_empty_card_panel = PanelContainer.new()
	_empty_card_panel.name = "WorkspaceEmptyStatePanel"
	_empty_card_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_card_panel.visible = false
	_content_column.add_child(_empty_card_panel)

	_empty_card_box = VBoxContainer.new()
	_empty_card_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_card_panel.add_child(_empty_card_box)

	_empty_kicker_label = _add_wrapped_label(_empty_card_box)
	_empty_heading_label = _add_wrapped_label(_empty_card_box)
	_empty_description_label = _add_wrapped_label(_empty_card_box)


static func _add_wrapped_label(p_parent: Control) -> Label:
	var label: Label = Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	p_parent.add_child(label)
	return label


func _apply_settings_placeholder_copy() -> void:
	_view_title_label.text = "Project settings"
	_view_subtitle_label.text = "gdtest.json"
	_primary_action_button.text = "Run tests"
	_rail_section_label.text = "CONFIGURATION"
	_rail_body_label.text = (
			"Project settings live in gdtest.json and are shared with the team and CI when "
			+ "committed."
	)
	_rail_secondary_separator.visible = true
	_rail_secondary_label.visible = true
	_rail_secondary_body.visible = true
	_rail_secondary_label.text = "PRECEDENCE"
	_rail_secondary_body.text = (
			"1  Run flags\n2  Project settings\n"
			+ "3  User settings\n4  Built-in defaults"
	)
	_empty_kicker_label.text = "SETTINGS"
	_empty_heading_label.text = "Project configuration"
	_empty_description_label.text = (
			"Discovery patterns, execution limits, and focus policy editing will connect "
			+ "directly to gdtest.json through the validated config bridge."
	)


func _on_primary_action_pressed() -> void:
	if _view_model != null and _view_model.is_running():
		stop_requested.emit()
	else:
		run_all_requested.emit()


func _on_explorer_search_changed(p_new_text: String) -> void:
	if _view_model != null:
		_view_model.set_filter_text(p_new_text)


func _on_explorer_failed_only_toggled(p_pressed: bool) -> void:
	if _view_model != null:
		_view_model.set_failed_only(p_pressed)


func _on_explorer_clear_filters_pressed() -> void:
	if _view_model == null:
		return
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var cli_changed: bool = filter_model.clear_filters()
	_view_model.set_filter_text("")
	_view_model.set_failed_only(false)
	_view_model.notify_explorer_state_changed(cli_changed, cli_changed)


func _on_explorer_directory_selected(p_directory_path: String) -> void:
	if _view_model == null:
		return
	if _view_model.get_explorer_filter_model().set_selected_directory(p_directory_path):
		_view_model.notify_explorer_state_changed(true)


func _on_explorer_suite_selected(p_suite_id: String) -> void:
	if _view_model == null:
		return
	if _view_model.get_explorer_filter_model().set_selected_suite_id(p_suite_id):
		_view_model.notify_explorer_state_changed(true)


func _on_explorer_profile_selected(p_profile_name: String) -> void:
	if _view_model == null:
		return
	if _view_model.get_explorer_filter_model().set_selected_profile_name(p_profile_name):
		_view_model.notify_explorer_state_changed(true, true)


func _on_explorer_tag_cycled(p_tag_name: String) -> void:
	if _view_model == null:
		return
	_view_model.get_explorer_filter_model().cycle_tag_state(p_tag_name)
	_view_model.notify_explorer_state_changed(true)


func _on_explorer_tag_match_mode_selected(p_match_mode: String) -> void:
	if _view_model == null:
		return
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	if filter_model.set_tag_match_mode(p_match_mode):
		_view_model.notify_explorer_state_changed(not filter_model.get_included_tags().is_empty())


func _on_explorer_sort_toggled(p_enabled: bool) -> void:
	if _view_model == null:
		return
	if _view_model.get_explorer_filter_model().set_sort_slowest_first(p_enabled):
		_view_model.notify_explorer_state_changed(false)


func _on_explorer_case_selected(p_case_id: String) -> void:
	if _view_model != null:
		_view_model.set_selected_case_id(p_case_id)


func _on_benchmark_settings_changed(p_warmup: int, p_samples: int, p_iterations: int) -> void:
	if _view_model == null:
		return
	var changed: bool = _view_model.get_benchmark_view_model().set_sample_settings(
			p_warmup,
			p_samples,
			p_iterations
	)
	if changed:
		_view_model.notify_benchmark_state_changed(true)


func _on_benchmark_compare_toggled(p_enabled: bool) -> void:
	if (
			_view_model != null
			and _view_model.get_benchmark_view_model().set_compare_enabled(p_enabled)
	):
		_view_model.notify_benchmark_state_changed(true)


func _on_benchmark_selected(p_benchmark_id: String) -> void:
	if (
			_view_model != null
			and _view_model.get_benchmark_view_model().set_selected_benchmark_id(p_benchmark_id)
	):
		_view_model.notify_benchmark_state_changed(false)


func _on_benchmark_scope_selected(p_scope_path: String) -> void:
	if (
			_view_model != null
			and _view_model.get_benchmark_view_model().set_selected_scope_path(p_scope_path)
	):
		_view_model.notify_benchmark_state_changed(false)


func _on_benchmark_run_scope_requested(p_scope_path: String) -> void:
	benchmark_action_requested.emit("run_selected", { "selectors": [p_scope_path] })


func _on_summary_run_selected(p_run_number: int) -> void:
	if _view_model != null and _view_model.get_run_history_store().select_run(p_run_number):
		_view_model.notify_run_history_changed()


func _on_benchmark_run_or_stop_requested() -> void:
	var action: String = (
			"stop" if _view_model != null and _view_model.get_benchmark_view_model().is_running()
			else "run_selected"
	)
	benchmark_action_requested.emit(action, {})
