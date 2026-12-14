## Pure catalog facet projections, suite disambiguation, and profile patch builders for Explorer.
@tool
extends RefCounted

## Pure UTF-8 and JSON framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Pure normalization helper script.
const TestResultNormalizer = preload("res://addons/gdtest_editor/test_result_normalizer.gd")
## Structured test catalog and prior-result reconciliation store script.
const TestResultStore = preload("res://addons/gdtest_editor/test_result_store.gd")


## Normalizes a project-relative directory selector to trailing-slash form or empty for root.
static func normalize_directory_selector(p_directory: String) -> String:
	var cleaned: String = TestResultNormalizer.normalize_relative_path(p_directory)
	if cleaned.is_empty() or cleaned == ".":
		return ""
	if not cleaned.ends_with("/"):
		cleaned += "/"
	return cleaned


## Returns the parent directory with trailing slash for `p_file_path`, or empty at project root.
static func directory_of_file(p_file_path: String) -> String:
	var slash_index: int = p_file_path.rfind("/")
	if slash_index <= 0:
		return ""
	return p_file_path.substr(0, slash_index + 1)


## Returns whether `p_file_path` resides recursively inside `p_directory`.
static func file_in_directory(p_file_path: String, p_directory: String) -> bool:
	return TestResultNormalizer.normalize_relative_path(p_file_path).begins_with(p_directory)


## Builds recursive directory tree entries with recursive case counts from the full catalog.
static func build_directory_entries(p_result_store: TestResultStore) -> Array[Dictionary]:
	var total_cases: int = 0
	var file_counts_by_directory: Dictionary[String, int] = {}
	if p_result_store != null:
		for file_path: String in p_result_store.get_file_paths():
			var file_entry: Dictionary[String, Variant] = p_result_store.get_file_entry(file_path)
			var count: int = Framing.array_field(file_entry, "case_ids").size()
			total_cases += count
			var directory_path: String = directory_of_file(file_path)
			if directory_path.is_empty():
				continue
			var segments: PackedStringArray = directory_path.trim_suffix("/").split("/", false)
			var accumulated: String = ""
			for segment: String in segments:
				accumulated += segment + "/"
				file_counts_by_directory[accumulated] = int(
						file_counts_by_directory.get(accumulated, 0)
				) + count

	var entries: Array[Dictionary] = [
		{
			"path": "",
			"label": "All directories",
			"depth": 0,
			"total_count": total_cases,
			"is_all": true,
		},
	]
	if file_counts_by_directory.is_empty():
		return entries

	var all_directories: Array[String] = []
	for directory_path: String in file_counts_by_directory.keys():
		all_directories.append(directory_path)
	all_directories.sort()

	var collapse_prefix: String = _compute_collapsible_root_prefix(all_directories, p_result_store)
	for directory_path: String in all_directories:
		if directory_path == collapse_prefix:
			continue
		var relative_display: String = directory_path.substr(
				collapse_prefix.length()
		) if not collapse_prefix.is_empty() else directory_path
		var segments: PackedStringArray = relative_display.trim_suffix("/").split("/", false)
		var leaf_label: String = (
				segments[segments.size() - 1] + "/" if not segments.is_empty()
				else directory_path
		)
		entries.append(
				{
					"path": directory_path,
					"label": leaf_label,
					"depth": segments.size(),
					"total_count": int(file_counts_by_directory[directory_path]),
					"is_all": false,
				}
		)
	return entries


## Builds disambiguated suite picker entries across all discovered root and nested suites.
static func build_suite_options(p_result_store: TestResultStore) -> Array[Dictionary]:
	var total_cases: int = p_result_store.get_all_case_ids().size() if p_result_store != null else 0
	var options: Array[Dictionary] = [
		{
			"suite_id": "",
			"display_path": "All suites",
			"label": "All suites",
			"file": "",
			"case_count": total_cases,
		},
	]
	if p_result_store == null:
		return options

	var collected: Array[Dictionary] = []
	var seen_suite_ids: Dictionary[String, int] = {}
	var display_counts: Dictionary[String, int] = {}
	for file_path: String in p_result_store.get_file_paths():
		var file_entry: Dictionary[String, Variant] = p_result_store.get_file_entry(file_path)
		var root_name: String = str(file_entry.get("suite_name", file_path.get_file()))
		var file_case_ids: Array[Variant] = Framing.array_field(file_entry, "case_ids")
		if not seen_suite_ids.has(file_path):
			seen_suite_ids[file_path] = collected.size()
			collected.append(
					{
						"suite_id": file_path,
						"display_path": root_name,
						"file": file_path,
						"case_count": file_case_ids.size(),
					}
			)
			display_counts[root_name] = int(display_counts.get(root_name, 0)) + 1

		for case_id_variant: Variant in file_case_ids:
			var case_entry: Dictionary[String, Variant] = p_result_store.get_case(
					str(case_id_variant)
			)
			var prefix_segments: Array[String] = [root_name]
			for suite_variant: Variant in Framing.array_field(case_entry, "suites"):
				if typeof(suite_variant) != TYPE_DICTIONARY:
					continue
				var suite_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(
						suite_variant
				)
				var nested_id: String = str(suite_dictionary.get("id", "")).strip_edges()
				var nested_name: String = str(suite_dictionary.get("name", "")).strip_edges()
				if nested_id.is_empty() or nested_name.is_empty():
					continue
				prefix_segments.append(nested_name)
				var canonical_id: String = "%s::%s" % [file_path, nested_id]
				var display_path: String = " / ".join(prefix_segments)
				if not seen_suite_ids.has(canonical_id):
					seen_suite_ids[canonical_id] = collected.size()
					collected.append(
							{
								"suite_id": canonical_id,
								"display_path": display_path,
								"file": file_path,
								"case_count": 1,
							}
					)
					display_counts[display_path] = int(display_counts.get(display_path, 0)) + 1
				else:
					var existing_index: int = int(seen_suite_ids[canonical_id])
					collected[existing_index]["case_count"] = int(
							collected[existing_index]["case_count"]
					) + 1

	for item_variant: Variant in collected:
		var item: Dictionary[String, Variant] = Framing.to_string_dict(item_variant)
		var display_path: String = str(item["display_path"])
		var file_path: String = str(item["file"])
		item["label"] = "%s  (%s)" % [
			display_path,
			file_path,
		] if int(display_counts.get(display_path, 0)) > 1 else display_path
		options.append(item)
	return options


## Builds deterministic project-wide tag facet counts from the full discovered catalog.
static func build_tag_entries(
		p_result_store: TestResultStore,
		p_tag_states: Dictionary[String, int]
) -> Array[Dictionary]:
	var tag_counts: Dictionary[String, int] = {}
	if p_result_store != null:
		for case_id: String in p_result_store.get_all_case_ids():
			var case_entry: Dictionary[String, Variant] = p_result_store.get_case(case_id)
			var seen_on_case: Dictionary[String, bool] = {}
			for tag_variant: Variant in Framing.array_field(case_entry, "tags"):
				var tag_name: String = str(tag_variant).strip_edges()
				if tag_name.is_empty() or seen_on_case.has(tag_name):
					continue
				seen_on_case[tag_name] = true
				tag_counts[tag_name] = int(tag_counts.get(tag_name, 0)) + 1
	for active_tag: String in p_tag_states.keys():
		if not tag_counts.has(active_tag):
			tag_counts[active_tag] = 0

	var sorted_tags: Array[String] = []
	for tag_name: String in tag_counts.keys():
		sorted_tags.append(tag_name)
	sorted_tags.sort()

	var entries: Array[Dictionary] = []
	for tag_name: String in sorted_tags:
		entries.append(
				{
					"name": tag_name,
					"count": int(tag_counts[tag_name]),
					"state": int(p_tag_states.get(tag_name, 0)),
				}
		)
	return entries


## Extracts normalized suite hierarchy, tags, and inherited tag origin metadata for one case.
static func extract_case_metadata(
		p_case_dictionary: Dictionary[String, Variant],
		p_file_path: String,
		p_root_suite_name: String,
		p_root_tags: PackedStringArray
) -> Dictionary[String, Variant]:
	var suite_segments: Array[String] = [p_root_suite_name]
	var suite_ids: PackedStringArray = PackedStringArray([p_file_path])
	var inherited_origins: Dictionary[String, String] = {}
	for root_tag: String in p_root_tags:
		if not inherited_origins.has(root_tag):
			inherited_origins[root_tag] = p_root_suite_name
	var innermost_suite_id: String = p_file_path
	for suite_variant: Variant in Framing.array_field(p_case_dictionary, "suites"):
		if typeof(suite_variant) != TYPE_DICTIONARY:
			continue
		var suite_dictionary: Dictionary[String, Variant] = Framing.to_string_dict(suite_variant)
		var nested_name: String = str(suite_dictionary.get("name", "")).strip_edges()
		var nested_id: String = str(suite_dictionary.get("id", "")).strip_edges()
		if not nested_name.is_empty():
			suite_segments.append(nested_name)
		var current_display: String = " / ".join(suite_segments)
		if not nested_id.is_empty():
			innermost_suite_id = "%s::%s" % [p_file_path, nested_id]
			suite_ids.append(innermost_suite_id)
		for suite_tag_variant: Variant in Framing.array_field(suite_dictionary, "tags"):
			var suite_tag: String = str(suite_tag_variant).strip_edges()
			if not suite_tag.is_empty() and not inherited_origins.has(suite_tag):
				inherited_origins[suite_tag] = current_display
	var location: Dictionary[String, Variant] = Framing.to_string_dict(
			p_case_dictionary.get("location")
	)
	return {
		"id": str(p_case_dictionary.get("id", "")),
		"name": str(p_case_dictionary.get("name", "")),
		"file": p_file_path,
		"line": int(location.get("line", 0)),
		"column": int(location.get("column", 0)),
		"suite_display": " / ".join(suite_segments),
		"suite_id": innermost_suite_id,
		"suite_ids": suite_ids,
		"tags": TestResultNormalizer.to_string_array(
				Framing.array_field(p_case_dictionary, "tags")
		),
		"inherited_tag_origins": inherited_origins,
	}


## Validates a candidate profile name against the shared gdtest CLI profile naming contract.
static func validate_profile_name(p_name: String) -> String:
	if p_name.is_empty():
		return "Profile name must not be empty."
	if p_name.to_utf8_buffer().size() > 128:
		return "Profile name exceeds maximum 128 bytes."
	if p_name.strip_edges() != p_name:
		return "Profile name must not begin or end with whitespace."
	for index: int in range(p_name.length()):
		var code_point: int = p_name.unicode_at(index)
		if code_point < 32 or code_point == 127:
			return "Profile name must not contain control characters."
	return ""


## Extracts validated profile summaries from a `profiles --json` or `config ... --json` document.
static func extract_profile_summaries(p_document: Dictionary[String, Variant]) -> Array[Dictionary]:
	var summaries: Array[Dictionary] = []
	for item_variant: Variant in Framing.array_field(p_document, "profiles"):
		if typeof(item_variant) != TYPE_DICTIONARY:
			continue
		var item: Dictionary[String, Variant] = Framing.to_string_dict(item_variant)
		if not str(item.get("name", "")).strip_edges().is_empty():
			summaries.append(item)
	return summaries


## Builds the portable profile selection object (never storing transient `Failed only` or search).
## Returns `{ "ok": bool, "error": String, "selection": Dictionary }` and fails closed if a
## `Profile ∩ CLI` intersection cannot be represented losslessly as one flat profile.
static func build_portable_profile_selection(
		p_active_profile: Dictionary[String, Variant],
		p_selected_directory: String,
		p_selected_suite_id: String,
		p_included_tags: PackedStringArray,
		p_excluded_tags: PackedStringArray,
		p_tag_match_mode: String
) -> Dictionary[String, Variant]:
	var base_selectors: Array[String] = []
	var base_suites: Array[String] = []
	var base_suite_ids: Array[String] = []
	var name_filter: String = ""
	var base_tags: Array[String] = []
	var base_exclude_tags: Array[String] = []
	var base_tag_match: String = "any"

	if not p_active_profile.is_empty():
		var base_selection: Dictionary[String, Variant] = Framing.to_string_dict(
				p_active_profile.get("selection")
		)
		_append_unique_strings(base_selectors, Framing.array_field(base_selection, "selectors"))
		_append_unique_strings(base_suites, Framing.array_field(base_selection, "suites"))
		_append_unique_strings(base_suite_ids, Framing.array_field(base_selection, "suite_ids"))
		name_filter = str(base_selection.get("name", ""))
		_append_unique_strings(base_tags, Framing.array_field(base_selection, "tags"))
		_append_unique_strings(
				base_exclude_tags,
				Framing.array_field(base_selection, "exclude_tags")
		)
		if str(base_selection.get("tag_match", "any")).strip_edges().to_lower() == "all":
			base_tag_match = "all"

	var selectors_result: Dictionary[String, Variant] = _intersect_profile_selectors(
			base_selectors,
			normalize_directory_selector(p_selected_directory)
	)
	if not bool(selectors_result.get("ok", false)):
		return {
			"ok": false,
			"error": str(selectors_result.get("error", "")),
			"selection": {} as Dictionary[String, Variant],
		}

	var suites_result: Dictionary[String, Variant] = _intersect_profile_suites(
			base_suites,
			base_suite_ids,
			p_selected_suite_id.strip_edges()
	)
	if not bool(suites_result.get("ok", false)):
		return {
			"ok": false,
			"error": str(suites_result.get("error", "")),
			"selection": {} as Dictionary[String, Variant],
		}

	var explorer_tags: Array[String] = []
	for tag_name: String in p_included_tags:
		var trimmed_tag: String = tag_name.strip_edges()
		if not trimmed_tag.is_empty() and not explorer_tags.has(trimmed_tag):
			explorer_tags.append(trimmed_tag)
	var explorer_tag_match: String = (
			"all" if p_tag_match_mode.strip_edges().to_lower() == "all"
			else "any"
	)
	var tags_result: Dictionary[String, Variant] = _intersect_profile_tags(
			base_tags,
			base_tag_match,
			explorer_tags,
			explorer_tag_match
	)
	if not bool(tags_result.get("ok", false)):
		return {
			"ok": false,
			"error": str(tags_result.get("error", "")),
			"selection": {} as Dictionary[String, Variant],
		}

	var exclude_tags: Array[String] = base_exclude_tags.duplicate()
	for tag_name: String in p_excluded_tags:
		var trimmed_tag: String = tag_name.strip_edges()
		if not trimmed_tag.is_empty() and not exclude_tags.has(trimmed_tag):
			exclude_tags.append(trimmed_tag)

	var selectors: Array[String] = selectors_result.get("selectors", [] as Array[String])
	var suites: Array[String] = suites_result.get("suites", [] as Array[String])
	var suite_ids: Array[String] = suites_result.get("suite_ids", [] as Array[String])
	var tags: Array[String] = tags_result.get("tags", [] as Array[String])
	var match_mode: String = str(tags_result.get("tag_match", "any"))

	var portable: Dictionary[String, Variant] = {}
	if not selectors.is_empty():
		portable["selectors"] = selectors
	if not suites.is_empty():
		portable["suites"] = suites
	if not suite_ids.is_empty():
		portable["suite_ids"] = suite_ids
	if not name_filter.is_empty():
		portable["name"] = name_filter
	if not tags.is_empty():
		portable["tags"] = tags
	if not exclude_tags.is_empty():
		portable["exclude_tags"] = exclude_tags
	if not tags.is_empty() or match_mode == "all":
		portable["tag_match"] = match_mode
	return { "ok": true, "error": "", "selection": portable }


## Builds an atomic `gdtest config apply` patch preserving every other profile and setting.
static func build_save_profile_patch(
		p_expected_revision: String,
		p_raw_profiles_map: Dictionary[String, Variant],
		p_profiles: Array[Dictionary],
		p_name: String,
		p_description: String,
		p_portable_selection: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var merged_profiles: Dictionary[String, Variant] = {}
	if not p_raw_profiles_map.is_empty():
		for existing_name: String in p_raw_profiles_map.keys():
			merged_profiles[existing_name] = p_raw_profiles_map[existing_name]
	else:
		for profile_variant: Variant in p_profiles:
			var profile_entry: Dictionary[String, Variant] = Framing.to_string_dict(profile_variant)
			var existing_name: String = str(profile_entry.get("name", ""))
			if not existing_name.is_empty():
				merged_profiles[existing_name] = _profile_summary_to_config_object(profile_entry)

	var next_profile: Dictionary[String, Variant] = Framing.clone_dict(p_portable_selection)
	var trimmed_description: String = p_description.strip_edges()
	if not trimmed_description.is_empty():
		next_profile["description"] = trimmed_description
	merged_profiles[p_name] = next_profile
	return { "expected_revision": p_expected_revision, "set": { "profiles": merged_profiles } }


## Groups ordered Explorer case rows by canonical suite ID for the suite-grouped table.
static func group_cases_by_suite(p_visible_cases: Array[Dictionary]) -> Array[Dictionary]:
	var groups: Array[Dictionary] = []
	var group_indices: Dictionary[String, int] = {}
	for row_variant: Variant in p_visible_cases:
		var row: Dictionary[String, Variant] = Framing.to_string_dict(row_variant)
		var suite_id: String = str(row.get("suite_id", ""))
		var suite_display: String = str(row.get("suite_display", ""))
		var file_path: String = str(row.get("file", ""))
		var group_key: String = suite_id if not suite_id.is_empty() else "%s::%s" % [
			file_path,
			suite_display,
		]
		if not group_indices.has(group_key):
			group_indices[group_key] = groups.size()
			groups.append(
					{
						"suite_id": suite_id if not suite_id.is_empty() else file_path,
						"suite_display": (
								suite_display if not suite_display.is_empty()
								else file_path.get_file()
						),
						"file": file_path,
						"cases": [] as Array[Dictionary],
					}
			)
		var group_index: int = int(group_indices[group_key])
		var group_entry: Dictionary[String, Variant] = Framing.to_string_dict(groups[group_index])
		var cases: Array[Dictionary] = group_entry["cases"] as Array[Dictionary]
		cases.append(row)
		group_entry["cases"] = cases
		groups[group_index] = group_entry
	return groups


static func _compute_collapsible_root_prefix(
		p_all_directories: Array[String],
		p_result_store: TestResultStore
) -> String:
	var top_level_directories: Array[String] = []
	for directory_path: String in p_all_directories:
		if directory_path.trim_suffix("/").split("/", false).size() == 1:
			top_level_directories.append(directory_path)
	if top_level_directories.size() != 1:
		return ""
	var candidate_root: String = top_level_directories[0]
	var has_subdirectory: bool = false
	for directory_path: String in p_all_directories:
		if directory_path != candidate_root and directory_path.begins_with(candidate_root):
			has_subdirectory = true
			break
	if not has_subdirectory or p_result_store == null:
		return ""
	for file_path: String in p_result_store.get_file_paths():
		var file_directory: String = directory_of_file(file_path)
		if file_directory.is_empty() or file_directory == candidate_root:
			return ""
	return candidate_root


static func _intersect_profile_selectors(
		p_base_selectors: Array[String],
		p_explorer_directory: String
) -> Dictionary[String, Variant]:
	if p_base_selectors.is_empty():
		var only_explorer: Array[String] = []
		if not p_explorer_directory.is_empty():
			only_explorer.append(p_explorer_directory)
		return { "ok": true, "error": "", "selectors": only_explorer }
	if p_explorer_directory.is_empty():
		return { "ok": true, "error": "", "selectors": p_base_selectors.duplicate() }
	if p_base_selectors.size() == 1 and _is_directory_selector(p_base_selectors[0]):
		var base_directory: String = normalize_directory_selector(p_base_selectors[0])
		if (
				base_directory.is_empty()
				or p_explorer_directory == base_directory
				or p_explorer_directory.begins_with(base_directory)
		):
			return { "ok": true, "error": "", "selectors": [p_explorer_directory] as Array[String] }
		return {
			"ok": false,
			"error": (
					"Cannot save directory '%s' narrowed on top of profile selector '%s' "
					+ "losslessly as a single flat profile. Select a child directory inside '%s' "
					+ "or clear the active profile first."
			) % [p_explorer_directory, p_base_selectors[0], base_directory],
			"selectors": [] as Array[String],
		}
	return {
		"ok": false,
		"error": (
				"Cannot represent the intersection of profile selectors [%s] with directory '%s' "
				+ "losslessly as a single flat profile. Clear the active profile to save this "
				+ "directory directly."
		) % [", ".join(PackedStringArray(p_base_selectors)), p_explorer_directory],
		"selectors": [] as Array[String],
	}


static func _intersect_profile_suites(
		p_base_suites: Array[String],
		p_base_suite_ids: Array[String],
		p_explorer_suite_id: String
) -> Dictionary[String, Variant]:
	var base_has_suites: bool = not p_base_suites.is_empty() or not p_base_suite_ids.is_empty()
	if not base_has_suites:
		var only_suite_ids: Array[String] = []
		if not p_explorer_suite_id.is_empty():
			only_suite_ids.append(p_explorer_suite_id)
		return {
			"ok": true,
			"error": "",
			"suites": [] as Array[String],
			"suite_ids": only_suite_ids,
		}
	if p_explorer_suite_id.is_empty():
		return {
			"ok": true,
			"error": "",
			"suites": p_base_suites.duplicate(),
			"suite_ids": p_base_suite_ids.duplicate(),
		}
	if (
			p_base_suites.is_empty()
			and p_base_suite_ids.size() == 1
			and p_base_suite_ids[0] == p_explorer_suite_id
	):
		return {
			"ok": true,
			"error": "",
			"suites": [] as Array[String],
			"suite_ids": [p_explorer_suite_id] as Array[String],
		}
	return {
		"ok": false,
		"error": (
				"Cannot represent the intersection of the active profile's suite filters with "
				+ "suite '%s' losslessly as a single flat profile. Clear the active profile first."
		) % p_explorer_suite_id,
		"suites": [] as Array[String],
		"suite_ids": [] as Array[String],
	}


static func _intersect_profile_tags(
		p_base_tags: Array[String],
		p_base_tag_match: String,
		p_explorer_tags: Array[String],
		p_explorer_tag_match: String
) -> Dictionary[String, Variant]:
	if p_base_tags.is_empty():
		return {
			"ok": true,
			"error": "",
			"tags": p_explorer_tags.duplicate(),
			"tag_match": p_explorer_tag_match,
		}
	if p_explorer_tags.is_empty():
		return {
			"ok": true,
			"error": "",
			"tags": p_base_tags.duplicate(),
			"tag_match": p_base_tag_match,
		}
	var base_is_conjunctive: bool = p_base_tag_match == "all" or p_base_tags.size() == 1
	var explorer_is_conjunctive: bool = p_explorer_tag_match == "all" or p_explorer_tags.size() == 1
	if base_is_conjunctive and explorer_is_conjunctive:
		var combined: Array[String] = p_base_tags.duplicate()
		for tag_name: String in p_explorer_tags:
			if not combined.has(tag_name):
				combined.append(tag_name)
		return { "ok": true, "error": "", "tags": combined, "tag_match": "all" }
	return {
		"ok": false,
		"error": (
				"Cannot represent the intersection of profile tags (%s, match=%s) with Explorer "
				+ "tags (%s, match=%s) losslessly as a single flat profile. Switch to Match all "
				+ "or clear the active profile first."
		) % [
			", ".join(PackedStringArray(p_base_tags)),
			p_base_tag_match,
			", ".join(PackedStringArray(p_explorer_tags)),
			p_explorer_tag_match,
		],
		"tags": [] as Array[String],
		"tag_match": "any",
	}


static func _is_directory_selector(p_selector: String) -> bool:
	var trimmed: String = p_selector.strip_edges()
	if trimmed.is_empty():
		return false
	if trimmed.contains("::") or trimmed.to_lower().ends_with(".gd"):
		return false
	if trimmed.contains("*") or trimmed.contains("?") or trimmed.contains("["):
		return false
	return true


static func _profile_summary_to_config_object(
		p_summary: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var selection: Dictionary[String, Variant] = Framing.to_string_dict(p_summary.get("selection"))
	var result: Dictionary[String, Variant] = {}
	var description: String = str(p_summary.get("description", "")).strip_edges()
	if not description.is_empty():
		result["description"] = description
	for key: String in ["selectors", "suites", "suite_ids", "tags", "exclude_tags"]:
		var values: Array[Variant] = Framing.array_field(selection, key)
		if not values.is_empty():
			var string_list: Array[String] = []
			for value_variant: Variant in values:
				string_list.append(str(value_variant))
			result[key] = string_list
	var name_value: String = str(selection.get("name", ""))
	if not name_value.is_empty():
		result["name"] = name_value
	var tag_match: String = str(selection.get("tag_match", "any"))
	if tag_match == "all" or not Framing.array_field(selection, "tags").is_empty():
		result["tag_match"] = tag_match
	return result


## Derives Explorer case metadata from a baseline `TestResultStore` record when preview lacks it.
static func derive_metadata_from_store(
		p_case_id: String,
		p_store_case: Dictionary[String, Variant],
		p_result_store: TestResultStore
) -> Dictionary[String, Variant]:
	var file_path: String = str(p_store_case.get("file", ""))
	var file_entry: Dictionary[String, Variant] = p_result_store.get_file_entry(
			file_path
	) if p_result_store != null else {} as Dictionary[String, Variant]
	var root_name: String = str(file_entry.get("suite_name", file_path.get_file()))
	var root_tags: PackedStringArray = TestResultNormalizer.to_string_array(
			Framing.array_field(file_entry, "tags")
	)
	return extract_case_metadata(
			{
				"id": p_case_id,
				"name": str(p_store_case.get("name", p_case_id)),
				"location": {
					"file": file_path,
					"line": int(p_store_case.get("line", 0)),
					"column": int(p_store_case.get("column", 0)),
				},
				"suites": p_store_case.get("suites", [] as Array[Dictionary]),
				"tags": p_store_case.get("tags", PackedStringArray()),
			},
			file_path,
			root_name,
			root_tags
	)


## Returns whether `p_row` matches the lowercased local search query `p_query`.
static func case_row_matches_query(p_row: Dictionary[String, Variant], p_query: String) -> bool:
	if str(p_row.get("name", "")).to_lower().contains(p_query):
		return true
	if str(p_row.get("suite_display", "")).to_lower().contains(p_query):
		return true
	if str(p_row.get("file", "")).to_lower().contains(p_query):
		return true
	for tag_variant: Variant in Framing.array_field(p_row, "tags"):
		if str(tag_variant).to_lower().contains(p_query):
			return true
	return false


## Comparator ordering Explorer case rows by descending duration with stable order tie-break.
static func compare_slowest_first(p_left: Variant, p_right: Variant) -> bool:
	var left_row: Dictionary[String, Variant] = Framing.to_string_dict(p_left)
	var right_row: Dictionary[String, Variant] = Framing.to_string_dict(p_right)
	var left_duration: int = int(left_row.get("duration_ns", 0))
	var right_duration: int = int(right_row.get("duration_ns", 0))
	if left_duration != right_duration:
		return left_duration > right_duration
	return int(left_row.get("order_index", 0)) < int(right_row.get("order_index", 0))


static func _append_unique_strings(p_target: Array[String], p_values: Array[Variant]) -> void:
	for item_variant: Variant in p_values:
		var text: String = str(item_variant).strip_edges()
		if not text.is_empty() and not p_target.has(text):
			p_target.append(text)
