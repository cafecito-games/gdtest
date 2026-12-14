# ADR 0017: Test tags and hierarchical inheritance

- Status: accepted
- Date: 2026-12-14

## Context

Test authors need cross-cutting groups such as `smoke`, `unit`, `combat/melee`,
or `gpu:vulkan` that span multiple test files, nested dynamic suites, static
`test_*` methods, and generated parameter rows (`<test>__cases` and
`test_each`). Previously, neither the GDScript registration API nor the
backend-neutral discovery models (`FilePlan`, `CasePlan`, `DiscoveryFile`,
`DiscoverySuite`, `DiscoveryCase`, `ListDocument`) had a typed tag contract.

Two constraints govern the design:

1. Godot 4.7 rejects invented `@annotations` at script compile time, so static
   declarations must use valid GDScript syntax that static discovery can parse
   without running the engine.
2. Existing positional call sites for `define`, `define_only`, `test`,
   `test_only`, `test_each`, and `test_each_only`, as well as existing stable
   test IDs and untagged `gdtest list --json` output, must remain unchanged.

## Decision

Introduce a typed, fail-closed tag contract spanning static `# @tags:` comment
directives, optional trailing `tags: Array[String] = []` arguments on all
dynamic registration helpers, read-only `tags` metadata on `GDTestSuiteInfo`
and `GDTestCaseInfo`, versioned protocol/cache schemas, and `gdtest list --json`.

1. **Canonical tag token grammar and bounds**:
   - Every tag must match `^[a-z0-9](?:[a-z0-9._:/-]*[a-z0-9])?$` (lowercase
     ASCII letters and digits, with optional internal `-`, `_`, `.`, `/`, `:`
     separators; no leading/trailing separators, whitespace, control bytes, or
     non-ASCII characters).
   - Uppercase letters are rejected fail-closed rather than silently folded, so
     source declarations, manifests, and future tag filters never alias
     ambiguously.
   - Each tag is bounded to 64 bytes (`MaxTagLength = 64`), and each scope is
     bounded to 64 effective tags (`MaxTagsPerScope = 64`).
   - Duplicate tags within a single declaration (one `# @tags:` target or one
     dynamic `tags` array) fail closed as discovery errors.

2. **Static `# @tags:` comment directives**:
   - Static discovery inspects parsed `gdparser` `*ast.Comment` nodes rather
     than raw text, so comment-like strings inside single-quoted,
     double-quoted, or multiline string literals and unrelated comments are
     ignored.
   - Syntax: `# @tags: tag1, tag2` using single-`#` comments (documentation
     `## @tags:` comments, missing colons, empty lists, trailing/empty commas,
     and invalid tokens fail closed with source-located `discovery.static`
     diagnostics).
   - Placement: a top-level `# @tags:` comment must appear in a contiguous
     comment/annotation block (zero blank lines) immediately preceding either:
     - a top-level `class_name` or `extends` directive (file default tags), or
     - a top-level executable `test_*` method (excluding reserved `__cases` and
       `__timeout` providers and bare `test_`).
   - Multiple adjacent `# @tags:` lines on the same target merge in source
     order (rejecting duplicate local tags).
   - Any detached, trailing same-line, body-nested, inner-class, collection,
     parameter, end-of-file, or non-target `# @tags:` comment in a `GDTest`
     descendant fails closed with a source-located discovery error (exit `2`).
   - Non-`GDTest` game scripts are not subject to test-contract validation.

3. **Dynamic registration helpers and `Array[String]` typing**:
   - All six dynamic registration methods on `GDTest` accept an optional
     trailing `tags: Array[String] = []` parameter (and the `*_only`
     convenience variants accept `timeout_seconds: float = 0.0, tags: Array[String] = []`):
     - `define(name, callback, is_only = false, timeout_seconds = 0.0, tags = [])`
     - `define_only(name, callback, timeout_seconds = 0.0, tags = [])`
     - `test(description, callback, is_only = false, timeout_seconds = 0.0, tags = [])`
     - `test_only(description, callback, timeout_seconds = 0.0, tags = [])`
     - `test_each(description, cases, callback, is_only = false, timeout_seconds = 0.0, tags = [])`
     - `test_each_only(description, cases, callback, timeout_seconds = 0.0, tags = [])`
   - `Array[String]` is chosen over `PackedStringArray` because Godot 4.7
     rejects non-string array literal elements (such as `["smoke", 123]`) at
     compile time for `Array[String]` while `PackedStringArray` silently
     stringifies integers, `Array[String]` passes strict `unsafe_call_argument=2`
     checks with array literals `["smoke"]`, and `Array[String]` compares equal
     to array literals directly in `expect_equal(case.tags, ["smoke"])`.
   - `test_each` validates `tags` once per call before expanding rows so
     invalid tags on empty or multi-row tables always report one source-located
     `worker.discovery` diagnostic.
   - `GDTestSuiteInfo.tags` and `GDTestCaseInfo.tags` expose defensive copies
     of each scope's effective tags to lifecycle hooks (`before_suite`,
     `after_suite`, `before_case`, `after_case`).

4. **Deterministic inheritance and non-leakage**:
   - Effective tags merge in strict inheritance order with first-seen
     deduplication:
     `ancestor GDTest base file tags → concrete file tags → outer suite tags → ... → inner suite tags → case/method local tags`.
   - Repeating an already-inherited tag in a descendant scope is valid and
     deduplicated cleanly; sibling suites and sibling cases never observe each
     other's tags.
   - Every generated row from `<test>__cases` (named or indexed) inherits the
     file and method tags; every generated row from `test_each` /
     `test_each_only` inherits the file, enclosing suite chain, and `test_each`
     tags.
   - Tags never participate in stable case or suite IDs.

5. **Protocol, cache, and `list --json` schema boundaries**:
   - Advance the synchronized protocol version fence from `5` to `6` across
     `model.ProtocolVersion`, `protocol.Version`, `daemon.ProtocolVersion`,
     `addons/gdtest/version.gd`, and `fixtures/protocol/*.jsonl`.
   - Add optional `tags` (`omitempty`) to `FilePlan`, `CasePlan`,
     `DiscoveryFile`, `DiscoverySuite`, `DiscoveryCase`, and `ListRootSuite`,
     `ListSuite`, `ListCase` (preserving `ListSchemaVersion = 1` and omitting
     `tags` on untagged items).
   - Include effective tags in static `ScriptMetadata.StructuralFingerprint` so
     renaming only a tag refreshes both static and dynamic discovery without
     changing test IDs.
   - Version static (`static-manifest-v2`) and dynamic (`dynamic-manifest-v2`)
     manifest caches and validate every decoded tag fail-closed across static
     cache, dynamic cache, worker plans, service plans, worker discovery
     manifests, and `ListDocument.Validate`. Incompatible or corrupted cached
     entries are rejected, deleted, and rediscovered cleanly.

## Consequences

- Authors can declare cross-cutting groups once at file or suite scope and
  inspect effective tags in both hooks and `gdtest list --json`.
- Untagged suites, existing positional calls, and all existing stable IDs
  remain unchanged.
- CLI tag filtering (`--tag`, `--exclude-tag`) and saved profiles can build
  directly on the validated `DiscoveryManifest` and `ListDocument` tag fields
  without further GDScript runtime or protocol changes.
