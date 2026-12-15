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
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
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
	_generic_toolbar_row.visible = not is_explorer and not is_summary
	_explorer_filter_rail.visible = is_explorer
	_summary_recent_runs_rail.visible = is_summary
	_placeholder_rail_box.visible = not is_explorer and not is_summary
	_explorer_cases_view.visible = is_explorer and healthy_and_ready
	_summary_view.visible = is_summary and healthy_and_ready
	_empty_card_panel.visible = not is_explorer and not is_summary and healthy_and_ready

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
	else:
		_apply_view_copy(active_view)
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

	var native_tab_font: Font = EditorThemeHelper.tab_font(self)
	var navigation_font_size: int = EditorThemeHelper.tab_font_size(self, _ui_scale)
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
	if _view_model != null and _view_model.active_view == EditorViewModel.WorkspaceView.EXPLORER:
		return _explorer_action_bar.are_execution_actions_disabled()
	if _view_model != null and _view_model.active_view == EditorViewModel.WorkspaceView.SUMMARY:
		return _summary_action_bar.are_execution_actions_disabled()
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
	var available_width: float = size.x
	var estimated_unclipped_width: float = 0.0
	var navigation_font: Font = EditorThemeHelper.tab_font(self)
	var navigation_font_size: int = EditorThemeHelper.tab_font_size(self, _ui_scale)
	var tab_padding: float = float(EditorThemeHelper.scaled_int(22.0, _ui_scale))
	var gap_width: float = float(EditorThemeHelper.scaled_int(4.0, _ui_scale))
	for tab_button: Button in _navigation_buttons:
		var text_width: float = navigation_font.get_string_size(
				tab_button.text,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1.0,
				navigation_font_size
		).x if navigation_font != null else float(
				tab_button.text.length() * navigation_font_size
		) * 0.6
		estimated_unclipped_width += text_width + tab_padding + gap_width
	var restore_text_width: float = navigation_font.get_string_size(
			_restore_button.text,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			EditorThemeHelper.main_font_size(self, _ui_scale)
	).x if navigation_font != null else 100.0
	estimated_unclipped_width += restore_text_width + float(
			EditorThemeHelper.scaled_int(60.0, _ui_scale)
	)
	var compact_navigation: bool = (
			available_width > 0.0
			and available_width < estimated_unclipped_width
	)
	for tab_button: Button in _navigation_buttons:
		tab_button.clip_text = compact_navigation
		tab_button.text_overrun_behavior = (
				TextServer.OVERRUN_TRIM_ELLIPSIS if compact_navigation
				else TextServer.OVERRUN_NO_TRIMMING
		)
		tab_button.size_flags_horizontal = (
				Control.SIZE_EXPAND_FILL if compact_navigation
				else Control.SIZE_SHRINK_BEGIN
		)
	_restore_button.clip_text = compact_navigation
	_restore_button.text_overrun_behavior = (
			TextServer.OVERRUN_TRIM_ELLIPSIS if compact_navigation
			else TextServer.OVERRUN_NO_TRIMMING
	)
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
		tab_button.pressed.connect(_on_navigation_tab_pressed.bind(view_value))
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
	_restore_button.pressed.connect(_on_restore_pressed)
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
	_explorer_action_bar.run_matching_requested.connect(_on_explorer_run_matching_pressed)
	_subtoolbar_stack.add_child(_explorer_action_bar)

	_summary_action_bar = SummaryActionBar.new()
	_summary_action_bar.visible = false
	_summary_action_bar.explore_tests_requested.connect(_on_explore_tests_requested)
	_summary_action_bar.rerun_selection_requested.connect(_on_rerun_historical_selection_requested)
	_summary_action_bar.stop_requested.connect(_on_stop_requested)
	_subtoolbar_stack.add_child(_summary_action_bar)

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
	_split_container.dragged.connect(_on_split_dragged)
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
	_explorer_filter_rail.run_entire_directory_requested.connect(_on_run_entire_directory_requested)
	_explorer_filter_rail.run_directory_subset_requested.connect(_on_run_directory_subset_requested)
	_explorer_filter_rail.suite_selected.connect(_on_explorer_suite_selected)
	_explorer_filter_rail.profile_selected.connect(_on_explorer_profile_selected)
	_explorer_filter_rail.save_profile_requested.connect(_on_save_profile_requested)
	_explorer_filter_rail.tag_cycled.connect(_on_explorer_tag_cycled)
	_explorer_filter_rail.tag_match_mode_selected.connect(_on_explorer_tag_match_mode_selected)
	_rail_column.add_child(_explorer_filter_rail)

	_summary_recent_runs_rail = SummaryRecentRunsRail.new()
	_summary_recent_runs_rail.visible = false
	_summary_recent_runs_rail.run_selected.connect(_on_summary_run_selected)
	_rail_column.add_child(_summary_recent_runs_rail)

	_placeholder_rail_box = VBoxContainer.new()
	_placeholder_rail_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_placeholder_rail_box.visible = false
	_rail_column.add_child(_placeholder_rail_box)

	_rail_section_label = Label.new()
	_rail_section_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_placeholder_rail_box.add_child(_rail_section_label)

	_rail_body_label = Label.new()
	_rail_body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_placeholder_rail_box.add_child(_rail_body_label)

	_rail_secondary_separator = HSeparator.new()
	_placeholder_rail_box.add_child(_rail_secondary_separator)

	_rail_secondary_label = Label.new()
	_rail_secondary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_placeholder_rail_box.add_child(_rail_secondary_label)

	_rail_secondary_body = Label.new()
	_rail_secondary_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_placeholder_rail_box.add_child(_rail_secondary_body)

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
	_setup_guidance.recheck_requested.connect(_on_recheck_requested)
	_content_column.add_child(_setup_guidance)

	_cli_diagnosis = CliDiagnosisBanner.new()
	_cli_diagnosis.retry_requested.connect(_on_retry_cli_requested)
	_content_column.add_child(_cli_diagnosis)

	_explorer_cases_view = ExplorerCasesView.new()
	_explorer_cases_view.sort_slowest_toggled.connect(_on_explorer_sort_toggled)
	_explorer_cases_view.refresh_preview_requested.connect(_on_refresh_preview_requested)
	_explorer_cases_view.suite_selected.connect(_on_explorer_suite_selected)
	_explorer_cases_view.run_suite_subset_requested.connect(_on_run_suite_subset_requested)
	_explorer_cases_view.run_entire_suite_requested.connect(_on_run_entire_suite_requested)
	_explorer_cases_view.run_case_requested.connect(_on_run_case_requested)
	_explorer_cases_view.case_selected.connect(_on_explorer_case_selected)
	_explorer_cases_view.open_source_requested.connect(_on_open_source_requested)
	_explorer_cases_view.clear_filters_requested.connect(_on_explorer_clear_filters_pressed)
	_content_column.add_child(_explorer_cases_view)

	_summary_view = SummaryView.new()
	_summary_view.visible = false
	_summary_view.explore_tests_requested.connect(_on_explore_tests_requested)
	_summary_view.rerun_historical_case_requested.connect(_on_rerun_historical_case_requested)
	_summary_view.open_source_requested.connect(_on_open_source_requested)
	_content_column.add_child(_summary_view)

	_empty_card_panel = PanelContainer.new()
	_empty_card_panel.name = "WorkspaceEmptyStatePanel"
	_empty_card_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_card_panel.visible = false
	_content_column.add_child(_empty_card_panel)

	_empty_card_box = VBoxContainer.new()
	_empty_card_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_card_panel.add_child(_empty_card_box)

	_empty_kicker_label = Label.new()
	_empty_kicker_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_card_box.add_child(_empty_kicker_label)

	_empty_heading_label = Label.new()
	_empty_heading_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_card_box.add_child(_empty_heading_label)

	_empty_description_label = Label.new()
	_empty_description_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_card_box.add_child(_empty_description_label)


func _apply_view_copy(p_active_view: int) -> void:
	match p_active_view:
		EditorViewModel.WorkspaceView.BENCHMARKS:
			_view_title_label.text = "Benchmarks"
			_view_subtitle_label.text = "Sample distributions and baseline comparisons"
			_primary_action_button.text = "Run benchmark"
			_rail_section_label.text = "BENCHMARKS"
			_rail_body_label.text = "No benchmarks loaded yet."
			_rail_secondary_separator.visible = true
			_rail_secondary_label.visible = true
			_rail_secondary_body.visible = true
			_rail_secondary_label.text = "BASELINE"
			_rail_secondary_body.text = (
					"Positive deltas indicate slower execution. "
					+ "Comparisons are informational."
			)
			_empty_kicker_label.text = "BENCHMARKS"
			_empty_heading_label.text = "No benchmark samples yet"
			_empty_description_label.text = (
					"Select a discovered benchmark to inspect per-iteration timings and compare "
					+ "against a saved baseline."
			)
		_:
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


func _on_navigation_tab_pressed(p_view: int) -> void:
	view_selected.emit(p_view)


func _on_primary_action_pressed() -> void:
	if _view_model != null and _view_model.is_running():
		stop_requested.emit()
	else:
		run_all_requested.emit()


func _on_explorer_run_matching_pressed() -> void:
	run_matching_requested.emit()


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


func _on_run_entire_directory_requested(p_directory_path: String) -> void:
	run_entire_directory_requested.emit(p_directory_path)


func _on_run_directory_subset_requested(p_directory_path: String) -> void:
	run_directory_subset_requested.emit(p_directory_path)


func _on_run_entire_suite_requested(p_suite_id: String) -> void:
	run_entire_suite_requested.emit(p_suite_id)


func _on_run_suite_subset_requested(p_suite_id: String) -> void:
	run_suite_subset_requested.emit(p_suite_id)


func _on_run_case_requested(p_case_id: String) -> void:
	run_case_requested.emit(p_case_id)


func _on_open_source_requested(p_location: Dictionary[String, Variant]) -> void:
	open_source_requested.emit(p_location)


func _on_refresh_preview_requested() -> void:
	refresh_preview_requested.emit()


func _on_save_profile_requested() -> void:
	save_profile_requested.emit()


func _on_restore_pressed() -> void:
	restore_dock_requested.emit()


func _on_recheck_requested() -> void:
	recheck_runtime_requested.emit()


func _on_retry_cli_requested() -> void:
	retry_cli_requested.emit()


func _on_split_dragged(p_offset: int) -> void:
	split_offset_changed.emit(p_offset)


func _on_explore_tests_requested() -> void:
	view_selected.emit(EditorViewModel.WorkspaceView.EXPLORER)


func _on_rerun_historical_selection_requested() -> void:
	rerun_historical_selection_requested.emit()


func _on_rerun_historical_case_requested(p_run_number: int, p_case_id: String) -> void:
	rerun_historical_case_requested.emit(p_run_number, p_case_id)


func _on_stop_requested() -> void:
	stop_requested.emit()


func _on_summary_run_selected(p_run_number: int) -> void:
	if _view_model != null and _view_model.get_run_history_store().select_run(p_run_number):
		_view_model.notify_run_history_changed()
