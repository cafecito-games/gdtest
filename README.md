<div align="center">

<img src="docs/assets/mascot.svg" alt="The gdtest mascot: a blue aardvark sniffing out a bug" width="280">

# gdtest

**Fast, typed, isolated GDScript tests for Godot 4.7.**

A Go CLI and a warm, user-level daemon, with persistent headless Godot workers.
Your test runs skip the engine boot and get results back in milliseconds.

[![CI](https://github.com/cafecito-games/gdtest/actions/workflows/ci.yml/badge.svg)](https://github.com/cafecito-games/gdtest/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/cafecito-games/gdtest?sort=semver)](https://github.com/cafecito-games/gdtest/releases)
[![Godot 4.7](https://img.shields.io/badge/Godot-4.7-478cbf?logo=godotengine&logoColor=white)](https://godotengine.org)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

[Getting started](docs/getting-started.md) ·
[Godot editor tour](#godot-editor-tour) ·
[Agent skill](#agent-skill) ·
[API specification](api-spec.md) ·
[CI setup](docs/ci.md) ·
[Migrating from Vest](docs/vest-migration.md)

</div>

---

```gdscript
extends GDTest


## Verifies the inventory total.
func test_total() -> void:
	expect_equal(2 + 2, 4)
```

```console
$ ./addons/gdtest/gdtest run
1 passed, 0 failed, 0 errors, 0 skipped, 0 todo, 0 void, 0 canceled
```

## Why gdtest?

- **⚡ Warm by default.** A user-level daemon keeps headless Godot workers alive between runs, so
  the engine doesn't boot again for each run. On the reference machine, a complete warm CLI
  invocation has a median of about **28 ms** ([measurements](docs/performance.md)).
- **🧱 Isolated.** Every Git worktree gets its own worker, and each lane gets its own `user://`
  storage. Two dirty worktrees can run tests at the same time without sharing state.
- **🎯 Affected tests only.** Pass the files you changed with `--affected` and gdtest runs only the
  tests that depend on them. When it can't be sure, such as with an unknown dynamic load, it runs
  more tests, never fewer.
- **🔒 Typed.** Tests, providers, hooks, probes, and generated doubles are all statically typed
  GDScript.
- **🤖 CI-ready.** Exit codes are stable, `--report-format junit` and `--report-format jsonl`
  (`--json`) emit standard CI and machine reports (to stdout or `--report-file`), and `--no-daemon`
  runs everything in the foreground for hermetic builds.
- **🔁 Easy to adopt.** `gdtest migrate vest` converts an existing Vest suite mechanically and
  reports anything it could not convert, with the exact location.

## Install

Install a versioned release as a host development tool with gpm:

```sh
gpm init # only when addons.toml does not exist
gpm add --name gdtest \
  --source github-release \
  --repo cafecito-games/gdtest \
  --version <tag> \
  --host-tool
```

`--host-tool` writes `platforms = []`. Mobile and web export targets then skip the gdtest binaries,
and gpm still installs the executable for your host. Commit `addons.toml` and `addons.lock`, but
not `.gpm-state.toml`. Then run the project-local executable; no global install is needed:

```sh
./addons/gdtest/gdtest run
```

<details>
<summary>Older gpm, CI installs, and platform support</summary>

`--host-tool` requires gpm 0.6.0 or newer. With an older gpm, add the equivalent manifest entry
and run `gpm install`:

```toml
[addons.gdtest]
source = "github-release"
repo = "cafecito-games/gdtest"
version = "<tag>"
platforms = []
```

CI and disposable worktrees can use `gpm install --host-only`. For ordinary CI installs, always
use `gpm install`, never `gpm update`.

Releases cover macOS and Linux on arm64 and x86_64. Windows release slices are on hold until the
user-level daemon has a validated Windows transport and Windows CI coverage.

</details>

## Godot editor tour

Want a native runner inside Godot 4.7? Add the optional `gdtest_editor` companion pinned to the same
release tag as `gdtest`, enable **gdtest Tests** in **Project → Project Settings → Plugins**, and
open the **Tests** tab in the bottom panel beside **Output**. CLI-only projects never install or
load editor UI code; see the [editor workspace guide](docs/editor-plugin.md) for the exact `gpm`
install commands, shortcuts, and troubleshooting.

Every screenshot below is captured live in Godot 4.7.2 on the packaged **Ember Vale** fixture.

### 1. Catch a failure beside your script

Run the suite from the compact **Tests** dock while keeping your GDScript source visible above.
Clicking `applies armor damage` shows `Expected 10` vs `Actual 13` (`expect_equal failed`) alongside
a clickable `tests/combat/weapons.test.gd:14` link that jumps straight to line 14 in Script Editor.

![Compact Tests dock in Godot 4.7 beside weapons.test.gd line 14 showing 8 passed and 1 failed, with applies armor damage selected and Expected 10 versus Actual 13](docs/assets/editor/compact-failure.png)

*Run `All tests` (`8 passed · 1 failed`), inspect the failing assertion diff, and jump straight to `tests/combat/weapons.test.gd:14`.*

### 2. Fix the bug and rerun only what failed

Fix `apply_damage` in `src/combat_math.gd` (`return health - damage`) and click **Rerun failed**.
The toolbar switches to `Failed (1) · 1 passed` and disables **Rerun failed** once the failure clears.
Only `applies armor damage` reran (`5 ms`, `1 assertion passed.`); the other 8 cases in
`weapons.test.gd`, `combat_compat.test.gd`, and `items.test.gd` remain visible with a `prior` badge
until your next full run so fresh and carried-over results are never mixed up.

![Compact Tests dock in Godot 4.7 beside the fixed src/combat_math.gd showing Failed (1) with 1 passed for applies armor damage, Rerun failed disabled, and unrelated tests marked prior](docs/assets/editor/compact-fixed.png)

*Click **Rerun failed** after fixing `src/combat_math.gd` — only the previously failing test runs, while unaffected tests stay clearly labeled `prior`.*

### 3. Expand to Explorer for tags, suites, watch mode, and saved profiles

Click **Expand** to switch into the four-tab workspace (`Explorer`, `Summary`, `Benchmarks`,
`Settings`), and **Restore dock** whenever you want your compact panel height back. In **Explorer**,
combine directory, canonical suite, profile, and tri-state tag filters (`+smoke · -slow`) backed by
`gdtest list --json`: here `4 of 9 tests` (`3 passed · 1 failed`) match across `Combat / Edge cases`
and `Inventory / Edge cases`, updating the primary action to **Run 4 matching**.

- **Opt-in watch mode:** Starts in **Manual** mode with zero background processes. Switch the
  **Watch** dropdown to **Watch affected** (`gdtest watch --watch-mode affected`) to rerun only
  tests affected by edits within your active scope, and click **Stop** at any time.
- **Portable profiles:** Click **Save profile...** to save a directory, suite, or tag filter into
  `gdtest.json` (such as `Quick checks` or `Combat suite`) so teammates and CI can reuse it.

![Expanded Explorer tab in Godot 4.7 filtering Ember Vale by +smoke and -slow across combat and inventory directories, matching 4 of 9 tests across Combat / Edge cases and Inventory / Edge cases with Run 4 matching](docs/assets/editor/expanded-explorer.png)

*Narrow by directory, suite, and tri-state tags (`+smoke · -slow`), run only the matching subset (`Run 4 matching`), opt into **Watch affected**, or save a portable profile to `gdtest.json`.*

### 4. Inspect run history, benchmarks, and settings

<details>
<summary><strong>Summary</strong> — immutable session run history, slowest tests, and phase timings</summary>

<br>

**Summary** keeps an immutable session history in **RECENT RUNS** (up to 25 runs — here both
`Failed (1)` for 1 test and `All tests` for 9 tests). Selecting `All tests` shows outcome counts
(`Selected 9`, `Passed 8`, `Failed 1`, `Skipped 0`), total `Elapsed` (`419 ms`) vs `Sum of case
times` (`42 ms`), proportional **Slowest tests** bars, **Time by phase** (`Static discovery`,
`Dynamic discovery`, `Selection`, `Worker startup`, `Execution` sub-phases, and `Worker reset`),
and fail-closed **Rerun selection**.

![Expanded Summary tab in Godot 4.7 showing RECENT RUNS with Failed (1) and All tests selected, outcome KPIs for 9 tests with 8 passed and 1 failed, Slowest tests bars, and Time by phase breakdown](docs/assets/editor/expanded-summary.png)

*Compare recent runs in **RECENT RUNS**, spot the slowest cases, and inspect per-phase timings without leaving Godot.*

</details>

<details>
<summary><strong>Benchmarks</strong> — measured sample distributions and informational baseline comparisons</summary>

<br>

**Benchmarks** runs `*.bench.gd` suites isolated from test counts and history. Adjust warmup,
sample, and iteration counts (`1 warmup · 10 samples · 10 iterations`), save a trusted baseline
(`benchmark-baseline.json`), and compare live runs against it. Each benchmark reports `Median`,
`p95`, `Minimum`, `Maximum`, an informational `Median change` delta, a per-iteration sample bar
chart with a dashed `Baseline median` reference line (warmups discarded), a **Benchmark results**
table (`damage_calc` `0%`, `inventory_sort` `-9.1%`), and environment metadata.

![Expanded Benchmarks tab in Godot 4.7 showing damage_calc from bench/combat.bench.gd with 1 warmup, 10 samples, 10 iterations, KPI summary, 10-bar sample chart with dashed 1 microsecond baseline median line, Benchmark results table, and environment metadata](docs/assets/editor/expanded-benchmarks.png)

*Measure `bench/combat.bench.gd` distributions with warmups excluded and compare against a saved `benchmark-baseline.json` baseline.*

</details>

<details>
<summary><strong>Settings</strong> — configuration provenance, live validation, and minimal <code>gdtest.json</code> preview</summary>

<br>

**Settings** shows configuration ownership (**Project · `gdtest.json`**, read-only **User**, and
local **Editor**) beside the effective **PRECEDENCE** chain (`1 Run flags` → `2 Project settings` →
`3 User settings` → `4 Built-in defaults`). Each field displays a provenance badge (`Project`,
`Default`, `Modified`) and a per-field **Reset** action. Edits validate live and render an
authoritative **JSON preview** (here `Minimal patch · set: jobs` preserving `Quick checks` and
`Combat suite` profiles) — nothing is written to disk until you click **Apply**.

![Expanded Settings tab in Godot 4.7 showing CONFIGURATION ownership rail, PRECEDENCE order, Discovery and Execution fields with Project, Default, and Modified provenance badges plus Reset buttons, and a live formatted JSON preview for gdtest.json with jobs set to 2](docs/assets/editor/expanded-settings.png)

*Review provenance and precedence, edit `gdtest.json` with live validation and minimal-patch preview, and apply atomically.*

</details>

## Agent skill

Install the `gdtest` agent skill so coding agents know how to discover, write, filter, debug, and
configure `gdtest` suites in your Godot projects:

```sh
npx skills add cafecito-games/gdtest --skill gdtest
```

This installs agent guidance only. It does **not** install the `gdtest` addon/CLI or Godot 4.7;
install `gdtest` in your project with `gpm` above and keep Godot 4.7 available on your machine.

Example prompts in any consuming Godot project:

- *"List the gdtest suites and tags in this project, then run only the `smoke` tests."*
- *"Write a typed gdtest test with a signal probe and `autofree` for `src/door.gd`, run that test by stable ID, and fix any failures."*
- *"Run gdtest `--affected` for my changed files and report exact counts and any skipped checks."*
- *"Inspect our effective `gdtest.json` configuration and validate a patch that adds a `fast` profile."*

## A quick tour

Name test files `*.test.gd` and extend `GDTest`. The sections below show the main building blocks.
The [API specification](api-spec.md) has the full contract.

### Parameterized cases

A provider named `<test>__cases` turns each row into a separate case with its own stable ID:

```gdscript
func test_adds(left: int, right: int, expected: int) -> void:
	expect_equal(left + right, expected)


func test_adds__cases() -> Dictionary[String, Array]:
	return { "small": [1, 2, 3], "zero": [0, 0, 0] }
```

### Dynamic suites and async cases

Register suites and cases at discovery time. Cases and hooks can `await`:

```gdscript
func suite() -> void:
	test_each("adds numbers", {
		"positive": [2, 3, 5],
		"negative": [-2, -3, -5],
	}, func(a: int, b: int, expected: int) -> void:
		expect_equal(a + b, expected)
	)

	test("async dynamic case", func() -> void:
		await sleep()
		expect_true(true)
	)
```

### Signal and callback probes

Record signal emissions and injected callbacks. Every probe in a case shares one sequence
counter, so a test can check the order in which things happened:

```gdscript
func test_awaits_injected_completion_callback() -> void:
	var checkout: CheckoutFlow = CheckoutFlow.new(Inventory.new(3), get_tree())
	var stages: GDTestSignalProbe = watch_signal(checkout.stage_reached)
	var on_complete: GDTestCallbackProbe = callback_probe(2)
	var on_error: GDTestCallbackProbe = callback_probe(1)

	checkout.purchase_async("apple", 2, on_complete.callback(), on_error.callback())

	expect_true(await on_complete.wait_until_count(1, 1.0))
	expect_equal(on_complete.arguments_at(0), ["apple", 2])
	expect_equal(stages.emission_count(), 2)
	expect_equal(on_error.invocation_count(), 0)
```

### Generated test doubles

List doubles under `test_doubles` in `gdtest.json`, then generate them ahead of time. The output is
plain, typed GDScript that you commit:

```sh
./addons/gdtest/gdtest generate doubles
./addons/gdtest/gdtest generate doubles --check   # exits 1 when missing, stale, or unexpected
```

```gdscript
func test_queued_results_are_consumed_in_order_then_last_is_sticky() -> void:
	var inventory: InventoryDouble = InventoryDouble.new(double_context(), 3)
	var shop: Shop = Shop.new(inventory)
	inventory.gdtest.add.then_return(true)
	inventory.gdtest.add.then_return(false)

	expect_true(shop.stock("apple"))
	expect_false(shop.stock("pear"))
	expect_equal(inventory.gdtest.add.call_count(), 2)
```

Doubles also support `then_answer`, `then_call_real`, and async answers. See the
[test double specification](api-spec.md#147-generated-test-doubles).

### Informational benchmarks

Put typed `benchmark_*() -> void` methods in a `*.bench.gd` script that extends `GDTestBenchmark`.
Benchmarks run separately from correctness tests:

```sh
./addons/gdtest/gdtest bench
./addons/gdtest/gdtest bench --write-baseline benchmark-baseline.json
./addons/gdtest/gdtest bench --compare benchmark-baseline.json
```

Warmups and hooks are not timed, and the raw normalized samples are kept. A comparison never
fails because of a timing difference.

## Command line

| Command | What it does |
| --- | --- |
| `gdtest run [selectors...]` | Run tests. Select by file, `file::case` stable ID, or `--name` |
| `gdtest run --affected a.gd,b.tres` | Run only the tests affected by the listed changes |
| `gdtest watch` | Re-run tests when project sources change |
| `gdtest list` | List discovered tests |
| `gdtest bench` | Run `*.bench.gd` benchmarks, with optional baselines |
| `gdtest generate doubles` | Generate typed test doubles from `gdtest.json` |
| `gdtest migrate vest --check` / `--write` | Preview or apply a Vest migration |
| `gdtest warm` | Start the daemon and warm the project worker ahead of time |
| `gdtest doctor` | Check the local installation |

```sh
./addons/gdtest/gdtest run tests/inventory.test.gd
./addons/gdtest/gdtest run 'tests/inventory.test.gd::test_total'
./addons/gdtest/gdtest run --name total
./addons/gdtest/gdtest run --affected src/inventory.gd,resources/items.tres --verbose
```

If no tests are affected, `--affected` succeeds and prints `no tests were affected`.

**Exit codes** are stable: `0` ok · `1` test failures or strict-policy violations · `2`
configuration, discovery, protocol, worker, or reporting error · `130` canceled.

## Worktrees and CI

The daemon keys each session by canonical repository and worktree identity. Simultaneous dirty
worktrees therefore never share a Godot worker. Incompatible gdtest builds never share a daemon
socket.

In CI, use `--report-format junit --report-file gdtest-junit.xml` (or `--report-format jsonl` /
`--json` for JSON Lines events). Use `--no-daemon` to debug a run hermetically in the foreground.
See [worktree usage](docs/worktrees.md) and [CI setup](docs/ci.md).

## Migrating from Vest

```sh
./addons/gdtest/gdtest migrate vest --check
./addons/gdtest/gdtest migrate vest --write
```

The migration uses gdparser syntax spans, so it leaves unsupported source unchanged and reports
each manual finding at its exact location. The [Vest migration guide](docs/vest-migration.md)
lists the API map and recipes for manual conversions.

## Documentation

| | |
| --- | --- |
| [Getting started](docs/getting-started.md) | First project, first test, first run |
| [Editor workspace](docs/editor-plugin.md) | Optional Godot 4.7 Tests dock, gpm companion install, and troubleshooting |
| [API specification](api-spec.md) | The authoritative GDScript contract |
| [Architecture](spec.md) | How the CLI, daemon, scheduler, and workers fit together |
| [Worktrees](docs/worktrees.md) | Parallel worktree usage |
| [CI](docs/ci.md) | Running gdtest in pipelines |
| [Performance](docs/performance.md) | Reference measurements and methodology |
| [Vest migration](docs/vest-migration.md) | Automated and manual migration |
| [Examples](examples/basic) | Runnable tests, benchmarks, probes, and doubles |

## Development

You need Go 1.26, Godot 4.7, gdkit 0.10.0 or newer, golangci-lint v2, and gpm 0.6.0 or newer. Run
`scripts/check` before committing. [CONTRIBUTING.md](CONTRIBUTING.md) covers packaging,
benchmarks, and the full local workflow.

## License

[MIT](LICENSE) © Cafecito Games LLC
