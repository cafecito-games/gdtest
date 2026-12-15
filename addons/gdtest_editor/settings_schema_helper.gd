## Schema defaults, normalization, value comparison, and canonical JSON formatting for Settings.
@tool
extends RefCounted

## Pure typed dictionary and framing helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

## Canonical top-level `gdtest.json` key order matching `internal/config/inspect.go`.
const CANONICAL_PROJECT_KEYS: PackedStringArray = [
	"tests",
	"benchmarks",
	"exclude",
	"linked_roots",
	"godot",
	"jobs",
	"warm_workers",
	"worker_idle_timeout",
	"worker_max_runs",
	"case_timeout",
	"only_mode",
	"partition",
	"leak_check",
	"test_doubles",
	"profiles",
]

## Editable project setting field keys covered by the Settings form and minimal patches.
const EDITABLE_PROJECT_KEYS: PackedStringArray = [
	"tests",
	"benchmarks",
	"exclude",
	"linked_roots",
	"godot",
	"jobs",
	"warm_workers",
	"worker_idle_timeout",
	"worker_max_runs",
	"case_timeout",
	"only_mode",
	"partition",
	"leak_check.policy",
	"leak_check.ignore",
]

## Canonical read-only user `config.json` key order matching `internal/config/inspect.go`.
const CANONICAL_USER_KEYS: PackedStringArray = [
	"max_workers",
	"memory_budget_mb",
	"worker_max_age",
	"log_level",
	"godot",
	"cache_max_age",
	"cache_manifest_max_age",
	"cache_max_bytes",
]


## Returns the built-in default effective project configuration map.
static func default_effective_project() -> Dictionary[String, Variant]:
	return {
		"tests": ["**/*.test.gd"],
		"benchmarks": ["**/*.bench.gd"],
		"exclude": [".godot/**"],
		"linked_roots": [],
		"godot": "godot",
		"jobs": 0,
		"warm_workers": 1,
		"worker_idle_timeout": "2m0s",
		"worker_max_runs": 100,
		"case_timeout": "30s",
		"only_mode": "auto",
		"partition": "file",
		"leak_check.policy": "fail",
		"leak_check.ignore": [],
	}


## Returns the built-in default read-only effective user configuration map.
static func default_effective_user() -> Dictionary[String, Variant]:
	return {
		"max_workers": 4,
		"memory_budget_mb": 0,
		"worker_max_age": "30m0s",
		"log_level": "info",
		"godot": "godot",
		"cache_max_age": "168h0m0s",
		"cache_manifest_max_age": "24h0m0s",
		"cache_max_bytes": 2147483648,
	}


## Flattens the nested `effective` object from `config show|validate|apply` into editable keys.
static func flatten_effective_project(
		p_effective: Dictionary[String, Variant]
) -> Dictionary[String, Variant]:
	var flat: Dictionary[String, Variant] = {
		"tests": to_string_array(p_effective.get("tests", ["**/*.test.gd"])),
		"benchmarks": to_string_array(p_effective.get("benchmarks", ["**/*.bench.gd"])),
		"exclude": to_string_array(p_effective.get("exclude", [".godot/**"])),
		"linked_roots": to_string_array(p_effective.get("linked_roots", [])),
		"godot": str(p_effective.get("godot", "godot")),
		"jobs": int(p_effective.get("jobs", 0)),
		"warm_workers": int(p_effective.get("warm_workers", 1)),
		"worker_idle_timeout": str(p_effective.get("worker_idle_timeout", "2m0s")),
		"worker_max_runs": int(p_effective.get("worker_max_runs", 100)),
		"case_timeout": str(p_effective.get("case_timeout", "30s")),
		"only_mode": str(p_effective.get("only_mode", "auto")),
		"partition": str(p_effective.get("partition", "file")),
	}
	var leak_check: Dictionary[String, Variant] = Framing.to_string_dict(
			p_effective.get("leak_check")
	)
	flat["leak_check.policy"] = str(leak_check.get("policy", "fail"))
	flat["leak_check.ignore"] = to_string_array(leak_check.get("ignore", []))
	return flat


## Resolves the inherited user or built-in default value for one editable project field.
static func resolve_inherited_fallback(
		p_field_key: String,
		p_user_effective: Dictionary[String, Variant],
		p_schema_constraints: Dictionary[String, Variant]
) -> Variant:
	var fallback: Variant = default_effective_project().get(p_field_key, "")
	if p_field_key == "godot" and p_user_effective.has("godot"):
		fallback = str(p_user_effective["godot"])
	else:
		var constraint: Dictionary[String, Variant] = Framing.to_string_dict(
				p_schema_constraints.get(p_field_key)
		)
		if constraint.has("default"):
			var default_value: Variant = constraint["default"]
			if is_string_array_field(p_field_key):
				fallback = to_string_array(default_value)
			elif is_integer_field(p_field_key):
				fallback = int(default_value)
			else:
				fallback = str(default_value)
	return fallback


## Formats a raw project overrides dictionary into canonical 2-space indented JSON.
static func format_project_overrides_json(p_overrides: Dictionary[String, Variant]) -> String:
	if p_overrides.is_empty():
		return "{}\n"
	var entries: PackedStringArray = PackedStringArray()
	for key: String in CANONICAL_PROJECT_KEYS:
		if not p_overrides.has(key):
			continue
		var value: Variant = int(p_overrides[key]) if is_integer_field(key) else p_overrides[key]
		var rendered_value: String = JSON.stringify(value, "  ", false)
		var indented_lines: PackedStringArray = PackedStringArray()
		var raw_lines: PackedStringArray = rendered_value.split("\n")
		for index: int in range(raw_lines.size()):
			if index == 0:
				indented_lines.append('  "%s": %s' % [key, raw_lines[index]])
			else:
				indented_lines.append("  " + raw_lines[index])
		entries.append("\n".join(indented_lines))
	if entries.is_empty():
		return "{}\n"
	return "{\n%s\n}\n" % ",\n".join(entries)


## Extracts structured config diagnostic dictionaries from a CLI document.
static func extract_diagnostics(p_document: Dictionary[String, Variant]) -> Array[Dictionary]:
	var extracted: Array[Dictionary] = []
	for item_variant: Variant in Framing.array_field(p_document, "diagnostics"):
		if typeof(item_variant) == TYPE_DICTIONARY:
			extracted.append(Framing.to_string_dict(item_variant))
	return extracted


## Returns whether `p_field` names a project form field that can display inline errors.
static func is_known_error_field(p_field: String) -> bool:
	return EDITABLE_PROJECT_KEYS.has(p_field)


## Returns the built-in enum choices for `p_field_key`, or empty if not an enum field.
static func default_enum_options(p_field_key: String) -> PackedStringArray:
	match p_field_key:
		"partition":
			return PackedStringArray(["file", "suite", "case"])
		"only_mode":
			return PackedStringArray(["auto", "ignore", "require", "forbid"])
		"leak_check.policy":
			return PackedStringArray(["fail", "warn", "off"])
	return PackedStringArray()


## Formats a concise summary of pending `set` and `reset` keys in canonical order.
static func format_pending_patch_summary(
		p_draft_set: Dictionary[String, Variant],
		p_draft_reset: PackedStringArray
) -> String:
	var parts: PackedStringArray = PackedStringArray()
	if not p_draft_set.is_empty():
		var set_keys: PackedStringArray = PackedStringArray()
		for field_key: String in EDITABLE_PROJECT_KEYS:
			if p_draft_set.has(field_key):
				set_keys.append(field_key)
		if not set_keys.is_empty():
			parts.append("set: %s" % ", ".join(set_keys))
	if not p_draft_reset.is_empty():
		var reset_keys: PackedStringArray = PackedStringArray()
		for field_key: String in EDITABLE_PROJECT_KEYS:
			if p_draft_reset.has(field_key):
				reset_keys.append(field_key)
		if not reset_keys.is_empty():
			parts.append("reset: %s" % ", ".join(reset_keys))
	return "  ·  ".join(parts)


## Builds the minimal project-only JSON patch (`expected_revision?`, `set?`, `reset?`).
static func build_minimal_patch(
		p_loaded_revision: String,
		p_draft_set: Dictionary[String, Variant],
		p_draft_reset: PackedStringArray,
		p_include_expected_revision: bool = true
) -> Dictionary[String, Variant]:
	var patch: Dictionary[String, Variant] = {}
	if p_include_expected_revision:
		patch["expected_revision"] = p_loaded_revision
	if not p_draft_set.is_empty():
		var set_object: Dictionary[String, Variant] = {}
		for field_key: String in EDITABLE_PROJECT_KEYS:
			if p_draft_set.has(field_key):
				var value: Variant = p_draft_set[field_key]
				if typeof(value) == TYPE_ARRAY:
					set_object[field_key] = Framing.to_variant_array(value)
				else:
					set_object[field_key] = value
		if not set_object.is_empty():
			patch["set"] = set_object
	if not p_draft_reset.is_empty():
		var reset_list: Array[String] = []
		for field_key: String in EDITABLE_PROJECT_KEYS:
			if p_draft_reset.has(field_key):
				reset_list.append(field_key)
		if not reset_list.is_empty():
			patch["reset"] = reset_list
	return patch


## Returns whether `p_field_key` is explicitly overridden in `p_project_overrides`.
static func has_saved_override(
		p_project_overrides: Dictionary[String, Variant],
		p_field_key: String
) -> bool:
	if p_field_key == "leak_check.policy":
		return Framing.to_string_dict(p_project_overrides.get("leak_check")).has("policy")
	if p_field_key == "leak_check.ignore":
		return Framing.to_string_dict(p_project_overrides.get("leak_check")).has("ignore")
	return p_project_overrides.has(p_field_key)


## Extracts the typed saved override value for `p_field_key` from `p_project_overrides`.
static func get_saved_override_value(
		p_project_overrides: Dictionary[String, Variant],
		p_field_key: String
) -> Variant:
	if p_field_key == "leak_check.policy":
		var leak_override: Dictionary[String, Variant] = Framing.to_string_dict(
				p_project_overrides.get("leak_check")
		)
		return str(leak_override.get("policy", "fail"))
	if p_field_key == "leak_check.ignore":
		var leak_override: Dictionary[String, Variant] = Framing.to_string_dict(
				p_project_overrides.get("leak_check")
		)
		return to_string_array(leak_override.get("ignore", []))
	var raw_value: Variant = p_project_overrides.get(p_field_key)
	if is_string_array_field(p_field_key):
		return to_string_array(raw_value)
	if is_integer_field(p_field_key):
		return int(raw_value)
	return str(raw_value)


## Returns whether `p_field_key` expects an integer value.
static func is_integer_field(p_field_key: String) -> bool:
	return (
			p_field_key == "jobs"
			or p_field_key == "warm_workers"
			or p_field_key == "worker_max_runs"
	)


## Returns whether `p_field_key` expects a comma-separated string array value.
static func is_string_array_field(p_field_key: String) -> bool:
	return (
			p_field_key == "tests"
			or p_field_key == "benchmarks"
			or p_field_key == "exclude"
			or p_field_key == "linked_roots"
			or p_field_key == "leak_check.ignore"
	)


## Returns whether `p_field_key` expects an enum choice value.
static func is_enum_field(p_field_key: String) -> bool:
	return (
			p_field_key == "partition"
			or p_field_key == "only_mode"
			or p_field_key == "leak_check.policy"
	)


## Splits comma-separated pattern or path input into a trimmed string array.
static func parse_comma_list(p_raw_text: String) -> Array[String]:
	var trimmed: String = p_raw_text.strip_edges()
	var result: Array[String] = []
	if trimmed.is_empty():
		return result
	for part: String in trimmed.split(","):
		var cleaned: String = part.strip_edges()
		if not cleaned.is_empty():
			result.append(cleaned)
	return result


## Converts any JSON array variant into a typed `Array[String]`.
static func to_string_array(p_value: Variant) -> Array[String]:
	var result: Array[String] = []
	for item: Variant in Framing.to_variant_array(p_value):
		result.append(str(item))
	return result


## Validates that `p_text` is a strict base-10 integer string with optional leading `-`.
static func is_strict_integer_string(p_text: String) -> bool:
	if p_text.is_empty():
		return false
	var start_index: int = 1 if p_text.begins_with("-") else 0
	if start_index >= p_text.length():
		return false
	for index: int in range(start_index, p_text.length()):
		var code: int = p_text.unicode_at(index)
		if code < 48 or code > 57:
			return false
	return true


## Returns the canonical base-10 integer string for `p_text`, or empty if invalid or out of range.
static func normalize_strict_integer_string(p_text: String) -> String:
	if not is_strict_integer_string(p_text):
		return ""
	var is_negative: bool = p_text.begins_with("-")
	var digits: String = p_text.substr(1) if is_negative else p_text
	var first_non_zero: int = 0
	while first_non_zero < digits.length() - 1 and digits.unicode_at(first_non_zero) == 48:
		first_non_zero += 1
	var normalized_digits: String = digits.substr(first_non_zero)
	if normalized_digits.length() > 19:
		return ""
	if normalized_digits.length() == 19:
		var max_digits: String = "9223372036854775808" if is_negative else "9223372036854775807"
		if normalized_digits > max_digits:
			return ""
	var normalized: String = (
			"0" if normalized_digits == "0"
			else "-" + normalized_digits if is_negative
			else normalized_digits
	)
	var parsed: int = normalized.to_int()
	if str(parsed) != normalized:
		return ""
	return normalized


## Performs value equality across scalar and string-array project configuration values.
static func values_equal(p_left: Variant, p_right: Variant) -> bool:
	var left_type: int = typeof(p_left)
	var right_type: int = typeof(p_right)
	if left_type == TYPE_ARRAY or right_type == TYPE_ARRAY:
		var left_array: Array[Variant] = Framing.to_variant_array(p_left)
		var right_array: Array[Variant] = Framing.to_variant_array(p_right)
		if left_array.size() != right_array.size():
			return false
		for index: int in range(left_array.size()):
			if str(left_array[index]) != str(right_array[index]):
				return false
		return true
	if left_type == TYPE_INT and right_type == TYPE_INT:
		return int(p_left) == int(p_right)
	return str(p_left) == str(p_right)
