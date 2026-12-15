# ADR 0027: Editor Benchmarks View, Discovery Listing, and Trusted Baseline Preservation

- **Status:** Accepted
- **Date:** 2026-12-14
- **Related:** `spec.md` (§15, §18.1, §21.4), ADR 0015, ADR 0020, ADR 0022, ADR 0023, ADR 0025

## Context

`gdtest bench` already executes statically discovered `*.bench.gd` methods inside
leased Godot workers, validates canonical sample distributions in
`internal/benchmark`, writes baselines atomically (`--write-baseline`), and
compares current runs against a baseline (`--compare`).

To support a first-class **Benchmarks** workspace inside the optional Godot 4.7
editor plugin (`addons/gdtest_editor/`), three gaps had to be closed without
weakening `gdtest`'s fail-closed guarantees or mixing benchmarks with
correctness-test pass/fail state:

1. **Discoverability before execution:** The editor needs a structured,
   path-neutral list of discovered benchmark files, directories, stable IDs,
   source locations, and built-in warmup/sample/iteration defaults before the
   user runs any benchmark.
2. **Authoritative comparability disclosures:** Comparing two benchmark runs
   across different Godot versions, operating systems, CPU models, logical CPU
   counts, dirty worktree states, or warmup/sample/iteration settings can be
   misleading if presented as equivalent. Both CLI consumers and the editor
   need explicit, deterministic comparability warnings emitted alongside exact
   matched, added, and removed IDs.
3. **Fail-closed baseline handling & strict test-store isolation:** Canceling a
   benchmark run (`--control-stdin`), supplying malformed/duplicate/incomplete
   baseline JSON, or encountering execution errors must never overwrite or
   corrupt a valid baseline artifact on disk or in editor state, and benchmark
   events must never mutate `TestResultStore` pass/fail totals.

## Decision

### 1. Versioned Static Benchmark Listing (`gdtest bench --list --json`)

Add `--list` to `gdtest bench`, reusing static `discovery.DiscoverBenchmarks`
and `discovery.SelectBenchmarks` without starting a Godot worker:

- Text mode (`gdtest bench --list [selectors...]`) prints one stable benchmark
  ID per line.
- JSON mode (`gdtest bench --list --json [selectors...]`) emits a single
  bounded, path-neutral `model.BenchmarkListDocument` (`schema_version: 1`,
  `status: "ok" | "error"`, `generation`, `content_fingerprint`, `defaults`
  reporting `{warmup: 3, samples: 30, iterations: 1}`, `files` grouped by
  project-relative path and `directory` with ordered `benchmarks` carrying `id`,
  `file`, `directory`, `name`, `method_name`, `line`, `column`, and `location`,
  and bounded `diagnostics` on error).
- Supports `--allow-empty`, `--control-stdin`, and `--request-id`.
- Fails closed (`config.invalid`, exit code `2`) if `--list` is combined with
  `--compare` or `--write-baseline`.

### 2. Informational Comparison with Explicit Comparability Warnings

Extend `benchmark.Comparison` additively (preserving backwards compatibility via
`omitempty`) with:

- `baseline_environment`: the validated `Environment` recorded in the compared
  baseline artifact.
- `comparability_warnings`: deterministic sorted list of structured
  `ComparabilityWarning` entries (`code`, `field`, optional `benchmark_id`,
  `baseline`, `current`, `message`) covering environment differences (Godot
  version/hash, OS, architecture, CPU model, logical CPU count, gdtest version,
  dirty worktree state) and per-benchmark setting differences (`warmup`,
  `sample_count`, `iterations`).
- `baseline_warmup`, `baseline_sample_count`, `baseline_iterations` on each
  matched `Delta`.

Positive deltas mean slower execution and remain strictly informational; timing
regressions never cause exit code `1` or test failures.

### 3. Isolated Editor Benchmarks View and Trusted Baseline Lifecycle

- **Strict state isolation:** Benchmark discovery (`CommandKind.BENCH_LIST`) and
  benchmark execution (`CommandKind.BENCH`) route exclusively through
  `BenchmarkPluginCoordinator` → `BenchmarkController` → `BenchmarkViewModel`.
  Benchmark events never enter `TestResultStore` or overwrite test pass/fail
  counters.
- **Explicit Save Baseline confirmation:** Saving a baseline opens
  `BenchmarkSaveDialog`, explains that saving executes a fresh
  `gdtest bench --json --write-baseline <path>` run with current sample
  settings, and requires explicit user checkbox confirmation whenever the target
  file already exists. Go's `benchmark.WriteAtomic` publishes the file only
  after every sample succeeds and passes `benchmark.Validate`.
- **Fail-closed preservation:** On cancel (`Stop` via `--control-stdin`),
  malformed baseline JSON, schema mismatch, duplicate IDs, negative durations,
  or incomplete samples, the editor displays an actionable failure banner while
  retaining the prior valid baseline path, disk artifact, and validated results.
- **Native sample chart:** `BenchmarkSampleChart` draws measured `raw_samples_ns`
  exclusively (explicitly noting that warmups are excluded), overlays a dashed
  amber baseline median reference line when comparing, and supports hover and
  keyboard Left/Right/Home/End inspection.

## Consequences

- Editors and scripts can enumerate benchmarks cheaply before running Godot
  workers, using the same selector semantics as `gdtest bench`.
- Environment and setting mismatches are visibly disclosed rather than hidden
  behind raw percentage deltas.
- Correctness test state (`TestResultStore`) and benchmark state remain
  completely decoupled across the editor plugin.
