# gdtest specification

Status: proposed implementation specification  
Primary implementation language: Go 1.26  
Initial execution backend: Godot 4.x headless workers  
Future execution backend: `gdvm`

The authoritative user-facing GDScript contract is
[`api-spec.md`](./api-spec.md). This document defines the architecture that
implements it.

## 1. Purpose

`gdtest` is a fast, worktree-aware GDScript unit-test runner. It is a net-new
project, not a rewrite inside Vest. It should preserve the useful parts of
Vest's public test-writing experience where doing so does not compromise the
new architecture. Migration from Vest should be largely mechanical.

The main product is a Go executable named `gdtest`. It owns discovery,
incremental project analysis, daemon lifecycle, worker scheduling, caching,
reporting, migration, and editor/CLI integration. A deliberately small
GDScript runtime executes tests inside long-lived headless Godot worker
processes.

The architecture must support many Git worktrees and many concurrent clients.
Godot state is isolated by worktree and worker. Content-addressed analysis is
shared across worktrees. A single user-level daemon bounds total resource use.

The design must leave a clean execution boundary so that a future sibling
project, `gdvm`, can execute eligible GDScript tests without launching Godot.
Implementing `gdvm` is not part of this specification.

## 2. Product principles

In priority order:

1. Correct results and strict worktree isolation.
2. A very short save-to-result loop for warm workers.
3. Predictable bounded resource use with many parallel agents.
4. Automatic behavior with useful diagnostics and few required decisions.
5. Mechanical migration for conventional Vest suites.
6. Portable, inspectable protocols and state.
7. An execution model that can later host `gdvm`.

The implementation must not preserve a Vest behavior merely because Vest has
it. Compatibility is valuable at the source API boundary; Vest's internal
architecture is not a constraint.

## 3. Goals

The first production release must:

- Run GDScript test files in headless Godot.
- Amortize Godot startup through persistent workers.
- Support concurrent clients and concurrent Git worktrees safely.
- Enforce a global worker limit rather than creating an unbounded pool per
  worktree.
- Stream case-level results instead of repeatedly serializing a complete
  result tree.
- Discover conventional `test_*` methods and dynamically registered tests.
- Support synchronous and asynchronous tests and hooks.
- Provide a small assertion API familiar to Vest users.
- Be installable as a complete, version-matched addon and host tool with
  `gpm`; this is the primary consumer installation path.
- Provide stable test identifiers and source locations.
- Detect stale workers and stale results after source changes.
- Recover cleanly from worker crashes and abandoned worktrees.
- Provide human-readable terminal output and machine-readable JSON Lines.
- Include a migration command for supported Vest syntax.
- Run correctly from clean CI checkouts and from dirty developer worktrees.
- Keep mutable daemon state outside the repository and worktree.

The architecture must also make these later features possible without
redesigning the public result model:

- Affected-test selection based on the GDScript dependency graph.
- Deterministic result caching.
- Editor integration.
- A `gdvm` execution backend.
- Additional reporters such as JUnit and TAP.

## 4. Non-goals for the first production release

- Reimplementing GDScript outside Godot.
- Full behavioral compatibility with every Vest feature.
- A graphical test-results dock.
- Distributed execution across machines.
- Sandboxing untrusted tests. Tests execute arbitrary project code.
- Perfectly resetting every kind of Godot global state in place.
- Sharing a single Godot process between different worktrees.
- Sharing a writable `.godot` directory between worktrees.
- Runtime source generation for mocks. Test doubles are generated ahead of time
  by `gdtest generate doubles` from `gdtest.json` (section 9); the runtime never
  synthesizes script source.
- Mixing performance measurements into correctness tests or enforcing wall-clock budgets.
  Dedicated informational benchmarks are specified below as a separate concern.

## 5. High-level architecture

```text
CLI, editor, and agent clients
             |
             v
  user-level gdtest daemon (Go)
    - project sessions
    - discovery and dependency indexes
    - bounded fair scheduler
    - worker lifecycle
    - result event routing
    - shared content-addressed caches
       |              |
       v              v
 worktree A       worktree B
 Godot worker     Godot worker
       |
       v
 small GDScript runtime

 Future:
 daemon scheduler --> gdvm executor
```

There are three protocol boundaries:

1. Client to daemon.
2. Daemon to Godot worker.
3. Executor to the backend-neutral test event model.

The protocols must be explicitly versioned.

## 6. Suggested repository layout

The autonomous implementation agent may refine package boundaries, but the
separation of responsibilities must remain recognizable.

```text
gdtest/
  addons/
    gdtest/
      gdtest.gd
      worker.gd
      protocol.gd
      plugin.cfg
      launcher.gd
  cmd/gdtest/
  internal/
    app/
    daemon/
    client/
    config/
    doubles/
    pathglob/
    project/
    discovery/
    dependency/
    scheduler/
    worker/
    protocol/
    results/
    reporter/
    cache/
    migrate/
    testutil/
  packaging/
    gpm-package.toml
  scripts/
    stage-addon-tree
    package-addon
    test-package-addon
  fixtures/
  benchmarks/
  docs/
  go.mod
```

The Go module must declare Go 1.26. The implementation should use the standard
library when it is a good fit, but mature small dependencies are allowed when
they materially improve cross-platform correctness. GDScript parsing and AST
analysis should use the sibling `gdparser` Go module directly rather than
shelling out to another command.

The addon must be developed at `addons/gdtest`, exactly where it will be
installed in a consumer project. Release packaging may stage a copy of this
tree and add cross-compiled host binaries, but source development must not use
a different addon path.

`internal/doubles` is the single owner of ahead-of-time test double generation: it
analyzes project script inheritance and signatures, renders deterministic
GDScript and `.gd.uid` sidecars, decides ownership from the first-line marker,
and plans, checks, and writes outputs transactionally. `internal/pathglob` is the
single glob-matching policy shared by project configuration and discovery.
`internal/app` only maps flags and results to exit codes for these packages.

## 7. Executable and daemon model

One `gdtest` binary provides both client and daemon behavior. The daemon is
started through an internal or documented subcommand of the same executable.

Normal commands connect to a compatible daemon. If none exists, they start
one automatically and wait for it to become ready. Users should not normally
need to manage the daemon.

The daemon is user-scoped, not project-scoped. One compatible daemon may host
sessions for many repositories and worktrees. It applies global scheduling
and memory/worker limits across all of them.

The initial command surface is:

```text
gdtest init
gdtest run [--profile <name>] [--suite <path>]... [--suite-id <id>]... [selectors...]
gdtest list [--json] [--profile <name>] [--suite <path>]... [--suite-id <id>]... [selectors...]
gdtest profiles [--json]
gdtest config show [--json] [--godot <bin>] [--jobs <n>] [--only <mode>] [--partition <mode>]
gdtest config validate [--json] [--stdin | --input <file> | --patch <json> | --patch-file <file>]
gdtest config apply [--json] [--dry-run] (--stdin | --patch <json> | --patch-file <file>)
gdtest watch [--profile <name>] [--suite <path>]... [--suite-id <id>]... [selectors...]
gdtest warm
gdtest doctor
gdtest migrate vest [--check | --write]
gdtest cache path
gdtest cache size
gdtest cache clear [--namespace <id>] [--older-than <duration>]
gdtest cache sweep
gdtest daemon status
gdtest daemon sessions
gdtest daemon stop
gdtest daemon logs
```

Commands may gain flags as needed, but defaults must work without a config
file in a conventional Godot project.

`gdtest run --no-daemon` must be available for hermetic integration tests,
debugging, and constrained CI. It may still launch a Godot worker; it simply
keeps orchestration in the foreground process. Foreground orchestration is
serial rather than concurrent, but it applies the same per-file worker
lifecycle policy as the daemon: a worker retired mid-run is replaced, and the
files still queued behind it execute. A foreground run must never report a
narrower result than a daemon run of the same plan would.

### 7.1 Daemon namespaces

The daemon namespace must include:

- Client/daemon protocol version.
- The gdtest build identity.

Normal installed clients with the same build share one daemon. Different
development builds must not accidentally connect to each other. This is
essential when parallel agents develop gdtest in separate worktrees.

Build identity may be derived from Go build information plus an executable
content hash. It must be stable for the same binary and different for locally
rebuilt incompatible binaries.

Daemon sockets, metadata, logs, and locks live below `os.UserCacheDir()` in a
directory structured approximately as:

```text
<user-cache>/gdtest/daemons/<protocol>/<build-id>/
```

An isolated foreground mode must use a unique namespace and never interfere
with the user's normal daemon.

### 7.2 Client transport

On Unix platforms, prefer a Unix domain socket. On Windows, use an appropriate
local transport; authenticated loopback TCP is acceptable if a named-pipe
dependency is not justified. TCP listeners must bind only to loopback and use
a random authentication token stored in daemon metadata readable only by the
current user.

The client protocol should initially use versioned JSON Lines. Messages must
have bounded size, explicit request IDs, and a top-level message type. Long
running commands stream events followed by exactly one terminal response.

## 8. Project and worktree identity

The daemon hosts one project session per Godot project in a worktree.

When Git is available:

- Repository identity is based on the canonical absolute Git common
  directory, obtained through Git rather than inferred from `.git` layout.
- Worktree identity is based on the canonical absolute worktree root and its
  Git worktree metadata directory.

For a non-Git project, canonical project-root path is the identity.

Branch names and commit IDs must not be used as session identity. Branches can
move, names can collide, and dirty worktrees are expected.

A session key includes at least:

- Repository identity.
- Canonical worktree/project path.
- Godot executable identity.
- Relevant gdtest configuration identity.

Each session has monotonically increasing source generations. A generation
records the content hashes needed to prove which source state a worker loaded.
Workers are leased only for a compatible session and generation.

If a worktree disappears, the daemon cancels its queued work, shuts down or
kills its workers, and removes the session after a short grace period. Idle
sessions and workers are evicted by LRU/TTL policy.

## 9. Configuration

Project configuration is optional and stored as strict JSON in
`gdtest.json` at the project root. Unknown keys are errors rather than silently
ignored. Reasonable defaults must support a conventional project.

The initial schema should cover:

```json
{
  "tests": ["**/*.test.gd"],
  "exclude": [".godot/**"],
  "linked_roots": [],
  "godot": "godot",
  "jobs": 0,
  "warm_workers": 1,
  "worker_idle_timeout": "2m",
  "worker_max_runs": 100,
  "case_timeout": "30s",
  "only_mode": "auto",
  "partition": "file",
  "leak_check": {
    "policy": "fail",
    "ignore": []
  }
}
```

`jobs: 0` means automatic, subject to the daemon's global limit. Project
configuration may request less concurrency but may not bypass the global
limit.

`partition` selects how large test files are scheduled across workers:
`"file"` (default) never splits a file; `"suite"` splits only between cases
that share no nested suite, so nested suite hooks keep their serial semantics;
`"case"` splits anywhere, relaxing nested suite hooks to once per shard
containing that suite's cases. Root-suite hooks follow file scope and run once
per shard in both partitioned modes. Files with at most 16 selected cases are
never split, and `before_all`/`after_all` run once per shard in every
partitioned mode. The
packing target is `ceil(total selected cases / jobs)` across the whole run;
file-level fan-out therefore consumes available lanes before a dominant file
is split. The `--partition` flag overrides the configured value. Section 8.2 of
`api-spec.md` defines the author-facing guarantees; ADR 0011 records the
decision.

`linked_roots` lists the directory symbolic links the project trusts. Godot
resolves `res://` through the operating system, so a linked directory is part of
the project as far as the engine is concerned, but walking one is a decision
about trust: its target may be anywhere on the machine. Each entry is a clean,
forward-slashed, project-relative path without a `..`, `.godot`, or `.git`
segment, must not name the project root, and must not be listed twice or sit
inside another entry.

```json
"linked_roots": ["shared"]
```

A trusted link is walked at the logical position it occupies, so discovery,
selectors, reports, affected-test selection, content identity, and worker
execution all use the project's own paths, such as `shared/linked.test.gd`.
Trust stops at the configured root: a link encountered beneath one is reported,
never followed, which keeps the walk finite and keeps traversal inside the
configured roots. A configured entry that does not resolve to a directory, sits
under a directory that itself leaves the root, or resolves to a directory
containing the project root is a configuration error rather than a silent
omission. A source reached through a trusted link must stay inside that link's
target; every other project source must stay inside the project root. The walk
enforces that before a file is read as well: a symbolic link to a script that
leaves the root authorizing its path is skipped rather than parsed, and
reconciliation still reports it as unauthorized.

Any other symbolic link to a directory is left out of the walk, as before, and
named in a warning so that a passing run cannot quietly omit the suite beneath
it. Excluding the link silences the warning. The warning comes from its own
metadata-only walk on every command, not from the static manifest: adding a link
changes no file content, so a manifest reused on content identity would describe
an earlier run's links.

`test_doubles` lists the generated typed test doubles that `gdtest generate
doubles` owns. It is an array of strict entries:

```json
"test_doubles": [
  { "source": "inventory.gd", "output": "doubles/inventory_double.gd", "class_name": "InventoryDouble" }
]
```

- `source` (required) is the project-relative path of the script to double. It
  must end in `.gd`.
- `output` (required) is the project-relative path of the generated script. It
  must end in `.gd`, must not be under `addons/gdtest/`, and must not equal any
  `source`.
- `class_name` (optional) names the generated class. When present it must be a
  GDScript identifier. Each `class_name` and each `source` and `output` must be
  unique across entries.

Paths must be clean, forward-slashed, project-relative paths without a `..`
segment. Unknown fields are rejected, and every validation error names the entry
index. Section 14.7 of `api-spec.md` defines the generated contract.

`leak_check` configures post-scope `Node` leak detection on workers:

```json
"leak_check": {
  "policy": "fail",
  "ignore": ["res://ui/toast_layer.gd", "Timer"]
}
```

- `policy` (optional; defaults to `"fail"` when omitted) must be `"fail"`,
  `"warn"`, or `"off"`.
- `ignore` (optional) is an array of unique clean `res://...gd` script paths or
  valid GDScript identifiers (`^[A-Za-z_][A-Za-z0-9_]*$`). Absolute paths,
  parent segments, whitespace-padded entries, duplicates, unknown fields, and
  `null` or non-object values are rejected at load time.

The backend-neutral `TestPlan` carries `leak_check` into worker execution and
plan-affecting cache identities. Section 14.10 of `api-spec.md` defines the
runtime semantics.

`profiles` defines optional reusable named test selections shared by `list`,
`run`, `watch`, and editor integrations (section 15.4 and ADR 0018). When
omitted or empty (`{}`), projects behave identically to configurations without
`profiles`, and there is no implicit default profile.

```json
"profiles": {
  "Quick checks": {
    "description": "Fast item smoke checks for pre-commit",
    "selectors": ["tests/items/"],
    "tags": ["smoke"],
    "exclude_tags": ["slow", "flaky"],
    "tag_match": "any"
  },
  "smoke": {
    "description": "Cross-project smoke tests without slow cases",
    "tags": ["smoke"],
    "exclude_tags": ["slow"]
  },
  "combat": {
    "description": "Weapon suites requiring inherited base and combat tags",
    "suites": ["Inventory::Weapons"],
    "tags": ["shared-base", "combat"],
    "exclude_tags": ["slow"],
    "tag_match": "all"
  },
  "Full verification": {
    "description": "All discovered project tests"
  }
}
```

- Profile names are exact, case-sensitive UTF-8 strings up to 128 bytes. Spaces
  inside names (such as `"Quick checks"` and `"Full verification"`) are allowed
  and round-trip verbatim; empty names, leading or trailing whitespace, control
  characters, non-space whitespace (tabs, newlines, non-breaking spaces), and
  more than 256 profiles per project are rejected.
- Each profile is a strict JSON object permitting only selection fields:
  - `description` (optional string, up to 512 bytes, no control characters).
  - `selectors` (optional array of project-relative paths, directories, globs,
    or exact test IDs validated with the exact CLI selector rules; absolute
    paths, `..`, `res:///`, bare `res://`, and empty entries are rejected).
  - `suites` (optional array of `--suite` display paths validated with
    `ParseSuiteDisplayPath`).
  - `suite_ids` (optional array of `--suite-id` machine selectors validated
    with `ParseSuiteID`).
  - `name` (optional substring filter, no control characters).
  - `tags` and `exclude_tags` (optional arrays of unique lowercase ASCII tags
    validated with `ValidateTag`, bounded to 64 tags each).
  - `tag_match` (optional `"any"` or `"all"`, defaulting to `"any"` when
    omitted; explicit empty, uppercase, `null`, or unsupported values fail
    closed).
- Unknown fields (including shell commands, arbitrary CLI argument strings,
  nested profile references, or case-mismatched keys), `null` values, wrong
  types, and duplicate JSON keys anywhere in `gdtest.json` (including duplicate
  profile names or duplicate fields inside a profile) fail closed with the
  offending field name and exit `2`.

User-level configuration may set global maximum workers, memory budget,
logging, and default Godot resolution. Project configuration must not be able
to force an unsafe global resource allocation.

Configuration precedence, highest first:

1. Explicit CLI flags (`--godot`, `--jobs` including explicit `0`, `--only`, and `--partition`).
2. Project `gdtest.json`.
3. User-level configuration (`~/.config/gdtest/config.json`, read-only through `gdtest config`).
4. Built-in defaults.

All top-level and nested keys in `gdtest.json` and `config.json` use exact
case-sensitive matching, reject duplicate JSON keys, reject `null` values and
non-integer numbers for integer fields, enforce a 1 MiB input bound, and refuse
symbolic links or non-regular files via `Lstat`. Section 15.5 and ADR 0019
define the `gdtest config` inspection, validation, and atomic patching contract.

Environment variables should be reserved for operational overrides and CI,
not required for normal use.

## 10. Distribution and installation

`gpm` is the primary consumer installation path. A gdtest release must be a
sliced gpm package that installs both the GDScript addon and the appropriate
host `gdtest` executable. Installing the addon must not require a separate Go,
Homebrew, or system package-manager step.

A normal consumer workflow should be one `gpm add` command:

```text
gpm init                                      # only when the project has no manifest
gpm add --name gdtest --source github-release \
  --repo cafecito-games/gdtest --version <tag> <host-tool-platform-override>
```

gdtest is a host development tool, not an export-platform dependency. Its
`addons.toml` entry must therefore have `platforms = []`, which overrides
rather than inherits `[project].platforms`; gpm still installs the current host
slice implicitly. Without this override, a mobile or web game would ask gdtest
for meaningless iOS, Android, or web executable slices and installation would
fail.

At the time of this specification, `gpm add` may not expose an option that
writes an empty addon-level platform override before it installs. Providing a
small gpm enhancement for an atomic host-tool add is explicitly in scope and
preferred over publishing dummy target slices. The exact flag spelling should
follow gpm conventions. Until that capability is available, the documented
fallback is this manifest entry followed by `gpm install`:

```toml
[addons.gdtest]
source = "github-release"
repo = "cafecito-games/gdtest"
version = "<tag>"
platforms = []
```

The final documented command must resolve a versioned GitHub release carrying
`gpm-index.toml` and all referenced archives while writing the empty platform
override atomically.

Consumers commit `addons.toml` and `addons.lock`; they never commit
`.gpm-state.toml`. CI uses `gpm install`, never `gpm update`. Disposable
worktrees may use `gpm install --host-only` to materialize only the mandatory
core and current host executable without changing the byte-identical lockfile.

### 10.1 Package contents

Every published release contains:

- A mandatory `core` slice with the pure-GDScript runtime, optional lightweight
  editor/bootstrap integration, launcher scripts, license, and version
  metadata.
- One architecture-specific slice for each supported host executable.
- A `gpm-index.toml` beside every archive in the GitHub release.

The initial desired executable slices are:

- `macos.arm64`
- `macos.x86_64`
- `linux.arm64`
- `linux.x86_64`
- `windows.arm64` when supported by the Go toolchain and CI
- `windows.x86_64`

The agent may defer a slice only when the build or test environment cannot
reasonably validate it; the published index and support documentation must
state the actual set exactly. Platform tags must use gpm's canonical lowercase
spelling.

Cross-compiled binaries use unique paths below `addons/gdtest/bin/`, for
example:

```text
addons/gdtest/bin/macos-arm64/gdtest
addons/gdtest/bin/linux-x86_64/gdtest
addons/gdtest/bin/windows-x86_64/gdtest.exe
```

Small POSIX and Windows project-local launchers in `core` locate the installed
host binary and preserve arguments and exit status. Consequently, a user can
run the installed tool without placing it on the global `PATH`, using a stable
documented project-local command. An optional editor bootstrap may locate the
same binary. Homebrew and `go install` distribution may be offered for global
CLI convenience, but they are not prerequisites for a gpm-installed project.

The GDScript runtime and Go executable must carry the same release version and
reject incompatible handshakes. The host slice is installed implicitly by gpm
even when the project's export platforms differ from the development host.

### 10.2 Author packaging layout

The committed authoring manifest lives at `packaging/gpm-package.toml`, not at
the repository root. Packaging must use a staged addon tree:

1. Cross-compile release binaries into a build-output directory.
2. Copy the committed `addons/gdtest` source into a temporary staging tree.
3. Copy only shippable binaries into their platform directories.
4. Copy `gpm-package.toml` beside the staged `addons/` directory.
5. Run `gpm package --dir <staging-tree>`.

This is required because gpm has no producer-side exclusion mechanism: every
unclaimed file below `addon_path` would otherwise enter the mandatory core
slice. Go source, fixtures, build intermediates, and developer tooling must
never be staged into the addon.

The manifest has `addon_path = "addons/gdtest"`. Executables are assigned to
architecture slices with `[package.slices]`; everything else intended for all
hosts belongs to core. Core must contain no compiled executable. Different
slices must not publish the same logical path.

An illustrative manifest is:

```toml
[package]
name = "gdtest"
addon_path = "addons/gdtest"
version = "0.0.0"

[package.slices]
"macos.arm64" = ["bin/macos-arm64/gdtest"]
"macos.x86_64" = ["bin/macos-x86_64/gdtest"]
"linux.arm64" = ["bin/linux-arm64/gdtest"]
"linux.x86_64" = ["bin/linux-x86_64/gdtest"]
"windows.arm64" = ["bin/windows-arm64/gdtest.exe"]
"windows.x86_64" = ["bin/windows-x86_64/gdtest.exe"]
```

The release version is supplied by the packaging script. Unsupported slices
are omitted rather than declared empty.

The release scripts must:

- Require a known minimum gpm version.
- Accept an explicit release version rather than editing the manifest in
  place.
- Package twice and verify byte-identical outputs.
- Verify core has no Go executable or build-time source.
- Verify every promised slice exists and contains exactly its host binary.
- Test a scratch-project install with `--host-only`.
- Test `--all-platforms` and verify the reassembled addon tree.
- Verify a repeated `gpm install` is idempotent and does not dirty the scratch
  project.
- Publish the index and every referenced archive together.

### 10.3 Runtime ownership and `gdtest init`

The installed runtime lives at:

```text
res://addons/gdtest/
```

When the addon is managed by gpm, gdtest must never self-update or overwrite
its files. Version movement is performed with `gpm update gdtest` and reviewed
through `addons.toml`/`addons.lock`. gdtest must not edit `addons.lock` or
`.gpm-state.toml`.

`gdtest init` remains available for repository development and users who
installed a standalone global binary. It may install an embedded runtime only
when gdtest can establish that the target is not gpm-owned. On an existing or
apparently gpm-managed addon it reports the correct gpm command instead of
overwriting files. Initialization is idempotent and never overwrites local
modifications without an explicit, safe action.

The runtime must not load icons, scenes, docks, or unrelated editor-only code
in a headless worker. The optional Godot 4.7 editor workspace plugin lives in its
own separate addon tree at `res://addons/gdtest_editor/` rather than inside
`res://addons/gdtest/`. `.gdkit/architecture.json` enforces a strict feature
boundary between `runtime` (`addons/gdtest/**`) and `editor`
(`addons/gdtest_editor/**`) so headless runtime scripts can never import editor
plugin code, and editor UI scripts never register global `class_name` entries or
run tests inside the editor process.

When enabled in Godot 4.7, `addons/gdtest_editor/plugin.gd` registers a single
project-scoped `EditorDock` (`title = "Tests"`, `default_slot = DOCK_SLOT_BOTTOM`)
beside `Output`, inspects `res://addons/gdtest/version.gd` as plain text without
modifying files or running tests on activation, fails closed with actionable
setup guidance when the runtime is absent or protocol-incompatible, and restores
the editor to its previous state on disable.

Asynchronous CLI execution flows through `addons/gdtest_editor/cli_bridge.gd`
and `cli_locator.gd` (`feature: "editor", layer: "bridge"`): the bridge resolves
the `gdtest` executable (`GDTEST_EDITOR_BIN` / `GDTEST_BIN`, packaged
`addons/gdtest/bin/<host>/gdtest`, or `PATH` without shell invocation), passes
`--project`, `--godot` (`OS.get_executable_path()`), `--request-id`, and
`--control-stdin` via explicit `PackedStringArray` arguments, drains `stdout`
and `stderr` on separate background threads into bounded main-thread queues,
parses incremental UTF-8 JSONL streams fail-closed (`16 MiB` record cap, `64 KiB`
stderr tail, `64`-level JSON nesting, `256` retained diagnostics), cancels only
its own request via `{"type":"cancel","request_id":"<id>"}\n` with a bounded
`OS.kill` fallback, invalidates late callbacks via monotonic session tokens on
plugin disable or project switch, and prompts explicitly (**Save and run**,
**Run saved version**, or **Cancel**) whenever open editor scripts or scenes
have unsaved changes (see ADR 0023). `scripts/test-editor` verifies the plugin
lifecycle, fail-closed runtime and CLI diagnosis/retry states, responsive
dark/light/scaled layouts, headless runtime independence, deterministic
fake-process edge cases, and real `gdtest` + Godot 4.7 asynchronous streaming
and concurrent daemon isolation in disposable scratch projects.

Test scripts conventionally begin with:

```gdscript
extends GDTest
```

The runtime may use `class_name GDTest` for ergonomics. The tool must handle a
fresh checkout whose Godot global-class/import cache has not yet been built.
`warm`, `doctor`, or worker startup should perform a headless import/bootstrap
when required and retry once. This work is session setup, not repeated per
test run.

### 10.4 Optional editor companion package (`gdtest_editor`)

The optional Godot 4.7 editor workspace (`addons/gdtest_editor/`) is packaged
and distributed as a separate pure-GDScript `gpm` companion package defined by
`packaging/gpm-editor-package.toml` (`name = "gdtest_editor"`,
`addon_path = "addons/gdtest_editor"`), keeping CLI-only `addons/gdtest/`
installs completely free of editor UI assets and code (see ADR 0030).

- `scripts/package-addon <version> [--out DIR]` stages `addons/gdtest` and
  `addons/gdtest_editor` into separate temporary trees, injects `<version>` into
  the Go binaries, `addons/gdtest/version.gd`, `addons/gdtest_editor/plugin.cfg`,
  and `addons/gdtest_editor/runtime_probe.gd` (`EDITOR_PRODUCT_VERSION`),
  packages both twice with `gpm package`, and verifies byte-for-byte
  reproducibility on every archive and index.
- The published release asset set carries `gdtest_editor-<version>-core.zip`
  and `gdtest_editor-gpm-index.toml` beside `gdtest`'s `gpm-index.toml` and
  architecture slices without overwriting `gpm-index.toml`.
- Fail-closed archive checks reject host binaries, Go/build sources, or
  `gdtest_editor` files inside `gdtest-<version>-core.zip`, and reject host
  binaries, Go/build sources, or `addons/gdtest/` runtime files inside
  `gdtest_editor-<version>-core.zip`.
- `RuntimeProbe` and `CliLocator` enforce exact 3-way release version parity
  across `gdtest_editor`, `addons/gdtest/version.gd`, and the resolved `gdtest`
  CLI executable, failing closed with actionable `gpm` / `gdtest init` repair
  instructions while leaving the Godot editor usable.
- Consumers install `gdtest_editor` optionally via `gpm add --name gdtest_editor
  --source archive --url <release-url>/gdtest_editor-<version>-core.zip
  --version v<version>` or an explicit indexed `addons.toml` entry referencing
  `gdtest_editor-gpm-index.toml` with `platforms = []`. Disabling or removing
  `gdtest_editor` never disrupts headless CLI runs.

## 11. Godot worker model

A Godot worker belongs to exactly one project session and one loaded source
generation. It never serves another worktree.

The daemon launches it approximately as:

```text
godot --headless --path <project> --script res://addons/gdtest/worker.gd \
  --gdtest-worker-port <port> --gdtest-worker-token <token>
```

Exact flags may vary by supported Godot version. The daemon must capture
stdout and stderr without allowing a worker to block on full pipes. Output is
associated with the worker and active run.

The daemon opens a loopback listener on an ephemeral port. Each worker gets a
cryptographically random one-time authentication token. The first worker
message must authenticate and complete a versioned handshake containing:

- Worker protocol version (version 6, synchronized across `model.ProtocolVersion`,
  `protocol.Version`, `daemon.ProtocolVersion`, and `addons/gdtest/version.gd`).
- gdtest runtime version.
- Godot version and build information.
- Canonical project path.
- Session and generation identifiers.
- Worker capabilities.

Mismatches fail clearly; they must never silently run tests with the wrong
runtime or source generation.

### 11.1 Worker commands

The initial worker protocol supports:

- `ping`
- `run`
- `cancel`
- `reload`
- `reset`
- `shutdown`

Each `run` contains a unique run ID and a test plan containing files and
optional case selectors. A worker executes at most one run at a time.

### 11.2 Worker events

Workers stream immutable events:

- `worker_ready`
- `run_started`
- `suite_started`
- `case_started`
- `assertion_failed`
- `case_warning`
- `output`
- `case_finished`
- `suite_finished`
- `run_finished`
- `worker_tainted`
- `worker_error`

The worker must never send the complete accumulated result tree after every
case. The Go side folds events into reports once.

At the end of every case, suite, and file scope that completes without timeout
or cancellation, the worker runs the closing hook, frees `autofree`
registrations in reverse order, awaits one `SceneTree.process_frame` so pending
`queue_free()` deletions drain, and compares `Node.get_orphan_node_ids()` plus a
full `SceneTree.root` walk against the scope's opening baseline. Under
`policy: "fail"`, un-ignored leaks emit `assertion_failed` (`assertion: "leak"`,
omitting `test_id` for suite and file scopes) and fail the case or file; under
`policy: "warn"`, they emit `case_warning` without changing pass/fail status.
Timed-out and canceled scopes skip `autofree` release, the frame drain, and the
leak check before tainting and retiring the worker.

### 11.3 Wire values

JSON cannot represent every Godot Variant. Failure data therefore uses an
explicit tagged wire value. It must preserve normal scalar and collection
values recursively and provide stable type/display information for engine and
user objects. Initial support must include:

- null
- bool
- signed integer
- float, including non-finite values through explicit tags
- String and StringName
- Array and Dictionary
- common value types when straightforward
- fallback object `{type, display}` information

Only failures and explicit diagnostic output need rich value serialization.
Passing assertions must not serialize their operands.

## 12. Worker lifecycle and isolation

Persistent workers provide speed but may retain static variables, autoload
state, resources, ProjectSettings changes, signal connections, and other
global state.

The scheduler supports four policies:

- `reuse`: reset and reuse the worker when safe.
- `recycle`: finish the run, then replace the worker asynchronously.
- `fresh`: start a dedicated worker before the run.
- `exclusive`: do not colocate other work with the worker/session during the
  run.

The default is bounded reuse with periodic recycling. A worker is recycled
when any of these occur:

- It reports itself tainted.
- Reload or reset fails.
- A structural source change invalidates it.
- It reaches `worker_max_runs`.
- It exceeds a configurable age or memory threshold.
- It produces a protocol error.

The daemon should maintain a warm replacement when allowed by the global
budget. Replacement startup happens off the requesting client's critical path
whenever possible.

Successful multi-file and sharded runs retain their auxiliary lanes for the
same project session and generation. The global worker budget remains the hard
bound, and LRU session eviction, age, memory, taint, reset failure, generation,
isolation, and `worker_max_runs` policies retire pooled lanes exactly as they
retire the primary. See ADR 0012.

An auxiliary lane is an optimization, never a requirement, so a run must never
wait for one. Only the primary worker may wait for a global slot: a run cannot
proceed without it, and that wait is bounded because every other session
becomes evictable when its own run ends. A lane beyond the primary takes a slot
only if one is free or reclaimable at that moment, and otherwise leaves
circulation, so the run proceeds with fewer lanes. Waiting for an auxiliary
slot deadlocks the run that waits: eviction cannot reclaim from a session that
is itself mid-run, and the waiting lane is holding a file that will therefore
never execute.

Do not claim perfect in-process isolation. Tests needing guaranteed clean
process state must be schedulable with `fresh` or `exclusive` policy.

## 13. Global scheduling

The daemon enforces one global worker budget across all sessions. The built-in
default should be conservative, such as four workers, and configurable by the
user. Automatic project concurrency is bounded by this global budget.

Scheduling requirements:

- Never run two requests concurrently in one worker.
- Never use a worker for another worktree.
- Fairly serve independent sessions so one agent cannot starve others.
- Prefer interactive `run` requests over background warming and watching.
- Cap background warmups.
- Cancel queued warmups when their generation becomes obsolete.
- Use file-level work units by default; a project may enable intra-file
  partitioning (`partition: "suite"` or `"case"`), which splits one file's
  selected cases into same-path units proven safe by the completed discovery
  manifest's stable IDs and suite chains. See ADR 0011.
- Preserve deterministic report ordering independently of execution order.

A weighted fair queue or similarly simple policy is sufficient. The behavior
must be covered by deterministic scheduler tests.

## 14. Source generations, watching, and reload

The daemon watches relevant files and maintains an incremental project index.
Filesystem notifications may be coalesced or lost, so the implementation must
support reconciliation scans. Watcher overflow triggers a rescan, not silent
staleness.

Every run records the requested generation. Relevant file changes during a
run mark its result stale. A stale result remains visible but must be labeled
and must not be reported as authoritative for the new generation. `watch`
mode automatically schedules a replacement run.

There are two update paths:

1. In-place reload for changes proven safe to reload.
2. New worker generation for structural or uncertain changes.

At minimum, these changes are structural and require replacement unless
experiments prove a reliable reload path:

- `class_name` changes.
- Base-class changes.
- Signal declaration changes.
- Autoload or `project.godot` changes.
- GDExtension configuration changes.
- Runtime addon changes.
- Parse failures during reload.

Function-body-only changes may use Godot script reload APIs. If reload cannot
be proven correct, replacement is the required fallback. Correctness is more
important than avoiding a background startup.

`gdtest warm` creates or updates the current session and prepares at least one
worker for the latest generation. Worktree creation tools and autonomous
agents should be able to call it asynchronously.

### 14.1 Explicit watch modes and reconciled affected cycles (`--watch-mode`)

`gdtest watch` supports an explicit `--watch-mode <full|affected>` flag
(default `full`). See ADR 0021.

- **Mode validation**: unknown `--watch-mode` values and combining
  `--watch-mode affected` with a static `--affected` argument fail closed with
  exit `2` (emitting an authoritative `watch_finished` error record under
  `--json`) before starting watch.
- **Full watch (`--watch-mode full`, default)**: runs the user's explicit scope
  on every reconciled source generation with zero breaking changes to existing
  `gdtest watch` invocations.
- **Affected watch (`--watch-mode affected`)**:
  - **Cycle 1 (`scope: "initial"`)**: reconciles the initial content-proven
    snapshot `S_1`, runs the full explicit scope (`selectors`, `--suite`,
    `--suite-id`, `--name`, `--tag`, `--exclude-tag`, `--tag-match`,
    `--profile`, `--only`), and records `S_1` as the accounted baseline once
    Cycle 1 completes without configuration, discovery, or infrastructure
    errors.
  - **Subsequent cycles (`Cycle 2+`)**:
    - Reconciles authoritatively against the filesystem (never trusting lossy
      OS notification queues alone), coalesces rapid save bursts within a
      bounded settle window, and computes the exact sorted content-proven
      changed/added/deleted/renamed paths from the last **accounted snapshot**
      to the newest reconciled snapshot (`generation.ChangedPaths`).
    - Immediately re-reconciles after each cycle finishes (and refreshes
      changed paths on stale-generation retries) so edits written while a cycle
      is executing converge immediately to the newest state without losing
      changes.
    - Narrows leaf edits to direct and transitive dependents (`scope:
      "affected"`), widens conservatively on global inputs (`gdtest.json`,
      `project.godot`, `addons/gdtest/`, `class_name` scripts, autoloads,
      deleted unknown runtime inputs), unresolved dynamic loads, or unproven
      changed sets (`scope: "widened"`, `widened: true`, `widening_reason`),
      and **never** widens outside the user's explicit selectors, suites, tags,
      or profile.
    - Proven empty affected selections succeed cleanly (`scope: "empty"`,
      `status: "empty"`, `exit_code: 0`) and keep watch live.
    - Temporary invalid `gdtest.json`, discovery failures, or selection errors
      after startup emit explicit error cycles (`status: "error"`,
      `exit_code: 2`), never emit a false green cycle, preserve the last valid
      accounted snapshot so edits made while broken are never skipped,
      deduplicate repeated identical config failures across idle polls, and
      recover cleanly on the next valid edit.
    - A disappeared project root (`watch.ErrProjectMissing`) emits an explicit
      error cycle (`code: "watch.project_missing"`, `status: "error"`,
      `exit_code: 2`) followed by `watch_finished` (`status: "error"`,
      `exit_code: 2`) and never emits a false green cycle.
    - Stopping via `SIGINT`, `SIGTERM`, or `--control-stdin` exits cleanly with
      `130` and emits `watch_finished` (`status: "canceled"`, `exit_code: 130`).

Examples:

```sh
# Default full watch (unchanged behavior)
gdtest watch tests/items/

# Reconciled affected watch scoped to a profile with machine JSONL and stdin cancellation
gdtest watch --watch-mode affected --json --control-stdin --request-id editor-watch-1 --profile "Quick checks"

# Reconciled affected watch scoped to a suite or tag filter
gdtest watch --watch-mode affected --suite "Inventory::Weapons" --tag smoke --exclude-tag slow
```

## 15. Discovery and test manifest

Discovery has static and dynamic components.

Static discovery is performed in Go with `gdparser`. It identifies:

- Test files matching configured patterns.
- Classes extending `GDTest` directly or transitively when resolvable.
- Conventional `test_*` methods.
- Hook methods.
- Static source locations.
- Static `__only` markers.
- Script and resource dependencies that can be resolved conservatively.

Dynamic registration through `suite()`, `define()`, and `test()` is completed
inside a Godot worker because arbitrary GDScript may generate cases. Dynamic
discovery results are cached by the relevant content fingerprint.

The test manifest assigns stable identifiers:

- Method test: normalized relative file path plus method name.
- Dynamic test: normalized relative file path, definition location,
  description, and a deterministic ordinal for collisions.

Paths use forward slashes and are relative to the project root in user-visible
IDs. Absolute worktree paths must not make IDs differ across worktrees.

Test selection accepts:

- No selector: all configured tests.
- File or directory paths (strict directory boundaries: `tests/items/` excludes
  `tests/items_old/`, and a trailing `/` requires a directory prefix).
- Glob patterns.
- Exact stable test IDs.
- Repeatable `--suite <display-path>` and `--suite-id <machine-id>` suite
  scopes.
- Repeatable `--tag <tag>` and `--exclude-tag <tag>` tag filters with
  `--tag-match <any|all>` (default `any`).
- Substring/name filters through `--name`.
- Saved named profiles from `gdtest.json` through `--profile <name>`.
- Conservative changed-path dependency selection through `--affected`.

Unknown selectors are usage errors rather than silently empty successful runs,
unless an explicit `--allow-empty` flag is supplied.

### 15.1 Machine-readable discovery (`gdtest list --json`)

Plain `gdtest list` prints one stable case ID per line in manifest order.
Passing `--json` projects the exact same selected, engine-completed manifest
into one bounded, versioned JSON document (`schema_version: 1`) on `stdout`
without executing test bodies or lifecycle hooks. See ADR 0015.

Top-level fields:

- `schema_version` (`1`): strictly validated; unsupported versions are rejected.
- `status`: `"ok"` for a valid executable discovery result (including allowed
  empty results) or `"error"` when discovery, selection, configuration, or
  worker execution fails.
- `generation`: 1-based session source generation when known.
- `content_fingerprint`: SHA-256 hex content fingerprint of static discovery
  inputs when known.
- `files`: ordered array of discovered test files (`[]` when empty or on error;
  never `null`, and never a partial executable tree on error). Each entry has:
  - `path`: clean, forward-slashed, project-relative file path.
  - `suite`: implicit root suite `{name, location?, tags?, metadata?}`.
  - `cases`: ordered array of selectable cases, each with `id`, `name`, optional
    `method_name`, optional `parameter_name`, optional `is_only`, available
    `location`, optional effective `tags`, ordered enclosing nested `suites`
    (outermost to innermost, each with `id`, `name`, optional `is_only`,
    available `location`, optional effective `tags`, optional `metadata`), and
    optional `metadata`.
- `diagnostics`: non-empty array of `{code, message, location?}` present only
  when `status` is `"error"`.
- `metadata`: optional forward-compatible JSON object on document, file, root
  suite, nested suite, and case nodes for future optional attributes. For static
  test methods, `cases[].metadata.declaration_span` carries the validated
  1-based `[start, end)` `ListLocation` spanning the method declaration through
  its final body statement so editor cursor resolution can match inner method
  lines without heuristics or bleeding into trailing blank lines.

Effective tags on `suite.tags`, `cases[].suites[].tags`, and `cases[].tags`
follow the lowercase ASCII grammar and inheritance order specified in ADR 0017
and `api-spec.md` section 7.5. Untagged scopes omit `tags`. Static (`static-manifest-v2`)
and dynamic (`dynamic-manifest-v2`) manifest caches version their envelopes and
validate every cached tag fail-closed, rejecting and rediscovering incompatible
or corrupted entries rather than serving stale or malformed metadata.

Location units and unavailable coordinates:

- Every `location` carries a clean project-relative `file` (which may differ
  from the owning test file when an inherited base script registers a dynamic
  case or suite).
- `line` and `column` are 1-based. When static analysis or parser tokens supply
  an end position, `end_line` and `end_column` are 1-based half-open `[start,
  end)` coordinates.
- Unavailable coordinates are omitted rather than invented: unknown lines
  (such as Godot `-1`) omit `line` and all finer coordinates; unknown files omit
  `location`. Zero or negative coordinates are rejected by the decoder.

Bounds, stream separation, and path neutrality:

- Output is bounded to 16 MiB, JSON nesting depth 64, 1,024 diagnostics, 8 KiB
  per diagnostic message, and 64 nested suites per case.
- Operational warnings (such as unfollowed directory links) go to `stderr` so
  `stdout` always contains only the single JSON document.
- On failure under `--json`, `gdtest list --json` emits the `"status": "error"`
  document with `"files": []` and structured `diagnostics` on `stdout` and exits
  `2`. Absolute worktree paths never appear in paths, locations, or diagnostic
  messages.
- Golden fixtures for `success`, `empty`, and `error` live in `fixtures/list/`.

### 15.2 Suite selection and disambiguation (`--suite`, `--suite-id`)

`gdtest list`, `gdtest run`, and `gdtest watch` share one completed-manifest
selection pipeline (`internal/selection.SelectCompleted`) for selecting root
and nested suites. See ADR 0016.

- **`--suite <display-path>` (repeatable)**: selects one root or nested suite
  by exact display path from the implicit root suite (`get_suite_name()`, then
  `class_name`, then project-relative file path) through enclosing `define`
  suite names, outermost to innermost, separated by `::`. Inside a segment,
  `\\` escapes a literal backslash and `\:` escapes a literal colon; any other
  escape sequence, trailing backslash, or empty segment fails closed with exit
  `2`. Commas and whitespace inside suite names are preserved verbatim.
- **`--suite-id <machine-id>` (repeatable)**: selects one root or nested suite
  unambiguously using identities from `gdtest list --json`:
  - Root suite: `<file.path>` (for example, `tests/items/inventory.test.gd`).
  - Nested suite: `<file.path>::<suite.id>` (for example,
    `tests/items/inventory.test.gd::Weapons@0/Melee@0`).
- **Hierarchy and set semantics**:
  - Selecting a root suite includes direct root-level cases and all nested
    descendants. Selecting a nested suite includes its cases and descendants
    while excluding siblings and direct enclosing parent cases.
  - Repeated `--suite` and `--suite-id` values union together. Positional
    selectors union together. Positional selectors, suite scope, `--name`, and
    `--affected` intersect.
  - Manifest source order is preserved and each case ID is emitted at most once
    even when selectors overlap.
- **Fail-closed disambiguation and empty sets**:
  - If a `--suite` display path matches more than one distinct suite identity
    within the positional file scope (for example, duplicate root names across
    two files or duplicate sibling `define` names in one file), the command
    always fails closed with exit `2` (even with `--allow-empty`) and lists
    every matching candidate `--suite-id` in manifest order.
  - Unknown `--suite` or `--suite-id` selectors fail closed with exit `2`
    unless `--allow-empty` is supplied, and never widen to all tests.
  - An empty `--affected` set succeeds across `list`, `run`, and `watch`.
- **Focus (`--only`) consistency**:
  - Focus is evaluated over the already-selected manifest so focused cases in
    excluded suites never affect the selected scope.
  - `run` and `watch` apply the effective `only_mode` (`--only` or
    `gdtest.json`, defaulting to `auto`). `list` without `--only` reports all
    discovered tests matching the selectors; passing an explicit `--only
    <auto|ignore|require|forbid>` flag to `list` applies the exact same focus
    filtering and `require`/`forbid` policy checks as `run` and `watch`.

Examples:

```sh
# List a nested suite and its descendants, or emit JSON to inspect suite IDs
gdtest list --suite "Inventory::Weapons"
gdtest list --json tests/items/ --suite "Inventory"

# Run a directory intersected with a suite, or disambiguate duplicate sibling suites
gdtest run tests/items/ --suite "Shared"
gdtest run --suite-id "tests/items/shared.test.gd::Edge@1"

# Union multiple suites, escape literal :: or \, and combine with --only or --affected
gdtest run --suite "Inventory::Weapons" --suite "Inventory::Armor" --only ignore
gdtest list --only auto --suite 'Items, A\:\:B\\C::edge:case'
gdtest run --suite "Inventory::Weapons" --affected src/weapons.gd

# Watch one nested suite or machine suite identity across edits
gdtest watch --suite "Inventory::Weapons::Melee"
gdtest watch --suite-id "tests/items/inventory.test.gd::Weapons@0" --partition suite
```

### 15.3 Tag filtering (`--tag`, `--exclude-tag`, `--tag-match`)

`gdtest list`, `gdtest run`, and `gdtest watch` share one validated tag filter
predicate (`internal/selection.ParseTagFilter` inside
`internal/selection.SelectCompleted`) evaluated against each case's effective
tags (including tags inherited from ancestor base files, concrete files, and
enclosing `define(...)` suites per ADR 0017).

- **`--tag <tag>` (repeatable)**: includes cases carrying the specified
  effective tag. Bound without comma splitting (`StringArrayVar`); repeated
  identical tokens are deduplicated deterministically in first-seen order.
- **`--exclude-tag <tag>` (repeatable)**: excludes cases carrying any specified
  effective tag. Bound without comma splitting (`StringArrayVar`); repeated
  identical tokens are deduplicated deterministically in first-seen order.
- **`--tag-match <any|all>` (default `any`)**: controls how multiple `--tag`
  inclusion terms combine. Values are matched strictly lowercase (`any` or
  `all`).
- **Validation and fail-closed contract**:
  - Every `--tag` and `--exclude-tag` token is validated with the exact same
    lowercase ASCII grammar and 64-byte bound (`model.ValidateTag`) used for
    source declarations. Comma-separated strings (such as `--tag smoke,unit`),
    uppercase letters, empty values, whitespace, control characters, and
    unsupported `--tag-match` values fail closed with exit `2` before executing
    or booting Godot — including when `--affected` resolves to an empty set or
    the project has zero test files. Under `gdtest list --json`, failures emit
    a `"status": "error"` document with `"files": []` and
    `code: "selection.invalid"`.
  - Valid tag filters that match zero cases (including unknown tags or
    contradictory `--tag X --exclude-tag X` queries) follow the standard empty
    selection policy: fail closed with exit `2` unless `--allow-empty` is
    supplied, and never widen to run all tests.
  - When a dynamic `define(...)` suite or file retains zero matching cases
    after tag filtering, non-matching cases and empty files are dropped cleanly
    while preserving exact IDs, suite metadata, and source order.
- **Composition and precedence**:
  - Flags may appear before or after positional selectors.
  - Positional selectors, `--suite`/`--suite-id`, `--name`, tag filtering, and
    `--affected` intersect.
  - Global focus policy (`--only`) is evaluated over the already-selected set,
    so a focused case excluded by `--tag` or `--exclude-tag` does not interfere
    with the selected scope.
  - A valid tag filter combined with an empty `--affected` set (or matching
    only unaffected files) succeeds cleanly with exit `0` across `list`, `run`,
    and `watch`.

#### Tag selection truth table

Let `E(case)` be a case's effective tag set, `I` be the deduplicated set of
`--tag` values, and `X` be the deduplicated set of `--exclude-tag` values.
Exclusion always wins over inclusion: a case matches if and only if
`(E(case) ∩ X = ∅)` and the inclusion rule holds.

| `--tag` (`I`) | `--exclude-tag` (`X`) | `--tag-match` | Untagged case (`E = ∅`) | Case with `E` | Notes |
| --- | --- | --- | --- | --- | --- |
| empty | empty | `any` or `all` | Included | Included | No tag filter active; vacuously true. |
| non-empty | empty | `any` | Excluded | Included iff `E ∩ I ≠ ∅` | Matches at least one included effective tag. |
| non-empty | empty | `all` | Excluded | Included iff `I ⊆ E` | Must carry every included effective tag (including inherited). |
| empty | non-empty | `any` or `all` | Included | Included iff `E ∩ X = ∅` | Exclusion-only keeps untagged cases and non-excluded tagged cases. |
| non-empty | non-empty | `any` | Excluded | Included iff `(E ∩ X = ∅) ∧ (E ∩ I ≠ ∅)` | Exclusion wins over any matching include tag. |
| non-empty | non-empty | `all` | Excluded | Included iff `(E ∩ X = ∅) ∧ (I ⊆ E)` | Exclusion wins even when all include tags are present. |
| `{a}` | `{a}` | `any` or `all` | Excluded | Excluded | Contradictory query matches zero cases (exit `2` unless `--allow-empty`). |
| `{a, b}` | `{a}` | `any` | Excluded | Included iff `a ∉ E ∧ b ∈ E` | Partial contradiction still keeps cases carrying `b` without `a`. |
| `{a, b}` | `{a}` | `all` | Excluded | Excluded | Every case carrying `{a, b}` carries excluded `a` (exit `2` unless `--allow-empty`). |

The canonical machine-readable fixture for this truth table lives in
`fixtures/selection/tag-filter-truth-table.json` so Go tests and future editor
consumers verify against the same cases.

Examples:

```sh
# Smoke subset excluding slow or flaky tests
gdtest list --tag smoke --exclude-tag slow --exclude-tag flaky
gdtest run --tag smoke --exclude-tag slow

# Require all tags across inherited file/suite/case scopes inside a directory and suite
gdtest run tests/items/ --suite "Inventory::Weapons" --tag smoke --tag combat --tag-match all

# Exclusion-only keeps untagged cases; flags work before or after positional selectors
gdtest list --exclude-tag slow tests/
gdtest watch tests/items/ --tag smoke --exclude-tag slow --tag-match any
```

### 15.4 Named profiles (`--profile`, `gdtest profiles --json`)

`gdtest list`, `gdtest run`, and `gdtest watch` accept `--profile <name>` to
apply one named selection profile from `gdtest.json` through the same
completed-manifest selection pipeline (`internal/selection.SelectCompleted`)
used for direct CLI invocations. See ADR 0018.

- **Two-layer union and intersection semantics**:
  - Within a single layer (the profile or the CLI invocation), multiple
    `selectors` union together and multiple `suites`/`suite_ids` union together.
  - Across the profile and the CLI invocation, every filter (`selectors`,
    `--suite`, `--suite-id`, `--name`, `--tag`, `--exclude-tag`,
    `--tag-match`, `--affected`, and `--only`) **intersects**. Adding a
    directory, file, suite, or tag on the CLI can only narrow the profile and
    can never broaden it.
  - Exclusions from both the profile's `exclude_tags` and CLI `--exclude-tag`
    always win over inclusions from either layer.
  - Focus (`--only`) is evaluated over the final intersected selection.
  - An empty profile (such as `"Full verification"`) selects all discovered
    tests before any CLI narrowing flags are applied.
- **Fail-closed contract**:
  - Unknown `--profile <name>` or explicit empty `--profile ""` always fails
    closed with exit `2` (even when `--allow-empty` or `--affected` is passed),
    naming the unknown profile and listing available profile names when
    configured. Under `gdtest list --json`, failures emit a `"status": "error"`
    document with `"files": []`, scrubbed paths, and `code: "selection.invalid"`.
  - Invalid `gdtest.json` fields, wrong types, or duplicate JSON keys fail
    closed with exit `2` and name the offending field (`code: "config.invalid"`
    under `--json`).
  - A profile referencing a deleted suite, deleted file, or disjoint CLI
    intersection never drops the profile silently or broadens to all tests; it
    fails closed with exit `2` unless `--allow-empty` is supplied.
- **Machine-readable enumeration (`gdtest profiles [--json]`)**:
  - Plain `gdtest profiles` prints exact configured profile names (preserving
    spaces) one per line in deterministic sorted order.
  - `gdtest profiles --json` emits one bounded, versioned JSON document
    (`schema_version: 1`, bounded to 4 MiB and JSON nesting depth 32) on
    `stdout` with:
    - `status`: `"ok"` or `"error"`.
    - `config_fingerprint`: path-neutral SHA-256 hex digest of the canonical
      project configuration (present when `status` is `"ok"`).
    - `profiles`: deterministic sorted array (`[]` when empty or on error) of
      `{name, description?, selection}` where `selection` carries normalized
      `selectors`, `suites`, `suite_ids`, `name`, `tags`, `exclude_tags`, and
      explicit `tag_match` (`"any"` or `"all"`).
    - `diagnostics`: structured diagnostics present only when `status` is
      `"error"`, with absolute worktree paths scrubbed.
- **Preview invalidation and compatibility**:
  - Projects without `profiles` and runs without `--profile` remain unchanged,
    preserving existing session keys and `list --json` `content_fingerprint`.
  - Editing `gdtest.json` changes `gdtest profiles --json`'s
    `config_fingerprint`, changes `gdtest list --json --profile <name>`'s
    `content_fingerprint` in both foreground and daemon modes whenever the
    selected profile changes, advances the daemon session `generation` without
    creating orphaned sessions, and automatically triggers a fresh run under
    `gdtest watch --profile <name>`.

Examples:

```sh
# Enumerate profiles for the editor or CI scripts
gdtest profiles
gdtest profiles --json

# Run or preview the four documented profiles (quoting names with spaces)
gdtest list --profile "Quick checks"
gdtest run --profile smoke
gdtest run --profile combat --only forbid
gdtest watch --profile "Full verification" --only ignore

# Narrow a profile without broadening it (disjoint directories fail closed)
gdtest list --profile "Quick checks" tests/items/inventory.test.gd
gdtest run --profile combat --suite "Inventory::Weapons::Melee"
gdtest list --json --profile "Quick checks" tests/items_old/   # exit 2 (empty intersection)
```

### 15.5 Effective configuration, validation, and atomic patching (`gdtest config`)

`gdtest config` provides bounded, versioned (`schema_version: 1`, 4 MiB / depth
32 output limit, 1 MiB input limit), path-neutral machine commands so editors,
CI scripts, and developers can inspect effective values and provenance,
validate unsaved edits, and atomically patch `gdtest.json` using the exact same
strict Go loader and precedence rules as `gdtest run` (ADR 0019).

- **`gdtest config show [--json] [--project DIR] [--godot BIN] [--jobs N] [--only MODE] [--partition MODE]`**:
  - Evaluates effective configuration using the exact precedence pipeline shared
    with `gdtest run` (`default` < `user` < `project` < `invocation`), including
    explicit `jobs = 0` in `gdtest.json` (`source: "project"`) and explicit
    `--jobs 0` on the CLI (`source: "invocation"`).
  - Never makes run-only flags (`--affected`, `--json`, `--no-daemon`,
    `--isolation`, `--fail-on-*`, etc.) valid `gdtest.json` keys, and never
    dumps environment variables, secrets, worktree paths, or user home paths.
  - Emits:
    - `project_file`: `{exists, revision}` where `revision` is the lowercase
      SHA-256 hex digest of the exact on-disk `gdtest.json` bytes, or `"absent"`
      when `gdtest.json` does not exist.
    - `config_fingerprint`: path-neutral SHA-256 digest of canonical effective
      project configuration.
    - `effective`: resolved project settings (`tests`, `benchmarks`, `exclude`,
      `linked_roots`, `godot`, `jobs`, `warm_workers`, `worker_idle_timeout`,
      `worker_max_runs`, `case_timeout`, `only_mode`, `partition`, `leak_check`,
      `test_doubles`).
    - `sources`: winning source (`"default"`, `"user"`, `"project"`, or
      `"invocation"`) for every displayed project setting, including
      `leak_check`, `leak_check.policy`, `leak_check.ignore`, and `profiles`.
    - `project_overrides`: raw JSON values for only the keys explicitly present
      in `gdtest.json` (`{}` when absent or empty), distinguishing absence from
      an explicit zero or default value.
    - `user`: read-only effective user-level settings (`exists`, `effective`,
      `sources` with `"default"` or `"user"` only).
    - `profiles`: deterministic sorted profile summaries matching `gdtest
      profiles --json`.
    - `schema`: legal `project_keys`, read-only `user_keys`, and per-field
      `constraints` (types, legal enum values, defaults, numeric/duration
      bounds, `editable_in_project`, and `invocation_flag`).

- **`gdtest config validate [--json] [--project DIR] [--stdin | --input FILE | --patch JSON | --patch-file FILE]`**:
  - Validates the current project's `gdtest.json` (`mode: "project"`), an
    untrusted bounded candidate document via `--stdin` or `--input`
    (`mode: "candidate"`, which can validate a repaired candidate even while the
    on-disk file is invalid), or a project-only patch preview via `--patch` or
    `--patch-file` (`mode: "patch"`).
  - Enforces exact case-sensitive key matching, token-level duplicate-key
    rejection, strict types, legal enums, positive timeouts, and size/nesting
    bounds. Never writes to disk and never replaces an unreadable or invalid
    file with defaults.

- **`gdtest config apply [--json] [--dry-run] [--project DIR] (--stdin | --patch JSON | --patch-file FILE)`**:
  - Accepts a bounded strict JSON patch object with keys:
    - `expected_revision`: required when writing (without `--dry-run`); optional
      on `--dry-run` (validated if provided). Must be `"absent"` or the exact
      64-character lowercase SHA-256 revision of the current `gdtest.json`.
    - `set`: optional object mapping legal project keys (top-level keys in
      `gdtest.json`, plus `leak_check.policy` and `leak_check.ignore`) to
      strictly validated replacement values. Rejects unknown, case-mismatched,
      user-only, and run-only keys.
    - `reset`: optional array of legal project keys (including
      `leak_check.policy` and `leak_check.ignore`) to remove from `gdtest.json`
      so they inherit from user/default configuration again. Conflicts between
      `set` and `reset` (or between `leak_check` and its sub-keys) fail closed.
  - **Dry run (`--dry-run`)**: computes canonical formatted `project_json`,
    validates through the strict Go loader, reports `dry_run: true`,
    `applied: false`, `changed`, `previous_revision`, `next_revision`,
    `effective`, `sources`, `project_overrides`, and `profiles`, and makes zero
    filesystem changes.
  - **Canonical formatting and lossless preservation**:
    - Emits deterministic 2-space indented JSON with a trailing newline and
      canonical top-level key order while preserving untouched nested keys
      (`profiles`, `test_doubles`, `linked_roots`, etc.) verbatim without
      injecting omitted optional defaults.
    - Creating a new `gdtest.json` from `"absent"` with at least one set key
      writes with mode `0644`; resetting keys when `gdtest.json` is absent is a
      no-op that does not create a spurious file; updating an existing file
      preserves its permission bits; resetting the last key of an existing
      `gdtest.json` writes `{}\n` instead of deleting the file.
    - Reapplying a patch whose desired canonical bytes already equal disk is
      idempotent (`applied: true`, `changed: false`, zero writes).
  - **Fail-closed safety and concurrency**:
    - Inspects `gdtest.json` with `os.Lstat`, refusing symbolic links,
      directories, FIFOs, and non-regular files (`code: "config.unsafe_target"`).
    - Refuses to patch unreadable (`code: "config.read_failed"`) or invalid
      (`code: "config.invalid"`) on-disk files; never replaces them with
      defaults.
    - Stages changes to a same-directory temporary file, applies mode and
      `Sync()`, re-checks `os.Lstat` and exact content revision immediately
      before atomic `Rename`, and removes the temporary file on any failure
      (`code: "config.revision_mismatch"` or `"config.write_failed"`), leaving
      original bytes intact.

Examples:

```sh
# Inspect effective configuration, provenance, and schema metadata
gdtest config show --json
gdtest config show --json --jobs 0 --only forbid --partition suite

# Validate on-disk config, an unsaved editor buffer, or a patch
gdtest config validate --json
gdtest config validate --stdin --json < unsaved-gdtest.json

# Preview and atomically apply a project-only patch with optimistic concurrency
gdtest config apply --dry-run --json --patch '{"expected_revision":"<rev>","set":{"jobs":0,"case_timeout":"45s"},"reset":["partition"]}'
gdtest config apply --json --patch '{"expected_revision":"<rev>","set":{"jobs":0,"case_timeout":"45s"},"reset":["partition"]}'
```

Benchmark discovery is a parallel static-only manifest over configured `*.bench.gd` patterns.
It resolves `GDTestBenchmark` inheritance, validates typed `benchmark_*` methods and hooks, and
uses the same path/directory/glob/exact-ID selector semantics. Benchmark stable IDs are the
normalized project-relative file plus the complete method name. Benchmark plans never contain
absolute worktree paths or Godot objects.

`gdtest bench --list [selectors...]` exposes this static catalog before execution without booting
a Godot worker (see ADR 0027). Text mode prints one stable ID per line. `--list --json` emits one
bounded, path-neutral v1 document (`schema_version: 1`, `status: "ok" | "error"`, `generation`,
`content_fingerprint`, `defaults: {warmup, samples, iterations}`, `files` carrying `path`,
`directory`, and ordered `benchmarks` with `id`, `file`, `directory`, `name`, `method_name`,
`line`, `column`, and `location`, plus bounded `diagnostics` on error). `--list` supports
`--allow-empty`, `--control-stdin`, and `--request-id`, and fails closed (`config.invalid`, exit
`2`) when combined with `--compare` or `--write-baseline`.

## 16. GDScript public API

[`api-spec.md`](./api-spec.md) is the implementation and conformance contract
for the GDScript API. In summary, v1 includes:

- Source-ordered `test_*` methods and `<test>__cases` parameter providers.
- Dynamic `suite`, `define`, `test`, and `test_each` registration.
- Async lifecycle hooks and immutable suite/case metadata.
- Direct boolean, equality, identity, approximate, null, empty, and containment
  assertions with actual-first argument order.
- Explicit pass, fail, skip, todo, void, error, and canceled outcomes.
- Ahead-of-time generated typed test doubles configured in `gdtest.json`, with
  call history and per-method results (section 14.7 of `api-spec.md`).
- Plan-wide focused tests and CI enforcement.
- Inherited SceneTree, sleep, polling, timing, and message helpers.
- A source-aware Vest migration map and executable API conformance suite.

The runtime must not add undocumented public methods merely because Vest had
them. Passing assertions update only compact state: they do not capture a
stack, allocate rich diagnostic dictionaries, or serialize operands. APIs
listed as deferred in `api-spec.md` are reported by migration rather than
silently emulated or removed.

## 17. Backend-neutral execution model

Go orchestration must not depend on Godot-specific result objects. Define a
backend-neutral model conceptually equivalent to:

```go
type Executor interface {
    Run(context.Context, TestPlan, EventSink) error
}

type EventSink interface {
    Emit(Event) error
}

type BenchmarkExecutor interface {
    Bench(context.Context, BenchmarkPlan, BenchmarkEventSink) error
}
```

The concrete interface may differ, but:

- Test plans are serializable and independent of absolute worktree paths.
- Events use stable test IDs.
- Godot-specific metadata is optional structured data.
- Reporters consume the same events regardless of executor.
- The scheduler can later route eligible tests to a `gdvm` executor.

Do not build a speculative plugin framework. Establish one clean internal
boundary and implement the Godot executor first.

Benchmark planning and event folding remain parallel to correctness-test folding. One leased
persistent worker runs a benchmark's warmups and samples serially. Hooks, scheduling, worker
startup, protocol serialization, and reporting are outside the timed interval. The worker uses a
monotonic engine clock around each method invocation and streams immutable start/sample/finish
events. A stale generation, cancellation, timeout, runtime error, crash, or incomplete sample set
invalidates the result and cannot create a baseline entry.

## 18. Reporting and exit behavior

The default terminal reporter is concise, deterministic, and optimized for
agent consumption as well as humans. It prints failures with file, line,
message, expected/actual values, and captured output. Passing cases need not be
printed unless verbose mode is selected.

Machine output uses JSON Lines with one event per line and an authoritative
terminal completion record. JSON mode writes no decorative text to `stdout`.
Operational diagnostics, warnings, control-channel notices, and human timings go
to `stderr`.

Exit codes:

- `0`: selected tests completed without failures (including allowed empty
  selections via `--allow-empty` or empty `--affected`).
- `1`: one or more tests failed, or an enabled strict outcome policy
  (`--fail-on-skip`, `--fail-on-todo`, `--fail-on-void`) was violated.
- `2`: configuration, discovery, selection, protocol, startup, stale-retry
  exhaustion, or other infrastructure error.
- `130`: canceled by the user (`SIGINT`, `SIGTERM`, or `--control-stdin`).

`gdtest generate doubles [--check] [--project DIR]` uses a separate exit policy.
`0` means the outputs were written, or `--check` found every generated double
up to date. `1` means `--check` found a missing, stale, or unexpected generated
file, which it lists on stdout. `2` means configuration, parsing, signature,
ownership, or filesystem refusal; nothing is written in that case.

Skipped, todo, and void cases do not fail by default. Strict flags may change
that policy and must be reflected in the final summary.

Parallel execution must not make report ordering nondeterministic. Sort final
results by normalized file path and manifest order while still streaming
immediate failure events when useful.

`gdtest bench` uses the same project sessions, scheduler, worker bounds, worktree isolation, and
exit codes. Its versioned result schema is shared by JSONL, terminal output, baseline persistence,
and comparison. It contains the complete normalized sample array; min, median, p95, and max;
iteration/sample counts; source generation and content fingerprint; product/runtime/protocol and
Godot identities; OS, architecture, CPU identity when available, logical CPU count, and dirty
worktree state. It never contains an absolute project path. Baselines decode strictly, sort by
stable ID, and publish by same-directory atomic replacement. Comparison reports matching, added,
and removed IDs and never changes exit status because of a timing delta.

### 18.1 Machine JSONL stream contract and fail-closed consumption

Editor clients and automation consuming `gdtest run --json` (`--report-format jsonl`),
`gdtest watch --json`, or `gdtest bench --json` rely on live, incremental,
newline-delimited JSON records on `stdout` paired with unambiguous terminal
completion evidence. See ADR 0020.

Stream separation, bounds, and correlation:

- `stdout` contains exclusively newline-delimited JSON objects; operational
  warnings, watch readiness lines (`gdtest: watching generation N`), human
  timings (`gdtest: timing ...`), and control-channel diagnostics go to
  `stderr`.
- Each JSONL record is bounded to 16 MiB (`16 << 20` bytes) and JSON container
  nesting depth 64.
- Every `run`, `watch`, and `bench` invocation carries a `request_id` (supplied
  via `--request-id` or auto-generated per invocation; printable non-whitespace
  ASCII, max 128 bytes, no path separators) stamped on execution events,
  lifecycle records, and terminal completion records. Within a request, each
  execution attempt carries a distinct `run_id` and 1-based source `generation`.
- Path-neutrality applies to all machine records, error messages, and fixtures;
  absolute worktree paths never appear in `stdout` JSONL.

Authoritative terminal completion records:

- **`gdtest run --json` / `--report-format jsonl`**:
  - Live `model.Event` records stream immediately as cases start, emit output
    or assertion failures, and finish.
  - Every `run` invocation—including exit `0` pass, exit `0` empty selection
    (`--allow-empty` or empty `--affected`), exit `1` test failure, exit `1`
    strict-policy violation with zero failed cases, exit `2` early/discovery/
    infrastructure/stale-exhausted error, and exit `130` cancellation—emits an
    authoritative `"type": "summary"` record carrying:
    - `"completed": true`
    - `"status"`: `"pass"`, `"empty"`, `"fail"`, `"strict_fail"`, `"error"`, or
      `"canceled"`
    - `"exit_code"`: `0`, `1`, `2`, or `130`
    - `"request_id"`, optional `"run_id"`, `"generation"`, `"cycle"`, `"stale"`,
      `"empty"`, `"message"`
    - `"strict_violations"`: populated whenever any `--fail-on-*` policy failed
      (with `"status": "strict_fail"` when exit `1` occurred with zero failed,
      errored, or unexecuted cases)
    - `"error"`: `{code, message}` when `"exit_code"` is `2`
    - `"summary"`: the uniform nested `results.Summary` object (always present
      with non-null `"cases": []`, even on empty selection, error, or
      cancellation). Empty selections additionally retain top-level `"passed": 0`
      and `"message"` for backward compatibility.
  - Full runs emit a trailing `"type": "timings"` telemetry record carrying
    `"timings_ns"` and correlation fields after `"summary"`.
  - On early error or cancellation, any existing `--report-file` is preserved
    untouched.
- **Stale-generation retries**:
  - When project sources change mid-discovery or mid-run and the invocation
    re-plans (bounded to `maxStaleRetries = 3`), `gdtest` emits a non-terminal
    `"type": "stale_retry"` record naming the superseded `run_id`, `generation`,
    `attempt`, and `max_retries` before starting the fresh attempt under the
    same `request_id` with a new `run_id`.
  - If retries are exhausted, `gdtest` emits a terminal `"summary"` (or
    `"benchmark_results"`) with `"status": "error"`, `"exit_code": 2`,
    `"stale": true`, and `"error": {"code": "generation.stale", ...}`.
- **`gdtest watch --json`**:
  - Each cycle is bracketed by `"type": "watch_cycle_started"` and
    `"type": "watch_cycle_finished"` records carrying `request_id`, 1-based
    `cycle`, `watch_mode` (`"full"` or `"affected"`), `scope` (`"initial"`,
    `"full"`, `"affected"`, `"widened"`, or `"empty"`), optional
    `previous_generation`, `generation`, optional sorted project-relative
    `changed_paths`, optional `widened` and `widening_reason`, optional
    file-level `reasons` (`file`, `kind`, `changed`, `chain`, `message`),
    optional `message`, and (on finish) `completed: true`, `status`,
    `exit_code`, and `run_id`, enclosing that cycle's events, `"summary"`, and
    optional `"timings"`.
  - When `watch` terminates (cancellation `130` between or during cycles, or
    fatal error `2`), it emits an authoritative `"type": "watch_finished"`
    record carrying `completed: true`, `status`, `exit_code`, `cycles`,
    `generation`, `request_id`, and optional `error`.
- **`gdtest bench --json`**:
  - Streams `model.BenchmarkEvent` records stamped with `request_id`, emits
    `"type": "stale_retry"` on retryable staleness (discarding obsolete
    samples), writes any `--write-baseline` file atomically *before* emitting
    the terminal success record, and always concludes with an authoritative
    `"type": "benchmark_results"` record carrying `completed: true`, `status`
    (`"pass"`, `"empty"`, `"error"`, `"canceled"`), `exit_code`, correlation
    fields, optional `error`, and `results`. Optional `"type": "benchmark_comparison"`
    telemetry follows on successful `--compare` runs, reporting exact `matched`
    deltas (including optional baseline warmup/sample/iteration metadata),
    explicit `added` and `removed` stable IDs, `baseline_environment`, and
    deterministic `comparability_warnings` whenever execution environments or
    sample settings differ from the baseline. On error or cancellation, any
    existing `--write-baseline` file is preserved untouched.

Fail-closed consumer contract (`internal/reporter`):

- Missing terminal completion evidence, empty output, EOF after `stale_retry`,
  truncated JSONL lines, malformed JSON, records exceeding 16 MiB or depth 64,
  or contradictory terminal fields (`completed != true`, status/exit-code
  mismatch) resolve to `incomplete` or `error`—never `success`.
- Late events carrying an obsolete `request_id`, a superseded `run_id`, or
  arriving after terminal completion are ignored for current results while
  retained in structured diagnostics (`stream.late_event`).
- Path-neutral golden fixtures covering exit `0`, `1` (fail and strict-only),
  `2`, `130`, empty selections, malformed/truncated records, stale generation,
  late events, watch cycles, and benchmarks live in `fixtures/stream/`.

## 19. Cancellation and failure recovery

On client cancellation:

1. The daemon removes queued work.
2. It sends `cancel` to active workers.
3. After a short configurable grace period, it terminates only the exact
   unresponsive worker process.
4. It returns exit code `130` (and, in JSONL mode, emits terminal cancellation
   evidence before exiting).

### 19.1 Request-scoped cancellation and stdin control channel

The `gdtest` CLI handles both `SIGINT` (`os.Interrupt`) and `SIGTERM` (on Unix)
to cancel the active request cleanly with exit code `130`. Because embedded
editors such as Godot 4.7 (`OS.execute_with_pipe`) cannot portably deliver
graceful signals across all hosts, `gdtest run`, `gdtest watch`, `gdtest list`,
and `gdtest bench` also provide an opt-in `--control-stdin` flag paired with
`--request-id`:

- When `--control-stdin` is enabled, `gdtest` reads bounded newline-delimited
  control commands (maximum 64 KiB per line) from `stdin`:
  - `{"type":"cancel"}` or `{"type":"cancel","request_id":"<id>"}` cancels
    only this invocation's context when `request_id` is omitted or matches the
    active invocation's `request_id`. Mismatched `request_id` commands, unknown
    command types, and malformed JSON are ignored safely with a diagnostic on
    `stderr` and never crash or pollute `stdout`.
  - Closing `stdin` (`EOF`) cancels only this invocation's context.
- Normal completion never blocks waiting on an open `stdin` pipe.
- Canceling one CLI request closes only that client's daemon connection,
  canceling only that request's queued or active worker lease while leaving
  concurrent clients on the same shared daemon healthy and allowing subsequent
  runs without restarting the daemon.

Worker startup and handshake may be retried once after an import/bootstrap or
fresh-worker replacement. A case must not be silently retried after
`case_started`; tests may have external side effects. A worker crash during an
active case produces an infrastructure result naming the last known case, the
process's exit status, and a bounded tail of its output. A fatal abort reports
nothing over the transport, so the dying process's own diagnostics are the only
explanation of the crash and must not be discarded. Worker output quoted into
an error message is written by the tests under execution: every line of it is
marked, and classifiers that match a rendered message must drop those lines, so
test output can never be read as a daemon control signal.

The same cancellation and exact-process recovery rules apply to benchmarks. Retrying after stale
generation or worker replacement discards all samples from the obsolete attempt rather than
merging partial distributions.

The daemon must survive malformed worker messages, worker crashes, client
disconnects, and deleted worktrees. Panics in one session must not crash the
whole daemon; unexpected panics should still be logged with enough context to
debug.

## 20. Caching

All reusable caches are content-addressed and live outside worktrees.

The first release should cache:

- Parsed GDScript ASTs.
- Static discovery metadata.
- Dependency/index fragments.
- Dynamic discovery manifests when their inputs are unchanged.

Cache keys include tool/parser version and all configuration that affects the
result. Absolute worktree paths are metadata, not semantic cache keys.

Passing test-result caching is deferred until deterministic eligibility can be
proven or explicitly opted into. Do not cache arbitrary test results merely
because source files appear unchanged; time, randomness, environment,
filesystem, autoload, and engine state may affect them.

The cache must tolerate corruption by rejecting invalid entries and
recomputing them. Concurrent processes must not expose partially written
entries; use atomic publication.

### 20.1 Retention

A content-addressed cache keyed on source identity mints a new entry for every
edit and never supersedes the old one, so it must be bounded or it grows for as
long as someone keeps editing GDScript. Retention is therefore part of the
cache contract, not an optimization.

Entries are grouped into artifact classes, each with its own age bound, because
their reuse value differs by orders of magnitude. A parsed AST stays useful
across edits, branch switches, and worktrees that share content. An aggregate
discovery manifest covers a whole project, is superseded by any source change,
and dominates total bytes, so it expires far sooner.

The bounds are:

- A per-class maximum age, measured from last use rather than from write. A
  cache hit must refresh an entry's recency, since access times are not
  portable enough to rely on.
- A total size cap across every namespace, enforced by evicting the least
  recently used entries first.
- Removal of a namespace whose entries have all expired. A namespace is one
  exact executable build, so retired builds must not accumulate.

Both bounds are user-scoped configuration in `config.json`, since the cache is
shared across every project. A project cannot widen them.

Retention runs in the daemon, which is the only long-lived process, and is also
available on demand. Clearing or sweeping the cache must never touch daemon
state, so reclaiming disk cannot interrupt a running daemon. Losing a live
entry only costs a recomputation, so a sweep is safe to run concurrently with
reads and publications.

## 21. Affected-test selection

After basic discovery is reliable, build a conservative dependency graph using
`gdparser` and project metadata. `gdtest run --affected <paths...>` selects
tests whose transitive dependency closure includes any changed path.

Rules:

- False positives are acceptable; false negatives are not.
- Unresolved dynamic loads widen selection conservatively.
- Changes to project configuration, autoloads, runtime code, or unknown global
  inputs may select all tests.
- The command explains why a test was selected in verbose/debug output.
- Empty affected selections succeed and state that no tests were affected.

This graph and its cache are shared across worktrees by content identity while
session-specific path resolution remains isolated.

In watch mode (`gdtest watch --watch-mode affected`), changed paths are derived
authoritatively by diffing content-proven generation snapshots from the last
accounted cycle to the newest reconciled state rather than accepting a static
`--affected` list; see section 14.1 and ADR 0021.

### 21.1 Editor CLI contract summary (Milestone 1)

Together, sections 14.1, 15.1–15.5, 18.1, 19.1, and 21 define the complete
headless editor CLI contract verified on real Godot 4.7 projects:

- **Discovery**: `gdtest list --json` (`schema_version: 1`, root/nested suites,
  source locations, effective inherited tags, generation, content fingerprint).
- **Scoped selection**: `--suite`, `--suite-id`, `--tag`, `--exclude-tag`,
  `--tag-match <any|all>`, `--name`, `--only <auto|ignore|require|forbid>`, and
  `--profile <name>` shared consistently across `list`, `run`, and `watch`.
- **Profiles & configuration**: `gdtest profiles --json` and
  `gdtest config show|validate|apply --json` with strict decoding, precedence
  provenance, optimistic `expected_revision` atomic patching, and fail-closed
  refusal of unsafe/corrupt targets.
- **Live streaming & request-scoped cancellation**: `--json`, `--request-id`,
  and `--control-stdin` across `run`, `watch`, `list`, and `bench`, with
  authoritative terminal records, bounded fail-closed consumers, and clean
  per-request cancellation (`130`) that leaves concurrent clients and the
  shared daemon healthy.
- **Reconciled affected watch**: `gdtest watch --watch-mode full|affected`
  reporting per-cycle scope, reasons, widening, empty cycles, error/recovery
  cycles, and clean cancellation.

### 21.2 Compact editor runner, failure inspector, and safe source navigation

The optional Godot 4.7 editor plugin (`addons/gdtest_editor/`, ADR 0022–0024)
renders a compact bottom-dock runner keeping Godot's ScriptEditor visible above:

- **Toolbar and segmented progress bar**:
  - Primary `Run all` button swaps to `Stop` (`Stopping...` while canceling)
    during active runs; `Run file` targets only a validated project-local test
    script; `Rerun failed` targets only exact failing stable case IDs and is
    disabled whenever the current failed count is zero; `Run test` in the
    inspector targets only the selected case's stable ID. Missing or invalid
    targets refuse fail-closed and never fall back to `Run all`.
  - Summary metrics display the active scope (or live `Running N / M` progress),
    a visible focus-policy badge whenever `is_only` / `only_mode` constrains or
    forbids `Run all`, distinct icon+text counts for `passed`, `failed`, and
    nonzero `skipped`, `todo`, `void`, `error`, `canceled`, and `stale`
    outcomes, and total duration above a proportional segmented progress bar.
- **Searchable grouped tree and prior-result reconciliation**:
  - `Filter tests...` and `Failed only` filter a collapsible file-grouped case
    tree preserving selection (by stable case ID) and scroll position across
    live updates, filter changes, and reruns, with full keyboard navigation.
  - Scoped reruns (`Run file`, `Rerun failed`, `Run test`) update only targeted
    cases to fresh current-run outcomes and mark unrelated terminal results from
    earlier runs explicitly as `prior` (dimmed with a `prior · ` tag and `Prior`
    inspector badge). Canceled or incomplete runs show executed vs. selected
    counts and restore prior failure evidence for unfinished cases rather than
    replacing them with passes. Terminal case outcomes are counted exact-once
    per `active_request_id`.
- **Failure inspector and fail-closed source navigation**:
  - Displays side-by-side plain-text **Expected** and **Actual** value cards,
    stacked numbered cards for multi-failure cases, collapsible plain-text
    captured output (never interpreting BBCode), and dedicated actionable
    banners for strict policy failures (even when 0 test cases failed),
    discovery errors, lifecycle hook errors, and worker/infrastructure errors.
  - Source links resolve project-relative paths strictly inside the canonical
    open project root (rejecting `..` traversal, absolute paths, non-project
    URI schemes, symlink escapes, missing/deleted files, and non-`.gd` targets),
    converting 1-based `gdtest` line/column coordinates to Godot 4.7's
    `EditorInterface.edit_script(script, line, column, true)`. Unsafe or
    unavailable targets display explicitly as unavailable and never call
    `edit_script` on a guessed path.

### 21.3 Expanded Explorer, authoritative preview, and named profiles

In expanded workspace mode, the Explorer page (`addons/gdtest_editor/`, ADR
0025) provides full-project filtering, authoritative CLI preview, and portable
profile management synchronized with the compact runner's shared view model and
`TestResultStore`:

- **Top filter & action bar**:
  - `Search tests or suites...`, `Failed only`, and `Clear filters` on the left;
    `▷ Run all N` (swapping to `Stop` / `Stopping...` while running) and primary
    accent `[▷ Run M matching]` on the right.
  - `[▷ Run M matching]` and per-suite `▷ Run shown` are disabled whenever
    `M == 0` or the authoritative preview is pending, stale, or errored.
- **Left filter rail (`DIRECTORY`, `SUITE`, `PROFILE`, `TAGS`)**:
  - **Directory**: recursive directory tree with per-directory recursive test
    counts (`All directories` clears directory scope; selecting a parent folder
    includes all descendants recursively) and a right-click context menu
    explicitly distinguishing **Run entire directory** (`gdtest run -- <dir>`)
    from **Run visible subset** (exact deduplicated stable case IDs).
  - **Suite**: hierarchy picker across all discovered root and nested suites
    disambiguating identical display paths across different files by relative
    file path and always passing canonical `--suite-id` selectors to the CLI.
    Selecting a nested suite excludes sibling suites.
  - **Profile**: named profile picker populated from `gdtest profiles --json`
    and `gdtest config show --json`, persisted across editor reloads via
    project-scoped window layout config (`selected_profile_name`), plus a
    **Save profile...** dialog that exports only portable selection predicates
    (`selectors`, `suites`, `suite_ids`, `name`, `tags`, `exclude_tags`,
    `tag_match` — never transient `Failed only`, search text, or run results),
    requires explicit user confirmation before overwriting an existing profile
    name, and writes atomically via `gdtest config validate --patch` followed by
    `gdtest config apply --patch` with `expected_revision`, preserving all
    unrelated `gdtest.json` settings verbatim.
  - **Tags**: `Match any` / `Match all` selector (`--tag-match any|all`), helper
    caption, and tri-state clickable tag rows cycling
    `neutral → include (+) → exclude (−) → neutral`.
- **Suite-grouped table, authoritative preview, and fail-closed revision binding**:
  - Header dynamically summarizes active predicates (`All tests`,
    `tests/combat/ · Health / Healing`, `+smoke · +unit (all) · −slow`,
    `Profile: quick · +smoke`) beside a `Slowest first` duration sort toggle and
    live subtitle metrics (plus an explicit narrowing badge when Explorer
    filters intersect an active named profile).
  - Suite-grouped rows render status icons from `TestResultStore`, direct vs.
    inherited tag pill badges (with inheritance origin tooltips), durations,
    `▷ Run shown` + contextual **Run entire suite** vs. **Run visible subset**,
    per-case `▷` run buttons, and safe source navigation.
  - Authoritative CLI preview (`gdtest list --json --allow-empty` with exact
    active flags/selectors) is debounced and gated by a monotonic
    `selector_revision` counter so superseded or out-of-order responses are
    discarded and never overwrite a newer count. Background preview requests
    cancel only superseded preview requests and never cancel an active primary
    test run.
  - Preview and launch bind to the same `selector_revision`, discovery
    generation/content fingerprint, and config fingerprint. When discovery or
    profile configuration drifts between preview and launch — or when an
    ambiguous/missing case ID is detected — launch refuses fail-closed, refreshes
    the authoritative preview, and displays an explicit changed-scope warning
    banner instead of silently running stale or unfiltered tests.

### 21.4 Per-run summaries, phase timings, and bounded session history

In expanded workspace mode, the **Summary** page (`addons/gdtest_editor/`, ADR
0026) presents immutable per-run summaries, CLI phase timings, and bounded
project-session history without mutating live runner state or persisting logs
to shared project files:

- **Immutable, bounded project-session history (`RunHistoryStore`)**:
  - Each terminal `gdtest run --json` request (`request_id`) is frozen at most
    once into a deep-copied immutable snapshot after stream finalization (so
    late `timings` records, validated exit codes, and bounded stderr tails are
    all captured). Subsequent runs or late events never mutate any previously
    frozen snapshot.
  - Session history is strictly in-memory for the live editor project session:
    switching project roots or disposing the bridge clears all retained runs,
    and `_get_window_layout` / `gdtest.json` never persist historical runs or
    captured test output.
  - Explicit retention bounds cap both retained run count (default 25 runs) and
    total retained UTF-8 byte budget (default 4 MiB), with separate per-case
    (16 KiB), per-run captured output (64 KiB), and per-run stderr tail (16 KiB)
    caps. Exceeding either cap deterministically evicts the oldest runs first
    while keeping the newest run and re-selecting a valid retained run if the
    selected snapshot was evicted.
- **Honest outcome breakdowns and timings (`RunHistoryFormatter`)**:
  - Snapshots record monotonic `run_number`, correlation IDs, generation,
    recorded scope metadata (`scope_kind`, `scope_label`, selectors, CLI flags,
    selected case IDs, profile/directory/suite/file), terminal classification
    (`pass`, `fail`, `strict_violation`, `empty_affected`, `empty`, `stale`,
    `canceled`, `error`, `incomplete`), and deduplicated per-case final outcomes
    so retried cases are counted once.
  - Wall-clock `Elapsed` is taken exclusively from CLI timing telemetry
    (`timings_ns.client_total`, summary/run duration, or total phase fallback);
    missing timing data renders explicitly as `Unavailable` and never fabricates
    `0 ms`.
  - `Sum of case times` sums executed case durations numerically and may exceed
    wall-clock `Elapsed` when cases run concurrently. `Slowest tests` sorts
    executed cases numerically descending by `duration_ns` (`µs`, `ms`, `s`),
    never lexicographically.
  - `Time by phase` renders available CLI `timings_ns` phases in chronological
    order, distinguishes overlapping nested/daemon sub-phases from additive
    totals, and renders an explicit `Unavailable` notice when timing telemetry
    was not received.
- **Historical drill-down and fail-closed `Rerun selection` (`SummaryRerunController`)**:
  - Selecting any earlier run in `RECENT RUNS` displays its frozen counts,
    timings, isolated policy/infrastructure diagnostics (`RunDiagnosticsPanel`),
    and `All results` table (including unexecuted cases on partial/canceled
    runs). Clicking a row in `Slowest tests` or `All results` opens an inline
    `FailureInspectorPanel` showing that historical run's own assertion failures,
    Expected/Actual cards, fail-closed source links, and bounded captured output.
  - Clicking `Rerun selection` passes through `UnsavedChangesDialog` first and
    then verifies that the historical run's recorded targets still exist via
    live `gdtest list --json --allow-empty` preflight. When any target case ID,
    file, directory, suite, or profile was removed or renamed — or matches zero
    tests — launch is refused fail-closed with an inline mismatch banner naming
    the missing target(s) and an `Explore tests` action; it never falls back to
    `Run all`.

### 21.5 Expanded Benchmarks view, sample distributions, and trusted baselines

In expanded workspace mode, the Benchmarks page (`addons/gdtest_editor/`, ADR
0027) provides static benchmark discovery, asynchronous execution, measured
sample distribution inspection, and informational baseline comparison while
remaining strictly isolated from `TestResultStore` and correctness-test
pass/fail outcomes:

- **Top control bar and scope rail**:
  - Top bar provides editable **warmups**, **samples**, and **iterations**
    controls, `[✓ Compare baseline]` toggle, `[Save baseline...]` button,
    `[▷ Run all]`, and primary `[▷ Run benchmark]` (swapping to `[⏹ Stop]` /
    `Stopping...` using `--control-stdin` cancellation while running).
  - Left rail discovers `*.bench.gd` methods before execution via
    `gdtest bench --list --json --allow-empty`, groups them by directory with
    optional directory/file scope filtering, displays each benchmark's latest
    median and informational delta (`+12%` slower in amber, `-10%` faster in
    green, `0%` muted, `New` accent), and anchors the active baseline path
    (`gdtest-benchmarks.json` + `Choose...`) above the notice *"Positive deltas
    mean slower execution. Comparisons are informational."*
- **KPI strip, measured sample chart, results table, and disclosures**:
  - Displays eyebrow (`FILE.BENCH.GD / LATEST SAMPLE SET`), fail-closed source
    navigation link, bold method title, and KPIs (`Median`, `p95`, `Minimum`,
    `Maximum`, and `Median change` when comparing).
  - Custom native `BenchmarkSampleChart` plots exclusively measured
    `raw_samples_ns` (explicitly noting discarded warmups are excluded),
    overlays a horizontal dashed amber baseline median reference line when
    comparing, and supports mouse hover and keyboard Left/Right/Home/End
    sample inspection.
  - Results table (`Benchmark | Median | Baseline | Change`), explicit
    **Added / Removed** stable ID lists, and an **Environment & sample
    settings** comparison card appear below the chart.
  - Whenever `benchmark.Compare` reports environment or sample-setting
    differences (Godot version/hash, OS/arch, CPU model/count, dirty worktree,
    warmups, samples, or iterations), an amber comparability limitation warning
    banner explains the exact differences and never claims equivalence.
- **Trusted baseline saving and fail-closed preservation**:
  - **Save baseline...** opens `BenchmarkSaveDialog`, explains that saving runs
    a fresh `gdtest bench --json --write-baseline <path>` execution and writes
    atomically only on full success, and requires explicit overwrite checkbox
    confirmation whenever the destination file already exists.
  - Cancellations (`Stop`), malformed baseline JSON, schema mismatches,
    duplicate IDs, negative durations, or incomplete samples surface an
    actionable error banner and retain any previously valid baseline artifact
    and state untouched.

### 21.6 Expanded Settings: ownership, provenance, minimal patching, and conflict recovery

In expanded workspace mode, the Settings page (`addons/gdtest_editor/`, ADR
0028) provides provenance-aware inspection and fail-closed editing of project
configuration (`gdtest.json`) without creating files prematurely or conflating
configuration ownership layers:

- **Explicit ownership separation**:
  - **Project (`gdtest.json`)**: Loads effective values, per-key provenance,
    loaded content `revision`, raw overrides, preserved `profiles` and
    `test_doubles`, and schema constraints via read-only `gdtest config show
    --json`. Opening Settings or clicking **Revert** or **Preview defaults**
    never writes or creates `gdtest.json` — a default-only project remains
    file-free until the user explicitly clicks **Apply**.
  - **User (`read-only`)**: Surfaces all 8 machine-wide user settings
    (`max_workers`, `memory_budget_mb`, `worker_max_age`, `log_level`,
    `godot`, `cache_max_age`, `cache_manifest_max_age`, `cache_max_bytes`) with
    `User` / `Default` provenance badges and platform path guidance; never
    mutates user configuration or clears the analysis cache.
  - **Editor (`local`)**: Displays local per-project editor layout preferences
    (`layout_mode`, `active_view`, `selected_profile_name`, split offsets)
    clearly marked as stored outside `gdtest.json`. Run-only flags
    (`isolation`, `--fail-on-*`, benchmark samples) remain excluded from
    `gdtest.json`.
- **Minimal project-only patching, provenance, and draft preservation**:
  - Every editable project field (`tests`, `benchmarks`, `exclude`,
    `linked_roots`, `jobs` with explicit `0 = auto` cap explanation,
    `warm_workers`, `case_timeout`, `partition`, `only_mode`,
    `worker_idle_timeout`, `worker_max_runs`, `godot`, `leak_check.policy`,
    `leak_check.ignore`) displays a provenance pill (`Project`, `User`,
    `Default`, `Run flag`, `Modified`, `Reset`) and an explicit per-field
    **Reset** button whenever a project override or unsaved edit is active.
  - Draft edits emit ONLY a minimal patch (`{"expected_revision": "<rev>",
    "set": {...}, "reset": [...]}`) — never flattening inherited user or
    built-in defaults into `gdtest.json` and never deleting untouched
    `profiles` or `test_doubles`.
  - Unsaved draft state is tracked separately from the loaded revision and
    survives switching tabs (`Explorer ↔ Summary ↔ Benchmarks ↔ Settings ↔
    Compact runner`).
- **Live CLI validation, JSON preview, and fail-closed Apply**:
  - Draft edits trigger debounced `gdtest config validate --json --patch
    <minimal_patch>` (discarding superseded responses by monotonic
    `draft_revision`) to surface inline field-level errors directly next to
    offending inputs and render the authoritative formatted `gdtest.json`
    preview.
  - **Apply** suppresses double submission while in flight, requires
    `expected_revision`, and fails closed on `config.revision_mismatch`
    (showing a conflict banner with **Reload from disk** and **Open
    `gdtest.json`** while preserving both external file bytes and the local
    draft), malformed/unsupported on-disk `gdtest.json` (preserving prior bytes
    and offering raw file repair), and unavailable CLI validator (disabling
    Apply while preserving the draft).
  - After a successful Apply, Settings immediately refreshes `gdtest config
    show --json` and triggers background discovery and profile reconciliation
    so Explorer and the compact runner reflect the new configuration, retaining
    the last valid view if post-apply refresh fails.

### 21.7 Opt-in watch modes, configurable shortcuts, and contextual execution

The optional Godot 4.7 editor plugin (`addons/gdtest_editor/`, ADR 0029) adds
opt-in watch modes, conflict-safe configurable shortcuts, under-cursor test
execution, and FileSystem dock actions while preserving fail-closed integrity:

- **Opt-in single-owner watch modes (`WatchStateModel`, `WatchController`, `WatchStatusBar`)**:
  - Watch defaults strictly to `Manual` on plugin enable and editor startup; a
    watch process is never started automatically. The preferred opt-in mode
    (`Watch affected` or `Watch all`) is stored locally in Godot's per-project
    layout config, never in `gdtest.json`.
  - At most one `gdtest watch --json --watch-mode affected|full --control-stdin`
    process is owned per active canonical `project_root`. Switching modes,
    changing Explorer scope (`profile`, `directory`, `suite-id`, include/exclude
    `tags`, `tag-match`), starting a manual run, switching projects, or
    disabling the plugin gracefully cancels any retiring watch process via
    `--control-stdin` and immediately disowns its callbacks.
  - Both compact and expanded shells display a `WatchStatusBar` showing the mode
    selector (`Manual`, `Watch affected`, `Watch all`), explicit `Stop` button
    when active, active watch scope, cycle status pill (`Watching · idle`,
    `Cycle #N running`, `Widened within scope`, `Empty change`, `Stale`,
    `Incomplete`, `Watch error`), widening reasons, changed files, and rerun
    counts without ever stealing focus from `ScriptEditor`.
  - Empty affected cycles (`scope: "empty"`, `empty: true`) are explicitly
    rendered as `Empty change` with prior outcomes preserved as prior — never
    implying a full pass or drawing a green pass bar.
  - Watch callbacks validate canonical `project_root`, owned `request_id`,
    strictly increasing 1-based `cycle`, non-decreasing positive `generation`,
    and terminal `completed: true` proof; out-of-order generations or missing
    proofs are rejected fail-closed and surface `Incomplete`.
- **Configurable conflict-safe shortcuts and Tools menu commands (`EditorShortcutsModel`, `ShortcutsDialog`)**:
  - Registers configurable shortcuts persisted locally in `EditorSettings`
    (`gdtest/shortcuts/*`, never modifying `gdtest.json`) and paired Tools menu
    items cleanly unregistered via `remove_tool_menu_item` on disable:
    `Run all tests`, `Run test under cursor`, `Run last selection`,
    `Next failure`, `Toggle watch mode`, `Stop active run`, and `Shortcuts...`.
  - Conflict detection checks every binding against `EditorSettings.get_shortcut_list()`
    and other `gdtest` commands. Conflicting shortcuts never steal global Godot
    editor bindings; they surface a warning count badge and open `ShortcutsDialog`
    with key capture, clear, and one-click reset recovery.
  - `Next failure` cycles deterministically through failing case IDs in
    `TestResultStore` and jumps to their validated project-local source location.
- **Contextual test execution (`CursorTargetResolver`, `CaseChooserDialog`, `FileSystemContextMenu`)**:
  - Under-cursor execution reads the active `ScriptEditor` script and converts
    `CodeEdit.get_caret_line()` (0-based) to a 1-based line, matching strictly
    against proven discovery spans (`metadata.declaration_span` and `location`).
    Unsaved open files prompt via `UnsavedChangesDialog` first; single matches
    execute that exact case ID; shared registration sites (parameterized rows or
    dynamic groups) open `CaseChooserDialog` with per-case and group execution;
    non-test lines and non-test scripts refuse cleanly without guessing.
  - FileSystem context menu actions use Godot 4.7's public
    `EditorContextMenuPlugin` (`CONTEXT_SLOT_FILESYSTEM`, cleanly unregistered on
    disable, never traversing private editor nodes) to offer `Run gdtest File`
    for validated project `.test.gd` files and `Run gdtest Directory` for
    validated project directories (running all descendants recursively).

## 22. Vest migration

`gdtest migrate vest` uses `gdparser` and syntax-aware edits. It must not use
regular expressions to rewrite GDScript.

The migration workflow has check and write modes:

- `--check` reports planned rewrites and unsupported constructs without
  changing files.
- `--write` applies safe rewrites atomically and reports remaining manual work.

Expected mechanical rewrites include:

- `extends VestTest` to `extends GDTest`.
- Supported utility/global names to their gdtest equivalents.
- Configuration and CLI invocation guidance.
- Hook aliases where semantics are unambiguous.

Assertion names that remain compatible should not be rewritten unnecessarily.
Dynamic tests, async tests, and supported focus markers should continue to
work.

Unsupported features such as runtime-generated mocks and benchmarks produce
precise findings with file and source location. Migration must never silently
delete or weaken a test.

The repository must contain representative Vest fixtures and golden migration
tests proving that common suites migrate mechanically.

## 23. Worktree-heavy workflow requirements

The following are release-blocking behaviors:

- Two worktrees with different dirty implementations can run concurrently and
  each observes only its own files.
- No Godot worker crosses a worktree boundary.
- Shared parse/index caches do not leak path-specific results.
- Global worker count remains bounded when many agents invoke gdtest at once.
- Interactive work from one session is not indefinitely starved by another.
- Deleting a worktree cleans up its workers without harming other sessions.
- Different gdtest development builds use separate daemon namespaces.
- Reports use project-relative paths so equivalent tests have stable IDs
  across worktrees.
- A result generated from an obsolete source generation is visibly stale and
  is not cached as current.
- Daemon and cache files never dirty a worktree.

An integration test must create at least two temporary Git worktrees from one
repository, make conflicting changes, run tests concurrently, and assert both
isolation and the global worker bound.

## 24. Security and trust boundary

gdtest runs trusted local project code with the user's permissions. It is not a
sandbox.

Even so:

- Local listeners bind only to local transports/loopback.
- Tokens are cryptographically random and permission-protected.
- Protocol message size and nesting are bounded.
- Paths received over protocols are validated against their session project
  root where appropriate.
- Process termination targets exact recorded child PIDs, never patterns or
  broad process groups without validation.
- Logs must not include authentication tokens or entire environment dumps.

## 25. Observability and diagnostics

The daemon writes structured logs with timestamps, build ID, session ID,
worker ID, generation, run ID, and event type. Logs rotate or are bounded.

`gdtest doctor` checks and reports:

- Project root and configuration.
- gdtest runtime installation/version.
- Godot executable and version.
- Whether a headless worker can start and handshake.
- Import/global-class cache readiness.
- Daemon connection and namespace.
- Worker budget and active sessions.
- Test discovery count.
- Analysis cache directory, entry count, and total bytes.

Errors must be actionable. A startup failure should include the command,
captured Godot diagnostics, project path, and suggested next action without
requiring the user to find daemon logs first.

Timing instrumentation must distinguish at least:

- Client-to-daemon connection.
- Queue wait.
- Worker acquisition/startup.
- Project bootstrap/import.
- Discovery.
- Script load and dynamic definition.
- Hook and case execution.
- Result serialization.
- Reporting.

Expose detailed timings through verbose or JSON output.

## 26. Performance objectives

Performance objectives are measured after the worker is warm and exclude
deliberate sleeps, frame waits, and user test computation.

Initial objectives on a modern development machine:

- Client-to-ready-daemon overhead: median below 5 ms.
- Warm single-file run with a handful of trivial tests: median below 50 ms and
  p95 below 100 ms.
- Passing assertion overhead does not grow diagnostic data or capture stacks.
- Result streaming remains linear in event count.
- Creating many sessions never exceeds the configured global worker bound.
- Idle workers are reclaimed according to configured TTL.

Benchmarks must report distributions and environment information. Until a
stable CI baseline exists, performance objectives should be tracked and
reported rather than enforced with flaky wall-clock unit-test thresholds.

The repository needs synthetic benchmark corpora for:

- 10,000 passing assertions.
- 10,000 cases.
- 1,000 test files.
- Deeply nested dynamic suites.
- Many failures with rich values.
- Concurrent runs across many worktree sessions.

## 27. Testing and quality gates

The repository must have one canonical check script used identically by local
development, pre-commit hooks, and CI. CI must not carry a weaker duplicate of
the local policy.

Commit a `.pre-commit-config.yaml` compatible with `prek run --all-files` (and
standard pre-commit implementations). Hooks may split the canonical checks for
useful failure output, but their commands and configuration must match CI.

### 27.1 Go quality gates

gdtest follows the Go 1.26 linting conventions used by gpm. Commit a
golangci-lint v2 `.golangci.yml` whose baseline is:

```yaml
version: "2"

linters:
  default: standard

formatters:
  enable:
    - gofmt
```

Narrow exclusions are allowed only with a comment explaining the concrete
false positive or test pattern. Do not globally disable a standard linter to
make one finding disappear.

Required Go checks are:

```text
gofmt -l .                    # must print nothing
go mod tidy                   # must leave go.mod/go.sum unchanged
golangci-lint run ./...
go test -race ./...
go vet ./...
go build ./...
```

The race-enabled test suite is mandatory in CI. A non-race test run may be
used for quick iteration but does not replace it.

### 27.2 GDScript quality gates

All committed runtime and valid-fixture GDScript must be formatted and linted
with gdkit. Commit strict `.gdkit/lint.json` and `.gdkit/format.json`
configuration. Because gdkit's defaults exclude `addons/**`, the gdtest config
must explicitly include `addons/gdtest` as a source root **and** replace the
default exclude list with one that does not exclude the shipped addon. A clean
run that selected zero runtime files is a broken quality gate.

The lint configuration must:

- Pin the supported Godot minor used for semantic typing checks; the initial
  configuration targets Godot 4.7.
- Enable every static typing rule: `require-return-type`,
  `require-argument-type`, `require-variable-type`,
  `require-typed-collection`, `require-signal-argument-type`, and
  `require-typed-loop-variable`.
- Enable `inconsistent-return-statements`, `unused-private-member`, and other
  new strict rules through `enable_new_rules: true`.
- Set `missing-docstring` to `class`, `signal`, `func`, `var`, `const`, and
  `enum`, requiring `##` documentation for the public API.
- Keep every enabled rule at error severity unless a temporary adoption ADR
  gives an expiry and removal plan.
- Exclude intentionally invalid parser/protocol fixtures narrowly; never
  exclude the shipped addon tree.

All public runtime signatures, locals, loop variables, signals, and
collections must be statically typed to the extent supported by the configured
Godot version. Suppressions must name one rule at the smallest possible source
location and include an adjacent explanation when the reason is not obvious.

Commit `.gdkit/architecture.json` with classifications that cover the shipped
addon rather than relying on a permissive/default addon classification. At a
minimum it must enforce that:

- The public test API/core does not depend on worker transport or editor code.
- The headless worker does not depend on editor integration.
- Editor/bootstrap code may depend on the public API and client launcher, but
  those layers never depend back on it.
- Dependency cycles between runtime components fail CI.

Commit UID sidecars for shipped GDScript. Fixture projects may have their own
explicit UID policy, but excluding the runtime from `gdkit uid check` is not
allowed.

Required GDScript checks are:

```text
gdkit lint check --minimum-version 0.10.0 .
gdkit format check --minimum-version 0.10.0 --diff .
gdkit arch check --minimum-version 0.10.0 .
gdkit uid check --minimum-version 0.10.0 .
```

The minimum version may be raised deliberately but not removed. Exit `1`
means source findings; exit `2` means the tool/configuration/I/O setup is
broken and must not be described as a lint failure.

Developers may use `gdkit format write .` to apply canonical formatting, but
must review the diff. CI always uses the non-writing check. GDScript emitted or
copied by packaging and generation tests must be checked against the same lint
and format configuration as handwritten runtime code.

### 27.3 Release-package quality gates

Required release-package checks:

```text
scripts/package-addon <version>
scripts/test-package-addon <version>
```

These scripts invoke `gpm package` through the staged trees described in
section 10 (both `gdtest` and the optional `gdtest_editor` companion). They are
part of the release contract, not optional examples. `scripts/test-package-addon`
must verify CLI-only installs (zero `gdtest_editor` files), clean companion
installs with unrelated addons preserved, repeat-install idempotency, lockfile
parity across `--host-only` and `--all-platforms`, fail-closed runtime and CLI
version mismatches, disabled-plugin CLI independence, and a full end-to-end
Godot 4.7 editor workflow against the packaged addons whenever `godot` is on
`PATH`.

Tests should use temporary project/worktree directories and fake worker
transports where possible. End-to-end tests requiring Godot must be clearly
identified and skip with an explicit reason when no compatible Godot binary is
configured.

Required coverage areas include:

- Strict config parsing and precedence.
- Daemon auto-start, locking, and build namespaces.
- Client reconnect and cancellation.
- Fair bounded scheduling.
- Session and generation transitions.
- Worker handshake and protocol rejection.
- Worker crash and timeout behavior.
- Event folding and deterministic reporting.
- Static and dynamic discovery.
- Async tests and hooks.
- Failure-only diagnostics.
- Fresh-checkout bootstrap.
- Cache atomicity and corruption recovery.
- Vest migration goldens.
- Multi-worktree isolation.

Protocol fixtures should be language-neutral JSONL files so the Go and
GDScript implementations can each be tested against the same examples.

## 28. Delivery milestones

The implementation should proceed in vertical slices. Each milestone must be
usable and tested before expanding scope.

### Milestone 1: foreground vertical slice

- Initialize the Go module and command.
- Add the canonical check script, golangci-lint v2 configuration, strict gdkit
  lint/format/architecture configuration, UID policy, and CI quality gates
  before the runtime grows.
- Author the minimal GDScript runtime at `addons/gdtest` and support standalone
  development installation.
- Implement `GDTest`, method discovery, core assertions, and hooks.
- Launch one foreground Godot worker.
- Complete a versioned handshake.
- Run one test file and stream events.
- Provide terminal and JSONL reporters.
- Add end-to-end fixtures and timing output.

### Milestone 2: persistent daemon

- Add daemon namespace, locking, auto-start, and local client protocol.
- Keep one session worker warm.
- Implement `warm`, `status`, `stop`, and `doctor` basics.
- Add cancellation, crash handling, and logs.
- Demonstrate repeated warm runs meeting the intended latency class.

### Milestone 3: worktrees and global scheduler

- Add repository/worktree identity.
- Host multiple isolated sessions.
- Add global worker limits, fair queuing, idle eviction, and recycling.
- Add multi-worktree concurrency integration tests.
- Add development-build daemon isolation.

### Milestone 4: incremental discovery and generations

- Integrate `gdparser` static discovery.
- Add stable test manifests and source locations.
- Add file watching, reconciliation, generations, stale-result handling, and
  safe reload versus replacement.
- Cache parse and discovery artifacts by content.

### Milestone 5: selection and migration

- Add complete selector behavior.
- Add conservative dependency graph and `--affected`.
- Add `migrate vest --check/--write` with golden fixtures.
- Document unsupported Vest features clearly.

### Milestone 6: hardening

- Add bootstrap behavior for clean CI checkouts.
- Add cross-compilation, staged gpm packaging, reproducibility verification,
  scratch-project installation tests, and GitHub release automation.
- Ensure gpm can atomically add gdtest with `platforms = []`; contribute the
  minimal gpm host-tool/platform-override enhancement if the installed gpm
  release still lacks it.
- Verify a gpm-installed host binary and runtime complete a version-matched
  worker handshake without any separately installed gdtest executable.
- Expand value serialization and diagnostics.
- Add synthetic performance corpora and profiling.
- Harden cache concurrency/corruption handling.
- Validate supported platforms and Godot versions.
- Write user and contributor documentation.

## 29. Acceptance criteria

The specification is implemented when all of the following are true:

1. A fresh conventional Godot project can add a versioned gdtest GitHub release
   with gpm and then execute a passing and failing `.test.gd` file using the
   project-local installed host executable, with no separate gdtest install.
2. A second run reuses a warm worker and avoids Godot process startup on the
   critical path.
3. Results stream case by case and total serialization work is linear.
4. Concurrent runs in two conflicting worktrees observe the correct source in
   each worktree.
5. The configured global worker bound is never exceeded during a many-client
   stress test.
6. Source changes create a new generation; obsolete results are marked stale.
7. Worker crash, cancellation, missing Godot, parse failure, and protocol
   mismatch all produce distinct actionable errors.
8. Passing assertions do not capture stacks or construct rich diagnostic
   payloads.
9. Common Vest fixtures migrate mechanically and unsupported constructs are
   reported without destructive edits.
10. All required Go quality gates and the configured Godot end-to-end suite
    pass.
11. No normal command creates tracked or unignored mutable state in a consumer
    worktree beyond files intentionally managed by gpm or explicit standalone
    `gdtest init` installation/configuration. gdtest never hand-edits
    `addons.lock` or `.gpm-state.toml`.
12. The backend-neutral plan/event boundary is covered by tests and can accept
    a future non-Godot executor without changing reporters or test IDs.
13. `gpm package` produces a mandatory binary-free core and the documented host
    slices reproducibly; host-only and all-platform scratch installs succeed,
    and a repeated install leaves the scratch worktree clean.
14. A project whose `[project].platforms` includes mobile or web targets can add
    gdtest through the documented single gpm command; the resulting gdtest
    entry has `platforms = []` and the current host executable is installed.
15. The canonical local and CI check runs golangci-lint, race tests, vet, build,
    strict gdkit lint, gdkit format check, gdkit architecture checks, and UID
    checks over the actual shipped source; a deliberately malformed runtime
    fixture proves each relevant gate is capable of failing.

## 30. Autonomous implementation decision policy

This document intentionally leaves ordinary engineering choices to the
implementing agent. The agent should proceed without asking for direction when
a decision can be made within these rules:

1. Prefer correctness and isolation over an optimization that cannot be
   verified.
2. Prefer the simplest design that satisfies the current milestone and keeps
   the specified boundaries intact.
3. Do not build speculative abstractions beyond the Godot executor, but do not
   couple reporters, test IDs, or scheduling to Godot objects.
4. Use content identity for reusable analysis and canonical path identity for
   live worktree state.
5. Treat unknown dynamic behavior conservatively: run more tests, replace a
   worker, or decline to cache rather than risk a false result.
6. Add a focused test for every concurrency, lifecycle, or protocol bug.
7. Record material deviations or irreversible architectural decisions in a
   short ADR under `docs/adr/` and continue unless the deviation contradicts a
   product goal.
8. Keep protocols versioned from their first implementation.
9. Preserve user source on migration or initialization conflicts; report the
   conflict instead of overwriting it.
10. Measure before moving hot paths into native code or adding protocol
    complexity.

The agent should request human input only when the choice would change the
public test API, weaken worktree isolation, introduce a new trust/security
boundary, or materially contradict a goal or non-goal in this specification.

