## Optional Godot 4.7 EditorPlugin hosting the resizable Tests dock and expanded workspace.
@tool
extends EditorPlugin

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Root Tests dock view script.
const TestsDockView = preload("res://addons/gdtest_editor/tests_dock_view.gd")

## Stable node name assigned to the single plugin-owned EditorDock.
const DOCK_NODE_NAME: String = "GDTestTestsDock"
## User-facing title shown on the Tests dock tab beside Output.
const DOCK_TITLE: String = "Tests"
## Per-project layout key used by Godot 4.7's EditorDock persistence.
const DOCK_LAYOUT_KEY: String = "gdtest_tests"

const _EXPANDED_MIN_HEIGHT_LOGICAL: float = 240.0
const _EXPANDED_HEIGHT_RATIO: float = 0.72
const _MIN_UPPER_VIEWPORT_HEIGHT_LOGICAL: float = 120.0

var _view_model: EditorViewModel
var _dock: EditorDock
var _dock_view: TestsDockView
var _has_saved_split_offset: bool = false
var _saved_split_offset: int = 0
var _saved_dock_minimum_height: float = 0.0
var _expanded_layout_applied: bool = false


func _enter_tree() -> void:
	_teardown_owned_dock()
	_view_model = EditorViewModel.new()
	_view_model.set_project_display_name(_resolve_project_display_name())
	_view_model.refresh_runtime()

	_dock = EditorDock.new()
	_dock.name = DOCK_NODE_NAME
	_dock.title = DOCK_TITLE
	_dock.layout_key = DOCK_LAYOUT_KEY
	_dock.default_slot = EditorDock.DOCK_SLOT_BOTTOM
	_dock.available_layouts = EditorDock.DOCK_LAYOUT_HORIZONTAL | EditorDock.DOCK_LAYOUT_FLOATING
	_dock.global = false
	_dock.closable = true
	_update_dock_chrome()

	_dock_view = TestsDockView.new()
	_dock_view.set_ui_scale(EditorThemeHelper.resolve_editor_scale())
	_dock_view.bind_view_model(_view_model)
	_dock.add_child(_dock_view)

	_view_model.layout_mode_changed.connect(_on_layout_mode_changed)
	_view_model.runtime_state_changed.connect(_on_runtime_state_changed)
	_view_model.preferences_changed.connect(_on_preferences_changed)
	_dock.closed.connect(_on_dock_closed)

	add_dock(_dock)


func _exit_tree() -> void:
	_teardown_owned_dock()


func _disable_plugin() -> void:
	_restore_bottom_split_state()


func _get_window_layout(p_configuration: ConfigFile) -> void:
	if _view_model != null:
		_view_model.save_layout_to_config(p_configuration)


func _set_window_layout(p_configuration: ConfigFile) -> void:
	if _view_model == null:
		return
	_view_model.load_layout_from_config(p_configuration)
	_reconcile_dock_layout_mode()


## Returns the single plugin-owned EditorDock, or null when inactive.
func get_tests_dock() -> EditorDock:
	return _dock


## Returns the root TestsDockView control, or null when inactive.
func get_tests_dock_view() -> TestsDockView:
	return _dock_view


## Returns the shared editor view model, or null when inactive.
func get_view_model() -> EditorViewModel:
	return _view_model


func _teardown_owned_dock() -> void:
	_restore_bottom_split_state()
	if _view_model != null:
		if _view_model.layout_mode_changed.is_connected(_on_layout_mode_changed):
			_view_model.layout_mode_changed.disconnect(_on_layout_mode_changed)
		if _view_model.runtime_state_changed.is_connected(_on_runtime_state_changed):
			_view_model.runtime_state_changed.disconnect(_on_runtime_state_changed)
		if _view_model.preferences_changed.is_connected(_on_preferences_changed):
			_view_model.preferences_changed.disconnect(_on_preferences_changed)
	if is_instance_valid(_dock_view):
		_dock_view.dispose()
	if is_instance_valid(_dock):
		if _dock.closed.is_connected(_on_dock_closed):
			_dock.closed.disconnect(_on_dock_closed)
		remove_dock(_dock)
		if _dock.get_parent() != null:
			_dock.get_parent().remove_child(_dock)
		_dock.queue_free()
	_dock = null
	_dock_view = null
	_view_model = null


func _on_layout_mode_changed(_layout_mode: int) -> void:
	_reconcile_dock_layout_mode()


func _on_runtime_state_changed() -> void:
	_update_dock_chrome()


func _on_preferences_changed() -> void:
	if is_inside_tree():
		queue_save_layout()


func _on_dock_closed() -> void:
	_restore_bottom_split_state()


func _update_dock_chrome() -> void:
	if not is_instance_valid(_dock) or _view_model == null:
		return
	_dock.icon_name = &"StatusSuccess" if _view_model.is_runtime_healthy() else &"StatusWarning"


func _reconcile_dock_layout_mode() -> void:
	if not is_instance_valid(_dock) or _view_model == null:
		return
	if _view_model.layout_mode == EditorViewModel.LayoutMode.EXPANDED:
		_dock.make_visible()
		_apply_expanded_bottom_split_state()
	else:
		_restore_bottom_split_state()


func _apply_expanded_bottom_split_state() -> void:
	if not is_instance_valid(_dock):
		return
	var ui_scale: float = EditorThemeHelper.resolve_editor_scale()
	if not _expanded_layout_applied:
		_saved_dock_minimum_height = _dock.custom_minimum_size.y
	_dock.custom_minimum_size.y = maxf(
			_saved_dock_minimum_height,
			float(EditorThemeHelper.scaled_int(_EXPANDED_MIN_HEIGHT_LOGICAL, ui_scale))
	)
	var bottom_split: SplitContainer = _find_bottom_split_container()
	if bottom_split != null:
		if not _has_saved_split_offset:
			_saved_split_offset = bottom_split.split_offset
			_has_saved_split_offset = true
		var total_height: float = bottom_split.size.y
		if total_height > 0.0:
			var minimum_upper: float = float(
					EditorThemeHelper.scaled_int(_MIN_UPPER_VIEWPORT_HEIGHT_LOGICAL, ui_scale)
			)
			var desired_dock_height: float = minf(
					total_height * _EXPANDED_HEIGHT_RATIO,
					maxf(0.0, total_height - minimum_upper)
			)
			var target_offset: int = -roundi(desired_dock_height)
			bottom_split.split_offset = mini(bottom_split.split_offset, target_offset)
	_expanded_layout_applied = true


func _restore_bottom_split_state() -> void:
	if is_instance_valid(_dock) and _expanded_layout_applied:
		_dock.custom_minimum_size.y = _saved_dock_minimum_height
	if _has_saved_split_offset:
		var bottom_split: SplitContainer = _find_bottom_split_container()
		if bottom_split != null:
			bottom_split.split_offset = _saved_split_offset
	_has_saved_split_offset = false
	_saved_split_offset = 0
	_saved_dock_minimum_height = 0.0
	_expanded_layout_applied = false


func _find_bottom_split_container() -> SplitContainer:
	if not is_instance_valid(_dock):
		return null
	var dock_host: Node = _dock.get_parent()
	if dock_host == null or dock_host.get_class() != "EditorBottomPanel":
		return null
	var parent_split: Node = dock_host.get_parent()
	if parent_split is SplitContainer:
		return parent_split as SplitContainer
	return null


func _resolve_project_display_name() -> String:
	var configured_name: String = str(
			ProjectSettings.get_setting("application/config/name", "")
	).strip_edges()
	if not configured_name.is_empty():
		return configured_name
	var absolute_root: String = ProjectSettings.globalize_path("res://").rstrip("/\\")
	var directory_name: String = absolute_root.get_file().strip_edges()
	if not directory_name.is_empty():
		return directory_name
	return "Project"
