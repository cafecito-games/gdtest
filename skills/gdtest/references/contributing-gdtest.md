# Contributing to `gdtest` (Framework Source Checkout Only)

> **Scope Warning:** Use this reference **only** when working inside the `gdtest` framework repository itself (identified by `cmd/gdtest/` and `scripts/check` at the repo root). **Never** direct game developers in consuming Godot projects to run `scripts/check`, `go test`, `scripts/test-editor`, or packaging scripts.

## 1. Prerequisites and Running from Source

Required toolchain in the `gdtest` checkout:

- Go 1.26
- Godot 4.7 on `PATH` (for real-engine integration and editor harness tests)
- `gdkit` >= 0.10.0
- `golangci-lint` v2
- `gpm` >= 0.6.0 (for addon packaging verification)

Run the CLI directly from source:

```sh
go run ./cmd/gdtest version
go run ./cmd/gdtest run --project <target-project> --no-daemon
```

## 2. Targeted Contributor Checks

Choose the tightest relevant test scope while iterating, then run the full canonical gate before handoff:

```sh
# Fast unit/service/protocol Go tests with race detector
go test -race ./internal/service
go test -race -run TestName ./internal/app

# Real-engine Godot integration tests (requires `godot` 4.7 on PATH!)
go test -race ./internal/integration

# Godot editor plugin harness (requires `godot` 4.7 on PATH!)
scripts/test-editor

# Strict GDScript lint, format, architecture, and UID checks
gdkit lint check --minimum-version 0.10.0 .
gdkit format check --minimum-version 0.10.0 --diff .
gdkit arch check --minimum-version 0.10.0 .
gdkit uid check --minimum-version 0.10.0 .

# Offline skill packaging validation
scripts/validate-skill

# Prove gdkit gates reject deliberately malformed runtime copies
scripts/test-quality-gates
```

### Missing-Engine Honesty Rule

Tests in `*_godot_test.go` and `internal/integration` skip themselves when `godot` is not on `PATH`, and `scripts/check` only invokes `scripts/test-editor` when `command -v godot` succeeds.

- Always check `command -v godot` (or inspect `go test -v` skip lines) before reporting results.
- If `godot` is missing from `PATH`, explicitly report that **real-engine Godot tests and `scripts/test-editor` were skipped** — never summarize `go test -race ./...` as full end-to-end engine verification when Godot was unavailable.

## 3. Canonical Full Gate

Before finishing framework changes, run the exact gate used by pre-commit and CI:

```sh
scripts/check
```

`scripts/check` verifies:

1. `gofmt` cleanliness
2. `go mod tidy` no-op check
3. `golangci-lint run ./...`
4. `GDTEST_CHECK_RUNS_EDITOR_HARNESS=1 go test -race ./...`
5. `go vet ./...` and `go build ./...`
6. `go run ./cmd/gdtest generate doubles --check --project examples/basic`
7. `gdkit lint/format/arch/uid check --minimum-version 0.10.0 .`
8. `scripts/test-quality-gates`
9. `scripts/validate-skill`
10. `scripts/test-editor` (when `godot` is on `PATH`)

## 4. Opt-In Performance and Release Packaging

- **Performance corpora** (opt-in; never assert flaky wall-clock thresholds):
  ```sh
  GDTEST_RUN_PERFORMANCE=1 go test -v ./...
  scripts/benchmark
  scripts/profile [output-directory]
  ```
- **Reproducible addon packaging** (packages and verifies both the core `gdtest` addon and the optional `gdtest_editor` companion via `packaging/gpm-editor-package.toml`, proving CLI-only isolation and version-matched companion installs; never run bare root-level `gpm package`):
  ```sh
  scripts/package-addon <version>
  scripts/test-package-addon <version>
  ```

## 5. Key Framework Invariants

- **Authoritative specifications**: `api-spec.md` governs user-facing GDScript behavior; `spec.md` governs Go/daemon/worker architecture.
- **Backend-neutral boundary**: `internal/model` (`TestPlan`, `Event`, `DiscoveryManifest`) must contain no Godot objects, callables, or absolute worktree paths.
- **Never mix identities**: reusable caches (`internal/cache`, `index`, `dynamic`) key on *content identity*; live sessions and workers key on *canonical path identity* (`internal/project`).
- **Isolate test home/cache**: any Go test that can reach `os.UserCacheDir()` or `os.UserConfigDir()` must isolate via `internal/testhome`.
- **Dual wire protocols**: changing client↔daemon (`daemon.ProtocolVersion`) or daemon↔worker (`protocol.Version`, mirrored in `addons/gdtest/protocol.gd` and `addons/gdtest/version.gd`) requires updating both sides, version constants, and `fixtures/protocol/*.jsonl`.
- **GDScript architecture layers**: `.gdkit/architecture.json` enforces strict layering across `addons/gdtest/` and `addons/gdtest_editor/` with `unclassified: "error"`. Any new runtime or editor script needs a classification entry and `.uid` sidecar.
- **Vest migrator freeze**: `internal/migrate` is feature-frozen (bug fixes with regression coverage only; document new gdtest APIs in `api-spec.md` and manual recipes in `docs/vest-migration.md`).

## 6. Further Reading

- [Contributing Guide](https://github.com/cafecito-games/gdtest/blob/main/CONTRIBUTING.md)
- [Godot Editor Plugin Guide](https://github.com/cafecito-games/gdtest/blob/main/docs/editor-plugin.md)
- [Architecture Specification](https://github.com/cafecito-games/gdtest/blob/main/spec.md)
- [Public API Specification](https://github.com/cafecito-games/gdtest/blob/main/api-spec.md)
