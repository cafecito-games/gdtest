# Consuming Godot Projects

Use this guide when working inside a Godot 4.7 project that consumes `gdtest`. Do **not** run framework repository scripts (`scripts/check`, `go test`, `scripts/package-addon`) in a game project.

## 1. Locate the Project and Respect Local Rules

1. Find `project.godot`. If it is in a subdirectory (for example, `game/project.godot`), pass `--project <dir>` on every `gdtest` command or run from that directory.
2. Read the project's own instructions (`AGENTS.md`, `CLAUDE.md`, `README.md`, CI workflow files) before running commands or editing configuration. Project-specific conventions take precedence over generic defaults.
3. Check whether `addons/gdtest/` is installed. If `addons/gdtest/worker.gd` is missing, `gdtest` cannot execute Godot workers until the addon is installed into the project.

## 2. Respect `gpm` Ownership

Most consuming projects manage `gdtest` as a host development tool with `gpm`:

- **`addons.toml` and `addons.lock`**: committed dependency manifest and lockfile.
- **`.gpm-state.toml`**: local machine state (untracked).

Rules:

- **Never hand-edit `addons.lock` or `.gpm-state.toml`.**
- **Never run `gpm update` or change pinned versions** unless the user explicitly asks to upgrade dependencies.
- If `addons.toml` and `addons.lock` exist but `addons/gdtest/` is not materialized in a fresh checkout, tell the user or run `gpm install --host-only` (only when allowed by the task and project setup).
- Do not run `gdtest init` inside a `gpm`-managed project without explicit user approval, because `gpm` owns `addons/gdtest/`.
- Projects that use the optional Godot 4.7 **Tests** dock install `gdtest_editor` (`addons/gdtest_editor/`) as a separate companion pinned to the **exact same release version** as `gdtest`. CLI-only projects never install or load `addons/gdtest_editor/`. Keep both entries version-aligned whenever dependencies are updated.

## 3. Resolve the Executable and Check Capabilities

Resolve the CLI in this order:

1. Project-local launcher: `./addons/gdtest/gdtest` (installed alongside the exact matching GDScript runtime in `addons/gdtest/version.gd`).
2. `gdtest` on `PATH` only when no project-local launcher exists. Note that the executable and `addons/gdtest/version.gd` reject version-mismatched handshakes.

Always verify the installed version and environment before relying on newer flags:

```sh
./addons/gdtest/gdtest version
./addons/gdtest/gdtest doctor --project .
./addons/gdtest/gdtest run --help
```

Why check `--help`:

- Consuming projects pin specific `gdtest` releases. Older releases may not have newer commands or flags (for example, `profiles`, `config`, `--suite`, `--suite-id`, `--tag`, `--exclude-tag`, `--tag-match`, `--control-stdin`, `--request-id`, `--watch-mode`, or `bench --list`).
- If a flag or subcommand is absent from `--help`, do not guess it. Either fall back to a supported invocation or report the limitation explicitly.

## 4. Clean Checkouts and Godot Import Cache

- A fresh checkout without `.godot/` triggers an automatic one-time headless Godot import (`project_bootstrap_import` phase when `--verbose` is passed).
- If `gdtest doctor` reports that Godot is missing or outside the supported 4.7 minor version, pass `--godot <path>` if the user specifies an alternate binary, or report the environment block immediately.
- If a project uses symlinked shared directories, `gdtest` refuses to traverse unlisted directory links silently and emits a warning. Trusted links must be listed in `linked_roots` in `gdtest.json`.

## 5. Project and User Configuration (`gdtest.json` & `gdtest config`)

`gdtest.json` lives at the project root and is decoded **strictly**: unknown keys, duplicate keys, wrong types, or symlinks fail closed with exit code `2`.

### Supported `gdtest.json` Keys

| Key | Purpose | Default |
| --- | --- | --- |
| `tests` | Test discovery globs | `["**/*.test.gd"]` |
| `benchmarks` | Benchmark discovery globs | `["**/*.bench.gd"]` |
| `exclude` | Excluded paths | `[".godot/**"]` |
| `linked_roots` | Trusted project-relative directory symlinks | `[]` |
| `godot` | Default Godot executable name or path | `"godot"` (or user config) |
| `jobs` | Max concurrent test files/shards (`0` = automatic) | `0` |
| `warm_workers` | Warm workers kept per session | `1` |
| `worker_idle_timeout` | Idle duration before warm worker retires | `"2m"` |
| `worker_max_runs` | Runs before worker recycles | `100` |
| `case_timeout` | Default per-case external timeout | `"30s"` |
| `only_mode` | Focus policy: `auto`, `ignore`, `require`, `forbid` | `"auto"` |
| `partition` | Intra-file sharding: `file`, `suite`, `case` | `"file"` |
| `leak_check` | `{ "policy": "fail" \| "warn" \| "off", "ignore": [...] }` | `{ "policy": "fail" }` |
| `test_doubles` | Array of `{ "source", "output", "class_name" }` entries | `[]` |
| `profiles` | Map of named selection profiles (`description`, `selectors`, `suites`, `suite_ids`, `name`, `tags`, `exclude_tags`, `tag_match`) | `{}` |

User-wide daemon and cache limits (`max_workers`, `memory_budget_mb`, `worker_max_age`, `log_level`, `godot`, `cache_max_age`, `cache_manifest_max_age`, `cache_max_bytes`) live in the OS user configuration directory as `gdtest/config.json` and cannot be modified through project patches.

### Inspecting, Validating, and Patching Config Safely

When the installed `gdtest` supports `gdtest config`:

```sh
# 1. Inspect effective values, provenance (default/user/project/invocation), and project_file.revision
./addons/gdtest/gdtest config show --json

# 2. Validate existing gdtest.json, a candidate file, or a patch without writing
./addons/gdtest/gdtest config validate --json
./addons/gdtest/gdtest config validate --patch '{"set":{"case_timeout":"45s"}}' --json

# 3. Preview an atomic project-only patch with optimistic concurrency (expected_revision)
./addons/gdtest/gdtest config apply --dry-run --json \
  --patch '{"expected_revision":"<revision-from-config-show>","set":{"case_timeout":"45s"}}'

# 4. Apply the validated patch atomically (supports "set" and "reset")
./addons/gdtest/gdtest config apply --json \
  --patch '{"expected_revision":"<revision-from-config-show>","set":{"case_timeout":"45s"}}'
```

Use `"expected_revision": "absent"` when creating a new `gdtest.json` that does not yet exist. If the file changed concurrently, `config apply` fails closed with a revision mismatch instead of clobbering edits.

## 6. Further Reading

- [Getting Started](https://github.com/cafecito-games/gdtest/blob/main/docs/getting-started.md)
- [Godot Editor Plugin](https://github.com/cafecito-games/gdtest/blob/main/docs/editor-plugin.md)
- [Worktree Usage](https://github.com/cafecito-games/gdtest/blob/main/docs/worktrees.md)
- [CI Setup](https://github.com/cafecito-games/gdtest/blob/main/docs/ci.md)
