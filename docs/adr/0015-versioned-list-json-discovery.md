# ADR 0015: Versioned JSON discovery output for `gdtest list --json`

- Status: accepted
- Date: 2026-12-14

## Context

`gdtest list` prints one stable case ID per line. Editors, IDEs, and automation
cannot reliably recover root suite names, nested dynamic suite hierarchy, display
names, method names, parameter labels, focus markers, source coordinates, or
structured parse and registration diagnostics from those strings.

## Decision

Add an opt-in, bounded, versioned JSON format to `gdtest list` via `--json`
while preserving plain `gdtest list` output byte for byte.

1. **Single versioned document (`schema_version: 1`)**:
   - `gdtest list --json` writes exactly one compact JSON document terminated by
     a newline to `stdout`, with HTML escaping disabled.
   - `status` is `"ok"` for a valid executable discovery result (including
     allowed empty selections) or `"error"` when configuration, selection,
     parsing, static contract validation, dynamic registration, or worker
     execution fails.
   - `files` is always a JSON array (`[]` when empty, never `null`). On
     `"error"`, `files` is always `[]`: an executable partial tree is never
     published alongside diagnostics.
   - Consumers decode strictly with unknown-field rejection and reject any
     unsupported `schema_version`.

2. **Projection of the engine-completed selection**:
   - `gdtest list --json` projects the same selected `DiscoveryManifest` as
     plain `gdtest list`, without executing test bodies or lifecycle hooks.
   - Static method declarations are enriched with 1-based column and half-open
     end coordinates from static `gdparser` metadata when the line matches.
   - Each file carries its project-relative `path`, implicit root `suite`
     (`name` and available `location`), and ordered `cases`.
   - Each case carries `id`, `name`, optional `method_name`, optional
     `parameter_name`, optional `is_only`, available `location`, and ordered
     enclosing nested `suites` (outermost to innermost, each with `id`, `name`,
     optional `is_only`, and available `location`).

3. **1-based location units and unavailable coordinates**:
   - `line`, `column`, `end_line`, and `end_column` are 1-based. When present,
     `[line:column, end_line:end_column)` forms a half-open token span matching
     `gdparser`.
   - Unavailable coordinates are omitted rather than invented: a Godot `-1` or
     missing line omits `line` (and `column`/`end_*`) while keeping `file` when
     known; an unknown file omits `location` altogether. Zero or negative
     coordinates are rejected by the decoder.

4. **Stream separation, sanitization, and bounds**:
   - Operational warnings (such as unfollowed directory links) remain on
     `stderr` so `stdout` contains only the valid JSON document.
   - Error invocations emit the structured `"status": "error"` JSON document on
     `stdout` and exit `2`.
   - Project root and worktree paths are scrubbed from diagnostic messages and
     never appear in file paths or locations.
   - Output is bounded: `ListMaxDocumentBytes = 16 MiB`,
     `ListMaxJSONNesting = 64`, `ListMaxDiagnostics = 1024`,
     `ListMaxDiagnosticMessageBytes = 8 KiB`, and `ListMaxSuiteDepth = 64`.

5. **Forward-compatible optional metadata**:
   - `ListDocument`, `ListFile`, `ListRootSuite`, `ListSuite`, and `ListCase`
     each include an optional `metadata` JSON object (`omitempty`) so future
     optional attributes (such as tags) can extend discovery without breaking
     strict v1 decoders.

## Consequences

- Editors can populate test explorers, navigate to source locations, and render
  parse or registration diagnostics directly from `gdtest list --json`.
- Plain `gdtest list` and `gdtest list --json` always agree on case IDs and
  order in cold and warm daemon and foreground modes.
- No GDScript runtime or worker protocol version bump is required because
  `DiscoveryManifest` and static `gdparser` metadata already supply all needed
  fields.
- Language-neutral golden fixtures live under `fixtures/list/` (`success.json`,
  `empty.json`, `error.json`) and are verified by the strict decoder.
