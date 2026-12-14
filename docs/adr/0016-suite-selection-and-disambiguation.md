# ADR 0016: Root and nested suite selection and disambiguation

- Status: accepted
- Date: 2026-12-14

## Context

Completed discovery manifests already carry every file's implicit root suite
name (`DiscoveryFile.Name`) and every case's enclosing nested dynamic suite
chain (`DiscoveryCase.Suites`, outermost to innermost), and `gdtest list --json`
publishes those identities to editors and automation (ADR 0015). However, CLI
selection only accepted positional path/directory/glob/case-ID selectors and the
`--name` substring filter. Callers could not scope `list`, `run`, or `watch` to
one root or nested suite and all of its descendants without relying on fragile
substring matching or assuming display names are globally unique.

## Decision

Introduce a unified completed-manifest selection model (`internal/selection.SelectCompleted`)
shared by `gdtest list`, `gdtest run`, and `gdtest watch`, exposing two
repeatable suite flags and enforcing fail-closed disambiguation.

1. **Two repeatable flags without comma splitting**:
   - `--suite <display-path>` selects a root or nested suite by exact display
     path.
   - `--suite-id <machine-id>` selects a root or nested suite by unambiguous
     machine identity derived from `gdtest list --json`.
   - Both flags are bound with `StringArrayVar` (not `StringSliceVar`) so suite
     display names containing commas are preserved verbatim.
   - Dedicated flags avoid prefix-collision ambiguity between human display
     names and machine identities.

2. **Display-path syntax and escaping (`--suite`)**:
   - A display path lists exact suite names from the implicit root suite
     (`get_suite_name()`, then `class_name`, then project-relative file path)
     through enclosing `define(...)` suites, outermost to innermost, separated
     by `::`.
   - `::` is chosen over `/` because default root suite names for files without
     `get_suite_name()` or `class_name` are project-relative file paths
     containing `/` (such as `tests/items/default.test.gd`), and nested suite
     display names frequently contain `/` (such as HTTP routes or ratios).
   - Inside a segment, `\\` encodes a literal `\` and `\:` encodes a literal
     `:`. An unescaped single `:` not adjacent to another `:` is accepted as a
     literal `:`. Any other escape sequence, trailing `\`, or empty segment
     fails closed with exit `2`.
   - Matching is exact (no implicit whitespace trimming, substring matching, or
     partial suffix matching).

3. **Unambiguous machine identity (`--suite-id`)**:
   - Root suite: `<clean-project-relative-file-path>`, matching `file.path` in
     `gdtest list --json` and `root_info.id` in worker events (for example,
     `tests/items/inventory.test.gd`).
   - Nested suite: `<clean-project-relative-file-path>::<suite.id>`, combining
     `file.path` and `case.suites[i].id` from `gdtest list --json` (for
     example, `tests/items/inventory.test.gd::Weapons@0/Melee@0`).
   - Reusing existing v1 `list --json` fields preserves strict v1 schema
     compatibility without bumping `ListSchemaVersion` or breaking v1 decoders.
   - The file-path segment accepts `res://`, `./`, and Windows `\` separators
     and rejects absolute paths, parent traversal, trailing slashes, glob
     metacharacters, and empty or `::`-containing nested IDs.

4. **Set semantics, directory boundaries, and deduplication**:
   - Repeated `--suite` and `--suite-id` values union together into the suite
     scope.
   - Repeated positional selectors union together.
   - Positional selectors, suite scope, `--name`, and `--affected` intersect.
   - Selecting a root suite includes direct root-level cases (`test_*` methods
     and top-level `test()` calls) and all nested descendants. Selecting a
     nested suite includes its direct cases and nested descendants while
     excluding siblings and direct enclosing parent cases.
   - Directory selectors enforce strict segment boundaries in both static and
     completed-manifest selection: `tests/items/` excludes `tests/items_old/`,
     and a trailing `/` requires a directory prefix rather than matching a file
     with the same path.
   - Source order is preserved and every selected case ID is emitted at most
     once even when selectors overlap.
   - Trusted `linked_roots` continue to use logical project-relative paths in
     every selector form.

5. **Fail-closed disambiguation and candidate discovery**:
   - Positional selectors narrow candidate files statically before engine
     discovery (preserving ADR 0003 so excluded files perform no registration
     work). When only `--suite-id` selectors are present (no `--suite`),
     candidate discovery also narrows statically to the named files.
   - If a `--suite` display path matches more than one distinct suite identity
     within the positional file scope — whether duplicated across files in that
     scope or duplicated across sibling `define(...)` blocks in one file —
     selection always fails closed with exit `2` (even when `--allow-empty` is
     supplied) and lists every matching candidate `--suite-id` in manifest
     order.
   - Unknown `--suite`, `--suite-id`, or positional selectors fail closed with
     exit `2` unless `--allow-empty` is explicitly supplied, and never widen to
     all tests.
   - An empty `--affected` set succeeds across `list`, `run`, and `watch`
     (including when intersected with a valid suite selector).

6. **Focus (`--only`) consistency across `list`, `run`, and `watch`**:
   - All three commands share `selection.OnlyPolicyError` and focus narrowing
     over the already-selected manifest, so focus in an unselected suite never
     interferes with the selected scope.
   - `run` and `watch` always apply the effective `only_mode` (`--only` flag or
     `gdtest.json`, defaulting to `auto`).
   - `list` without an explicit `--only` flag reports all discovered tests
     matching the selectors (preserving `api-spec.md` section 13 and IDE test
     explorers). Passing an explicit `--only <auto|ignore|require|forbid>` flag
     to `list` applies the exact same focus narrowing and policy checks as
     `run` and `watch`.
   - `list` also accepts `--affected` so all three commands share the complete
     selection surface.

## Consequences

- Humans can scope runs and watch loops by readable `--suite` paths and narrow
  by directory (`tests/items/ --suite "Shared"`), while IDEs and automation can
  target any root or duplicate sibling nested suite unambiguously with
  `--suite-id` values read straight from `gdtest list --json`.
- `list`, `run`, and `watch` produce identical ordered, deduplicated selections
  across dynamic cases, focus policies, affected filters, trusted linked roots,
  and all partition modes (`file`, `suite`, `case`).
- Dynamic discovery caches remain content-addressed and free of absolute
  worktree paths because suite filtering operates on the backend-neutral
  completed manifest.
