# Getting started

After installing with gpm, the runtime is `res://addons/gdtest/` and the host executable is selected by the project-local `addons/gdtest/gdtest` launcher. The executable and runtime reject version-mismatched handshakes, and workers reject engines outside the supported Godot 4.7 minor.

The shipped runtime parses under any project warning profile, including the strictest one: `gdscript/warnings/exclude_addons=false` with `unsafe_method_access`, `unsafe_call_argument`, and `unsafe_property_access` all set to `2` (error). gdtest's own scripts are fully typed and narrow every `Variant`, so you can promote those warnings to errors for your own addon without exempting gdtest.

Create `tests/math.test.gd`:

```gdscript
extends GDTest


## Supplies named addition rows.
func test_adds__cases() -> Dictionary[String, Array]:
	return { "small": [1, 2, 3], "zero": [0, 0, 0] }


## Verifies one provider row.
func test_adds(left: int, right: int, expected: int) -> void:
	expect_equal(left + right, expected)
```

Run everything or select one stable provider row:

```sh
./addons/gdtest/gdtest run
./addons/gdtest/gdtest run 'tests/math.test.gd::test_adds[small]'
```

The default configuration discovers `**/*.test.gd` and `**/*.bench.gd`. Optional strict `gdtest.json` keys are `tests`, `benchmarks`, `exclude`, `linked_roots`, `godot`, `jobs`, `warm_workers`, `worker_idle_timeout`, `worker_max_runs`, `case_timeout`, and `only_mode`. `case_timeout` is a positive Go duration such as `"30s"` or `"750ms"`; files, dynamic suites, and individual cases may override it as documented in `api-spec.md`. Unknown keys fail. Focus policies are `auto`, `ignore`, `require`, and `forbid`, configurable in the file or per invocation with `--only`. `linked_roots` lists the directory symbolic links the project trusts, such as `["shared"]` for a tree shared with a sibling project; tests beneath one are discovered, selected, and reported at their logical `res://` path, and a directory link you do not list is named in a warning instead of being skipped silently.

Create a separate `bench/math.bench.gd` for informational performance measurements:

```gdscript
extends GDTestBenchmark


func benchmark_vector_math() -> void:
	var _value: Vector3 = Vector3.ONE.normalized()
```

Run it with the defaults or write/compare a canonical baseline. Comparison reports deltas and
added/removed stable IDs but never fails because code became slower:

```sh
./addons/gdtest/gdtest bench
./addons/gdtest/gdtest bench --warmup 5 --samples 50 --iterations 10
./addons/gdtest/gdtest bench --write-baseline benchmark-baseline.json
./addons/gdtest/gdtest bench --compare benchmark-baseline.json
```

User-wide resource policy lives in the operating system's user configuration directory as
`gdtest/config.json` (for example, `~/Library/Application Support/gdtest/config.json` on macOS):

```json
{
  "max_workers": 4,
  "memory_budget_mb": 2048,
  "worker_max_age": "30m",
  "log_level": "info",
  "godot": "godot",
  "cache_max_age": "168h",
  "cache_manifest_max_age": "24h",
  "cache_max_bytes": 2147483648
}
```

`log_level` accepts `debug`, `info`, `warn`, or `error` and filters the bounded structured daemon
log at write time. Error records remain available at every configured level.

### Analysis cache

gdtest caches parsed GDScript and discovery results outside your worktree, under the operating
system's user cache directory. Because entries are keyed by content, every edit mints a new one, so
the cache is bounded by age and by total size. `cache_max_age` retires parsed syntax trees that have
gone unused, `cache_manifest_max_age` retires whole-project discovery manifests, which are
superseded by any edit and account for most of the bytes, and `cache_max_bytes` caps the total,
evicting least-recently-used entries first. Set `cache_max_bytes` to `0` to bound by age alone.
Both ages must be at least ten minutes, since gdtest records an entry's last use at most once a
minute.

The daemon enforces this automatically. To inspect or reclaim the cache yourself:

```sh
./addons/gdtest/gdtest cache path            # print the cache directory
./addons/gdtest/gdtest cache size            # entries and bytes, per namespace
./addons/gdtest/gdtest cache sweep           # apply the configured policy now
./addons/gdtest/gdtest cache clear           # remove every cached artifact
./addons/gdtest/gdtest cache clear --older-than 24h
```

`--older-than` must be at least ten minutes, because gdtest records that an entry was used only
once a minute. Omit the flag to remove everything.

Clearing the cache is always safe: the next run re-parses whatever it needs, and daemon state is
never removed, so a running daemon is not interrupted.

CLI flags take precedence over project and user configuration. `--godot` selects an executable,
`--jobs 0` uses concurrency bounded by the daemon's global worker limit, and `--isolation` accepts
`reuse`, `recycle`, `fresh`, or `exclusive`.

Dynamic cases register in `suite()` with `test`, `test_each`, `define`, and their focused variants. Discovery executes registration and parameter providers but never case bodies or lifecycle hooks. Async callbacks and hooks may `await`; workers serialize a file's hooks and cases in source order.

Useful commands:

```sh
./addons/gdtest/gdtest list tests/
./addons/gdtest/gdtest bench bench/
./addons/gdtest/gdtest run --jobs 2 --isolation fresh tests/
./addons/gdtest/gdtest watch tests/math.test.gd
./addons/gdtest/gdtest warm
./addons/gdtest/gdtest generate doubles --check
./addons/gdtest/gdtest doctor
./addons/gdtest/gdtest daemon sessions
./addons/gdtest/gdtest daemon logs
```

Exit codes are 0 for success, 1 for test failures, 2 for usage/discovery/infrastructure errors, and 130 for cancellation. `--report-format` selects `terminal`, `jsonl`, or `junit` (`--json` is shorthand for `--report-format jsonl`), and `--report-file` writes the formatted report atomically while preserving terminal output on stdout. `--verbose` prints phase timings, including a distinct `project_bootstrap_import` phase when a fresh checkout needs its initial Godot import. Human reports show source-located failures as they arrive.

The full public API, actual-first assertion order, outcomes, hook behavior, stable-ID encoding, focus behavior, and deliberately absent Vest APIs are defined by [api-spec.md](../api-spec.md).
