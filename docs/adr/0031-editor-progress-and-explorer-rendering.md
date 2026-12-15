# ADR 0031 — Keep editor input responsive during test runs

- Status: accepted
- Date: 2026-12-15

## Context

In #87, each stream update could trigger catalog matching, grouping and construction
of controls for thousands of cases. A user trying to collapse a suite or scroll
competed with that work on the editor thread even when discovery had finished.

## Decision

Keep Godot controls, protocol state transitions and signal delivery on the editor
thread. Give each live CLI request one ordered decoder job at a time. It owns
partial lines and performs framing, UTF-8 checks and JSON decoding. A busy decoder
defers the next batch while existing pipe bounds apply. Check cancellation deadlines
before yielding. Join outstanding work before releasing the request.

Keep a presentation cache keyed by case ID. Replace it on catalog or preview
changes, apply outcome deltas and regroup when membership or order changes.
Collapsing a suite changes layout only. Always compute launch plans through the
authoritative filter model. Defer a baseline refresh that races an active run.

Coalesce progress paints at 75 ms intervals while allowing direct input and
terminal state changes through. Mount Explorer controls for the viewport and a
small margin. Give new controls and compact tree updates soft time budgets.
Build large history entries from detached input on a worker and publish completed
entries on the editor thread. Clear and shutdown join pending work.

## Consequences

Progress and history can briefly lag the result store. Initial projection, filter
changes, duration sorting and final summary reconciliation can still take time
proportional to the catalog. The editor harness checks ordering, bounded controls,
stable matching and eventual history publication without timing assertions.
