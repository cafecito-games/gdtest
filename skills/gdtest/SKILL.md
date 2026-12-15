---
name: gdtest
description: Write, run, debug, filter, benchmark, and configure Godot 4.7 GDScript tests with gdtest. Use when working in a Godot project that uses gdtest (method tests, nested suites, parameterized cases, tags, saved profiles, affected-test runs, watch mode, signal/callback probes, generated doubles, autofree and leak diagnostics, gdtest.json configuration, CI reports, or the Godot editor Tests dock) or when contributing to the gdtest framework repository itself.
---

# gdtest

`gdtest` is a typed, isolated GDScript test framework for Godot 4.7 consisting of a Go CLI/daemon and a small GDScript runtime (`addons/gdtest/`).

## 1. Identify the Workspace Mode First

Inspect the repository root before choosing commands:

- **Consuming Godot project** (`project.godot` present, no `cmd/gdtest/` or `scripts/check`):
  Read [Consuming Projects](references/consuming-projects.md). Use the project's `gdtest` executable (`./addons/gdtest/gdtest` when present). **Never** instruct game developers to run framework repository gates (`scripts/check`, `go test`, `scripts/test-editor`, or `scripts/package-addon`).
- **`gdtest` source checkout** (`cmd/gdtest/` and `scripts/check` present):
  Read [Contributing to `gdtest`](references/contributing-gdtest.md). Use `go run ./cmd/gdtest`, focused `go test -race`, and the repository's canonical checks.

## 2. Core Workflow

1. **Check environment and installed capabilities**:
   - Resolve the executable (`./addons/gdtest/gdtest` first in consuming projects, then `gdtest` on `PATH`).
   - Check `gdtest version`, `gdtest <command> --help`, and `gdtest doctor --project <dir>`. Older installed releases may not support newer flags (`profiles`, `config`, `--suite`, `--tag`, `--control-stdin`, `bench --list`); verify with `--help` before passing flags.
2. **Discover before selecting**:
   - Run `gdtest list --json` (and `gdtest profiles --json` when supported) to obtain exact stable case IDs, suite display paths, machine `suite_id`s, and effective tags. Never guess IDs or suite paths.
3. **Iterate narrow, verify broad**:
   - Re-run a single failing case by exact stable ID (`gdtest run -- '<file>::<case>'`), or narrow by `--suite`, `--suite-id`, `--tag`, `--profile`, or `--affected`.
   - Broaden to the file, suite, or full project test run before declaring the change verified.
4. **Report fail-closed**:
   - State exact commands, scope, counts, exit codes, and any skipped, focused, empty, or blocked checks.

## 3. Reference Guides

- [Consuming Projects](references/consuming-projects.md) — finding `project.godot`, respecting `AGENTS.md`/`CLAUDE.md` and `gpm` lockfile ownership, resolving the launcher, version/`--help`/`doctor` checks, Godot import bootstrap, `gdtest.json`, and `gdtest config show|validate|apply`.
- [Writing & Debugging Tests](references/writing-tests.md) — typed GDScript patterns (method tests, parameterized cases, nested suites, `# @tags:` and dynamic tags, assertions, custom matchers, hooks, async probes, `autofree` and leak checks, generated test doubles) and a full failure-to-fix walkthrough.
- [CLI Playbook & Editor Dock](references/cli-playbook.md) — discovery, selection recipes, tags, suites, profiles, `--affected`, `watch`, `--control-stdin` / `--request-id`, focus (`only_mode`), strict policies, JSONL/JUnit CI reports, worker isolation, `--no-daemon`, benchmarks, and Godot editor Tests dock equivalents.
- [Contributing to `gdtest`](references/contributing-gdtest.md) — source checkout development only (`go run ./cmd/gdtest`, `go test -race`, real-engine integration tests, `scripts/test-editor`, `scripts/check`, `internal/testhome`, performance corpora, and addon packaging).

## 4. Fail-Closed Reporting Contract

Never summarize a partial, skipped, focused, empty, or errored run as a full pass.

| Condition | Required Reporting Behavior |
| --- | --- |
| Missing `gdtest`, missing Godot 4.7, or unsupported CLI flag/subcommand | Report as **blocked** with the exact diagnostic and missing capability. Do not fabricate results or guess flags. |
| Empty `--affected` run (`no tests were affected`, exit `0`) | Report explicitly as **0 tests executed (empty affected selection)**, not as a full suite pass. |
| Focused run (`only_mode` active via `__only`, `test_only`, `define_only`, `test_each_only`) | Report explicitly as a **focused subset**; warn that unfocused tests did not run. Use `--only forbid` for CI/release gates. |
| Narrow selection (single ID, file, `--suite`, `--tag`, `--profile`) | Name the exact selector/scope and note which broader tests were not run. |
| Go integration tests skipped because `godot` is absent on `PATH` | Report explicitly that **real-engine Godot tests were skipped** and remain unverified. |
| Exit code `0` | Execution completed with no test failures or strict-policy violations (still report exact scope and counts). |
| Exit code `1` | Test failures or strict outcome-policy violations (`--fail-on-skip`, `--fail-on-todo`, `--fail-on-void`, or `generate doubles --check` drift). |
| Exit code `2` | Configuration, usage, discovery, focus-policy (`--only forbid` / `--only require`), protocol, worker, or reporting error. Treat as infrastructure/setup/policy failure, never as passing tests. |
| Exit code `130` | Canceled run (`SIGINT` or `--control-stdin` cancel/EOF). Treat as incomplete. |
| Stale, truncated, or missing terminal record in JSONL stream | Report as **incomplete / unreliable stream**; never extrapolate a pass from partial events. |

### Response Template

Use this structure when reporting `gdtest` results to the user:

```markdown
- **Command:** `<exact command>`
- **Project:** `<project-relative or workspace path>`
- **Scope:** `<full suite | file | stable ID | suite | tag | profile | affected | focused subset>`
- **Result:** exit `<code>` — `<N> passed, <N> failed, <N> errors, <N> skipped, <N> todo, <N> void, <N> canceled`
- **Elapsed:** `<duration>`
- **Failures:** `<none, or list of case ID + res://path:line + actual/expected or error message>`
- **Skipped / Blocked:** `<none, or list of skipped cases, unfocused tests, missing godot, unsupported flags>`
- **Remaining Uncertainty:** `<none, or broader suites/platforms not yet exercised>`
```

## 5. Upstream Documentation

- [README](https://github.com/cafecito-games/gdtest/blob/main/README.md)
- [Getting Started](https://github.com/cafecito-games/gdtest/blob/main/docs/getting-started.md)
- [Godot Editor Plugin](https://github.com/cafecito-games/gdtest/blob/main/docs/editor-plugin.md)
- [Public API Specification](https://github.com/cafecito-games/gdtest/blob/main/api-spec.md)
- [Architecture Specification](https://github.com/cafecito-games/gdtest/blob/main/spec.md)
- [CI Setup](https://github.com/cafecito-games/gdtest/blob/main/docs/ci.md)
- [Worktree Usage](https://github.com/cafecito-games/gdtest/blob/main/docs/worktrees.md)
- [Vest Migration Guide](https://github.com/cafecito-games/gdtest/blob/main/docs/vest-migration.md)
- [Runnable Examples](https://github.com/cafecito-games/gdtest/tree/main/examples/basic)
