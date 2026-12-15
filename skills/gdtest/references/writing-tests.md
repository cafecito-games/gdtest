# Writing and Debugging Typed GDScript Tests

All `gdtest` tests extend `GDTest` in files matching `**/*.test.gd` (or the globs configured in `gdtest.json`). Write strictly typed GDScript with explicit parameter types, local types, and `-> void` return annotations so tests pass even under strict project warning profiles.

## 1. Method Tests and Core Assertions

Assertion argument order is always **actual first, expected second**:

```gdscript
extends GDTest


## Verifies direct assertions with actual-first argument order.
func test_core_assertions() -> void:
	var scores: Array[int] = [10, 20, 30]
	expect_equal(scores.size(), 3)
	expect_not_equal(scores[0], 99)
	expect_true(scores[2] > scores[0])
	expect_false(scores.is_empty())
	expect_contains(scores, 20)
	expect_does_not_contain(scores, 40)
	expect_approx(0.1 + 0.2, 0.3, 0.0001)
	expect_not_empty(scores)
	expect_null(null)
	expect_not_null(scores)
```

Available assertion families:

- Boolean: `expect`, `expect_not`, `expect_true`, `expect_false`
- Equality: `expect_equal`, `expect_not_equal` (calls `actual.equals(expected) -> bool` when present, else Godot `==`)
- Identity: `expect_same`, `expect_not_same` (`is_same`)
- Numeric tolerance: `expect_approx`, `expect_not_approx`
- Null / Empty / Containment: `expect_null`, `expect_not_null`, `expect_empty`, `expect_not_empty`, `expect_contains`, `expect_does_not_contain`
- Custom matchers: `expect_that(actual, matcher, message)`
- Explicit outcomes: `ok(message)`, `fail(message)`, `skip(message)`, `todo(message)` — **always `return` immediately after `skip()` or `todo()`**, because GDScript cannot unwind the test method automatically.

Cases with no assertion and no explicit outcome finish as `void`.

## 2. Parameterized Cases and Nested Suites

Use `<test>__cases()` for static method rows, and `suite()` with `define()`, `test()`, and `test_each()` for nested dynamic suites:

```gdscript
extends GDTest


## Supplies named rows; each key becomes part of the stable ID.
func test_adds__cases() -> Dictionary[String, Array]:
	return {
		"positive": [2, 3, 5],
		"zero": [0, 4, 4],
	}


## Verifies one parameterized addition row.
func test_adds(left: int, right: int, expected: int) -> void:
	expect_equal(left + right, expected)


## Registers nested suites and dynamic parameterized cases.
func suite() -> void:
	var damage_suite: Callable = func() -> void:
		test("reduces health", func() -> void:
			expect_equal(10 - 3, 7)
		)
		test_each(
				"clamps damage",
				{ "partial": [10, 4, 6], "lethal": [10, 25, 0] },
				func(start: int, amount: int, expected: int) -> void:
					expect_equal(maxi(start - amount, 0), expected)
		)
	define("combat", damage_suite)
```

- Named provider row stable ID: `<file>::test_adds[positive]`
- Indexed `Array` provider row stable ID: `<file>::test_adds[0]`
- Never guess dynamic IDs; read them from `gdtest list --json`.
- For temporary focus while debugging, use `test_*__only`, `test_only`, `define_only`, or `test_each_only`. Remove focus before committing (CI should run `--only forbid`).

## 3. Static `# @tags:` and Dynamic `tags` Inheritance

Tags must match `^[a-z0-9](?:[a-z0-9._:/-]*[a-z0-9])?$` (lowercase ASCII, max 64 bytes, no duplicates within a single declaration).

- **Static directives**: single-`#` comments `# @tags: tag1, tag2` placed in a contiguous comment block (no blank line) directly above top-level `class_name`/`extends` (file defaults) or above `func test_*` (method tags). Do **not** use `## @tags:` doc comments or place `# @tags:` above hooks, helpers, or `suite()`.
- **Dynamic tags**: trailing `tags: Array[String]` parameter on `define`, `define_only`, `test`, `test_only`, `test_each`, and `test_each_only`.
- **Inheritance order** (first-seen deduplication, no sibling leakage, no effect on stable IDs):
  `ancestor base file -> file -> outer suite -> inner suite -> case/method`

```gdscript
# @tags: smoke, unit
extends GDTest

var _last_tags: Array[String] = []


func before_case(case_info: GDTestCaseInfo) -> void:
	_last_tags = case_info.tags


# @tags: arithmetic
func test_tagged_method() -> void:
	expect_equal(_last_tags, ["smoke", "unit", "arithmetic"])


func suite() -> void:
	var melee_suite: Callable = func() -> void:
		var critical_case: Callable = func() -> void:
			expect_equal(_last_tags, ["smoke", "unit", "combat", "combat/melee", "fast"])
		test("critical hit", critical_case, false, 0.0, ["fast"])
	var combat_suite: Callable = func() -> void:
		define("melee", melee_suite, false, 0.0, ["combat/melee"])
	define("combat", combat_suite, false, 0.0, ["combat"])
```

## 4. Custom Matchers (`GDTestMatcher` + `expect_that`)

Subclass `GDTestMatcher`, implement `name() -> String` and `match(actual: Variant) -> GDTestMatchResult`, and return `GDTestMatchResult.matched()` or `GDTestMatchResult.unmatched(...)`:

```gdscript
extends GDTest


class IsInRange:
	extends GDTestMatcher

	var _minimum: int
	var _maximum: int


	func _init(minimum: int, maximum: int) -> void:
		_minimum = minimum
		_maximum = maximum


	func name() -> String:
		return "is_in_range"


	func match(actual: Variant) -> GDTestMatchResult:
		if not actual is int:
			return GDTestMatchResult.unmatched("expected int, got %s" % type_string(typeof(actual)))
		var value: int = actual
		if value >= _minimum and value <= _maximum:
			return GDTestMatchResult.matched()
		return GDTestMatchResult.unmatched(
				"value %d outside [%d, %d]" % [value, _minimum, _maximum],
				[_minimum, _maximum],
				true
		)


func test_matcher_checks_bounds() -> void:
	expect_that(42, IsInRange.new(0, 100), "health percentage")
```

## 5. Lifecycle Hooks

All hooks are optional and may `await`:

- `before_all() -> void` / `after_all() -> void` (once per test-file instance, or per shard when partitioned)
- `before_suite(suite_info: GDTestSuiteInfo) -> void` / `after_suite(suite_info: GDTestSuiteInfo) -> void`
- `before_case(case_info: GDTestCaseInfo) -> void` / `after_case(case_info: GDTestCaseInfo) -> void`
- Aliases `before_each` and `after_each` are accepted for `before_case`/`after_case`, but defining both names for the same phase in one file is a discovery error.

Instance fields persist across cases in the same file; reset mutable fields in `before_case` / `before_each`.

## 6. Async Helpers, Signal Probes, and Callback Probes

Built-in async helpers on `GDTest`:

- `await sleep(0.0)` waits one process frame; positive seconds wait a SceneTree timer.
- `await until(condition, timeout_seconds, interval_seconds)` polls until `true` or timeout (`OK` / `ERR_TIMEOUT`).
- `watch_signal(target.my_signal) -> GDTestSignalProbe` records signal emissions for the active case and auto-disconnects on teardown.
- `callback_probe(argument_count) -> GDTestCallbackProbe` supplies a typed-arity `Callable` (`probe.callback()`) for injected completion/error callbacks and auto-closes on teardown.
- Signal probes, callback probes, and generated doubles in the same case share one monotonic `GDTestInvocation.sequence` counter so tests can verify cross-source ordering.

```gdscript
extends GDTest


class AsyncCounter:
	extends RefCounted

	signal changed(total: int)

	var _total: int = 0


	func increment_async(tree: SceneTree, on_done: Callable) -> void:
		await tree.process_frame
		_total += 1
		changed.emit(_total)
		on_done.call(_total)


func test_signal_and_callback_order() -> void:
	var counter: AsyncCounter = AsyncCounter.new()
	var signals: GDTestSignalProbe = watch_signal(counter.changed)
	var done: GDTestCallbackProbe = callback_probe(1)

	counter.increment_async(get_tree(), done.callback())

	expect_true(await done.wait_until_count(1, 1.0))
	expect_equal(signals.emission_count(), 1)
	expect_equal(signals.arguments_at(0), [1])
	expect_equal(done.arguments_at(0), [1])
	expect_true(signals.emissions()[0].sequence < done.invocations()[0].sequence)
```

## 7. Scoped `autofree` and Leak Diagnostics

`autofree(node)` registers a `Node` with the active scope (`case`, `suite`, or `file`) and returns it inline so `gdtest` frees it automatically when that scope ends (in reverse registration order). Pending `queue_free()` calls drain for one process frame before leak detection runs.

```gdscript
extends GDTest

var _container: Node


func before_suite(_suite_info: GDTestSuiteInfo) -> void:
	_container = autofree(Node.new())
	_container.name = "SuiteContainer"
	get_tree().root.add_child(_container)


func test_attaches_and_autofrees_child() -> void:
	var timer: Timer = autofree(Timer.new())
	_container.add_child(timer)
	expect_true(timer.is_inside_tree())
	expect_equal(_container.get_child_count(), 1)
```

When a test fails with `assertion: "leak"`:

- **`kind: "stray"`**: a node remained attached to `SceneTree` after scope teardown. Wrap it in `autofree(...)` or free it in `after_case` / `after_suite`.
- **`kind: "orphan"`**: an unparented `Node` was allocated (`Node.new()`) and never added to the tree or freed. Wrap it in `autofree(...)` or call `.free()`.
- Adjust project-wide exemptions only deliberately in `gdtest.json` under `leak_check` (`policy`: `"fail"` | `"warn"` | `"off"`, `ignore`: `["res://path.gd", "ClassName"]`).

## 8. Ahead-of-Time Generated Test Doubles

`gdtest` generates typed subclass doubles ahead of time from `gdtest.json`:

```json
{
  "test_doubles": [
    {
      "source": "src/inventory.gd",
      "output": "tests/doubles/inventory_double.gd",
      "class_name": "InventoryDouble"
    }
  ]
}
```

Generate or verify freshness:

```sh
./addons/gdtest/gdtest generate doubles
./addons/gdtest/gdtest generate doubles --check
```

Use the double inside a test with `double_context()` (never construct a double outside an active case):

```gdscript
func test_inventory_double_behaviour() -> void:
	var inventory: InventoryDouble = InventoryDouble.new(double_context(), 3)
	inventory.gdtest.add.then_return(true)
	inventory.gdtest.add.then_return(false)

	expect_true(inventory.add("apple", 1))
	expect_false(inventory.add("pear", 1))
	expect_equal(inventory.gdtest.add.call_count(), 2)
	expect_equal(inventory.gdtest.add.calls()[0].arguments, ["apple", 1])
```

Controllers support `then_return(...)`, `then_answer(callable)`, `then_call_real()`, `calls()`, `call_count()`, and `reset()`. Queued behaviors consume FIFO and the last remaining behavior is sticky; any unconfigured call fails the case at the caller's line.

## 9. Debugging Walkthrough: Failure to Fix to Rerun

Suppose `tests/pricing.test.gd` fails:

```gdscript
extends GDTest


func test_applies_percentage_discount() -> void:
	var calculator: PriceCalculator = PriceCalculator.new()
	expect_equal(calculator.apply_discount(100, 15), 85)
```

1. **Discover exact IDs**:
   ```sh
   ./addons/gdtest/gdtest list --json tests/pricing.test.gd
   ```
   Locate `"id": "tests/pricing.test.gd::test_applies_percentage_discount"`.
2. **Run the exact failing case**:
   ```sh
   ./addons/gdtest/gdtest run -- 'tests/pricing.test.gd::test_applies_percentage_discount'
   ```
   Output reports exit `1`, the assertion location `res://tests/pricing.test.gd:6`, and `actual: 115, expected: 85`.
3. **Diagnose in production source**:
   Open `src/price_calculator.gd` and find `return price + discount` instead of `return price - discount`.
4. **Fix the source**, then **rerun the exact failing ID** first:
   ```sh
   ./addons/gdtest/gdtest run -- 'tests/pricing.test.gd::test_applies_percentage_discount'
   ```
   Confirm exit `0` (`1 passed`).
5. **Broaden verification**:
   ```sh
   ./addons/gdtest/gdtest run tests/pricing.test.gd
   ./addons/gdtest/gdtest run
   ```
   Confirm the full file and project suite pass, and report exact scope and counts.

## 10. Further Reading

- [Public API Specification](https://github.com/cafecito-games/gdtest/blob/main/api-spec.md)
- [Runnable Examples](https://github.com/cafecito-games/gdtest/tree/main/examples/basic)
- [Vest Migration Guide](https://github.com/cafecito-games/gdtest/blob/main/docs/vest-migration.md)
