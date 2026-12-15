## Right-hand failure, result, captured-output, and run-diagnostic inspector with safe links.
@tool
extends VBoxContainer

## Emitted when the user requests running only the currently selected test case ID.
signal run_case_requested(case_id: String)
## Emitted when the user activates a validated project-local source location link.
signal open_source_requested(location: Dictionary[String, Variant])
## Emitted when the user clicks Open expanded workspace from the ready/empty state.
signal expand_requested

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Run-level non-case diagnostic banners script.
const RunDiagnosticsPanel = preload("res://addons/gdtest_editor/run_diagnostics_panel.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Pure result normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

## Maximum lines shown in collapsed captured output previews before showing `Show all`.
const OUTPUT_PREVIEW_MAX_LINES: int = 12
## Maximum characters shown in collapsed captured output previews.
const OUTPUT_PREVIEW_MAX_CHARACTERS: int = 1200

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _view_model: EditorViewModel
var _historical_mode: bool = false
var _historical_case: Dictionary[String, Variant] = {}
var _historical_project_root: String = ""
var _historical_can_execute: bool = false
var _historical_is_running: bool = false
var _historical_run_badge: String = ""

var _diagnostics_panel: RunDiagnosticsPanel
var _case_container: VBoxContainer
var _ready_container: PanelContainer

var _expanded_output_by_case: Dictionary[String, bool] = {}

var _primary_source_button: Button
var _primary_source_unavailable_label: Label
var _run_test_button: Button
var _output_label: Label
var _output_toggle_button: Button
var _failure_card_count: int = 0
var _prior_badge_visible: bool = false


func _init() -> void:
	name = "FailureInspectorPanel"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_build_containers()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _applying_theme:
		apply_theme(_ui_scale)


## Rebuilds the inspector content from the latest view model and result store state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_historical_mode = false
	_historical_case.clear()
	_view_model = p_view_model
	_rebuild_content()


## Displays one immutable case snapshot from a historical run without mutating live runner state.
func bind_historical_case(
		p_case_entry: Dictionary[String, Variant],
		p_project_root: String,
		p_can_execute: bool,
		p_is_running: bool,
		p_run_badge: String = ""
) -> void:
	_historical_mode = true
	_historical_case = Framing.to_string_dict(p_case_entry.duplicate(true))
	_historical_project_root = p_project_root
	_historical_can_execute = p_can_execute
	_historical_is_running = p_is_running
	_historical_run_badge = p_run_badge
	_view_model = null
	_rebuild_content()


## Refreshes typography, colors, and spacing for the active editor theme and scale.
func apply_theme(p_scale: float) -> void:
	if _applying_theme:
		return
	_applying_theme = true
	_ui_scale = maxf(0.5, p_scale)
	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(12.0, _ui_scale))
	_case_container.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	if _view_model != null or _historical_mode:
		_rebuild_content()
	_applying_theme = false


## Returns the `[▶ Run test]` button for the selected case, or null if no case is displayed.
func get_run_test_button() -> Button:
	return _run_test_button


## Returns the clickable primary source link button, or null if source is unavailable.
func get_primary_source_button() -> Button:
	return _primary_source_button


## Returns whether the primary source location is currently shown as unavailable.
func is_primary_source_unavailable() -> bool:
	return _primary_source_unavailable_label != null and _primary_source_unavailable_label.visible


## Returns the unavailable source location text, or empty when available.
func get_primary_source_unavailable_text() -> String:
	if _primary_source_unavailable_label == null:
		return ""
	return _primary_source_unavailable_label.text


## Returns the number of rendered failure cards for the currently selected case.
func get_failure_card_count() -> int:
	return _failure_card_count


## Returns the plain-text captured output `Label`, or null when the selected case has no output.
func get_output_label() -> Label:
	return _output_label


## Returns the `Show all` / `Collapse` captured output toggle button, or null when not truncated.
func get_output_toggle_button() -> Button:
	return _output_toggle_button


## Returns whether the selected case currently displays an explicit `Prior` badge.
func is_prior_badge_visible() -> bool:
	return _prior_badge_visible


## Returns whether the strict-policy diagnostic banner is currently visible.
func is_strict_policy_banner_visible() -> bool:
	return _diagnostics_panel.is_strict_policy_visible()


## Returns whether the incomplete or canceled run banner is currently visible.
func is_incomplete_banner_visible() -> bool:
	return _diagnostics_panel.is_incomplete_visible()


## Returns whether the discovery errors section is currently visible.
func is_discovery_errors_visible() -> bool:
	return _diagnostics_panel.is_discovery_errors_visible()


## Returns whether the hook/framework errors section is currently visible.
func is_hook_errors_visible() -> bool:
	return _diagnostics_panel.is_hook_errors_visible()


## Returns whether the worker/infrastructure errors section is currently visible.
func is_worker_errors_visible() -> bool:
	return _diagnostics_panel.is_worker_errors_visible()


func _build_containers() -> void:
	_diagnostics_panel = RunDiagnosticsPanel.new()
	_diagnostics_panel.open_source_requested.connect(_on_open_source_requested)
	add_child(_diagnostics_panel)

	_case_container = VBoxContainer.new()
	_case_container.name = "SelectedCaseInspector"
	_case_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_case_container)

	_ready_container = PanelContainer.new()
	_ready_container.name = "CompactReadyPanel"
	_ready_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_ready_container)


func _rebuild_content() -> void:
	_clear_children(_case_container)
	_clear_children(_ready_container)
	_primary_source_button = null
	_primary_source_unavailable_label = null
	_run_test_button = null
	_output_label = null
	_output_toggle_button = null
	_failure_card_count = 0
	_prior_badge_visible = false

	if _historical_mode:
		_diagnostics_panel.visible = false
		_ready_container.visible = false
		visible = not _historical_case.is_empty()
		_case_container.visible = visible
		if visible:
			_render_case_detail(_historical_case)
		return
	if _view_model == null:
		visible = false
		return
	var show_inspector: bool = (
			_view_model.is_runtime_healthy()
			and not _view_model.should_show_cli_diagnosis()
	)
	visible = show_inspector
	if not show_inspector:
		return

	_diagnostics_panel.rebuild(_view_model, _ui_scale)

	var store: TestResultStore = _view_model.get_result_store()
	var selected_id: String = _view_model.selected_case_id
	var selected_case: Dictionary[String, Variant] = {}
	if not selected_id.is_empty():
		selected_case = store.get_case(selected_id)
	if not selected_case.is_empty():
		_case_container.visible = true
		_ready_container.visible = false
		_render_case_detail(selected_case)
	elif not _diagnostics_panel.visible:
		_case_container.visible = false
		_ready_container.visible = true
		_render_ready_card()
	else:
		_case_container.visible = false
		_ready_container.visible = false


func _render_case_detail(p_case: Dictionary[String, Variant]) -> void:
	var case_id: String = str(p_case.get("id", ""))
	var case_name: String = str(p_case.get("name", case_id))
	var case_status: String = str(p_case.get("status", "unrun"))
	var is_prior: bool = bool(p_case.get("is_prior", false))
	var is_only: bool = bool(p_case.get("is_only", false))
	var duration_ns: int = int(p_case.get("duration_ns", 0))
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var status_color: Color = EditorThemeHelper.status_color(self, case_status)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.92)
	var heading_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.32)

	var header_row: HBoxContainer = HBoxContainer.new()
	header_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_case_container.add_child(header_row)

	var icon_rect: TextureRect = TextureRect.new()
	var icon_texture: Texture2D = EditorThemeHelper.editor_icon(
			self,
			EditorThemeHelper.status_icon_name(case_status)
	)
	icon_rect.texture = icon_texture
	icon_rect.visible = icon_texture != null
	icon_rect.modulate = status_color
	icon_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon_rect.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var icon_dimension: float = float(
			maxi(compact_size, EditorThemeHelper.scaled_int(15.0, _ui_scale))
	)
	icon_rect.custom_minimum_size = Vector2(icon_dimension, icon_dimension)
	header_row.add_child(icon_rect)

	var status_label: Label = Label.new()
	status_label.name = "CaseStatusLabel"
	status_label.text = EditorThemeHelper.status_display_name(case_status)
	status_label.add_theme_color_override(&"font_color", status_color)
	status_label.add_theme_font_size_override(&"font_size", compact_size)
	header_row.add_child(status_label)

	if not _historical_run_badge.is_empty():
		var historical_badge: PanelContainer = _make_pill_badge(
				_historical_run_badge,
				EditorThemeHelper.accent_color(self)
		)
		historical_badge.name = "HistoricalRunBadge"
		header_row.add_child(historical_badge)
	if is_prior:
		_prior_badge_visible = true
		var prior_badge: PanelContainer = _make_pill_badge(
				"Prior",
				EditorThemeHelper.warning_color(self)
		)
		prior_badge.name = "PriorResultBadge"
		prior_badge.tooltip_text = "Outcome preserved from an earlier run outside the latest scope."
		header_row.add_child(prior_badge)

	if is_only:
		var focus_badge: PanelContainer = _make_pill_badge(
				"Focused",
				EditorThemeHelper.accent_color(self)
		)
		focus_badge.name = "FocusedCaseBadge"
		header_row.add_child(focus_badge)

	if case_status != "pending" and case_status != "unrun":
		var duration_label: Label = Label.new()
		duration_label.name = "CaseDurationLabel"
		duration_label.text = Framing.format_duration_ns(duration_ns)
		duration_label.add_theme_color_override(&"font_color", muted_text)
		duration_label.add_theme_font_size_override(&"font_size", compact_size)
		var monospace_font: Font = EditorThemeHelper.code_font(self)
		if monospace_font != null:
			duration_label.add_theme_font_override(&"font", monospace_font)
		header_row.add_child(duration_label)

	var title_label: Label = _make_wrapped_label(case_name, primary_text, heading_size)
	title_label.name = "CaseTitleLabel"
	var bold_font: Font = EditorThemeHelper.bold_font(self)
	if bold_font != null:
		title_label.add_theme_font_override(&"font", bold_font)
	_case_container.add_child(title_label)

	var suites: Array[Variant] = Framing.array_field(p_case, "suites")
	if not suites.is_empty():
		var breadcrumb_parts: PackedStringArray = PackedStringArray(
				[str(p_case.get("file", "")).get_file()]
		)
		for suite_variant: Variant in suites:
			if typeof(suite_variant) == TYPE_DICTIONARY:
				breadcrumb_parts.append(str(Framing.to_string_dict(suite_variant).get("name", "")))
		_case_container.add_child(
				_make_wrapped_label(
						"  ›  ".join(breadcrumb_parts),
						muted_text,
						EditorThemeHelper.relative_font_size(self, _ui_scale, 0.85)
				)
		)

	var failures: Array[Variant] = Framing.array_field(p_case, "failures")
	var primary_location: Dictionary[String, Variant] = _resolve_primary_location(p_case, failures)
	if not str(primary_location.get("file", "")).is_empty():
		_case_container.add_child(
				_build_source_location_control(
						str(primary_location["file"]),
						int(primary_location.get("line", 0)),
						int(primary_location.get("column", 0)),
						true
				)
		)

	if not failures.is_empty():
		_render_failures(failures)
	else:
		_render_non_failure_body(p_case)

	var warnings: Array[Variant] = Framing.array_field(p_case, "warnings")
	if not warnings.is_empty():
		_render_case_warnings(warnings)

	var output_entries: Array[Variant] = Framing.array_field(p_case, "output")
	if not output_entries.is_empty():
		_render_captured_output(case_id, output_entries)

	_render_case_action_footer(case_id)


func _render_case_action_footer(p_case_id: String) -> void:
	var action_row: HBoxContainer = HBoxContainer.new()
	action_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_case_container.add_child(action_row)

	var valid_id: bool = SourceLocationResolver.is_valid_stable_case_id(p_case_id)
	var can_execute: bool = (
			_historical_can_execute if _historical_mode
			else _view_model.can_execute_tests()
	)
	var running_now: bool = _historical_is_running if _historical_mode else _view_model.is_running()
	var can_run_case: bool = valid_id and can_execute and not running_now
	_run_test_button = Button.new()
	_run_test_button.name = "RunTestButton"
	_run_test_button.text = "Run test"
	_run_test_button.icon = EditorThemeHelper.editor_icon(self, &"Play")
	_run_test_button.add_theme_color_override(
			&"icon_normal_color",
			EditorThemeHelper.accent_color(self)
	)
	_run_test_button.disabled = not can_run_case
	_run_test_button.focus_mode = Control.FOCUS_ALL
	_run_test_button.custom_minimum_size = Vector2(
			0.0,
			float(EditorThemeHelper.scaled_int(30.0, _ui_scale))
	)
	_run_test_button.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.main_font_size(self, _ui_scale)
	)
	_style_outline_button(_run_test_button, false)
	if not valid_id:
		_run_test_button.tooltip_text = "Selected test does not have a valid stable test ID."
	elif running_now:
		_run_test_button.tooltip_text = "Stop the active test run before running a single test."
	elif not can_execute:
		_run_test_button.tooltip_text = (
				"gdtest CLI is unavailable." if _historical_mode
				else _view_model.execution_disabled_reason()
		)
	else:
		_run_test_button.tooltip_text = "Run only %s." % p_case_id
	_run_test_button.pressed.connect(
			func() -> void:
				if SourceLocationResolver.is_valid_stable_case_id(p_case_id):
					run_case_requested.emit(p_case_id)
	)
	action_row.add_child(_run_test_button)


func _render_failures(p_failures: Array[Variant]) -> void:
	var multi_failure: bool = p_failures.size() > 1
	_failure_card_count = p_failures.size()
	for index: int in range(p_failures.size()):
		if typeof(p_failures[index]) != TYPE_DICTIONARY:
			continue
		var failure: Dictionary[String, Variant] = Framing.to_string_dict(p_failures[index])
		_render_single_failure(failure, index, p_failures.size(), multi_failure)


func _render_single_failure(
		p_failure: Dictionary[String, Variant],
		p_index: int,
		p_total: int,
		p_multi_failure: bool
) -> void:
	var container: VBoxContainer = _case_container
	if p_multi_failure:
		var card: PanelContainer = PanelContainer.new()
		card.name = "FailureCard_%d" % (p_index + 1)
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var card_background: Color = EditorThemeHelper.rail_surface_color(self)
		var card_border: Color = EditorThemeHelper.border_color(self)
		var card_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
				card_background,
				card_border,
				_ui_scale,
				12.0,
				10.0,
				0.0,
				1.0,
				5.0
		)
		card_style.border_width_left = EditorThemeHelper.scaled_int(3.0, _ui_scale)
		card_style.border_color = EditorThemeHelper.error_color(self).lerp(card_border, 0.35)
		card.add_theme_stylebox_override(&"panel", card_style)
		_case_container.add_child(card)
		container = VBoxContainer.new()
		container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		container.add_theme_constant_override(
				&"separation",
				EditorThemeHelper.scaled_int(6.0, _ui_scale)
		)
		card.add_child(container)

		var assertion_name: String = str(p_failure.get("assertion", ""))
		var header_text: String = "Failure %d of %d" % [p_index + 1, p_total]
		if not assertion_name.is_empty():
			header_text += "  ·  %s" % assertion_name
		container.add_child(
				_make_wrapped_label(
						header_text,
						EditorThemeHelper.error_color(self),
						EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
				)
		)

		var failure_location: Dictionary[String, Variant] = Framing.to_string_dict(
				p_failure.get("location")
		)
		var failure_file: String = str(failure_location.get("file", ""))
		if not failure_file.is_empty():
			container.add_child(
					_build_source_location_control(
							failure_file,
							int(failure_location.get("line", 0)),
							int(failure_location.get("column", 0)),
							false
					)
			)

	var has_expected: bool = bool(p_failure.get("has_expected", false))
	var has_actual: bool = bool(p_failure.get("has_actual", false))
	var message: String = str(p_failure.get("message", "")).strip_edges()
	if not message.is_empty() and (p_multi_failure or not has_expected and not has_actual):
		container.add_child(
				_make_wrapped_label(
						message,
						EditorThemeHelper.primary_text_color(self),
						EditorThemeHelper.relative_font_size(self, _ui_scale, 0.94)
				)
		)
	elif not message.is_empty() and message != "expected values to be equal":
		container.add_child(
				_make_wrapped_label(
						message,
						EditorThemeHelper.muted_text_color(self),
						EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
				)
		)

	if has_expected or has_actual:
		var pair_row: HBoxContainer = HBoxContainer.new()
		pair_row.name = "ExpectedActualPair"
		pair_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pair_row.add_theme_constant_override(
				&"separation",
				EditorThemeHelper.scaled_int(8.0, _ui_scale)
		)
		container.add_child(pair_row)
		if has_expected:
			pair_row.add_child(
					_make_value_card(
							"ExpectedCard",
							"Expected",
							str(p_failure.get("expected_display", "")),
							EditorThemeHelper.success_color(self)
					)
			)
		if has_actual:
			pair_row.add_child(
					_make_value_card(
							"ActualCard",
							"Actual",
							str(p_failure.get("actual_display", "")),
							EditorThemeHelper.error_color(self)
					)
			)


func _render_non_failure_body(p_case: Dictionary[String, Variant]) -> void:
	var case_status: String = str(p_case.get("status", "unrun"))
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var body_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.95)
	var message: String = str(p_case.get("message", "")).strip_edges()
	var assertions: int = int(p_case.get("assertions", 0))
	var summary_text: String = message
	if summary_text.is_empty():
		match case_status:
			"pending":
				summary_text = "No result yet."
			"pass":
				summary_text = "%d assertion%s passed." % [
					assertions,
					"" if assertions == 1 else "s",
				] if assertions > 0 else "Passed."
			"skip":
				summary_text = "Test was skipped."
			"todo":
				summary_text = "Test is marked todo."
			"void":
				summary_text = "Test finished with no assertions or explicit outcome."
			"canceled":
				summary_text = "Test execution was canceled before completion."
			"stale":
				summary_text = "Result came from a superseded generation; re-run to verify."
			"error":
				summary_text = "Test ended with an execution error."
			_:
				summary_text = "Not executed in this session yet."
	_case_container.add_child(_make_wrapped_label(summary_text, muted_text, body_size))
	var messages_variant: Variant = p_case.get("messages", PackedStringArray())
	if messages_variant is PackedStringArray:
		var case_messages: PackedStringArray = messages_variant as PackedStringArray
		for extra_message: String in case_messages:
			if not extra_message.strip_edges().is_empty() and extra_message != summary_text:
				_case_container.add_child(
						_make_wrapped_label(
								extra_message,
								EditorThemeHelper.primary_text_color(self),
								EditorThemeHelper.relative_font_size(self, _ui_scale, 0.92)
						)
				)


func _render_case_warnings(p_warnings: Array[Variant]) -> void:
	var accent: Color = EditorThemeHelper.warning_color(self)
	var panel: PanelContainer = PanelContainer.new()
	panel.name = "CaseWarningsSection"
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var base: Color = EditorThemeHelper.surface_color(self)
	var style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			base.lerp(accent, 0.12),
			base.lerp(accent, 0.50),
			_ui_scale,
			12.0,
			8.0,
			0.0,
			1.0,
			4.0
	)
	style.border_width_left = EditorThemeHelper.scaled_int(3.0, _ui_scale)
	panel.add_theme_stylebox_override(&"panel", style)
	_case_container.add_child(panel)

	var box: VBoxContainer = VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(4.0, _ui_scale))
	panel.add_child(box)
	box.add_child(
			_make_wrapped_label(
					"Warnings",
					accent,
					EditorThemeHelper.relative_font_size(self, _ui_scale, 0.92)
			)
	)
	for warning_variant: Variant in p_warnings:
		if typeof(warning_variant) != TYPE_DICTIONARY:
			continue
		var warning: Dictionary[String, Variant] = Framing.to_string_dict(warning_variant)
		box.add_child(
				_make_wrapped_label(
						str(warning.get("message", "Case warning")),
						EditorThemeHelper.primary_text_color(self),
						EditorThemeHelper.relative_font_size(self, _ui_scale, 0.88)
				)
		)


func _render_captured_output(p_case_id: String, p_output_entries: Array[Variant]) -> void:
	var lines: PackedStringArray = PackedStringArray()
	for entry_variant: Variant in p_output_entries:
		if typeof(entry_variant) != TYPE_DICTIONARY:
			continue
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		lines.append(str(entry.get("text", "")))
	var full_text: String = "\n".join(lines)
	if full_text.is_empty():
		return
	var total_lines: int = full_text.split("\n").size()
	var is_truncated_candidate: bool = (
			total_lines > OUTPUT_PREVIEW_MAX_LINES
			or full_text.length() > OUTPUT_PREVIEW_MAX_CHARACTERS
	)
	var expanded: bool = bool(_expanded_output_by_case.get(p_case_id, false))
	var displayed_text: String = full_text if (
			expanded
			or not is_truncated_candidate
	) else TestResultNormalizer.truncate_plain_text(
			full_text,
			OUTPUT_PREVIEW_MAX_LINES,
			OUTPUT_PREVIEW_MAX_CHARACTERS
	)

	var section: VBoxContainer = VBoxContainer.new()
	section.name = "CapturedOutputSection"
	section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	section.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(6.0, _ui_scale))
	_case_container.add_child(section)

	var header: HBoxContainer = HBoxContainer.new()
	header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	section.add_child(header)

	var header_label: Label = Label.new()
	header_label.text = "Captured output (%d line%s)" % [
		total_lines,
		"" if total_lines == 1 else "s",
	]
	header_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_label.add_theme_color_override(&"font_color", EditorThemeHelper.muted_text_color(self))
	header_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.88)
	)
	header.add_child(header_label)

	if is_truncated_candidate:
		_output_toggle_button = Button.new()
		_output_toggle_button.name = "OutputToggleButton"
		_output_toggle_button.text = "Collapse" if expanded else "Show all (%d lines)" % total_lines
		_output_toggle_button.focus_mode = Control.FOCUS_ALL
		_output_toggle_button.add_theme_font_size_override(
				&"font_size",
				EditorThemeHelper.relative_font_size(self, _ui_scale, 0.86)
		)
		_style_outline_button(_output_toggle_button, false)
		_output_toggle_button.pressed.connect(
				func() -> void:
					_expanded_output_by_case[p_case_id] = not expanded
					_rebuild_content()
		)
		header.add_child(_output_toggle_button)

	var card: PanelContainer = PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					EditorThemeHelper.rail_surface_color(self),
					EditorThemeHelper.border_color(self),
					_ui_scale,
					12.0,
					10.0,
					0.0,
					1.0,
					4.0
			)
	)
	section.add_child(card)

	_output_label = _make_wrapped_label(
			displayed_text,
			EditorThemeHelper.primary_text_color(self),
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.88),
			true
	)
	_output_label.name = "CapturedOutputText"
	card.add_child(_output_label)


func _render_ready_card() -> void:
	_ready_container.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					EditorThemeHelper.rail_surface_color(self),
					EditorThemeHelper.border_color(self),
					_ui_scale,
					16.0,
					14.0,
					0.0,
					1.0,
					5.0
			)
	)
	var box: VBoxContainer = VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(8.0, _ui_scale))
	_ready_container.add_child(box)

	box.add_child(
			_make_wrapped_label(
					"Tests dock ready",
					EditorThemeHelper.primary_text_color(self),
					EditorThemeHelper.relative_font_size(self, _ui_scale, 1.15)
			)
	)
	box.add_child(
			_make_wrapped_label(
					(
							"The compact runner stays docked beside Output so your Script Editor "
							+ "remains visible above. Press Run all to execute tests asynchronously."
					),
					EditorThemeHelper.muted_text_color(self),
					EditorThemeHelper.main_font_size(self, _ui_scale)
			)
	)
	var cli_metadata: String = (
			(
					"gdtest CLI %s ready"
					% _view_model.cli_version
			) if not _view_model.cli_version.is_empty()
			else "gdtest %s" % _view_model.runtime_product_version
	)
	box.add_child(
			_make_wrapped_label(
					cli_metadata,
					EditorThemeHelper.muted_text_color(self),
					EditorThemeHelper.relative_font_size(self, _ui_scale, 0.86)
			)
	)
	var open_workspace: Button = Button.new()
	open_workspace.name = "OpenWorkspaceButton"
	open_workspace.text = "Open expanded workspace"
	open_workspace.icon = EditorThemeHelper.editor_icon(self, &"ExpandBottomDock")
	open_workspace.focus_mode = Control.FOCUS_ALL
	_style_outline_button(open_workspace, false)
	open_workspace.pressed.connect(func() -> void: expand_requested.emit())
	box.add_child(open_workspace)


func _build_source_location_control(
		p_file: String,
		p_line: int,
		p_column: int,
		p_is_primary: bool
) -> Control:
	var active_root: String = (
			_historical_project_root if _historical_mode
			else _view_model.project_root
	)
	var resolved: Dictionary[String, Variant] = SourceLocationResolver.resolve(
			active_root,
			p_file,
			p_line,
			p_column
	)
	var monospace_font: Font = EditorThemeHelper.code_font(self)
	var link_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	if bool(resolved.get("available", false)):
		var link_button: Button = Button.new()
		link_button.name = "PrimarySourceLink" if p_is_primary else "SourceLink"
		link_button.text = "↗ %s" % str(resolved["display_path"])
		link_button.flat = false
		link_button.focus_mode = Control.FOCUS_ALL
		link_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		link_button.tooltip_text = "Open %s in Script Editor." % str(resolved["display_path"])
		var accent: Color = EditorThemeHelper.accent_color(self)
		link_button.add_theme_color_override(&"font_color", accent)
		link_button.add_theme_color_override(&"font_hover_color", accent.lightened(0.16))
		link_button.add_theme_color_override(&"font_pressed_color", accent)
		link_button.add_theme_font_size_override(&"font_size", link_size)
		if monospace_font != null:
			link_button.add_theme_font_override(&"font", monospace_font)
		link_button.add_theme_stylebox_override(
				&"normal",
				EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 2.0)
		)
		link_button.add_theme_stylebox_override(
				&"hover",
				EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 2.0)
		)
		link_button.add_theme_stylebox_override(
				&"pressed",
				EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 2.0)
		)
		var location_payload: Dictionary[String, Variant] = {
			"file": p_file,
			"line": p_line,
			"column": p_column,
		}
		link_button.pressed.connect(func() -> void: open_source_requested.emit(location_payload))
		if p_is_primary:
			_primary_source_button = link_button
		return link_button

	var unavailable_row: HBoxContainer = HBoxContainer.new()
	unavailable_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	var warning_icon: TextureRect = TextureRect.new()
	var warning_texture: Texture2D = EditorThemeHelper.editor_icon(self, &"StatusWarning")
	warning_icon.texture = warning_texture
	warning_icon.visible = warning_texture != null
	warning_icon.modulate = EditorThemeHelper.warning_color(self)
	warning_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	warning_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	var icon_dimension: float = float(
			maxi(link_size, EditorThemeHelper.scaled_int(14.0, _ui_scale))
	)
	warning_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	warning_icon.custom_minimum_size = Vector2(icon_dimension, icon_dimension)
	unavailable_row.add_child(warning_icon)

	var unavailable_label: Label = _make_wrapped_label(
			"Unavailable: %s (%s)" % [
				str(resolved.get("display_path", p_file)),
				str(resolved.get("reason", "Source location unavailable")),
			],
			EditorThemeHelper.muted_text_color(self),
			link_size,
			true
	)
	unavailable_label.name = (
			"PrimarySourceUnavailableLabel" if p_is_primary
			else "SourceUnavailableLabel"
	)
	unavailable_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	unavailable_row.add_child(unavailable_label)
	if p_is_primary:
		_primary_source_unavailable_label = unavailable_label
	return unavailable_row


func _make_value_card(
		p_node_name: String,
		p_title: String,
		p_value: String,
		p_accent: Color
) -> PanelContainer:
	var card: PanelContainer = PanelContainer.new()
	card.name = p_node_name
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var rail_color: Color = EditorThemeHelper.rail_surface_color(self)
	var value_background: Color = rail_color.darkened(
			0.05
	) if EditorThemeHelper.is_light_theme(self) else rail_color.darkened(0.22)
	card.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					value_background,
					EditorThemeHelper.border_color(self),
					_ui_scale,
					14.0,
					10.0,
					0.0,
					0.0,
					4.0
			)
	)
	var box: VBoxContainer = VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(5.0, _ui_scale))
	card.add_child(box)

	var title_label: Label = Label.new()
	title_label.text = p_title
	title_label.add_theme_color_override(&"font_color", p_accent)
	title_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	)
	box.add_child(title_label)

	var value_label: Label = _make_wrapped_label(
			p_value,
			p_accent,
			EditorThemeHelper.relative_font_size(self, _ui_scale, 1.38),
			true
	)
	value_label.name = "%sValue" % p_node_name
	box.add_child(value_label)
	return card


func _make_pill_badge(p_text: String, p_accent: Color) -> PanelContainer:
	return EditorThemeHelper.make_pill_badge(self, p_text, p_accent, _ui_scale)


func _make_wrapped_label(
		p_text: String,
		p_color: Color,
		p_font_size: int,
		p_monospace: bool = false
) -> Label:
	var label: Label = Label.new()
	label.text = p_text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.add_theme_color_override(&"font_color", p_color)
	label.add_theme_font_size_override(&"font_size", p_font_size)
	if p_monospace:
		var monospace_font: Font = EditorThemeHelper.code_font(self)
		if monospace_font != null:
			label.add_theme_font_override(&"font", monospace_font)
	return label


func _style_outline_button(p_button: Button, p_active: bool) -> void:
	EditorThemeHelper.apply_outline_button_styles(self, p_button, _ui_scale, p_active)


func _on_open_source_requested(p_location: Dictionary[String, Variant]) -> void:
	open_source_requested.emit(p_location)


static func _resolve_primary_location(
		p_case: Dictionary[String, Variant],
		p_failures: Array[Variant]
) -> Dictionary[String, Variant]:
	if not p_failures.is_empty() and typeof(p_failures[0]) == TYPE_DICTIONARY:
		var first_failure: Dictionary[String, Variant] = Framing.to_string_dict(p_failures[0])
		var failure_location: Dictionary[String, Variant] = Framing.to_string_dict(
				first_failure.get("location")
		)
		if not str(failure_location.get("file", "")).is_empty():
			return failure_location
	var case_file: String = str(p_case.get("file", ""))
	if case_file.is_empty() or case_file == "unknown":
		return {}
	return {
		"file": case_file,
		"line": int(p_case.get("line", 0)),
		"column": int(p_case.get("column", 0)),
	}


static func _clear_children(p_container: Node) -> void:
	for child: Node in p_container.get_children():
		p_container.remove_child(child)
		child.queue_free()
