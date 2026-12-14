## Main scrollable Summary workspace view displaying per-run KPIs, timings, and result drill-down.
@tool
extends VBoxContainer

## Emitted when the user clicks `Explore tests` from the empty state or mismatch banner.
signal explore_tests_requested
## Emitted when the user requests running a single case from the inline historical inspector.
signal rerun_historical_case_requested(run_number: int, case_id: String)
## Emitted when the user activates a validated source location link inside findings or inspector.
signal open_source_requested(location: Dictionary[String, Variant])

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Failure and result inspector panel reused for historical case drill-down.
const FailureInspectorPanel = preload("res://addons/gdtest_editor/failure_inspector_panel.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Run-level non-case diagnostic banners reused for historical run findings.
const RunDiagnosticsPanel = preload("res://addons/gdtest_editor/run_diagnostics_panel.gd")
## Pure formatting and timing projection helpers for run history.
const RunHistoryFormatter = preload("res://addons/gdtest_editor/run_history_formatter.gd")
## Immutable bounded session run history store script.
const RunHistoryStore = preload("res://addons/gdtest_editor/run_history_store.gd")
## Pure UI builders for Summary KPI cells, proportional bars, and timing/result tables.
const SummaryTablesBuilder = preload("res://addons/gdtest_editor/summary_tables_builder.gd")

const _STACK_BREAKPOINT_LOGICAL: float = 640.0
const _MAX_SLOWEST_CASES: int = 5

var _ui_scale: float = 1.0
var _view_model: EditorViewModel
var _selected_run_number: int = 0
var _stacked_middle: bool = false

var _empty_card: PanelContainer
var _mismatch_banner: PanelContainer
var _mismatch_text_label: Label
var _run_content_box: VBoxContainer
var _eyebrow_row: HFlowContainer
var _eyebrow_label: Label
var _scope_title_label: Label
var _scope_detail_label: Label
var _kpi_flow: HFlowContainer
var _meter_slot: VBoxContainer
var _findings_slot: VBoxContainer
var _diagnostics_panel: RunDiagnosticsPanel
var _empty_notice_panel: PanelContainer
var _middle_box: BoxContainer
var _slowest_column: VBoxContainer
var _phases_column: VBoxContainer
var _all_results_section: VBoxContainer
var _inline_inspector: FailureInspectorPanel

var _elapsed_value_text: String = ""
var _sum_case_times_text: String = ""
var _slowest_case_ids: PackedStringArray = PackedStringArray()
var _phase_keys: PackedStringArray = PackedStringArray()
var _phases_unavailable_visible: bool = false


func _init() -> void:
	name = "SummaryView"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_build_containers()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_RESIZED and is_node_ready():
		_update_responsive_columns()


## Rebuilds the Summary view from the currently selected run in `RunHistoryStore`.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	_rebuild()


## Refreshes typography, colors, spacing, and responsive breakpoints for the active theme and scale.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(16.0, _ui_scale))
	_run_content_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(16.0, _ui_scale)
	)
	_update_responsive_columns()
	if _view_model != null:
		_rebuild()


## Selects or toggles one case ID inside the active historical run's inline inspector.
func select_case_for_drilldown(p_case_id: String, p_toggle: bool = false) -> void:
	if _view_model == null or _selected_run_number <= 0:
		return
	var history_store: RunHistoryStore = _view_model.get_run_history_store()
	var current_case: String = history_store.get_selected_case_in_run(_selected_run_number)
	var next_case: String = "" if p_toggle and current_case == p_case_id else p_case_id
	history_store.select_case_in_run(_selected_run_number, next_case)
	_rebuild()


## Returns the rendered run eyebrow label text (e.g. `RUN #3  /  LATEST RESULT`).
func get_eyebrow_text() -> String:
	return _eyebrow_label.text if _eyebrow_label != null else ""


## Returns the rendered scope heading text (e.g. `All tests`).
func get_scope_title_text() -> String:
	return _scope_title_label.text if _scope_title_label != null else ""


## Returns the rendered `Elapsed` KPI text (`482 ms` or `Unavailable`).
func get_elapsed_value_text() -> String:
	return _elapsed_value_text


## Returns the rendered `Sum of case times` KPI text.
func get_sum_case_times_text() -> String:
	return _sum_case_times_text


## Returns the ordered case IDs rendered in the `Slowest tests` table.
func get_slowest_case_ids() -> PackedStringArray:
	return _slowest_case_ids.duplicate()


## Returns the ordered timing keys rendered in the `Time by phase` table.
func get_phase_keys() -> PackedStringArray:
	return _phase_keys.duplicate()


## Returns whether the explicit `Unavailable` phase-timing notice is currently visible.
func is_phases_unavailable_visible() -> bool:
	return _phases_unavailable_visible


## Returns whether the fail-closed historical rerun mismatch banner is currently visible.
func is_mismatch_banner_visible() -> bool:
	return _mismatch_banner != null and _mismatch_banner.visible


## Returns the text of the historical rerun mismatch banner, or empty when hidden.
func get_mismatch_banner_text() -> String:
	return (
			_mismatch_text_label.text if _mismatch_text_label != null and _mismatch_banner.visible
			else ""
	)


## Returns the active inline `FailureInspectorPanel` for the drilled-in case, or null if collapsed.
func get_inline_inspector() -> FailureInspectorPanel:
	return _inline_inspector


## Returns the `RunDiagnosticsPanel` rendered for the currently selected run snapshot.
func get_diagnostics_panel() -> RunDiagnosticsPanel:
	return _diagnostics_panel


func _build_containers() -> void:
	_empty_card = PanelContainer.new()
	_empty_card.name = "SummaryEmptyStateCard"
	_empty_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_empty_card)

	_mismatch_banner = PanelContainer.new()
	_mismatch_banner.name = "HistoricalRerunMismatchBanner"
	_mismatch_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mismatch_banner.visible = false
	add_child(_mismatch_banner)

	_run_content_box = VBoxContainer.new()
	_run_content_box.name = "SummaryRunContent"
	_run_content_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_run_content_box)

	var header_block: VBoxContainer = VBoxContainer.new()
	header_block.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_block.add_theme_constant_override(&"separation", 4)
	_run_content_box.add_child(header_block)

	_eyebrow_row = HFlowContainer.new()
	_eyebrow_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_block.add_child(_eyebrow_row)

	_eyebrow_label = Label.new()
	_eyebrow_label.name = "SummaryEyebrowLabel"
	_eyebrow_row.add_child(_eyebrow_label)

	_scope_title_label = Label.new()
	_scope_title_label.name = "SummaryScopeTitleLabel"
	_scope_title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	header_block.add_child(_scope_title_label)

	_scope_detail_label = Label.new()
	_scope_detail_label.name = "SummaryScopeDetailLabel"
	_scope_detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_scope_detail_label.visible = false
	header_block.add_child(_scope_detail_label)

	_kpi_flow = HFlowContainer.new()
	_kpi_flow.name = "SummaryKpiStrip"
	_kpi_flow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_run_content_box.add_child(_kpi_flow)

	_meter_slot = VBoxContainer.new()
	_meter_slot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_run_content_box.add_child(_meter_slot)

	_findings_slot = VBoxContainer.new()
	_findings_slot.name = "SummaryFindingsSlot"
	_findings_slot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_run_content_box.add_child(_findings_slot)

	_diagnostics_panel = RunDiagnosticsPanel.new()
	_diagnostics_panel.open_source_requested.connect(_on_open_source_requested)
	_findings_slot.add_child(_diagnostics_panel)

	_empty_notice_panel = PanelContainer.new()
	_empty_notice_panel.name = "EmptySelectionNoticeBanner"
	_empty_notice_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_notice_panel.visible = false
	_findings_slot.add_child(_empty_notice_panel)

	_middle_box = BoxContainer.new()
	_middle_box.name = "SummaryMiddleColumns"
	_middle_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_run_content_box.add_child(_middle_box)

	_slowest_column = VBoxContainer.new()
	_slowest_column.name = "SlowestTestsSection"
	_slowest_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_slowest_column.size_flags_stretch_ratio = 1.3
	_middle_box.add_child(_slowest_column)

	_phases_column = VBoxContainer.new()
	_phases_column.name = "TimeByPhaseSection"
	_phases_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_phases_column.size_flags_stretch_ratio = 1.0
	_middle_box.add_child(_phases_column)

	_all_results_section = VBoxContainer.new()
	_all_results_section.name = "AllResultsSection"
	_all_results_section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_run_content_box.add_child(_all_results_section)


func _update_responsive_columns() -> void:
	if _middle_box == null:
		return
	var should_stack: bool = size.x > 0.0 and size.x < _STACK_BREAKPOINT_LOGICAL * _ui_scale
	_stacked_middle = should_stack
	_middle_box.vertical = should_stack
	_middle_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(18.0 if should_stack else 28.0, _ui_scale)
	)


func _rebuild() -> void:
	_inline_inspector = null
	_elapsed_value_text = ""
	_sum_case_times_text = ""
	_slowest_case_ids = PackedStringArray()
	_phase_keys = PackedStringArray()
	_phases_unavailable_visible = false

	if _view_model == null:
		_empty_card.visible = true
		_mismatch_banner.visible = false
		_run_content_box.visible = false
		_render_empty_state()
		return

	var history_store: RunHistoryStore = _view_model.get_run_history_store()
	var selected_run: Dictionary[String, Variant] = history_store.get_selected_run()
	if selected_run.is_empty():
		_selected_run_number = 0
		_empty_card.visible = true
		_mismatch_banner.visible = false
		_run_content_box.visible = false
		_render_empty_state()
		return

	_selected_run_number = int(selected_run.get("run_number", 0))
	_empty_card.visible = false
	_run_content_box.visible = true
	_render_mismatch_banner(history_store.get_rerun_mismatch())
	_render_header(selected_run)
	_render_kpis(selected_run)
	_render_meter(selected_run)
	_render_findings(selected_run)
	_render_slowest_tests(selected_run)
	_render_phase_timings(selected_run)
	_render_all_results(selected_run)
	_update_responsive_columns()


func _render_empty_state() -> void:
	_clear_children(_empty_card)
	SummaryTablesBuilder.populate_empty_state_card(
			self,
			_empty_card,
			_ui_scale,
			func() -> void: explore_tests_requested.emit()
	)


func _render_mismatch_banner(p_mismatch: Dictionary[String, Variant]) -> void:
	_clear_children(_mismatch_banner)
	_mismatch_text_label = null
	var message: String = str(p_mismatch.get("message", "")).strip_edges()
	var mismatch_run: int = int(p_mismatch.get("run_number", 0))
	if message.is_empty() or mismatch_run > 0 and mismatch_run != _selected_run_number:
		_mismatch_banner.visible = false
		return
	_mismatch_banner.visible = true
	_mismatch_text_label = SummaryTablesBuilder.populate_mismatch_banner(
			self,
			_mismatch_banner,
			_ui_scale,
			message,
			func() -> void: explore_tests_requested.emit(),
			func() -> void:
				if _view_model != null:
					_view_model.get_run_history_store().clear_rerun_mismatch()
					_view_model.notify_run_history_changed()
	)


func _render_header(p_run: Dictionary[String, Variant]) -> void:
	for child: Node in _eyebrow_row.get_children():
		if child != _eyebrow_label:
			_eyebrow_row.remove_child(child)
			child.queue_free()
	var run_number: int = int(p_run.get("run_number", 1))
	var is_latest: bool = bool(p_run.get("is_latest", false))
	var status_key: String = str(p_run.get("status_key", "pass"))
	var status_label: String = str(p_run.get("status_label", "Passed"))
	var status_tone: String = str(p_run.get("status_tone", "success"))
	var generation: int = int(p_run.get("generation", 0))
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var heading_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.50)
	var bold_font: Font = EditorThemeHelper.bold_font(self)

	_eyebrow_row.add_theme_constant_override(
			&"h_separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_eyebrow_row.add_theme_constant_override(
			&"v_separation",
			EditorThemeHelper.scaled_int(4.0, _ui_scale)
	)
	_eyebrow_label.text = "RUN #%d   /   %s" % [
		run_number,
		"LATEST RESULT" if is_latest else "HISTORICAL",
	]
	_eyebrow_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_eyebrow_label.add_theme_color_override(&"font_color", muted_text)
	_eyebrow_label.add_theme_font_size_override(&"font_size", caption_size)
	if bold_font != null:
		_eyebrow_label.add_theme_font_override(&"font", bold_font)

	if generation > 0:
		_eyebrow_row.add_child(
				SummaryTablesBuilder.build_status_badge(
						self,
						_ui_scale,
						"Generation %d" % generation,
						muted_text
				)
		)
	if status_key != "pass" and status_key != "fail":
		_eyebrow_row.add_child(
				SummaryTablesBuilder.build_status_badge(
						self,
						_ui_scale,
						status_label,
						_tone_color(status_tone)
				)
		)

	_scope_title_label.text = str(p_run.get("scope_label", "All tests"))
	_scope_title_label.add_theme_color_override(&"font_color", primary_text)
	_scope_title_label.add_theme_font_size_override(&"font_size", heading_size)
	if bold_font != null:
		_scope_title_label.add_theme_font_override(&"font", bold_font)

	var detail_parts: PackedStringArray = PackedStringArray()
	var profile_name: String = str(p_run.get("profile_name", "")).strip_edges()
	var directory_path: String = str(p_run.get("directory_path", "")).strip_edges()
	var target_file: String = str(p_run.get("target_file", "")).strip_edges()
	var suite_id: String = str(p_run.get("suite_id", "")).strip_edges()
	if not profile_name.is_empty():
		detail_parts.append("Profile: %s" % profile_name)
	if not directory_path.is_empty():
		detail_parts.append("Directory: %s" % directory_path)
	if not target_file.is_empty():
		detail_parts.append("File: %s" % target_file)
	if not suite_id.is_empty():
		detail_parts.append("Suite ID: %s" % suite_id)
	_scope_detail_label.visible = not detail_parts.is_empty()
	_scope_detail_label.text = "  ·  ".join(detail_parts)
	_scope_detail_label.add_theme_color_override(&"font_color", muted_text)
	_scope_detail_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.86)
	)


func _render_kpis(p_run: Dictionary[String, Variant]) -> void:
	_clear_children(_kpi_flow)
	_kpi_flow.add_theme_constant_override(
			&"h_separation",
			EditorThemeHelper.scaled_int(28.0, _ui_scale)
	)
	_kpi_flow.add_theme_constant_override(
			&"v_separation",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var success_color: Color = EditorThemeHelper.success_color(self)
	var error_color: Color = EditorThemeHelper.error_color(self)
	var warning_color: Color = EditorThemeHelper.warning_color(self)

	var selected: int = int(p_run.get("selected", 0))
	var executed: int = int(p_run.get("executed", 0))
	var not_executed: int = int(p_run.get("not_executed", 0))
	var passed: int = int(p_run.get("passed", 0))
	var failed: int = int(p_run.get("failed", 0))
	var skipped: int = int(p_run.get("skipped", 0))
	var todo: int = int(p_run.get("todo", 0))
	var void_count: int = int(p_run.get("void", 0))
	var errored: int = int(p_run.get("errored", 0))
	var canceled: int = int(p_run.get("canceled", 0))

	_kpi_flow.add_child(
			SummaryTablesBuilder.build_kpi_item(
					self,
					_ui_scale,
					"KpiSelected",
					"Selected",
					str(selected),
					primary_text
			)
	)
	if executed != selected or not_executed > 0:
		_kpi_flow.add_child(
				SummaryTablesBuilder.build_kpi_item(
						self,
						_ui_scale,
						"KpiExecuted",
						"Executed",
						str(executed),
						primary_text
				)
		)
	if not_executed > 0:
		_kpi_flow.add_child(
				SummaryTablesBuilder.build_kpi_item(
						self,
						_ui_scale,
						"KpiNotExecuted",
						"Not executed",
						str(not_executed),
						warning_color
				)
		)
	_kpi_flow.add_child(
			SummaryTablesBuilder.build_kpi_item(
					self,
					_ui_scale,
					"KpiPassed",
					"Passed",
					str(passed),
					success_color
			)
	)
	_kpi_flow.add_child(
			SummaryTablesBuilder.build_kpi_item(
					self,
					_ui_scale,
					"KpiFailed",
					"Failed",
					str(failed),
					error_color if failed > 0 else muted_text
			)
	)
	_kpi_flow.add_child(
			SummaryTablesBuilder.build_kpi_item(
					self,
					_ui_scale,
					"KpiSkipped",
					"Skipped",
					str(skipped),
					warning_color if skipped > 0 else muted_text
			)
	)
	if todo > 0:
		_kpi_flow.add_child(
				SummaryTablesBuilder.build_kpi_item(
						self,
						_ui_scale,
						"KpiTodo",
						"Todo",
						str(todo),
						warning_color
				)
		)
	if void_count > 0:
		_kpi_flow.add_child(
				SummaryTablesBuilder.build_kpi_item(
						self,
						_ui_scale,
						"KpiVoid",
						"Void",
						str(void_count),
						warning_color
				)
		)
	if errored > 0:
		_kpi_flow.add_child(
				SummaryTablesBuilder.build_kpi_item(
						self,
						_ui_scale,
						"KpiErrored",
						"Errored",
						str(errored),
						error_color
				)
		)
	if canceled > 0:
		_kpi_flow.add_child(
				SummaryTablesBuilder.build_kpi_item(
						self,
						_ui_scale,
						"KpiCanceled",
						"Canceled",
						str(canceled),
						warning_color
				)
		)

	var has_elapsed: bool = bool(p_run.get("has_elapsed", false))
	var elapsed_ns: int = int(p_run.get("elapsed_ns", -1))
	_elapsed_value_text = RunHistoryFormatter.format_precise_duration_ns(
			elapsed_ns
	) if has_elapsed else RunHistoryFormatter.UNAVAILABLE_TIMING_LABEL
	_kpi_flow.add_child(
			SummaryTablesBuilder.build_kpi_item(
					self,
					_ui_scale,
					"KpiElapsed",
					"Elapsed",
					_elapsed_value_text,
					primary_text if has_elapsed else muted_text
			)
	)

	var sum_case_ns: int = int(p_run.get("sum_case_duration_ns", 0))
	_sum_case_times_text = RunHistoryFormatter.format_precise_duration_ns(
			sum_case_ns
	) if sum_case_ns > 0 else RunHistoryFormatter.NO_DURATION_PLACEHOLDER if (
			executed
			== 0
	) else RunHistoryFormatter.format_precise_duration_ns(0)
	_kpi_flow.add_child(
			SummaryTablesBuilder.build_kpi_item(
					self,
					_ui_scale,
					"KpiSumCaseTimes",
					"Sum of case times",
					_sum_case_times_text,
					primary_text if sum_case_ns > 0 else muted_text
			)
	)


func _render_meter(p_run: Dictionary[String, Variant]) -> void:
	_clear_children(_meter_slot)
	_meter_slot.add_child(
			SummaryTablesBuilder.build_proportional_outcome_bar(self, _ui_scale, p_run)
	)


func _render_findings(p_run: Dictionary[String, Variant]) -> void:
	_findings_slot.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	var project_root: String = _view_model.project_root if _view_model != null else ""
	_diagnostics_panel.rebuild_from_snapshot(p_run, project_root, _ui_scale)

	_clear_children(_empty_notice_panel)
	var status_key: String = str(p_run.get("status_key", "pass"))
	if status_key == "empty_affected" or status_key == "empty":
		_empty_notice_panel.visible = true
		SummaryTablesBuilder.populate_empty_notice_panel(
				self,
				_empty_notice_panel,
				_ui_scale,
				status_key,
				str(p_run.get("message", "")).strip_edges()
		)
	else:
		_empty_notice_panel.visible = false
	_findings_slot.visible = _diagnostics_panel.visible or _empty_notice_panel.visible


func _render_slowest_tests(p_run: Dictionary[String, Variant]) -> void:
	_clear_children(_slowest_column)
	_slowest_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	_slowest_column.add_child(_make_section_heading("Slowest tests"))

	var table_box: VBoxContainer = VBoxContainer.new()
	table_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	table_box.add_theme_constant_override(&"separation", 0)
	_slowest_column.add_child(table_box)
	table_box.add_child(
			SummaryTablesBuilder.build_table_header(
					self,
					_ui_scale,
					[["Case", 0.78, false], ["Duration", 0.22, true]]
			)
	)

	var raw_cases: Array[Dictionary] = _extract_cases(p_run)
	var slowest: Array[Dictionary] = RunHistoryFormatter.sort_slowest_cases(
			raw_cases,
			_MAX_SLOWEST_CASES
	)
	if slowest.is_empty():
		table_box.add_child(_make_muted_table_row("No executed case timings recorded."))
		return

	var max_duration_ns: int = int(slowest[0].get("duration_ns", 1))
	var selected_case_id: String = _view_model.get_run_history_store().get_selected_case_in_run(
			_selected_run_number
	) if _view_model != null else ""
	for case_variant: Variant in slowest:
		var typed_case: Dictionary[String, Variant] = Framing.to_string_dict(case_variant)
		_slowest_case_ids.append(str(typed_case.get("id", "")))
		table_box.add_child(
				SummaryTablesBuilder.build_slowest_case_row(
						self,
						_ui_scale,
						typed_case,
						max_duration_ns,
						str(typed_case.get("id", "")) == selected_case_id,
						func(p_id: String) -> void: select_case_for_drilldown(p_id, false)
				)
		)


func _render_phase_timings(p_run: Dictionary[String, Variant]) -> void:
	_clear_children(_phases_column)
	_phases_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	_phases_column.add_child(_make_section_heading("Time by phase"))

	var table_box: VBoxContainer = VBoxContainer.new()
	table_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	table_box.add_theme_constant_override(&"separation", 0)
	_phases_column.add_child(table_box)
	table_box.add_child(
			SummaryTablesBuilder.build_table_header(
					self,
					_ui_scale,
					[["Phase", 0.68, false], ["Elapsed", 0.32, true]]
			)
	)

	var phases: Array[Variant] = Framing.array_field(p_run, "phases")
	if phases.is_empty():
		_phases_unavailable_visible = true
		table_box.add_child(
				_make_muted_table_row(
						"Unavailable — CLI timing data was not received for this run."
				)
		)
	else:
		for phase_variant: Variant in phases:
			if typeof(phase_variant) != TYPE_DICTIONARY:
				continue
			var phase_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(
					phase_variant
			)
			_phase_keys.append(str(phase_dictionary.get("key", "")))
			table_box.add_child(
					SummaryTablesBuilder.build_phase_row(self, _ui_scale, phase_dictionary)
			)

	var caption: Label = Label.new()
	caption.name = "PhaseTimingsFootnote"
	var footnote: String = "Cases can run in parallel. Elapsed time includes setup and reporting."
	if bool(p_run.get("has_overlapping_phases", false)):
		footnote += " Indented sub-phases can overlap and are not additive."
	caption.text = footnote
	caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	caption.add_theme_color_override(&"font_color", EditorThemeHelper.muted_text_color(self))
	caption.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.86)
	)
	_phases_column.add_child(caption)


func _render_all_results(p_run: Dictionary[String, Variant]) -> void:
	_clear_children(_all_results_section)
	_all_results_section.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	var raw_cases: Array[Dictionary] = _extract_cases(p_run)
	var heading_row: HBoxContainer = HBoxContainer.new()
	heading_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	_all_results_section.add_child(heading_row)
	heading_row.add_child(_make_section_heading("All results"))

	var count_label: Label = Label.new()
	count_label.text = str(raw_cases.size())
	count_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	count_label.add_theme_color_override(&"font_color", EditorThemeHelper.muted_text_color(self))
	count_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.96)
	)
	heading_row.add_child(count_label)

	var table_box: VBoxContainer = VBoxContainer.new()
	table_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	table_box.add_theme_constant_override(&"separation", 0)
	_all_results_section.add_child(table_box)
	table_box.add_child(
			SummaryTablesBuilder.build_table_header(
					self,
					_ui_scale,
					[
						["Suite", 0.30, false],
						["Test", 0.40, false],
						["Outcome", 0.16, false],
						["Duration", 0.14, true],
					]
			)
	)

	if raw_cases.is_empty():
		table_box.add_child(_make_muted_table_row("No test cases recorded in this run."))
		return

	var selected_case_id: String = _view_model.get_run_history_store().get_selected_case_in_run(
			_selected_run_number
	) if _view_model != null else ""
	var run_badge: String = "RUN #%d · LATEST" % _selected_run_number if bool(
			p_run.get("is_latest", false)
	) else "RUN #%d · HISTORICAL" % _selected_run_number
	for case_variant: Variant in raw_cases:
		var typed_case: Dictionary[String, Variant] = Framing.to_string_dict(case_variant)
		var case_id: String = str(typed_case.get("id", ""))
		var is_selected: bool = not selected_case_id.is_empty() and case_id == selected_case_id
		table_box.add_child(
				SummaryTablesBuilder.build_all_results_row(
						self,
						_ui_scale,
						typed_case,
						is_selected,
						func(p_id: String) -> void: select_case_for_drilldown(p_id, true)
				)
		)
		if is_selected:
			_attach_inline_inspector_drawer(table_box, typed_case, run_badge)


func _attach_inline_inspector_drawer(
		p_parent: Control,
		p_case: Dictionary[String, Variant],
		p_run_badge: String
) -> void:
	var drawer: PanelContainer = PanelContainer.new()
	drawer.name = "HistoricalInspectorDrawer"
	drawer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			rail_surface,
			border,
			_ui_scale,
			16.0,
			14.0,
			1.0,
			1.0,
			4.0
	)
	style.border_width_left = EditorThemeHelper.scaled_int(3.0, _ui_scale)
	style.border_color = border.lerp(accent, 0.45)
	drawer.add_theme_stylebox_override(&"panel", style)
	p_parent.add_child(drawer)

	var inspector: FailureInspectorPanel = FailureInspectorPanel.new()
	inspector.open_source_requested.connect(_on_open_source_requested)
	inspector.run_case_requested.connect(_on_run_case_requested)
	drawer.add_child(inspector)
	inspector.apply_theme(_ui_scale)
	inspector.bind_historical_case(
			p_case,
			_view_model.project_root if _view_model != null else "",
			_view_model.can_execute_tests() if _view_model != null else false,
			_view_model.is_running() if _view_model != null else false,
			p_run_badge
	)
	_inline_inspector = inspector


func _make_section_heading(p_text: String) -> Label:
	var label: Label = Label.new()
	label.text = p_text
	label.add_theme_color_override(&"font_color", EditorThemeHelper.primary_text_color(self))
	label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 1.08)
	)
	var bold_font: Font = EditorThemeHelper.bold_font(self)
	if bold_font != null:
		label.add_theme_font_override(&"font", bold_font)
	return label


func _make_muted_table_row(p_text: String) -> PanelContainer:
	var panel: PanelContainer = PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					EditorThemeHelper.surface_color(self),
					EditorThemeHelper.border_color(self).darkened(0.20),
					_ui_scale,
					12.0,
					10.0,
					1.0
			)
	)
	var label: Label = Label.new()
	label.text = p_text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_color_override(&"font_color", EditorThemeHelper.muted_text_color(self))
	label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	)
	panel.add_child(label)
	return panel


func _tone_color(p_tone: String) -> Color:
	match p_tone:
		"success":
			return EditorThemeHelper.success_color(self)
		"error":
			return EditorThemeHelper.error_color(self)
		"warning":
			return EditorThemeHelper.warning_color(self)
	return EditorThemeHelper.muted_text_color(self)


func _on_open_source_requested(p_location: Dictionary[String, Variant]) -> void:
	open_source_requested.emit(p_location)


func _on_run_case_requested(p_case_id: String) -> void:
	rerun_historical_case_requested.emit(_selected_run_number, p_case_id)


static func _extract_cases(p_run: Dictionary[String, Variant]) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for item: Variant in Framing.array_field(p_run, "cases"):
		if typeof(item) == TYPE_DICTIONARY:
			result.append(Framing.to_string_dict(item))
	return result


static func _clear_children(p_node: Node) -> void:
	for child: Node in p_node.get_children():
		p_node.remove_child(child)
		child.queue_free()
