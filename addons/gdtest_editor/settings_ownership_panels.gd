## Read-only User configuration and local Editor preferences panels for the Settings view.
@tool
extends VBoxContainer

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure Settings state, provenance, and minimal-patch model script.
const SettingsModel = preload("res://addons/gdtest_editor/settings_model.gd")

const _USER_FIELD_LABELS: Dictionary[String, String] = {
	"max_workers": "Global max workers",
	"memory_budget_mb": "Memory budget (MB · 0 = unlimited)",
	"worker_max_age": "Worker max age",
	"log_level": "Daemon log level",
	"godot": "Default Godot executable",
	"cache_max_age": "Cache artifact max age",
	"cache_manifest_max_age": "Cache manifest max age",
	"cache_max_bytes": "Cache max size",
}


## Typed widget references for one read-only user configuration row.
class _UserRow extends RefCounted:
	var row: HBoxContainer
	var left_column: VBoxContainer
	var name_label: Label
	var key_label: Label
	var value_label: Label
	var badge_panel: PanelContainer
	var badge_label: Label
	var is_user_source: bool = false


var _ui_scale: float = 1.0
var _user_file_exists: bool = false
var _user_container: VBoxContainer
var _user_heading: Label
var _user_caption: Label
var _user_path_panel: PanelContainer
var _user_path_box: VBoxContainer
var _user_path_header: HBoxContainer
var _user_path_title: Label
var _user_exists_panel: PanelContainer
var _user_exists_label: Label
var _user_path_value: Label
var _user_guidance_label: Label
var _user_table_panel: PanelContainer
var _user_rows_box: VBoxContainer
var _user_row_widgets: Dictionary[String, _UserRow] = {}

var _editor_container: VBoxContainer
var _editor_heading: Label
var _editor_caption: Label
var _editor_table_panel: PanelContainer
var _editor_rows_box: VBoxContainer
var _editor_row_values: Dictionary[String, Label] = {}
var _editor_run_flags_panel: PanelContainer
var _editor_run_flags_label: Label


func _init() -> void:
	name = "SettingsOwnershipPanels"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_build_layout()


## Synchronizes User read-only settings or Editor local preferences with the view model.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	if p_view_model == null:
		return
	var settings_model: SettingsModel = p_view_model.settings_model
	var active_scope: int = settings_model.active_scope
	_user_container.visible = active_scope == SettingsModel.OwnershipScope.USER
	_editor_container.visible = active_scope == SettingsModel.OwnershipScope.EDITOR
	if _user_container.visible:
		_bind_user_panel(settings_model)
	elif _editor_container.visible:
		_bind_editor_panel(p_view_model)


## Refreshes typography, colors, borders, and scale-aware spacing on both panels.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	var surface: Color = EditorThemeHelper.surface_color(self)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var heading_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.35)
	var body_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var bold_font: Font = EditorThemeHelper.bold_font(self)
	var code_font: Font = EditorThemeHelper.code_font(self)

	_user_container.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(14.0, _ui_scale)
	)
	_editor_container.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(14.0, _ui_scale)
	)
	for heading: Label in [_user_heading, _editor_heading]:
		heading.add_theme_color_override(&"font_color", primary_text)
		heading.add_theme_font_size_override(&"font_size", heading_size)
		if bold_font != null:
			heading.add_theme_font_override(&"font", bold_font)
	for caption: Label in [_user_caption, _editor_caption]:
		caption.add_theme_color_override(&"font_color", muted_text)
		caption.add_theme_font_size_override(&"font_size", compact_size)

	var card_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			rail_surface,
			border,
			_ui_scale,
			14.0,
			12.0,
			0.0,
			1.0,
			5.0
	)
	_user_path_panel.add_theme_stylebox_override(&"panel", card_style)
	_user_table_panel.add_theme_stylebox_override(&"panel", card_style)
	_editor_table_panel.add_theme_stylebox_override(&"panel", card_style)
	_editor_run_flags_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(accent, 0.08),
					surface.lerp(accent, 0.35),
					_ui_scale,
					14.0,
					10.0,
					0.0,
					1.0,
					5.0
			)
	)

	_user_path_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	_user_path_header.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(8.0, _ui_scale)
	)
	_user_path_title.add_theme_color_override(&"font_color", muted_text)
	_user_path_title.add_theme_font_size_override(&"font_size", caption_size)
	_user_exists_label.add_theme_font_size_override(&"font_size", caption_size)
	_apply_user_exists_badge_style()
	_user_path_value.add_theme_color_override(&"font_color", primary_text)
	_user_path_value.add_theme_font_size_override(&"font_size", compact_size)
	if code_font != null:
		_user_path_value.add_theme_font_override(&"font", code_font)
	_user_guidance_label.add_theme_color_override(&"font_color", muted_text)
	_user_guidance_label.add_theme_font_size_override(&"font_size", caption_size)

	_user_rows_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	var row_gap: int = EditorThemeHelper.scaled_int(12.0, _ui_scale)
	var label_gap: int = EditorThemeHelper.scaled_int(2.0, _ui_scale)
	for user_key: String in _user_row_widgets.keys():
		var widgets: _UserRow = _user_row_widgets[user_key]
		widgets.row.add_theme_constant_override(&"separation", row_gap)
		widgets.left_column.add_theme_constant_override(&"separation", label_gap)
		widgets.name_label.add_theme_color_override(&"font_color", primary_text)
		widgets.name_label.add_theme_font_size_override(&"font_size", compact_size)
		widgets.key_label.add_theme_color_override(&"font_color", muted_text)
		widgets.key_label.add_theme_font_size_override(&"font_size", caption_size)
		if code_font != null:
			widgets.key_label.add_theme_font_override(&"font", code_font)
			widgets.value_label.add_theme_font_override(&"font", code_font)
		widgets.value_label.add_theme_color_override(&"font_color", primary_text)
		widgets.value_label.add_theme_font_size_override(&"font_size", compact_size)
		widgets.badge_label.add_theme_font_size_override(&"font_size", caption_size)
		_apply_user_row_badge_style(widgets)

	_editor_rows_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)
	for child: Node in _editor_rows_box.get_children():
		if child is HBoxContainer:
			var row: HBoxContainer = child as HBoxContainer
			if row.get_child_count() >= 2:
				var left_label: Label = row.get_child(0) as Label
				var right_label: Label = row.get_child(1) as Label
				left_label.add_theme_color_override(&"font_color", muted_text)
				left_label.add_theme_font_size_override(&"font_size", body_size)
				right_label.add_theme_color_override(&"font_color", primary_text)
				right_label.add_theme_font_size_override(&"font_size", compact_size)
				if code_font != null:
					right_label.add_theme_font_override(&"font", code_font)
	_editor_run_flags_label.add_theme_color_override(&"font_color", primary_text)
	_editor_run_flags_label.add_theme_font_size_override(&"font_size", compact_size)


## Returns the displayed user config path text for automated verification.
func get_user_path_text() -> String:
	return _user_path_value.text


## Returns the displayed value text for a read-only user config key.
func get_user_value_text(p_user_key: String) -> String:
	if not _user_row_widgets.has(p_user_key):
		return ""
	return _user_row_widgets[p_user_key].value_label.text


## Returns whether the read-only User settings panel is currently visible.
func is_user_panel_visible() -> bool:
	return _user_container.visible


## Returns whether the local Editor preferences panel is currently visible.
func is_editor_panel_visible() -> bool:
	return _editor_container.visible


func _build_layout() -> void:
	_build_user_panel()
	_build_editor_panel()


func _build_user_panel() -> void:
	_user_container = VBoxContainer.new()
	_user_container.name = "UserSettingsReadOnlyPanel"
	_user_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_user_container.visible = false
	add_child(_user_container)

	_user_heading = Label.new()
	_user_heading.text = "User settings (read-only)"
	_user_container.add_child(_user_heading)

	_user_caption = Label.new()
	_user_caption.text = (
			"Machine-wide daemon worker caps, cache retention limits, and default Godot "
			+ "executable. Projects may request fewer resources but cannot widen these bounds."
	)
	_user_caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_user_container.add_child(_user_caption)

	_user_path_panel = PanelContainer.new()
	_user_path_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_user_container.add_child(_user_path_panel)

	_user_path_box = VBoxContainer.new()
	_user_path_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_user_path_panel.add_child(_user_path_box)

	_user_path_header = HBoxContainer.new()
	_user_path_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_user_path_box.add_child(_user_path_header)

	_user_path_title = Label.new()
	_user_path_title.text = "USER CONFIGURATION FILE"
	_user_path_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_user_path_header.add_child(_user_path_title)

	_user_exists_panel = PanelContainer.new()
	_user_path_header.add_child(_user_exists_panel)

	_user_exists_label = Label.new()
	_user_exists_label.text = "Using defaults"
	_user_exists_panel.add_child(_user_exists_label)

	_user_path_value = Label.new()
	_user_path_value.name = "UserConfigPathLabel"
	_user_path_value.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_user_path_box.add_child(_user_path_value)

	_user_guidance_label = Label.new()
	_user_guidance_label.text = (
			"Edit this file manually outside the editor to adjust user-global bounds. "
			+ "This panel never modifies user configuration or clears the analysis cache."
	)
	_user_guidance_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_user_path_box.add_child(_user_guidance_label)

	_user_table_panel = PanelContainer.new()
	_user_table_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_user_container.add_child(_user_table_panel)

	_user_rows_box = VBoxContainer.new()
	_user_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_user_table_panel.add_child(_user_rows_box)

	for user_key: String in SettingsModel.CANONICAL_USER_KEYS:
		if not _user_row_widgets.is_empty():
			var divider: HSeparator = HSeparator.new()
			_user_rows_box.add_child(divider)
		var row: HBoxContainer = HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var left_column: VBoxContainer = VBoxContainer.new()
		left_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(left_column)

		var name_label: Label = Label.new()
		name_label.text = str(_USER_FIELD_LABELS.get(user_key, user_key))
		left_column.add_child(name_label)

		var key_label: Label = Label.new()
		key_label.text = user_key
		left_column.add_child(key_label)

		var value_label: Label = Label.new()
		value_label.name = "UserValue_%s" % user_key
		value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		value_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(value_label)

		var badge_panel: PanelContainer = PanelContainer.new()
		badge_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(badge_panel)

		var badge_label: Label = Label.new()
		badge_label.text = "Default"
		badge_panel.add_child(badge_label)

		_user_rows_box.add_child(row)
		var row_widgets: _UserRow = _UserRow.new()
		row_widgets.row = row
		row_widgets.left_column = left_column
		row_widgets.name_label = name_label
		row_widgets.key_label = key_label
		row_widgets.value_label = value_label
		row_widgets.badge_panel = badge_panel
		row_widgets.badge_label = badge_label
		_user_row_widgets[user_key] = row_widgets


func _build_editor_panel() -> void:
	_editor_container = VBoxContainer.new()
	_editor_container.name = "EditorLocalPreferencesPanel"
	_editor_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_editor_container.visible = false
	add_child(_editor_container)

	_editor_heading = Label.new()
	_editor_heading.text = "Editor preferences (local)"
	_editor_container.add_child(_editor_heading)

	_editor_caption = Label.new()
	_editor_caption.text = (
			"Stored locally in Godot's per-project editor window layout. "
			+ "Editor preferences are never written to gdtest.json."
	)
	_editor_caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_editor_container.add_child(_editor_caption)

	_editor_table_panel = PanelContainer.new()
	_editor_table_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_editor_container.add_child(_editor_table_panel)

	_editor_rows_box = VBoxContainer.new()
	_editor_rows_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_editor_table_panel.add_child(_editor_rows_box)

	var preference_keys: PackedStringArray = PackedStringArray(
			[
				"layout_mode",
				"active_view",
				"selected_profile_name",
				"split_offsets",
				"watch_preferences",
			]
	)
	var preference_labels: PackedStringArray = PackedStringArray(
			[
				"Dock layout mode",
				"Active expanded workspace tab",
				"Selected Explorer profile",
				"Saved split divider offsets",
				"Watch & live rerun preferences",
			]
	)
	for index: int in range(preference_keys.size()):
		var key_name: String = preference_keys[index]
		var display_label: String = preference_labels[index]
		var row: HBoxContainer = HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var title: Label = Label.new()
		title.text = display_label
		title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(title)
		var value: Label = Label.new()
		value.name = "EditorPreference_%s" % key_name
		value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		row.add_child(value)
		_editor_rows_box.add_child(row)
		_editor_row_values[key_name] = value

	_editor_run_flags_panel = PanelContainer.new()
	_editor_run_flags_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_editor_container.add_child(_editor_run_flags_panel)

	_editor_run_flags_label = Label.new()
	_editor_run_flags_label.text = (
			"Run-only flags (isolation, fail-on-skip/todo/void, and benchmark sample counts) "
			+ "belong to their respective run controls and are not saved in gdtest.json."
	)
	_editor_run_flags_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_editor_run_flags_panel.add_child(_editor_run_flags_label)


func _bind_user_panel(p_settings_model: SettingsModel) -> void:
	_user_path_value.text = (
			p_settings_model.user_config_path_hint if not p_settings_model.user_config_path_hint.is_empty()
			else "~/.config/gdtest/config.json"
	)
	_user_file_exists = p_settings_model.user_file_exists
	_user_exists_label.text = "File present" if _user_file_exists else "Built-in defaults"
	_apply_user_exists_badge_style()

	var user_effective: Dictionary[String, Variant] = p_settings_model.get_user_effective()
	var user_sources: Dictionary[String, String] = p_settings_model.get_user_sources()
	for user_key: String in SettingsModel.CANONICAL_USER_KEYS:
		if not _user_row_widgets.has(user_key):
			continue
		var widgets: _UserRow = _user_row_widgets[user_key]
		widgets.value_label.text = _format_user_value(user_key, user_effective.get(user_key, ""))
		widgets.is_user_source = str(user_sources.get(user_key, "default")) == "user"
		widgets.badge_label.text = "User" if widgets.is_user_source else "Default"
		_apply_user_row_badge_style(widgets)


func _apply_user_exists_badge_style() -> void:
	var surface: Color = EditorThemeHelper.surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var success: Color = EditorThemeHelper.success_color(self)
	var muted: Color = EditorThemeHelper.muted_text_color(self)
	_user_exists_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_badge_style(
					surface.lerp(
							success,
							0.16
					) if _user_file_exists else surface.lerp(border, 0.18),
					surface.lerp(success, 0.48) if _user_file_exists else border,
					_ui_scale
			)
	)
	_user_exists_label.add_theme_color_override(
			&"font_color",
			success if _user_file_exists else muted
	)


func _apply_user_row_badge_style(p_widgets: _UserRow) -> void:
	var surface: Color = EditorThemeHelper.surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var success: Color = EditorThemeHelper.success_color(self)
	var muted: Color = EditorThemeHelper.muted_text_color(self)
	p_widgets.badge_label.add_theme_color_override(
			&"font_color",
			success if p_widgets.is_user_source else muted
	)
	p_widgets.badge_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					surface.lerp(
							success,
							0.15
					) if p_widgets.is_user_source else surface.lerp(border, 0.18),
					surface.lerp(success, 0.48) if p_widgets.is_user_source else border,
					_ui_scale,
					7.0,
					2.0,
					0.0,
					1.0,
					4.0
			)
	)


func _bind_editor_panel(p_view_model: EditorViewModel) -> void:
	var layout_name: String = (
			"Expanded" if p_view_model.layout_mode == EditorViewModel.LayoutMode.EXPANDED
			else "Compact"
	)
	var selected_profile: String = p_view_model.get_explorer_filter_model().selected_profile_name
	_editor_row_values["layout_mode"].text = layout_name
	_editor_row_values["active_view"].text = EditorViewModel.view_title(p_view_model.active_view)
	_editor_row_values["selected_profile_name"].text = (
			selected_profile if not selected_profile.is_empty()
			else "None"
	)
	_editor_row_values["split_offsets"].text = "compact: %d  ·  expanded: %d" % [
		p_view_model.compact_split_offset,
		p_view_model.expanded_split_offset,
	]
	_editor_row_values["watch_preferences"].text = "Editor-local (outside gdtest.json)"


static func _format_user_value(p_key: String, p_value: Variant) -> String:
	if p_key == "memory_budget_mb":
		var megabytes: int = int(p_value)
		return "0 (unlimited)" if megabytes == 0 else "%d MB" % megabytes
	if p_key == "cache_max_bytes":
		var byte_count: int = int(p_value)
		if byte_count <= 0:
			return "0 (uncapped)"
		if byte_count >= 1073741824:
			return "%.1f GiB (%d B)" % [float(byte_count) / 1073741824.0, byte_count]
		if byte_count >= 1048576:
			return "%.1f MiB (%d B)" % [float(byte_count) / 1048576.0, byte_count]
		return "%d B" % byte_count
	return str(p_value)
