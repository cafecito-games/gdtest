## Left rail displaying bounded project-session run history (`RECENT RUNS`).
@tool
extends VBoxContainer

## Emitted when the user selects one retained run snapshot by monotonic `run_number`.
signal run_selected(run_number: int)

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Pure formatting helpers for run history rail items.
const RunHistoryFormatter = preload("res://addons/gdtest_editor/run_history_formatter.gd")
## Immutable bounded session run history store script.
const RunHistoryStore = preload("res://addons/gdtest_editor/run_history_store.gd")

var _ui_scale: float = 1.0
var _view_model: EditorViewModel

var _header_row: HBoxContainer
var _section_label: Label
var _count_label: Label
var _empty_label: Label
var _items_box: VBoxContainer
var _item_buttons_by_run: Dictionary[int, Button] = {}


func _init() -> void:
	name = "SummaryRecentRunsRail"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_build_layout()


## Rebuilds the recent runs list from the shared view model's `RunHistoryStore`.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	_rebuild_items()


## Applies native Godot 4.7 theme typography, colors, and spacing.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var bold_font: Font = EditorThemeHelper.bold_font(self)

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, _ui_scale))
	_items_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	_section_label.add_theme_color_override(&"font_color", muted_text)
	_section_label.add_theme_font_size_override(&"font_size", caption_size)
	if bold_font != null:
		_section_label.add_theme_font_override(&"font", bold_font)
	_count_label.add_theme_color_override(&"font_color", muted_text)
	_count_label.add_theme_font_size_override(&"font_size", caption_size)
	_empty_label.add_theme_color_override(&"font_color", muted_text)
	_empty_label.add_theme_font_size_override(&"font_size", compact_size)
	if _view_model != null:
		_rebuild_items()


## Returns the clickable rail card button for `p_run_number`, or null when absent.
func get_run_button(p_run_number: int) -> Button:
	if _item_buttons_by_run.has(p_run_number):
		return _item_buttons_by_run[p_run_number]
	return null


## Returns the number of rendered run cards in `RECENT RUNS`.
func get_rendered_run_count() -> int:
	return _item_buttons_by_run.size()


func _build_layout() -> void:
	_header_row = HBoxContainer.new()
	_header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_header_row)

	_section_label = Label.new()
	_section_label.name = "RecentRunsHeaderLabel"
	_section_label.text = "RECENT RUNS"
	_section_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header_row.add_child(_section_label)

	_count_label = Label.new()
	_count_label.name = "RecentRunsCountLabel"
	_header_row.add_child(_count_label)

	_empty_label = Label.new()
	_empty_label.name = "RecentRunsEmptyLabel"
	_empty_label.text = "No runs recorded in this editor session."
	_empty_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_empty_label)

	_items_box = VBoxContainer.new()
	_items_box.name = "RecentRunsList"
	_items_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_items_box)


func _rebuild_items() -> void:
	_item_buttons_by_run.clear()
	for child: Node in _items_box.get_children():
		_items_box.remove_child(child)
		child.queue_free()
	if _view_model == null:
		_empty_label.visible = true
		_count_label.text = ""
		return

	var history_store: RunHistoryStore = _view_model.get_run_history_store()
	var runs: Array[Dictionary] = history_store.get_runs()
	var selected_number: int = history_store.get_selected_run_number()
	_empty_label.visible = runs.is_empty()
	if runs.is_empty():
		_count_label.text = ""
		return
	var evicted: int = history_store.get_evicted_run_count()
	_count_label.text = "%d/%d" % [
		runs.size(),
		history_store.get_max_retained_runs(),
	] if evicted > 0 else "%d" % runs.size()
	_count_label.tooltip_text = "Retaining %d newest run(s) (%d older run(s) evicted)." % [
		runs.size(),
		evicted,
	] if evicted > 0 else "%d run(s) recorded in this session." % runs.size()

	for run_variant: Variant in runs:
		var typed_run: Dictionary[String, Variant] = Framing.to_string_dict(run_variant)
		var run_number: int = int(typed_run.get("run_number", 0))
		var is_selected: bool = run_number == selected_number
		_items_box.add_child(_build_run_card(typed_run, is_selected))


func _build_run_card(p_run: Dictionary[String, Variant], p_selected: bool) -> PanelContainer:
	var run_number: int = int(p_run.get("run_number", 0))
	var scope_label: String = str(p_run.get("scope_label", "All tests"))
	var subtitle: String = RunHistoryFormatter.format_rail_subtitle(p_run)
	var status_key: String = str(p_run.get("status_key", "pass"))
	var status_tone: String = str(p_run.get("status_tone", "success"))
	var surface: Color = EditorThemeHelper.rail_surface_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var status_color: Color = _tone_color(status_tone)
	var title_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.94)
	var subtitle_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var bold_font: Font = EditorThemeHelper.bold_font(self)

	var card: PanelContainer = PanelContainer.new()
	card.name = "RecentRunCard_%d" % run_number
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var card_background: Color = surface.lerp(
			accent,
			0.22
	) if p_selected else Color(0.0, 0.0, 0.0, 0.0)
	var card_border: Color = surface.lerp(accent, 0.40) if p_selected else Color(0.0, 0.0, 0.0, 0.0)
	card.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					card_background,
					card_border,
					_ui_scale,
					10.0,
					8.0,
					0.0,
					1.0 if p_selected else 0.0,
					5.0
			)
	)

	var overlay_button: Button = Button.new()
	overlay_button.name = "RecentRunButton_%d" % run_number
	overlay_button.flat = true
	overlay_button.focus_mode = Control.FOCUS_ALL
	overlay_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	overlay_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	overlay_button.size_flags_vertical = Control.SIZE_EXPAND_FILL
	overlay_button.tooltip_text = "RUN #%d — %s (%s)" % [run_number, scope_label, subtitle]
	overlay_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 0.0)
	)
	overlay_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, not p_selected, 0.0)
	)
	overlay_button.add_theme_stylebox_override(
			&"pressed",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 0.0)
	)
	overlay_button.pressed.connect(func() -> void: run_selected.emit(run_number))
	card.add_child(overlay_button)
	_item_buttons_by_run[run_number] = overlay_button

	var content_row: HBoxContainer = HBoxContainer.new()
	content_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	card.add_child(content_row)

	var glyph_label: Label = Label.new()
	glyph_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	glyph_label.text = _status_glyph(status_key)
	glyph_label.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	glyph_label.add_theme_color_override(&"font_color", status_color)
	glyph_label.add_theme_font_size_override(&"font_size", title_size)
	if bold_font != null:
		glyph_label.add_theme_font_override(&"font", bold_font)
	content_row.add_child(glyph_label)

	var text_column: VBoxContainer = VBoxContainer.new()
	text_column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	text_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(2.0, _ui_scale)
	)
	content_row.add_child(text_column)

	var title_label: Label = Label.new()
	title_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_label.text = scope_label
	title_label.clip_text = true
	title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_label.add_theme_color_override(&"font_color", accent if p_selected else primary_text)
	title_label.add_theme_font_size_override(&"font_size", title_size)
	if bold_font != null:
		title_label.add_theme_font_override(&"font", bold_font)
	text_column.add_child(title_label)

	var subtitle_label: Label = Label.new()
	subtitle_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	subtitle_label.text = subtitle
	subtitle_label.clip_text = true
	subtitle_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	subtitle_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	subtitle_label.add_theme_color_override(&"font_color", muted_text)
	subtitle_label.add_theme_font_size_override(&"font_size", subtitle_size)
	text_column.add_child(subtitle_label)

	return card


func _tone_color(p_tone: String) -> Color:
	match p_tone:
		"success":
			return EditorThemeHelper.success_color(self)
		"error":
			return EditorThemeHelper.error_color(self)
		"warning":
			return EditorThemeHelper.warning_color(self)
	return EditorThemeHelper.muted_text_color(self)


static func _status_glyph(p_status_key: String) -> String:
	match p_status_key:
		"pass":
			return "✓"
		"fail", "error", "strict_violation":
			return "×"
	return "–"
