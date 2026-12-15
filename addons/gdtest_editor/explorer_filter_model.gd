## Explorer filter state, authoritative preview binding, and fail-closed launch validation.
@tool
extends RefCounted

## Tri-state tag filter values matching neutral, include (`+`), and exclude (`-`).
enum TagState { NEUTRAL, INCLUDE, EXCLUDE }

## Pure catalog facet projections and profile patch builders.
const CatalogProjector = preload("res://addons/gdtest_editor/explorer_catalog_projector.gd")
## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Pure project-root source location resolver script.
const SourceLocationResolver = preload("res://addons/gdtest_editor/source_location_resolver.gd")
## Pure normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")

## Active project-relative directory scope with trailing slash, or empty for all directories.
var selected_directory: String:
	get:
		return _selected_directory

## Active canonical `--suite-id` selector, or empty for all suites.
var selected_suite_id: String:
	get:
		return _selected_suite_id

## Active named profile from `gdtest.json`, or empty when no profile is selected.
var selected_profile_name: String:
	get:
		return _selected_profile_name

## Active tag inclusion match mode (`any` or `all`).
var tag_match_mode: String:
	get:
		return _tag_match_mode

## Whether Explorer rows are sorted by descending recorded duration instead of grouped by suite.
var sort_slowest_first: bool:
	get:
		return _sort_slowest_first

## Monotonic selector revision incremented whenever CLI-affecting filters change.
var selector_revision: int:
	get:
		return _selector_revision

## Revision of the most recently applied authoritative preview response.
var preview_applied_revision: int:
	get:
		return _preview_applied_revision

## Whether an authoritative CLI preview request is currently in flight or awaiting debounce.
var preview_pending: bool:
	get:
		return _preview_pending

## Discovery generation bound to the active authoritative preview.
var preview_generation: int:
	get:
		return _preview_generation

## Content fingerprint bound to the active authoritative preview.
var preview_content_fingerprint: String:
	get:
		return _preview_content_fingerprint

## Config fingerprint bound to the active authoritative preview.
var preview_config_fingerprint: String:
	get:
		return _preview_config_fingerprint

## Error message from the most recent failed preview request, or empty when healthy.
var preview_error: String:
	get:
		return _preview_error

## Actionable warning shown when discovery or profile revision changed between preview and launch.
var scope_change_warning: String:
	get:
		return _scope_change_warning

## Whether an authoritative preview document has been applied for the current filter revision.
var has_authoritative_preview: bool:
	get:
		return _has_authoritative_preview

## Whether `gdtest.json` currently exists on disk.
var config_file_exists: bool:
	get:
		return _config_file_exists

## Current `gdtest.json` file revision (`absent` or 64-char SHA-256 hex digest).
var config_file_revision: String:
	get:
		return _config_file_revision

## Canonical project configuration fingerprint from `profiles --json` or `config show --json`.
var config_fingerprint: String:
	get:
		return _config_fingerprint

var _selected_directory: String = ""
var _selected_suite_id: String = ""
var _selected_profile_name: String = ""
var _tag_states: Dictionary[String, int] = {}
var _tag_match_mode: String = "any"
var _sort_slowest_first: bool = false

var _selector_revision: int = 1
var _preview_applied_revision: int = 0
var _preview_pending: bool = false
var _preview_generation: int = 0
var _preview_baseline_generation: int = 0
var _preview_content_fingerprint: String = ""
var _preview_config_fingerprint: String = ""
var _preview_profiles_fingerprint: String = ""
var _preview_baseline_fingerprint: String = ""
var _preview_error: String = ""
var _scope_change_warning: String = ""
var _preview_stale_due_to_change: bool = false
var _has_authoritative_preview: bool = false
var _preview_case_ids: PackedStringArray = PackedStringArray()
var _preview_cases_by_id: Dictionary[String, Dictionary] = {}

var _config_file_exists: bool = false
var _config_file_revision: String = "absent"
var _config_fingerprint: String = ""
var _profiles_fingerprint: String = ""
var _profiles: Array[Dictionary] = []
var _raw_profiles_map: Dictionary[String, Variant] = {}
var _profiles_loaded: bool = false


## Resets all Explorer filters, preview state, and loaded profiles (e.g. on project switch).
func clear_all_state() -> void:
	_selected_directory = ""
	_selected_suite_id = ""
	_selected_profile_name = ""
	_tag_states.clear()
	_tag_match_mode = "any"
	_sort_slowest_first = false
	_selector_revision += 1
	_preview_applied_revision = 0
	_preview_pending = false
	_preview_generation = 0
	_preview_baseline_generation = 0
	_preview_content_fingerprint = ""
	_preview_config_fingerprint = ""
	_preview_profiles_fingerprint = ""
	_preview_baseline_fingerprint = ""
	_preview_error = ""
	_scope_change_warning = ""
	_preview_stale_due_to_change = false
	_has_authoritative_preview = false
	_preview_case_ids = PackedStringArray()
	_preview_cases_by_id.clear()
	_config_file_exists = false
	_config_file_revision = "absent"
	_config_fingerprint = ""
	_profiles_fingerprint = ""
	_profiles.clear()
	_raw_profiles_map.clear()
	_profiles_loaded = false


## Updates the active directory selector (`""` clears directory scope) and advances revision.
func set_selected_directory(p_directory: String) -> bool:
	var normalized: String = CatalogProjector.normalize_directory_selector(p_directory)
	if normalized == _selected_directory:
		return false
	_selected_directory = normalized
	_mark_selector_changed()
	return true


## Updates the active canonical `--suite-id` selector (`""` clears suite scope).
func set_selected_suite_id(p_suite_id: String) -> bool:
	var normalized: String = p_suite_id.strip_edges()
	if normalized == _selected_suite_id:
		return false
	_selected_suite_id = normalized
	_mark_selector_changed()
	return true


## Updates the active named profile (`""` clears profile scope) and advances revision.
func set_selected_profile_name(p_profile_name: String) -> bool:
	var normalized: String = p_profile_name.strip_edges()
	if normalized == _selected_profile_name:
		return false
	_selected_profile_name = normalized
	_mark_selector_changed()
	return true


## Cycles a tag through `NEUTRAL -> INCLUDE -> EXCLUDE -> NEUTRAL` and advances revision.
func cycle_tag_state(p_tag: String) -> int:
	var normalized: String = p_tag.strip_edges()
	if normalized.is_empty():
		return TagState.NEUTRAL
	var next_state: int = (int(_tag_states.get(normalized, TagState.NEUTRAL)) + 1) % 3
	set_tag_state(normalized, next_state)
	return next_state


## Explicitly sets one tag's tri-state filter (`NEUTRAL`, `INCLUDE`, or `EXCLUDE`).
func set_tag_state(p_tag: String, p_state: int) -> bool:
	var normalized: String = p_tag.strip_edges()
	if normalized.is_empty():
		return false
	var clamped: int = clampi(p_state, TagState.NEUTRAL, TagState.EXCLUDE)
	if clamped == int(_tag_states.get(normalized, TagState.NEUTRAL)):
		return false
	if clamped == TagState.NEUTRAL:
		_tag_states.erase(normalized)
	else:
		_tag_states[normalized] = clamped
	_mark_selector_changed()
	return true


## Returns the tri-state filter value for `p_tag`.
func get_tag_state(p_tag: String) -> int:
	return int(_tag_states.get(p_tag, TagState.NEUTRAL))


## Updates the tag inclusion match mode (`any` or `all`) and advances revision when changed.
func set_tag_match_mode(p_mode: String) -> bool:
	var normalized: String = "all" if p_mode.strip_edges().to_lower() == "all" else "any"
	if normalized == _tag_match_mode:
		return false
	_tag_match_mode = normalized
	if not get_included_tags().is_empty():
		_mark_selector_changed()
	return true


## Toggles or sets whether Explorer cases are sorted slowest-first.
func set_sort_slowest_first(p_enabled: bool) -> bool:
	if p_enabled == _sort_slowest_first:
		return false
	_sort_slowest_first = p_enabled
	return true


## Clears directory, suite, profile, and tag filters back to the full project scope.
func clear_filters() -> bool:
	var had_any: bool = (
			has_cli_filters()
			or _tag_match_mode != "any"
			or not _scope_change_warning.is_empty()
	)
	_selected_directory = ""
	_selected_suite_id = ""
	_selected_profile_name = ""
	_tag_states.clear()
	_tag_match_mode = "any"
	_scope_change_warning = ""
	_preview_stale_due_to_change = false
	if had_any:
		_mark_selector_changed()
	return had_any


## Marks the active selector revision as pending an authoritative CLI preview response.
func mark_preview_pending() -> int:
	_preview_pending = true
	return _selector_revision


## Records or clears a visible changed-scope warning banner.
func set_scope_change_warning(p_message: String, p_mark_stale: bool = false) -> void:
	_scope_change_warning = p_message.strip_edges()
	_preview_stale_due_to_change = p_mark_stale and not _scope_change_warning.is_empty()


## Returns whether any CLI-side filter (directory, suite, profile, or tags) is active.
func has_cli_filters() -> bool:
	return (
			not _selected_directory.is_empty()
			or not _selected_suite_id.is_empty()
			or not _selected_profile_name.is_empty()
			or not _tag_states.is_empty()
	)


## Returns whether additional Explorer CLI filters narrow an active named profile.
func is_narrowing_active_profile() -> bool:
	if _selected_profile_name.is_empty():
		return false
	return (
			not _selected_directory.is_empty()
			or not _selected_suite_id.is_empty()
			or not _tag_states.is_empty()
	)


## Returns sorted included tag names (`TagState.INCLUDE`).
func get_included_tags() -> PackedStringArray:
	var included: Array[String] = []
	for tag_name: String in _tag_states.keys():
		if int(_tag_states[tag_name]) == TagState.INCLUDE:
			included.append(tag_name)
	included.sort()
	return PackedStringArray(included)


## Returns sorted excluded tag names (`TagState.EXCLUDE`).
func get_excluded_tags() -> PackedStringArray:
	var excluded: Array[String] = []
	for tag_name: String in _tag_states.keys():
		if int(_tag_states[tag_name]) == TagState.EXCLUDE:
			excluded.append(tag_name)
	excluded.sort()
	return PackedStringArray(excluded)


## Returns a copy of the loaded named profiles sorted by name.
func get_profiles() -> Array[Dictionary]:
	return _profiles.duplicate(true)


## Returns whether a named profile with exact name `p_name` currently exists in `gdtest.json`.
func has_profile(p_name: String) -> bool:
	var target: String = p_name.strip_edges()
	for profile_variant: Variant in _profiles:
		var profile_entry: Dictionary[String, Variant] = Framing.to_string_dict(profile_variant)
		if str(profile_entry.get("name", "")) == target:
			return true
	return false


## Returns a copy of the deduplicated case IDs from the active authoritative preview.
func get_preview_case_ids() -> PackedStringArray:
	return _preview_case_ids.duplicate()


## Applies a completed full-project discovery document to baseline preview tracking.
func apply_baseline_discovery(p_document: Dictionary[String, Variant]) -> bool:
	if str(p_document.get("status", "")) != "ok":
		return false
	var next_generation: int = int(p_document.get("generation", 0))
	var next_fingerprint: String = str(p_document.get("content_fingerprint", "")).strip_edges()
	if not has_cli_filters() and not _preview_pending:
		_ingest_preview_files(p_document)
		_preview_applied_revision = _selector_revision
		_preview_generation = next_generation
		_preview_baseline_generation = next_generation
		_preview_content_fingerprint = next_fingerprint
		_preview_baseline_fingerprint = next_fingerprint
		_preview_config_fingerprint = _config_fingerprint
		_preview_profiles_fingerprint = _profiles_fingerprint
		_preview_error = ""
		_scope_change_warning = ""
		_preview_stale_due_to_change = false
		_has_authoritative_preview = true
		return true
	if _has_authoritative_preview:
		if _has_discovery_drift(next_generation, next_fingerprint):
			_preview_stale_due_to_change = true
			_scope_change_warning = (
					"Project tests changed since this preview was computed. "
					+ "Refresh preview before running."
			)
			return true
		if _preview_baseline_fingerprint.is_empty() and not next_fingerprint.is_empty():
			_preview_baseline_fingerprint = next_fingerprint
			if next_generation > 0:
				_preview_baseline_generation = maxi(_preview_baseline_generation, next_generation)
	return false


## Applies an authoritative `gdtest list --json` preview response, discarding stale revisions.
func apply_preview_document(
		p_revision: int,
		p_document: Dictionary[String, Variant],
		p_baseline_fingerprint: String = "",
		p_config_fingerprint: String = "",
		p_baseline_generation: int = 0,
		p_defer_sync_fingerprints: bool = false
) -> bool:
	if p_revision < _selector_revision or p_revision < _preview_applied_revision:
		return false
	_preview_applied_revision = p_revision
	_preview_pending = false
	if str(p_document.get("status", "")) != "ok":
		_preview_case_ids = PackedStringArray()
		_preview_cases_by_id.clear()
		_has_authoritative_preview = false
		_preview_error = Framing.extract_document_error_message(p_document)
		if _preview_error.is_empty():
			_preview_error = "Failed to compute authoritative test preview."
		return true
	var previous_content_fingerprint: String = _preview_content_fingerprint
	_ingest_preview_files(p_document)
	var document_generation: int = int(p_document.get("generation", 0))
	var trimmed_baseline_fingerprint: String = p_baseline_fingerprint.strip_edges()
	var same_content_as_previous: bool = (
			not previous_content_fingerprint.is_empty()
			and str(
					p_document.get("content_fingerprint", "")
			).strip_edges() == previous_content_fingerprint
	)
	var baseline_matches_document: bool = (
			not p_defer_sync_fingerprints
			and not trimmed_baseline_fingerprint.is_empty()
			and (
					document_generation <= 0
					or p_baseline_generation <= 0
					or document_generation == p_baseline_generation
			)
	)
	_preview_generation = document_generation
	_preview_baseline_generation = (
			p_baseline_generation if baseline_matches_document and p_baseline_generation > 0
			else _preview_generation
	)
	_preview_content_fingerprint = str(p_document.get("content_fingerprint", "")).strip_edges()
	if (
			p_defer_sync_fingerprints
			or _preview_baseline_fingerprint.is_empty() and same_content_as_previous
	):
		_preview_baseline_fingerprint = (
				_preview_content_fingerprint if _selected_profile_name.is_empty()
				else ""
		)
	elif baseline_matches_document:
		_preview_baseline_fingerprint = trimmed_baseline_fingerprint
	elif _selected_profile_name.is_empty():
		_preview_baseline_fingerprint = _preview_content_fingerprint
	else:
		_preview_baseline_fingerprint = ""
	if (
			p_defer_sync_fingerprints
			or _preview_config_fingerprint.is_empty() and same_content_as_previous
	):
		_preview_config_fingerprint = ""
	else:
		_preview_config_fingerprint = (
				p_config_fingerprint.strip_edges() if not p_config_fingerprint.is_empty()
				else _config_fingerprint
		)
	if (
			p_defer_sync_fingerprints
			or _preview_profiles_fingerprint.is_empty() and same_content_as_previous
	):
		_preview_profiles_fingerprint = ""
	else:
		_preview_profiles_fingerprint = _profiles_fingerprint
	_preview_error = ""
	_scope_change_warning = ""
	_preview_stale_due_to_change = false
	_has_authoritative_preview = true
	return true


## Records a transport or parser error for a preview request while ignoring stale revisions.
func apply_preview_failure(p_revision: int, p_message: String) -> bool:
	if p_revision < _selector_revision or p_revision < _preview_applied_revision:
		return false
	_preview_applied_revision = p_revision
	_preview_pending = false
	_preview_case_ids = PackedStringArray()
	_preview_cases_by_id.clear()
	_has_authoritative_preview = false
	_preview_error = (
			p_message.strip_edges() if not p_message.strip_edges().is_empty()
			else "Authoritative preview failed."
	)
	return true


## Applies a completed `gdtest profiles --json` document and detects profile configuration drift.
func apply_profiles_document(p_document: Dictionary[String, Variant]) -> bool:
	if str(p_document.get("status", "")) != "ok":
		return false
	var next_fingerprint: String = str(p_document.get("config_fingerprint", "")).strip_edges()
	var previous_fingerprint: String = _profiles_fingerprint
	if not next_fingerprint.is_empty():
		_profiles_fingerprint = next_fingerprint
	_profiles = CatalogProjector.extract_profile_summaries(p_document)
	_profiles_loaded = true
	_check_profile_drift(previous_fingerprint, next_fingerprint, true)
	return true


## Applies a completed `gdtest config show --json` or `config apply --json` document.
func apply_config_document(p_document: Dictionary[String, Variant]) -> bool:
	if str(p_document.get("status", "")) != "ok":
		return false
	var is_apply_document: bool = p_document.has("applied")
	var previous_fingerprint: String = _config_fingerprint
	var project_file: Dictionary[String, Variant] = Framing.to_string_dict(
			p_document.get("project_file")
	)
	if not project_file.is_empty():
		_config_file_exists = bool(project_file.get("exists", false))
		var revision: String = str(project_file.get("revision", "")).strip_edges()
		if not revision.is_empty():
			_config_file_revision = revision
	var next_revision: String = str(p_document.get("next_revision", "")).strip_edges()
	if not next_revision.is_empty():
		_config_file_revision = next_revision
	var next_fingerprint: String = str(p_document.get("config_fingerprint", "")).strip_edges()
	if not next_fingerprint.is_empty():
		_config_fingerprint = next_fingerprint
	if is_apply_document:
		_profiles_fingerprint = ""
		_preview_profiles_fingerprint = ""
	if p_document.has("profiles"):
		_profiles = CatalogProjector.extract_profile_summaries(p_document)
		_profiles_loaded = true
	var overrides: Dictionary[String, Variant] = Framing.to_string_dict(
			p_document.get("project_overrides")
	)
	if overrides.has("profiles") and typeof(overrides["profiles"]) == TYPE_DICTIONARY:
		_raw_profiles_map = Framing.to_string_dict(overrides["profiles"])
	else:
		_raw_profiles_map.clear()
	_check_profile_drift(previous_fingerprint, next_fingerprint, false)
	return true


## Builds the exact CLI positional selectors and flags for `gdtest list --json` preview.
func build_preview_cli_request() -> Dictionary[String, Variant]:
	var selectors: PackedStringArray = PackedStringArray()
	var extra_arguments: PackedStringArray = PackedStringArray(["--allow-empty"])
	if not _selected_profile_name.is_empty():
		extra_arguments.append("--profile")
		extra_arguments.append(_selected_profile_name)
	if not _selected_suite_id.is_empty():
		extra_arguments.append("--suite-id")
		extra_arguments.append(_selected_suite_id)
	var included_tags: PackedStringArray = get_included_tags()
	for tag_name: String in included_tags:
		extra_arguments.append("--tag")
		extra_arguments.append(tag_name)
	for tag_name: String in get_excluded_tags():
		extra_arguments.append("--exclude-tag")
		extra_arguments.append(tag_name)
	if not included_tags.is_empty():
		extra_arguments.append("--tag-match")
		extra_arguments.append(_tag_match_mode)
	if not _selected_directory.is_empty():
		selectors.append(_selected_directory)
	return {
		"revision": _selector_revision,
		"selectors": selectors,
		"extra_arguments": extra_arguments,
	}


## Returns whether the authoritative preview is fresh, error-free, and matched to current filters.
func is_preview_ready(p_result_store: TestResultStore) -> bool:
	return _check_preview_freshness_error(p_result_store).is_empty()


## Returns visible Explorer cases intersecting authoritative preview IDs with local filters.
func get_visible_cases(
		p_result_store: TestResultStore,
		p_search_text: String,
		p_failed_only: bool
) -> Array[Dictionary]:
	var candidate_ids: PackedStringArray = _resolve_authoritative_case_ids(p_result_store)
	var query: String = p_search_text.strip_edges().to_lower()
	var visible_rows: Array[Dictionary] = []
	var seen_ids: Dictionary[String, bool] = {}
	var order_index: int = 0
	for case_id: String in candidate_ids:
		if case_id.is_empty() or seen_ids.has(case_id):
			continue
		seen_ids[case_id] = true
		var row: Dictionary[String, Variant] = build_case_row(case_id, p_result_store, order_index)
		order_index += 1
		if p_failed_only and str(row.get("status", "unrun")) != "fail":
			continue
		if not query.is_empty() and not CatalogProjector.case_row_matches_query(row, query):
			continue
		visible_rows.append(row)
	if _sort_slowest_first:
		visible_rows.sort_custom(CatalogProjector.compare_slowest_first)
	return visible_rows


## Validates preview freshness and builds a fail-closed launch plan for visible or scoped subsets.
func build_launch_plan(
		p_result_store: TestResultStore,
		p_search_text: String,
		p_failed_only: bool,
		p_directory_filter: String = "",
		p_suite_id_filter: String = ""
) -> Dictionary[String, Variant]:
	if _preview_pending:
		return {
			"ok": false,
			"needs_refresh": false,
			"reason": "Waiting for authoritative test preview to finish.",
		}
	var freshness_error: String = _check_preview_freshness_error(p_result_store)
	if not freshness_error.is_empty():
		return { "ok": false, "needs_refresh": true, "reason": freshness_error }

	var rows: Array[Dictionary] = get_visible_cases(p_result_store, p_search_text, p_failed_only)
	var normalized_directory: String = CatalogProjector.normalize_directory_selector(
			p_directory_filter
	)
	var target_suite_id: String = p_suite_id_filter.strip_edges()
	var target_ids: PackedStringArray = PackedStringArray()
	var seen: Dictionary[String, bool] = {}
	var catalog_populated: bool = (
			p_result_store != null
			and not p_result_store.get_all_case_ids().is_empty()
	)
	var store_generation: int = (
			p_result_store.get_discovery_generation() if p_result_store != null
			else 0
	)
	var preview_ahead_of_store: bool = (
			_has_authoritative_preview
			and _preview_generation > 0
			and (_preview_generation > store_generation or store_generation <= 0)
	)
	for row_variant: Variant in rows:
		var row: Dictionary[String, Variant] = Framing.to_string_dict(row_variant)
		var case_id: String = str(row.get("id", ""))
		var file_path: String = str(row.get("file", ""))
		if (
				not normalized_directory.is_empty()
				and not CatalogProjector.file_in_directory(file_path, normalized_directory)
		):
			continue
		if not target_suite_id.is_empty() and not _case_row_in_suite(row, target_suite_id):
			continue
		if not SourceLocationResolver.is_valid_stable_case_id(case_id):
			return {
				"ok": false,
				"needs_refresh": true,
				"reason": (
						"Selection contains an invalid or ambiguous test ID ('%s'). Preview refreshed."
						% case_id
				),
			}
		if (
				catalog_populated
				and not p_result_store.has_case(case_id)
				and not (preview_ahead_of_store and _preview_cases_by_id.has(case_id))
		):
			return {
				"ok": false,
				"needs_refresh": true,
				"reason": (
						"Selected test '%s' is missing from current discovery. Preview refreshed."
						% case_id
				),
			}
		if not seen.has(case_id):
			seen[case_id] = true
			target_ids.append(case_id)
	if target_ids.is_empty():
		return { "ok": false, "needs_refresh": false, "reason": "No matching tests to run." }
	var expected_generation: int = (
			_preview_generation if _has_authoritative_preview
			else store_generation
	)
	var expected_fingerprint: String = (
			_preview_content_fingerprint if _has_authoritative_preview
			else p_result_store.get_discovery_content_fingerprint() if p_result_store != null
			else ""
	)
	return {
		"ok": true,
		"case_ids": target_ids,
		"selectors": target_ids,
		"extra_arguments": PackedStringArray(),
		"scope_label": format_scope_heading(p_result_store, p_search_text, p_failed_only),
		"revision": _selector_revision,
		"preview_generation": expected_generation,
		"preview_content_fingerprint": expected_fingerprint,
		"directory_filter": normalized_directory,
		"suite_id_filter": target_suite_id,
		"search_text": p_search_text,
		"failed_only": p_failed_only,
	}


## Builds recursive directory tree entries with recursive case counts from the full catalog.
func build_directory_entries(p_result_store: TestResultStore) -> Array[Dictionary]:
	return CatalogProjector.build_directory_entries(p_result_store)


## Builds disambiguated suite picker entries across all discovered root and nested suites.
func build_suite_options(p_result_store: TestResultStore) -> Array[Dictionary]:
	return CatalogProjector.build_suite_options(p_result_store)


## Builds deterministic project-wide tag facet counts from the full discovered catalog.
func build_tag_entries(p_result_store: TestResultStore) -> Array[Dictionary]:
	return CatalogProjector.build_tag_entries(p_result_store, _tag_states)


## Formats the dynamic Explorer main heading describing all active predicates.
func format_scope_heading(
		p_result_store: TestResultStore,
		p_search_text: String,
		p_failed_only: bool
) -> String:
	var parts: Array[String] = []
	if not _selected_profile_name.is_empty():
		parts.append("Profile: %s" % _selected_profile_name)
	if not _selected_directory.is_empty():
		parts.append(_selected_directory)
	if not _selected_suite_id.is_empty():
		parts.append(_resolve_suite_display_label(p_result_store, _selected_suite_id))
	var included_tags: PackedStringArray = get_included_tags()
	if not included_tags.is_empty():
		var include_parts: Array[String] = []
		for tag_name: String in included_tags:
			include_parts.append("+%s" % tag_name)
		var joined_includes: String = " · ".join(include_parts)
		if included_tags.size() > 1 and _tag_match_mode == "all":
			joined_includes += " (all)"
		parts.append(joined_includes)
	for tag_name: String in get_excluded_tags():
		parts.append("−%s" % tag_name)
	if p_failed_only:
		parts.append("Failed only")
	var trimmed_search: String = p_search_text.strip_edges()
	if not trimmed_search.is_empty():
		parts.append('"%s"' % trimmed_search)
	return " · ".join(parts) if not parts.is_empty() else "All tests"


## Validates a candidate profile name against the shared gdtest CLI profile naming contract.
static func validate_profile_name(p_name: String) -> String:
	return CatalogProjector.validate_profile_name(p_name)


## Builds the portable selection result `{ "ok", "error", "selection" }` without transient filters.
func build_portable_profile_selection() -> Dictionary[String, Variant]:
	var active_profile: Dictionary[String, Variant] = {}
	if not _selected_profile_name.is_empty():
		active_profile = _find_profile(_selected_profile_name)
		if active_profile.is_empty():
			return {
				"ok": false,
				"error": (
						"Active profile '%s' is not loaded or no longer exists in gdtest.json."
						% _selected_profile_name
				),
				"selection": {} as Dictionary[String, Variant],
			}
	return CatalogProjector.build_portable_profile_selection(
			active_profile,
			_selected_directory,
			_selected_suite_id,
			get_included_tags(),
			get_excluded_tags(),
			_tag_match_mode
	)


## Builds an atomic config patch saving `p_name` while preserving all other settings.
func build_save_profile_patch(
		p_name: String,
		p_description: String = ""
) -> Dictionary[String, Variant]:
	var portable_result: Dictionary[String, Variant] = build_portable_profile_selection()
	if not bool(portable_result.get("ok", false)):
		return {}
	return CatalogProjector.build_save_profile_patch(
			_config_file_revision,
			_raw_profiles_map,
			_profiles,
			p_name,
			p_description,
			Framing.to_string_dict(portable_result.get("selection"))
	)


func _mark_selector_changed() -> void:
	_selector_revision += 1
	_has_authoritative_preview = false
	_preview_case_ids = PackedStringArray()
	_preview_cases_by_id.clear()
	_preview_error = ""
	_scope_change_warning = ""
	_preview_stale_due_to_change = false


func _check_preview_freshness_error(p_result_store: TestResultStore) -> String:
	var reason: String = ""
	if _preview_pending:
		reason = "Authoritative preview is still updating."
	elif not _preview_error.is_empty():
		reason = "Preview failed: %s" % _preview_error
	elif _preview_stale_due_to_change:
		reason = (
				_scope_change_warning if not _scope_change_warning.is_empty()
				else "Preview is stale after scope change. Preview refreshed."
		)
	elif (
			_has_authoritative_preview and _preview_applied_revision != _selector_revision
			or has_cli_filters() and not _has_authoritative_preview
	):
		reason = (
				"Selection changed before preview completed. "
				+ "Preview refreshed — review updated scope before running."
		)
	elif not _selected_profile_name.is_empty():
		if _profiles_loaded and not has_profile(_selected_profile_name):
			reason = (
					"Profile '%s' no longer exists in gdtest.json. Preview refreshed."
					% _selected_profile_name
			)
		elif (
				(
						not _preview_config_fingerprint.is_empty()
						and not _config_fingerprint.is_empty()
						and _preview_config_fingerprint != _config_fingerprint
				)
				or (
						not _preview_profiles_fingerprint.is_empty()
						and not _profiles_fingerprint.is_empty()
						and _preview_profiles_fingerprint != _profiles_fingerprint
				)
		):
			reason = (
					"Profile configuration changed since this preview was computed. "
					+ "Preview refreshed — review updated scope before running."
			)
	if reason.is_empty() and p_result_store != null and _has_authoritative_preview:
		if _has_discovery_drift(
				p_result_store.get_discovery_generation(),
				p_result_store.get_discovery_content_fingerprint()
		):
			reason = (
					"Project discovery changed since this preview was computed. "
					+ "Preview refreshed — review updated scope before running."
			)
	return reason


func _has_discovery_drift(p_store_generation: int, p_store_fingerprint: String) -> bool:
	var effective_preview_generation: int = maxi(_preview_generation, _preview_baseline_generation)
	if (
			effective_preview_generation > 0
			and p_store_generation > 0
			and p_store_generation < effective_preview_generation
	):
		return false
	var generation_drifted: bool = (
			effective_preview_generation > 0
			and p_store_generation > effective_preview_generation
	)
	var fingerprint_drifted: bool = (
			not _preview_baseline_fingerprint.is_empty()
			and not p_store_fingerprint.is_empty()
			and _preview_baseline_fingerprint != p_store_fingerprint
	)
	return generation_drifted or fingerprint_drifted


func _ingest_preview_files(p_document: Dictionary[String, Variant]) -> void:
	var next_ids: PackedStringArray = PackedStringArray()
	var next_by_id: Dictionary[String, Dictionary] = {}
	for file_variant: Variant in Framing.array_field(p_document, "files"):
		if typeof(file_variant) != TYPE_DICTIONARY:
			continue
		var file_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(file_variant)
		var file_path: String = TestResultNormalizer.normalize_relative_path(
				str(file_dictionary.get("path", ""))
		)
		var root_suite: Dictionary[String, Variant] = Framing.to_string_dict(
				file_dictionary.get("suite")
		)
		var root_suite_name: String = str(root_suite.get("name", file_path.get_file()))
		var root_tags: PackedStringArray = TestResultNormalizer.to_string_array(
				Framing.array_field(root_suite, "tags")
		)
		for case_variant: Variant in Framing.array_field(file_dictionary, "cases"):
			if typeof(case_variant) != TYPE_DICTIONARY:
				continue
			var case_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(case_variant)
			var case_id: String = str(case_dictionary.get("id", "")).strip_edges()
			if case_id.is_empty():
				continue
			next_ids.append(case_id)
			next_by_id[case_id] = CatalogProjector.extract_case_metadata(
					case_dictionary,
					file_path,
					root_suite_name,
					root_tags
			)
	_preview_case_ids = next_ids
	_preview_cases_by_id = next_by_id


func _resolve_authoritative_case_ids(p_result_store: TestResultStore) -> PackedStringArray:
	if _has_authoritative_preview:
		return _preview_case_ids
	if has_cli_filters() or p_result_store == null:
		return PackedStringArray()
	return p_result_store.get_all_case_ids()


## Builds one isolated presentation row from authoritative metadata and live results.
func build_case_row(
		p_case_id: String,
		p_result_store: TestResultStore,
		p_order_index: int
) -> Dictionary[String, Variant]:
	var store_case: Dictionary[String, Variant] = p_result_store.get_case(
			p_case_id
	) if p_result_store != null else {} as Dictionary[String, Variant]
	var preview_metadata: Dictionary[String, Variant] = Framing.to_string_dict(
			_preview_cases_by_id[p_case_id]
	) if _preview_cases_by_id.has(
			p_case_id
	) else CatalogProjector.derive_metadata_from_store(p_case_id, store_case, p_result_store)
	var tags: PackedStringArray = preview_metadata.get("tags", PackedStringArray())
	if tags.is_empty():
		tags = TestResultNormalizer.to_string_array(Framing.array_field(store_case, "tags"))
	return {
		"id": p_case_id,
		"name": str(preview_metadata.get("name", store_case.get("name", p_case_id))),
		"file": str(preview_metadata.get("file", store_case.get("file", ""))),
		"line": int(preview_metadata.get("line", store_case.get("line", 0))),
		"column": int(preview_metadata.get("column", store_case.get("column", 0))),
		"suite_display": str(preview_metadata.get("suite_display", "")),
		"suite_id": str(preview_metadata.get("suite_id", "")),
		"suite_ids": preview_metadata.get("suite_ids", PackedStringArray()),
		"tags": tags,
		"inherited_tag_origins": Framing.to_string_dict(
				preview_metadata.get("inherited_tag_origins")
		),
		"status": str(store_case.get("status", "unrun")),
		"is_prior": bool(store_case.get("is_prior", false)),
		"is_only": bool(store_case.get("is_only", false)),
		"duration_ns": int(store_case.get("duration_ns", 0)),
		"order_index": p_order_index,
	}


func _case_row_in_suite(p_row: Dictionary[String, Variant], p_suite_id: String) -> bool:
	var row_suite_ids: PackedStringArray = p_row.get("suite_ids", PackedStringArray())
	for candidate: String in row_suite_ids:
		if candidate == p_suite_id:
			return true
	return str(p_row.get("suite_id", "")) == p_suite_id


func _resolve_suite_display_label(p_result_store: TestResultStore, p_suite_id: String) -> String:
	for option_variant: Variant in build_suite_options(p_result_store):
		var option: Dictionary[String, Variant] = Framing.to_string_dict(option_variant)
		if str(option.get("suite_id", "")) == p_suite_id:
			return str(option.get("display_path", p_suite_id))
	return p_suite_id


func _check_profile_drift(
		p_previous_fingerprint: String,
		p_next_fingerprint: String,
		p_is_profiles_domain: bool
) -> void:
	if _selected_profile_name.is_empty():
		return
	if _profiles_loaded and not has_profile(_selected_profile_name):
		_preview_stale_due_to_change = true
		_scope_change_warning = (
				"Selected profile '%s' was removed or renamed in gdtest.json. "
				+ "Refresh preview or choose another profile."
		) % _selected_profile_name
		return
	if _has_authoritative_preview and not p_next_fingerprint.is_empty():
		if p_is_profiles_domain:
			if _preview_profiles_fingerprint.is_empty():
				_preview_profiles_fingerprint = p_next_fingerprint
				return
		elif _preview_config_fingerprint.is_empty():
			_preview_config_fingerprint = p_next_fingerprint
			return
		if not p_previous_fingerprint.is_empty() and p_previous_fingerprint != p_next_fingerprint:
			_preview_stale_due_to_change = true
			_scope_change_warning = (
					"Project configuration changed while profile '%s' was active. "
					+ "Refresh preview before running."
			) % _selected_profile_name


func _find_profile(p_name: String) -> Dictionary[String, Variant]:
	for profile_variant: Variant in _profiles:
		var profile_entry: Dictionary[String, Variant] = Framing.to_string_dict(profile_variant)
		if str(profile_entry.get("name", "")) == p_name:
			return profile_entry
	return {}
