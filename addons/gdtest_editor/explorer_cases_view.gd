## Main Explorer panel showing dynamic scope header, warning banner, and suite-grouped test table.
@tool
extends VBoxContainer

## Emitted when the user toggles between suite grouping and slowest-first duration ordering.
signal sort_slowest_toggled(enabled: bool)
## Emitted when the user requests refreshing the authoritative CLI preview.
signal refresh_preview_requested
## Emitted when the user clicks a suite header to filter to that canonical suite ID.
signal suite_selected(suite_id: String)
## Emitted when the user runs the visible filtered subset of a suite (`Run shown`).
signal run_suite_subset_requested(suite_id: String)
## Emitted when the user runs an entire suite regardless of other Explorer filters.
signal run_entire_suite_requested(suite_id: String)
## Emitted when the user runs a single test case by stable ID.
signal run_case_requested(case_id: String)
## Emitted when the user selects a test case row in the Explorer.
signal case_selected(case_id: String)
## Emitted when the user activates source navigation for a case location.
signal open_source_requested(location: Dictionary[String, Variant])
## Emitted when the user clicks `Clear filters` in the empty state.
signal clear_filters_requested

## Pure row and tag pill UI builders.
const CaseRowBuilder = preload("res://addons/gdtest_editor/explorer_case_row_builder.gd")
## Pure catalog facet projections and suite grouping helpers.
const CatalogProjector = preload("res://addons/gdtest_editor/explorer_catalog_projector.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Pure normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

const _MENU_RUN_SUITE_SUBSET: int = 1
const _MENU_RUN_ENTIRE_SUITE: int = 2

var _ui_scale: float = 1.0
var _has_applied_theme: bool = false
var _styled_sort_active: bool = false
var _view_model: EditorViewModel
var _collapsed_suites: Dictionary[String, bool] = {}
var _suite_run_buttons: Dictionary[String, Button] = {}
var _case_run_buttons: Dictionary[String, Button] = {}
var _last_render_signature: String = ""

var _header_row: HBoxContainer
var _heading_label: Label
var _sort_button: Button

var _subtitle_row: HBoxContainer
var _subtitle_label: Label
var _narrowing_badge_panel: PanelContainer
var _narrowing_badge_label: Label

var _warning_panel: PanelContainer
var _warning_row: HBoxContainer
var _warning_icon: TextureRect
var _warning_message_label: Label
var _refresh_preview_button: Button

var _table_container: VBoxContainer
var _table_header_panel: PanelContainer
var _table_header_row: HBoxContainer
var _header_test_label: Label
var _header_tags_label: Label
var _header_duration_label: Label
var _header_action_spacer: Control
var _rows_container: VBoxContainer

var _empty_panel: PanelContainer
var _empty_box: VBoxContainer
var _empty_heading_label: Label
var _empty_description_label: Label
var _empty_clear_button: Button

var _suite_context_menu: PopupMenu
var _context_suite_id: String = ""


func _init() -> void:
	name = "ExplorerCasesView"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_build_layout()


## Synchronizes heading, subtitle metrics, revision warning banner, and table rows with state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var result_store: TestResultStore = _view_model.get_result_store()
	var visible_cases: Array[Dictionary] = filter_model.get_visible_cases(
			result_store,
			_view_model.filter_text,
			_view_model.failed_only
	)
	var total_catalog_cases: int = result_store.get_all_case_ids().size()
	var preview_ready: bool = filter_model.is_preview_ready(result_store)

	_heading_label.text = filter_model.format_scope_heading(
			result_store,
			_view_model.filter_text,
			_view_model.failed_only
	)
	_sort_button.text = "Group by suite" if filter_model.sort_slowest_first else "Slowest first"
	_sort_button.set_pressed_no_signal(filter_model.sort_slowest_first)
	if _has_applied_theme and filter_model.sort_slowest_first != _styled_sort_active:
		_apply_sort_button_style(filter_model.sort_slowest_first)

	_subtitle_label.text = _format_subtitle_metrics(
			visible_cases,
			total_catalog_cases,
			filter_model,
			result_store
	)
	var is_narrowing_profile: bool = filter_model.is_narrowing_active_profile()
	_narrowing_badge_panel.visible = is_narrowing_profile
	if is_narrowing_profile:
		_narrowing_badge_label.text = (
				"Profile '%s' narrowed by Explorer filters"
				% filter_model.selected_profile_name
		)

	var warning_text: String = _resolve_banner_message(filter_model)
	_warning_panel.visible = not warning_text.is_empty()
	_warning_message_label.text = warning_text
	_refresh_preview_button.disabled = (
			not _view_model.can_execute_tests()
			or filter_model.preview_pending
	)

	var has_rows: bool = not visible_cases.is_empty()
	_table_container.visible = has_rows
	_empty_panel.visible = not has_rows
	if not has_rows:
		_bind_empty_state(total_catalog_cases, filter_model)
		_clear_children(_rows_container)
		_suite_run_buttons.clear()
		_case_run_buttons.clear()
		_last_render_signature = ""
		return

	_rebuild_table_rows(visible_cases, filter_model, preview_ready)


## Applies active Godot editor theme tokens, fonts, and scale to the Explorer main panel.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	var surface: Color = EditorThemeHelper.surface_color(self)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var warning: Color = EditorThemeHelper.warning_color(self)
	var bold_font: Font = EditorThemeHelper.bold_font(self)

	var heading_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.38)
	var body_font_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84)

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, _ui_scale))
	_header_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	_heading_label.add_theme_color_override(&"font_color", primary_text)
	_heading_label.add_theme_font_size_override(&"font_size", heading_font_size)
	if bold_font != null:
		_heading_label.add_theme_font_override(&"font", bold_font)

	var sort_active: bool = _sort_button.button_pressed
	_apply_sort_button_style(sort_active)
	_sort_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_sort_button.custom_minimum_size = Vector2(
			0.0,
			float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
	)

	_subtitle_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	_subtitle_label.add_theme_color_override(&"font_color", muted_text)
	_subtitle_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_narrowing_badge_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(
					surface.lerp(accent, 0.16),
					surface.lerp(accent, 0.45),
					_ui_scale
			)
	)
	_narrowing_badge_label.add_theme_color_override(&"font_color", accent)
	_narrowing_badge_label.add_theme_font_size_override(&"font_size", caption_font_size)

	_warning_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(warning, 0.14),
					warning,
					_ui_scale,
					12.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_warning_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	var warning_icon_size: float = float(EditorThemeHelper.scaled_int(16.0, _ui_scale))
	_warning_icon.custom_minimum_size = Vector2(warning_icon_size, warning_icon_size)
	_warning_icon.texture = EditorThemeHelper.editor_icon(self, &"StatusWarning")
	_warning_icon.modulate = warning
	_warning_message_label.add_theme_color_override(&"font_color", primary_text)
	_warning_message_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_refresh_preview_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_apply_outline_styles(_refresh_preview_button, false)

	_table_header_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(rail_surface, border, _ui_scale, 12.0, 8.0, 1.0)
	)
	_table_header_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)
	for header_label: Label in [_header_test_label, _header_tags_label, _header_duration_label]:
		header_label.add_theme_color_override(&"font_color", muted_text)
		header_label.add_theme_font_size_override(&"font_size", caption_font_size)
	_header_action_spacer.custom_minimum_size = Vector2(
			float(EditorThemeHelper.scaled_int(40.0, _ui_scale)),
			0.0
	)
	_rows_container.add_theme_constant_override(&"separation", 0)

	_empty_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border,
					_ui_scale,
					20.0,
					18.0,
					0.0,
					1.0,
					5.0
			)
	)
	_empty_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_empty_heading_label.add_theme_color_override(&"font_color", primary_text)
	_empty_heading_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 1.12)
	)
	if bold_font != null:
		_empty_heading_label.add_theme_font_override(&"font", bold_font)
	_empty_description_label.add_theme_color_override(&"font_color", muted_text)
	_empty_description_label.add_theme_font_size_override(&"font_size", body_font_size)
	_empty_clear_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_apply_outline_styles(_empty_clear_button, false)

	_has_applied_theme = true
	_last_render_signature = ""
	if _view_model != null:
		bind_view_model(_view_model)


## Returns the dynamic scope heading text for automated verification.
func get_heading_text() -> String:
	return _heading_label.text


## Returns the subtitle metrics text for automated verification.
func get_subtitle_text() -> String:
	return _subtitle_label.text


## Returns whether the revision/changed-scope warning banner is currently visible.
func is_warning_banner_visible() -> bool:
	return _warning_panel.visible


## Returns the warning banner message text.
func get_warning_banner_text() -> String:
	return _warning_message_label.text


## Returns the Slowest first toggle button for automated verification.
func get_sort_button() -> Button:
	return _sort_button


## Returns the `Run shown` button for a canonical suite ID, or null when absent.
func get_suite_run_button(p_suite_id: String) -> Button:
	return _suite_run_buttons.get(p_suite_id, null) as Button


## Returns the per-case run button for a stable case ID, or null when absent.
func get_case_run_button(p_case_id: String) -> Button:
	return _case_run_buttons.get(p_case_id, null) as Button


## Opens the contextual suite run menu distinguishing visible subset vs entire suite.
func open_suite_context_menu(p_suite_id: String, p_screen_position: Vector2i) -> void:
	if p_suite_id.is_empty() or _view_model == null:
		return
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var result_store: TestResultStore = _view_model.get_result_store()
	var total_in_suite: int = 0
	for option_variant: Variant in filter_model.build_suite_options(result_store):
		var option: Dictionary[String, Variant] = Framing.to_string_dict(option_variant)
		if str(option.get("suite_id", "")) == p_suite_id:
			total_in_suite = int(option.get("case_count", 0))
			break
	var subset_plan: Dictionary[String, Variant] = filter_model.build_launch_plan(
			result_store,
			_view_model.filter_text,
			_view_model.failed_only,
			"",
			p_suite_id
	)
	var shown_count: int = 0
	if bool(subset_plan.get("ok", false)):
		var subset_ids: PackedStringArray = subset_plan.get("case_ids", PackedStringArray())
		shown_count = subset_ids.size()

	_context_suite_id = p_suite_id
	var can_launch: bool = _view_model.can_execute_tests() and not _view_model.is_running()
	_suite_context_menu.clear()
	_suite_context_menu.add_item(
			"Run visible subset (%d shown)" % shown_count,
			_MENU_RUN_SUITE_SUBSET
	)
	_suite_context_menu.set_item_disabled(0, not can_launch or shown_count == 0)
	_suite_context_menu.add_item(
			"Run entire suite (%d total)" % total_in_suite,
			_MENU_RUN_ENTIRE_SUITE
	)
	_suite_context_menu.set_item_disabled(1, not can_launch or total_in_suite == 0)
	_suite_context_menu.position = p_screen_position
	_suite_context_menu.popup()


func _build_layout() -> void:
	_header_row = HBoxContainer.new()
	_header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_header_row)

	_heading_label = Label.new()
	_heading_label.name = "ExplorerHeadingLabel"
	_heading_label.text = "All tests"
	_heading_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_heading_label.clip_text = true
	_heading_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_header_row.add_child(_heading_label)

	_sort_button = Button.new()
	_sort_button.name = "SlowestFirstButton"
	_sort_button.text = "Slowest first"
	_sort_button.toggle_mode = true
	_sort_button.focus_mode = Control.FOCUS_ALL
	_sort_button.toggled.connect(_on_sort_toggled)
	_header_row.add_child(_sort_button)

	_subtitle_row = HBoxContainer.new()
	_subtitle_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_subtitle_row.add_theme_constant_override(&"separation", 10)
	add_child(_subtitle_row)

	_subtitle_label = Label.new()
	_subtitle_label.name = "ExplorerSubtitleLabel"
	_subtitle_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_subtitle_label.clip_text = true
	_subtitle_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_subtitle_row.add_child(_subtitle_label)

	_narrowing_badge_panel = PanelContainer.new()
	_narrowing_badge_panel.name = "ProfileNarrowingBadge"
	_narrowing_badge_panel.visible = false
	_subtitle_row.add_child(_narrowing_badge_panel)

	_narrowing_badge_label = Label.new()
	_narrowing_badge_panel.add_child(_narrowing_badge_label)

	_warning_panel = PanelContainer.new()
	_warning_panel.name = "ExplorerScopeWarningBanner"
	_warning_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_warning_panel.visible = false
	add_child(_warning_panel)

	_warning_row = HBoxContainer.new()
	_warning_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_warning_row.add_theme_constant_override(&"separation", 8)
	_warning_panel.add_child(_warning_row)

	_warning_icon = TextureRect.new()
	_warning_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_warning_icon.custom_minimum_size = Vector2(16.0, 16.0)
	_warning_row.add_child(_warning_icon)

	_warning_message_label = Label.new()
	_warning_message_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_warning_message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_warning_row.add_child(_warning_message_label)

	_refresh_preview_button = Button.new()
	_refresh_preview_button.name = "RefreshPreviewButton"
	_refresh_preview_button.text = "Refresh preview"
	_refresh_preview_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_refresh_preview_button.pressed.connect(_on_refresh_preview_pressed)
	_warning_row.add_child(_refresh_preview_button)

	_table_container = VBoxContainer.new()
	_table_container.name = "ExplorerTableContainer"
	_table_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_table_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_table_container.add_theme_constant_override(&"separation", 0)
	add_child(_table_container)

	_table_header_panel = PanelContainer.new()
	_table_header_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_table_container.add_child(_table_header_panel)

	_table_header_row = HBoxContainer.new()
	_table_header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_table_header_row.add_theme_constant_override(&"separation", 12)
	_table_header_panel.add_child(_table_header_row)

	_header_test_label = Label.new()
	_header_test_label.text = "Test"
	_header_test_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header_test_label.size_flags_stretch_ratio = 0.50
	_table_header_row.add_child(_header_test_label)

	_header_tags_label = Label.new()
	_header_tags_label.text = "Tags"
	_header_tags_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header_tags_label.size_flags_stretch_ratio = 0.30
	_table_header_row.add_child(_header_tags_label)

	_header_duration_label = Label.new()
	_header_duration_label.text = "Duration"
	_header_duration_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header_duration_label.size_flags_stretch_ratio = 0.14
	_table_header_row.add_child(_header_duration_label)

	_header_action_spacer = Control.new()
	_table_header_row.add_child(_header_action_spacer)

	_rows_container = VBoxContainer.new()
	_rows_container.name = "ExplorerRowsContainer"
	_rows_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_table_container.add_child(_rows_container)

	_empty_panel = PanelContainer.new()
	_empty_panel.name = "ExplorerEmptyStatePanel"
	_empty_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_panel.visible = false
	add_child(_empty_panel)

	_empty_box = VBoxContainer.new()
	_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_panel.add_child(_empty_box)

	_empty_heading_label = Label.new()
	_empty_heading_label.text = "No matching tests"
	_empty_box.add_child(_empty_heading_label)

	_empty_description_label = Label.new()
	_empty_description_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_box.add_child(_empty_description_label)

	_empty_clear_button = Button.new()
	_empty_clear_button.name = "EmptyClearFiltersButton"
	_empty_clear_button.text = "Clear filters"
	_empty_clear_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_empty_clear_button.pressed.connect(_on_clear_filters_pressed)
	_empty_box.add_child(_empty_clear_button)

	_suite_context_menu = PopupMenu.new()
	_suite_context_menu.name = "SuiteContextMenu"
	_suite_context_menu.id_pressed.connect(_on_suite_context_menu_id_pressed)
	add_child(_suite_context_menu)


func _rebuild_table_rows(
		p_visible_cases: Array[Dictionary],
		p_filter_model: ExplorerFilterModel,
		p_preview_ready: bool
) -> void:
	var selected_case_id: String = _view_model.selected_case_id
	var can_execute: bool = _view_model.can_execute_tests() and not _view_model.is_running()
	var signature: String = _compute_rows_signature(
			p_visible_cases,
			p_filter_model,
			selected_case_id,
			can_execute,
			p_preview_ready
	)
	if signature == _last_render_signature:
		return
	_last_render_signature = signature

	_clear_children(_rows_container)
	_suite_run_buttons.clear()
	_case_run_buttons.clear()

	var callbacks: Dictionary[String, Callable] = {
		"header_gui_input": _on_suite_header_gui_input,
		"collapse_toggled": _on_suite_collapse_toggled,
		"suite_selected": _on_suite_name_pressed,
		"run_subset": _on_run_suite_subset_pressed,
		"case_gui_input": _on_case_row_gui_input,
		"run_case": _on_run_case_pressed,
	}

	if p_filter_model.sort_slowest_first:
		for case_variant: Variant in p_visible_cases:
			var case_row: Dictionary[String, Variant] = Framing.to_string_dict(case_variant)
			_rows_container.add_child(
					CaseRowBuilder.build_case_row(
							self,
							_ui_scale,
							case_row,
							p_filter_model,
							selected_case_id,
							can_execute,
							true,
							callbacks,
							_case_run_buttons
					)
			)
		return

	var groups: Array[Dictionary] = CatalogProjector.group_cases_by_suite(p_visible_cases)
	for group_variant: Variant in groups:
		var group: Dictionary[String, Variant] = Framing.to_string_dict(group_variant)
		var suite_id: String = str(group["suite_id"])
		var is_collapsed: bool = bool(_collapsed_suites.get(suite_id, false))
		_rows_container.add_child(
				CaseRowBuilder.build_suite_header_row(
						self,
						_ui_scale,
						group,
						is_collapsed,
						can_execute and p_preview_ready,
						callbacks,
						_suite_run_buttons
				)
		)
		if is_collapsed:
			continue
		for case_variant: Variant in Framing.array_field(group, "cases"):
			if typeof(case_variant) == TYPE_DICTIONARY:
				_rows_container.add_child(
						CaseRowBuilder.build_case_row(
								self,
								_ui_scale,
								Framing.to_string_dict(case_variant),
								p_filter_model,
								selected_case_id,
								can_execute,
								false,
								callbacks,
								_case_run_buttons
						)
				)


func _bind_empty_state(p_total_catalog_cases: int, p_filter_model: ExplorerFilterModel) -> void:
	var has_filters: bool = (
			p_filter_model.has_cli_filters()
			or not _view_model.filter_text.strip_edges().is_empty()
			or _view_model.failed_only
	)
	if p_filter_model.preview_pending:
		_empty_heading_label.text = "Updating preview..."
		_empty_description_label.text = "Querying gdtest list --json for the active selection."
		_empty_clear_button.visible = false
	elif not p_filter_model.preview_error.is_empty():
		_empty_heading_label.text = "Preview unavailable"
		_empty_description_label.text = p_filter_model.preview_error
		_empty_clear_button.visible = has_filters
	elif p_total_catalog_cases == 0 and not has_filters:
		_empty_heading_label.text = "No tests discovered yet"
		_empty_description_label.text = (
				"Enabling the plugin never launches tests automatically. "
				+ "Press Run all to execute tests asynchronously through the gdtest CLI bridge."
		)
		_empty_clear_button.visible = false
	else:
		_empty_heading_label.text = "No matching tests"
		_empty_description_label.text = (
				"No tests match the active directory, suite, profile, "
				+ "tag, or status filters."
		)
		_empty_clear_button.visible = has_filters


func _format_subtitle_metrics(
		p_visible_cases: Array[Dictionary],
		p_total_catalog_cases: int,
		p_filter_model: ExplorerFilterModel,
		p_result_store: TestResultStore
) -> String:
	var passed: int = 0
	var failed: int = 0
	var skipped: int = 0
	for row_variant: Variant in p_visible_cases:
		var row: Dictionary[String, Variant] = Framing.to_string_dict(row_variant)
		match str(row.get("status", "unrun")):
			"pass":
				passed += 1
			"fail", "error":
				failed += 1
			"skip":
				skipped += 1
	var run_context: String = "No runs yet"
	if p_filter_model.preview_pending:
		run_context = "Updating preview..."
	elif _view_model.is_running():
		run_context = _view_model.format_run_summary()
	elif _view_model.run_state != JsonlStreamParser.BridgeState.IDLE:
		var metrics: Dictionary[String, Variant] = p_result_store.get_summary_metrics()
		var scope_kind: String = str(metrics.get("scope_kind", TestResultStore.SCOPE_ALL))
		run_context = (
				"Last full run" if scope_kind == TestResultStore.SCOPE_ALL
				else "Last scoped run"
		)
	var denominator: int = maxi(p_total_catalog_cases, p_visible_cases.size())
	return "%d of %d tests   ·   %d passed   ·   %d failed   ·   %d skipped   ·   %s" % [
		p_visible_cases.size(),
		denominator,
		passed,
		failed,
		skipped,
		run_context,
	]


func _resolve_banner_message(p_filter_model: ExplorerFilterModel) -> String:
	if not p_filter_model.scope_change_warning.is_empty():
		return p_filter_model.scope_change_warning
	if not p_filter_model.preview_error.is_empty():
		return p_filter_model.preview_error
	return ""


func _compute_rows_signature(
		p_visible_cases: Array[Dictionary],
		p_filter_model: ExplorerFilterModel,
		p_selected_case_id: String,
		p_can_execute: bool,
		p_preview_ready: bool
) -> String:
	var parts: PackedStringArray = PackedStringArray(
			[
				str(p_filter_model.sort_slowest_first),
				p_selected_case_id,
				str(p_can_execute),
				str(p_preview_ready),
				",".join(p_filter_model.get_included_tags()),
			]
	)
	for collapsed_key: String in _collapsed_suites.keys():
		if bool(_collapsed_suites[collapsed_key]):
			parts.append("c:" + collapsed_key)
	for row_variant: Variant in p_visible_cases:
		var row: Dictionary[String, Variant] = Framing.to_string_dict(row_variant)
		parts.append(
				"%s:%s:%d:%s:%s" % [
					str(row.get("id", "")),
					str(row.get("status", "")),
					int(row.get("duration_ns", 0)),
					str(row.get("is_prior", false)),
					",".join(
							TestResultNormalizer.to_string_array(Framing.array_field(row, "tags"))
					),
				]
		)
	return "|".join(parts)


func _on_sort_toggled(p_pressed: bool) -> void:
	sort_slowest_toggled.emit(p_pressed)


func _on_refresh_preview_pressed() -> void:
	refresh_preview_requested.emit()


func _on_clear_filters_pressed() -> void:
	clear_filters_requested.emit()


func _on_suite_collapse_toggled(p_suite_id: String) -> void:
	_collapsed_suites[p_suite_id] = not bool(_collapsed_suites.get(p_suite_id, false))
	_last_render_signature = ""
	if _view_model != null:
		bind_view_model(_view_model)


func _on_suite_name_pressed(p_suite_id: String) -> void:
	suite_selected.emit(p_suite_id)


func _on_suite_header_gui_input(p_event: InputEvent, p_suite_id: String) -> void:
	if p_event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = p_event as InputEventMouseButton
		if mouse_event.button_index == MOUSE_BUTTON_RIGHT and mouse_event.pressed:
			open_suite_context_menu(p_suite_id, DisplayServer.mouse_get_position())
			accept_event()


func _on_suite_context_menu_id_pressed(p_id: int) -> void:
	if _context_suite_id.is_empty():
		return
	if p_id == _MENU_RUN_SUITE_SUBSET:
		run_suite_subset_requested.emit(_context_suite_id)
	elif p_id == _MENU_RUN_ENTIRE_SUITE:
		run_entire_suite_requested.emit(_context_suite_id)


func _on_run_suite_subset_pressed(p_suite_id: String) -> void:
	run_suite_subset_requested.emit(p_suite_id)


func _on_run_case_pressed(p_case_id: String) -> void:
	run_case_requested.emit(p_case_id)


func _on_case_row_gui_input(p_event: InputEvent, p_case_row: Dictionary[String, Variant]) -> void:
	if not p_event is InputEventMouseButton:
		return
	var mouse_event: InputEventMouseButton = p_event as InputEventMouseButton
	if mouse_event.button_index != MOUSE_BUTTON_LEFT or not mouse_event.pressed:
		return
	var case_id: String = str(p_case_row.get("id", ""))
	if not case_id.is_empty():
		case_selected.emit(case_id)
	if mouse_event.double_click:
		open_source_requested.emit(
				{
					"file": str(p_case_row.get("file", "")),
					"line": int(p_case_row.get("line", 0)),
					"column": int(p_case_row.get("column", 0)),
				}
		)


func _apply_sort_button_style(p_sort_active: bool) -> void:
	_styled_sort_active = p_sort_active
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	_apply_outline_styles(_sort_button, p_sort_active)
	_sort_button.add_theme_color_override(&"font_color", accent if p_sort_active else primary_text)
	_sort_button.add_theme_color_override(&"font_pressed_color", accent)


func _apply_outline_styles(p_button: Button, p_active: bool) -> void:
	var normal: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			p_active,
			false
	)
	var hover: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			p_active,
			true
	)
	p_button.add_theme_stylebox_override(&"normal", normal)
	p_button.add_theme_stylebox_override(&"pressed", normal)
	p_button.add_theme_stylebox_override(&"hover", hover)
	p_button.add_theme_stylebox_override(&"hover_pressed", hover)


static func _clear_children(p_container: Node) -> void:
	for child: Node in p_container.get_children():
		p_container.remove_child(child)
		child.queue_free()
