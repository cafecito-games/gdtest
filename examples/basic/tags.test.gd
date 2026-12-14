# @tags: smoke, unit
## Demonstrates file, suite, method, and generated-row test tags.
extends GDTest

var _last_case_tags: Array[String] = []


## Captures the effective tags visible to case hooks.
func before_case(case_info: GDTestCaseInfo) -> void:
	_last_case_tags = case_info.tags


## Verifies a static method inheriting file defaults plus a method tag.
# @tags: arithmetic
func test_tagged_addition() -> void:
	expect_equal(2 + 2, 4)
	expect_equal(_last_case_tags, ["smoke", "unit", "arithmetic"])


## Supplies parameterized rows that inherit file and method tags.
# gdkit:ignore = function-name
func test_tagged_rows__cases() -> Dictionary[String, Array]:
	return { "positive": [2, 3, 5], "zero": [0, 4, 4] }


## Verifies parameterized method rows inherit file and method tags.
# @tags: arithmetic/table
func test_tagged_rows(left: int, right: int, expected: int) -> void:
	expect_equal(left + right, expected)
	expect_equal(_last_case_tags, ["smoke", "unit", "arithmetic/table"])


## Registers nested dynamic suites and rows with inherited tags.
func suite() -> void:
	var melee_suite: Callable = func() -> void:
		var critical_case: Callable = func() -> void:
			expect_equal(_last_case_tags, ["smoke", "unit", "combat", "combat/melee", "fast"])
		test("deals critical damage", critical_case, false, 0.0, ["fast"])
		var combo_case: Callable = func(hits: int, expected: int) -> void:
			expect_equal(hits * 10, expected)
		test_each(
				"scales combo",
				{ "hit_1": [1, 10], "hit_2": [2, 20] },
				combo_case,
				false,
				0.0,
				["combo"]
		)
	var combat_suite: Callable = func() -> void:
		define("melee", melee_suite, false, 0.0, ["combat/melee"])
	define("combat", combat_suite, false, 0.0, ["combat"])
