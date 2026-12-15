# CLI Playbook and Godot Editor Dock

Use this guide to select, stream, cancel, isolate, benchmark, and automate `gdtest` runs. Prefix commands with `./addons/gdtest/gdtest` in consuming projects (or `go run ./cmd/gdtest` inside the `gdtest` repository).

## 1. Always Discover Before Selecting

Inspect the project's actual test catalog and saved profiles first:

```sh
gdtest list --json
gdtest profiles --json
```

`gdtest list --json` emits:

- `files[].path`: project-relative test file path (no `res://` prefix)
- `files[].suite`: root suite metadata (`name`, `location`, `tags`, and optional `metadata`)
- `files[].cases[]`: each case's stable `id`, display `name`, `location`, optional `metadata.declaration_span` (full source declaration span for static method tests, used by cursor-targeted execution and IDE tooling), enclosing `suites[]` (`id`, `name`, `tags`), and effective `tags`

## 2. Selection Recipes

Filters compose cleanly: positional selectors union with each other, and repeated `--suite` and `--suite-id` flags union with each other; enabled filter families (positional selectors, suite selectors, `--name`, tags, `--profile`, `--affected`) intersect so CLI flags only narrow a saved profile.

| Goal | Command |
| --- | --- |
| Full project suite | `gdtest run` |
| One directory or file | `gdtest run tests/combat/` or `gdtest run tests/combat.test.gd` |
| Exact stable case ID (positional; no `--id` flag) | `gdtest run -- 'tests/math.test.gd::test_adds[small]'` |
| Case-insensitive name substring | `gdtest run --name discount` |
| Exact suite display path (repeatable; starts with `files[].suite.name`, defaulting to `files[].path`, then nested names separated by `::`) | `gdtest run --suite 'tests/combat.test.gd::Combat::Melee'` |
| Unambiguous machine suite ID from `list --json` (`<file.path>` for root suite, or `<file.path>::<suites[].id>` for nested suite) | `gdtest run --suite-id 'tests/inventory.test.gd::Weapons@0/Swords@1'` |
| Any of multiple tags (default `--tag-match any`) | `gdtest run --tag smoke --tag unit` |
| All listed tags | `gdtest run --tag smoke --tag combat/melee --tag-match all` |
| Exclude tags (exclusion always wins) | `gdtest run --tag unit --exclude-tag slow` |
| Saved selection profile from `gdtest.json` | `gdtest run --profile smoke` |
| Narrow a profile with extra CLI filters | `gdtest run --profile smoke --exclude-tag flaky` |
| Affected tests for changed project-relative paths | `gdtest run --affected src/inventory.gd,data/items.tres --verbose` |
| Allow zero matches without exit `2` | `gdtest run --tag optional --allow-empty` |

Important notes:

- Always quote stable IDs containing `[...]` so shells do not expand glob brackets.
- Use `--` before positional selectors when a selector could be parsed as a flag.
- `--affected` is deliberately conservative: global inputs (`project.godot`, autoloads, unknown dynamic loads) widen to all tests. When no tests depend on the changed paths, `--affected` exits `0` and prints `no tests were affected` — always report that as **0 tests executed (empty affected selection)**, never as a full pass.

## 3. Watch Mode and Cooperative Cancellation

Run continuous verification as files change:

```sh
gdtest watch --watch-mode affected
gdtest watch --watch-mode full tests/combat/
```

For tool-driven or editor-driven execution, pass `--control-stdin` and `--request-id <id>`:

```sh
gdtest run --json --control-stdin --request-id run-42 tests/
```

- Sending `{"type":"cancel","request_id":"run-42"}` (followed by a newline) or closing stdin (EOF) cleanly cancels only that request and exits `130`.
- `--request-id` accepts printable non-whitespace ASCII up to 128 bytes without `/` or `\`.

## 4. Focus (`only_mode`) and Strict Policies

Control focused tests (`test_*__only`, `test_only`, `define_only`, `test_each_only`):

- `--only auto` (default): if any selected test/suite is focused, run only focused items.
- `--only ignore`: ignore focus markers and run everything selected.
- `--only require`: run only focused items; fail before execution with exit code `2` (`worker.discovery`) if none are focused.
- `--only forbid`: fail immediately before execution with exit code `2` (`worker.discovery`) if any focused item exists (standard CI gate).

Strict outcome flags (each exits `1` on violation while preserving original counts):

- `--fail-on-skip`
- `--fail-on-todo`
- `--fail-on-void`

## 5. Reporting Formats and CI Pipelines

```sh
# Stream machine-readable JSONL to stdout
gdtest run --json

# Write atomic JUnit XML while keeping human terminal output on stdout
gdtest run --only forbid --report-format junit --report-file gdtest-junit.xml

# Write atomic JSONL file while keeping terminal output on stdout
gdtest run --only forbid --report-format jsonl --report-file gdtest-events.jsonl
```

Exit codes are stable CLI contract:

- `0`: completed with no failures or strict-policy violations
- `1`: test failure or strict outcome-policy violation (`--fail-on-skip`, `--fail-on-todo`, `--fail-on-void`)
- `2`: configuration, usage, discovery, focus-policy (`--only forbid` / `--only require`), protocol, worker, or reporting error
- `130`: canceled

## 6. Workers, Isolation, Partitioning, Cache, and Foreground Debugging

```sh
# Warm the daemon and project worker ahead of interactive runs
gdtest warm

# Inspect daemon health, active worktree sessions, or structured logs
gdtest daemon status
gdtest daemon sessions
gdtest daemon logs

# Control worker lifecycle and intra-file sharding
gdtest run --jobs 4 --partition suite --isolation reuse
gdtest run --isolation fresh tests/stateful.test.gd

# Run hermetically in the foreground without the user-level daemon
gdtest run --no-daemon tests/math.test.gd

# Inspect or reclaim the content-keyed analysis cache
gdtest cache path
gdtest cache size
gdtest cache sweep
gdtest cache clear --older-than 24h
```

Isolation modes:

- `reuse` (default): warm worker reused across runs until `worker_max_runs` or file change reload.
- `recycle`: worker recycled after the run.
- `fresh`: fresh worker process for the run.
- `exclusive`: dedicated non-shared worker for the run.

## 7. Informational Benchmarks

Benchmarks live in `*.bench.gd` files extending `GDTestBenchmark` with `benchmark_*() -> void` methods:

```sh
# Discover benchmarks without running them
gdtest bench --list --json

# Run benchmarks with JSONL output and custom sampling
gdtest bench --json --warmup 3 --samples 30 --iterations 1

# Record a canonical baseline and compare against it later
gdtest bench --write-baseline benchmark-baseline.json
gdtest bench --compare benchmark-baseline.json
```

Benchmark timing deltas are **informational only** — slower results never cause a non-zero exit code. Malformed baselines, invalid options, worker failures, cancellation, or incomplete samples still fail with the normal exit policy.

## 8. Equivalent Godot Editor Tests Dock Features

When collaborating with a developer using the optional `gdtest_editor` companion plugin (`addons/gdtest_editor/`, packaged separately and pinned to the same release version as `gdtest`; see [Godot Editor Plugin](https://github.com/cafecito-games/gdtest/blob/main/docs/editor-plugin.md)), CLI concepts map directly to editor UI controls:

| CLI Capability | Godot Editor Tests Dock Equivalent |
| --- | --- |
| `gdtest list --json` & `--suite` / `--tag` / `--profile` / `--name` | Explorer tree and filter rail (directory, canonical suite, saved profiles, tri-state tags) |
| `cases[].metadata.declaration_span` & file/directory selectors | **Run Under Cursor**, **Run File**, FileSystem context menu, and configurable **Shortcuts** |
| `gdtest run --control-stdin --request-id ...` | Run / Rerun Failed / **Stop** toolbar buttons |
| `gdtest watch --watch-mode affected\|full` | Opt-in **Watch** bar (starts in **Manual**, switches to **Watch affected** or **Watch all**) |
| Failure diagnostics (`res://...:<line>`) | Summary view (session history, slowest tests, phase timings) and Failure Inspector with source jump |
| `gdtest bench --list --json` / `--compare` / `--write-baseline` | Benchmarks view with sample chart, results table, and baseline save/compare |
| `gdtest config show` / `validate` / `apply` | Settings view with provenance badges, live validation, minimal JSON preview, and atomic **Apply** |
| `gdtest doctor` | Setup guidance panel and CLI/runtime version diagnosis banner |
