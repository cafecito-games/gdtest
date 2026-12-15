## Settings subtoolbar displaying active ownership title, status badge, Revert, and Apply actions.
@tool
extends HBoxContainer

## Emitted when the user clicks Revert to discard unsaved draft changes without writing to disk.
signal revert_requested
## Emitted when the user clicks Apply to submit the minimal validated patch to `gdtest.json`.
signal apply_requested

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure Settings state, provenance, and minimal-patch model script.
const SettingsModel = preload("res://addons/gdtest_editor/settings_model.gd")

var _ui_scale: float = 1.0
var _has_applied_theme: bool = false
var _styled_badge_tone: String = ""

var _title_label: Label
var _slash_label: Label
var _target_label: Label
var _status_badge_panel: PanelContainer
var _status_badge_label: Label
var _spacer: Control
var _revert_button: Button
var _apply_button: Button


func _init() -> void:
	name = "SettingsActionBar"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	clip_contents = true
	_build_layout()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_RESIZED and is_node_ready():
		_update_responsive_layout()


## Synchronizes title, ownership subtitle, status badge, and Revert/Apply states from view model.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	if p_view_model == null:
		return
	var settings_model: SettingsModel = p_view_model.settings_model
	var active_scope: int = settings_model.active_scope
	var is_project_scope: bool = active_scope == SettingsModel.OwnershipScope.PROJECT
	match active_scope:
		SettingsModel.OwnershipScope.USER:
			_title_label.text = "User settings"
			_target_label.text = "read-only"
		SettingsModel.OwnershipScope.EDITOR:
			_title_label.text = "Editor preferences"
			_target_label.text = "local layout"
		_:
			_title_label.text = "Project settings"
			_target_label.text = "gdtest.json"

	var badge_info: Dictionary[String, String] = _resolve_status_badge(p_view_model, settings_model)
	var badge_text: String = badge_info["text"]
	var badge_tone: String = badge_info["tone"]
	_status_badge_panel.visible = not badge_text.is_empty()
	_status_badge_label.text = badge_text
	if _has_applied_theme and badge_tone != _styled_badge_tone:
		_apply_badge_style(badge_tone)

	_revert_button.visible = is_project_scope
	_apply_button.visible = is_project_scope
	if is_project_scope:
		var has_changes: bool = settings_model.has_unsaved_changes()
		var can_revert: bool = (
				not settings_model.applying
				and (
						has_changes
						or settings_model.revision_conflict
						or not settings_model.apply_error.is_empty()
				)
		)
		_revert_button.disabled = not can_revert
		_revert_button.tooltip_text = (
				"Discard unsaved draft edits without writing to disk." if can_revert
				else "No unsaved project edits to revert."
		)

		var can_apply: bool = settings_model.can_apply(
				p_view_model.cli_ready,
				p_view_model.is_runtime_healthy()
		)
		_apply_button.text = "Applying..." if settings_model.applying else "Apply"
		_apply_button.disabled = not can_apply
		_apply_button.tooltip_text = (
				"Atomically apply the minimal validated patch to gdtest.json." if can_apply
				else settings_model.apply_disabled_reason(
						p_view_model.cli_ready,
						p_view_model.is_runtime_healthy()
				)
		)


## Refreshes typography, colors, styles, and scale-aware control sizing.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var body_font_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var compact_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_font_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))
	var bold_font: Font = EditorThemeHelper.bold_font(self)

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(8.0, _ui_scale))
	_title_label.add_theme_color_override(&"font_color", primary_text)
	_title_label.add_theme_font_size_override(&"font_size", body_font_size)
	if bold_font != null:
		_title_label.add_theme_font_override(&"font", bold_font)
	_slash_label.add_theme_color_override(&"font_color", muted_text)
	_slash_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_target_label.add_theme_color_override(&"font_color", muted_text)
	_target_label.add_theme_font_size_override(&"font_size", compact_font_size)
	_status_badge_label.add_theme_font_size_override(&"font_size", caption_font_size)

	_revert_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, false, 10.0)
	)
	_revert_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 10.0)
	)
	_revert_button.add_theme_stylebox_override(
			&"pressed",
			EditorThemeHelper.make_flat_button_style(self, _ui_scale, true, 10.0)
	)
	_revert_button.add_theme_color_override(&"font_color", primary_text)
	_revert_button.add_theme_color_override(&"font_disabled_color", muted_text)
	_revert_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_revert_button.custom_minimum_size = Vector2(0.0, button_height)

	var apply_foreground: Color = EditorThemeHelper.primary_button_foreground(self)
	_apply_button.add_theme_stylebox_override(
			&"normal",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, false, false)
	)
	_apply_button.add_theme_stylebox_override(
			&"hover",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, true, false)
	)
	_apply_button.add_theme_stylebox_override(
			&"pressed",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, true, false)
	)
	_apply_button.add_theme_stylebox_override(
			&"disabled",
			EditorThemeHelper.make_primary_button_style(self, _ui_scale, false, true)
	)
	_apply_button.add_theme_color_override(&"font_color", apply_foreground)
	_apply_button.add_theme_color_override(&"font_hover_color", apply_foreground)
	_apply_button.add_theme_color_override(&"font_pressed_color", apply_foreground)
	_apply_button.add_theme_color_override(&"font_disabled_color", muted_text)
	_apply_button.add_theme_font_size_override(&"font_size", compact_font_size)
	_apply_button.custom_minimum_size = Vector2(0.0, button_height)

	_apply_badge_style(_styled_badge_tone if not _styled_badge_tone.is_empty() else "muted")
	_has_applied_theme = true
	_update_responsive_layout()


## Returns the Revert button for automated verification.
func get_revert_button() -> Button:
	return _revert_button


## Returns the primary Apply button for automated verification.
func get_apply_button() -> Button:
	return _apply_button


## Returns the status badge text currently rendered in the subheader bar.
func get_status_badge_text() -> String:
	return _status_badge_label.text if _status_badge_panel.visible else ""


func _build_layout() -> void:
	_title_label = Label.new()
	_title_label.name = "SettingsTitleLabel"
	_title_label.text = "Project settings"
	_title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(_title_label)

	_slash_label = Label.new()
	_slash_label.text = "/"
	add_child(_slash_label)

	_target_label = Label.new()
	_target_label.name = "SettingsTargetLabel"
	_target_label.text = "gdtest.json"
	_target_label.clip_text = true
	_target_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(_target_label)

	_status_badge_panel = PanelContainer.new()
	_status_badge_panel.name = "SettingsStatusBadge"
	_status_badge_panel.visible = false
	add_child(_status_badge_panel)

	_status_badge_label = Label.new()
	_status_badge_panel.add_child(_status_badge_label)

	_spacer = Control.new()
	_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_spacer)

	_revert_button = Button.new()
	_revert_button.name = "SettingsRevertButton"
	_revert_button.text = "Revert"
	_revert_button.disabled = true
	_revert_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_revert_button.focus_mode = Control.FOCUS_ALL
	_revert_button.pressed.connect(_on_revert_pressed)
	add_child(_revert_button)

	_apply_button = Button.new()
	_apply_button.name = "SettingsApplyButton"
	_apply_button.text = "Apply"
	_apply_button.disabled = true
	_apply_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_apply_button.focus_mode = Control.FOCUS_ALL
	_apply_button.pressed.connect(_on_apply_pressed)
	add_child(_apply_button)
	_update_responsive_layout()


func _update_responsive_layout() -> void:
	if _title_label == null or _apply_button == null:
		return
	var compact_threshold: float = float(EditorThemeHelper.scaled_int(480.0, _ui_scale))
	var compact_bar: bool = size.x <= 0.0 or size.x < compact_threshold
	var overrun_mode: TextServer.OverrunBehavior = (
			TextServer.OVERRUN_TRIM_ELLIPSIS if compact_bar
			else TextServer.OVERRUN_NO_TRIMMING
	)
	_title_label.clip_text = compact_bar
	_title_label.text_overrun_behavior = overrun_mode
	_title_label.size_flags_horizontal = (
			Control.SIZE_EXPAND_FILL if compact_bar
			else Control.SIZE_SHRINK_BEGIN
	)
	_slash_label.visible = not compact_bar
	_target_label.visible = not compact_bar
	_target_label.clip_text = compact_bar
	_target_label.text_overrun_behavior = overrun_mode
	_target_label.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_spacer.visible = not compact_bar
	for action_button: Button in [_revert_button, _apply_button]:
		action_button.clip_text = compact_bar
		action_button.text_overrun_behavior = overrun_mode
		action_button.size_flags_horizontal = (
				Control.SIZE_EXPAND_FILL if compact_bar
				else Control.SIZE_SHRINK_END
		)


func _apply_badge_style(p_tone: String) -> void:
	_styled_badge_tone = p_tone
	var surface: Color = EditorThemeHelper.surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var muted: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var warning: Color = EditorThemeHelper.warning_color(self)
	var error: Color = EditorThemeHelper.error_color(self)
	var success: Color = EditorThemeHelper.success_color(self)

	var foreground: Color = muted
	var background: Color = surface.lerp(border, 0.20)
	var outline: Color = border
	match p_tone:
		"accent":
			foreground = accent
			background = surface.lerp(accent, 0.16)
			outline = surface.lerp(accent, 0.50)
		"warning":
			foreground = warning
			background = surface.lerp(warning, 0.16)
			outline = surface.lerp(warning, 0.55)
		"error":
			foreground = error
			background = surface.lerp(error, 0.16)
			outline = surface.lerp(error, 0.55)
		"success":
			foreground = success
			background = surface.lerp(success, 0.16)
			outline = surface.lerp(success, 0.50)
	_status_badge_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(background, outline, _ui_scale)
	)
	_status_badge_label.add_theme_color_override(&"font_color", foreground)


func _resolve_status_badge(
		p_view_model: EditorViewModel,
		p_settings_model: SettingsModel
) -> Dictionary[String, String]:
	var badge_text: String = ""
	var badge_tone: String = "muted"
	if p_settings_model.active_scope == SettingsModel.OwnershipScope.USER:
		badge_text = "Read-only"
	elif p_settings_model.active_scope == SettingsModel.OwnershipScope.EDITOR:
		badge_text = "Local only"
	elif p_settings_model.revision_conflict:
		badge_text = "Revision conflict"
		badge_tone = "error"
	elif not p_settings_model.disk_load_error.is_empty():
		badge_text = "Malformed file"
		badge_tone = "error"
	elif not p_view_model.cli_ready:
		badge_text = "Validator unavailable"
		badge_tone = "warning"
	elif p_settings_model.applying:
		badge_text = "Applying..."
		badge_tone = "accent"
	elif p_settings_model.validating:
		badge_text = "Validating..."
		badge_tone = "accent"
	elif p_settings_model.has_unsaved_changes():
		var is_invalid: bool = (
				not p_settings_model.get_all_field_errors().is_empty()
				or not p_settings_model.validation_valid
		)
		badge_text = "Invalid draft" if is_invalid else "Unsaved changes"
		badge_tone = "error" if is_invalid else "warning"
	elif p_settings_model.loading:
		badge_text = "Loading..."
	elif p_settings_model.has_loaded and not p_settings_model.project_file_exists:
		badge_text = "Defaults only"
	elif (
			p_settings_model.status_notice_is_success
			and not p_settings_model.status_notice.is_empty()
	):
		badge_text = "Saved"
		badge_tone = "success"
	var result: Dictionary[String, String] = { "text": badge_text, "tone": badge_tone }
	return result


func _on_revert_pressed() -> void:
	revert_requested.emit()


func _on_apply_pressed() -> void:
	apply_requested.emit()
