## Searchable grouped file and test case tree with selection, scroll, and keyboard support.
@tool
extends VBoxContainer

## Emitted when the user selects a test case row by stable ID.
signal case_selected(case_id: String)
## Emitted when the user selects a file group row.
signal file_selected(file_path: String)
## Emitted when the user activates (double-clicks or presses Enter on) a test case row.
signal case_activated(case_id: String)
## Emitted when the user updates the search filter text.
signal filter_text_changed(query: String)
## Emitted when the user toggles the Failed-only filter button.
signal failed_only_toggled(enabled: bool)

## Theme and scaling helper script.
const EditorThemeHelper = preload("res://addons/gdtest_editor/editor_theme_helper.gd")
## Shared editor view model script.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

const _ROWS_PER_FRAME: int = 192

var _ui_scale: float = 1.0
var _applying_theme: bool = false
var _rebuilding_tree: bool = false
var _view_model: EditorViewModel

var _filter_row: HBoxContainer
var _filter_input: LineEdit
var _failed_only_button: Button
var _tree: Tree
var _empty_box: VBoxContainer
var _empty_title: Label
var _empty_subtitle: Label

var _collapsed_files: Dictionary[String, bool] = {}
var _store: TestResultStore
var _dirty_ids: Dictionary[String, bool] = {}
var _reset_rows: bool = true
var _paused: bool = false
var _query: String = ""
var _failed_only: bool = false
var _saved_scroll: float = 0.0
var _last_frame: int = -1
var _rows_left: int = 0
var _deadline_usec: int = 0
var _row_metadata_by_case_id: Dictionary[String, String] = {}
var _items_by_case_id: Dictionary[String, TreeItem] = {}
var _items_by_file: Dictionary[String, TreeItem] = {}


func _init() -> void:
	name = "CompactTestTree"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	clip_contents = true
	_build_layout()
	set_process(false)


func _notification(p_what: int) -> void:
	if p_what == NOTIFICATION_THEME_CHANGED and is_node_ready() and not _applying_theme:
		apply_theme(_ui_scale)


## Preserve queued IDs while the expanded workspace owns the dock.
func set_paused(p_paused: bool) -> void:
	_paused = p_paused
	if _paused:
		set_process(false)


## Synchronizes search controls, tree rows, preserved selection, and scroll offset from view model.
func bind_view_model(p_view_model: EditorViewModel) -> void:
	_view_model = p_view_model
	if _view_model == null:
		set_process(false)
		if _store != null:
			_store.rows_changed.disconnect(_on_rows_changed)
		_store = null
		_dirty_ids.clear()
		_reset_rows = true
		return
	var runtime_healthy: bool = _view_model.is_runtime_healthy()
	var cli_diagnosis_visible: bool = _view_model.should_show_cli_diagnosis()
	var controls_enabled: bool = runtime_healthy and not cli_diagnosis_visible

	_filter_input.editable = controls_enabled
	_failed_only_button.disabled = not controls_enabled
	if _filter_input.text != _view_model.filter_text:
		var caret: int = _filter_input.caret_column
		_filter_input.text = _view_model.filter_text
		_filter_input.caret_column = mini(caret, _filter_input.text.length())
	if _failed_only_button.button_pressed != _view_model.failed_only:
		_failed_only_button.set_pressed_no_signal(_view_model.failed_only)
		apply_theme(_ui_scale)

	if not runtime_healthy:
		set_process(false)
		_show_empty_state(
				"Runtime setup required",
				"Resolve the runtime issue in the details pane to enable discovery and execution."
		)
		apply_theme(_ui_scale)
		return
	if cli_diagnosis_visible:
		set_process(false)
		_show_empty_state(
				"CLI setup required",
				"Resolve the gdtest CLI issue in the details pane and click Retry."
		)
		apply_theme(_ui_scale)
		return

	var store: TestResultStore = _view_model.get_result_store()
	if store != _store:
		if _store != null:
			_store.rows_changed.disconnect(_on_rows_changed)
		_store = store
		_store.rows_changed.connect(_on_rows_changed)
		_reset_rows = true
	var query: String = _view_model.filter_text.strip_edges().to_lower()
	if _reset_rows or query != _query or _failed_only != _view_model.failed_only:
		_query = query
		_failed_only = _view_model.failed_only
		_reset_tree()
	_flush_rows()


## Refreshes colors, icons, typography, and spacing for the active theme and scale.
func apply_theme(p_scale: float) -> void:
	if _applying_theme:
		return
	_applying_theme = true
	_ui_scale = maxf(0.5, p_scale)
	var body_size: int = EditorThemeHelper.main_font_size(self, _ui_scale)
	var compact_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.92)
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var button_height: float = float(EditorThemeHelper.scaled_int(28.0, _ui_scale))

	add_theme_constant_override(&"separation", EditorThemeHelper.scaled_int(6.0, _ui_scale))
	_filter_row.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(6.0, _ui_scale)
	)
	_filter_input.right_icon = EditorThemeHelper.editor_icon(self, &"Search")
	_filter_input.custom_minimum_size = Vector2(0.0, button_height)
	_filter_input.add_theme_font_size_override(&"font_size", compact_size)

	var failed_active: bool = _failed_only_button.button_pressed
	_failed_only_button.clip_text = false
	_failed_only_button.custom_minimum_size = Vector2(0.0, button_height)
	_failed_only_button.add_theme_font_size_override(&"font_size", compact_size)
	var outline_normal: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			failed_active,
			false
	)
	var outline_hover: StyleBoxFlat = EditorThemeHelper.make_outline_button_style(
			self,
			_ui_scale,
			failed_active,
			true
	)
	_failed_only_button.add_theme_stylebox_override(&"normal", outline_normal)
	_failed_only_button.add_theme_stylebox_override(&"pressed", outline_normal)
	_failed_only_button.add_theme_stylebox_override(&"hover", outline_hover)
	_failed_only_button.add_theme_stylebox_override(&"hover_pressed", outline_hover)
	_failed_only_button.add_theme_color_override(
			&"font_color",
			accent if failed_active else primary_text
	)
	_failed_only_button.add_theme_color_override(&"font_pressed_color", accent)

	_tree.add_theme_font_size_override(&"font_size", compact_size)
	_tree.add_theme_constant_override(&"v_separation", EditorThemeHelper.scaled_int(4.0, _ui_scale))
	_tree.add_theme_constant_override(&"item_margin", EditorThemeHelper.scaled_int(14.0, _ui_scale))
	_tree.set_column_clip_content(1, false)
	var metadata_width: int = EditorThemeHelper.scaled_int(118.0, _ui_scale)
	var monospace_font: Font = EditorThemeHelper.code_font(self)
	if monospace_font != null:
		var measured: float = monospace_font.get_string_size(
				"prior · 999 ms",
				HORIZONTAL_ALIGNMENT_RIGHT,
				-1.0,
				EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84)
		).x
		metadata_width = maxi(
				metadata_width,
				ceili(measured) + EditorThemeHelper.scaled_int(14.0, _ui_scale)
		)
	_tree.set_column_custom_minimum_width(1, metadata_width)

	_empty_box.add_theme_constant_override(
			&"separation",
			EditorThemeHelper.scaled_int(4.0, _ui_scale)
	)
	_empty_title.add_theme_color_override(&"font_color", primary_text)
	_empty_title.add_theme_font_size_override(&"font_size", body_size)
	_empty_subtitle.add_theme_color_override(&"font_color", muted_text)
	_empty_subtitle.add_theme_font_size_override(&"font_size", compact_size)
	_applying_theme = false


## Focuses the search filter input and selects its current query text.
func focus_search() -> void:
	if _filter_input.editable:
		_filter_input.grab_focus()
		_filter_input.select_all()


## Returns the underlying native `Tree` control for keyboard and harness inspection.
func get_tree_control() -> Tree:
	return _tree


## Returns the search `LineEdit` control.
func get_filter_input() -> LineEdit:
	return _filter_input


## Returns the `Failed only` toggle `Button` control.
func get_failed_only_button() -> Button:
	return _failed_only_button


## Returns the ordered list of stable case IDs currently visible in the tree.
func get_visible_case_ids() -> PackedStringArray:
	var ids: PackedStringArray = PackedStringArray()
	var root: TreeItem = _tree.get_root()
	if root != null:
		for file_item: TreeItem in root.get_children():
			for case_item: TreeItem in file_item.get_children():
				ids.append(str(case_item.get_metadata(0)["id"]))
	return ids


## Returns the right-hand metadata string rendered for a visible case row, or empty if hidden.
func get_row_metadata_text(p_case_id: String) -> String:
	return str(_row_metadata_by_case_id.get(p_case_id, ""))


## Returns the current vertical scroll offset of the tree control.
func get_scroll_y() -> float:
	return _tree.get_scroll().y


## Sets the vertical scroll offset of the tree control (preserving scroll in tests and refreshes).
func set_scroll_y(p_scroll_y: float) -> void:
	var scroll_bar: VScrollBar = _find_vertical_scrollbar()
	if scroll_bar != null:
		scroll_bar.value = maxf(0.0, p_scroll_y)


## Moves selection up or down across visible tree rows (`p_delta = -1` or `+1`) for keyboard nav.
func move_selection_by(p_delta: int) -> bool:
	var root: TreeItem = _tree.get_root()
	if root == null or root.get_child_count() == 0:
		return false
	var target: TreeItem = _tree.get_selected()
	if target == null:
		target = root.get_first_child() if p_delta >= 0 else root.get_child(
				root.get_child_count() - 1
		)
		if p_delta < 0 and not target.collapsed and target.get_child_count() > 0:
			target = target.get_child(target.get_child_count() - 1)
	else:
		for step: int in range(absi(p_delta)):
			var neighbor: TreeItem = (
					target.get_next_visible() if p_delta > 0
					else target.get_prev_visible()
			)
			if neighbor == null or neighbor == root:
				break
			target = neighbor
	target.select(0)
	_tree.ensure_cursor_is_visible()
	_emit_selection_for_item(target)
	return true


## Collapses or expands the selected file group row (`p_collapsed = true/false`).
func set_selected_file_collapsed(p_collapsed: bool) -> bool:
	var selected_item: TreeItem = _tree.get_selected()
	if selected_item == null:
		return false
	var metadata: Dictionary[String, Variant] = Framing.to_string_dict(
			selected_item.get_metadata(0)
	)
	var kind: String = str(metadata.get("kind", ""))
	if kind == "file":
		var file_path: String = str(metadata.get("file", ""))
		selected_item.collapsed = p_collapsed
		_collapsed_files[file_path] = p_collapsed
		return true
	if kind == "case" and p_collapsed:
		var parent_item: TreeItem = selected_item.get_parent()
		if parent_item != null and parent_item != _tree.get_root():
			parent_item.select(0)
			_emit_selection_for_item(parent_item)
			return true
	return false


func _on_rows_changed(p_case_id: String, p_catalog_replaced: bool) -> void:
	if p_catalog_replaced:
		_reset_rows = true
		_dirty_ids.clear()
	elif p_case_id.is_empty():
		# Entries carry no outcomes. Re-read each ID from the current store when painted.
		for case_id: String in _store.get_all_case_ids():
			_dirty_ids[case_id] = true
	else:
		_dirty_ids[p_case_id] = true
	if not _paused and not _reset_rows:
		set_process(true)


func _reset_tree() -> void:
	_saved_scroll = get_scroll_y()
	_rebuilding_tree = true
	_row_metadata_by_case_id.clear()
	_items_by_case_id.clear()
	_items_by_file.clear()
	_tree.clear()
	_tree.create_item()
	_rebuilding_tree = false
	_reset_rows = false
	_dirty_ids.clear()
	_on_rows_changed("", false)


func _process(_delta: float) -> void:
	if not _reset_rows and _last_frame != Engine.get_process_frames():
		_flush_rows()


func _flush_rows() -> void:
	if _paused:
		return
	if _last_frame != Engine.get_process_frames():
		_last_frame = Engine.get_process_frames()
		_rows_left = _ROWS_PER_FRAME
		_deadline_usec = Time.get_ticks_usec() + 2000
	_rebuilding_tree = true
	var batch: Array[String] = []
	for case_id: String in _dirty_ids:
		if batch.size() >= _rows_left:
			break
		batch.append(case_id)
	for case_id: String in batch:
		if _rows_left < _ROWS_PER_FRAME and Time.get_ticks_usec() >= _deadline_usec:
			break
		_rows_left -= 1
		_dirty_ids.erase(case_id)
		_update_row(case_id)
	set_process(not _dirty_ids.is_empty())
	if not _items_by_case_id.is_empty():
		_tree.visible = true
		_empty_box.visible = false
		_restore_selection()
		if _saved_scroll > 0.0:
			set_scroll_y(_saved_scroll)
			if _dirty_ids.is_empty():
				_saved_scroll = 0.0
	elif not _store.get_file_paths().is_empty():
		_show_empty_state(
				"No matching tests",
				"Clear the search filter or turn off Failed only to show all discovered tests."
		)
	elif _store.has_non_case_diagnostics():
		_show_empty_state(
				"No test cases loaded",
				"Inspect run or discovery diagnostics in the right-hand pane."
		)
	else:
		_show_empty_state(
				"No tests discovered yet",
				"Press Run all to execute project tests or refresh discovery."
		)
	_rebuilding_tree = false


func _update_row(p_case_id: String) -> void:
	var existing: TreeItem = _items_by_case_id.get(p_case_id)
	if existing != null and existing.get_parent().collapsed and not _failed_only:
		return
	var typed_case: Dictionary[String, Variant] = _store.get_case(p_case_id)
	var file_path: String = str(typed_case.get("file", ""))
	var display_name: String = file_path.get_file()
	var file_item: TreeItem = _items_by_file.get(file_path)
	if not _matches_filter(typed_case, file_path, display_name, _query, _failed_only):
		if _items_by_case_id.has(p_case_id):
			var removed: TreeItem = _items_by_case_id[p_case_id]
			_items_by_case_id.erase(p_case_id)
			_row_metadata_by_case_id.erase(p_case_id)
			removed.free()
			if file_item.get_child_count() == 0:
				_items_by_file.erase(file_path)
				file_item.free()
			else:
				file_item.set_text(1, str(file_item.get_child_count()))
		return
	var primary_text: Color = EditorThemeHelper.primary_text_color(self)
	var muted_text: Color = EditorThemeHelper.muted_text_color(self)
	var accent: Color = EditorThemeHelper.accent_color(self)
	var folder_icon: Texture2D = EditorThemeHelper.editor_icon(self, &"Folder")
	var monospace_font: Font = EditorThemeHelper.code_font(self)
	var caption_size: int = EditorThemeHelper.relative_font_size(self, _ui_scale, 0.84)

	if file_item == null:
		file_item = _tree.create_item(_tree.get_root())
		file_item.set_text(0, display_name)
		file_item.set_icon(0, folder_icon)
		file_item.set_icon_modulate(0, accent)
		file_item.set_custom_color(0, primary_text)
		file_item.set_tooltip_text(0, file_path)
		file_item.set_text_alignment(1, HORIZONTAL_ALIGNMENT_RIGHT)
		file_item.set_custom_color(1, muted_text)
		file_item.set_custom_font_size(1, caption_size)
		if monospace_font != null:
			file_item.set_custom_font(1, monospace_font)
		file_item.set_metadata(0, { "kind": "file", "file": file_path })
		file_item.collapsed = bool(_collapsed_files.get(file_path, false))
		_items_by_file[file_path] = file_item

	var case_status: String = str(typed_case.get("status", "unrun"))
	var is_prior: bool = bool(typed_case.get("is_prior", false))
	var is_only: bool = bool(typed_case.get("is_only", false))
	var case_name: String = str(typed_case.get("name", p_case_id))
	var label_text: String = "%s [only]" % case_name if is_only else case_name
	var metadata_text: String = _format_case_row_metadata(typed_case)

	var case_item: TreeItem = existing
	if case_item == null:
		case_item = _tree.create_item(file_item)
		file_item.set_text(1, str(file_item.get_child_count()))
	case_item.set_text(0, label_text)
	var icon_texture: Texture2D = EditorThemeHelper.editor_icon(
			self,
			EditorThemeHelper.status_icon_name(case_status)
	)
	case_item.set_icon(0, icon_texture)
	var status_tint: Color = EditorThemeHelper.status_color(self, case_status)
	if is_prior:
		status_tint = Color(status_tint.r, status_tint.g, status_tint.b, 0.58)
	case_item.set_icon_modulate(0, status_tint)
	case_item.set_custom_color(0, muted_text if is_prior else primary_text)
	case_item.set_tooltip_text(0, _format_case_tooltip(typed_case))
	case_item.set_text(1, metadata_text)
	case_item.set_text_alignment(1, HORIZONTAL_ALIGNMENT_RIGHT)
	case_item.set_custom_color(1, muted_text)
	case_item.set_custom_font_size(1, caption_size)
	if monospace_font != null:
		case_item.set_custom_font(1, monospace_font)
	case_item.set_metadata(0, { "kind": "case", "id": p_case_id, "file": file_path })
	_row_metadata_by_case_id[p_case_id] = metadata_text
	_items_by_case_id[p_case_id] = case_item


func _restore_selection() -> void:
	if _view_model == null:
		return
	var target_case_id: String = _view_model.selected_case_id
	if not target_case_id.is_empty() and _items_by_case_id.has(target_case_id):
		var item: TreeItem = _items_by_case_id[target_case_id]
		if item != _tree.get_selected():
			item.select(0)
		return
	var target_file: String = _view_model.selected_file_path
	if not target_file.is_empty() and _items_by_file.has(target_file):
		var file_item: TreeItem = _items_by_file[target_file]
		if file_item != _tree.get_selected():
			file_item.select(0)


func _show_empty_state(p_title: String, p_subtitle: String) -> void:
	_tree.visible = false
	_empty_box.visible = true
	_empty_title.text = p_title
	_empty_subtitle.text = p_subtitle


func _matches_filter(
		p_case: Dictionary[String, Variant],
		p_file_path: String,
		p_display_name: String,
		p_query: String,
		p_failed_only: bool
) -> bool:
	var case_status: String = str(p_case.get("status", "unrun"))
	if p_failed_only and case_status != "fail" and case_status != "error":
		return false
	if p_query.is_empty():
		return true
	var haystack: String = (
			"%s %s %s %s"
			% [p_file_path, p_display_name, str(p_case.get("name", "")), str(p_case.get("id", ""))]
	).to_lower()
	return haystack.contains(p_query)


static func _format_case_row_metadata(p_case: Dictionary[String, Variant]) -> String:
	var case_status: String = str(p_case.get("status", "unrun"))
	var is_prior: bool = bool(p_case.get("is_prior", false))
	var duration_ns: int = int(p_case.get("duration_ns", 0))
	var core: String = ""
	match case_status:
		"pending":
			core = "..."
		"pass", "fail":
			core = Framing.format_duration_ns(duration_ns)
		"skip":
			core = "skip"
		"todo":
			core = "todo"
		"void":
			core = "void"
		"error":
			core = "error"
		"canceled":
			core = "canceled"
		"stale":
			core = "stale"
		_:
			core = ""
	if is_prior and not core.is_empty():
		return "prior · " + core
	if is_prior:
		return "prior"
	return core


static func _format_case_tooltip(p_case: Dictionary[String, Variant]) -> String:
	var case_status: String = str(p_case.get("status", "unrun"))
	var status_name: String = EditorThemeHelper.status_display_name(case_status)
	var parts: PackedStringArray = PackedStringArray([str(p_case.get("id", "")), status_name])
	if bool(p_case.get("is_prior", false)):
		parts.append("Prior result from an earlier run")
	if bool(p_case.get("is_only", false)):
		parts.append("Focused test")
	return "  ·  ".join(parts)


func _find_vertical_scrollbar() -> VScrollBar:
	for child: Node in _tree.get_children(true):
		if child is VScrollBar:
			return child as VScrollBar
	return null


func _emit_selection_for_item(p_item: TreeItem) -> void:
	if p_item == null:
		return
	var metadata: Dictionary[String, Variant] = Framing.to_string_dict(p_item.get_metadata(0))
	var kind: String = str(metadata.get("kind", ""))
	if kind == "case":
		case_selected.emit(str(metadata.get("id", "")))
	elif kind == "file":
		file_selected.emit(str(metadata.get("file", "")))


func _build_layout() -> void:
	_filter_row = HBoxContainer.new()
	_filter_row.name = "CompactFilterRow"
	_filter_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_filter_row)

	_filter_input = LineEdit.new()
	_filter_input.name = "CompactFilterInput"
	_filter_input.placeholder_text = "Filter tests..."
	_filter_input.clear_button_enabled = true
	_filter_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_filter_input.text_changed.connect(_on_filter_text_changed)
	_filter_input.gui_input.connect(_on_filter_input_gui_input)
	_filter_row.add_child(_filter_input)

	_failed_only_button = Button.new()
	_failed_only_button.name = "FailedOnlyButton"
	_failed_only_button.text = "Failed only"
	_failed_only_button.toggle_mode = true
	_failed_only_button.focus_mode = Control.FOCUS_ALL
	_failed_only_button.tooltip_text = "Show only failing and errored test cases."
	_failed_only_button.toggled.connect(_on_failed_only_toggled)
	_filter_row.add_child(_failed_only_button)

	_tree = Tree.new()
	_tree.name = "TestCasesTree"
	_tree.columns = 2
	_tree.hide_root = true
	_tree.select_mode = Tree.SELECT_ROW
	_tree.allow_reselect = true
	_tree.set_column_expand(0, true)
	_tree.set_column_expand(1, false)
	_tree.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tree.focus_mode = Control.FOCUS_ALL
	_tree.item_selected.connect(_on_tree_item_selected)
	_tree.item_activated.connect(_on_tree_item_activated)
	_tree.item_collapsed.connect(_on_tree_item_collapsed)
	_tree.gui_input.connect(_on_tree_gui_input)
	add_child(_tree)

	_empty_box = VBoxContainer.new()
	_empty_box.name = "TreeEmptyState"
	_empty_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_empty_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_empty_box)

	_empty_title = Label.new()
	_empty_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_box.add_child(_empty_title)

	_empty_subtitle = Label.new()
	_empty_subtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_box.add_child(_empty_subtitle)


func _on_filter_text_changed(p_new_text: String) -> void:
	filter_text_changed.emit(p_new_text)


func _on_failed_only_toggled(p_pressed: bool) -> void:
	failed_only_toggled.emit(p_pressed)


func _on_tree_item_selected() -> void:
	if _rebuilding_tree:
		return
	_emit_selection_for_item(_tree.get_selected())


func _on_tree_item_activated() -> void:
	var item: TreeItem = _tree.get_selected()
	if item == null:
		return
	var metadata: Dictionary[String, Variant] = Framing.to_string_dict(item.get_metadata(0))
	var kind: String = str(metadata.get("kind", ""))
	if kind == "case":
		case_activated.emit(str(metadata.get("id", "")))
	elif kind == "file":
		var file_path: String = str(metadata.get("file", ""))
		item.collapsed = not item.collapsed
		_collapsed_files[file_path] = item.collapsed


func _on_tree_item_collapsed(p_item: TreeItem) -> void:
	if _rebuilding_tree or p_item == null:
		return
	var metadata: Dictionary[String, Variant] = Framing.to_string_dict(p_item.get_metadata(0))
	if str(metadata.get("kind", "")) == "file":
		_collapsed_files[str(metadata.get("file", ""))] = p_item.collapsed
		if not p_item.collapsed:
			for child: TreeItem in p_item.get_children():
				_dirty_ids[child.get_metadata(0)["id"]] = true
			set_process(not _paused)


func _on_filter_input_gui_input(p_event: InputEvent) -> void:
	if p_event is InputEventKey:
		var key_event: InputEventKey = p_event as InputEventKey
		if key_event.pressed and not key_event.echo:
			if key_event.keycode == KEY_ESCAPE:
				if not _filter_input.text.is_empty():
					_filter_input.text = ""
					filter_text_changed.emit("")
				_tree.grab_focus()
				_filter_input.accept_event()
			elif key_event.keycode == KEY_DOWN and _tree.visible:
				_tree.grab_focus()
				move_selection_by(1)
				_filter_input.accept_event()


func _on_tree_gui_input(p_event: InputEvent) -> void:
	if p_event is InputEventKey:
		var key_event: InputEventKey = p_event as InputEventKey
		if key_event.pressed and not key_event.echo:
			if (
					key_event.keycode == KEY_SLASH
					or key_event.keycode == KEY_F and key_event.is_command_or_control_pressed()
			):
				focus_search()
				_tree.accept_event()
			elif key_event.keycode == KEY_SPACE:
				_on_tree_item_activated()
				_tree.accept_event()
