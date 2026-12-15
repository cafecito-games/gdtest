# ADR 0030: Optional `gdtest_editor` companion packaging, 3-way version lock, and packaged E2E verification

- Status: accepted
- Date: 2026-12-15

## Context

Milestone 2 (`#50`–`#57`) built the optional Godot 4.7 testing workspace in `addons/gdtest_editor/` while keeping `addons/gdtest/` 100% free of editor UI, icons, and scenes. Before declaring Milestone 2 complete (`#58`), `addons/gdtest_editor` needs a reproducible distribution path consistent with `gpm` ownership and deterministic builds, without breaking CLI-only projects or overwriting `gdtest`'s release index.

Three constraints govern the packaging contract:

1. **CLI-only independence:** Projects that install only `gdtest` (`addons/gdtest/`) must never receive, stage, or load any file from `addons/gdtest_editor/`.
2. **Flat GitHub Release asset publishing:** `.github/workflows/release.yml` publishes one atomic release asset set from `dist/*`. `gpm-index.toml` at the top level of a GitHub release is reserved for the primary `gdtest` sliced package (`source = "github-release"`), so shipping a second package in the same release must not overwrite `gpm-index.toml` or collide with `gdtest`'s archive names.
3. **Fail-closed 3-way version compatibility:** Previously, `RuntimeProbe` checked `WORKER_PROTOCOL_VERSION` (v6) and `CliLocator` checked CLI version against the detected runtime product version, but a release-version mismatch between `gdtest_editor` and `gdtest` with the same protocol version could go undetected until an incompatible flag or JSONL field failed mid-run.

## Decision

### 1. Separate pure-GDScript companion package (`packaging/gpm-editor-package.toml`)

- Commit `packaging/gpm-editor-package.toml` beside `packaging/gpm-package.toml` (outside the repository root so bare `gpm package` continues to fail loudly):
  ```toml
  [package]
  name = "gdtest_editor"
  addon_path = "addons/gdtest_editor"
  version = "0.0.0"
  ```
- Extend `scripts/package-addon <version> [--out DIR]` to stage `addons/gdtest` and `addons/gdtest_editor` in two isolated temporary staging trees, package each **twice** with `gpm package --version <version>`, and verify byte-for-byte identity on every archive and index:
  - Primary runtime + host slices: `gpm-index.toml`, `gdtest-<version>-core.zip`, and `gdtest-<version>-{macos,linux}.{arm64,x86_64}.zip`.
  - Optional editor companion: `gdtest_editor-<version>-core.zip` and `gdtest_editor-gpm-index.toml` (copied from the editor staging run's `gpm-index.toml` so `gdtest`'s `gpm-index.toml` is never overwritten).
- Enforce fail-closed archive hygiene in `scripts/package-addon`:
  - `gdtest-<version>-core.zip` rejects host binaries, Go/build sources, and any `gdtest_editor` or `plugin.cfg`/`plugin.gd` files.
  - `gdtest_editor-<version>-core.zip` rejects host binaries, `bin/`, Go/build sources, and any `addons/gdtest/` runtime files, and verifies an exact file-list match against committed `addons/gdtest_editor/` plus `LICENSE`.
- Consumers install `gdtest_editor` optionally from the same GitHub release via either:
  - One-command plain archive add: `gpm add --name gdtest_editor --source archive --url https://github.com/cafecito-games/gdtest/releases/download/v<ver>/gdtest_editor-<ver>-core.zip --version v<ver>`, or
  - Explicit indexed archive entry in `addons.toml` referencing `index = ".../gdtest_editor-gpm-index.toml"` with `platforms = []`.
- `.github/workflows/release.yml` requires no structural change because `dist/*` already uploads all eight flat release assets atomically.

### 2. Exact 3-way release version injection and fail-closed enforcement

- Add `const EDITOR_PRODUCT_VERSION: String = "0.0.0-dev"` and `expected_product_version` to `addons/gdtest_editor/runtime_probe.gd`, exposed via `EditorViewModel.runtime_expected_product_version` and rendered in `SetupGuidancePanel`.
- `scripts/package-addon` injects the exact release `<version>` into all four release metadata locations:
  1. Go binary `-ldflags -X github.com/cafecito-games/gdtest/internal/version.Product=<version>`
  2. Staged `addons/gdtest/version.gd` (`PRODUCT_VERSION`)
  3. Staged `addons/gdtest_editor/plugin.cfg` (`version`)
  4. Staged `addons/gdtest_editor/runtime_probe.gd` (`EDITOR_PRODUCT_VERSION`)
- `RuntimeProbe.inspect()` validates both `WORKER_PROTOCOL_VERSION` and exact `PRODUCT_VERSION == EDITOR_PRODUCT_VERSION`, failing closed to `Status.INCOMPATIBLE_RUNTIME` with actionable `gpm` / `gdtest init` repair guidance when mismatched.
- `plugin.gd` passes `runtime_expected_product_version` into `CliBridge.probe_cli(...)` so a CLI executable mismatch also fails closed with `version_mismatch` and actionable retry guidance while keeping the Godot editor usable.

### 3. Packaged-install and end-to-end Godot 4.7 verification (`scripts/test-package-addon`)

- Extend `scripts/test-package-addon <version>` (run in CI's `package` job with Godot 4.7 and `gpm`) to prove against disposable projects served over a local HTTP package server:
  1. CLI-only installs (`--host-only`, default `platforms = []`, `--all-platforms`) contain zero `addons/gdtest_editor` files.
  2. Companion installs (`gdtest` + `gdtest_editor` via both indexed `addons.toml` and `gpm add --source archive`) materialize exact archive trees, leave unrelated addons (`addons/unrelated_addon/`) byte-for-byte untouched, produce byte-identical `addons.lock` across `--host-only` and `--all-platforms`, and stay clean on repeat `gpm install`.
  3. Disabling `gdtest_editor` in `project.godot` keeps packaged CLI runs working cleanly.
  4. Runtime (`9.9.9` vs `<version>`) and CLI (`9.9.9` vs `<version>`) version mismatches fail closed with actionable repair instructions and zero editor errors or leaks.
  5. A representative disposable Godot 4.7 project (nested suites, duplicate suite display names across files, static + dynamic tags, deliberate failing diff `10` vs `13`, parameterized rows, named profiles, and benchmarks) installed purely through `gpm` runs the complete packaged editor workflow end to end without `GDTEST_EDITOR_BIN`: packaged `project_bin` auto-discovery, `1.0x`/`1.5x`/`2.0x` scale transitions, Explorer directory+suite+tag preview and run, fail-closed source navigation, disk fix + `Rerun failed`, Summary 2-run history, Watch affected save cycle + clean Stop, Benchmark baseline save + compare, Settings edit/Apply/Reset override, and clean idle exit with zero script errors or ObjectDB leaks.

## Consequences

- CLI-only projects keep the exact same install command, archive set, and headless footprint.
- Optional editor users install `gdtest_editor` through `gpm` with checksum-pinned locks and exact version enforcement across editor plugin, GDScript runtime, and host CLI binary.
- Every CI run and release cut proves byte-reproducibility and the full packaged Godot 4.7 editor workflow automatically before assets can be published.
