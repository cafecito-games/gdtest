## Modal dialog for viewing, rebinding, clearing, and recovering gdtest editor shortcuts.
@tool
extends AcceptDialog

## Emitted when the user captures a new key combination for `command_id`.
signal rebind_requested(command_id: String, key_event: InputEventKey)
## Emitted when the user clears the key binding for `command_id`.
signal clear_requested(command_id: String)
## Emitted when the user resets one command back to its conflict-free default binding.
signal reset_requested(command_id: String)
## Emitted when the user clicks "Reset all defaults".
signal reset_all_requested

## Configurable editor shortcut registry and conflict detection model script.
const EditorShortcutsModel = preload("res://addons/gdtest_editor/editor_shortcuts_model.gd")
## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _shortcuts_model: EditorShortcutsModel
var _capturing_command_id: String = ""

var _root_column: VBoxContainer
var _conflict_banner: PanelContainer
var _conflict_banner_row: HBoxContainer
var _conflict_banner_label: Label
var _reset_all_button: Button
var _capture_hint_label: Label
var _scroll_container: ScrollContainer
var _rows_column: VBoxContainer
var _footer_label: Label


func _init() -> void:
	name = "GDTestShortcutsDialog"
	title = "gdtest Editor Shortcuts"
	ok_button_text = "Close"
	_build_content()


func _notification(p_what: int) -> void:
	if (
			p_what == NOTIFICATION_THEME_CHANGED
			and is_node_ready()
			and not _applying_theme
			and _shortcuts_model != null
	):
		refresh_rows()


func _input(p_event: InputEvent) -> void:
	if not visible or _capturing_command_id.is_empty():
		return
	if not p_event is InputEventKey:
		return
	var key_event: InputEventKey = p_event as InputEventKey
	if not key_event.pressed or key_event.echo:
		return
	var code: Key = (
			key_event.keycode if key_event.keycode != KEY_NONE
			else key_event.physical_keycode
	)
	if _is_modifier_only_key(code):
		return
	set_input_as_handled()
	if code == KEY_ESCAPE:
		_capturing_command_id = ""
		refresh_rows()
		return
	var target_command: String = _capturing_command_id
	_capturing_command_id = ""
	var normalized: InputEventKey = EditorShortcutsModel.clone_key_event(key_event)
	if normalized == null:
		return
	rebind_requested.emit(target_command, normalized)


## Binds the shortcut model and rebuilds all command rows and conflict indicators.
func bind_shortcuts_model(p_model: EditorShortcutsModel, p_scale: float = 1.0) -> void:
	_shortcuts_model = p_model
	_ui_scale = maxf(0.5, p_scale)
	refresh_rows()


## Rebuilds the displayed command rows and conflict recovery banner from the bound model.
func refresh_rows() -> void:
	if _shortcuts_model == null or _applying_theme:
		return
	_applying_theme = true
	var surface: Color = EditorThemeHelper.surface_color(_root_column)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(_root_column)
	var border: Color = EditorThemeHelper.border_color(_root_column)
	var primary_text: Color = EditorThemeHelper.primary_text_color(_root_column)
	var muted_text: Color = EditorThemeHelper.muted_text_color(_root_column)
	var accent: Color = EditorThemeHelper.accent_color(_root_column)
	var warning_color: Color = EditorThemeHelper.warning_color(_root_column)
	var body_size: int = EditorThemeHelper.main_font_size(_root_column, _ui_scale)
	var compact_size: int = EditorThemeHelper.relative_font_size(_root_column, _ui_scale, 0.90)
	var caption_size: int = EditorThemeHelper.relative_font_size(_root_column, _ui_scale, 0.84)

	_root_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	_rows_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)

	var conflict_count: int = _shortcuts_model.get_conflict_count()
	_conflict_banner.visible = conflict_count > 0
	_conflict_banner.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(warning_color, 0.14),
					surface.lerp(warning_color, 0.50),
					_ui_scale,
					10.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_conflict_banner_label.text = (
			"%d shortcut conflict%s detected. Conflicting bindings will not override Godot's "
			+ "built-in shortcuts until rebound or reset."
	) % [conflict_count, "" if conflict_count == 1 else "s"]
	_conflict_banner_label.add_theme_color_override(&"font_color", primary_text)
	_conflict_banner_label.add_theme_font_size_override(&"font_size", compact_size)
	_reset_all_button.add_theme_font_size_override(&"font_size", compact_size)

	_capture_hint_label.visible = not _capturing_command_id.is_empty()
	if _capture_hint_label.visible:
		var entry: Dictionary[String, Variant] = _shortcuts_model.get_command_entry(
				_capturing_command_id
		)
		_capture_hint_label.text = (
				"Press a key combination for '%s' (or press Escape to cancel)..."
				% str(entry.get("label", _capturing_command_id))
		)
		_capture_hint_label.add_theme_color_override(&"font_color", accent)
		_capture_hint_label.add_theme_font_size_override(&"font_size", compact_size)

	for child: Node in _rows_column.get_children():
		_rows_column.remove_child(child)
		child.queue_free()

	var style_tokens: Dictionary[String, Variant] = {
		"surface": surface,
		"rail_surface": rail_surface,
		"border": border,
		"primary_text": primary_text,
		"muted_text": muted_text,
		"accent": accent,
		"warning_color": warning_color,
		"body_size": body_size,
		"compact_size": compact_size,
		"caption_size": caption_size,
	}
	for raw_entry: Variant in _shortcuts_model.get_command_entries():
		_rows_column.add_child(_build_command_row(Framing.to_string_dict(raw_entry), style_tokens))

	_footer_label.add_theme_color_override(&"font_color", muted_text)
	_footer_label.add_theme_font_size_override(&"font_size", caption_size)
	_applying_theme = false


## Shows the shortcuts dialog centered in the active editor viewport.
func popup_shortcuts() -> void:
	_capturing_command_id = ""
	refresh_rows()
	popup_centered(
			Vector2i(
					EditorThemeHelper.scaled_int(680.0, _ui_scale),
					EditorThemeHelper.scaled_int(440.0, _ui_scale)
			)
	)


## Returns whether the conflict summary banner is currently visible (for automated testing).
func is_conflict_banner_visible() -> bool:
	return _conflict_banner.visible


## Returns the conflict banner text for automated testing.
func get_conflict_banner_text() -> String:
	return _conflict_banner_label.text if _conflict_banner.visible else ""


## Returns the `Reset all defaults` button for automated testing.
func get_reset_all_button() -> Button:
	return _reset_all_button


func _build_content() -> void:
	_root_column = VBoxContainer.new()
	_root_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root_column.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_root_column)

	_conflict_banner = PanelContainer.new()
	_conflict_banner.name = "ShortcutConflictBanner"
	_conflict_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_conflict_banner.visible = false
	_root_column.add_child(_conflict_banner)

	_conflict_banner_row = HBoxContainer.new()
	_conflict_banner_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_conflict_banner.add_child(_conflict_banner_row)

	_conflict_banner_label = Label.new()
	_conflict_banner_label.name = "ShortcutConflictBannerLabel"
	_conflict_banner_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_conflict_banner_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_conflict_banner_row.add_child(_conflict_banner_label)

	_reset_all_button = Button.new()
	_reset_all_button.name = "ResetAllShortcutsButton"
	_reset_all_button.text = "Reset all defaults"
	_reset_all_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_reset_all_button.pressed.connect(_on_reset_all_pressed)
	_conflict_banner_row.add_child(_reset_all_button)

	_capture_hint_label = Label.new()
	_capture_hint_label.name = "CaptureHintLabel"
	_capture_hint_label.visible = false
	_capture_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_root_column.add_child(_capture_hint_label)

	_scroll_container = ScrollContainer.new()
	_scroll_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll_container.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_root_column.add_child(_scroll_container)

	_rows_column = VBoxContainer.new()
	_rows_column.name = "ShortcutRowsColumn"
	_rows_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll_container.add_child(_rows_column)

	_footer_label = Label.new()
	_footer_label.name = "ShortcutsFooterLabel"
	_footer_label.text = (
			"Shortcuts are stored locally in Godot EditorSettings "
			+ "(gdtest/shortcuts/*) and never modify gdtest.json."
	)
	_footer_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_root_column.add_child(_footer_label)


func _build_command_row(
		p_entry: Dictionary[String, Variant],
		p_tokens: Dictionary[String, Variant]
) -> PanelContainer:
	var surface: Color = p_tokens["surface"] as Color
	var rail_surface: Color = p_tokens["rail_surface"] as Color
	var border: Color = p_tokens["border"] as Color
	var primary_text: Color = p_tokens["primary_text"] as Color
	var muted_text: Color = p_tokens["muted_text"] as Color
	var accent: Color = p_tokens["accent"] as Color
	var warning_color: Color = p_tokens["warning_color"] as Color
	var body_size: int = int(p_tokens["body_size"])
	var compact_size: int = int(p_tokens["compact_size"])
	var caption_size: int = int(p_tokens["caption_size"])
	var command_id: String = str(p_entry.get("command_id", ""))
	var conflicts: Array[Variant] = Framing.array_field(p_entry, "conflicts")
	var has_conflict: bool = not conflicts.is_empty()
	var is_capturing: bool = command_id == _capturing_command_id

	var card: PanelContainer = PanelContainer.new()
	card.name = "ShortcutRow_%s" % command_id
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(warning_color, 0.08) if has_conflict else rail_surface,
					surface.lerp(warning_color, 0.55) if has_conflict else border,
					_ui_scale,
					10.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)

	var card_column: VBoxContainer = VBoxContainer.new()
	card_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(4.0, _ui_scale)
	)
	card.add_child(card_column)

	var top_row: HBoxContainer = HBoxContainer.new()
	top_row.add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(8.0, _ui_scale))
	card_column.add_child(top_row)

	var info_box: VBoxContainer = VBoxContainer.new()
	info_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_row.add_child(info_box)

	var title_label: Label = Label.new()
	title_label.text = str(p_entry.get("label", command_id))
	title_label.add_theme_color_override(&"font_color", primary_text)
	title_label.add_theme_font_size_override(&"font_size", body_size)
	info_box.add_child(title_label)

	var description_label: Label = Label.new()
	description_label.text = str(p_entry.get("description", ""))
	description_label.add_theme_color_override(&"font_color", muted_text)
	description_label.add_theme_font_size_override(&"font_size", caption_size)
	description_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	info_box.add_child(description_label)

	var binding_pill: PanelContainer = PanelContainer.new()
	binding_pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	binding_pill.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(
					surface.lerp(accent, 0.16) if is_capturing else surface,
					accent if is_capturing else warning_color if has_conflict else border,
					_ui_scale
			)
	)
	top_row.add_child(binding_pill)

	var binding_label: Label = Label.new()
	binding_label.text = "Press keys..." if is_capturing else str(
			p_entry.get("binding_label", "Unbound")
	)
	binding_label.add_theme_color_override(
			&"font_color",
			accent if is_capturing else warning_color if has_conflict else primary_text
	)
	binding_label.add_theme_font_size_override(&"font_size", caption_size)
	var monospace_font: Font = EditorThemeHelper.code_font(_root_column)
	if monospace_font != null:
		binding_label.add_theme_font_override(&"font", monospace_font)
	binding_pill.add_child(binding_label)

	var rebind_button: Button = Button.new()
	rebind_button.text = "Cancel" if is_capturing else "Rebind"
	rebind_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	rebind_button.add_theme_font_size_override(&"font_size", compact_size)
	rebind_button.pressed.connect(_on_rebind_button_pressed.bind(command_id))
	top_row.add_child(rebind_button)

	var clear_button: Button = Button.new()
	clear_button.text = "Clear"
	clear_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	clear_button.add_theme_font_size_override(&"font_size", compact_size)
	clear_button.pressed.connect(_on_clear_button_pressed.bind(command_id))
	top_row.add_child(clear_button)

	var reset_button: Button = Button.new()
	reset_button.text = "Reset"
	reset_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	reset_button.add_theme_font_size_override(&"font_size", compact_size)
	reset_button.pressed.connect(_on_reset_button_pressed.bind(command_id))
	top_row.add_child(reset_button)

	if has_conflict:
		var conflict_names: PackedStringArray = PackedStringArray()
		for item_variant: Variant in conflicts:
			if typeof(item_variant) == TYPE_DICTIONARY:
				conflict_names.append(str(Framing.to_string_dict(item_variant).get("label", "")))
		var conflict_label: Label = Label.new()
		conflict_label.text = "Conflict with: %s — click Rebind or Reset to recover." % ", ".join(
				conflict_names
		)
		conflict_label.add_theme_color_override(&"font_color", warning_color)
		conflict_label.add_theme_font_size_override(&"font_size", caption_size)
		conflict_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		card_column.add_child(conflict_label)

	return card


func _on_rebind_button_pressed(p_command_id: String) -> void:
	_capturing_command_id = "" if _capturing_command_id == p_command_id else p_command_id
	refresh_rows()


func _on_clear_button_pressed(p_command_id: String) -> void:
	_capturing_command_id = ""
	clear_requested.emit(p_command_id)


func _on_reset_button_pressed(p_command_id: String) -> void:
	_capturing_command_id = ""
	reset_requested.emit(p_command_id)


func _on_reset_all_pressed() -> void:
	_capturing_command_id = ""
	reset_all_requested.emit()


static func _is_modifier_only_key(p_keycode: Key) -> bool:
	return (
			p_keycode == KEY_NONE
			or p_keycode == KEY_SHIFT
			or p_keycode == KEY_CTRL
			or p_keycode == KEY_ALT
			or p_keycode == KEY_META
			or p_keycode == KEY_CAPSLOCK
	)
