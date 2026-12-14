# ADR 0023: Asynchronous Godot 4.7 editor CLI process bridge and request-scoped cancellation

- Status: accepted
- Date: 2026-12-14

## Context

Issue #50 established the optional Godot 4.7 editor plugin (`addons/gdtest_editor/`),
its strict `gdkit` feature boundary against `addons/gdtest/`, read-only runtime
probing, and dock lifecycle. However, execution controls remained inactive because
the editor plugin had no asynchronous process bridge to locate the `gdtest` CLI
binary, dispatch `list`, `run`, `watch`, `config`, and `bench` commands without
blocking the Godot editor UI, frame incremental UTF-8 JSONL streams under
fail-closed bounds, or cancel individual requests without disturbing concurrent
CLI clients on the shared daemon.

In addition, Godot 4.7's `OS.execute_with_pipe(path, args, blocking)` exposes
specific platform and API behaviors that must be respected directly:

1. `OS.execute_with_pipe` returns `{stdio: FileAccess, stderr: FileAccess, pid: int}`,
   where `stdio` is a single `FileAccessPipe` object wrapping both `stdin` (write)
   and `stdout` (read). There is no half-close (`shutdown(SHUT_WR)`) API on
   `FileAccessPipe`, so calling `stdio.close()` immediately after writing a cancel
   command would also close `stdout` before the editor can read `gdtest`'s
   authoritative terminal `canceled` summary.
2. On POSIX hosts, `OS.execute_with_pipe` forks before `exec`, so an invalid binary
   can still return a positive `pid` that exits immediately; executable presence,
   permissions, and `gdtest version` compatibility must therefore be verified
   explicitly before dispatch.
3. Godot's `PackedByteArray.get_string_from_utf8()` logs engine errors on invalid
   UTF-8 byte sequences, and `Label` controls with `autowrap_mode` inside a
   `ConfirmationDialog` require explicit wrap widths to avoid multi-thousand-pixel
   vertical auto-sizing.
4. Godot 4.7 exposes native unsaved-buffer inspection and save APIs
   (`ScriptEditor.get_unsaved_files()`, `ScriptEditor.save_all_scripts()`,
   `EditorInterface.get_unsaved_scenes()`, `EditorInterface.save_all_scenes()`).
5. Godot's `EditorTheme` already scales `TabBar` and `EditorFonts` sizes by the
   user's font size and display scale; capping custom tab font sizes at fixed
   pixel ceilings makes custom workspace tabs visibly smaller than native
   `Inspector` / `Signals` tabs on HiDPI/Retina displays.

## Decision

### 1. Layered editor architecture (`bridge` layer)

Extend `.gdkit/architecture.json` inside `feature: "editor"` while preserving
100% isolation of `feature: "runtime"` (`addons/gdtest/**`):

- `model`: `runtime_probe.gd`, `jsonl_stream_framing.gd`, `jsonl_stream_parser.gd`,
  `editor_view_model.gd` (`to_layers: ["model"]`).
- `bridge`: `cli_locator.gd`, `process_handle.gd`, `process_adapter.gd`,
  `cli_bridge.gd`, `unsaved_changes_tracker.gd` (`to_layers: ["model", "bridge"]`).
- `ui`: `editor_theme_helper.gd`, `setup_guidance_panel.gd`,
  `cli_diagnosis_banner.gd`, `unsaved_changes_dialog.gd`,
  `compact_runner_shell.gd`, `expanded_workspace_shell.gd`, `tests_dock_view.gd`
  (`to_layers: ["model", "ui"]`).
- `plugin`: `plugin.gd` (`to_layers: ["model", "bridge", "ui", "plugin"]`).

### 2. Executable & Godot binary resolution (`cli_locator.gd`)

Resolve `gdtest` for supported hosts (`macos-arm64`, `macos-x86_64`,
`linux-arm64`, `linux-x86_64`) without shell interpolation:

1. Explicit environment overrides `GDTEST_EDITOR_BIN`, then `GDTEST_BIN`
   (authoritative when set; invalid/missing/non-executable overrides fail closed
   instead of silently falling through).
2. Project-local packaged host slice binary:
   `<project>/addons/gdtest/bin/<host>/gdtest` (matching `scripts/package-addon`).
3. Project-local `<project>/addons/gdtest/gdtest` (skipped automatically when it
   is the unpopulated `/bin/sh` wrapper pointing at an absent `bin/<host>/gdtest`
   so local checkouts cleanly fall through to `PATH`).
4. Direct `PATH` directory scan for executable `gdtest` (no shell execution).

Resolve the active Godot binary via `OS.get_executable_path()` so `--godot`
always passes the exact running Godot 4.7 executable. Verify compatibility by
invoking `[executable, "version"]` directly via `OS.execute` and matching the
parsed version against `RuntimeProbe.detected_product_version`. Missing,
non-executable, unsupported-host, mismatched-version, or spawn-failing CLIs
transition the view model into a fail-closed diagnosis state rendered by
`CliDiagnosisBanner` with an explicit **Retry** button while keeping the editor
usable.

### 3. Non-blocking threaded pipe draining & injectable process adapter

`ProcessAdapter` spawns child processes via `OS.execute_with_pipe(exe, args, false)`
with explicit `PackedStringArray` arguments (never shell interpolation, never
`gdtest daemon stop`), supporting project paths containing whitespace and
non-ASCII UTF-8 characters.

`CliBridge` drains `stdout` and `stderr` on two independent background `Thread`s
using an isolated, mutex-protected `_PipeDrainState` (never sharing main-thread
request dictionaries with background threads):

- `stderr` is drained directly into a rolling 64 KiB tail buffer in
  `_PipeDrainState` while tracking dropped and cumulative byte counts, keeping
  background memory strictly O(64 KiB) even before `poll()` runs.
- `stdout` tracks queued byte volume and applies OS pipe backpressure once
  buffered bytes reach the record limit plus read chunk window, switching to
  zero-memory discard-to-EOF if the parser enters a fatal error state.
- Because pipes are non-blocking, `ProcessHandle` guards `stdio` reads/writes
  with a lightweight mutex that never stalls the main thread when sending cancel
  payloads, while draining `stderr` independently so large `stderr` floods (>128
  KiB) never deadlock `stdout`.
- `CliBridge.poll()` flushes queues onto the main thread (`plugin.gd._process`),
  delivering `event_received`, `state_changed`, `diagnostic_reported`, and
  `request_completed` signals strictly on the main thread.
- `ProcessHandle.reap_exit_code()` caches the process exit code under a lifecycle
  mutex so each child process is reaped exactly once.
- `ProcessAdapter.set_spawn_override(...)` injects deterministic fake
  `ProcessHandle` implementations for unit testing without wall-clock flakiness.

### 4. Incremental UTF-8 JSONL framing & fail-closed state machine

`JsonlStreamFraming` and `JsonlStreamParser` accumulate raw `PackedByteArray`
chunks across arbitrary split boundaries (including mid-UTF-8-codepoint and
mid-JSON-line splits) and enforce hard limits:

- `MAX_RECORD_BYTES = 16777216` (16 MiB)
- `MAX_STDERR_BYTES = 65536` (64 KiB bounded tail with UTF-8 boundary sanitization)
- `MAX_DIAGNOSTICS = 256`
- `MAX_JSON_NESTING = 64`

Records are validated for strict RFC 3629 UTF-8 before decoding into Godot
`String`s so invalid bytes fail closed (`stream.invalid_utf8`) with zero Godot
engine errors. All five command families (`list`, `run`, `watch`, `config`,
`bench`) are supported, with explicit `BridgeState` tracking (`IDLE`, `RUNNING`,
`PASSED`, `EMPTY`, `FAILED`, `STRICT_FAILED`, `STALE`, `CANCELED`, `ERROR`,
`INCOMPLETE`), obsolete `request_id` and superseded `run_id` (`stale_retry`)
filtering, and fail-closed finalization so truncated, oversized, malformed, or
missing-terminal streams never resolve as success.

### 5. Request-scoped cancellation & session teardown isolation

- `run`, `watch`, `list`, and `bench` commands pass `--project <canonical_root>`,
  `--godot <godot_path>`, `--request-id <unique_id>`, and `--control-stdin`.
- `cancel_request` / `cancel_active` writes
  `{"type":"cancel","request_id":"<id>"}\n` to `stdio` and flushes it without
  closing `stdio` prematurely so `gdtest` cancels only its own daemon lease,
  streams its authoritative terminal `canceled` summary, and exits `130` while
  concurrent CLI clients on the shared daemon continue unaffected.
- Only if a child ignores cancellation past the bounded grace window (default
  `2500ms`) does the bridge close pipes and fall back to `OS.kill(pid)`.
- Every request carries the bridge's monotonic `session_token`. `dispose()`,
  plugin disable, and `set_project_root()` increment `session_token` immediately
  to block all late callbacks, cancel owned requests gracefully within a bounded
  teardown window, join all reader threads, close pipes, and reap each child once.

### 6. Unsaved files policy & native HiDPI typography

- Before launching a run or discovery from the editor UI, `UnsavedChangesTracker`
  queries Godot 4.7's `ScriptEditor.get_unsaved_files()` and
  `EditorInterface.get_unsaved_scenes()`. When unsaved buffers exist,
  `UnsavedChangesDialog` presents three explicit choices: **Save and run**,
  **Run saved version**, and **Cancel**. The plugin never silently saves files.
- `EditorThemeHelper` resolves native `TabBar` font/size and `EditorFonts`
  `main_size` without hardcoded HiDPI pixel caps, keeping expanded workspace tabs
  visually aligned with Godot's native `Inspector` / `Signals` tabs at every
  editor scale while retaining responsive ellipsis fallback on narrow viewports.

## Consequences

- The Godot 4.7 `Tests` dock executes real asynchronous `gdtest` commands with
  live progress, `Run all` ↔ `Stop` transitions, CLI error diagnosis/Retry, and
  unsaved-file confirmation without blocking the editor or leaking processes.
- Subsequent workspace features (failure inspector, explorer filters, watch mode,
  benchmarks, and settings editor) plug directly into `CliBridge`'s typed methods
  and signals without touching process management or wire framing.
- `scripts/test-editor` continuously verifies both deterministic fake-process edge
  cases and real `gdtest` + Godot 4.7 integration (including spaces/non-ASCII
  paths, barrier-held live streaming, concurrent daemon isolation, and plugin
  disable teardown).
