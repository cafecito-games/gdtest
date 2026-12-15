## Main Settings pane with Project form, live JSON preview, banners, and ownership views.
@tool
extends VBoxContainer

## Emitted when any editable project field or per-field Reset alters the unsaved draft.
signal draft_edited
## Emitted when the user requests reloading configuration from disk (e.g. after conflict or repair).
signal reload_requested
## Emitted when the user requests opening `gdtest.json` in raw text form for manual repair.
signal open_project_config_requested

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Reusable styled form field builder script.
const SettingsFieldBuilder = preload("res://addons/gdtest_editor/settings_field_builder.gd")
## Pure Settings state, provenance, and minimal-patch model script.
const SettingsModel = preload("res://addons/gdtest_editor/settings_model.gd")
## Read-only User and local Editor ownership panels script.
const SettingsOwnershipPanels = preload("res://addons/gdtest_editor/settings_ownership_panels.gd")

const _STACK_BREAKPOINT_LOGICAL: float = 760.0

var _ui_scale: float = 1.0
var _view_model: EditorViewModel
var _syncing_controls: bool = false
var _has_applied_theme: bool = false
var _last_bound_draft_revision: int = -1
var _force_sync_inputs: bool = false

var _conflict_banner: PanelContainer
var _conflict_box: VBoxContainer
var _conflict_title: Label
var _conflict_body: Label
var _conflict_actions: HBoxContainer
var _conflict_reload_button: Button
var _conflict_open_button: Button

var _malformed_banner: PanelContainer
var _malformed_box: VBoxContainer
var _malformed_title: Label
var _malformed_body: Label
var _malformed_actions: HBoxContainer
var _malformed_open_button: Button
var _malformed_reload_button: Button

var _unavailable_banner: PanelContainer
var _unavailable_label: Label

var _error_banner: PanelContainer
var _error_label: Label

var _notice_banner: PanelContainer
var _notice_label: Label

var _project_columns: BoxContainer
var _form_column: VBoxContainer
var _discovery_heading: Label
var _execution_heading: Label
var _execution_pair_row: BoxContainer
var _jobs_hint_label: Label
var _workers_heading: Label
var _workers_pair_row: BoxContainer
var _preserved_heading: Label
var _preserved_panel: PanelContainer
var _preserved_box: VBoxContainer
var _profiles_summary_label: Label
var _doubles_summary_label: Label
var _run_only_note_label: Label

var _fields: Dictionary[String, SettingsFieldBuilder.FieldRow] = {}

var _preview_column: VBoxContainer
var _preview_heading: Label
var _preview_caption: Label
var _patch_summary_label: Label
var _preview_text_edit: TextEdit
var _preview_footer_label: Label

var _ownership_panels: SettingsOwnershipPanels


func _init() -> void:
	name = "SettingsView"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_build_layout()


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_RESIZED and is_node_ready():
		_update_responsive_columns()


## Synchronizes banners, Project form controls, JSON preview, and ownership panels with state.
func bind_view_model(p_view_model: EditorViewModel, p_force_sync_inputs: bool = false) -> void:
	_view_model = p_view_model
	if _view_model == null:
		return
	var settings_model: SettingsModel = _view_model.settings_model
	var is_project_scope: bool = settings_model.active_scope == SettingsModel.OwnershipScope.PROJECT
	_force_sync_inputs = (
			_force_sync_inputs
			or p_force_sync_inputs
			or (
					settings_model.draft_revision != _last_bound_draft_revision
					and not settings_model.has_unsaved_changes()
			)
	)
	_last_bound_draft_revision = settings_model.draft_revision

	_bind_banners(settings_model, is_project_scope)
	_project_columns.visible = is_project_scope
	_ownership_panels.visible = not is_project_scope
	if is_project_scope:
		_bind_project_fields(settings_model)
		_bind_preserved_sections(settings_model)
		_bind_json_preview(settings_model)
	else:
		_ownership_panels.bind_view_model(_view_model)
	_force_sync_inputs = false


## Refreshes typography, colors, borders, and scale-aware layout spacing.
func apply_theme(p_scale: float) -> void:
	_ui_scale = maxf(0.5, p_scale)
	var surface: Color = EditorThemeHelper.surface_color(self)
	var rail_surface: Color = EditorThemeHelper.rail_surface_color(self)
	var border: Color = EditorThemeHelper.border_color(self)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var warning: Color = EditorThemeHelper.warning_color(self)
	var error_color: Color = EditorThemeHelper.error_color(self)
	var success: Color = EditorThemeHelper.success_color(self)
	var heading_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.38)
	var subheading_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 1.08)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.90)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.80)
	var bold_font: Font = EditorThemeHelper.bold_font(self)
	var code_font: Font = EditorThemeHelper.code_font(self)

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(14.0, _ui_scale))
	_project_columns.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(28.0, _ui_scale)
	)
	_form_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(12.0, _ui_scale)
	)
	_execution_pair_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(14.0, _ui_scale)
	)
	_workers_pair_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(14.0, _ui_scale)
	)
	_preview_column.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(10.0, _ui_scale)
	)

	_apply_banner_styles(
			surface,
			warning,
			error_color,
			success,
			primary_text,
			compact_size,
			bold_font
	)

	for heading: Label in [_discovery_heading, _preview_heading]:
		heading.add_theme_color_override(&"font_color", primary_text)
		heading.add_theme_font_size_override(&"font_size", heading_size)
		if bold_font != null:
			heading.add_theme_font_override(&"font", bold_font)
	for subheading: Label in [_execution_heading, _workers_heading, _preserved_heading]:
		subheading.add_theme_color_override(&"font_color", primary_text)
		subheading.add_theme_font_size_override(&"font_size", subheading_size)
		if bold_font != null:
			subheading.add_theme_font_override(&"font", bold_font)

	for field_key: String in _fields.keys():
		SettingsFieldBuilder.apply_field_theme(self, _fields[field_key], _ui_scale)

	_preserved_panel.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					rail_surface,
					border,
					_ui_scale,
					12.0,
					10.0,
					0.0,
					1.0,
					5.0
			)
	)
	_preserved_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	for summary_label: Label in [
		_jobs_hint_label,
		_profiles_summary_label,
		_doubles_summary_label,
		_run_only_note_label,
	]:
		summary_label.add_theme_color_override(&"font_color", muted_text)
		summary_label.add_theme_font_size_override(&"font_size", caption_size)

	_preview_caption.add_theme_color_override(&"font_color", muted_text)
	_preview_caption.add_theme_font_size_override(&"font_size", compact_size)
	_patch_summary_label.add_theme_color_override(&"font_color", accent)
	_patch_summary_label.add_theme_font_size_override(&"font_size", caption_size)
	if code_font != null:
		_patch_summary_label.add_theme_font_override(&"font", code_font)
		_preview_text_edit.add_theme_font_override(&"font", code_font)
	_preview_text_edit.add_theme_font_size_override(&"font_size", compact_size)
	_preview_text_edit.add_theme_color_override(&"font_color", primary_text)
	_preview_text_edit.add_theme_color_override(&"font_readonly_color", primary_text)
	var code_background: Color = rail_surface.darkened(
			0.08
	) if not EditorThemeHelper.is_light_theme(self) else rail_surface
	var preview_style: StyleBoxFlat = EditorThemeHelper.make_panel_style(
			code_background,
			border,
			_ui_scale,
			14.0,
			12.0,
			0.0,
			1.0,
			5.0
	)
	_preview_text_edit.add_theme_stylebox_override(&"normal", preview_style)
	_preview_text_edit.add_theme_stylebox_override(&"read_only", preview_style)
	_preview_text_edit.add_theme_stylebox_override(&"focus", preview_style)
	_preview_text_edit.custom_minimum_size = Vector2(
			0.0,
			float(EditorThemeHelper.scaled_int(260.0, _ui_scale))
	)
	_preview_footer_label.add_theme_color_override(&"font_color", muted_text)
	_preview_footer_label.add_theme_font_size_override(&"font_size", compact_size)

	_ownership_panels.apply_theme(_ui_scale)
	_has_applied_theme = true
	_update_responsive_columns()


## Returns the `LineEdit` control for a text/integer/duration/array project field, or null.
func get_field_line_edit(p_field_key: String) -> LineEdit:
	if not _fields.has(p_field_key):
		return null
	return _fields[p_field_key].line_edit


## Returns the `OptionButton` control for an enum project field, or null.
func get_field_option_button(p_field_key: String) -> OptionButton:
	if not _fields.has(p_field_key):
		return null
	return _fields[p_field_key].option_button


## Returns the per-field `Reset` override button for `p_field_key`, or null.
func get_field_reset_button(p_field_key: String) -> Button:
	if not _fields.has(p_field_key):
		return null
	return _fields[p_field_key].reset_button


## Returns the provenance badge text currently displayed for `p_field_key`.
func get_field_provenance_text(p_field_key: String) -> String:
	if not _fields.has(p_field_key):
		return ""
	return _fields[p_field_key].badge_label.text


## Returns the visible inline error text currently displayed for `p_field_key`, or empty.
func get_field_error_text(p_field_key: String) -> String:
	if not _fields.has(p_field_key):
		return ""
	var error_label: Label = _fields[p_field_key].error_label
	return error_label.text if error_label.visible else ""


## Returns the formatted JSON preview `TextEdit` control for automated verification.
func get_json_preview_edit() -> TextEdit:
	return _preview_text_edit


## Returns whether the revision conflict banner is currently visible.
func is_conflict_banner_visible() -> bool:
	return _conflict_banner.visible


## Returns whether the malformed-file repair banner is currently visible.
func is_malformed_banner_visible() -> bool:
	return _malformed_banner.visible


## Returns whether the CLI validator unavailable banner is currently visible.
func is_unavailable_banner_visible() -> bool:
	return _unavailable_banner.visible


## Returns the visible error banner text, or empty when hidden.
func get_error_banner_text() -> String:
	return _error_label.text if _error_banner.visible else ""


## Returns the Reload button inside the revision conflict banner for automated testing.
func get_conflict_reload_button() -> Button:
	return _conflict_reload_button


## Returns the Open `gdtest.json` button inside the malformed-file banner for automated testing.
func get_malformed_open_button() -> Button:
	return _malformed_open_button


## Returns the read-only User / local Editor ownership panels helper for automated testing.
func get_ownership_panels() -> SettingsOwnershipPanels:
	return _ownership_panels


func _build_layout() -> void:
	_build_banners()

	_project_columns = BoxContainer.new()
	_project_columns.name = "ProjectSettingsColumns"
	_project_columns.vertical = false
	_project_columns.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_project_columns.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	add_child(_project_columns)

	_build_project_form()
	_build_json_preview_pane()

	_ownership_panels = SettingsOwnershipPanels.new()
	_ownership_panels.visible = false
	add_child(_ownership_panels)


func _build_banners() -> void:
	_conflict_banner = PanelContainer.new()
	_conflict_banner.name = "SettingsConflictBanner"
	_conflict_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_conflict_banner.visible = false
	add_child(_conflict_banner)
	_conflict_box = VBoxContainer.new()
	_conflict_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_conflict_banner.add_child(_conflict_box)
	_conflict_title = Label.new()
	_conflict_title.text = "gdtest.json changed on disk"
	_conflict_box.add_child(_conflict_title)
	_conflict_body = Label.new()
	_conflict_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_conflict_box.add_child(_conflict_body)
	_conflict_actions = HBoxContainer.new()
	_conflict_box.add_child(_conflict_actions)
	_conflict_reload_button = Button.new()
	_conflict_reload_button.name = "ConflictReloadButton"
	_conflict_reload_button.text = "Reload from disk"
	_conflict_reload_button.pressed.connect(_on_reload_pressed)
	_conflict_actions.add_child(_conflict_reload_button)
	_conflict_open_button = Button.new()
	_conflict_open_button.name = "ConflictOpenConfigButton"
	_conflict_open_button.text = "Open gdtest.json"
	_conflict_open_button.pressed.connect(_on_open_project_config_pressed)
	_conflict_actions.add_child(_conflict_open_button)

	_malformed_banner = PanelContainer.new()
	_malformed_banner.name = "SettingsMalformedBanner"
	_malformed_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_malformed_banner.visible = false
	add_child(_malformed_banner)
	_malformed_box = VBoxContainer.new()
	_malformed_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_malformed_banner.add_child(_malformed_box)
	_malformed_title = Label.new()
	_malformed_title.text = "Unable to parse gdtest.json — prior bytes preserved"
	_malformed_box.add_child(_malformed_title)
	_malformed_body = Label.new()
	_malformed_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_malformed_box.add_child(_malformed_body)
	_malformed_actions = HBoxContainer.new()
	_malformed_box.add_child(_malformed_actions)
	_malformed_open_button = Button.new()
	_malformed_open_button.name = "MalformedOpenConfigButton"
	_malformed_open_button.text = "Open gdtest.json"
	_malformed_open_button.pressed.connect(_on_open_project_config_pressed)
	_malformed_actions.add_child(_malformed_open_button)
	_malformed_reload_button = Button.new()
	_malformed_reload_button.name = "MalformedReloadButton"
	_malformed_reload_button.text = "Reload from disk"
	_malformed_reload_button.pressed.connect(_on_reload_pressed)
	_malformed_actions.add_child(_malformed_reload_button)

	_unavailable_banner = PanelContainer.new()
	_unavailable_banner.name = "SettingsValidatorUnavailableBanner"
	_unavailable_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_unavailable_banner.visible = false
	add_child(_unavailable_banner)
	_unavailable_label = Label.new()
	_unavailable_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_unavailable_banner.add_child(_unavailable_label)

	_error_banner = PanelContainer.new()
	_error_banner.name = "SettingsErrorBanner"
	_error_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_error_banner.visible = false
	add_child(_error_banner)
	_error_label = Label.new()
	_error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error_banner.add_child(_error_label)

	_notice_banner = PanelContainer.new()
	_notice_banner.name = "SettingsNoticeBanner"
	_notice_banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_notice_banner.visible = false
	add_child(_notice_banner)
	_notice_label = Label.new()
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice_banner.add_child(_notice_label)


func _build_project_form() -> void:
	_form_column = VBoxContainer.new()
	_form_column.name = "ProjectSettingsForm"
	_form_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_form_column.size_flags_stretch_ratio = 1.32
	_project_columns.add_child(_form_column)

	_discovery_heading = Label.new()
	_discovery_heading.text = "Discovery"
	_form_column.add_child(_discovery_heading)
	_add_field(_form_column, "tests", "Test patterns · comma separated", "**/*.test.gd", false)
	_add_field(
			_form_column,
			"benchmarks",
			"Benchmark patterns · comma separated",
			"**/*.bench.gd",
			false
	)
	_add_field(_form_column, "exclude", "Exclude patterns · comma separated", ".godot/**", false)
	_add_field(
			_form_column,
			"linked_roots",
			"Linked roots · comma separated",
			"e.g. shared/tests",
			false
	)

	_execution_heading = Label.new()
	_execution_heading.text = "Execution"
	_form_column.add_child(_execution_heading)

	_execution_pair_row = BoxContainer.new()
	_execution_pair_row.vertical = false
	_execution_pair_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_form_column.add_child(_execution_pair_row)
	_add_field(_execution_pair_row, "jobs", "Jobs · 0 = auto", "0", false)
	_add_field(_execution_pair_row, "warm_workers", "Warm workers", "1", false)

	_jobs_hint_label = Label.new()
	_jobs_hint_label.name = "JobsAutoHintLabel"
	_jobs_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_form_column.add_child(_jobs_hint_label)

	_add_field(_form_column, "case_timeout", "Case timeout · e.g. 30s", "30s", false)
	_add_field(_form_column, "partition", "Partition by", "", true)
	_add_field(_form_column, "only_mode", "Focused tests", "", true)

	_workers_heading = Label.new()
	_workers_heading.text = "Workers & Policy"
	_form_column.add_child(_workers_heading)

	_workers_pair_row = BoxContainer.new()
	_workers_pair_row.vertical = false
	_workers_pair_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_form_column.add_child(_workers_pair_row)
	_add_field(_workers_pair_row, "worker_idle_timeout", "Idle timeout · e.g. 2m", "2m0s", false)
	_add_field(_workers_pair_row, "worker_max_runs", "Max runs / worker", "100", false)

	_add_field(_form_column, "godot", "Godot executable", "godot", false)
	_add_field(_form_column, "leak_check.policy", "Node leak policy", "", true)
	_add_field(
			_form_column,
			"leak_check.ignore",
			"Leak check ignore · comma separated",
			"e.g. Timer, res://autoload/audio.gd",
			false
	)

	_preserved_heading = Label.new()
	_preserved_heading.text = "Preserved Project Sections"
	_form_column.add_child(_preserved_heading)

	_preserved_panel = PanelContainer.new()
	_preserved_panel.name = "PreservedSectionsPanel"
	_preserved_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_form_column.add_child(_preserved_panel)

	_preserved_box = VBoxContainer.new()
	_preserved_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preserved_panel.add_child(_preserved_box)

	_profiles_summary_label = Label.new()
	_profiles_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_preserved_box.add_child(_profiles_summary_label)

	_doubles_summary_label = Label.new()
	_doubles_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_preserved_box.add_child(_doubles_summary_label)

	_run_only_note_label = Label.new()
	_run_only_note_label.text = (
			"Run-only flags (isolation, fail-on-skip/todo/void, benchmark samples) belong to "
			+ "their run controls and are not written to gdtest.json."
	)
	_run_only_note_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_preserved_box.add_child(_run_only_note_label)


func _build_json_preview_pane() -> void:
	_preview_column = VBoxContainer.new()
	_preview_column.name = "JsonPreviewPane"
	_preview_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview_column.size_flags_stretch_ratio = 1.0
	_project_columns.add_child(_preview_column)

	_preview_heading = Label.new()
	_preview_heading.text = "JSON preview"
	_preview_column.add_child(_preview_heading)

	_preview_caption = Label.new()
	_preview_caption.name = "JsonPreviewCaption"
	_preview_caption.text = "Minimal project patch preview — no files written until Apply."
	_preview_caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_preview_column.add_child(_preview_caption)

	_patch_summary_label = Label.new()
	_patch_summary_label.name = "MinimalPatchSummaryLabel"
	_patch_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_patch_summary_label.visible = false
	_preview_column.add_child(_patch_summary_label)

	_preview_text_edit = TextEdit.new()
	_preview_text_edit.name = "JsonPreviewTextEdit"
	_preview_text_edit.editable = false
	_preview_text_edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_preview_text_edit.scroll_fit_content_height = true
	_preview_text_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview_text_edit.text = "{}\n"
	_preview_column.add_child(_preview_text_edit)

	_preview_footer_label = Label.new()
	_preview_footer_label.text = (
			"Run filters, including tags, belong to the current selection. "
			+ "They do not change project discovery."
	)
	_preview_footer_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_preview_column.add_child(_preview_footer_label)


func _add_field(
		p_parent: Container,
		p_field_key: String,
		p_title: String,
		p_placeholder: String,
		p_is_enum: bool
) -> void:
	var row: SettingsFieldBuilder.FieldRow = SettingsFieldBuilder.create_field(
			p_field_key,
			p_title,
			p_placeholder,
			p_is_enum,
			_on_field_text_changed,
			_on_field_enum_selected,
			_on_field_reset_pressed
	)
	p_parent.add_child(row.container)
	_fields[p_field_key] = row


func _bind_banners(p_settings_model: SettingsModel, p_is_project_scope: bool) -> void:
	_conflict_banner.visible = p_is_project_scope and p_settings_model.revision_conflict
	if _conflict_banner.visible:
		var conflict_detail: String = p_settings_model.revision_conflict_message
		if conflict_detail.is_empty():
			conflict_detail = "External changes were detected in gdtest.json."
		_conflict_body.text = (
				"%s Your unsaved draft has been kept intact and disk bytes were not overwritten. "
				+ "Reload from disk to load the latest file before applying."
		) % conflict_detail

	_malformed_banner.visible = (
			p_is_project_scope
			and not p_settings_model.disk_load_error.is_empty()
	)
	if _malformed_banner.visible:
		_malformed_body.text = (
				"%s Apply is disabled until gdtest.json is repaired on disk and reloaded."
				% p_settings_model.disk_load_error
		)

	var cli_unavailable: bool = (
			p_is_project_scope
			and _view_model != null
			and _view_model.is_runtime_healthy()
			and not _view_model.cli_ready
	)
	_unavailable_banner.visible = cli_unavailable
	if cli_unavailable:
		_unavailable_label.text = (
				"Live validation and Apply are disabled because the gdtest CLI is unavailable "
				+ "(%s). Your unsaved draft has been preserved." % _view_model.cli_summary
		)

	var general_errors: PackedStringArray = p_settings_model.get_general_errors()
	var non_conflict_error: String = ""
	if not p_settings_model.apply_error.is_empty():
		non_conflict_error = p_settings_model.apply_error
	elif not general_errors.is_empty():
		non_conflict_error = "\n".join(general_errors)
	_error_banner.visible = p_is_project_scope and not non_conflict_error.is_empty()
	_error_label.text = non_conflict_error

	_notice_banner.visible = p_is_project_scope and not p_settings_model.status_notice.is_empty()
	_notice_label.text = p_settings_model.status_notice
	if _notice_banner.visible and _has_applied_theme:
		var surface: Color = EditorThemeHelper.surface_color(self)
		var tone_color: Color = EditorThemeHelper.success_color(
				self
		) if p_settings_model.status_notice_is_success else EditorThemeHelper.accent_color(self)
		_notice_banner.add_theme_stylebox_override(
				&"panel",
				EditorThemeHelper.make_panel_style(
						surface.lerp(tone_color, 0.14),
						surface.lerp(tone_color, 0.45),
						_ui_scale,
						12.0,
						8.0,
						0.0,
						1.0,
						4.0
				)
		)
		_notice_label.add_theme_color_override(&"font_color", tone_color)


func _bind_project_fields(p_settings_model: SettingsModel) -> void:
	_syncing_controls = true
	var max_workers: int = p_settings_model.get_user_max_workers()
	_jobs_hint_label.text = (
			"jobs = 0 uses automatic concurrency bounded by the user daemon limit (%d workers)."
			% max_workers
	)

	var inputs_locked: bool = p_settings_model.applying
	for field_key: String in SettingsModel.EDITABLE_PROJECT_KEYS:
		if not _fields.has(field_key):
			continue
		var row: SettingsFieldBuilder.FieldRow = _fields[field_key]
		var provenance: String = p_settings_model.get_field_provenance(field_key)
		if _has_applied_theme and row.styled_provenance != provenance:
			SettingsFieldBuilder.style_provenance_badge(self, row, provenance, _ui_scale)
		elif not _has_applied_theme:
			row.styled_provenance = provenance

		row.reset_button.visible = p_settings_model.can_reset_field(field_key)
		row.reset_button.disabled = inputs_locked

		var field_error: String = p_settings_model.get_field_error(field_key)
		var has_error: bool = not field_error.is_empty()
		row.error_label.visible = has_error
		row.error_label.text = field_error
		if _has_applied_theme and row.styled_has_error != has_error:
			SettingsFieldBuilder.style_input_border(self, row, has_error, _ui_scale)
		elif not _has_applied_theme:
			row.styled_has_error = has_error

		if row.is_enum:
			var choices: PackedStringArray = p_settings_model.get_enum_options(field_key)
			if row.options != choices:
				row.option_button.clear()
				for index: int in range(choices.size()):
					row.option_button.add_item(choices[index], index)
				row.options = choices
			var current_value: String = str(p_settings_model.get_field_display_value(field_key))
			var selected_index: int = choices.find(current_value)
			if selected_index >= 0 and row.option_button.selected != selected_index:
				row.option_button.select(selected_index)
			row.option_button.disabled = inputs_locked
		else:
			var target_text: String = p_settings_model.get_field_display_text(field_key)
			if _force_sync_inputs or not row.line_edit.has_focus():
				if row.line_edit.text != target_text:
					row.line_edit.text = target_text
			row.line_edit.editable = not inputs_locked
	_syncing_controls = false


func _bind_preserved_sections(p_settings_model: SettingsModel) -> void:
	var profiles: Array[Dictionary] = p_settings_model.get_profiles()
	if profiles.is_empty():
		_profiles_summary_label.text = (
				"Profiles: none configured (manage via Explorer → Save profile...; "
				+ "preserved verbatim on Apply)."
		)
	else:
		var names: PackedStringArray = PackedStringArray()
		for profile_variant: Variant in profiles:
			if typeof(profile_variant) == TYPE_DICTIONARY:
				names.append(str((profile_variant as Dictionary).get("name", "")))
		_profiles_summary_label.text = "Profiles (%d preserved verbatim): %s" % [
			profiles.size(),
			", ".join(names),
		]

	var doubles: Array[Dictionary] = p_settings_model.get_test_doubles()
	if doubles.is_empty():
		_doubles_summary_label.text = (
				"Test doubles: none configured (advanced gdtest.json entries are preserved "
				+ "verbatim on Apply)."
		)
	else:
		var double_labels: PackedStringArray = PackedStringArray()
		for double_variant: Variant in doubles:
			if typeof(double_variant) != TYPE_DICTIONARY:
				continue
			var entry: Dictionary[String, Variant] = _as_string_dict(double_variant)
			var class_title: String = str(entry.get("class_name", "")).strip_edges()
			var output_path: String = str(entry.get("output", ""))
			double_labels.append(class_title if not class_title.is_empty() else output_path)
		_doubles_summary_label.text = "Test doubles (%d preserved verbatim): %s" % [
			doubles.size(),
			", ".join(double_labels),
		]


func _bind_json_preview(p_settings_model: SettingsModel) -> void:
	var patch_summary: String = p_settings_model.format_pending_patch_summary()
	_patch_summary_label.visible = not patch_summary.is_empty()
	_patch_summary_label.text = "Minimal patch  ·  %s" % patch_summary
	if not p_settings_model.has_unsaved_changes():
		if p_settings_model.has_loaded and not p_settings_model.project_file_exists:
			_preview_caption.text = (
					"No gdtest.json on disk — built-in defaults active. "
					+ "No file is written until you click Apply."
			)
		else:
			_preview_caption.text = "Matches gdtest.json on disk. Only edited fields are patched."
	elif p_settings_model.validating:
		_preview_caption.text = "Validating minimal patch with gdtest config validate..."
	elif not p_settings_model.validation_valid:
		_preview_caption.text = "Fix validation errors to preview the resulting gdtest.json."
	else:
		_preview_caption.text = "Authoritative gdtest.json preview — no files written until Apply."

	var next_json: String = p_settings_model.preview_project_json
	if _preview_text_edit.text != next_json:
		_preview_text_edit.text = next_json


func _apply_banner_styles(
		p_surface: Color,
		p_warning: Color,
		p_error: Color,
		p_success: Color,
		p_primary_text: Color,
		p_compact_size: int,
		p_bold_font: Font
) -> void:
	var banner_gap: int = EditorThemeHelper.scaled_int(8.0, _ui_scale)
	for banner_box: BoxContainer in [
		_conflict_box,
		_conflict_actions,
		_malformed_box,
		_malformed_actions,
	]:
		banner_box.add_theme_constant_override(&"separation", banner_gap)
	_conflict_banner.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					p_surface.lerp(p_warning, 0.16),
					p_warning,
					_ui_scale,
					12.0,
					10.0,
					0.0,
					1.0,
					5.0
			)
	)
	_conflict_title.add_theme_color_override(&"font_color", p_warning)
	_conflict_title.add_theme_font_size_override(&"font_size", p_compact_size)
	if p_bold_font != null:
		_conflict_title.add_theme_font_override(&"font", p_bold_font)
	_conflict_body.add_theme_color_override(&"font_color", p_primary_text)
	_conflict_body.add_theme_font_size_override(&"font_size", p_compact_size)

	_malformed_banner.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					p_surface.lerp(p_error, 0.16),
					p_error,
					_ui_scale,
					12.0,
					10.0,
					0.0,
					1.0,
					5.0
			)
	)
	_malformed_title.add_theme_color_override(&"font_color", p_error)
	_malformed_title.add_theme_font_size_override(&"font_size", p_compact_size)
	if p_bold_font != null:
		_malformed_title.add_theme_font_override(&"font", p_bold_font)
	_malformed_body.add_theme_color_override(&"font_color", p_primary_text)
	_malformed_body.add_theme_font_size_override(&"font_size", p_compact_size)

	_unavailable_banner.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					p_surface.lerp(p_warning, 0.14),
					p_warning,
					_ui_scale,
					12.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_unavailable_label.add_theme_color_override(&"font_color", p_warning)
	_unavailable_label.add_theme_font_size_override(&"font_size", p_compact_size)

	_error_banner.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					p_surface.lerp(p_error, 0.16),
					p_error,
					_ui_scale,
					12.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_error_label.add_theme_color_override(&"font_color", p_error)
	_error_label.add_theme_font_size_override(&"font_size", p_compact_size)

	_notice_banner.add_theme_stylebox_override(
			&"panel",
			EditorThemeHelper.make_panel_style(
					p_surface.lerp(p_success, 0.14),
					p_success,
					_ui_scale,
					12.0,
					8.0,
					0.0,
					1.0,
					4.0
			)
	)
	_notice_label.add_theme_color_override(&"font_color", p_success)
	_notice_label.add_theme_font_size_override(&"font_size", p_compact_size)

	for banner_button: Button in [
		_conflict_reload_button,
		_conflict_open_button,
		_malformed_open_button,
		_malformed_reload_button,
	]:
		banner_button.add_theme_font_size_override(&"font_size", p_compact_size)
		banner_button.add_theme_color_override(&"font_color", p_primary_text)
		banner_button.add_theme_stylebox_override(
				&"normal",
				EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, false)
		)
		banner_button.add_theme_stylebox_override(
				&"hover",
				EditorThemeHelper.make_outline_button_style(self, _ui_scale, false, true)
		)


func _update_responsive_columns() -> void:
	if _project_columns == null:
		return
	var threshold: float = float(EditorThemeHelper.scaled_int(_STACK_BREAKPOINT_LOGICAL, _ui_scale))
	var should_stack: bool = size.x <= 0.0 or size.x < threshold
	_project_columns.vertical = should_stack
	var pair_threshold: float = float(EditorThemeHelper.scaled_int(420.0, _ui_scale))
	var stack_pairs: bool = size.x <= 0.0 or size.x < pair_threshold
	_execution_pair_row.vertical = stack_pairs
	_workers_pair_row.vertical = stack_pairs


func _on_field_text_changed(p_new_text: String, p_field_key: String) -> void:
	if _syncing_controls or _view_model == null:
		return
	if _view_model.settings_model.set_field_text_input(p_field_key, p_new_text):
		draft_edited.emit()


func _on_field_enum_selected(p_index: int, p_field_key: String) -> void:
	if _syncing_controls or _view_model == null or not _fields.has(p_field_key):
		return
	var options: PackedStringArray = _fields[p_field_key].options
	if p_index < 0 or p_index >= options.size():
		return
	if _view_model.settings_model.set_field_enum_value(p_field_key, options[p_index]):
		draft_edited.emit()


func _on_field_reset_pressed(p_field_key: String) -> void:
	if _view_model == null:
		return
	if _view_model.settings_model.reset_field_override(p_field_key):
		_force_sync_inputs = true
		draft_edited.emit()


func _on_reload_pressed() -> void:
	_force_sync_inputs = true
	reload_requested.emit()


func _on_open_project_config_pressed() -> void:
	open_project_config_requested.emit()


static func _as_string_dict(p_value: Variant) -> Dictionary[String, Variant]:
	var result: Dictionary[String, Variant] = {}
	if typeof(p_value) != TYPE_DICTIONARY:
		return result
	for key: Variant in p_value.keys():
		result[str(key)] = p_value[key]
	return result
