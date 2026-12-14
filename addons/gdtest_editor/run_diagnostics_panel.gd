## Run-level non-case diagnostic banners (strict policy, incomplete, discovery, hook, worker).
@tool
extends VBoxContainer

## Emitted when the user activates a validated project-local source location link.
signal open_source_requested(location: Dictionary[String, Variant])

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental JSONL parser and bridge state enum script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Pure result normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")

const _STDERR_PREVIEW_LINES: int = 12
const _STDERR_PREVIEW_CHARACTERS: int = 1200

var _ui_scale: float = 1.0
var _view_model: EditorViewModel
var _stderr_expanded: bool = false

var _strict_visible: bool = false
var _incomplete_visible: bool = false
var _discovery_visible: bool = false
var _hook_visible: bool = false
var _worker_visible: bool = false


func _init() -> void:
	name = "RunDiagnosticsSection"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL


## Rebuilds all active run-level non-case diagnostic banners from `p_view_model`.
func rebuild(p_view_model: EditorViewModel, p_scale: float) -> void:
	_view_model = p_view_model
	_ui_scale = maxf(0.5, p_scale)
	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, _ui_scale))
	_clear_children()
	_strict_visible = false
	_incomplete_visible = false
	_discovery_visible = false
	_hook_visible = false
	_worker_visible = false

	if _view_model == null:
		visible = false
		return

	var store: RefCounted = _view_model.get_result_store()
	var diagnostics: Dictionary[String, Variant] = store.get_non_case_diagnostics()
	var policy_failures: Array[Variant] = Framing.array_field(diagnostics, "policy_failures")
	if (
			not policy_failures.is_empty()
			or _view_model.run_state == JsonlStreamParser.BridgeState.STRICT_FAILED
	):
		_strict_visible = true
		_render_strict_policy_banner(policy_failures)

	var not_executed: Array[Variant] = Framing.array_field(diagnostics, "not_executed")
	var state: int = _view_model.run_state
	if (
			not not_executed.is_empty()
			or state == JsonlStreamParser.BridgeState.CANCELED
			or state == JsonlStreamParser.BridgeState.INCOMPLETE
			or state == JsonlStreamParser.BridgeState.STALE
	):
		_incomplete_visible = true
		_render_incomplete_banner(
				state,
				int(diagnostics.get("executed", 0)),
				int(diagnostics.get("selected", 0)),
				not_executed
		)

	var discovery_errors: Array[Variant] = Framing.array_field(diagnostics, "discovery_errors")
	if not discovery_errors.is_empty():
		_discovery_visible = true
		_render_diagnostic_list(
				"DiscoveryErrorSection",
				"Discovery error",
				discovery_errors,
				EditorThemeHelper.error_color(self),
				&"StatusError"
		)

	var hook_errors: Array[Variant] = Framing.array_field(diagnostics, "hook_errors")
	if not hook_errors.is_empty():
		_hook_visible = true
		_render_diagnostic_list(
				"HookErrorSection",
				"Hook / lifecycle error",
				hook_errors,
				EditorThemeHelper.error_color(self),
				&"StatusError"
		)

	var worker_errors: Array[Variant] = Framing.array_field(diagnostics, "worker_errors")
	var stderr_tail: String = _view_model.last_stderr_tail.strip_edges()
	if (
			not worker_errors.is_empty()
			or state == JsonlStreamParser.BridgeState.ERROR and not stderr_tail.is_empty()
	):
		_worker_visible = true
		_render_diagnostic_list(
				"WorkerErrorSection",
				"Worker / runner error",
				worker_errors,
				EditorThemeHelper.error_color(self),
				&"StatusError",
				stderr_tail
		)
	visible = get_child_count() > 0


## Returns whether the strict policy banner is currently visible.
func is_strict_policy_visible() -> bool:
	return _strict_visible


## Returns whether the incomplete or canceled run banner is currently visible.
func is_incomplete_visible() -> bool:
	return _incomplete_visible


## Returns whether the discovery errors section is currently visible.
func is_discovery_errors_visible() -> bool:
	return _discovery_visible


## Returns whether the hook/lifecycle errors section is currently visible.
func is_hook_errors_visible() -> bool:
	return _hook_visible


## Returns whether the worker/runner errors section is currently visible.
func is_worker_errors_visible() -> bool:
	return _worker_visible


func _render_strict_policy_banner(p_policy_failures: Array[Variant]) -> void:
	var accent: Color = EditorThemeHelper.warning_color(
			self
	).lerp(EditorThemeHelper.error_color(self), 0.45)
	var box: VBoxContainer = _add_banner_card(
			"StrictPolicyBanner",
			"Strict policy failed",
			accent,
			&"StatusWarning"
	)
	var pills_row: HFlowContainer = HFlowContainer.new()
	pills_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pills_row.add_theme_constant_override(
			&"h_separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	pills_row.add_theme_constant_override(
			&"v_separation",
			EditorThemeHelper.scaled_int(4.0, _ui_scale)
	)
	box.add_child(pills_row)
	for violation_variant: Variant in p_policy_failures:
		if typeof(violation_variant) != TYPE_DICTIONARY:
			continue
		var violation: Dictionary[String, Variant] = Framing.to_string_dict(violation_variant)
		pills_row.add_child(
				_make_pill_badge(
						"%d %s" % [
							int(violation.get("count", 0)),
							str(violation.get("status", "policy")),
						],
						accent
				)
		)
	var summary_text: String = (
			_view_model.last_status_message if not _view_model.last_status_message.is_empty()
			else "Run failed due to an enabled strict outcome policy."
	)
	if _view_model.failed_count == 0:
		summary_text += " (0 failed test cases)"
	box.add_child(
			_make_wrapped_label(
					summary_text,
					EditorThemeHelper.primary_text_color(self),
					EditorThemeHelper.relative_font_size(self, _ui_scale, 0.94)
			)
	)


func _render_incomplete_banner(
		p_state: int,
		p_executed: int,
		p_selected: int,
		p_not_executed: Array[Variant]
) -> void:
	var accent: Color = EditorThemeHelper.warning_color(self)
	var title: String = "Incomplete run"
	if p_state == JsonlStreamParser.BridgeState.CANCELED:
		title = "Run canceled"
	elif p_state == JsonlStreamParser.BridgeState.STALE:
		title = "Stale generation"
	var box: VBoxContainer = _add_banner_card(
			"IncompleteRunBanner",
			title,
			accent,
			&"StatusWarning"
	)
	var detail: String = ""
	if p_state == JsonlStreamParser.BridgeState.STALE:
		detail = "Project sources changed during execution. Re-run tests to verify current files."
	elif p_selected > 0:
		detail = (
				"Executed %d of %d selected case(s). Unfinished cases kept their prior evidence."
				% [p_executed, p_selected]
		)
	elif not _view_model.last_status_message.is_empty():
		detail = _view_model.last_status_message
	else:
		detail = "Run ended before every selected test finished. Prior failure evidence was kept."
	box.add_child(
			_make_wrapped_label(
					detail,
					EditorThemeHelper.primary_text_color(self),
					EditorThemeHelper.relative_font_size(self, _ui_scale, 0.94)
			)
	)
	if not p_not_executed.is_empty():
		var preview_limit: int = mini(6, p_not_executed.size())
		var lines: PackedStringArray = PackedStringArray()
		for index: int in range(preview_limit):
			lines.append("Not run: %s" % str(p_not_executed[index]))
		if p_not_executed.size() > preview_limit:
			lines.append("... and %d more" % (p_not_executed.size() - preview_limit))
		box.add_child(
				_make_wrapped_label(
						"\n".join(lines),
						EditorThemeHelper.muted_text_color(self),
						EditorThemeHelper.relative_font_size(self, _ui_scale, 0.86),
						true
				)
		)


func _render_diagnostic_list(
		p_node_name: String,
		p_title: String,
		p_entries: Array[Variant],
		p_accent: Color,
		p_icon_name: StringName,
		p_stderr_tail: String = ""
) -> void:
	var box: VBoxContainer = _add_banner_card(p_node_name, p_title, p_accent, p_icon_name)
	for entry_variant: Variant in p_entries:
		if typeof(entry_variant) != TYPE_DICTIONARY:
			continue
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		var code: String = str(entry.get("code", ""))
		var message: String = str(entry.get("message", ""))
		var line_text: String = "[%s] %s" % [code, message] if not code.is_empty() else message
		box.add_child(
				_make_wrapped_label(
						line_text,
						EditorThemeHelper.primary_text_color(self),
						EditorThemeHelper.relative_font_size(self, _ui_scale, 0.93)
				)
		)
		var location: Dictionary[String, Variant] = Framing.to_string_dict(entry.get("location"))
		var location_file: String = str(location.get("file", ""))
		if not location_file.is_empty():
			box.add_child(
					_build_location_control(
							location_file,
							int(location.get("line", 0)),
							int(location.get("column", 0))
					)
			)
	if not p_stderr_tail.is_empty():
		var stderr_lines: PackedStringArray = p_stderr_tail.split("\n")
		var needs_collapse: bool = (
				stderr_lines.size() > _STDERR_PREVIEW_LINES
				or p_stderr_tail.length() > _STDERR_PREVIEW_CHARACTERS
		)
		var visible_stderr: String = p_stderr_tail if (
				_stderr_expanded
				or not needs_collapse
		) else TestResultNormalizer.truncate_plain_text(
				p_stderr_tail,
				_STDERR_PREVIEW_LINES,
				_STDERR_PREVIEW_CHARACTERS
		)
		box.add_child(
				_make_wrapped_label(
						visible_stderr,
						EditorThemeHelper.muted_text_color(self),
						EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84),
						true
				)
		)
		if needs_collapse:
			var toggle: Button = Button.new()
			toggle.text = (
					"Collapse stderr" if _stderr_expanded
					else "Show all stderr (%d lines)" % stderr_lines.size()
			)
			toggle.focus_mode = Control.FOCUS_ALL
			var normal: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
					self,
					_ui_scale,
					false,
					false
			)
			var hover: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
					self,
					_ui_scale,
					false,
					true
			)
			toggle.add_theme_stylebox_override(&"normal", normal)
			toggle.add_theme_stylebox_override(&"hover", hover)
			toggle.pressed.connect(
					func() -> void:
						_stderr_expanded = not _stderr_expanded
						rebuild(_view_model, _ui_scale)
			)
			box.add_child(toggle)


func _build_location_control(p_file: String, p_line: int, p_column: int) -> Control:
	var resolved: Dictionary[String, Variant] = SourceLocationResolver.resolve(
			_view_model.project_root,
			p_file,
			p_line,
			p_column
	)
	var monospace_font: Font = EditorThemeHelper.code_font(self)
	var link_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.88)
	if bool(resolved.get("available", false)):
		var link: Button = Button.new()
		link.text = "↗ %s" % str(resolved["display_path"])
		link.focus_mode = Control.FOCUS_ALL
		link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		var accent: Color = EditorThemeHelper.accent_color(self)
		link.add_theme_color_override(&"font_color", accent)
		link.add_theme_color_override(&"font_hover_color", accent.lightened(0.16))
		link.add_theme_font_size_override(&"font_size", link_size)
		if monospace_font != null:
			link.add_theme_font_override(&"font", monospace_font)
		link.add_theme_stylebox_override(
				&"normal",
				EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 2.0)
		)
		link.add_theme_stylebox_override(
				&"hover",
				EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 2.0)
		)
		var payload: Dictionary[String, Variant] = {
			"file": p_file,
			"line": p_line,
			"column": p_column,
		}
		link.pressed.connect(func() -> void: open_source_requested.emit(payload))
		return link
	return _make_wrapped_label(
			"Unavailable: %s (%s)" % [
				str(resolved.get("display_path", p_file)),
				str(resolved.get("reason", "Source location unavailable")),
			],
			EditorThemeHelper.muted_text_color(self),
			link_size,
			true
	)


func _add_banner_card(
		p_node_name: String,
		p_title: String,
		p_accent: Color,
		p_icon_name: StringName
) -> VBoxContainer:
	var panel: PanelContainer = PanelContainer.new()
	panel.name = p_node_name
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var base: Color = EditorThemeHelper.surface_color(self)
	var fill_weight: float = 0.14 if not EditorThemeHelper.is_light_theme(self) else 0.10
	var style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			base.lerp(p_accent, fill_weight),
			base.lerp(p_accent, 0.55),
			_ui_scale,
			14.0,
			10.0,
			0.0,
			1.0,
			5.0
	)
	style.border_width_left = EditorThemeHelper.scaled_int(3.0, _ui_scale)
	panel.add_theme_stylebox_override(&"panel", style)
	add_child(panel)

	var box: VBoxContainer = VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(6.0, _ui_scale))
	panel.add_child(box)

	var header: HBoxContainer = HBoxContainer.new()
	header.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(6.0, _ui_scale))
	box.add_child(header)

	var icon_rect: TextureRect = TextureRect.new()
	var icon_texture: Texture2D = EditorThemeHelper.editor_icon(self, p_icon_name)
	icon_rect.texture = icon_texture
	icon_rect.visible = icon_texture != null
	icon_rect.modulate = p_accent
	icon_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	var icon_dimension: float = float(EditorThemeHelper.scaled_int(15.0, _ui_scale))
	icon_rect.custom_minimum_size = Vector2(icon_dimension, icon_dimension)
	header.add_child(icon_rect)

	var title_label: Label = Label.new()
	title_label.text = p_title
	title_label.add_theme_color_override(&"font_color", p_accent)
	title_label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 1.02)
	)
	header.add_child(title_label)
	return box


func _make_pill_badge(p_text: String, p_accent: Color) -> PanelContainer:
	var badge: PanelContainer = PanelContainer.new()
	var surface: Color = EditorThemeHelper.surface_color(self)
	badge.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(
					surface.lerp(p_accent, 0.16),
					surface.lerp(p_accent, 0.52),
					_ui_scale
			)
	)
	var label: Label = Label.new()
	label.text = p_text
	label.add_theme_color_override(&"font_color", p_accent)
	label.add_theme_font_size_override(
			&"font_size",
			EditorThemeHelper.relative_font_size(self, _ui_scale, 0.82)
	)
	badge.add_child(label)
	return badge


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


func _clear_children() -> void:
	for child: Node in get_children():
		remove_child(child)
		child.queue_free()
