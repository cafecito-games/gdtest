## Native Godot 4.7 dialog for saving the Explorer's portable selection into `gdtest.json`.
@tool
extends ConfirmationDialog

## Emitted when the user confirms saving a named profile with explicit overwrite intent.
signal save_confirmed(profile_name: String, description: String, overwrite_confirmed: bool)

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Explorer filter and preview state model script.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

var _ui_scale: float = 1.0
var _existing_profile_names: PackedStringArray = PackedStringArray()
var _selection_error: String = ""
var _saving: bool = false

var _content_box: VBoxContainer
var _name_label: Label
var _name_edit: LineEdit
var _description_label: Label
var _description_edit: LineEdit
var _summary_caption: Label
var _summary_panel: PanelContainer
var _summary_label: Label
var _transient_note_label: Label

var _overwrite_panel: PanelContainer
var _overwrite_box: VBoxContainer
var _overwrite_label: Label
var _overwrite_checkbox: CheckBox

var _error_panel: PanelContainer
var _error_label: Label


func _init() -> void:
	name = "GDTestSaveProfileDialog"
	title = "Save Test Selection Profile"
	ok_button_text = "Save profile"
	cancel_button_text = "Cancel"
	dialog_hide_on_ok = false
	_build_content()
	confirmed.connect(_on_confirmed)


## Configures the dialog with portable selection result, existing profile names, and scale.
func configure_dialog(
		p_portable_selection: Dictionary[String, Variant],
		p_existing_names: PackedStringArray,
		p_suggested_name: String = "",
		p_has_transient_filters: bool = false,
		p_scale: float = 1.0
) -> void:
	_existing_profile_names = p_existing_names.duplicate()
	_ui_scale = maxf(0.5, p_scale)
	_saving = false
	_name_edit.text = p_suggested_name
	_description_edit.text = ""
	_overwrite_checkbox.button_pressed = false
	var selection_ok: bool = bool(p_portable_selection.get("ok", true))
	var selection_object: Dictionary[String, Variant] = Framing.to_string_dict(
			p_portable_selection.get("selection")
	) if p_portable_selection.has("selection") else p_portable_selection
	if selection_ok:
		_selection_error = ""
		_error_panel.visible = false
		_error_label.text = ""
		_summary_label.text = _format_portable_summary(selection_object)
	else:
		_selection_error = str(p_portable_selection.get("error", "")).strip_edges()
		if _selection_error.is_empty():
			_selection_error = (
					"Current narrowed selection cannot be represented losslessly "
					+ "as a single flat profile."
			)
		_error_label.text = _selection_error
		_error_panel.visible = true
		_summary_label.text = (
				"Unavailable: narrowed Profile ∩ Explorer selection "
				+ "cannot be flattened losslessly."
		)
	_transient_note_label.visible = p_has_transient_filters
	_apply_styling()
	_refresh_validation_state()


## Updates the known existing profile names while the dialog is visible and revalidates.
func update_existing_profile_names(p_existing_names: PackedStringArray) -> void:
	_existing_profile_names = p_existing_names.duplicate()
	_refresh_validation_state()


## Configures and opens the dialog directly from the shared editor view model.
func open_for_view_model(p_view_model: EditorViewModel, p_scale: float) -> void:
	if p_view_model == null:
		return
	var filter_model: ExplorerFilterModel = p_view_model.get_explorer_filter_model()
	var has_transient: bool = (
			p_view_model.failed_only
			or not p_view_model.filter_text.strip_edges().is_empty()
	)
	configure_dialog(
			filter_model.build_portable_profile_selection(),
			collect_profile_names(filter_model),
			filter_model.selected_profile_name,
			has_transient,
			p_scale
	)
	popup_prompt()


## Refreshes existing profile names from `p_view_model` when the dialog is visible.
func sync_existing_profiles(p_view_model: EditorViewModel) -> void:
	if not visible or p_view_model == null:
		return
	update_existing_profile_names(collect_profile_names(p_view_model.get_explorer_filter_model()))


## Extracts all known profile names from an Explorer filter model.
static func collect_profile_names(p_filter_model: ExplorerFilterModel) -> PackedStringArray:
	var names: PackedStringArray = PackedStringArray()
	if p_filter_model == null:
		return names
	for profile_variant: Variant in p_filter_model.get_profiles():
		var entry: Dictionary[String, Variant] = Framing.to_string_dict(profile_variant)
		names.append(str(entry.get("name", "")))
	return names


## Opens the dialog centered with scale-appropriate minimum width and auto-fitted height.
func popup_prompt() -> void:
	var width: int = EditorThemeHelper.scaled_int(480.0, _ui_scale)
	min_size = Vector2i(width, 0)
	reset_size()
	popup_centered(Vector2i(width, 0))
	_name_edit.grab_focus()


## Updates the busy state while `gdtest config validate/apply` is executing.
func set_saving(p_saving: bool) -> void:
	_saving = p_saving
	_name_edit.editable = not p_saving
	_description_edit.editable = not p_saving
	_overwrite_checkbox.disabled = p_saving
	ok_button_text = "Saving..." if p_saving else "Save profile"
	_refresh_validation_state()


## Displays an actionable validation or config-apply error inside the dialog without closing.
func show_error(p_message: String) -> void:
	_saving = false
	_name_edit.editable = true
	_description_edit.editable = true
	_overwrite_checkbox.disabled = false
	ok_button_text = "Save profile"
	_error_label.text = p_message.strip_edges()
	_error_panel.visible = not _error_label.text.is_empty()
	_refresh_validation_state()


## Closes the dialog after a profile has been atomically saved to `gdtest.json`.
func complete_save() -> void:
	_saving = false
	_error_panel.visible = false
	hide()


## Returns the profile name LineEdit for automated verification.
func get_name_edit() -> LineEdit:
	return _name_edit


## Returns the description LineEdit for automated verification.
func get_description_edit() -> LineEdit:
	return _description_edit


## Returns the explicit overwrite confirmation CheckBox for automated verification.
func get_overwrite_checkbox() -> CheckBox:
	return _overwrite_checkbox


## Returns whether the overwrite warning panel is currently visible.
func is_overwrite_warning_visible() -> bool:
	return _overwrite_panel.visible


## Returns whether the inline error banner is currently visible.
func is_error_visible() -> bool:
	return _error_panel.visible


## Returns the main content VBoxContainer (used by headless layout/screenshot harnesses).
func get_content_box() -> VBoxContainer:
	return _content_box


func _build_content() -> void:
	_content_box = VBoxContainer.new()
	_content_box.name = "SaveProfileContent"
	_content_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	add_child(_content_box)

	_name_label = Label.new()
	_name_label.text = "Profile name (saved under profiles in gdtest.json)"
	_content_box.add_child(_name_label)

	_name_edit = LineEdit.new()
	_name_edit.name = "ProfileNameEdit"
	_name_edit.placeholder_text = "e.g. quick, combat-smoke"
	_name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_name_edit.text_changed.connect(_on_input_changed)
	_content_box.add_child(_name_edit)

	_description_label = Label.new()
	_description_label.text = "Description (optional)"
	_content_box.add_child(_description_label)

	_description_edit = LineEdit.new()
	_description_edit.name = "ProfileDescriptionEdit"
	_description_edit.placeholder_text = "Optional summary for teammates and CI"
	_description_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_description_edit)

	_summary_caption = Label.new()
	_summary_caption.text = "PORTABLE SELECTION TO SAVE"
	_content_box.add_child(_summary_caption)

	_summary_panel = PanelContainer.new()
	_summary_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_summary_panel)

	_summary_label = Label.new()
	_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_summary_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_summary_panel.add_child(_summary_label)

	_transient_note_label = Label.new()
	_transient_note_label.text = (
			"Transient filters (Failed only, search) and run results "
			+ "are not saved."
	)
	_transient_note_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_transient_note_label.visible = false
	_content_box.add_child(_transient_note_label)

	_overwrite_panel = PanelContainer.new()
	_overwrite_panel.name = "OverwriteConfirmationPanel"
	_overwrite_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_overwrite_panel.visible = false
	_content_box.add_child(_overwrite_panel)

	_overwrite_box = VBoxContainer.new()
	_overwrite_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_overwrite_panel.add_child(_overwrite_box)

	_overwrite_label = Label.new()
	_overwrite_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_overwrite_box.add_child(_overwrite_label)

	_overwrite_checkbox = CheckBox.new()
	_overwrite_checkbox.name = "OverwriteConfirmCheckBox"
	_overwrite_checkbox.text = "Overwrite existing profile"
	_overwrite_checkbox.toggled.connect(_on_overwrite_toggled)
	_overwrite_box.add_child(_overwrite_checkbox)

	_error_panel = PanelContainer.new()
	_error_panel.name = "SaveProfileErrorPanel"
	_error_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_error_panel.visible = false
	_content_box.add_child(_error_panel)

	_error_label = Label.new()
	_error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error_panel.add_child(_error_label)


func _apply_styling() -> void:
	var content_width: float = float(EditorThemeHelper.scaled_int(440.0, _ui_scale))
	_content_box.custom_minimum_size = Vector2(content_width, 0.0)
	_content_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	var surface: Color = EditorThemeHelper.surface_color(_content_box)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(_content_box)
	var border: Color = EditorThemeHelper.border_color(_content_box)
	var primary_text: Color = EditorThemeHelper.primary_text_color(_content_box)
	var muted_text: Color = EditorThemeHelper.muted_text_color(_content_box)
	var warning_color: Color = EditorThemeHelper.warning_color(_content_box)
	var error_color: Color = EditorThemeHelper.error_color(_content_box)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(_content_box, _ui_scale, 0.90)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(_content_box, _ui_scale, 0.80)
	var code_font: Font = EditorThemeHelper.code_font(_content_box)

	_name_label.add_theme_color_override(&"font_color", primary_text)
	_name_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_description_label.add_theme_color_override(&"font_color", primary_text)
	_description_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_summary_caption.add_theme_color_override(&"font_color", muted_text)
	_summary_caption.add_theme_font_size_override(&"font_size", caption_font_size)
	_summary_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border,
					_ui_scale,
					10.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_summary_label.add_theme_color_override(&"font_color", primary_text)
	_summary_label.add_theme_font_size_override(&"font_size", caption_font_size)
	if code_font != null:
		_summary_label.add_theme_font_override(&"font", code_font)

	_transient_note_label.add_theme_color_override(&"font_color", muted_text)
	_transient_note_label.add_theme_font_size_override(&"font_size", caption_font_size)

	_overwrite_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(warning_color, 0.14),
					warning_color,
					_ui_scale,
					10.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_overwrite_label.add_theme_color_override(&"font_color", warning_color)
	_overwrite_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_overwrite_checkbox.add_theme_color_override(&"font_color", primary_text)
	_overwrite_checkbox.add_theme_font_size_override(&"font_size", compact_font_size)

	_error_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(error_color, 0.16),
					error_color,
					_ui_scale,
					10.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_error_label.add_theme_color_override(&"font_color", error_color)
	_error_label.add_theme_font_size_override(&"font_size", compact_font_size)


func _refresh_validation_state() -> void:
	var candidate_name: String = _name_edit.text
	var name_error: String = ExplorerFilterModel.validate_profile_name(candidate_name)
	var already_exists: bool = name_error.is_empty() and _existing_profile_names.has(candidate_name)
	_overwrite_panel.visible = already_exists
	if already_exists:
		_overwrite_label.text = (
				"Profile '%s' already exists in gdtest.json. Confirm overwrite to replace it."
				% candidate_name
		)
		_overwrite_checkbox.text = "Overwrite existing profile '%s'" % candidate_name
	else:
		_overwrite_checkbox.set_pressed_no_signal(false)

	var ok_button: Button = get_ok_button()
	if ok_button != null:
		var can_save: bool = (
				not _saving
				and _selection_error.is_empty()
				and name_error.is_empty()
				and (not already_exists or _overwrite_checkbox.button_pressed)
		)
		ok_button.disabled = not can_save
		ok_button.tooltip_text = (
				_selection_error if not _selection_error.is_empty()
				else name_error if not name_error.is_empty()
				else "Check overwrite confirmation to replace '%s'." % candidate_name if (
						already_exists
						and not _overwrite_checkbox.button_pressed
				)
				else "Validate and atomically update gdtest.json."
		)


func _on_input_changed(_new_text: String) -> void:
	if _selection_error.is_empty():
		_error_panel.visible = false
	else:
		_error_label.text = _selection_error
		_error_panel.visible = true
	_overwrite_checkbox.set_pressed_no_signal(false)
	_refresh_validation_state()


func _on_overwrite_toggled(_pressed: bool) -> void:
	_refresh_validation_state()


func _on_confirmed() -> void:
	if not _selection_error.is_empty():
		show_error(_selection_error)
		return
	var candidate_name: String = _name_edit.text
	var name_error: String = ExplorerFilterModel.validate_profile_name(candidate_name)
	if not name_error.is_empty():
		show_error(name_error)
		return
	var already_exists: bool = _existing_profile_names.has(candidate_name)
	if already_exists and not _overwrite_checkbox.button_pressed:
		show_error("Confirm overwrite before replacing existing profile '%s'." % candidate_name)
		return
	set_saving(true)
	save_confirmed.emit(
			candidate_name,
			_description_edit.text.strip_edges(),
			already_exists and _overwrite_checkbox.button_pressed
	)


static func _format_portable_summary(p_selection: Dictionary[String, Variant]) -> String:
	var lines: PackedStringArray = PackedStringArray()
	var selectors: Array[Variant] = Framing.array_field(p_selection, "selectors")
	if not selectors.is_empty():
		lines.append("selectors: %s" % ", ".join(_to_strings(selectors)))
	var suites: Array[Variant] = Framing.array_field(p_selection, "suites")
	if not suites.is_empty():
		lines.append("suites: %s" % ", ".join(_to_strings(suites)))
	var suite_ids: Array[Variant] = Framing.array_field(p_selection, "suite_ids")
	if not suite_ids.is_empty():
		lines.append("suite_ids: %s" % ", ".join(_to_strings(suite_ids)))
	var name_filter: String = str(p_selection.get("name", ""))
	if not name_filter.is_empty():
		lines.append("name: %s" % name_filter)
	var tags: Array[Variant] = Framing.array_field(p_selection, "tags")
	if not tags.is_empty():
		lines.append("tags: %s" % ", ".join(_to_strings(tags)))
	var exclude_tags: Array[Variant] = Framing.array_field(p_selection, "exclude_tags")
	if not exclude_tags.is_empty():
		lines.append("exclude_tags: %s" % ", ".join(_to_strings(exclude_tags)))
	var tag_match: String = str(p_selection.get("tag_match", ""))
	if not tag_match.is_empty():
		lines.append("tag_match: %s" % tag_match)
	if lines.is_empty():
		return "All discovered tests (no portable filters active)"
	return "\n".join(lines)


static func _to_strings(p_values: Array[Variant]) -> PackedStringArray:
	var result: PackedStringArray = PackedStringArray()
	for value: Variant in p_values:
		result.append(str(value))
	return result
