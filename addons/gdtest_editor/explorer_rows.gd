## Presentation-only Explorer matches. Launches always use the authoritative filter model.
@tool
extends RefCounted

## Suite grouping and search predicates.
const Catalog = preload("res://addons/gdtest_editor/explorer_catalog_projector.gd")
## Shared dock state.
const EditorViewModel = preload("res://addons/gdtest_editor/editor_view_model.gd")
## Local and authoritative filtering.
const ExplorerFilterModel = preload("res://addons/gdtest_editor/explorer_filter_model.gd")
## Catalog and result deltas.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

## Flattened references to headers and cases, excluding collapsed descendants.
var layout: Array[Dictionary] = []
## Matching case count including collapsed cases.
var matching: int = 0
## Outcome counts within the current matches.
var counts: Dictionary[String, int] = {}
## Invalidate measured offsets only when membership or ordering changes.
var layout_revision: int = 0
## Incremented on replacement so controls never retain superseded metadata.
var revision: int = 0

var _store: TestResultStore
var _candidates: Array[Dictionary] = []
var _by_id: Dictionary[String, Dictionary] = {}
var _dirty: Dictionary[String, bool] = {}
var _groups: Dictionary[String, Dictionary] = {}
var _replace: bool = true
var _refresh_all: bool = false
var _query: String = ""
var _failed_only: bool = false
var _slowest: bool = false


## Invalidates metadata when a new preview or selector is applied.
func invalidate() -> void:
	_replace = true
	_dirty.clear()


func _on_rows_changed(p_id: String, p_replaced: bool) -> void:
	if p_replaced:
		invalidate()
	elif p_id.is_empty():
		_refresh_all = true
	elif not _replace:
		_dirty[p_id] = true


## Reuse search and grouping across progress events, including when selection moves.
func sync(p_model: EditorViewModel, p_collapsed: Dictionary[String, bool]) -> void:
	var store: TestResultStore = p_model.get_result_store()
	if _store != store:
		if _store != null:
			_store.rows_changed.disconnect(_on_rows_changed)
		_store = store
		_store.rows_changed.connect(_on_rows_changed)
		invalidate()
	var filters: ExplorerFilterModel = p_model.get_explorer_filter_model()
	var cold: bool = not filters.has_authoritative_preview and not filters.has_cli_filters()
	var query: String = p_model.filter_text.strip_edges().to_lower()
	var regroup: bool = (
			_query != query
			or _slowest != filters.sort_slowest_first
			or _failed_only != p_model.failed_only
	)
	_query = query
	_failed_only = p_model.failed_only
	_slowest = filters.sort_slowest_first
	var appended: bool = false
	if _replace or _refresh_all and cold and store.get_case_count() != _by_id.size():
		revision += 1
		_candidates = filters.get_visible_cases(store, "", false)
		_by_id.clear()
		for row: Dictionary[String, Variant] in _candidates:
			_by_id[row["id"]] = row
		regroup = true
	else:
		# A run may beat initial discovery. Newly observed cases can be shown
		# only when there is no authoritative preview or CLI predicate.
		for id: String in _by_id if _refresh_all else _dirty:
			if _by_id.has(id):
				if _update(_by_id[id]):
					regroup = true
			elif cold and store.has_case(id):
				var row: Dictionary[String, Variant] = filters.build_case_row(
						id,
						store,
						_candidates.size()
				)
				_candidates.append(row)
				_by_id[id] = row
				if _matches(row):
					if _slowest:
						regroup = true
					else:
						_append_grouped(row)
						_count(row, 1)
						appended = true
	_replace = false
	_refresh_all = false
	_dirty.clear()
	if regroup:
		_regroup(p_collapsed)
	elif appended:
		flatten(p_collapsed)


func _matches(p_row: Dictionary[String, Variant]) -> bool:
	if _failed_only and p_row["status"] != "fail":
		return false
	return _query.is_empty() or Catalog.case_row_matches_query(p_row, _query)


func _count(p_row: Dictionary[String, Variant], p_delta: int) -> void:
	var status: String = p_row["status"]
	counts[status] = int(counts.get(status, 0)) + p_delta
	matching += p_delta


func _update(p_row: Dictionary[String, Variant]) -> bool:
	var matched: bool = _matches(p_row)
	var duration: int = p_row["duration_ns"]
	if matched:
		_count(p_row, -1)
	_store.update_row_outcome(p_row)
	var matches: bool = _matches(p_row)
	if matches:
		_count(p_row, 1)
	return matched != matches or _slowest and matches and duration != p_row["duration_ns"]


func _regroup(p_collapsed: Dictionary[String, bool]) -> void:
	_groups.clear()
	counts.clear()
	matching = 0
	layout.clear()
	for row: Dictionary[String, Variant] in _candidates:
		if not _matches(row):
			continue
		_count(row, 1)
		if _slowest:
			layout.append(row)
		else:
			_append_grouped(row)
	if _slowest:
		layout_revision += 1
		layout.sort_custom(Catalog.compare_slowest_first)
	else:
		flatten(p_collapsed)


func _append_grouped(p_row: Dictionary[String, Variant]) -> void:
	var file: String = p_row["file"]
	var suite: String = p_row["suite_id"]
	var display: String = p_row["suite_display"]
	if suite.is_empty():
		suite = file
	if not _groups.has(suite):
		var header: Dictionary[String, Variant] = {
			"suite_id": suite,
			"suite_display": file.get_file() if display.is_empty() else display,
			"file": file,
			"cases": [] as Array[Dictionary],
		}
		_groups[suite] = header
	_groups[suite]["cases"].append(p_row)


## Collapse only changes which existing rows participate in layout.
func flatten(p_collapsed: Dictionary[String, bool]) -> void:
	layout_revision += 1
	layout.clear()
	for suite: String in _groups:
		var group: Dictionary[String, Variant] = _groups[suite]
		layout.append(group)
		if not p_collapsed.get(group["suite_id"], false):
			layout.append_array(group["cases"])
