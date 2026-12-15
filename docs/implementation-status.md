# Implementation status

This file maps the delivery milestones and acceptance criteria to implementation and verification
evidence. It deliberately distinguishes implementation claims from the concrete local, CI, and
published-release evidence that verifies them.

## Milestones

| Milestone | Status | Implementation and evidence |
| --- | --- | --- |
| 1. Foreground vertical slice | Verified | Go 1.26 module, Cobra CLI, backend-neutral plans/events, gdparser discovery, typed GDScript runtime, authenticated Godot worker, streaming terminal/JSONL reporters, canonical quality script, and real passing/failing Godot fixtures. `scripts/check` and the real-Godot protocol/API tests pass on the current revision. |
| 2. Persistent daemon | Verified | Build-isolated daemon namespace, locking/auto-start, client streaming/cancellation, persistent worker commands, status/sessions/logs/stop/doctor, bounded output capture, and crash replacement. Integration tests reuse one PID and replace only the canceled/crashed lease. Multi-file requests retain a primary worker, use bounded command-scoped extra lanes, and serialize the first project bootstrap. Warm discovery obtains a reconciled generation without pinging or creating a worker, normal identity checks do not launch a second Godot process, and build identity is computed once per CLI process. |
| 3. Worktrees and scheduler | Verified | Canonical Git worktree identity, isolated sessions, fair bounded scheduling, four isolation policies, per-file concurrency, global worker bound, LRU/idle/run/age/memory recycling, and multi-worktree stress coverage. Each process has opaque private `user://` storage removed on exit; memory measurement failure conservatively recycles the worker. See ADR 0006. |
| 4. Discovery and generations | Verified with ADR | Static and dynamic discovery, stable IDs/locations, selectors, dependency analysis, reusable parsed-AST/static/dependency/dynamic artifacts, authoritative reconciliation, stale events, and watch mode are implemented. Any source-generation change replaces the worker instead of attempting unverifiable in-process reload; see ADR 0005. Real Godot generation and dynamic-discovery tests pass. |
| 5. Selection and migration | Verified | Engine-completed selection, dynamic-only files, path/directory/glob/name/focus selectors, conservative affected selection, and gdparser-span Vest migration with atomic writes and precise unsupported-context findings. Nested-class scope, nested SceneTree access, inherited-name warning annotations, migration goldens, a mechanically migrated real-Godot fixture, and the complete 682-file Uzir migration audit pass. |
| 6. Hardening and packaging | Verified and released | Runtime errors, built-in assertions, cooperative and non-yielding case timeouts, language-neutral protocol fixtures, strict void/todo/skip policies, memory-bound stress, complete assertion-failure conformance, client reconnect, level-filtered bounded lifecycle logs, exact package-tree verification, pinned Linux Godot end-to-end CI, profiling, supported-engine validation, and the specified performance corpora are implemented and verified. gpm 0.6.0 and gdtest v0.1.1 are published, and a clean project installed and exercised the public release through the project-local host executable. Windows is explicitly deferred in ADR 0004. |

All Go tests use Testify assertions. The CLI is implemented with Cobra v1.10.2.

## Dedicated benchmark runner

Issue #6 adds the public `GDTestBenchmark` API and `gdtest bench` command without mixing
benchmark measurements into ordinary correctness tests. Static `*.bench.gd` discovery produces
backend-neutral benchmark plans; the existing daemon scheduler runs them on authenticated,
persistent workers with generation checks, cancellation, reset, and conservative worker
replacement. Warmups are discarded, hooks execute outside the measured region, and each sample
records normalized nanoseconds per iteration. Schema-versioned results retain raw samples,
deterministic min/median/p95/max statistics, source identity, generation/content identity, and
runtime/host metadata. Strict baseline decoding, stable-ID comparison, and atomic writes keep
historical measurements reviewable without introducing flaky performance thresholds.

Focused Go tests cover discovery and hook validation, statistics and event folding, protocol
fixtures, worker streaming/cancellation, session reuse/reset, CLI validation, and baseline
behavior. The basic example executes the command through real Godot, and packaged-addon
verification executes a fresh benchmark through the project-local launcher. A deterministic
fake-clock Godot test proves hook time is excluded, real-Godot tests cover lifecycle ordering,
runtime and hook errors, and cancellation, and service stress covers global bounds across distinct
worktree identities plus crash replacement and recycling. On 2026-11-05, `scripts/check`,
`scripts/package-addon 0.0.0-issue-6`, and `scripts/test-package-addon 0.0.0-issue-6` all passed;
the package checks used the repository's checksum-pinned gpm 0.6.0 installer.

## Structured custom matchers

Introduces typed custom matcher support through `GDTestMatcher`, `GDTestMatchResult`, and `GDTest.expect_that` per `api-spec.md` section 10.10.
The design allows projects to encapsulate domain assertions without reintroducing mutable fluent builder objects or
weakening built-in assertion performance. Custom matchers synchronously evaluate actual values, produce immutable
factory-constructed match results, and emit standard `assertion_failed` events with caller-located diagnostics,
serialized actual and expected values, and composed failure explanations.

- Runtime GDScript (`addons/gdtest/gdtest_matcher.gd`, `addons/gdtest/gdtest_match_result.gd`, `addons/gdtest/gdtest.gd`):
  - `GDTestMatcher` is an `@abstract` class declaring `@abstract func name() -> String`, `@abstract func match(actual: Variant) -> GDTestMatchResult`, and static `_gdtest_evaluate(actual, matcher) -> GDTestMatchResult`.
  - `GDTestMatchResult` exposes getter-only `is_match`, `message`, `expected`, and `has_expected` properties (with no setters), factory methods `matched()` and `unmatched(...)`, and defensive container cloning up to depth 16 with cycle detection using `is_same` ancestor tracking, preserving collection typing (`Array[T]`, `Dictionary[K, V]`) and avoiding duplicate `Object` allocations.
  - `GDTest.expect_that` evaluates passing assertions with zero stack trace capture and zero diagnostic payload allocations. On failure or outside-case calls, it emits source-located diagnostics pointing directly at the caller's `expect_that` site, validating matcher and result contracts fail-closed with assertion `"expect_that"` without incrementing valid assertion counts.
  - Classified in `.gdkit/architecture.json` under layer `api` and feature `runtime`.
- Example project (`examples/basic/custom_matcher.test.gd`):
  - Demonstrates domain-object matchers (`MatchesReceipt`) and collection predicates (`AllStockAbove`).
  - Integrated into `TestDocumentedBasicExampleExecutes` in `internal/integration/example_test.go`, verifying all 14 basic example cases pass cleanly under `-race`.
- Packaging and quality gates (`scripts/package-addon`, `scripts/test-package-addon`, `scripts/test-quality-gates`):
  - `scripts/package-addon` core slice includes `addons/gdtest/gdtest_matcher.gd` and `addons/gdtest/gdtest_match_result.gd`.
  - `scripts/test-package-addon` verifies runtime class availability and basic matcher evaluation via `tests/package.test.gd`.
  - `scripts/test-quality-gates` proves the untyped matcher gate rejects a deliberately untyped matcher.
- Vest migration (`internal/migrate/migrate.go`, `docs/vest-migration.md`):
  - Registers `expect_that` in `gdtestInheritedNames`.
  - Updated `unsupported.fluent-assertion` finding text and guidance in `docs/vest-migration.md` with concrete manual conversion recipes to `expect_that`.
  - Regression tested in `internal/migrate/migrate_test.go` (`TestMigrationReportsExpectThatNameConflicts` and `TestUnsupportedFluentAssertionGuidancePointsToExpectThatAndRecipe`) and `fixtures/migration/unsupported.findings.json`.
- Event reporting and results folding (`internal/results`, `internal/reporter`):
  - Unit tests in `internal/reporter/reporter_test.go` (`TestTerminalPrintsCustomMatcherFailures` and `TestJSONLPrintsCustomMatcherFailures`).
  - Unit tests in `internal/results/results_test.go` (`TestCollectorFoldsCustomMatcherAssertionFailures`).
- Real Godot worker tests and fixtures (`internal/worker/custom_matcher_godot_test.go`, `fixtures/godot/api/`):
  - `fixtures/godot/api/custom_matchers.test.gd`: passing matchers, single invocation, assertion accumulation, getter-only immutability, and typed container cloning preservation (`TestGodotCustomMatcherPassingAndAssertionCounting`).
  - `fixtures/godot/api/custom_matcher_failures.test.gd`: mismatches with/without expected values, caller prefixes, location attribution, defensive collections, cycle detection, and fail-closed validation matrix (`TestGodotCustomMatcherFailuresAndFailClosedMatrix`).
  - `fixtures/godot/api/invalid/untyped_matchers.test.gd` and error methods: runtime script error handling, coroutine rejection, and persistent worker reset (`TestGodotCustomMatcherRuntimeErrorsAndWorkerReset`).
  - `fixtures/godot/api/custom_matcher_outside_case.test.gd` and `fixtures/godot/api/custom_matcher_suite_hook.test.gd`: outside-case and suite-hook misuse rejection (`TestGodotCustomMatcherOutsideCaseRejection`).

## Acceptance criteria

| Criterion | Status | Evidence or remaining work |
| --- | --- | --- |
| 1. Versioned gpm release install | Verified | Published gpm 0.6.0 installed published gdtest v0.1.1 into a fresh project with the documented one-command `--host-tool` flow. The project-local binary reported 0.1.1, passed the three-case example with clean startup output, returned 1 with a source-located intentional failure, and left the committed consumer tree clean after reinstall. |
| 2. Warm worker reuse | Verified | Separate daemon requests reuse one authenticated worker PID without startup on the second run's critical path. Multi-file requests reuse bounded lanes rather than launching one process per file. |
| 3. Case streaming and linear serialization | Verified | Immutable events stream and are folded once. Size-swept 1,000/5,000/10,000 serialization and rich-failure benchmarks, deterministic encoded-size linearity tests, and real 10,000-assertion/10,000-case corpora pass. |
| 4. Conflicting worktree isolation | Verified | Real dirty linked-worktree integration observes each worktree's own source and stable path-relative IDs. |
| 5. Global worker bound | Verified | Scheduler and service stress tests enforce the configured process bound, including 24 concurrent clients under an eight-worker/96 MiB memory budget and per-file scheduling. Multi-file lane tests cover serialized first bootstrap, lazy expansion, primary reuse, and per-lane maximum-run recycling. Memory measurement failures conservatively recycle workers. |
| 6. Generations and stale results | Verified | Source changes advance generations, active results become stale, obsolete plans are rejected, and replacements load changed bodies. |
| 7. Actionable infrastructure errors | Verified | Crash, cancellation, missing Godot, parse, stale generation, protocol failures, runtime GDScript errors, built-in `assert`, and case timeouts are distinct and source located. Recoverable script errors preserve the worker; timeouts taint and replace only the affected worker. |
| 8. Cheap passing assertions | Verified | Rich values are emitted only for failures. The real-Godot assertion corpus covers every assertion's passing, failing, custom-message, and applicable invalid-input paths without rich payloads on passing assertions. |
| 9. Vest migration safety | Verified | Goldens cover safe rewrites, both Vest provider-marker forms, idempotence, nested-class scope, strict inherited-name warnings, and execution of migrated output. The mechanically supported Uzir slice runs 8,055 tests; all 8,238 tests pass after a project-local native bridge for the deliberately deferred signal-capture API. |
| 10. Required quality gates | Verified for released revision | Release run `42019524497` passed the canonical full check, real-Godot suite, and package verification at commit `ceffcf0`. Main branch protection strictly requires the GitHub Actions `check` and `package` contexts before merge. |
| 11. Consumer worktree cleanliness | Verified | Init/gpm ownership and scratch-install tests pass. Uzir was migrated only in the isolated `local/gdtest-dogfood` worktree; its main worktree remained clean. |
| 12. Backend-neutral executor boundary | Verified | `internal/executor` consumes serializable plans/events independently of Godot and reporters. |
| 13. Reproducible sliced package | Verified | Core plus four macOS/Linux slices stage reproducibly; host-only and all-platform scratch installs pass after removal of unvalidated Windows slices. |
| 14. Atomic host-tool installation | Released and verified end to end | gpm PR #58 merged implementation commit `80a6244` and transaction-test commit `67e8265`; gpm 0.6.0 atomically writes `platforms = []` and installs real packaged core plus only the current-host slice despite mobile/web project targets. Its release workflow, checksums, version output, and `--host-tool` help were verified against the published macOS arm64 artifact. The public gdtest v0.1.1 acceptance install contained only core plus `bin/macos-arm64/gdtest`. |
| 15. Canonical local/CI policy | Verified for released revision | `scripts/check`, prek, and CI share the required gates, select shipped runtime files, and deliberate malformed fixtures prove the gates fail. Main protection requires strict, up-to-date `check` and `package` results from GitHub Actions. |

## Current verification evidence

Completed on 2026-11-05 for the current hardening batch:

- Focused `go test -race` runs cover app policy, reconnect, model serialization, protocol fixtures,
  reporting, result folding, scheduler/service memory stress, runtime classification, assertion
  conformance, and integration lifecycle behavior.
- `gdkit lint check --minimum-version 0.10.0 .` selected 27 files with no diagnostics.
- `gdkit format check --minimum-version 0.10.0 --diff .` selected 27 files.
- `gdkit arch check --minimum-version 0.10.0 .` selected all 7 shipped runtime files and 39
  dependencies.
- `gdkit uid check --minimum-version 0.10.0 .` selected 27 files.
- `scripts/check` passed, including golangci-lint (0 issues), the complete race suite, vet, build,
  all strict gdkit gates, and deliberate gate-failure fixtures.
- Worker handshakes now require numeric Godot 4.7 major/minor identity after the authenticated
  runtime/protocol handshake. Focused race tests reject Godot 4.6, 5.0, and malformed version
  fields, while the complete real-Godot suite passes on 4.7.2.
- Fresh-checkout bootstrap/import has its own one-shot `project_bootstrap_import` timing. Daemon
  and foreground discovery propagate it without replaying stale startup time from a reused worker
  or dynamic-discovery cache hit; the real fresh-checkout integration test requires the phase.
- `GDTEST_PROFILE_BENCHTIME=1x scripts/profile <temporary-directory>` produced valid CPU and heap
  profiles, the retained symbolizing test binary, environment and benchmark records, and top-30
  summaries for every specified synthetic performance corpus.
- The release workflow passes `actionlint`, runs the canonical source/race/real-engine/gdkit gate
  before packaging, and grants release-write permission only to the dependent packaging job.
- `scripts/package-addon 0.0.0-completion-audit` and
  `scripts/test-package-addon 0.0.0-completion-audit` passed after the final hardening changes,
  including byte-for-byte reproducibility, exact slice contents, repeat-install cleanliness,
  host-only/default/all-platform scratch installs, and an installed 4.7.2 worker handshake.
- gpm PR #58 passed its build/test and lint jobs, merged at commit `7be106f`, and released as
  v0.6.0 by successful workflow run `42015313749`. The published macOS arm64 archive matched its
  checksum, reported `gpm version 0.6.0`, and exposed the exact `--host-tool` contract; the pinned
  Linux installer downloaded and executed both published x86-64 and arm64 archives in clean
  architecture-matched containers. `scripts/package-addon 0.0.0-gpm-0.6-audit` and
  `scripts/test-package-addon 0.0.0-gpm-0.6-audit` then passed with the released macOS binary.
- Release workflow run `42017841320` passed its quality and package jobs and published the initial
  gdtest v0.1.0 release. A subsequent clean public install exposed recovered Godot bootstrap parse
  diagnostics on the first run. PR #1 added a regression test and buffered pre-handshake process
  output so a successful bootstrap retry is quiet while genuine startup failures retain their
  bounded diagnostic tails. Both required PR checks passed, and squash commit `ceffcf0` contains
  the fix.
- Patch release run `42019524497`, invoked with only the `patch` choice, passed the canonical
  quality and package jobs and atomically published gdtest v0.1.1 from `ceffcf0`. The release has
  core plus macOS/Linux arm64/x86-64 slices and a gpm index. A fresh consumer downloaded the
  published gpm 0.6.0 macOS arm64 archive, used `gpm add ... --version v0.1.1 --host-tool`, and
  obtained `platforms = []`, the pure core, and only `bin/macos-arm64/gdtest`. The project-local
  executable reported 0.1.1; its first run printed only the successful three-case summary with no
  Godot banner or parse diagnostics. An intentional fixture returned exit 1 with
  `failing.test.gd:7`, and repeated installation left the committed consumer worktree clean.
- Classic main branch protection was read back through the GitHub API with `strict: true` and the
  GitHub Actions contexts `check` and `package` (app id 15368). Pull requests remain required, and
  force pushes and branch deletion remain disabled.
- `scripts/package-addon 0.0.0-hardening` and `scripts/test-package-addon 0.0.0-hardening` passed
  with reproducible core/macOS/Linux slices, exact selected-tree reassembly, version handshakes,
  clean first Godot import, and host-only/default/all-platform scratch installs.
- `scripts/package-addon 0.0.0-audit` and `scripts/test-package-addon 0.0.0-audit` additionally
  prove that a cross-compiled release binary's standalone `gdtest init` installs its exact embedded
  runtime version and completes a real worker handshake; the development version cannot leak into
  a release installation.
- `GDTEST_PERFORMANCE_SAMPLES=5 GDTEST_LATENCY_SAMPLES=30 scripts/benchmark` passed the size
  sweeps, 64-session scheduler, real-Godot 10,000-assertion/10,000-dynamic-case corpora, and the
  real local-daemon latency corpus. Ready-daemon median/p95 were 0.057/0.224 ms; direct warm
  daemon/worker median/p95 were 13.8/23.6 ms; and complete Cobra CLI median/p95 were 27.9/34.5 ms.
  All are below the tracked 5 ms and 50/100 ms objectives. The full-CLI corpus measures process startup, project and
  configuration identity, both discovery phases, reporting, and the daemon/worker request rather
  than presenting the direct request as end-to-end command latency. A prior run under unrelated
  Swift compiler saturation observed 110.5/168.0 ms full-CLI median/p95 and remains disclosed as a
  contended diagnostic rather than replacing the quiet reference.
- The current migration regression fixture executes three real-Godot cases after rewriting nested
  `Vest.get_tree()` access and strict inherited-name conflicts.
- Parsed GDScript AST artifacts are versioned by tool/parser identity and relative path plus source
  content, reject corrupt payloads, publish atomically through the shared cache, and are reused when
  aggregate discovery configuration changes. Static manifests retain per-script metadata and
  dependency fragments; compatible dynamic manifests remain separately generation-rebound. The
  focused race tests and `scripts/check` pass. Two consecutive foreground discoveries of all 682
  Uzir files emitted identical 8,238-case manifests; the persisted cache-hit run took 4.12 seconds
  and did not invoke Godot.
- User `log_level` now filters the bounded JSONL daemon log at write time. Lifecycle failures and
  janitor/panic diagnostics carry error severity, protocol rejection is warning severity, and
  debug-only worker reuse/discovery records remain available without weakening error retention.
- The real-Godot helper conformance fixture proves `until(..., 0.0)` has no internal deadline and
  that negative or non-finite sleep durations, polling timeouts, and polling intervals produce
  source-located framework-error outcomes without poisoning the reusable worker.
- Build identity is hashed once per command, executable metadata identifies Godot without invoking
  `godot --version` on each run, and a strict `session.generation` RPC reconciles source state
  without starting or pinging a worker. Focused race tests cover source advancement, zero worker
  creation, strict decoding, and concurrent generation lookup during an active run. Doctor still
  executes and reports the human-readable Godot version.
- Generation reconciliation hashes current file contents but reuses parsed structural state only
  for exact path-and-content matches. Index and manifest callers that need only the content
  fingerprint do not parse GDScript. Focused race tests cover reuse, invalidation, and malformed
  content on the hash-only path.
- Multi-file execution now uses a bounded lane pool instead of one Godot process per file. The
  primary worker completes initial bootstrap before extra lanes start and remains reusable across
  commands; extras are command-scoped. Real-Godot reset coverage proves that the startup
  `AudioBusLayout` is restored, and each process uses an opaque private `user://` directory that is
  removed on exit and failed startup. See ADR 0006.
- Pooled multi-file responses and their immutable terminal event now retain phase-separated
  critical-path timings for scheduler wait, worker acquisition/startup, script load and dynamic
  definition, hooks and cases, serialization, reset, and total daemon time. A repeated race test
  covers concurrent aggregation without sharing mutable event metadata.
- `prek run --all-files` passes on `main`; the standard whitespace hooks leave the two authoritative
  specification files byte-identical, and the hook configuration no longer contradicts the
  required cohesive local milestone commits.
- `scripts/package-addon 0.0.0-final-audit` and
  `scripts/test-package-addon 0.0.0-final-audit` pass. The isolated sibling gpm implementation
  commit `80a6244` and test commit `67e8265` also pass gofmt, module-tidy diff, vet, build,
  golangci-lint, the complete race suite, and `prek run --all-files`. The command-level test uses
  a real reproducible slice package and verifies the documented one-command transaction, explicit
  empty addon platforms, host-only materialization, machine-independent complete lock pins, and
  rollback coverage; the commits are now available in released gpm 0.6.0.
- `scripts/check`, `prek run --all-files`, `scripts/package-addon
  0.0.0-worker-pool-audit`, and `scripts/test-package-addon
  0.0.0-worker-pool-audit` pass after the bounded worker-pool and isolation changes. The package
  tests include reproducibility, exact slice reassembly, same-version runtime handshakes, and
  host-only, default `platforms = []`, and all-platform installations.
- A pristine Linux arm64 container installed checksum-pinned stock Godot
  `4.7.2.stable.official.ed1daf0bf` and passed the race-enabled integration, shared protocol, and
  worker/API suites. It exposed and fixed a protocol-fixture dependency on a pre-existing global
  class cache. The same container installed the then-current checksum-pinned gpm 0.5.1 release
  binary and passed `scripts/test-package-addon 0.0.0-linux-arm64-audit`, including execution of
  the packaged Linux arm64 host binary. CI and release workflows now use verified release installers;
  the prior `go install` command produced `gpm version dev` and could not satisfy the packaging
  version gate. The x86-64 installer paths independently verified both release-asset digests and
  exact Godot/gpm version output under Linux emulation. CI installs gdkit from its pinned v0.10.0
  module and rejects any different reported version. `actionlint` also passes for both workflows.
- Packaged-install verification runs `doctor` from the project-local host executable under an
  isolated home and requires its project, engine, runtime, import-cache, daemon namespace/status,
  worker, and static/completed discovery fields before stopping the exact release daemon. This
  exposed the Unix socket limit for long cache paths; bounded hashed fallback sockets now retain
  private permissions and deterministic namespace identity, with real server/race coverage and
  successful macOS and Linux arm64 package runs. See ADR 0007.

## Uzir customer dogfood

The first-customer audit used `/Users/christian/CafecitoGames/uzir-gdtest-dogfood` on the local
`local/gdtest-dogfood` branch. Nothing was pushed and the Uzir main worktree remained clean.

- The source inventory contains 682 Vest files. The current migration check produces 2,580
  source-located findings: 1,607 utility rewrites, 682 base-class rewrites, 138 hook-type
  rewrites, three parameter-provider rewrites, 59 inherited-name warning rewrites, and 91 precise
  signal-capture findings.
- The historical “54 unsupported files” were 54 unique files across overlapping categories. The
  41 files with 93 inherited-name findings included 34 nested-scope false positives that are now
  fixed; the remaining 59 genuine conflicts across 25 files receive mechanical warning
  annotations. Eleven files contained 16 nested `Vest.get_tree()` calls that now rewrite
  mechanically. Five files contained the only deliberately unsupported runtime feature: 45
  non-persistent signal captures and 46 reads.
- Nested classes no longer produce inherited-name false positives. All 16 nested
  `Vest.get_tree()` calls migrate to a typed active `SceneTree`, and the 59 genuine local,
  parameter, loop, and lambda conflicts receive statement-scoped Godot warning annotations.
- Only five files remain intentionally non-mechanical because `api-spec.md` deliberately defers
  Vest signal capture. They contain 45 simple non-persistent captures and 91 total calls/findings.
  The other 677 files are the mechanically supported corpus.
- Foreground discovery emitted 8,055 stable cases from those 677 files. The manifest is larger
  than the old 64 KiB decoder buffer and supplied the regression corpus for bounded fragmented
  JSONL decoding.
- The supported corpus completed with `8055 passed, 0 failed, 0 errors, 0
  skipped, 0 todo, 0 void, 0 canceled` and no stderr output.
- An Uzir-local typed base implemented the five files' existing capture calls with native Godot
  `Signal` connections, without changing gdtest's v1 API. The combined 682-file run completed
  with `8238 passed, 0 failed, 0 errors, 0 skipped, 0 todo, 0 void, 0 canceled`. Its only stderr
  was Uzir's pre-existing unavailable macOS iOSAuthenticationKit extension and disabled Sentry
  startup messages.
- After bounded worker pooling and isolation hardening, a fresh four-lane run completed with
  `8238 passed, 0 failed, 0 errors, 0 skipped, 0 todo, 0 void, 0 canceled` in 96.13 seconds. A
  same-configuration selected follow-up reused PID 46584 and completed in 3.48 seconds. Four
  distinct worker data directories were observed during the corpus and none remained after daemon
  shutdown.
- Strict customer-project checks then passed: gdkit lint, canonical formatting over 2,270 files,
  architecture over 2,274 files and 45,910 dependencies, and UID identity over 2,274 files.
- The audit found and fixed full-import bootstrap termination, large protocol messages,
  non-instantiable-script diagnostics, foreground `list`, provider markers in the first default
  argument, inherited API name conflicts, nested-class utility rewrites, process-per-file startup,
  concurrent cold-import races, shared `user://` corruption, and leaked `AudioServer` state.

The converted customer worktree remains an isolated, uncommitted experiment. The only
non-mechanical source is its documented project-local bridge for the five signal-capture files;
the Uzir main worktree remains clean and nothing was pushed.

## Case-scoped signal probes

Implements `watch_signal` and `GDTestSignalProbe` / `GDTestInvocation` from issue #3, the Vest
signal-capture migration subset, and the ADR for the renamed probe disconnect method (ADR 0008).

- Real-Godot conformance (`fixtures/godot/api/signal_probes.test.gd`): 14 passing cases cover
  zero- through eight-argument user signals, built-in signal arity, ordered and defensive records,
  sequence numbers, independent probes beside pre-existing connections, manual stop, awaited success
  and timeout, freed owners, and cross-case cleanup on one persistent worker
  (`internal/worker/signal_probe_godot_test.go`). Nested emitted collections are snapshotted at emission.
- Invalid inputs (`fixtures/godot/api/signal_probe_failures.test.gd`): null signal, freed owner,
  arity above eight, negative count, negative timeout, and out-of-range index each end `error` with a
  source-located framework diagnostic.
- Migration goldens (`fixtures/migration/signal_capture.*`) prove conversion of counts, indexes,
  emptiness checks, bare captures, and collision-free names, and preservation with precise findings
  for every blocked form. The migration is idempotent and passes gdtest's static discovery contract.
- Uzir dry run (`migrate vest --check` over the five signal-capture files) finds all 45 captures and
  46 reads. It converts 19 captures and 20 reads. Of the 26 preserved captures, 11 are helper-function
  captures and 15 read through unsupported forms (local aliases and whole-list comparisons). Their
  findings are source-located. The five files still contain other unsupported Vest constructs and
  retain the project-local bridge for the preserved captures, so they are not yet run as converted.
- `scripts/check` passes (gofmt, tidy, golangci-lint, `go test -race ./...`, vet, build, strict
  gdkit lint/format/arch/uid, and quality gates).
- Not verified here: `scripts/package-addon` and `scripts/test-package-addon` require gpm 0.6.0 or
  newer. The installed `gpm` reports `dev`, and the released module is not reachable from this
  machine, so the packaging gate remains to be run in an environment with gpm 0.6.0.

## Generated test doubles

Implements `gdtest generate doubles`, the `test_doubles` configuration, the `GDTest.double_context()`
runtime (`GDTestDoubleContext`, `GDTestDoubleMethod`), and the ahead-of-time generator in
`internal/doubles`. The contract is `api-spec.md` section 14.7, and the decision record is
ADR 0009.

- Example (`examples/basic`): `inventory.gd` and `shop.gd` are hand-written. The generated
  `doubles/inventory_double.gd` and its `.uid` are committed and not hand-edited. The injection
  test `inventory_double.test.gd` covers sticky FIFO results, sync and async `then_answer`,
  `then_call_real`, void `then_return()`, `calls()` arguments with a defaulted parameter, and
  `reset()`. Alongside `callback_probe.test.gd`, `gdtest run --no-daemon` on the example reports
  `12 passed, 0 failed, 0 errors` across the example's files, of which the inventory test
  contributes six. The integration test `TestDocumentedBasicExampleExecutes` asserts the `12 passed`
  count and passes under `-race`.
- Gate: `scripts/check` runs `generate doubles --check --project examples/basic` after the build
  step. A one-byte change to the generated file exits `1` and reports `stale:`. Removing the marker
  line exits `2` with a refusal. Restoring the file exits `0`.
- Class names: the example's `Inventory` and `InventoryDouble` duplicate the names of the
  `fixtures/godot/api` classes. `examples/basic` has its own `project.godot`, so the repository-root
  project skips it during import, and no single Godot project contains both declarations. A
  headless import of a copy of the root project reported `Detected another project.godot at
  res://examples/basic. The folder will be ignored.` and registered `Inventory` only once.
- Migration: the runtime-mock finding (`unsupported.runtime-mock`) names `gdtest generate doubles`
  and `docs/vest-migration.md`. The migrator's conversions are unchanged.
- Packaging: `scripts/package-addon 0.0.0-test` includes the four `gdtest_double_*` and
  `gdtest_invocation` runtime files in the core slice. `scripts/test-package-addon 0.0.0-test` passes
  with the release gpm 0.6.0, pinned by `scripts/install-gpm-linux-ci`, including the packaged Godot
  handshake (no skip).
- Not covered by the example: the failure fixtures for unexpected calls, wrong-typed answers, and
  wrong-arity answers live in `fixtures/godot/api/double_failures.test.gd` and are asserted by
  `internal/worker/double_godot_test.go`. Those fixtures are not part of the example project.
- Known pre-existing condition: Godot prints `ObjectDB instances were leaked at exit` for the
  example project run. The unmodified baseline examples (`math.test.gd`, `signal_probe.test.gd`)
  produce the same warning, so it is not introduced by the generated double.
- Review hardening (each item names the test that proves it):
  - Configured class_name collisions with real scripts exit `2`:
    `TestAnalyzeRefusesConfiguredClassNameDeclaredByAnotherScript`,
    `TestBuildIndexDiagnosesDuplicateClassName`, and
    `TestGenerateDoublesRenamedOutputCollidingWithRealScriptFailsClosed`.
  - Ownership under excluded paths is found without parsing the excluded file:
    `TestBuildIndexFindsOwnershipInExcludedScriptsWithoutParsingThem` and
    `TestGenerateDoublesExcludedOutputIsOwnedAndRemovedWhenUnconfigured`.
  - Marker paths with spaces round-trip: `TestBuildIndexRecordsOwnershipForSourcePathsWithSpaces`
    and `TestGenerateDoublesPathsWithSpacesRoundTrip`.
  - `.godot` and `.git` segments are rejected in source and output paths, and indexing skips
    those directories: `TestValidateTestDoublesRejectsInvalidEntries` and
    `TestBuildIndexSkipsGodotAndGitDirectories`.
  - Global enum returns are checked as enums: `TestAnalyzeReturnCheckTable`.
  - Output rename convergence: generated doubles never enter the class map, so a renamed output
    keeps its class_name and an interrupted rename converges:
    `TestBuildIndexGeneratedDoublesNeverDeclareClasses`,
    `TestGenerateDoublesRenamedOutputKeepsClassNameAndConverges`, and
    `TestGenerateDoublesInterruptedRenameConvergesByRemovingOldOutput`.
  - Removal preflight: every removal is proven before the first rename, so a failed probe or a
    vanished owned file changes no target: `TestWriteRemovalProbeFailureChangesNoTarget`,
    `TestWriteRefusesUnexpectedFileRemovedSincePrepare`, and
    `TestGenerateDoublesUnremovableOwnedFileChangesNothing`, which uses real permissions and is
    skipped under root.
  - Marker-owned scripts are recognized before parsing, so a generated file with a corrupted body
    is still regenerated or removed: `TestGenerateDoublesCorruptedOwnedOutputIsRegeneratedAndRemovable`.
  - Outputs that differ only in case are rejected as duplicates, because they name one file on
    case-insensitive filesystems: `TestValidateTestDoublesRejectsInvalidEntries`.
  - An owned output that is the same file as a case-variant configured output is never removed,
    so a case-only rename on a case-insensitive filesystem keeps the new output:
    `TestPrepareKeepsOwnedOutputThatAliasesCaseVariantDesiredOutput` and
    `TestPrepareRemovesDistinctOwnedOutputDifferingOnlyInCase`.
  - An unimplemented abstract method starting with `_` is refused instead of producing an
    uninstantiable double: `TestAnalyzeRefusesUnimplementedAbstractPrivateMethod`.
  - Caller locations skip only `res://addons/gdtest/`, so a user test under a nested
    `addons/gdtest` directory keeps its line:
    `TestGodotDoubleCallerUnderNestedAddonsDirectoryKeepsItsLocation`.
  - A project `class_name` equal to a generated inner class (`GDTestControls` or a
    `<Method>Method` controller) is refused, because Godot 4.7 rejects an inner class that hides a
    global script class: `TestAnalyzeRefusesGeneratedInnerClassHidingGlobalClass`.
    The configured `class_name` of the double itself is held to the same rule:
    `TestAnalyzeRefusesConfiguredClassNameEqualToGeneratedInnerClass`.
  - The `addons/gdtest/`, `.godot`, and `.git` path rules ignore letter case, so a case variant
    cannot reach the runtime directory on a case-insensitive filesystem:
    `TestValidateTestDoublesRejectsInvalidEntries`.
  - An owned output is never removed while it is the same file as a configured output spelled
    differently, including through a directory symbolic link inside the project:
    `TestGenerateDoublesOutputThroughDirectorySymlinkStaysOwned`.

## Case-scoped callback probes

Implements `GDTest.callback_probe(argument_count: int = 0) -> GDTestCallbackProbe` from issue #5
and `api-spec.md` section 14.9, unifying probe ledger, defensive argument snapshotting, and
asynchronous `wait_until_count` handling across `GDTestSignalProbe` and `GDTestCallbackProbe` in
`addons/gdtest/probe_ledger.gd`.

- Shared ledger and cross-source ordering: `GDTestSignalProbe`, `GDTestCallbackProbe`, and
  `GDTestDoubleContext` allocate from one case-local monotonic sequence counter on `GDTest`, so
  `GDTestInvocation.sequence` orders signal emissions, callback invocations, and generated double
  calls within a case and resets on the next case.
- Closure retention and persistent-worker isolation: `GDTestCallbackProbe.callback()` builds an
  exact-arity (`0..8`) closure in a static helper that captures only an internal `_CallbackGate`.
  Closing the probe at case end severs `_CallbackGate` and `CaseContext` references to the ledger,
  `GDTest` instance, `SceneTree`, and failure sink. Late calls on a retained `Callable` mutate no
  probe state, emit no cross-case diagnostic or stderr output, and increment a bounded (1,024-cap)
  counter surfaced in `run_finished` metadata and logged by `SessionService` at `debug` severity
  (`worker_late_callbacks`).
- Real-Godot conformance (`internal/worker/callback_probe_godot_test.go`):
  - `fixtures/godot/api/callback_probes.test.gd` (11 passing cases): default zero arity, synchronous
    recording before returning to caller, arities `0..8`, defensive `GDTestInvocation` and nested
    collection snapshots, async completion/error waits, immediate return when satisfied, positive
    deadline expiry returning `false` without assertion failure, pending wait wakeup on `close()`,
    idempotent `close()`, cross-source sequence ordering across `watch_signal`, `callback_probe`,
    and `InventoryDouble`, sequence reset across cases, and deterministic `WeakRef` release of both
    `GDTest` and `GDTestCallbackProbe` while `probe.callback()` stays retained.
  - `fixtures/godot/api/callback_probe_failures.test.gd` (9 error cases): negative arity, arity
    above eight, negative count, negative/infinite/NaN timeouts, negative and out-of-range
    `arguments_at` indices, and invalid index after mid-case `close()` each report source-located
    framework errors at the exact test call site.
  - `fixtures/godot/api/callback_probe_outside_case.test.gd`,
    `fixtures/godot/api/callback_probe_class_initializer.test.gd`, and
    `fixtures/godot/api/callback_probe_suite_hook.test.gd`: outside-case creation in providers,
    member initializers, and suite hooks returns a closed inert probe with an invalid `Callable()`,
    reporting source-located `worker.discovery` diagnostics during `Discover` and `worker.framework`
    diagnostics during suite-hook `Run` while skipping the affected suite body and attempting
    cleanup hooks.
  - `fixtures/godot/api/callback_probe_leak.test.gd` and
    `fixtures/godot/api/callback_probe_timeout.test.gd`: retained callbacks invoked >1,024 times in
    later cases and subsequent runs on the same persistent worker PID pass with bounded
    `late_callback_invocations: 1024` metadata (omitted on clean runs) while `WeakRef` proves the
    prior run's suite was freed; unbounded `wait_until_count(1)` yields cleanly to external worker
    `CaseTimeout`.
- Migration, examples, and packaging: `internal/migrate` registers `callback_probe` and
  `double_context` in `gdtestInheritedNames` (`TestMigrationReportsCallbackProbeAndDoubleContextNameConflicts`)
  without adding new Vest API conversions, `docs/vest-migration.md` documents the manual callback
  probe recipe, `examples/basic/callback_probe.test.gd` executes under
  `TestDocumentedBasicExampleExecutes`, and `scripts/package-addon 0.0.0-issue-5` plus
  `scripts/test-package-addon 0.0.0-issue-5` passed alongside `scripts/check` on Godot 4.7.2 and
  gpm 0.6.0, verifying the shipped core files and packaged `callback_probe` runtime handshake.

## Post-Discovery Framework Error Reporting

- Runtime drainage and lifecycle cleanup (`addons/gdtest/gdtest.gd`, `addons/gdtest/protocol.gd`,
  `addons/gdtest/worker.gd`, `addons/gdtest/worker_case_task.gd`):
  - `_require_registration` routes through `_record_framework_error` so calling `define`, `test`,
    or `test_each` inside an active case marks that case `error` with a source-located `framework`
    diagnostic instead of appending silently to `_gdtest_discovery_errors`.
  - `worker.gd` drains `_gdtest_discovery_errors` immediately after every execution-time hook
    (`before_all`, root and nested `before_suite`, nested and root `after_suite`, `after_all`),
    after each case, and before `suite_finished`, emitting source-located `worker.framework`
    `worker_error` events with normalized project-relative paths (no `res://` prefix) and counting
    each error in the file and run totals.
  - Framework errors in `before_all`, root or nested `before_suite`, and `before_case` /
    `before_each` prevent the affected file, suite, or case body from running while still
    attempting applicable cleanup hooks (`after_case`, `after_suite`, `after_all`) per `api-spec.md`
    section 8.
  - `GDTest._gdtest_dispose()` clears dynamic registration closures and probe contexts after
    discovery, normal execution, and skipped prepared files so `RefCounted` suites leave zero
    leaked `ObjectDB` instances on worker exit.
- Go orchestration, folding, and reporting (`internal/worker`, `internal/service`,
  `internal/results`, `internal/reporter`, `internal/app`):
  - `worker.Process` treats `worker.framework` as a recoverable diagnostic so persistent workers
    reset and continue serving subsequent runs, and `GodotExecutor.Run` applies the same
    project-relative diagnostic path validation as `worker.Process`.
  - `SessionService.runFiles` promotes aggregate `run_finished` status on `worker_error`,
    `suite_finished`, and per-file `run_finished` events across multi-file runs.
  - `results.Collector` folds `worker.framework` events into `Summary.Errors` and `Summary.Errored`
    without marking `Summary.Infrastructure`, so execution-time framework misuse exits with
    `ExitFailures` (`1`) while real discovery/protocol/worker failures retain `ExitError` (`2`).
  - `reporter.Terminal` renders `ERROR <name> (<file>:<line>): <message>` when a `worker_error`
    carries source location metadata.
- Verification (`fixtures/godot/api/hook_misuse.test.gd`,
  `internal/worker/hook_misuse_godot_test.go`, `internal/integration/godot_test.go`,
  `internal/results/results_test.go`, `internal/reporter/reporter_test.go`,
  `internal/service/session_test.go`, `internal/app/app_test.go`): unit and real-Godot tests prove
  ordered, source-located framework error reporting across `before_all`, `before_suite`,
  `after_suite`, `after_all`, and in-case registration misuse in foreground, JSONL, and multi-file
  session runs.

## Scoped autofree and node leak detection

Implements `GDTest.autofree(node: Node) -> Node`, end-of-scope `queue_free()` drainage, post-scope
orphan and whole-`SceneTree` stray node leak detection, `gdtest.json` `leak_check` configuration,
`case_warning` events, and protocol version 3 from issue #15 (`api-spec.md` section 14.10, `spec.md`
sections 9 and 11, and ADR 0010).

- **Default policy behavior change (pre-1.0):** `leak_check.policy` defaults to `"fail"` when
  `leak_check` or `policy` is omitted from `gdtest.json`. Existing projects whose tests leave
  unparented `Node` orphans or stray `SceneTree` children behind at the end of a case, suite, or
  file scope now fail with source-located `assertion: "leak"` diagnostics unless nodes are
  registered with `autofree(...)`, freed before scope teardown, exempted in `leak_check.ignore`, or
  configured with `"policy": "warn"` / `"policy": "off"`.
- **Runtime and protocol (`addons/gdtest/autofree_registry.gd`,
  `addons/gdtest/worker_leak_tracker.gd`, `addons/gdtest/gdtest.gd`, `addons/gdtest/worker.gd`,
  `addons/gdtest/protocol.gd`, `addons/gdtest/version.gd`):**
  - `AutofreeRegistry` tracks registered `Node` instance IDs across stacked `file`, `suite`, and
    `case` scopes with narrowest-scope-wins ownership, reverse-order `Object.free()` release
    skipping parent-covered descendants, and a teardown closing guard.
  - `worker_leak_tracker.gd` captures `Node.get_orphan_node_ids()` and full `SceneTree.root`
    (`get_children(true)`) baselines per scope, absorbs inner-scope survivors into open ancestors
    to avoid double-reporting, matches all four `ignore` forms across whole subtrees, collapses
    remaining leaks to subtree roots with `descendants` counts, sorts deterministically by UTF-8
    path/class/name plus instance ID, and caps `metadata.leaks` at 20 with `metadata.omitted`.
  - Timed-out and canceled scopes skip `autofree` release, the one-frame `process_frame` drain, and
    the leak check while preserving synchronous worker tainting.
  - Both client/daemon and daemon/worker JSONL protocols advance to version 3; protocol fixtures in
    `fixtures/protocol/*.jsonl` round-trip at version 3.
- **Go configuration, plan/cache identity, folding, reporting, and migration (`internal/model`,
  `internal/config`, `internal/app`, `internal/service`, `internal/worker`, `internal/results`,
  `internal/reporter`, `internal/migrate`):**
  - `config.LeakCheck` strictly decodes `policy` and `ignore`, rejecting unknown keys, `null` or
    non-object values, duplicate entries, non-`res://...gd` paths, and invalid identifiers with exit
    code `2`.
  - `TestPlan.LeakCheck` remains backend-neutral and participates in plan validation and dynamic
    discovery configuration cache identity.
  - `results.Collector` and `reporter.Terminal` fold and render both `case_warning` (`WARN ...`,
    exit `0`) and empty-`test_id` suite/file leak failures (`FAIL (<file>:<line>): ...`, exit `1`).
  - `internal/migrate` adds `autofree` to `gdtestInheritedNames` while keeping Vest API conversions
    feature-frozen; `docs/vest-migration.md` documents the manual `autofree` conversion recipe.
- **Verification:**
  - `examples/basic/autofree.test.gd` exercises suite-scoped and case-scoped `autofree` plus
    `queue_free()` drainage (`TestDocumentedBasicExampleExecutes` asserts `16 passed`).
  - `internal/integration/leak_check_test.go` verifies orphan, stray, collapsed-subtree, and
    autoload leaks, `queue_free()` drainage, `autofree` across all hook/case scopes, reverse
    ordering, deduplication, narrowest-scope-wins, `error > fail` status precedence, all four
    `ignore` forms, `warn` and `off` policies, suite/file hook attribution, the 20-entry cap,
    discovery/case misuse diagnostics, timeout skip, and persistent-worker PID isolation.
  - `scripts/check`, `scripts/package-addon 0.0.0-issue-15`, `scripts/test-package-addon
    0.0.0-issue-15`, and `scripts/benchmark` pass (with overhead recorded in `docs/performance.md`).

## Per-file case subsets and stamped focus (issue #23)

Milestone 1 of the test-file sharding design (epic #26). The worker protocol can now express
"run exactly these case IDs of this file entry" — including dynamically registered and
parameterized cases — and carry an authoritative plan-level focus decision, without any
user-visible behavior change: the app does not set the new fields yet and unsharded plans
serialize byte-identically to version 3.

- Plan schema (`internal/model/model.go`):
  - `FilePlan.CaseIDs` (`case_ids,omitempty`) is an explicit ordered per-file case subset. Absent
    (nil) keeps whole-file behavior; an explicit empty array is a legal empty shard that selects
    nothing and runs no hooks. `FilePlan.MarshalJSON` preserves the nil-versus-empty distinction
    so unsharded plans stay byte-identical.
  - `TestPlan.HasFocus` (`has_focus,omitempty`) is a tri-state plan-level focus stamp: `nil` keeps
    worker-side computation, `true`/`false` overrides it for both the only-mode policy check and
    the `focus_only` filter.
  - `FilePlan.ValidateCaseIDs` rejects empty and duplicated entries within one file entry, and
    both `validateWorkerPlan` and `validatePlan` apply it before dispatch.
- Version fence: `model.ProtocolVersion`, `protocol.Version`, `daemon.ProtocolVersion`, and
  `WORKER_PROTOCOL_VERSION` advance 3 → 4 together. Daemon namespaces isolate by protocol
  version, the worker hello handshake rejects mismatches, and `validateWorkerPlan`/`validatePlan`
  reject plan versions other than 4 before dispatch.
- Worker (`addons/gdtest/worker.gd`):
  - `_prepare_file` carries a file entry's `case_ids` into its prepared file.
  - `_apply_case_filters` (successor of `_apply_selected_ids`) filters each prepared file by its
    `case_ids` when present, intersected with plan `selected_ids` when `selection_applied` is
    true — a case must pass each filter. Filtering preserves case order and `suite_infos`, so
    nested-suite traversal is untouched.
  - `_plan_has_focus` returns the stamped `has_focus` when present and otherwise computes focus
    from the prepared cases as before; the only-mode policy check and `focus_only` consume it.
- Fixtures (`fixtures/protocol/`): all envelope versions advance to 4 and the new
  `run-request.jsonl` carries a file entry with `case_ids` (including a parameterized row ID)
  and a stamped `has_focus`, decoded by `TestLanguageNeutralFixturesDecode`,
  `TestRunRequestFixtureCarriesShardFields`, and the GDScript fixture runner.
- Verification:
  - `internal/model` pins nil/empty `case_ids`, tri-state `has_focus`, byte-identical unsharded
    serialization, and case-ID validation.
  - `internal/worker/plan_validation_test.go` and `internal/service/plan_validation_test.go` pin
    protocol fencing and per-entry subset rejection; `decodeStrict` accepts the shard fields and
    still rejects unknown ones; the service folds duplicate-path file entries into one
    `run_started`/`run_finished` pair while dispatching each entry separately.
  - `internal/worker/per_file_subset_godot_test.go` runs real Godot workers: two same-path
    entries with disjoint `case_ids` run exactly their cases once each in discovery order
    (dynamic, parameterized, and static cases), `case_ids` intersects `selected_ids`, a stamped
    `has_focus` overrides per-worker computation in both directions (`only_mode: "require"` with
    `has_focus: false` fires the policy error exactly once), and an explicit empty `case_ids`
    selects nothing and runs no hooks.

## Suite- and case-level partitioning (issue #24)

Milestone 2 of the test-file sharding design (epic #26). Large selected files — and
single-file projects — now fan out across workers as same-path shards when
`partition` is enabled, with hook semantics preserved per mode and default behavior
byte-identical. See ADR 0011.

- Partitioner (`internal/shard`): pure and deterministic; the suite cut rule forbids a
  boundary any non-root suite spans, `case` mode cuts anywhere, greedy packing targets
  `ceil(total/shard_count)` with `shard_count = min(jobs, legal cuts + 1)`,
  `MinCasesPerShard = 16`, and the output is proven pairwise disjoint and
  order-covering with a fallback to the unsplit file.
- Configuration (`internal/config`): `gdtest.json` gains `"partition"` (`"file"` default,
  `"suite"`, `"case"`), strictly decoded and validated; unknown values are configuration
  errors (exit 2).
- CLI (`internal/app`): `gdtest run --partition <mode>` (and `watch`) overrides the
  configured value, validated before project access following the `--jobs` pattern;
  `--jobs` help now covers files and shards.
- App wiring (`internal/app/partition.go`): focus is resolved app-side (non-only cases
  dropped per file mirroring the worker filter), `plan.HasFocus` is stamped so every
  shard applies one decision, `only_mode` `require`/`forbid` violations are pre-flighted
  exactly once before partitioning, plan files are built from shards with per-entry
  `case_ids` while `selected_ids` stays the selection union driving report order, and the
  event sink dedupes repeated `worker_error` diagnostics across shards of one file by
  (file, name, message).
- Service (`internal/service`): no scheduler changes; `run_finished` metadata now carries
  `"files"` (distinct paths) and `"shards"` (dispatched entries). A latent data race on
  the multi-file failure path — a canceled `future.Wait` could return while the submitted
  operation still mutated worker-lane state — is fixed by draining the future in
  `schedule` before returning.
- Documentation: ADR 0011, spec.md sections 9 and 13, and api-spec.md section 8.2 (mode
  table, config and flag, hook guarantees, and a runnable example).
- Verification:
  - `internal/shard`: table tests for the cut rule (adjacent, nested, root-only static
    cases, parameterized rows), packing thresholds, the jobs bound, and the
    fallback-to-unsplit path on duplicate IDs; a deterministic property test covers
    determinism, disjointness, union coverage, order preservation, and no suite spanning
    a shard boundary in suite mode.
  - `internal/config`: valid modes accepted, `file` default when absent, unknown values
    rejected.
  - `internal/service`: shards of one file occupy separate lanes, exactly one
    `run_started`/`run_finished` pair, `files`/`shards` metadata, and a failing shard
    fails the run while its sibling observes cancellation.
  - `internal/app`: plan construction (per-entry `case_ids`, union `selected_ids`,
    stamped `has_focus`, unselected entries preserved), app-side focus resolution under
    `auto`/`ignore`, policy pre-flight messages shared with the worker contract, and the
    deduplicating sink.
  - Real Godot (`internal/worker/partition_godot_test.go` on
    `fixtures/godot/api/partitioning.test.gd`): a suite-partitioned run's per-case
    statuses equal the unsharded run with `before_all` once per shard, and case mode
    splits a two-suite file with every case still observing its suite hooks.
  - Integration (`internal/integration/partition_test.go`): `--no-daemon` serial parity
    proves sharded totals, statuses, and report ordering match the unpartitioned run;
    config and flag precedence include exit 2 for invalid values; an empty selection
    succeeds; and JUnit merges a file's shards under one suite. A real session service
    with two Godot child processes proves same-path shards occupy distinct lanes and
    both exact processes are retained and reused on the next run.
  - Consumer verification (2026-11-06): the branch was packaged with
    `scripts/package-addon 0.0.0-issue-24` and installed into a disposable copy of the Uzir
    client project through the real consumer path (`gpm install`, host-only, as
    Uzir's CI does). Its full suite — 676 files, 8161 cases, `--only forbid
    --fail-on-skip --fail-on-todo --fail-on-void` — passed with exit 0 in file mode,
    `--partition suite`, `--partition case`, and suite with `--jobs 8`; per-case
    statuses were byte-identical across all four runs, and `run_finished` metadata
    confirmed real shard dispatch in the initial per-file sizing implementation (676 files →
    1048 shards at the four-worker default, 1463 at the eight-shard bound). Follow-up consumer
    profiling found that this oversharded an already-parallel suite and that auxiliary lanes were
    discarded after every command. The corrected run-wide sizing emits 676 shards for the same
    676-file selection and completes warm in 85.04 seconds with all 8161 cases passing; retained
    lanes reduce a repeated four-way 137-case command from 19.6 to 2.2 seconds. Its case phase is
    3.87x faster than serial; the complete 8161-case suite is 3.20x faster at four jobs (85.04
    seconds) than one job (271.78 seconds). Measurements and fixed-overhead limits are recorded in
    `docs/performance.md`; ADR 0012 records bounded auxiliary-lane reuse.

## Bounded analysis cache and cache CLI (issue #35)

The content-addressed analysis cache had no retention of any kind and no CLI surface.
Because keys include source identity, every edit minted an entry that was never
superseded, and a namespace identifies one exact executable build, so retired builds
accumulated whole directories. A reported workstation reached 10 GB across 35,716
entries and filled its disk; a development machine for this repository independently
reached 6.2 GB across 25,427 entries in 45 namespaces. Measuring one 2.8 GB namespace
attributed 88% of the bytes to 322 whole-project discovery manifests and 12% to 4,209
per-file ASTs, which is why the two are now retained separately. See ADR 0013.

- Artifact classes (`internal/cache`): `Store.Section` scopes entries to a class
  directory below the namespace while sharing one in-process flight map, so each class
  carries its own age bound. `index` writes parsed trees to `ClassAST` and aggregate
  manifests to `ClassManifest`; `dynamic` writes engine-completed manifests to
  `ClassManifest`.
- Recency (`internal/cache`): `Get` refreshes a hit's modification time lazily, at most
  once per `RecencyGrace` (one minute) per entry, so age is measured from last use.
  Access times are not relied on, since `relatime` coarsens them and `noatime` removes
  them. `config.MinimumCacheAge` keeps a configured age ten times above the grace, so a
  short age cannot expire entries that every run still uses.
- Retention (`internal/cache`): `Sweep` applies per-class ages, then a total size cap
  across every namespace evicting least-recently-used entries first, then reclaims a
  namespace whose entries have all expired. The running build's namespace is exempt,
  unrecognized files keep a directory, and abandoned publication temporaries are
  reclaimed after an hour. Reclamation unlinks entries individually and then removes
  directories deepest-first with `rmdir`, never recursively, so a publication that began
  after the scan keeps its namespace; `Store.Put` also retries a publication whose
  directory tree vanished. `SweepIfDue` paces callers through a shared marker file, and a
  marker that cannot be written never stops a sweep, since a full disk is the motivating
  recovery case.
- Configuration (`internal/config`): `config.json` gains `cache_max_age` (default
  `168h`), `cache_manifest_max_age` (default `24h`), and `cache_max_bytes` (default
  2 GiB, `0` for uncapped), strictly decoded and validated. The cache is user-global, so
  a project cannot widen these bounds.
- CLI (`internal/app`): `gdtest cache path|size|clear|sweep`, with `clear --namespace`
  and `clear --older-than`. `doctor` now reports `cache_root`, `cache_entries`,
  `cache_bytes`, and `daemon_bytes`. Daemon state is never removed by either command, so
  reclaiming disk cannot interrupt a running daemon.
- Daemon (`internal/app`): the janitor sweeps every 30 minutes and once at startup,
  gated on the shared cadence so a restart loop cannot re-walk every namespace, and logs
  `cache_swept` with what it reclaimed. A sweep failure is logged and never fails the
  daemon.
- Tests: `internal/cache/retention_test.go` covers class isolation and unsafe section
  names, recency refresh and the no-write-per-read guard, per-class age eviction, the
  global cap crossing namespaces oldest-first, expired-namespace removal with the
  current namespace exempt, daemon state left untouched, `Usage` ordering, `Clear`
  modes and namespace validation, and `SweepIfDue` pacing.
  `internal/cache/retention_race_test.go` carries the independent-review regressions: an
  empty fanout directory a publisher may own survives a sweep, publication survives a
  concurrent sweep of the same root, a namespace holding an in-flight temporary is kept
  with its temporary intact, `reclaimNamespace` refuses a non-empty namespace, a hit
  inside a thirty-minute age keeps the entry alive, and a sweep still reclaims when its
  marker cannot be written. A second round added: eviction skips an entry republished
  after the scan, `Sweep` and `Clear` keep counting an entry they could not remove, and
  `cache clear --older-than` is refused below the recency grace. A third round added: the
  size pass verifies identity before unlinking and re-reads a record the age pass spared,
  and an explicit `--older-than` below `config.MinimumCacheAge`, including zero, is
  refused rather than falling through to an unfiltered clear. A fourth round added:
  an already-empty namespace is left for a publisher, `--namespace=` is refused, both
  flags are validated before the cache directory is resolved, and `cache size` formats
  totals and rows from one measurement so they cannot disagree. A fifth round added:
  reclamation removes only directories the scan found entries in, `Clear` takes the same
  already-empty guard as `Sweep`, the size pass re-reads its records before measuring,
  and the CLI latency benchmark gives its child processes a throwaway user cache so the
  daemon it starts cannot evict this machine's real artifacts. `internal/index` and
  `internal/dynamic` prove class placement at the real call sites; `internal/config`
  covers defaults, overrides, and validation; `internal/app/cache_test.go` covers the
  command tree, output shape, and the configuration-to-policy mapping.

No migration is needed: a build carrying this change starts an empty namespace, and the
expired-namespace rule reclaims the previous layout. Entries found without a class fall
to the default age bound.

## Trusted directory links (issue #40, ADR 0014)

`linked_roots` in `gdtest.json` names the directory symbolic links a project
trusts. `internal/projectlayout` resolves that list and owns the walk that static
discovery, benchmark discovery, and `watch.RelevantPaths` share; `internal/generation`
authorizes a resolved path against the same layout instead of the project root alone.

- Evidence: a sibling-directory project (`addons/gdtest/gdtest list --no-daemon` in a
  project whose `shared` entry links to `../core`) listed only its own suite before the
  change and refused `shared/linked_test.gd` as an unknown selector; it now lists and
  runs both suites in the foreground and through the daemon, and editing the mounted
  source advances the session generation.
- Tests: `internal/projectlayout/layout_test.go` covers resolution failures, prefix
  ordering, descent into a trusted link, a nested link reported but not followed,
  `fs.SkipDir` over a link's whole subtree, a dangling link, the per-root
  confinement `Allows` enforces, a file link that leaves its authorized root
  staying unpromoted, and which links `UnfollowedLinks` reports. `internal/config` covers the key's defaults and every
  rejection. `internal/discovery` covers discovery and selection of a mounted suite, an
  linked script file read, a linked script that leaves its authorized root skipped
  rather than parsed, an untrusted link left out, and an unusable entry refused. `internal/watch` covers reconciliation behind a trusted
  link and an untrusted one left out. `internal/generation` covers trust being required
  and a linked source that leaves its own target. `internal/integration/linked_root_test.go`
  is the end-to-end regression fixture: list, explicit selector, foreground run, a daemon
  session that runs a mounted case and then rejects a plan built against the generation
  that preceded an edit behind the link, and the warning a project that trusts nothing
  receives, raised after a run that left a reusable discovery result behind, and again
  from benchmark discovery.

Independent review raised three defects, each fixed here with coverage: the walk promoted
any symbolic link to a regular file, which let discovery and benchmark discovery read a
source outside the root authorizing its path; benchmark discovery never reported an
omitted directory link; and the warning rode on the cached static manifest, so adding a
link to an otherwise unchanged project produced no warning at all.

## Reconciled affected-test watch cycles and Milestone 1 (Editor 1) CLI verification (issue #49, ADR 0021)

Implements explicit `full` and `affected` watch modes (`--watch-mode full|affected`,
default `full`), content-proven accounted-snapshot diffing across cycles, rapid-edit
coalescing and mid-run convergence, conservative widening bounded to the user's explicit
scope, error/recovery cycles, backward-compatible per-cycle JSONL reporting, and full
end-to-end verification of all Milestone 1 (Editor 1) CLI contracts on a real Godot 4.7
project.

- Generation & reconciliation (`internal/generation`, `internal/watch`): added
  `generation.ChangedPaths(previous, current)` to compute sorted project-relative
  added, modified, deleted, and renamed paths between snapshots, and exposed
  `watch.Result.Snapshot`, `Reconciler.Snapshot()`, and
  `Reconciler.ChangedPaths(previous)` without adding platform-specific notification
  dependencies.
- Watch stream & fail-closed consumer (`internal/reporter`, `fixtures/stream/watch-affected-cycles.jsonl`):
  extended `StreamWatchCycle` and `WatchCycleReport` with backward-compatible additive
  fields (`watch_mode`, `scope`, `previous_generation`, `changed_paths`, `widened`,
  `widening_reason`, and deduplicated file-level `reasons`), updated
  `ConsumeWatchStream` to preserve them across `watch_cycle_started` and
  `watch_cycle_finished`, and added a path-neutral golden fixture verified by
  `internal/reporter/fixtures_test.go`.
- CLI watch orchestration (`internal/app/watch.go`, `internal/app/app.go`):
  - Validates `--watch-mode` fail-closed (exit `2`, structured `watch_finished` error
    under `--json`) and rejects contradictory `--watch-mode affected` + `--affected`.
  - Tracks `accountedSnapshot` (last cleanly completed cycle) and `lastCycleSnapshot`
    (most recent cycle), coalesces rapid save bursts within a bounded settle window,
    immediately re-reconciles after execution, and refreshes changed paths on
    stale-generation retries so edits made during execution or while broken never get
    lost.
  - Widens conservatively on global inputs (`gdtest.json`, `project.godot`, runtime
    files, `class_name` scripts, autoloads, unknown deleted runtime inputs),
    unresolved dynamic loads within scope, and unproven changes while never escaping
    the explicit selectors, suites, tags, or profile.
  - Proven empty affected cycles succeed (`scope: "empty"`, `status: "empty"`,
    `exit_code: 0`) and keep watch live; invalid `gdtest.json` and discovery/selection
    errors after startup emit explicit error cycles (`status: "error"`, `exit_code: 2`),
    deduplicate unchanged broken-config polls, preserve `accountedSnapshot`, and
    recover cleanly on fix; a disappeared project root emits an explicit
    `watch.project_missing` error cycle (`exit_code: 2`) and terminates cleanly; stop
    via `SIGINT`/`SIGTERM`/`--control-stdin` exits cleanly with `130`.
- Documentation: updated `spec.md` (sections 14.1, 18.1, 21, and 21.1) and added
  ADR 0021 (`docs/adr/0021-reconciled-affected-watch-cycles.md`).
- Verification evidence (real Godot 4.7 project + race-enabled Go suites):
  - Unit tests (`internal/generation`, `internal/watch`, `internal/reporter`,
    `internal/app/watch_test.go`): snapshot path diffs (add/modify/delete/rename),
    fail-closed `--watch-mode` and flag-conflict validation, file-level reason
    deduplication and scope-bounded widening classification, accounted-snapshot union
    recovery across syntax error + revert, broken `gdtest.json` error-cycle
    deduplication and recovery, disappeared-project `watch.project_missing` exit `2`,
    human-readable terminal headers, and `--control-stdin` cancellation (`130`).
  - Real-Godot affected watch suite (`internal/integration/affected_watch_test.go` —
    `TestAffectedWatchCycles`): verified 10-cycle live daemon flow (initial run,
    leaf `src/math.gd` edit narrowing to only `tests/math.test.gd`, unrelated
    `src/unused.gd` edit producing a live empty cycle, `gdtest.json` global widening,
    file rename, file deletion, invalid `gdtest.json` error cycle + widened recovery,
    syntax error + concurrent `src/inventory.gd` edit preserving the concurrent edit
    upon recovery, and clean `--control-stdin` exit `130`); verified dynamic `load(...)`
    and global widening stay strictly bounded to `--tag unit`; verified rapid edits
    written mid-execution converge automatically to the newest state under
    `--no-daemon`; and verified disappeared project root emits `watch.project_missing`
    and exits `2`.
  - Milestone 1 (Editor 1) end-to-end CLI contract verification
    (`internal/integration/affected_watch_test.go` — `TestEditor1CLIContractsEndToEnd`):
    verified on one real Godot 4.7 sample project (`Inventory` with nested `Weapons`
    and `Armor` suites, inherited `# @tags`, `Quick checks` and `Combat suite`
    profiles):
    1. `gdtest list --json`: `schema_version: 1`, `status: "ok"`, nested suite IDs,
       1-based locations, effective inherited tags (`items`, `weapons`, `smoke`,
       `combat`), and deterministic `content_fingerprint`.
    2. `gdtest run --json --suite-id <id> --tag smoke --tag combat --tag-match all --exclude-tag slow`:
       matched and passed exactly 1 case (`sword deals damage`) with valid terminal
       stream completion.
    3. `gdtest profiles --json` and `gdtest run --json --profile "Quick checks"`:
       enumerated configured profiles and ran the exact profile intersection.
    4. `gdtest config show --json`, `gdtest config validate --stdin --json` (rejecting
       unknown keys with exit `2`), `gdtest config apply --dry-run --json`, atomic
       `gdtest config apply --json` with `expected_revision`, stale-revision refusal
       (exit `2`), and idempotent re-apply (`changed: false`).
    5. `gdtest watch --watch-mode affected --json --control-stdin --request-id req-e1-watch --profile "Quick checks"`:
       initial cycle, leaf `src/weapons.gd` narrowing cycle, and clean `--control-stdin`
       cancellation (`130`) verified through `reporter.ConsumeWatchStream`.

## Milestone 2 (Editor 2 — Godot testing workspace): optional companion packaging and end-to-end verification (issues #50–#58, ADRs 0022–0030)

Delivers the complete optional Godot 4.7 testing workspace in `addons/gdtest_editor/`,
its reproducible `gpm` companion packaging (`gdtest_editor-<version>-core.zip` +
`gdtest_editor-gpm-index.toml`), exact 3-way version compatibility enforcement
across editor plugin, runtime, and CLI binary, getting-started & troubleshooting
documentation with actual Godot 4.7 screenshots (`docs/editor-plugin.md`), and
automated end-to-end verification of the packaged workflow in disposable Godot 4.7
projects.

### Milestone 2 delivery matrix (#50–#58)

| Issue | Scope | Key artifacts & ADRs | Verification evidence |
| --- | --- | --- | --- |
| #50 | Optional Godot 4.7 `Tests` dock, runtime probe, `gdkit` feature boundary, smoke harness | `addons/gdtest_editor/{plugin.cfg,plugin.gd,runtime_probe.gd,editor_view_model.gd,tests_dock_view.gd,compact_runner_shell.gd,expanded_workspace_shell.gd,setup_guidance_panel.gd,editor_theme_helper.gd}`, `.gdkit/architecture.json`, `scripts/test-editor`, ADR 0022 | `scripts/test-editor` lifecycle, missing/incompatible runtime, dark/light & `1.0x`/`1.5x`/`2.0x` scale layout matrix, `scripts/test-quality-gates`, `TestEditorPluginHeadlessIndependence` |
| #51 | Asynchronous CLI process bridge, locator, fail-closed JSONL framing, isolated cancellation, unsaved-changes guard | `cli_locator.gd`, `cli_bridge.gd`, `process_adapter.gd`, `process_handle.gd`, `jsonl_stream_framing.gd`, `jsonl_stream_parser.gd`, `cli_diagnosis_banner.gd`, `unsaved_changes_tracker.gd`, `unsaved_changes_dialog.gd`, ADR 0023 | `scripts/test-editor` fake-process & real-CLI streaming, path with spaces/non-ASCII, live Stop & plugin-disable barrier isolation |
| #52 | Compact runner, test tree, failure inspector, prior-result tracking, safe source navigation | `test_result_normalizer.gd`, `test_result_store.gd`, `source_location_resolver.gd`, `source_navigator.gd`, `compact_test_tree.gd`, `failure_inspector_panel.gd`, `run_diagnostics_panel.gd`, ADR 0024 | `scripts/test-editor` deterministic & live Godot 4.7 compact edit–run–fix loop, path-escape rejection, prior-result badges |
| #53 | Expanded Explorer (directory, canonical nested/duplicate suites, tri-state tags, authoritative preview, named profiles) | `explorer_catalog_projector.gd`, `explorer_filter_model.gd`, `explorer_controller.gd`, `explorer_filter_rail.gd`, `explorer_action_bar.gd`, `explorer_case_row_builder.gd`, `explorer_cases_view.gd`, `save_profile_dialog.gd`, ADR 0025 | `scripts/test-editor` exact ID parity vs direct `gdtest list --json`, duplicate suite disambiguation, atomic Save Profile + overwrite guard |
| #54 | Expanded Summary (immutable bounded 25-run history, phase timings, slowest tests, fail-closed historical reruns) | `run_history_store.gd`, `run_history_formatter.gd`, `summary_rerun_controller.gd`, `summary_action_bar.gd`, `summary_recent_runs_rail.gd`, `summary_tables_builder.gd`, `summary_view.gd`, ADR 0026 | `scripts/test-editor` deterministic & live multi-run session history, preflight mismatch refusal, non-blocking error/canceled/empty banners |
| #55 | Expanded Benchmarks (isolated discovery, sample chart, trusted baselines, informational deltas & warnings) | `benchmark_view_model.gd`, `benchmark_controller.gd`, `benchmark_plugin_coordinator.gd`, `benchmark_toolbar.gd`, `benchmark_rail.gd`, `benchmark_sample_chart.gd`, `benchmark_results_table.gd`, `benchmark_save_dialog.gd`, ADR 0027 | `scripts/test-editor` Save Baseline overwrite refusal, comparability warnings, malformed baseline fail-closed error, Stop cancellation, zero `TestResultStore`/`RunHistoryStore` pollution |
| #56 | Expanded Settings (Project/User/Editor ownership tabs, provenance badges, live validation, minimal patching, conflict recovery) | `settings_schema_helper.gd`, `settings_model.gd`, `settings_controller.gd`, `settings_action_bar.gd`, `settings_rail.gd`, `settings_field_builder.gd`, `settings_ownership_panels.gd`, `settings_view.gd`, ADR 0028 | `scripts/test-editor` minimal patch preserving `test_doubles`/`profiles`, `reset` override removal, invalid input blocking, external-edit conflict recovery, symlink refusal |
| #57 | Opt-in Watch modes (`Manual`/`Watch affected`/`Watch all`), configurable shortcuts with conflict detection, under-cursor & FileSystem menus | `watch_state_model.gd`, `watch_controller.gd`, `watch_plugin_coordinator.gd`, `watch_status_bar.gd`, `cursor_target_resolver.gd`, `editor_shortcuts_model.gd`, `shortcuts_dialog.gd`, `case_chooser_dialog.gd`, `filesystem_context_menu.gd`, ADR 0029 | `scripts/test-editor` Manual default, affected narrowing/empty/widening cycles, explicit Stop disowning late events, shortcut conflict detection, FileSystem context menu |
| #58 | Optional `gdtest_editor` companion `gpm` packaging, 3-way version lock, packaged E2E Godot 4.7 proof, guide & screenshots | `packaging/gpm-editor-package.toml`, `scripts/package-addon`, `scripts/test-package-addon`, `addons/gdtest_editor/runtime_probe.gd` (`EDITOR_PRODUCT_VERSION`), `docs/editor-plugin.md`, `docs/assets/editor/*.png`, `spec.md` §10.4 & §27.3, ADR 0030 | `scripts/package-addon 0.0.0`, `scripts/test-package-addon 0.0.0`, `scripts/check`, visual inspection of real packaged Godot 4.7 screenshots at `1.0x` and `2.0x` HiDPI |

### Issue #58 packaging and end-to-end verification evidence

- **Reference environment:** macOS `25.5.0` (`darwin/arm64`), Go `1.26.2`, Godot
  `4.7.2.stable.cafecito.192a74915.ext_31453511c`, `gdkit 0.13.0`, `gpm 0.6.0`.
- **Reproducible release artifact set (`scripts/package-addon 0.0.0 --out <dir>`):**
  - `gpm-index.toml` (`name = "gdtest"`, format 1)
  - `gdtest-0.0.0-core.zip` (pure GDScript runtime + launchers + `bin/.gdignore`; rejects binaries, Go sources, and `gdtest_editor` files)
  - `gdtest-0.0.0-macos.arm64.zip`, `gdtest-0.0.0-macos.x86_64.zip`, `gdtest-0.0.0-linux.arm64.zip`, `gdtest-0.0.0-linux.x86_64.zip`
  - `gdtest_editor-gpm-index.toml` (`name = "gdtest_editor"`, format 1; published beside `gpm-index.toml` without overwriting it)
  - `gdtest_editor-0.0.0-core.zip` (exact committed `addons/gdtest_editor/` tree + `LICENSE` with injected `version="0.0.0"` in `plugin.cfg` and `EDITOR_PRODUCT_VERSION = "0.0.0"` in `runtime_probe.gd`; rejects binaries, Go sources, and `addons/gdtest/` files)
  - Every archive and index packaged twice and verified byte-for-byte identical with `cmp -s`.
- **Packaged consumer & E2E Godot 4.7 verification (`scripts/test-package-addon 0.0.0`):**
  - CLI-only `--host-only`, default `platforms = []`, and `--all-platforms` installs contain exact `gdtest` slice trees and zero `addons/gdtest_editor/` files, with byte-identical `addons.lock`, clean repeat install, passing runtime/benchmark/`doctor` checks, and exit-code-1 failure diagnostics.
  - Companion `gdtest` + `gdtest_editor` installs (both indexed `addons.toml` with `gdtest_editor-gpm-index.toml` and one-command `gpm add --source archive`) verify exact trees for both addons, preserve an unrelated `addons/unrelated_addon/` tree byte-for-byte, match locks across `--host-only` and `--all-platforms`, and stay clean on repeat `gpm install`.
  - Disabling `gdtest_editor` in `project.godot` keeps `./addons/gdtest/gdtest run --no-daemon` working cleanly.
  - Fail-closed version mismatch tests in real Godot 4.7 Editor verify both runtime mismatch (`9.9.9` vs `0.0.0` → `INCOMPATIBLE_RUNTIME` with `SetupGuidancePanel` and `gpm update gdtest` guidance) and CLI mismatch (`9.9.9` vs `0.0.0` → `version_mismatch` with `CliDiagnosisBanner`), disabling execution actions while keeping the editor usable with zero script errors or ObjectDB leaks.
  - Full representative packaged workflow in real Godot 4.7 Editor (`Ember Vale` with nested suites, duplicate `Combat / Edge cases` display names across files, static + dynamic tags, `Expected 10` / `Actual 13` failing diff, parameterized `test_each` and `__cases` rows, named profiles, and `bench/combat.bench.gd`) using auto-discovered packaged `addons/gdtest/bin/<host>/gdtest` (no `GDTEST_EDITOR_BIN`): verified `1.0x`/`1.5x`/`2.0x` layouts, Explorer directory+suite+tag preview & run, source navigation to exact failing line, disk fix + `Rerun failed`, Summary 2-run history, Watch affected save trigger & clean Stop, Benchmark baseline save & compare, Settings edit/Apply/Reset override, and clean idle exit with zero script errors, zero ObjectDB leaks, and zero orphan processes.
- **Visual evidence & documentation:**
  - Committed real packaged Godot 4.7 screenshots in `docs/assets/editor/compact-failure.png` and `docs/assets/editor/expanded-explorer.png` (regular non-LFS PNGs) referenced by `docs/editor-plugin.md`, alongside full `1.0x` and `2.0x` HiDPI captures inspected across Compact, Explorer, Summary, Benchmarks, and Settings.

### Large compact runs (issue #85)

A disposable editor project replayed 3,200 start/finish pairs, one output
record and one failing summary through the dock. The second replay used
997-byte fragments. Both processes reported exit before the first poll.
The harness counts compact binds, tree clears and case item creation in
its disposable copy. It changes selection and switches layouts while
records remain queued.

| Replay | Records observed | Frame callbacks | Full clears during stream | Case rows created |
| --- | ---: | ---: | ---: | ---: |
| Original cold tree, measured prefix | 480 | 0 | 480 | 57,601 |
| Patched cold tree | 6,402 | 67 | 0 | 3,200 |
| Patched populated tree | 6,402 | 67 | 0 | 0 |

All 480 original events were still in the same frame. A separate original
run hit the 120-second watchdog before yielding, so there is no baseline
completion or populated measurement. With the dock disconnected, the
original still had not yielded after 2,016 events in a 15-second sample.
Profiling exposed another full-history copy in watch routing on every
event. Routing now reads the command kind directly.
Both patched runs yielded after at
most 96 lines or 64 KiB per request, with at most one stream bind per frame.
The parser still validates each complete record, including large summaries,
as a unit. The store accepts events in order. The view reconciles selection
at snapshot boundaries and paints at most 192 dirty case IDs per frame.
A separate Stop replay drained 300 finishes and restored prior failure output
for an unfinished target out of 3,200 selected. History checks include evictions.

Native isolation used macOS 26.5.2 arm64, Godot
`4.7.2.stable.cafecito.192a74915.ext_31453511c` (UUID
`AB05EBD3-CF47-3919-9A7B-D33BFE347057`), stock Godot
`4.7.2.stable.official.ed1daf0bf` (arm64 UUID
`5EF81F68-A5CB-3B0C-82FF-E288702E954D`) and the same locally built
`gdtest 0.0.0-dev` (`a3031a4eef7a1a2d00b3ef43`) throughout. Each fresh
project had 32 scripts with 100 distinct passing methods each. The second
project linked 16 scripts through a trusted `shared` root. Each used an
isolated home, default profile, no selectors and the same sequence of
`list --json`, `run --json` and `run --json --no-daemon`. All six commands
exited 0 on each engine. Each run emitted 3,200 case finishes. The JSONL did not expose
a cache-hit count.

| Project | Listed | Daemon passes | Foreground passes | Headless editor Run all, passes / frames | Held case Stop, passes / frames |
| --- | ---: | ---: | ---: | ---: | ---: |
| Custom, local | 3,200 | 3,200 | 3,200 | 3,200 / 813 | 433 / 137 |
| Custom, linked | 3,200 | 3,200 | 3,200 | 3,200 / 808 | 433 / 139 |
| Stock, local | 3,200 | 3,200 | 3,200 | 3,200 / 523 | 435 / 87 |
| Stock, linked | 3,200 | 3,200 | 3,200 | 3,200 / 540 | 433 / 86 |

The editor driver pressed the compact button, logged progress every 20
frames and exited 0 in all eight trials. For Stop it held one existing
method and pressed Stop after its start event. All Stop runs transitioned
through Stopping to Canceled and restored Run all. Counts and frame
numbers are observations only. The custom build logged missing
LightmapGIEditorPlugin and OccluderInstance3DEditorPlugin classes on startup.
The baseline process sample showed varying
instruction pointers and no signal trampoline. The reported native signal
remains unconfirmed, with no first fault to capture under LLDB.

### Compact Run all latency (issue #87)

The #85 harness counted yields but did not measure the time between them.
The compact toolbar, progress bar and automatic selection repeatedly walked
the catalog on the main thread. The store now maintains separate scope and
catalog counts and reuses ordered failure IDs until failures change. Bulk
changes (including retry and cancellation) rebuild those indexes. A bridge
poll admits up to 24 lines or 64 KiB per request. Changing between Run all
and Stop restyles just the button. The disposable editor harness checks
catalog walks, theme applications, per-frame progress, live counts and
restoration of prior evidence without asserting elapsed time.

On macOS arm64 with Godot 4.7.2 Cafecito (192a74915), a disposable headless
editor loaded Uzir desktop's list document before replaying its 7,556 JSONL
records through the CLI pipes with the active request ID. The 0.6.1 CLI
ran against the original project including both linked roots. The driver
scrolled and moved selection every 500 finishes and called the Script and
2D editor screen selectors. Times below are single observations in ms.
Progress samples measure the gap from the preceding frame when the finish
count advanced, excluding the first and terminal frames. P95 uses nearest
rank. Other builds ran concurrently on this machine.

| Populated replay | First frame after launch | Progress median | Progress p95 | Progress max | Terminal frame |
| --- | ---: | ---: | ---: | ---: | ---: |
| de99bc3 | 115 | 36.4 | 60.2 | 136 | 685 |
| Patched | 13 | 13.8 | 19.0 | 121 | 290 |

The first patch processed the complete terminal summary and froze history
synchronously. Headless measurements include editor control callbacks and
exclude display presentation and physical input latency.

With the editor driver forwarding commands to the installed CLI against
Uzir desktop, Run all passed 3,227 cases in 41.4 s. Across all 5,419 frames
with Stop visible, the median gap was 7.2 ms, p95 was 12.3 ms and the maximum
was 61.9 ms. Six scroll and selection callbacks took 2.4–8.7 ms. Including
the screen selector call they took 2.4–8.8 ms. In a separate run Stop was
pressed at 1,001 finishes, displayed Stopping after 2.8 ms, drained two more
finishes and returned to Run all in the canceled state about 0.21 s later.

### Explorer matching and scrolling during Run all (issue #87)

ADR 0031 separates matching, layout and progress updates. The editor harness
exercises a 3,200-case stream, moves the viewport, collapses a suite and checks
that matching remains stable and only a window of controls is mounted.

A disposable graphical Godot 4.7.2 Cafecito editor at 2× scale used the installed
0.6.1 CLI against Uzir desktop. All 3,227 tests passed in 31.9 s. The driver
advanced the scroll offset every five frames. Six suite collapse callbacks took
4.5–5.7 ms and the matching count stayed at 3,227. 11–12 rows were mounted
in the observed viewport. These are callback timings, not input-to-display
latencies. Some graphical frames were around 100 ms. A separate headless run
showed Stopping in 0.3 ms and retained 1,002 completed cases after cancellation.

After further slicing row creation and reusing candidates across local search
changes, headless replays passed all 3,227 recorded cases and all 10,000 synthetic
cases across 500 files. History became available 22 and 30 frames after completion,
respectively. Terminal frame gaps were still 191 and 158 ms in those single runs.
