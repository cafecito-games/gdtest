## Resolves project, file, and method case-timeout policy for the worker.
class_name GDTestWorkerTimeouts
extends RefCounted


## Returns whether a reflected method is an executable test rather than a reserved provider.
static func is_test_method(method_name: String) -> bool:
	return (
			method_name.begins_with("test_")
			and not method_name.ends_with("__cases")
			and not method_name.ends_with("__timeout")
	)


## Resolves a prepared case's effective timeout in seconds.
static func case_timeout_seconds(case_plan: Dictionary[String, Variant], inherited: float) -> float:
	return case_plan.get("timeout_seconds", inherited)


## Converts the plan's nanosecond timeout into the worker's microsecond deadline.
static func plan_timeout_usec(plan: Dictionary[String, Variant], default_timeout_usec: int) -> int:
	var case_timeout_ns: int = plan.get("case_timeout_ns", 0)
	if case_timeout_ns <= 0:
		return default_timeout_usec
	return maxi(1, case_timeout_ns / 1000)


## Configures one test instance with its validated file-level timeout and default tags.
static func configure_file(
		instance: GDTest,
		tree: SceneTree,
		path: String,
		failure_sink: Callable,
		plan_timeout_usec: int,
		file_plan: Dictionary[String, Variant],
		errors: Array[Variant]
) -> float:
	var file_tags: Array[String] = parse_file_tags(file_plan, path, errors)
	var file_timeout_seconds: float = float(plan_timeout_usec) / 1000000.0
	instance._gdtest_configure(tree, path, failure_sink, file_timeout_seconds, file_tags)
	if instance.has_method("get_case_timeout"):
		var timeout_value: Variant = instance.call(&"get_case_timeout")
		if timeout_value is float:
			var float_value: float = timeout_value
			if is_finite(float_value) and float_value >= 0.0:
				if float_value > 0.0:
					file_timeout_seconds = float_value
				instance._gdtest_configure(
						tree,
						path,
						failure_sink,
						file_timeout_seconds,
						file_tags
				)
				return file_timeout_seconds
		instance._gdtest_record_discovery_error(
				"get_case_timeout must synchronously return a finite non-negative float"
		)
	instance._gdtest_configure(tree, path, failure_sink, file_timeout_seconds, file_tags)
	return file_timeout_seconds


## Evaluates one reserved method timeout provider or returns the inherited value.
static func method_timeout(
		instance: GDTest,
		provider_name: StringName,
		inherited: float,
		discovery_errors: Array[Variant]
) -> float:
	if not instance.has_method(provider_name):
		return inherited
	var value: Variant = instance.call(provider_name)
	if value is float:
		var float_value: float = value
		if is_finite(float_value) and float_value >= 0.0:
			return inherited if float_value == 0.0 else float_value
	discovery_errors.append(
			{
				"message": str(
						provider_name
				) + " must synchronously return a finite non-negative float",
			}
	)
	return inherited


## Extracts and validates file-level default tags from a file plan entry.
static func parse_file_tags(
		file_plan: Dictionary[String, Variant],
		path: String,
		errors: Array[Variant]
) -> Array[String]:
	var record_error: Callable = func(text: String) -> void:
		errors.append({ "message": text, "location": { "file": path, "line": -1 } })
	return GDTestRegistration.parse_plan_tags(file_plan.get("tags", null), "file", record_error)


## Merges file default tags with declared static method tags onto a base case plan.
static func apply_method_tags(
		base_case: Dictionary[String, Variant],
		instance: GDTest,
		method_name: String,
		errors: Array[Variant]
) -> void:
	var record_error: Callable = func(text: String) -> void:
		errors.append(
				{
					"message": text,
					"location": {
						"file": str(base_case.get("file", instance._gdtest_file)),
						"line": base_case.get("line", -1) as int,
					},
				}
		)
	var declared: Array[String] = GDTestRegistration.parse_plan_tags(
			base_case.get("tags", null),
			method_name,
			record_error
	)
	base_case["tags"] = GDTestRegistration.merge_tags(
			instance._gdtest_file_tags,
			declared,
			method_name,
			record_error
	)


## Returns the total parameter count declared on a reflected method dictionary.
static func argument_count(method: Dictionary[String, Variant]) -> int:
	var arguments: Variant = method.get("args", [])
	return (arguments as Array[Variant]).size() if arguments is Array else 0


## Returns the number of required parameters on a reflected method dictionary.
static func required_argument_count(method: Dictionary[String, Variant]) -> int:
	var defaults: Variant = method.get("default_args", [])
	return argument_count(
			method
	) - ((defaults as Array[Variant]).size() if defaults is Array else 0)


## Reports whether a provider argument value is compatible with a reflected parameter type.
static func argument_matches(value: Variant, argument: Dictionary[String, Variant]) -> bool:
	var expected_type: int = argument.get("type", TYPE_NIL)
	var usage: int = argument.get("usage", 0)
	if expected_type == TYPE_NIL or usage & PROPERTY_USAGE_NIL_IS_VARIANT != 0:
		return true
	if value == null and expected_type == TYPE_OBJECT:
		return true
	return typeof(value) == expected_type
