# ADR 0014: Walk only the directory links a project trusts

- Status: accepted
- Date: 2026-12-14

## Context

Two Godot applications can mount one shared source tree at the same `res://`
path through relative directory symbolic links. The engine resolves `res://`
through the operating system, so it reads such a tree like any other part of
the project.

gdtest did not. Every project walk was built on `filepath.WalkDir`, which
reports a symbolic link to a directory but never descends into it, so a mounted
suite contributed no files at all. The resulting run reported success over tests
it had never executed, and an explicit selector for a mounted file was refused
as unknown because the manifest held no such path. Issue #40 reports both
symptoms.

The adjacent cases were inconsistent rather than merely incomplete. Static
discovery accepted only `entry.Type().IsRegular()`, so a symbolic link to a
`.gd` file inside the project was skipped as well, while `watch.RelevantPaths`
accepted the same link and `generation` then failed the whole scan with
`relevant source ... resolves outside project root` whenever it pointed outside
the root. The project therefore had three different answers to the same
question, one of which was silent.

Following every link would match the engine, but a link's target may be anywhere
on the machine: `$HOME`, `/`, or a directory containing the project root, which
would make the walk re-enter the project under a second logical path. The
existing outside-root check in `generation` exists precisely because reading a
project is bounded, and dropping it to fix a discovery gap would trade a false
negative for an unbounded traversal.

## Decision

A project declares the directory links it trusts in `gdtest.json`:

```json
"linked_roots": ["shared"]
```

`internal/projectlayout` resolves that list into the project's logical file
tree and owns the single walk that discovery, benchmark discovery, and
`watch.RelevantPaths` all use. It classifies every entry it hands a visitor, so
no caller resolves a link itself: a link to a regular file reports a regular
file, a trusted directory link reports a directory, and any other link to a
directory reports `fs.ModeSymlink|fs.ModeDir`, for which `UnfollowedLink`
returns true.

- A trusted link is walked at the logical position it occupies, so its files
  keep the project's own paths. Discovery, selectors, reports, affected-test
  selection, content identity, and worker execution needed no path translation.
- **Trust stops at the configured root.** A link met beneath a trusted root is
  reported, never followed. The walk is therefore the project root plus a fixed
  set of targets, each walked without following links, which is finite by
  construction: no cycle guard, no depth limit, and no traversal outside a
  configured root.
- A configured entry is resolved before any walk. One that does not name a
  directory, sits under a directory that itself leaves the root, or resolves to
  a directory containing the project root fails the command.
- `generation` now asks the layout whether a resolved path is allowed instead of
  testing the root alone. A source reached through a trusted link must stay
  inside that link's target; every other source must stay inside the root. The
  error now names `linked_roots`.
- The walk promotes a link to a regular file only when its target satisfies the
  same confinement `generation` applies. One that leaves the root authorizing its
  path stays a link, so discovery skips it instead of reading a source outside
  the trusted tree, and reconciliation still reports it as unauthorized.
- Every directory link the walk did not follow is reported as a warning naming
  the link and the key that would include it. The report comes from its own
  metadata-only walk on every command rather than from the static manifest:
  adding a link changes no file content, so a manifest reused on content
  identity would describe an earlier run's links.

`watch.RelevantPaths` and `generation` read `linked_roots` from the project root
rather than taking it as an argument. The daemon creates a session's reconciler
from a project path alone and a session outlives any one run, so a value passed
at creation would go stale the moment the file changed; `gdtest.json` is itself a
relevant path, so a change to it advances the generation and the next
reconciliation sees the new list. Discovery takes the list explicitly, because
`discovery.Options` is part of the analysis cache key and changing which links
are trusted must mint a new entry.

## Consequences

A project that mounts a shared tree adds one key and gets discovery, selection,
execution, cache invalidation, and watch mode over it. The engine and the tool
agree on what the project contains.

Trust is explicit, so a link added to a project does not silently widen what
gdtest reads; the warning tells the author which key to add. The guarantee that
matters is narrower than "links work": a passing run can no longer omit a suite
without saying so.

A nested link is reported rather than followed, so a project that mounts a tree
which itself mounts another cannot reach the second one. That is deliberate: the
alternative is traversal the project never named. Such a project mounts both
trees at its own root.

A symbolic link to a `.gd` file is now discovered wherever it appears, which is a
behaviour change independent of `linked_roots`. It aligns static discovery with
reconciliation, which already tracked such a file.
