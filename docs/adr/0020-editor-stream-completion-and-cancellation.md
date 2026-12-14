# ADR 0020: Editor stream completion, correlation, and request-scoped cancellation

- Status: accepted
- Date: 2026-12-14

## Context

Editor integrations such as a Godot 4.7 plugin invoking `gdtest` through
`OS.execute_with_pipe` need a stable, asynchronous CLI lifecycle that delivers
incremental test progress, guarantees unambiguous terminal completion evidence,
and supports graceful request-scoped cancellation without interfering with
concurrent clients or stopping the shared user-level daemon.

Previously, three gaps made asynchronous editor consumption fragile:

1. **Inconsistent and sometimes missing terminal completion evidence**:
   - Normal `gdtest run --json` runs emitted `model.Event` lines followed by
     `{"type":"summary","summary":{...}}` and `{"type":"timings","timings_ns":{...}}`,
     whereas allowed empty selections (`--allow-empty`, empty `--affected`)
     emitted a flat `{"type":"summary","passed":0,"message":"..."}` with no
     nested `summary` object.
   - Early configuration/selection errors, mid-run cancellation (`130`), and
     `bench --json` errors/cancellations exited without emitting any terminal
     JSONL completion record on `stdout`, making an interrupted or crashed pipe
     indistinguishable from a canceled or errored run.
   - `gdtest watch --json` emitted consecutive run streams without explicit
     cycle-start, cycle-finish, or watch-termination boundaries.
   - Strict policy failures (`--fail-on-skip`, `--fail-on-todo`, `--fail-on-void`)
     exited `1` with `failed == 0`, requiring consumers to inspect nested
     `policy_failures` to distinguish strict-policy failure from assertion
     failure.
   - Stale-generation retries re-planned and streamed a new attempt without an
     explicit machine record superseding the abandoned `run_id`.
2. **No portable editor-callable graceful cancellation**:
   - `cmd/gdtest/main.go` listened only for `os.Interrupt` (`SIGINT`), omitting
     `SIGTERM`.
   - Godot's `OS.kill` terminates subprocesses forcibly (`SIGKILL` /
     `TerminateProcess`) and cannot reliably send graceful signals across all
     platforms.
3. **No shared fail-closed consumer contract or golden fixtures**:
   - Consumers needed a single reference decoder enforcing byte/nesting bounds,
     rejecting truncated or malformed streams from ever resolving as success,
     and isolating late events from obsolete requests or superseded retry
     attempts.

## Decision

Extend the existing machine JSONL stream and CLI lifecycle in a backward-compatible
way without changing the daemon↔worker wire protocol (`protocol.Version` remains
`6`) or exposing daemon internals directly to editors.

1. **Backward-compatible terminal completion and correlation**:
   - Add an optional `request_id` (`omitempty`) field to `model.Event` and
     `model.BenchmarkEvent`, populated CLI-side from `--request-id` (validated
     as printable non-whitespace ASCII, max 128 bytes, no path separators) or an
     auto-generated per-invocation identifier. Existing worker protocols and
     consumers that omit `request_id` remain byte-for-byte compatible.
   - Unify every `gdtest run --json` / `--report-format jsonl` terminal
     `"type": "summary"` record via `reporter.StreamSummary`, preserving the
     nested `"summary"` object on *every* exit path (exit `0` pass, exit `0`
     empty selection, exit `1` test failure, exit `1` strict-policy failure,
     exit `2` error, exit `130` canceled) while retaining top-level `"passed": 0`
     and `"message"` on empty selections for existing consumers.
   - Attach explicit completion metadata directly on terminal records:
     `completed: true`, `status` (`pass`, `empty`, `fail`, `strict_fail`,
     `error`, `canceled`), `exit_code`, `request_id`, `run_id`, `generation`,
     `cycle`, `stale`, `empty`, `strict_violations`, and path-neutral `error`.
   - Preserve the existing trailing `"type": "timings"` record after `"summary"`
     on full runs and the existing `"type": "benchmark_comparison"` record after
     `"benchmark_results"` on `bench --json --compare`, carrying correlation
     fields.
   - Emit `"type": "stale_retry"` before re-planning on retryable stale
     generations (retaining the same `request_id` with a fresh `run_id`) and
     mark exhausted retries with `status: "error"`, `exit_code: 2`, `stale: true`,
     and `error.code: "generation.stale"`.
   - Bracket each `watch --json` cycle with `"type": "watch_cycle_started"` and
     `"type": "watch_cycle_finished"`, and emit `"type": "watch_finished"` on
     watch termination (`130` or `2`), keeping exactly one `"type": "summary"`
     per completed watch cycle.
   - Emit terminal `"type": "benchmark_results"` on every `bench --json` exit
     path (success, empty, error, canceled) and publish `--write-baseline`
     atomically *before* emitting the terminal success record so baseline write
     failures never report success and failures/cancellations preserve existing
     baselines and `--report-file` outputs untouched.

2. **Cross-platform signals and opt-in `--control-stdin` channel**:
   - Handle both `os.Interrupt` and `syscall.SIGTERM` on Unix hosts (`os.Interrupt`
     on non-Unix hosts) in `cmd/gdtest`.
   - Add opt-in `--control-stdin` and `--request-id` flags to `run`, `watch`,
     `list`, and `bench`. Because non-interactive shells and CI commonly attach
     `/dev/null` to `stdin`, stdin cancellation is strictly opt-in.
   - When `--control-stdin` is active, a bounded line reader (64 KiB max line)
     cancels only this invocation's derived `context.Context` upon receiving
     `{"type":"cancel"}` (matching `request_id` when specified) or `stdin` EOF.
     Malformed lines, unknown commands, oversized lines, and mismatched
     `request_id` values log diagnostics to `stderr` via a mutex-synchronized
     writer without crashing, OOMing, or polluting `stdout`.
   - Detach the listener without waiting on `stdin.Read` when the command
     finishes normally so processes spawned with an open editor pipe exit
     immediately.
   - Cancellation propagates through `client.Call` closing only this request's
     Unix socket connection, prompting the daemon server to cancel only that
     request's context and worker lease while keeping concurrent clients and the
     shared daemon alive and healthy.

3. **Fail-closed reference consumer and path-neutral fixtures**:
   - Implement `reporter.ConsumeRunStream`, `reporter.ConsumeWatchStream`, and
     `reporter.ConsumeBenchmarkStream` enforcing 16 MiB line and 64-level JSON
     nesting bounds, rejecting missing/truncated/malformed/contradictory
     terminal records as `incomplete` or `error` (never `success`), resetting
     active attempt state on `stale_retry` to prevent duplicate results or merged
     benchmark samples, and ignoring late events from obsolete `request_id` or
     superseded `run_id` while retaining them in `Diagnostics`.
   - Ship path-neutral golden fixtures under `fixtures/stream/` covering exit
     `0`, `1` (test fail and strict-only fail), `2`, `130`, empty selections,
     malformed/truncated records, stale generation retry/exhaustion, late
     obsolete events, multi-cycle watch streams, and benchmark streams.

## Consequences

- Editors can spawn `gdtest` over standard pipes, stream incremental case events
  before blocked cases finish, correlate every record by `request_id`/`run_id`/
  `cycle`/`generation`, and cancel one request gracefully via `{"type":"cancel"}`
  or closing `stdin` without affecting concurrent clients or the shared daemon.
- Existing CLI callers, JUnit/JSONL report-file consumers, and daemon↔worker
  protocol v6 fixtures remain fully backward-compatible.
- Interrupted pipes, malformed output, and late obsolete events fail closed by
  construction and are continuously verified by golden fixtures and real
  subprocess integration tests.
