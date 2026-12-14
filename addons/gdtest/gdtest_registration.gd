## Builds dynamic suite and case registration records for GDTest.
class_name GDTestRegistration
extends RefCounted

## Maximum byte length of one declared tag token.
const MAX_TAG_LENGTH: int = 64
## Maximum number of effective tags on one file, suite, or case.
const MAX_TAGS_PER_SCOPE: int = 64


## Expands a Dictionary or Array parameter table into individual dynamic cases.
static func register_each(
		description: String,
		cases: Variant,
		callback: Callable,
		is_only: bool,
		timeout_seconds: float,
		effective_tags: Array[String],
		register_case: Callable,
		record_error: Callable
) -> void:
	if cases is Dictionary:
		var dictionary: Dictionary[Variant, Variant] = cases
		var names: Array[String] = []
		var rows: Dictionary[String, Variant] = {}
		for key: Variant in dictionary:
			var parameter_name: String = str(key)
			if parameter_name.is_empty():
				record_error.call("test_each parameter names must not be empty")
				continue
			if rows.has(parameter_name):
				record_error.call("duplicate test_each parameter name: " + parameter_name)
				continue
			rows[parameter_name] = dictionary[key]
			names.append(parameter_name)
		names.sort_custom(GDTestProbeLedger.utf8_less)
		for parameter_name: String in names:
			register_row(
					description,
					callback,
					rows[parameter_name],
					parameter_name,
					is_only,
					timeout_seconds,
					effective_tags,
					0,
					register_case,
					record_error
			)
		return
	if cases is Array:
		var array: Array[Variant] = cases
		for index: int in range(array.size()):
			register_row(
					description,
					callback,
					array[index],
					str(index),
					is_only,
					timeout_seconds,
					effective_tags,
					index + 1,
					register_case,
					record_error
			)
		return
	record_error.call("test_each cases must be a Dictionary or Array")


## Registers a nested suite into the definition tree and returns its metadata.
static func register_suite(
		dynamic_suites: Array[Variant],
		definition_roots: Array[Variant],
		active_definition: Dictionary[String, Variant],
		suite_stack: Array[GDTestSuiteInfo],
		suite_ordinals: Dictionary[String, int],
		location: Dictionary[String, Variant],
		default_file: String,
		name: String,
		callback: Callable,
		is_only: bool,
		effective_timeout: float,
		effective_tags: Array[String]
) -> GDTestSuiteInfo:
	var created: Dictionary[String, Variant] = create_suite_info(
			suite_stack,
			suite_ordinals,
			location,
			default_file,
			name,
			is_only,
			effective_timeout,
			effective_tags
	)
	var info: GDTestSuiteInfo = created["info"]
	dynamic_suites.append(created)
	var definition: Dictionary[String, Variant] = {
		"callback": callback,
		"info": info,
		"ancestors": suite_stack.duplicate(),
		"children": [],
	}
	if active_definition.is_empty():
		definition_roots.append(definition)
	else:
		var children: Variant = active_definition["children"]
		if children is Array:
			(children as Array[Variant]).append(definition)
	return info


## Creates a nested suite metadata object with a deterministic sibling-disambiguated ID.
static func create_suite_info(
		suite_stack: Array[GDTestSuiteInfo],
		suite_ordinals: Dictionary[String, int],
		location: Dictionary[String, Variant],
		default_file: String,
		name: String,
		is_only: bool,
		effective_timeout: float,
		effective_tags: Array[String]
) -> Dictionary[String, Variant]:
	var parent_id: String = suite_stack.back().id if not suite_stack.is_empty() else ""
	var sibling_key: String = str(parent_id.length()) + ":" + parent_id + name
	var sibling_ordinal: int = suite_ordinals.get(sibling_key, 0)
	suite_ordinals[sibling_key] = sibling_ordinal + 1
	var delimiter: String = "/" if not parent_id.is_empty() else ""
	var suite_id: String = parent_id + delimiter + GDTestProbeLedger.encode_component(
			name
	) + "@" + str(sibling_ordinal)
	var info := GDTestSuiteInfo.new(
			suite_id,
			name,
			str(location.get("file", default_file)),
			location.get("line", -1) as int,
			is_only,
			effective_timeout,
			effective_tags
	)
	return { "info": info, "parent_id": parent_id }


## Converts a JSON-decoded array of strings into a typed String array.
static func string_array(value: Variant) -> Array[String]:
	var result: Array[String] = []
	if value is Array:
		for item: Variant in value:
			if item is String:
				result.append(item as String)
	return result


## Validates and expands one dynamic parameter row before registering its case.
static func register_row(
		description: String,
		callback: Callable,
		row: Variant,
		parameter_name: String,
		is_only: bool,
		timeout_seconds: float,
		effective_tags: Array[String],
		ordinal: int,
		register_case: Callable,
		record_error: Callable
) -> void:
	if not row is Array:
		record_error.call("test_each row " + parameter_name + " must be an Array")
		return
	var parameters: Array[Variant] = []
	parameters.assign(row as Array[Variant])
	if callback.get_argument_count() != parameters.size():
		record_error.call(
				"test_each row %s has %d arguments; callback takes %d" % [
					parameter_name,
					parameters.size(),
					callback.get_argument_count(),
				]
		)
		return
	var display_name: String = "%s %d: %s" % [
		description,
		ordinal,
		str(parameters),
	] if ordinal > 0 else "%s [%s]" % [description, parameter_name]
	register_case.call(
			description,
			callback,
			parameters,
			parameter_name,
			is_only,
			display_name,
			timeout_seconds,
			effective_tags
	)


## Appends one immutable dynamic case record with stable identity and inherited suite metadata.
static func register_case(
		dynamic_cases: Array[Variant],
		case_ordinals: Dictionary[int, int],
		file: String,
		suite_stack: Array[GDTestSuiteInfo],
		location: Dictionary[String, Variant],
		description: String,
		callback: Callable,
		parameters: Array[Variant],
		parameter_name: String,
		is_only: bool,
		display_name: String,
		timeout_seconds: float,
		effective_tags: Array[String]
) -> void:
	var suite_path: Array[String] = []
	var inherited_only: bool = false
	for suite: GDTestSuiteInfo in suite_stack:
		suite_path.append(suite.name)
		inherited_only = inherited_only or suite.is_only
	var line: int = location.get("line", -1) as int
	var ordinal: int = case_ordinals.get(line, 0)
	case_ordinals[line] = ordinal + 1
	var full_name: Array[String] = suite_path.duplicate()
	full_name.append(description)
	var encoded_name: String = "/".join(full_name.map(GDTestProbeLedger.encode_component))
	var case_id: String = file.trim_prefix(
			"res://"
	) + "::dynamic@%d:%d[%s]" % [line, ordinal, encoded_name]
	dynamic_cases.append(
			{
				"id": case_id,
				"name": description if display_name.is_empty() else display_name,
				"file": str(location.get("file", file)),
				"line": line,
				"callback": callback,
				"parameters": parameters.duplicate(true),
				"parameter_name": parameter_name,
				"is_only": is_only or inherited_only,
				"timeout_seconds": timeout_seconds,
				"tags": effective_tags.duplicate(),
				"suite_path": suite_path,
				"suite_infos": suite_stack.duplicate(),
			}
	)


## Returns the innermost suite timeout or the file timeout when no dynamic suite is active.
static func inherited_timeout(
		suite_stack: Array[GDTestSuiteInfo],
		file_timeout_seconds: float
) -> float:
	if not suite_stack.is_empty():
		return suite_stack.back().timeout_seconds
	return file_timeout_seconds


## Validates one timeout override and resolves zero to its inherited value.
static func resolve_timeout(
		value: float,
		inherited: float,
		subject: String,
		record_error: Callable
) -> float:
	if not is_finite(value) or value < 0.0:
		record_error.call(subject + " timeout must be finite and non-negative")
		return inherited
	return inherited if value == 0.0 else value


## Returns the innermost suite effective tags or the file default tags when no suite is active.
static func inherited_tags(
		suite_stack: Array[GDTestSuiteInfo],
		file_tags: Array[String]
) -> Array[String]:
	if not suite_stack.is_empty():
		return suite_stack.back().tags
	return file_tags.duplicate()


## Validates local tags and merges them onto inherited tags in deterministic first-seen order.
static func resolve_tags(
		local_tags: Array[String],
		inherited: Array[String],
		subject: String,
		record_error: Callable
) -> Array[String]:
	var validated: Array[String] = validate_local_tags(local_tags, subject, record_error)
	return merge_tags(inherited, validated, subject, record_error)


## Validates one explicit tag list for syntax, bounds, and duplicate local declarations.
static func validate_local_tags(
		tags: Array[String],
		subject: String,
		record_error: Callable
) -> Array[String]:
	var validated: Array[String] = []
	if tags.size() > MAX_TAGS_PER_SCOPE:
		record_error.call(
				"%s tag count %d exceeds maximum %d" % [subject, tags.size(), MAX_TAGS_PER_SCOPE]
		)
		return validated
	var seen: Dictionary[String, bool] = {}
	for index: int in range(tags.size()):
		var tag: String = tags[index]
		var token_error: String = validate_tag(tag)
		if not token_error.is_empty():
			record_error.call("%s tags[%d]: %s" % [subject, index, token_error])
			continue
		if seen.has(tag):
			record_error.call('%s tags[%d]: duplicate tag "%s"' % [subject, index, tag])
			continue
		seen[tag] = true
		validated.append(tag)
	return validated


## Merges two validated tag lists in inheritance order while deduplicating first-seen entries.
static func merge_tags(
		base: Array[String],
		additions: Array[String],
		subject: String,
		record_error: Callable
) -> Array[String]:
	var merged: Array[String] = []
	var seen: Dictionary[String, bool] = {}
	for tag: String in base:
		if not seen.has(tag):
			seen[tag] = true
			merged.append(tag)
	for tag: String in additions:
		if not seen.has(tag):
			if merged.size() >= MAX_TAGS_PER_SCOPE:
				record_error.call(
						"%s effective tag count exceeds maximum %d" % [subject, MAX_TAGS_PER_SCOPE]
				)
				break
			seen[tag] = true
			merged.append(tag)
	return merged


## Parses and validates a JSON-decoded tag array carried on a test plan entry.
static func parse_plan_tags(
		value: Variant,
		subject: String,
		record_error: Callable
) -> Array[String]:
	if value == null:
		return []
	if not value is Array:
		record_error.call(subject + " tags must be an Array")
		return []
	var raw_tags: Array[Variant] = value
	var converted: Array[String] = []
	for index: int in range(raw_tags.size()):
		var item: Variant = raw_tags[index]
		if not item is String:
			record_error.call("%s tags[%d] must be a String" % [subject, index])
			continue
		converted.append(item as String)
	return validate_local_tags(converted, subject, record_error)


## Validates one tag token against the canonical lowercase ASCII grammar.
static func validate_tag(tag: String) -> String:
	var reason: String = ""
	var bytes: PackedByteArray = tag.to_utf8_buffer()
	if bytes.is_empty():
		reason = "tag must not be empty"
	elif bytes.size() > MAX_TAG_LENGTH:
		reason = 'tag "%s" length %d exceeds maximum %d bytes' % [tag, bytes.size(), MAX_TAG_LENGTH]
	else:
		for byte: int in bytes:
			if byte >= 65 and byte <= 90:
				reason = 'tag "%s" must use lowercase ASCII characters' % tag
				break
			if byte <= 32 or byte >= 127:
				reason = (
						'tag "%s" must not contain whitespace, control, or non-ASCII characters'
						% tag
				)
				break
			if not _is_tag_byte(byte):
				reason = 'tag "%s" contains unsupported character "%s"' % [tag, String.chr(byte)]
				break
		if (
				reason.is_empty()
				and (
						not _is_tag_alphanumeric(bytes[0])
						or not _is_tag_alphanumeric(bytes[bytes.size() - 1])
				)
		):
			reason = 'tag "%s" must begin and end with a lowercase ASCII letter or digit' % tag
	return reason


static func _is_tag_alphanumeric(byte: int) -> bool:
	return byte >= 97 and byte <= 122 or byte >= 48 and byte <= 57


static func _is_tag_byte(byte: int) -> bool:
	return _is_tag_alphanumeric(byte) or byte in [45, 95, 46, 47, 58]
