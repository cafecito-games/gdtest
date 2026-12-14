## Native Godot 4.7 prompt shown before running tests when open editor files are unsaved.
@tool
extends ConfirmationDialog

## Emitted once the user selects one of the three explicit choices.
signal choice_selected(choice: int)

## Explicit user decisions offered when unsaved editor buffers exist.
enum Choice { SAVE_AND_RUN, RUN_SAVED_VERSION, CANCEL }

## Custom AcceptDialog action identifier for running without saving.
const ACTION_RUN_SAVED: String = "run_saved_version"

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")

const _MAX_LISTED_FILES: int = 8

var _ui_scale: float = 1.0
var _content_box: VBoxContainer
var _intro_label: Label
var _files_panel: PanelContainer
var _files_label: Label
var _footer_label: Label
var _run_saved_button: Button
var _unsaved_files: PackedStringArray = PackedStringArray()


func _init() -> void:
	name = "GDTestUnsavedChangesDialog"
	title = "Unsaved Changes"
	ok_button_text = "Save and run"
	cancel_button_text = "Cancel"
	dialog_hide_on_ok = true
	_run_saved_button = add_button("Run saved version", true, ACTION_RUN_SAVED)
	_build_content()
	confirmed.connect(_on_confirmed)
	canceled.connect(_on_canceled)
	custom_action.connect(_on_custom_action)


## Populates the dialog with the current unsaved file list and applies theme styling.
func configure_unsaved_files(p_files: PackedStringArray, p_scale: float = 1.0) -> void:
	_unsaved_files = p_files.duplicate()
	_ui_scale = maxf(0.5, p_scale)
	var lines: PackedStringArray = PackedStringArray()
	var display_count: int = mini(_unsaved_files.size(), _MAX_LISTED_FILES)
	for index: int in range(display_count):
		lines.append("•  %s" % _unsaved_files[index])
	if _unsaved_files.size() > _MAX_LISTED_FILES:
		lines.append("… and %d more unsaved file(s)" % (_unsaved_files.size() - _MAX_LISTED_FILES))
	_files_label.text = "\n".join(lines)
	_apply_styling()


## Returns the configured unsaved file paths currently shown by the dialog.
func get_unsaved_files() -> PackedStringArray:
	return _unsaved_files.duplicate()


## Returns the `Run saved version` custom action button for accessibility and harness tests.
func get_run_saved_button() -> Button:
	return _run_saved_button


## Opens the dialog centered with scale-appropriate minimum width and auto-fitted height.
func popup_prompt() -> void:
	var content_width: int = EditorThemeHelper.scaled_int(460.0, _ui_scale)
	_content_box.custom_minimum_size = Vector2(float(content_width), 0.0)
	var width: int = EditorThemeHelper.scaled_int(500.0, _ui_scale)
	min_size = Vector2i(width, 0)
	reset_size()
	popup_centered(Vector2i(width, 0))


## Programmatically invokes one of the three choices (used by automated harness tests).
func select_choice(p_choice: int) -> void:
	hide()
	choice_selected.emit(p_choice)


func _build_content() -> void:
	_content_box = VBoxContainer.new()
	_content_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	add_child(_content_box)

	_intro_label = Label.new()
	_intro_label.name = "UnsavedIntroLabel"
	_intro_label.text = (
			"gdtest runs saved files on disk. The following open files have unsaved "
			+ "changes in the editor:"
	)
	_intro_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_intro_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_intro_label)

	_files_panel = PanelContainer.new()
	_files_panel.name = "UnsavedFilesPanel"
	_files_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_files_panel)

	_files_label = Label.new()
	_files_label.name = "UnsavedFilesListLabel"
	_files_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_files_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_files_panel.add_child(_files_label)

	_footer_label = Label.new()
	_footer_label.name = "UnsavedFooterLabel"
	_footer_label.text = (
			"Choose Save and run to save open files first, Run saved version to test the "
			+ "last saved files on disk without saving, or Cancel."
	)
	_footer_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_footer_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_footer_label)


func _apply_styling() -> void:
	var content_width: float = float(EditorThemeHelper.scaled_int(460.0, _ui_scale))
	_content_box.custom_minimum_size = Vector2(content_width, 0.0)
	_intro_label.custom_minimum_size = Vector2(content_width, 0.0)
	_files_label.custom_minimum_size = Vector2(
			maxf(120.0, content_width - float(EditorThemeHelper.scaled_int(28.0, _ui_scale))),
			0.0
	)
	_footer_label.custom_minimum_size = Vector2(content_width, 0.0)
	_content_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(_content_box)
	var border: Color = EditorThemeHelper.border_color(_content_box)
	_files_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border,
					_ui_scale,
					12.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	var primary_text: Color = EditorThemeHelper.primary_text_color(_content_box)
	var muted_text: Color = EditorThemeHelper.muted_text_color(_content_box)
	var body_font_size: int = EditorThemeHelper.main_font_size(_content_box, _ui_scale)
	var detail_font_size: int = EditorThemeHelper.relative_font_size(_content_box, _ui_scale, 0.92)
	_intro_label.add_theme_color_override(&"font_color", primary_text)
	_intro_label.add_theme_font_size_override(&"font_size", body_font_size)
	_files_label.add_theme_color_override(&"font_color", primary_text)
	_files_label.add_theme_font_size_override(&"font_size", detail_font_size)
	_footer_label.add_theme_color_override(&"font_color", muted_text)
	_footer_label.add_theme_font_size_override(&"font_size", detail_font_size)


func _on_confirmed() -> void:
	choice_selected.emit(Choice.SAVE_AND_RUN)


func _on_canceled() -> void:
	choice_selected.emit(Choice.CANCEL)


func _on_custom_action(p_action: StringName) -> void:
	if str(p_action) == ACTION_RUN_SAVED:
		hide()
		choice_selected.emit(Choice.RUN_SAVED_VERSION)
