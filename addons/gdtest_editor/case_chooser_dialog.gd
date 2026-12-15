## Modal chooser dialog for shared test registration sites (parameterized rows or dynamic groups).
@tool
extends AcceptDialog

## Emitted when the user picks one case or all cases sharing the registration site.
signal cases_chosen(case_ids: PackedStringArray, group_label: String)

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

const _ACTION_RUN_ALL_GROUP: String = "run_all_group"

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _script_path: String = ""
var _line_number: int = 0
var _cases: Array[Dictionary] = []

var _content_box: VBoxContainer
var _heading_label: Label
var _subtitle_label: Label
var _case_list: ItemList
var _run_all_button: Button
var _cancel_button: Button


func _init() -> void:
	name = "GDTestCaseChooserDialog"
	title = "Choose Test Case to Run"
	ok_button_text = "Run selected"
	dialog_hide_on_ok = true
	confirmed.connect(_on_confirmed)
	custom_action.connect(_on_custom_action)
	_build_content()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _applying_theme:
		_apply_theme()


## Populates the chooser with all cases sharing `p_script_path:p_line_number`.
func configure_cases(
		p_script_path: String,
		p_line_number: int,
		p_cases: Array[Dictionary],
		p_scale: float = 1.0
) -> void:
	_ui_scale = maxf(0.5, p_scale)
	_script_path = p_script_path
	_line_number = p_line_number
	_cases = p_cases.duplicate(true)

	_heading_label.text = "Multiple test cases share %s:%d" % [_script_path, _line_number]
	_subtitle_label.text = (
			"Choose a specific case to run, or run all %d cases registered at this site."
			% _cases.size()
	)
	_case_list.clear()
	for raw_entry: Variant in _cases:
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(raw_entry)
		var display_name: String = str(entry.get("name", entry.get("id", "")))
		var case_id: String = str(entry.get("id", ""))
		var status_text: String = str(entry.get("status", "unrun"))
		var row_label: String = "%s   [%s]   (%s)" % [display_name, status_text, case_id]
		_case_list.add_item(row_label)
	if _case_list.item_count > 0:
		_case_list.select(0)

	if _run_all_button != null:
		_run_all_button.text = "Run all %d in group" % _cases.size()
		_run_all_button.disabled = _cases.is_empty()
	get_ok_button().disabled = _cases.is_empty()
	_apply_theme()


## Shows the chooser dialog centered in the active editor viewport.
func popup_chooser() -> void:
	popup_centered(
			Vector2i(
					EditorThemeHelper.scaled_int(560.0, _ui_scale),
					EditorThemeHelper.scaled_int(340.0, _ui_scale)
			)
	)


## Returns the case `ItemList` for automated testing.
func get_case_list() -> ItemList:
	return _case_list


## Returns the `Run all N in group` button for automated testing.
func get_run_all_group_button() -> Button:
	return _run_all_button


## Returns the currently loaded case entries for automated testing.
func get_cases() -> Array[Dictionary]:
	return _cases.duplicate(true)


## Programmatically chooses one row index (used by double-click and automated testing).
func choose_index(p_index: int) -> bool:
	if p_index < 0 or p_index >= _cases.size():
		return false
	var chosen: Dictionary[String, Variant] = Framing.to_string_dict(_cases[p_index])
	var case_id: String = str(chosen.get("id", "")).strip_edges()
	if case_id.is_empty():
		return false
	var label: String = str(chosen.get("name", case_id))
	hide()
	cases_chosen.emit(PackedStringArray([case_id]), label)
	return true


## Programmatically chooses all cases at the shared registration site.
func choose_all_in_group() -> bool:
	var all_ids: PackedStringArray = PackedStringArray()
	for raw_entry: Variant in _cases:
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(raw_entry)
		var case_id: String = str(entry.get("id", "")).strip_edges()
		if not case_id.is_empty():
			all_ids.append(case_id)
	if all_ids.is_empty():
		return false
	hide()
	cases_chosen.emit(
			all_ids,
			"%s:%d (%d cases)" % [_script_path.get_file(), _line_number, all_ids.size()]
	)
	return true


func _build_content() -> void:
	_run_all_button = add_button("Run all in group", false, _ACTION_RUN_ALL_GROUP)
	_cancel_button = add_cancel_button("Cancel")

	_content_box = VBoxContainer.new()
	_content_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_content_box)

	_heading_label = Label.new()
	_heading_label.name = "ChooserHeadingLabel"
	_heading_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_content_box.add_child(_heading_label)

	_subtitle_label = Label.new()
	_subtitle_label.name = "ChooserSubtitleLabel"
	_subtitle_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_content_box.add_child(_subtitle_label)

	_case_list = ItemList.new()
	_case_list.name = "SharedSiteCaseList"
	_case_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_case_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_case_list.allow_reselect = true
	_case_list.item_activated.connect(_on_item_activated)
	_content_box.add_child(_case_list)


func _apply_theme() -> void:
	if _applying_theme:
		return
	_applying_theme = true
	var primary_text: Color = EditorThemeHelper.primary_text_color(_content_box)
	var muted_text: Color = EditorThemeHelper.muted_text_color(_content_box)
	var body_size: int = EditorThemeHelper.main_font_size(_content_box, _ui_scale)
	var compact_size: int = EditorThemeHelper.relative_font_size(_content_box, _ui_scale, 0.90)
	_content_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_heading_label.add_theme_color_override(&"font_color", primary_text)
	_heading_label.add_theme_font_size_override(&"font_size", body_size)
	_subtitle_label.add_theme_color_override(&"font_color", muted_text)
	_subtitle_label.add_theme_font_size_override(&"font_size", compact_size)
	_case_list.custom_minimum_size = Vector2(
			0.0,
			float(EditorThemeHelper.scaled_int(170.0, _ui_scale))
	)
	_case_list.add_theme_font_size_override(&"font_size", compact_size)
	_applying_theme = false


func _on_confirmed() -> void:
	var selected: PackedInt32Array = _case_list.get_selected_items()
	if not selected.is_empty():
		choose_index(selected[0])
	elif _cases.size() > 0:
		choose_index(0)


func _on_custom_action(p_action: StringName) -> void:
	if str(p_action) == _ACTION_RUN_ALL_GROUP:
		choose_all_in_group()


func _on_item_activated(p_index: int) -> void:
	choose_index(p_index)
