## Left filter rail for the expanded Explorer hosting directory, suite, profile, and tag filters.
@tool
extends VBoxContainer

## Emitted when the user selects a directory scope (`""` for all directories).
signal directory_selected(directory_path: String)
## Emitted when the user chooses to run every test in a directory regardless of other filters.
signal run_entire_directory_requested(directory_path: String)
## Emitted when the user chooses to run only the visible filtered subset inside a directory.
signal run_directory_subset_requested(directory_path: String)
## Emitted when the user selects a suite by canonical `--suite-id` (`""` for all suites).
signal suite_selected(suite_id: String)
## Emitted when the user selects a named profile (`""` for no profile).
signal profile_selected(profile_name: String)
## Emitted when the user opens the Save Profile dialog.
signal save_profile_requested
## Emitted when the user clicks a tag row to cycle neutral -> include -> exclude -> neutral.
signal tag_cycled(tag_name: String)
## Emitted when the user changes the tag inclusion match mode (`any` or `all`).
signal tag_match_mode_selected(match_mode: String)

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

const _MENU_RUN_ENTIRE_DIRECTORY: int = 1
const _MENU_RUN_DIRECTORY_SUBSET: int = 2

var _ui_scale: float = 1.0
var _view_model: EditorViewModel
var _syncing_controls: bool = false

var _directory_caption: Label
var _directory_list: VBoxContainer
var _directory_buttons: Dictionary[String, Button] = {}

var _suite_caption: Label
var _suite_option: OptionButton
var _suite_ids_by_index: Array[String] = []

var _profile_caption: Label
var _profile_option: OptionButton
var _profile_names_by_index: Array[String] = []
var _save_profile_button: Button

var _tags_separator: HSeparator
var _tags_header_row: HBoxContainer
var _tags_caption: Label
var _tag_match_option: OptionButton
var _tags_helper_label: Label
var _tags_list: VBoxContainer
var _tags_empty_label: Label
var _tag_buttons: Dictionary[String, Button] = {}

var _directory_context_menu: PopupMenu
var _context_directory_path: String = ""
var _last_directory_signature: String = ""
var _last_suite_signature: String = ""
var _last_profile_signature: String = ""
var _last_tags_signature: String = ""


func _init() -> void:
	name = "ExplorerFilterRail"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_build_layout()


## Synchronizes directory tree, suite selector, profile selector, and tri-state tags with state.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var result_store: RefCounted = _view_model.get_result_store()
	_syncing_controls = true
	_rebuild_directory_rows(filter_model, result_store)
	_rebuild_suite_selector(filter_model, result_store)
	_rebuild_profile_selector(filter_model)
	_rebuild_tag_rows(filter_model, result_store)
	_save_profile_button.disabled = not _view_model.can_execute_tests()
	var save_tooltip: String = "Save the current portable selection as a profile in gdtest.json."
	_save_profile_button.tooltip_text = (
			save_tooltip if _view_model.can_execute_tests()
			else _view_model.execution_disabled_reason()
	)
	_syncing_controls = false


## Applies active Godot editor theme tokens, fonts, and scale to all filter rail controls.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var control_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(10.0, _ui_scale))
	_directory_list.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(2.0, _ui_scale)
	)
	_tags_list.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(3.0, _ui_scale)
	)
	for caption: Label in [_directory_caption, _suite_caption, _profile_caption, _tags_caption]:
		caption.add_theme_color_override(&"font_color", muted_text)
		caption.add_theme_font_size_override(&"font_size", caption_font_size)
	_tags_helper_label.add_theme_color_override(&"font_color", muted_text)
	_tags_helper_label.add_theme_font_size_override(&"font_size", caption_font_size)
	_tags_empty_label.add_theme_color_override(&"font_color", muted_text)
	_tags_empty_label.add_theme_font_size_override(&"font_size", compact_font_size)

	_suite_option.custom_minimum_size = Vector2(0.0, control_height)
	_suite_option.add_theme_font_size_override(&"font_size", compact_font_size)
	_profile_option.custom_minimum_size = Vector2(0.0, control_height)
	_profile_option.add_theme_font_size_override(&"font_size", compact_font_size)
	_tag_match_option.custom_minimum_size = Vector2(
			minf(float(EditorThemeHelper.scaled_int(92.0, _ui_scale)), 120.0),
			float(EditorThemeHelper.scaled_int(26.0, _ui_scale))
	)
	_tag_match_option.clip_text = true
	_tag_match_option.add_theme_font_size_override(&"font_size", caption_font_size)

	_save_profile_button.icon = EditorThemeHelper.editor_icon(self, &"Save")
	_save_profile_button.clip_text = true
	_save_profile_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_save_profile_button.custom_minimum_size = Vector2(0.0, control_height)
	_save_profile_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_save_profile_button.add_theme_color_override(&"font_color", primary_text)
	var save_normal: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			false,
			false
	)
	var save_hover: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			false,
			true
	)
	_save_profile_button.add_theme_stylebox_override(&"normal", save_normal)
	_save_profile_button.add_theme_stylebox_override(&"hover", save_hover)
	_save_profile_button.add_theme_stylebox_override(&"pressed", save_hover)

	_last_directory_signature = ""
	_last_tags_signature = ""
	if _view_model != null:
		bind_view_model(_view_model)


## Returns the suite picker OptionButton for automated verification and accessibility checks.
func get_suite_option() -> OptionButton:
	return _suite_option


## Returns the profile picker OptionButton for automated verification and accessibility checks.
func get_profile_option() -> OptionButton:
	return _profile_option


## Returns the Save profile button for automated verification.
func get_save_profile_button() -> Button:
	return _save_profile_button


## Returns the tag match mode OptionButton (`Match any` / `Match all`).
func get_tag_match_option() -> OptionButton:
	return _tag_match_option


## Returns the directory row button for `p_directory_path` (`""` for All directories), or null.
func get_directory_button(p_directory_path: String) -> Button:
	return _directory_buttons.get(p_directory_path, null) as Button


## Returns the tag row button for `p_tag_name`, or null when absent.
func get_tag_button(p_tag_name: String) -> Button:
	return _tag_buttons.get(p_tag_name, null) as Button


## Opens the directory context menu at `p_screen_position` for `p_directory_path`.
func open_directory_context_menu(p_directory_path: String, p_screen_position: Vector2i) -> void:
	if p_directory_path.is_empty() or _view_model == null:
		return
	var filter_model: ExplorerFilterModel = _view_model.get_explorer_filter_model()
	var result_store: RefCounted = _view_model.get_result_store()
	var total_in_directory: int = 0
	for entry_variant: Variant in filter_model.build_directory_entries(result_store):
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		if str(entry.get("path", "")) == p_directory_path:
			total_in_directory = int(entry.get("total_count", 0))
			break
	var subset_plan: Dictionary[String, Variant] = filter_model.build_launch_plan(
			result_store,
			_view_model.filter_text,
			_view_model.failed_only,
			p_directory_path
	)
	var subset_count: int = 0
	if bool(subset_plan.get("ok", false)):
		var subset_ids: PackedStringArray = subset_plan.get("case_ids", PackedStringArray())
		subset_count = subset_ids.size()

	_context_directory_path = p_directory_path
	var can_launch: bool = _view_model.can_execute_tests() and not _view_model.is_running()
	_directory_context_menu.clear()
	_directory_context_menu.add_item(
			"Run entire directory (%d tests)" % total_in_directory,
			_MENU_RUN_ENTIRE_DIRECTORY
	)
	_directory_context_menu.set_item_disabled(0, not can_launch or total_in_directory == 0)
	_directory_context_menu.add_item(
			"Run visible subset (%d matching)" % subset_count,
			_MENU_RUN_DIRECTORY_SUBSET
	)
	_directory_context_menu.set_item_disabled(1, not can_launch or subset_count == 0)
	_directory_context_menu.position = p_screen_position
	_directory_context_menu.popup()


func _build_layout() -> void:
	_directory_caption = Label.new()
	_directory_caption.text = "DIRECTORY"
	add_child(_directory_caption)

	_directory_list = VBoxContainer.new()
	_directory_list.name = "DirectoryList"
	_directory_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_directory_list)

	_suite_caption = Label.new()
	_suite_caption.text = "SUITE"
	add_child(_suite_caption)

	_suite_option = OptionButton.new()
	_suite_option.name = "SuiteOptionButton"
	_suite_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_suite_option.fit_to_longest_item = false
	_suite_option.clip_text = true
	_suite_option.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_suite_option.item_selected.connect(_on_suite_item_selected)
	add_child(_suite_option)

	_profile_caption = Label.new()
	_profile_caption.text = "PROFILE"
	add_child(_profile_caption)

	_profile_option = OptionButton.new()
	_profile_option.name = "ProfileOptionButton"
	_profile_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_profile_option.fit_to_longest_item = false
	_profile_option.clip_text = true
	_profile_option.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_profile_option.item_selected.connect(_on_profile_item_selected)
	add_child(_profile_option)

	_save_profile_button = Button.new()
	_save_profile_button.name = "SaveProfileButton"
	_save_profile_button.text = "Save profile..."
	_save_profile_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_save_profile_button.focus_mode = Control.FOCUS_ALL
	_save_profile_button.pressed.connect(_on_save_profile_pressed)
	add_child(_save_profile_button)

	_tags_separator = HSeparator.new()
	add_child(_tags_separator)

	_tags_header_row = HBoxContainer.new()
	_tags_header_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_tags_header_row)

	_tags_caption = Label.new()
	_tags_caption.text = "TAGS"
	_tags_caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tags_header_row.add_child(_tags_caption)

	_tag_match_option = OptionButton.new()
	_tag_match_option.name = "TagMatchOptionButton"
	_tag_match_option.add_item("Match any", 0)
	_tag_match_option.add_item("Match all", 1)
	_tag_match_option.item_selected.connect(_on_tag_match_item_selected)
	_tags_header_row.add_child(_tag_match_option)

	_tags_helper_label = Label.new()
	_tags_helper_label.text = "Click once to include, twice to exclude, again to clear."
	_tags_helper_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_tags_helper_label)

	_tags_list = VBoxContainer.new()
	_tags_list.name = "TagsList"
	_tags_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_tags_list)

	_tags_empty_label = Label.new()
	_tags_empty_label.text = "No discovered tags yet."
	_tags_empty_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_tags_empty_label)

	_directory_context_menu = PopupMenu.new()
	_directory_context_menu.name = "DirectoryContextMenu"
	_directory_context_menu.id_pressed.connect(_on_directory_context_menu_id_pressed)
	add_child(_directory_context_menu)


func _rebuild_directory_rows(
		p_filter_model: ExplorerFilterModel,
		p_result_store: RefCounted
) -> void:
	var entries: Array[Dictionary] = p_filter_model.build_directory_entries(p_result_store)
	var active_directory: String = p_filter_model.selected_directory
	var signature_parts: PackedStringArray = PackedStringArray([active_directory])
	for entry_variant: Variant in entries:
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		signature_parts.append(
				"%s:%s:%d:%d" % [
					str(entry.get("path", "")),
					str(entry.get("label", "")),
					int(entry.get("depth", 0)),
					int(entry.get("total_count", 0)),
				]
		)
	var signature: String = "|".join(signature_parts)
	if signature == _last_directory_signature:
		return
	_last_directory_signature = signature

	_clear_children(_directory_list)
	_directory_buttons.clear()
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.92)
	var count_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var surface: Color = EditorThemeHelper.rail_surface_color(self)

	for entry_variant: Variant in entries:
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		var directory_path: String = str(entry.get("path", ""))
		var label_text: String = str(entry.get("label", ""))
		var depth: int = int(entry.get("depth", 0))
		var total_count: int = int(entry.get("total_count", 0))
		var is_all: bool = bool(entry.get("is_all", false))
		var is_selected: bool = directory_path == active_directory

		var button: Button = Button.new()
		button.name = (
				"AllDirectoriesButton" if is_all
				else "DirectoryButton_%s" % directory_path.replace("/", "_")
		)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.custom_minimum_size = Vector2(
				0.0,
				float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
		)
		button.focus_mode = Control.FOCUS_ALL
		button.tooltip_text = (
				"Show tests in all directories" if is_all
				else "%s (right-click for directory run actions)" % directory_path
		)
		_apply_rail_row_style(button, is_selected, false, surface, accent, primary_text)
		button.pressed.connect(_on_directory_row_pressed.bind(directory_path))
		if not is_all:
			button.gui_input.connect(_on_directory_row_gui_input.bind(directory_path))

		var row: HBoxContainer = HBoxContainer.new()
		row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(6.0, _ui_scale))
		var left_padding: int = EditorThemeHelper.scaled_int(8.0 + float(depth) * 12.0, _ui_scale)
		var right_padding: int = EditorThemeHelper.scaled_int(8.0, _ui_scale)
		var margin: MarginContainer = MarginContainer.new()
		margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
		margin.add_theme_constant_override(&"margin_left", left_padding)
		margin.add_theme_constant_override(&"margin_right", right_padding)
		margin.add_theme_constant_override(&"margin_top", 0)
		margin.add_theme_constant_override(&"margin_bottom", 0)
		margin.add_child(row)
		button.add_child(margin)

		var glyph_label: Label = Label.new()
		glyph_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		glyph_label.text = "▾" if is_all else "▸"
		glyph_label.add_theme_color_override(&"font_color", accent if is_selected else muted_text)
		glyph_label.add_theme_font_size_override(&"font_size", count_font_size)
		row.add_child(glyph_label)

		var name_label: Label = Label.new()
		name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		name_label.text = label_text
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_label.clip_text = true
		name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		name_label.add_theme_color_override(&"font_color", accent if is_selected else primary_text)
		name_label.add_theme_font_size_override(&"font_size", compact_font_size)
		row.add_child(name_label)

		var count_label: Label = Label.new()
		count_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		count_label.text = str(total_count)
		count_label.add_theme_color_override(&"font_color", accent if is_selected else muted_text)
		count_label.add_theme_font_size_override(&"font_size", count_font_size)
		row.add_child(count_label)

		_directory_list.add_child(button)
		_directory_buttons[directory_path] = button


func _rebuild_suite_selector(
		p_filter_model: ExplorerFilterModel,
		p_result_store: RefCounted
) -> void:
	var options: Array[Dictionary] = p_filter_model.build_suite_options(p_result_store)
	var active_suite_id: String = p_filter_model.selected_suite_id
	var signature_parts: PackedStringArray = PackedStringArray([active_suite_id])
	for option_variant: Variant in options:
		var option: Dictionary[String, Variant] = Framing.to_string_dict(option_variant)
		signature_parts.append(
				"%s=%s" % [str(option.get("suite_id", "")), str(option.get("label", ""))]
		)
	var signature: String = "|".join(signature_parts)
	if signature == _last_suite_signature:
		return
	_last_suite_signature = signature

	_suite_option.clear()
	_suite_ids_by_index.clear()
	var selected_index: int = 0
	for index: int in range(options.size()):
		var option: Dictionary[String, Variant] = Framing.to_string_dict(options[index])
		var suite_id: String = str(option.get("suite_id", ""))
		var label_text: String = str(option.get("label", "All suites"))
		_suite_option.add_item(label_text, index)
		var file_path: String = str(option.get("file", ""))
		if not file_path.is_empty():
			_suite_option.set_item_tooltip(index, "%s (%s)" % [label_text, file_path])
		_suite_ids_by_index.append(suite_id)
		if suite_id == active_suite_id:
			selected_index = index
	if _suite_option.item_count > 0:
		_suite_option.select(selected_index)


func _rebuild_profile_selector(p_filter_model: ExplorerFilterModel) -> void:
	var profiles: Array[Dictionary] = p_filter_model.get_profiles()
	var active_profile: String = p_filter_model.selected_profile_name
	var signature_parts: PackedStringArray = PackedStringArray([active_profile])
	for profile_variant: Variant in profiles:
		var profile_entry: Dictionary[String, Variant] = Framing.to_string_dict(profile_variant)
		signature_parts.append(
				"%s:%s" % [
					str(profile_entry.get("name", "")),
					str(profile_entry.get("description", "")),
				]
		)
	var signature: String = "|".join(signature_parts)
	if signature == _last_profile_signature:
		return
	_last_profile_signature = signature

	_profile_option.clear()
	_profile_names_by_index.clear()
	_profile_option.add_item("No profile", 0)
	_profile_names_by_index.append("")

	var selected_index: int = 0
	for profile_variant: Variant in profiles:
		var profile_entry: Dictionary[String, Variant] = Framing.to_string_dict(profile_variant)
		var profile_name: String = str(profile_entry.get("name", ""))
		if profile_name.is_empty():
			continue
		var item_index: int = _profile_names_by_index.size()
		_profile_option.add_item(profile_name, item_index)
		var description: String = str(profile_entry.get("description", "")).strip_edges()
		if not description.is_empty():
			_profile_option.set_item_tooltip(item_index, description)
		_profile_names_by_index.append(profile_name)
		if profile_name == active_profile:
			selected_index = item_index

	if not active_profile.is_empty() and selected_index == 0:
		var missing_index: int = _profile_names_by_index.size()
		_profile_option.add_item("%s (missing)" % active_profile, missing_index)
		_profile_names_by_index.append(active_profile)
		selected_index = missing_index
	if _profile_option.item_count > 0:
		_profile_option.select(selected_index)


func _rebuild_tag_rows(p_filter_model: ExplorerFilterModel, p_result_store: RefCounted) -> void:
	var match_index: int = 1 if p_filter_model.tag_match_mode == "all" else 0
	if _tag_match_option.selected != match_index:
		_tag_match_option.select(match_index)

	var entries: Array[Dictionary] = p_filter_model.build_tag_entries(p_result_store)
	var signature_parts: PackedStringArray = PackedStringArray([p_filter_model.tag_match_mode])
	for entry_variant: Variant in entries:
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		signature_parts.append(
				"%s:%d:%d" % [
					str(entry.get("name", "")),
					int(entry.get("count", 0)),
					int(entry.get("state", 0)),
				]
		)
	var signature: String = "|".join(signature_parts)
	if signature == _last_tags_signature:
		return
	_last_tags_signature = signature

	_clear_children(_tags_list)
	_tag_buttons.clear()
	_tags_empty_label.visible = entries.is_empty()
	if entries.is_empty():
		return

	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.92)
	var count_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var error_color: Color = EditorThemeHelper.error_color(self)
	var surface: Color = EditorThemeHelper.rail_surface_color(self)

	for entry_variant: Variant in entries:
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(entry_variant)
		var tag_name: String = str(entry.get("name", ""))
		var tag_count: int = int(entry.get("count", 0))
		var tag_state: int = int(entry.get("state", ExplorerFilterModel.TagState.NEUTRAL))
		var is_included: bool = tag_state == ExplorerFilterModel.TagState.INCLUDE
		var is_excluded: bool = tag_state == ExplorerFilterModel.TagState.EXCLUDE

		var button: Button = Button.new()
		button.name = "TagButton_%s" % tag_name.replace("/", "_")
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.custom_minimum_size = Vector2(
				0.0,
				float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
		)
		button.focus_mode = Control.FOCUS_ALL
		button.tooltip_text = (
				"Included tag '%s' — click to exclude." % tag_name if is_included
				else "Excluded tag '%s' — click to clear." % tag_name if is_excluded
				else "Tag '%s' — click to include." % tag_name
		)
		_apply_rail_row_style(
				button,
				is_included,
				is_excluded,
				surface,
				accent,
				error_color if is_excluded else primary_text
		)
		button.pressed.connect(_on_tag_row_pressed.bind(tag_name))

		var margin: MarginContainer = MarginContainer.new()
		margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var horizontal_padding: int = EditorThemeHelper.scaled_int(8.0, _ui_scale)
		margin.add_theme_constant_override(&"margin_left", horizontal_padding)
		margin.add_theme_constant_override(&"margin_right", horizontal_padding)
		margin.add_theme_constant_override(&"margin_top", 0)
		margin.add_theme_constant_override(&"margin_bottom", 0)
		button.add_child(margin)

		var row: HBoxContainer = HBoxContainer.new()
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(8.0, _ui_scale))
		margin.add_child(row)

		var text_color: Color = (
				accent if is_included
				else error_color if is_excluded
				else primary_text
		)
		var glyph_label: Label = Label.new()
		glyph_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		glyph_label.text = "+" if is_included else "−" if is_excluded else "○"
		glyph_label.add_theme_color_override(
				&"font_color",
				text_color if is_included or is_excluded else muted_text
		)
		glyph_label.add_theme_font_size_override(&"font_size", compact_font_size)
		row.add_child(glyph_label)

		var name_label: Label = Label.new()
		name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		name_label.text = tag_name
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_label.clip_text = true
		name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		name_label.add_theme_color_override(&"font_color", text_color)
		name_label.add_theme_font_size_override(&"font_size", compact_font_size)
		row.add_child(name_label)

		var count_label: Label = Label.new()
		count_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		count_label.text = str(tag_count)
		count_label.add_theme_color_override(
				&"font_color",
				text_color if is_included or is_excluded else muted_text
		)
		count_label.add_theme_font_size_override(&"font_size", count_font_size)
		row.add_child(count_label)

		_tags_list.add_child(button)
		_tag_buttons[tag_name] = button


func _apply_rail_row_style(
		p_button: Button,
		p_accent_active: bool,
		p_error_active: bool,
		p_surface: Color,
		p_accent: Color,
		p_tint_target: Color
) -> void:
	var normal_background: Color = Color(0.0, 0.0, 0.0, 0.0)
	var hover_background: Color = p_surface.lerp(p_tint_target, 0.12)
	if p_accent_active:
		normal_background = p_surface.lerp(p_accent, 0.24)
		hover_background = p_surface.lerp(p_accent, 0.32)
	elif p_error_active:
		normal_background = p_surface.lerp(p_tint_target, 0.24)
		hover_background = p_surface.lerp(p_tint_target, 0.32)
	var normal_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			normal_background,
			Color(0.0, 0.0, 0.0, 0.0),
			_ui_scale,
			0.0,
			0.0,
			0.0,
			0.0,
			4.0
	)
	var hover_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			hover_background,
			Color(0.0, 0.0, 0.0, 0.0),
			_ui_scale,
			0.0,
			0.0,
			0.0,
			0.0,
			4.0
	)
	p_button.add_theme_stylebox_override(&"normal", normal_style)
	p_button.add_theme_stylebox_override(&"hover", hover_style)
	p_button.add_theme_stylebox_override(&"pressed", hover_style)


func _on_directory_row_pressed(p_directory_path: String) -> void:
	directory_selected.emit(p_directory_path)


func _on_directory_row_gui_input(p_event: InputEvent, p_directory_path: String) -> void:
	if p_event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = p_event as InputEventMouseButton
		if mouse_event.button_index == MOUSE_BUTTON_RIGHT and mouse_event.pressed:
			var screen_position: Vector2i = DisplayServer.mouse_get_position()
			open_directory_context_menu(p_directory_path, screen_position)
			accept_event()


func _on_directory_context_menu_id_pressed(p_id: int) -> void:
	if _context_directory_path.is_empty():
		return
	if p_id == _MENU_RUN_ENTIRE_DIRECTORY:
		run_entire_directory_requested.emit(_context_directory_path)
	elif p_id == _MENU_RUN_DIRECTORY_SUBSET:
		run_directory_subset_requested.emit(_context_directory_path)


func _on_suite_item_selected(p_index: int) -> void:
	if _syncing_controls or p_index < 0 or p_index >= _suite_ids_by_index.size():
		return
	suite_selected.emit(_suite_ids_by_index[p_index])


func _on_profile_item_selected(p_index: int) -> void:
	if _syncing_controls or p_index < 0 or p_index >= _profile_names_by_index.size():
		return
	profile_selected.emit(_profile_names_by_index[p_index])


func _on_save_profile_pressed() -> void:
	save_profile_requested.emit()


func _on_tag_row_pressed(p_tag_name: String) -> void:
	tag_cycled.emit(p_tag_name)


func _on_tag_match_item_selected(p_index: int) -> void:
	if _syncing_controls:
		return
	tag_match_mode_selected.emit("all" if p_index == 1 else "any")


static func _clear_children(p_container: Node) -> void:
	for child: Node in p_container.get_children():
		p_container.remove_child(child)
		child.queue_free()
