# ADR 0019: Effective configuration inspection, validation, and atomic patching

- Status: accepted
- Date: 2026-12-14

## Context

`gdtest` resolves effective test-run configuration across four layers: built-in
defaults, user-level `~/.config/gdtest/config.json`, project-level
`gdtest.json`, and explicit run-invocation flags (`--godot`, `--jobs`, `--only`,
`--partition`). Previously, this resolution existed only inside `internal/app`
at run time:

1. An editor or tool could not ask which effective value won for each setting,
   whether a zero value such as `jobs: 0` came from built-in defaults, an
   explicit override in `gdtest.json`, or `--jobs 0` on the CLI, or which legal
   enums and bounds govern each setting without duplicating Go validation logic.
2. Unsaved edits to `gdtest.json` could not be validated against the exact Go
   strict loader before saving, and Go's `encoding/json` struct decoder silently
   folded top-level and nested key casing (such as `"Jobs"` or `"Policy"`) and
   ignored `null` values on several fields.
3. Rewriting `gdtest.json` by round-tripping through `config.Project` would
   rewrite unrelated settings, inject omitted optional defaults into `profiles`
   and `test_doubles`, and risk clobbering concurrent edits or following
   symbolic links.

## Decision

Add a bounded, versioned (`schema_version: 1`) `gdtest config` command family
(`show`, `validate`, `apply`), backed by strict exact-case decoding and
lossless atomic patching in `internal/config` and backend-neutral schemas in
`internal/model`.

1. **Exact case-sensitive strict decoding with key-presence tracking**:
   - Replace struct-based top-level decoding in `internal/config` with
     `DecodeProjectBytes` and `decodeUserBytes`, enforcing a 1 MiB input bound,
     token-level duplicate-key rejection (`rejectDuplicateJSONKeys`), exact
     case-sensitive field matching across top-level keys, `leak_check`,
     `test_doubles`, `profiles`, and user `config.json`, plus explicit rejection
     of `null` values, `null` array elements, and non-integer numbers for
     integer fields.
   - Record exact key presence (including `leak_check.policy` and
     `leak_check.ignore` separately from `leak_check`) and raw top-level
     `json.RawMessage` slices so provenance distinguishes omitted defaults from
     explicit zero/default values (such as `"jobs": 0` or
     `"leak_check": {"policy": "fail"}`).
   - Attach structured `*FieldError`, `*RevisionMismatchError`,
     `*UnsafeTargetError`, and `*IOError` types so machine diagnostics publish
     accurate `code` and `field` values without leaking worktree or home paths.

2. **Single shared precedence pipeline with `gdtest run`**:
   - Extract `config.ValidateInvocationOverrides` and
     `config.ApplyInvocationOverrides` for the exact run-invocation flags that
     modify effective project configuration (`--godot`, `--jobs` tracked via
     flag-changed semantics, `--only`, and `--partition`), and call them from
     both `runTests` and `gdtest config show`.
   - Keep run-only CLI flags (`--affected`, `--json`, `--no-daemon`,
     `--isolation`, `--fail-on-*`, etc.) strictly excluded from `gdtest.json`
     and patches, and keep user-level `config.json` strictly read-only.

3. **Content-revision optimistic concurrency and lossless patching**:
   - Identify the on-disk state of `gdtest.json` by `exists` and a path-neutral
     `revision`: either the literal `"absent"` when no file exists, or the
     lowercase SHA-256 hex digest of the exact file bytes.
   - Express edits as explicit project-only patches (`{expected_revision?, set?,
     reset?}`) accepting only legal `gdtest.json` keys plus `leak_check.policy`
     and `leak_check.ignore`.
   - Apply patches onto the validated raw top-level `map[string]json.RawMessage`
     so untouched keys (`profiles`, `test_doubles`, `linked_roots`, etc.) are
     preserved verbatim via `json.Indent` without injecting omitted optional
     defaults.
   - Format patched output canonically as deterministic 2-space indented JSON
     with a trailing newline and canonical top-level key order, then re-validate
     the complete formatted bytes through `DecodeProjectBytes` before returning
     a preview or writing to disk.

4. **New-file, reset, idempotency, and fail-closed write semantics**:
   - `gdtest config apply --dry-run` validates and previews `project_json`,
     `next_revision`, `effective`, `sources`, `project_overrides`, and
     `profiles` with zero filesystem mutations; `expected_revision` is optional
     on dry-run (validated if supplied) and required on apply.
   - Creating a new `gdtest.json` from `"absent"` with at least one set key
     writes with mode `0644`. Resetting absent keys when `gdtest.json` does not
     exist is a clean no-op that does not create a spurious file. Resetting the
     last key of an existing `gdtest.json` writes `{}\n` (preserving existing
     file mode) rather than deleting a potentially tracked file. Reapplying a
     patch whose formatted result already matches on-disk bytes succeeds with
     `applied: true, changed: false` and performs no write.
   - All reads and writes inspect `gdtest.json` via `os.Lstat`, failing closed
     on symbolic links, directories, FIFOs, and non-regular files
     (`config.unsafe_target`), unreadable originals (`config.read_failed`), and
     invalid existing JSON (`config.invalid`) without ever replacing the file
     with defaults.
   - Writes stage into a same-directory temporary file, apply permissions and
     `Sync()`, re-verify `os.Lstat` and exact content revision immediately
     before atomic `Rename`, and remove the temporary file on any error
     (`config.revision_mismatch` or `config.write_failed`), leaving original
     bytes untouched and leaving no lockfiles in the project worktree.

## Consequences

- Editors and automation can render effective settings, provenance badges,
  legal enum dropdowns, and live validation errors directly from
  `gdtest config show --json` and `gdtest config validate --json` without
  duplicating Go rules or exposing filesystem paths or environment variables.
- Real `gdtest run` invocations and `gdtest config show` share one exact
  precedence implementation, guaranteeing parity for default, user, project,
  and invocation layers including explicit `jobs=0`.
- Concurrent edits, malformed patches, invalid timeouts, unsafe targets, and
  filesystem errors fail closed with actionable diagnostics and preserve the
  last valid `gdtest.json` bytes across retries.
