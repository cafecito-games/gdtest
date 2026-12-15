## Provides terminal case evidence, detached before large runs leave the editor thread.
@tool
extends RefCounted

## Project-local live catalog.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

## Ordered catalog IDs for incomplete runs without a summary.
var ids: PackedStringArray
## Ordered target IDs including missing cases.
var scope: PackedStringArray
## Scope counts and labels at finalization.
var metrics: Dictionary[String, Variant]
## Frozen run-level diagnostics and captured output.
var diagnostics: Dictionary[String, Variant]

var _cases: Dictionary[String, Dictionary]
var _live: TestResultStore


func _init(p_store: TestResultStore) -> void:
	ids = p_store.get_all_case_ids()
	scope = p_store.get_scope_case_ids()
	metrics = p_store.get_summary_metrics()
	diagnostics = p_store.get_non_case_diagnostics()
	_live = p_store


## Detach before scheduling. Small synchronous runs only read the cases they need.
func detach() -> void:
	_cases = _live.copy_cases()
	_live = null


## Returns a detached case record or an empty dictionary for a missing target.
func get_case(p_id: String) -> Dictionary[String, Variant]:
	if _live != null:
		return _live.get_case(p_id)
	if not _cases.has(p_id):
		return {}
	return _cases[p_id]
