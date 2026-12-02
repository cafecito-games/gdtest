# ADR 0013: Bound the analysis cache by artifact class, age, and total size

- Status: accepted
- Date: 2026-12-01

## Context

ADR 0002 made reusable discovery and dependency artifacts content-addressed and
keyed them on hashes of normalized project-relative inputs, configuration,
gdtest build identity, and gdparser version. Nothing retired those entries.
Because the key includes source identity, every edit to a `.gd` file mints a new
entry and the previous one is never superseded, so the store grew for as long as
anyone kept editing GDScript. There was also no CLI surface for the cache at
all: the only way to reclaim the space was to remove the user cache directory by
hand, which required knowing the path by inspection and guessing that nothing in
there was an input.

A reported macOS workstation reached 10 GB across 35,716 entries and filled the
disk, which failed unrelated work on the machine. A development machine for this
repository independently reached 6.2 GB across 25,427 entries in 45 namespaces.

Measuring one 2.8 GB namespace showed the growth is not evenly distributed:

| entry class                      | count | bytes  | share |
| -------------------------------- | ----- | ------ | ----- |
| aggregate discovery manifests    | 322   | 2.6 GB | 88%   |
| per-file parsed ASTs             | 4,209 | 369 MB | 12%   |

An aggregate manifest is keyed on a fingerprint of every `.gd` file in the
project, so a single edit mints a fresh multi-megabyte entry and orphans the
previous one. The envelope stores its payload as base64 JSON, which inflates it
by a further 4/3. A parsed AST, by contrast, stays reusable across edits, branch
switches, and worktrees that share content.

Namespace sprawl is a second, independent axis. A namespace is
`sha256(executable)[:12]`, so it identifies one exact build rather than one
project. Every rebuild or reinstall permanently orphans a whole namespace, which
is why the reported machine held six namespaces of identical size for one
project and the development machine held 45.

## Decision

Entries are grouped into artifact classes, each a directory below the namespace,
and each class carries its own age bound. Parsed ASTs default to seven days;
aggregate manifests, static and engine-completed alike, default to twenty-four
hours. Treating the two alike would mean either discarding genuinely reusable
parse work or retaining gigabytes of manifests that no future run can hit.

Age is measured from last use, not from write. A cache hit refreshes the entry's
modification time, lazily and at most once per `cache.RecencyGrace` (one
minute), so a sweep does not evict entries still in daily use. The grace has to
stay far below the shortest configurable age or a hit stops refreshing recency
altogether, so `config.User` rejects an age below ten times the grace. Access
times are not a usable substitute: `relatime` coarsens them and `noatime`
removes them altogether.

A total size cap across every namespace backs the age bounds, evicting the least
recently used entries first. Age alone cannot bound a burst of edits inside the
window, and a size cap alone would keep a full cache of entries no run will hit.

A namespace whose entries have all expired is reclaimed, which is what sheds
retired builds. A namespace that held no entries at all is left alone: it is
most likely one another build just created and is about to publish into, and
builds older than this change cannot retry a vanished directory. Empty
directories cost almost nothing, so the next sweep reclaims it once it holds
expired entries. The running build's namespace is exempt, and any file the sweep
does not recognize keeps the directory, because unexplained bytes are safer kept
than deleted.

Retention never deletes a namespace recursively. It unlinks expired entries
individually and then removes the directories from the deepest up with `rmdir`,
which refuses a non-empty directory. A publication that began after the scan
therefore keeps its namespace and its temporary, and the next sweep reclaims it
instead. Recursive deletion would unlink that in-flight temporary, and while
losing a cached entry only costs a recomputation, a failed publication fails the
caller's run. For the same reason retention does not prune empty directories at
all: a publisher creates its fanout directory before its temporary file, so an
empty directory may already be owned by someone. `Store.Put` additionally
retries a publication whose directory tree was removed concurrently, which keeps
the explicit `gdtest cache clear` safe against a run in progress. The retry
bound is generous rather than minimal, because reclaiming a namespace removes
one directory per level and so can defeat several consecutive attempts.

Eviction re-checks an entry before unlinking it. A sweep decides from a stat
taken earlier in the walk, and another process may have republished the same key
in between; that replacement is not what the policy condemned. There is no
atomic compare-and-unlink on POSIX, so this narrows the window rather than
closing it, which is enough because the residual cost is one recomputation.

An entry that cannot be removed is still occupying disk, so it keeps counting
toward both the report and the size cap rather than vanishing from the
accounting. Because the size pass runs after the age pass, a record it inherits
may already be stale, so a record whose removal was refused is re-read before
the size pass ranks it, and the size pass verifies identity before unlinking
exactly as the age pass does. Keeping an entry may leave the total over budget,
which the next sweep corrects; evicting a just-used artifact would not be.

Both bounds are user-scoped configuration, since one cache is shared across
every project, and a project cannot widen them. Retention runs in the daemon,
the only long-lived process, every thirty minutes and once at startup. A shared
marker file paces it so a restart loop cannot make every start walk every
namespace. `gdtest cache sweep` applies the same policy on demand for
daemon-less workflows, and `gdtest cache path`, `size`, and `clear` give the
directory, its footprint, and explicit removal.

Clearing never touches daemon state, so reclaiming disk cannot stop a running
daemon.

## Consequences

The layout gains a class directory between the namespace and the key fanout,
which changes where entries live. No migration is needed: a namespace is one
executable build, so a build carrying this change starts an empty namespace, and
the expired-namespace rule reclaims the old layout. Entries found without a
class fall to the default age bound rather than living forever.

Sweeping is a walk over every namespace, so it is paced rather than run per
command. Removing a live entry is safe because publication is atomic and a miss
only costs a recomputation, which is why the sweep needs no lock against
readers. Pacing is recorded in a marker file, and failing to write that marker
never stops a sweep: reclaiming a full disk is the motivating case, and on a
full disk creating the marker is exactly what fails.

`--older-than` is refused below `config.MinimumCacheAge`, the same floor
configured ages take. The flag promises to keep entries used more recently than
the given duration, and because recency is recorded only once per grace period,
a cutoff near that grace cannot honor the promise. An omitted flag still means
remove everything, but an explicit value is a cutoff and must be one the flag
can honor, zero included: `--older-than 0` previously fell through to recursive
removal of every namespace. `--namespace=` is refused for the same reason, since
a script whose variable expands to nothing would otherwise widen from one build
to all of them. Both flags are validated before the cache directory is resolved,
so a refused invocation cannot reach it.

Manifests expiring in a day means a project left alone over a weekend re-runs
engine-completed discovery on Monday. That cost is bounded and visible, whereas
the alternative was an unbounded cache that filled the disk.
