# ADR 0018: Named selection profiles in project configuration

- Status: accepted
- Date: 2026-12-14

## Context

`gdtest` supports rich test selection across directories, globs, exact case IDs,
display and machine suite selectors (`--suite`, `--suite-id`), substring name
filters (`--name`), effective tag filters (`--tag`, `--exclude-tag`,
`--tag-match`), affected-file dependency graphs (`--affected`), and focus policy
(`--only`). Without a project-level way to name and store common selections,
teams must duplicate long selector invocations across pre-commit scripts, CI
jobs, and Godot editor workflows.

Several constraints govern the design:

1. Project configuration (`gdtest.json`) is strict and declarative. Profiles must
   contain only selection fields—never shell commands, arbitrary CLI argument
   strings, nested profile references, or an implicit default profile.
2. Go's `encoding/json` silently accepts duplicate object keys (keeping the last
   value) and matches struct field tags case-insensitively even under
   `DisallowUnknownFields()`, which violates the fail-closed configuration
   contract.
3. Passing additional CLI selectors alongside `--profile <name>` must never
   broaden a saved profile (for example, adding a sibling directory to a
   directory-scoped profile cannot pull in tests outside the profile).
4. Editor integrations need a deterministic, path-neutral way to enumerate
   profiles (including names containing spaces such as `"Quick checks"` and
   `"Full verification"`) and detect when edits to `gdtest.json` invalidate
   cached selection previews.
5. `internal/config` cannot import `internal/selection` because
   `selection → discovery → projectlayout → config` would create a package
   dependency cycle.

## Decision

Add strict named selection profiles to `gdtest.json`, a `--profile <name>` flag
across `list`, `run`, and `watch`, and a machine-readable `gdtest profiles
[--json]` command.

1. **Shared leaf validation in `internal/model`**:
   - Move pure syntax parsing and validation for positional selectors
     (`ParseSelector`), suite display paths (`ParseSuiteDisplayPath`), machine
     suite IDs (`ParseSuiteID`), and tag match modes (`ParseTagMatchMode`) into
     `internal/model`, alongside `ValidateTag` and the new `ProfileSelection` /
     `ProfilesDocument` types.
   - Both `internal/config` and `internal/selection` delegate to `internal/model`
     so `gdtest.json` profiles and CLI flags share one exact validation
     implementation without introducing a circular dependency.

2. **Strict `profiles` schema and token-level duplicate-key detection**:
   - Extend `config.Project` with optional `Profiles` (`json:"profiles,omitempty"`),
     preserving byte-identical behavior and canonical JSON output for projects
     that omit `profiles` or set `"profiles": {}`.
   - Run a token-level JSON duplicate-key validator (`rejectDuplicateJSONKeys`)
     over `gdtest.json` before decoding so duplicate top-level keys, duplicate
     profile names, and duplicate fields inside any profile or nested object fail
     closed with exit `2` and report the exact offending field path.
   - Decode each profile via exact case-sensitive key matching, rejecting
     unknown or differently cased keys (`command`, `args`, `extends`, `Tags`),
     `null` values, `null` array elements, invalid profile names (empty,
     leading/trailing whitespace, control characters, non-space whitespace, or
     > 128 bytes), invalid descriptions (control characters or > 512 bytes),
     more than 256 profiles, and invalid selector/suite/tag entries.
   - Allow internal ASCII spaces in profile names (`"Quick checks"`,
     `"Full verification"`) and default omitted `tag_match` to `"any"` while
     rejecting explicit empty or invalid `tag_match` values.

3. **Two-layer selection intersection (`Profile ∩ CLI`)**:
   - Extend `selection.CompletedOptions` with an optional `Profile *selection.Layer`
     and `ProfileName string` so `selection.SelectCompleted` compiles profiles
     through the exact same selector, suite, name, and tag predicate code as
     direct CLI invocations.
   - Within each layer, `selectors` union and `suites`/`suite_ids` union. Across
     the profile layer and the CLI layer, every active predicate strictly
     intersects so CLI flags can only narrow a profile.
   - Exclusions from either layer always override inclusions. Focus (`--only`)
     and `--affected` intersect with the already-selected set.
   - Pre-discovery candidate narrowing (`discoveryCandidates`) validates both
     layers' syntax and file-level selectors against the static manifest before
     booting Godot, failing closed immediately on deleted profile selectors or
     disjoint file intersections unless `--allow-empty` is supplied.
   - Unknown `--profile <name>` and explicit empty `--profile ""` always fail
     closed with exit `2` (even with `--allow-empty` or `--affected`), listing
     available profile names when defined.

4. **Machine-readable enumeration (`gdtest profiles [--json]`)**:
   - Add `gdtest profiles [--json] [--project DIR]` outputting sorted exact
     profile names in plain mode or a bounded, versioned `ProfilesDocument`
     (`schema_version: 1`, 4 MiB / depth 32 limits) under `--json`.
   - Each profile entry carries `{name, description?, selection}` with
     normalized `selection` fields (`tag_match` always explicit) and a
     path-neutral `config_fingerprint` computed from the canonical project-only
     configuration (excluding user-local `godot` overrides).
   - Configuration errors emit `status: "error"`, `profiles: []`, and scrubbed
     `diagnostics` on `stdout` with exit `2`.

5. **Preview invalidation and daemon session stability**:
   - Exclude `Profiles` from `resolveSessionID` because Godot workers do not
     depend on profile definitions. Editing `gdtest.json` therefore keeps the
     same daemon session, avoids orphaned sessions, and allows `sourcewatch`
     (which already tracks `gdtest.json`) to monotonically advance the session
     `generation` and automatically retrigger `gdtest watch --profile <name>`.
   - Under `gdtest list --json --profile <name>`, derive `content_fingerprint`
     from `SHA-256("list-profile-v1\x00" + staticFingerprint + "\x00" + profileFingerprint)`
     so editing the selected profile invalidates stale previews in both daemon
     and `--no-daemon` modes while keeping no-profile `list --json`
     fingerprints and cross-worktree path neutrality unchanged.

## Consequences

- Teams and editor plugins can define profiles once in `gdtest.json`, enumerate
  them deterministically with `gdtest profiles --json`, and preview, run, or
  watch identical ordered case IDs via `--profile <name>` across daemon and
  foreground execution.
- Adding directories, suites, names, or tags on the CLI strictly narrows the
  selected profile, eliminating accidental broadening in CI and local workflows.
- Duplicate JSON keys, unknown fields, unknown profiles, deleted suites, and
  empty intersections fail closed with actionable diagnostics and recover
  idempotently once corrected.
