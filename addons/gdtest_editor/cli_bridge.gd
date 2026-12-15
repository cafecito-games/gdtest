## Asynchronous gdtest CLI process controller with threaded pipe draining and request isolation.
@tool
extends RefCounted

## Emitted when the resolved CLI availability or version state changes.
signal cli_status_changed(status_info: Dictionary[String, Variant])
## Emitted whenever an active request transitions state or advances progress.
signal state_changed(request_id: String, state: int, snapshot: Dictionary[String, Variant])
## Emitted on the main thread for each parsed JSONL event or document record.
signal event_received(request_id: String, record: Dictionary[String, Variant])
## Emitted on the main thread when a request finishes with its fail-closed result snapshot.
signal request_completed(request_id: String, result: Dictionary[String, Variant])
## Emitted on the main thread when a stream or spawn diagnostic is recorded.
signal diagnostic_reported(request_id: String, diagnostic: Dictionary[String, Variant])

## CLI executable locator and version verifier script.
const CliLocator = preload("res://addons/gdtest_editor/cli_locator.gd")
## Pure typed dictionary helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Incremental UTF-8 JSONL stream parser script.
const JsonlStreamParser = preload("res://addons/gdtest_editor/jsonl_stream_parser.gd")
## Injectable process adapter script.
const ProcessAdapter = preload("res://addons/gdtest_editor/process_adapter.gd")
## Process handle contract script.
const ProcessHandle = preload("res://addons/gdtest_editor/process_handle.gd")

## Default graceful cancellation wait window in milliseconds before falling back to `OS.kill`.
const DEFAULT_CANCEL_GRACE_MSEC: int = 2500
## Bounded teardown wait window in milliseconds when disposing active child processes.
const DEFAULT_DISPOSE_GRACE_MSEC: int = 1500

const _READ_CHUNK_BYTES: int = 16384
const _POLL_BYTES: int = 65536
const _POLL_LINES: int = 24
const _THREAD_IDLE_SLEEP_MSEC: int = 2
const _DRAIN_CONTINUE: int = 0
const _DRAIN_BACKPRESSURE: int = 1
const _DRAIN_STOP: int = 2


## Mutex-protected pipe drain state shared exclusively with background reader threads.
class _PipeDrainState extends RefCounted:
	## Process handle read by background pipe drain threads.
	var handle: ProcessHandle
	## Mutex guarding every mutable buffer, counter, and flag on this drain state.
	var mutex: Mutex
	## Maximum buffered stdout bytes before reader threads apply pipe backpressure.
	var max_stdout_queue_bytes: int = 0
	## Maximum retained stderr tail bytes buffered by the background reader thread.
	var max_stderr_bytes: int = 0
	## First unread byte in the head chunk.
	var stdout_offset: int = 0
	## Queued stdout byte chunks awaiting a decoder slot.
	var stdout_queue: Array[PackedByteArray] = []
	## Total bytes currently buffered across `stdout_queue`.
	var stdout_queued_bytes: int = 0
	## Rolling stderr tail bounded to `max_stderr_bytes`.
	var stderr_tail_buffer: PackedByteArray = PackedByteArray()
	## Stderr bytes dropped since the previous main-thread poll swap.
	var stderr_dropped_bytes: int = 0
	## Cumulative stderr bytes read by the background reader thread.
	var stderr_total_bytes: int = 0
	## Whether the stdout reader thread has reached EOF or stopped.
	var stdout_done: bool = false
	## Whether the stderr reader thread has reached EOF or stopped.
	var stderr_done: bool = false
	## Whether teardown requested background reader threads to exit immediately.
	var stop_threads: bool = false
	## Whether fatal parser errors instructed stdout draining to discard incoming bytes.
	var discard_stdout: bool = false


	func _init(
			p_handle: ProcessHandle,
			p_max_stdout_queue_bytes: int,
			p_max_stderr_bytes: int
	) -> void:
		handle = p_handle
		mutex = Mutex.new()
		max_stdout_queue_bytes = p_max_stdout_queue_bytes
		max_stderr_bytes = p_max_stderr_bytes


## Canonical filesystem root for the currently bound Godot project.
var project_root: String:
	get:
		return _project_root

## Monotonic session ownership token incremented on project switch or disposal.
var session_token: int:
	get:
		return _session_token

## Latest CLI locator and version verification status dictionary.
var cli_status: Dictionary[String, Variant]:
	get:
		return Framing.clone_dict(_cli_status)

## Request ID of the primary active run, watch, or benchmark request, or empty when idle.
var active_run_request_id: String:
	get:
		return _active_run_request_id

## Request ID of the most recently launched primary test run or watch request (preserved on exit).
var latest_primary_request_id: String:
	get:
		return _latest_primary_request_id

var _project_root: String = ""
var _session_token: int = 1
var _request_sequence: int = 0
var _disposed: bool = false
var _locator: CliLocator
var _process_adapter: ProcessAdapter
var _cli_status: Dictionary[String, Variant] = {}
var _requests: Dictionary[String, Dictionary] = {}
var _active_run_request_id: String = ""
var _latest_primary_request_id: String = ""
var _cancel_grace_msec: int = DEFAULT_CANCEL_GRACE_MSEC
var _dispose_grace_msec: int = DEFAULT_DISPOSE_GRACE_MSEC
var _max_record_bytes: int = JsonlStreamParser.MAX_RECORD_BYTES
var _max_stderr_bytes: int = JsonlStreamParser.MAX_STDERR_BYTES
var _max_diagnostics: int = JsonlStreamParser.MAX_DIAGNOSTICS
var _max_json_nesting: int = JsonlStreamParser.MAX_JSON_NESTING


func _init(
		p_project_root: String = "",
		p_locator: CliLocator = null,
		p_process_adapter: ProcessAdapter = null
) -> void:
	_locator = p_locator if p_locator != null else CliLocator.new()
	_process_adapter = p_process_adapter if p_process_adapter != null else ProcessAdapter.new()
	_project_root = _canonicalize_project_root(p_project_root)
	_cli_status = {
		"ready": false,
		"status": CliLocator.Status.MISSING_EXECUTABLE,
		"code": "unchecked",
		"executable_path": "",
		"godot_path": _locator.resolve_godot_executable(),
		"host_slice": _locator.detect_host_slice(),
		"source": "",
		"cli_version": "",
		"cli_build_id": "",
		"summary": "gdtest CLI not checked",
		"guidance": "",
		"detail": "",
	}


## Returns the underlying `CliLocator` instance.
func get_locator() -> CliLocator:
	return _locator


## Returns the underlying injectable `ProcessAdapter` instance.
func get_process_adapter() -> ProcessAdapter:
	return _process_adapter


## Configures cancellation and teardown grace timeouts (used by tests to run deterministically).
func set_grace_timeouts(p_cancel_grace_msec: int, p_dispose_grace_msec: int = -1) -> void:
	_cancel_grace_msec = maxi(0, p_cancel_grace_msec)
	if p_dispose_grace_msec >= 0:
		_dispose_grace_msec = p_dispose_grace_msec


## Configures parser bounds for subsequently launched requests.
func set_parser_limits(
		p_max_record_bytes: int = JsonlStreamParser.MAX_RECORD_BYTES,
		p_max_stderr_bytes: int = JsonlStreamParser.MAX_STDERR_BYTES,
		p_max_diagnostics: int = JsonlStreamParser.MAX_DIAGNOSTICS,
		p_max_json_nesting: int = JsonlStreamParser.MAX_JSON_NESTING
) -> void:
	_max_record_bytes = maxi(64, p_max_record_bytes)
	_max_stderr_bytes = maxi(64, p_max_stderr_bytes)
	_max_diagnostics = maxi(1, p_max_diagnostics)
	_max_json_nesting = maxi(2, p_max_json_nesting)


## Returns whether the CLI executable has been verified and is ready for dispatch.
func is_cli_ready() -> bool:
	return bool(_cli_status.get("ready", false))


## Returns whether any request owned by this bridge is still live.
func has_active_requests() -> bool:
	return not _requests.is_empty()


## Returns whether a primary run, watch, or benchmark request is currently active.
func is_run_active() -> bool:
	return not _active_run_request_id.is_empty() and _requests.has(_active_run_request_id)


## Switches the bridge to a new canonical project root, isolating and canceling prior requests.
func set_project_root(p_new_project_root: String, p_expected_product_version: String = "") -> void:
	if _disposed:
		return
	var canonical: String = _canonicalize_project_root(p_new_project_root)
	if canonical == _project_root:
		return
	_invalidate_session_and_cleanup(true)
	_project_root = canonical
	probe_cli(p_expected_product_version)


## Resolves and verifies the `gdtest` CLI and Godot executables for the current project root.
func probe_cli(p_expected_product_version: String = "") -> Dictionary[String, Variant]:
	if _disposed:
		return Framing.clone_dict(_cli_status)
	_cli_status = _locator.locate_and_verify(_project_root, p_expected_product_version)
	cli_status_changed.emit(Framing.clone_dict(_cli_status))
	return Framing.clone_dict(_cli_status)


## Starts an asynchronous `gdtest list --json` discovery request and returns its `request_id`.
func discover(
		p_selectors: PackedStringArray = PackedStringArray(),
		p_extra_arguments: PackedStringArray = PackedStringArray()
) -> String:
	var arguments: PackedStringArray = _build_stream_arguments(
			"list",
			p_extra_arguments,
			p_selectors,
			true
	)
	return _start_request(JsonlStreamParser.CommandKind.LIST, arguments, false)


## Starts an asynchronous `gdtest run --json` execution request and returns its `request_id`.
func run_tests(
		p_selectors: PackedStringArray = PackedStringArray(),
		p_extra_arguments: PackedStringArray = PackedStringArray()
) -> String:
	var arguments: PackedStringArray = _build_stream_arguments(
			"run",
			p_extra_arguments,
			p_selectors,
			true
	)
	return _start_request(JsonlStreamParser.CommandKind.RUN, arguments, true)


## Starts an asynchronous `gdtest watch --json` session and returns its `request_id`.
func start_watch(
		p_selectors: PackedStringArray = PackedStringArray(),
		p_watch_mode: String = "full",
		p_extra_arguments: PackedStringArray = PackedStringArray()
) -> String:
	var combined_extra_arguments: PackedStringArray = PackedStringArray()
	if not p_watch_mode.is_empty():
		combined_extra_arguments.append("--watch-mode")
		combined_extra_arguments.append(p_watch_mode)
	combined_extra_arguments.append_array(p_extra_arguments)
	var arguments: PackedStringArray = _build_stream_arguments(
			"watch",
			combined_extra_arguments,
			p_selectors,
			true
	)
	return _start_request(JsonlStreamParser.CommandKind.WATCH, arguments, true)


## Starts an asynchronous `gdtest profiles --json` enumeration request and returns its `request_id`.
func list_profiles() -> String:
	var arguments: PackedStringArray = PackedStringArray(["profiles", "--json"])
	if not _project_root.is_empty():
		arguments.append("--project")
		arguments.append(_project_root)
	return _start_request(JsonlStreamParser.CommandKind.PROFILES, arguments, false)


## Starts an asynchronous `gdtest config <subcommand> --json` request and returns its `request_id`.
func run_config(
		p_subcommand: String = "show",
		p_extra_arguments: PackedStringArray = PackedStringArray(),
		p_include_godot_override: bool = false
) -> String:
	var subcommand: String = p_subcommand.strip_edges()
	if subcommand != "show" and subcommand != "validate" and subcommand != "apply":
		return ""
	var arguments: PackedStringArray = PackedStringArray(["config", subcommand, "--json"])
	if not _project_root.is_empty():
		arguments.append("--project")
		arguments.append(_project_root)
	if subcommand == "show" and p_include_godot_override:
		var godot_path: String = str(_cli_status.get("godot_path", ""))
		if not godot_path.is_empty():
			arguments.append("--godot")
			arguments.append(godot_path)
	arguments.append_array(p_extra_arguments)
	return _start_request(JsonlStreamParser.CommandKind.CONFIG, arguments, false)


## Starts an async `gdtest bench --list --json` discovery request and returns its `request_id`.
func discover_benchmarks(
		p_selectors: PackedStringArray = PackedStringArray(),
		p_extra_arguments: PackedStringArray = PackedStringArray()
) -> String:
	var combined_extra: PackedStringArray = PackedStringArray(["--list"])
	combined_extra.append_array(p_extra_arguments)
	var arguments: PackedStringArray = _build_stream_arguments(
			"bench",
			combined_extra,
			p_selectors,
			true
	)
	return _start_request(JsonlStreamParser.CommandKind.BENCH_LIST, arguments, false)


## Starts an asynchronous `gdtest bench --json` request and returns its `request_id`.
func run_benchmarks(
		p_selectors: PackedStringArray = PackedStringArray(),
		p_extra_arguments: PackedStringArray = PackedStringArray()
) -> String:
	var arguments: PackedStringArray = _build_stream_arguments(
			"bench",
			p_extra_arguments,
			p_selectors,
			true
	)
	return _start_request(JsonlStreamParser.CommandKind.BENCH, arguments, true)


## Sends a request-scoped graceful cancel message on stdin for `p_request_id`.
func cancel_request(p_request_id: String) -> bool:
	if _disposed or not _requests.has(p_request_id):
		return false
	var entry: Dictionary[String, Variant] = _requests[p_request_id]
	if bool(entry.get("cancel_requested", false)):
		return true
	entry["cancel_requested"] = true
	entry["cancel_sent_msec"] = Time.get_ticks_msec()
	_send_cancel_payload(entry)
	var parser: JsonlStreamParser = entry["parser"] as JsonlStreamParser
	var snapshot: Dictionary[String, Variant] = parser.build_snapshot(false)
	snapshot["cancel_pending"] = true
	_emit_if_owned(entry, func() -> void: state_changed.emit(p_request_id, parser.state, snapshot))
	return true


## Cancels the currently active primary run, watch, or benchmark request.
func cancel_active() -> bool:
	if _active_run_request_id.is_empty():
		return false
	return cancel_request(_active_run_request_id)


## Cancels every live request owned by this bridge without touching unrelated CLI clients.
func stop_all(p_wait_for_exit: bool = false) -> void:
	var request_ids: Array[String] = []
	for key: String in _requests.keys():
		request_ids.append(key)
	for request_id: String in request_ids:
		cancel_request(request_id)
	if p_wait_for_exit:
		_wait_and_cleanup_entries(request_ids, _dispose_grace_msec)


## Flushes background pipe queues onto the main thread and finalizes completed requests.
func poll() -> void:
	if _disposed or _requests.is_empty():
		return
	var request_ids: Array[String] = []
	for key: String in _requests.keys():
		request_ids.append(key)
	for request_id: String in request_ids:
		if not _requests.has(request_id):
			continue
		_poll_entry(request_id)


## Invalidates all callbacks immediately, cancels owned requests, joins threads, and closes pipes.
func dispose() -> void:
	if _disposed:
		return
	_disposed = true
	_invalidate_session_and_cleanup(true)


## Checks routing metadata without copying the accumulated stream for each event.
func is_watch_request(p_request_id: String) -> bool:
	return (
			_requests.has(p_request_id)
			and _requests[p_request_id]["command_kind"] == JsonlStreamParser.CommandKind.WATCH
	)


## Returns the current snapshot for a live request, or an empty dictionary when absent.
func get_request_snapshot(p_request_id: String) -> Dictionary[String, Variant]:
	if not _requests.has(p_request_id):
		return {}
	var entry: Dictionary[String, Variant] = _requests[p_request_id]
	var parser: JsonlStreamParser = entry["parser"] as JsonlStreamParser
	var snapshot: Dictionary[String, Variant] = parser.build_snapshot()
	snapshot["cancel_pending"] = bool(entry.get("cancel_requested", false))
	return snapshot


## Returns thread-safe background pipe drain metrics for a live request (used by tests).
func get_request_drain_stats(p_request_id: String) -> Dictionary[String, Variant]:
	if not _requests.has(p_request_id):
		return {}
	var entry: Dictionary[String, Variant] = _requests[p_request_id]
	var drain_state: _PipeDrainState = entry["drain_state"] as _PipeDrainState
	drain_state.mutex.lock()
	var stats: Dictionary[String, Variant] = {
		"stdout_queued_bytes": drain_state.stdout_queued_bytes,
		"stderr_buffered_bytes": drain_state.stderr_tail_buffer.size(),
		"stderr_dropped_bytes": drain_state.stderr_dropped_bytes,
		"stderr_total_bytes": drain_state.stderr_total_bytes,
		"stdout_done": drain_state.stdout_done,
		"stderr_done": drain_state.stderr_done,
		"discard_stdout": drain_state.discard_stdout,
	}
	drain_state.mutex.unlock()
	return stats


func _next_request_id() -> String:
	_request_sequence += 1
	return "ed-%d-%d-%d" % [OS.get_process_id(), _session_token, _request_sequence]


func _build_stream_arguments(
		p_subcommand: String,
		p_extra_arguments: PackedStringArray,
		p_selectors: PackedStringArray,
		p_use_control_stdin: bool
) -> PackedStringArray:
	var arguments: PackedStringArray = PackedStringArray([p_subcommand, "--json"])
	if not _project_root.is_empty():
		arguments.append("--project")
		arguments.append(_project_root)
	var godot_path: String = str(_cli_status.get("godot_path", ""))
	if not godot_path.is_empty():
		arguments.append("--godot")
		arguments.append(godot_path)
	if p_use_control_stdin:
		arguments.append("--control-stdin")
	arguments.append_array(p_extra_arguments)
	if not p_selectors.is_empty():
		arguments.append("--")
		arguments.append_array(p_selectors)
	return arguments


func _start_request(
		p_command_kind: int,
		p_base_arguments: PackedStringArray,
		p_is_primary_run: bool
) -> String:
	if _disposed:
		return ""
	if not is_cli_ready():
		var diagnostic: Dictionary[String, Variant] = {
			"code": "bridge.cli_unavailable",
			"message": str(_cli_status.get("summary", "gdtest CLI unavailable")),
		}
		diagnostic_reported.emit("", diagnostic)
		return ""

	if p_is_primary_run and is_run_active():
		cancel_active()

	var request_id: String = _next_request_id()
	var full_arguments: PackedStringArray = PackedStringArray()
	var insert_request_id: bool = (
			p_command_kind != JsonlStreamParser.CommandKind.CONFIG
			and p_command_kind != JsonlStreamParser.CommandKind.PROFILES
	)
	if insert_request_id:
		full_arguments.append(p_base_arguments[0])
		full_arguments.append("--request-id")
		full_arguments.append(request_id)
		for index: int in range(1, p_base_arguments.size()):
			full_arguments.append(p_base_arguments[index])
	else:
		full_arguments.append_array(p_base_arguments)

	var executable_path: String = str(_cli_status.get("executable_path", ""))
	var handle: ProcessHandle = _process_adapter.spawn(executable_path, full_arguments)
	if handle == null or not handle.is_valid():
		_report_spawn_failure(request_id, executable_path)
		return ""

	var parser: JsonlStreamParser = JsonlStreamParser.new(
			p_command_kind,
			request_id if insert_request_id else "",
			_max_record_bytes,
			_max_stderr_bytes,
			_max_diagnostics,
			_max_json_nesting
	)
	var drain_state: _PipeDrainState = _PipeDrainState.new(
			handle,
			_max_record_bytes + _READ_CHUNK_BYTES,
			_max_stderr_bytes
	)
	var entry: Dictionary[String, Variant] = {
		"request_id": request_id,
		"owner_session_token": _session_token,
		"command_kind": p_command_kind,
		"is_primary_run": p_is_primary_run,
		"handle": handle,
		"parser": parser,
		"drain_state": drain_state,
		"stdout_thread": null,
		"stderr_thread": null,
		"cancel_requested": false,
		"cancel_sent_msec": 0,
		"kill_sent": false,
		"emitted_diagnostic_count": 0,
	}
	_requests[request_id] = entry
	if p_is_primary_run:
		_active_run_request_id = request_id
		if (
				p_command_kind == JsonlStreamParser.CommandKind.RUN
				or p_command_kind == JsonlStreamParser.CommandKind.WATCH
		):
			_latest_primary_request_id = request_id

	if handle.uses_background_threads():
		var stdout_thread: Thread = Thread.new()
		var stderr_thread: Thread = Thread.new()
		entry["stdout_thread"] = stdout_thread
		entry["stderr_thread"] = stderr_thread
		stdout_thread.start(_drain_stdout_worker.bind(drain_state))
		stderr_thread.start(_drain_stderr_worker.bind(drain_state))

	var initial_snapshot: Dictionary[String, Variant] = parser.build_snapshot()
	initial_snapshot["cancel_pending"] = false
	_emit_if_owned(
			entry,
			func() -> void: state_changed.emit(request_id, parser.state, initial_snapshot)
	)
	return request_id


func _report_spawn_failure(p_request_id: String, p_executable_path: String) -> void:
	_cli_status = {
		"ready": false,
		"status": CliLocator.Status.SPAWN_FAILED,
		"code": "spawn_failed",
		"executable_path": p_executable_path,
		"godot_path": str(_cli_status.get("godot_path", "")),
		"host_slice": str(_cli_status.get("host_slice", "")),
		"source": str(_cli_status.get("source", "")),
		"cli_version": str(_cli_status.get("cli_version", "")),
		"cli_build_id": str(_cli_status.get("cli_build_id", "")),
		"summary": "Failed to start gdtest CLI",
		"guidance": (
				"Could not spawn `%s`. Verify the executable exists, has execute "
				+ "permissions, and matches this host, then click Retry."
		) % p_executable_path,
		"detail": p_executable_path,
	}
	cli_status_changed.emit(Framing.clone_dict(_cli_status))
	var spawn_diagnostic: Dictionary[String, Variant] = {
		"code": "bridge.spawn_failed",
		"message": "Failed to spawn gdtest executable '%s'" % p_executable_path,
	}
	diagnostic_reported.emit(p_request_id, spawn_diagnostic)


func _poll_entry(p_request_id: String) -> void:
	if not _requests.has(p_request_id):
		return
	var entry: Dictionary[String, Variant] = _requests[p_request_id]
	var owner_session_token: int = int(entry["owner_session_token"])
	if owner_session_token != _session_token or _disposed:
		_teardown_entry(entry, true)
		_requests.erase(p_request_id)
		return

	var handle: ProcessHandle = entry["handle"] as ProcessHandle
	var parser: JsonlStreamParser = entry["parser"] as JsonlStreamParser
	var drain_state: _PipeDrainState = entry["drain_state"] as _PipeDrainState
	_apply_cancel_grace_deadline(entry, handle)
	if parser.decoder.busy():
		return
	var records: Array[Dictionary] = parser.accept_decoded(parser.decoder.take())
	if parser.has_fatal_error:
		_enable_stdout_discard(drain_state)
	var batch: Dictionary[String, Variant] = _drain_entry_pipes(handle, drain_state)
	var streams_finished: bool = bool(batch["streams_finished"])
	var stdout_chunks: Array[PackedByteArray] = batch["stdout_chunks"] as Array[PackedByteArray]
	parser.feed_stderr_drained(
			batch["stderr_tail"] as PackedByteArray,
			int(batch["stderr_dropped_bytes"])
	)

	if not stdout_chunks.is_empty() and not parser.has_fatal_error:
		if handle.uses_background_threads():
			parser.decoder.start(stdout_chunks)
			streams_finished = false
		else:
			for chunk: PackedByteArray in stdout_chunks:
				records.append_array(parser.push_stdout_chunk(chunk))
				if parser.has_fatal_error:
					_enable_stdout_discard(drain_state)
					break
	for record: Dictionary[String, Variant] in records:
		_emit_if_owned(entry, func() -> void: event_received.emit(p_request_id, record))
		if not _is_entry_live(p_request_id, owner_session_token):
			return

	_flush_new_diagnostics(entry, parser)
	if not _is_entry_live(p_request_id, owner_session_token):
		return

	if not records.is_empty() and not streams_finished:
		var live_snapshot: Dictionary[String, Variant] = parser.build_snapshot(false)
		live_snapshot["cancel_pending"] = bool(entry.get("cancel_requested", false))
		_emit_if_owned(
				entry,
				func() -> void: state_changed.emit(p_request_id, parser.state, live_snapshot)
		)
		if not _is_entry_live(p_request_id, owner_session_token):
			return

	if streams_finished and not handle.is_running():
		_finalize_entry(p_request_id, entry)


func _drain_entry_pipes(
		p_handle: ProcessHandle,
		p_drain_state: _PipeDrainState
) -> Dictionary[String, Variant]:
	var stdout_chunks: Array[PackedByteArray] = []
	if not p_handle.uses_background_threads():
		_read_direct_chunks(p_handle, p_drain_state)

	p_drain_state.mutex.lock()
	_take_stdout_slice(p_drain_state, stdout_chunks)
	var stderr_tail: PackedByteArray = p_drain_state.stderr_tail_buffer
	var stderr_dropped_bytes: int = p_drain_state.stderr_dropped_bytes
	p_drain_state.stderr_tail_buffer = PackedByteArray()
	p_drain_state.stderr_dropped_bytes = 0
	var streams_finished: bool = (
			p_drain_state.stdout_done
			and p_drain_state.stderr_done
			and p_drain_state.stdout_queue.is_empty()
	)
	p_drain_state.mutex.unlock()
	return {
		"stdout_chunks": stdout_chunks,
		"stderr_tail": stderr_tail,
		"stderr_dropped_bytes": stderr_dropped_bytes,
		"streams_finished": streams_finished,
	}


# Keep the unread suffix charged to the producer watermark. Only the parser
# interprets the bytes (including split code points and unterminated records).
static func _take_stdout_slice(p_state: _PipeDrainState, p_chunks: Array[PackedByteArray]) -> void:
	var remaining: int = _POLL_BYTES
	var lines: int = _POLL_LINES
	while remaining > 0 and lines > 0 and not p_state.stdout_queue.is_empty():
		var chunk: PackedByteArray = p_state.stdout_queue[0]
		var start: int = p_state.stdout_offset
		var end: int = mini(start + remaining, chunk.size())
		for index: int in range(start, end):
			if chunk[index] == 10:
				lines -= 1
				if lines == 0:
					end = index + 1
					break
		p_chunks.append(chunk.slice(start, end))
		remaining -= end - start
		p_state.stdout_queued_bytes -= end - start
		if end == chunk.size():
			p_state.stdout_queue.pop_front()
			p_state.stdout_offset = 0
		else:
			p_state.stdout_offset = end


func _read_direct_chunks(p_handle: ProcessHandle, p_state: _PipeDrainState) -> void:
	# Direct adapters can report exit with unread bytes, just like the readers.
	var remaining: int = _POLL_BYTES - p_state.stdout_queued_bytes
	while remaining > 0:
		var chunk: PackedByteArray = p_handle.read_stdout_chunk(mini(remaining, _READ_CHUNK_BYTES))
		if chunk.is_empty():
			p_state.stdout_done = not p_handle.is_running()
			break
		remaining -= chunk.size()
		_append_drained_stdout(p_state, chunk)
	remaining = _POLL_BYTES
	while remaining > 0:
		var chunk: PackedByteArray = p_handle.read_stderr_chunk(mini(remaining, _READ_CHUNK_BYTES))
		if chunk.is_empty():
			p_state.stderr_done = not p_handle.is_running()
			break
		remaining -= chunk.size()
		_append_drained_stderr(p_state, chunk)


func _apply_cancel_grace_deadline(
		p_entry: Dictionary[String, Variant],
		p_handle: ProcessHandle
) -> void:
	if not bool(p_entry.get("cancel_requested", false)) or bool(p_entry.get("kill_sent", false)):
		return
	var elapsed_msec: int = Time.get_ticks_msec() - int(p_entry.get("cancel_sent_msec", 0))
	if elapsed_msec < _cancel_grace_msec or not p_handle.is_running():
		return
	p_entry["kill_sent"] = true
	p_handle.close_pipes()
	p_handle.kill_process()


func _is_entry_live(p_request_id: String, p_owner_session_token: int) -> bool:
	return not _disposed and p_owner_session_token == _session_token and _requests.has(p_request_id)


static func _enable_stdout_discard(p_drain_state: _PipeDrainState) -> void:
	p_drain_state.mutex.lock()
	p_drain_state.discard_stdout = true
	p_drain_state.stdout_offset = 0
	p_drain_state.stdout_queue = [] as Array[PackedByteArray]
	p_drain_state.stdout_queued_bytes = 0
	p_drain_state.mutex.unlock()


func _finalize_entry(p_request_id: String, p_entry: Dictionary[String, Variant]) -> void:
	var handle: ProcessHandle = p_entry["handle"] as ProcessHandle
	var parser: JsonlStreamParser = p_entry["parser"] as JsonlStreamParser
	_join_entry_threads(p_entry)
	var final_exit_code: int = handle.reap_exit_code()
	handle.close_pipes()
	var cancel_requested: bool = bool(p_entry.get("cancel_requested", false))
	var final_snapshot: Dictionary[String, Variant] = parser.finalize(
			final_exit_code,
			cancel_requested
	)
	final_snapshot["cancel_pending"] = false
	_flush_new_diagnostics(p_entry, parser)

	_requests.erase(p_request_id)
	if _active_run_request_id == p_request_id:
		_active_run_request_id = ""

	_emit_if_owned(
			p_entry,
			func() -> void:
				state_changed.emit(p_request_id, parser.state, final_snapshot)
	)
	_emit_if_owned(p_entry, func() -> void: request_completed.emit(p_request_id, final_snapshot))


func _flush_new_diagnostics(
		p_entry: Dictionary[String, Variant],
		p_parser: JsonlStreamParser
) -> void:
	var diagnostics: Array[Dictionary] = p_parser.get_diagnostics()
	var already_emitted: int = int(p_entry.get("emitted_diagnostic_count", 0))
	if diagnostics.size() <= already_emitted:
		return
	var request_id: String = str(p_entry["request_id"])
	var owner_session_token: int = int(p_entry["owner_session_token"])
	p_entry["emitted_diagnostic_count"] = diagnostics.size()
	for index: int in range(already_emitted, diagnostics.size()):
		var diagnostic: Dictionary[String, Variant] = Framing.to_string_dict(diagnostics[index])
		_emit_if_owned(p_entry, func() -> void: diagnostic_reported.emit(request_id, diagnostic))
		if _disposed or owner_session_token != _session_token:
			return


func _emit_if_owned(p_entry: Dictionary[String, Variant], p_emitter: Callable) -> void:
	if _disposed:
		return
	if int(p_entry.get("owner_session_token", -1)) != _session_token:
		return
	p_emitter.call()


func _send_cancel_payload(p_entry: Dictionary[String, Variant]) -> void:
	var handle: ProcessHandle = p_entry["handle"] as ProcessHandle
	var request_id: String = str(p_entry["request_id"])
	var payload: String = JSON.stringify({ "type": "cancel", "request_id": request_id }) + "\n"
	handle.write_stdin_bytes(payload.to_utf8_buffer())


func _invalidate_session_and_cleanup(p_wait_for_exit: bool) -> void:
	_session_token += 1
	_active_run_request_id = ""
	_latest_primary_request_id = ""
	var request_ids: Array[String] = []
	for key: String in _requests.keys():
		request_ids.append(key)
	if request_ids.is_empty():
		return
	for request_id: String in request_ids:
		var entry: Dictionary[String, Variant] = _requests[request_id]
		entry["cancel_requested"] = true
		entry["cancel_sent_msec"] = Time.get_ticks_msec()
		_send_cancel_payload(entry)
	if p_wait_for_exit:
		_wait_and_cleanup_entries(request_ids, _dispose_grace_msec)
	else:
		for request_id: String in request_ids:
			if _requests.has(request_id):
				_teardown_entry(_requests[request_id], true)
				_requests.erase(request_id)


func _wait_and_cleanup_entries(p_request_ids: Array[String], p_grace_msec: int) -> void:
	var deadline_msec: int = Time.get_ticks_msec() + maxi(0, p_grace_msec)
	while true:
		var any_running: bool = false
		for request_id: String in p_request_ids:
			if not _requests.has(request_id):
				continue
			var entry: Dictionary[String, Variant] = _requests[request_id]
			var handle: ProcessHandle = entry["handle"] as ProcessHandle
			if handle.is_running():
				any_running = true
		if not any_running:
			break
		if Time.get_ticks_msec() >= deadline_msec:
			break
		OS.delay_msec(5)

	for request_id: String in p_request_ids:
		if not _requests.has(request_id):
			continue
		var entry: Dictionary[String, Variant] = _requests[request_id]
		_teardown_entry(entry, true)
		_requests.erase(request_id)
		if _active_run_request_id == request_id:
			_active_run_request_id = ""


func _teardown_entry(p_entry: Dictionary[String, Variant], p_force_kill_if_running: bool) -> void:
	var handle: ProcessHandle = p_entry["handle"] as ProcessHandle
	var drain_state: _PipeDrainState = p_entry["drain_state"] as _PipeDrainState
	drain_state.mutex.lock()
	drain_state.stop_threads = true
	drain_state.mutex.unlock()
	if p_force_kill_if_running and handle.is_running():
		handle.close_pipes()
		handle.kill_process()
		var kill_deadline: int = Time.get_ticks_msec() + 500
		while handle.is_running() and Time.get_ticks_msec() < kill_deadline:
			OS.delay_msec(2)
	_join_entry_threads(p_entry)
	handle.reap_exit_code()
	handle.close_pipes()


func _join_entry_threads(p_entry: Dictionary[String, Variant]) -> void:
	var parser: JsonlStreamParser = p_entry["parser"]
	parser.decoder.take()
	var stdout_variant: Variant = p_entry.get("stdout_thread")
	if stdout_variant is Thread:
		var stdout_thread: Thread = stdout_variant as Thread
		if stdout_thread.is_started():
			stdout_thread.wait_to_finish()
		p_entry["stdout_thread"] = null
	var stderr_variant: Variant = p_entry.get("stderr_thread")
	if stderr_variant is Thread:
		var stderr_thread: Thread = stderr_variant as Thread
		if stderr_thread.is_started():
			stderr_thread.wait_to_finish()
		p_entry["stderr_thread"] = null


func _drain_stdout_worker(p_state: _PipeDrainState) -> void:
	var handle: ProcessHandle = p_state.handle
	while true:
		var control: int = _check_stdout_drain_control(p_state)
		if control == _DRAIN_STOP:
			break
		if control == _DRAIN_BACKPRESSURE:
			OS.delay_msec(_THREAD_IDLE_SLEEP_MSEC)
			continue
		var chunk: PackedByteArray = handle.read_stdout_chunk(_READ_CHUNK_BYTES)
		if not chunk.is_empty():
			_append_drained_stdout(p_state, chunk)
			continue
		if not handle.is_running():
			_drain_stdout_to_eof(p_state, handle)
			break
		OS.delay_msec(_THREAD_IDLE_SLEEP_MSEC)
	p_state.mutex.lock()
	p_state.stdout_done = true
	p_state.mutex.unlock()


func _drain_stdout_to_eof(p_state: _PipeDrainState, p_handle: ProcessHandle) -> void:
	while true:
		var control: int = _check_stdout_drain_control(p_state)
		if control == _DRAIN_STOP:
			return
		if control == _DRAIN_BACKPRESSURE:
			OS.delay_msec(_THREAD_IDLE_SLEEP_MSEC)
			continue
		var tail: PackedByteArray = p_handle.read_stdout_chunk(_READ_CHUNK_BYTES)
		if tail.is_empty():
			return
		_append_drained_stdout(p_state, tail)


func _drain_stderr_worker(p_state: _PipeDrainState) -> void:
	var handle: ProcessHandle = p_state.handle
	while true:
		if _is_drain_stopped(p_state):
			break
		var chunk: PackedByteArray = handle.read_stderr_chunk(_READ_CHUNK_BYTES)
		if not chunk.is_empty():
			_append_drained_stderr(p_state, chunk)
			continue
		if not handle.is_running():
			while not _is_drain_stopped(p_state):
				var tail: PackedByteArray = handle.read_stderr_chunk(_READ_CHUNK_BYTES)
				if tail.is_empty():
					break
				_append_drained_stderr(p_state, tail)
			break
		OS.delay_msec(_THREAD_IDLE_SLEEP_MSEC)
	p_state.mutex.lock()
	p_state.stderr_done = true
	p_state.mutex.unlock()


static func _is_drain_stopped(p_state: _PipeDrainState) -> bool:
	p_state.mutex.lock()
	var stopped: bool = p_state.stop_threads
	p_state.mutex.unlock()
	return stopped


static func _check_stdout_drain_control(p_state: _PipeDrainState) -> int:
	p_state.mutex.lock()
	var result: int = _DRAIN_CONTINUE
	if p_state.stop_threads:
		result = _DRAIN_STOP
	elif (
			not p_state.discard_stdout
			and p_state.stdout_queued_bytes >= p_state.max_stdout_queue_bytes
	):
		result = _DRAIN_BACKPRESSURE
	p_state.mutex.unlock()
	return result


static func _append_drained_stdout(p_state: _PipeDrainState, p_chunk: PackedByteArray) -> void:
	p_state.mutex.lock()
	if not p_state.discard_stdout:
		p_state.stdout_queue.append(p_chunk)
		p_state.stdout_queued_bytes += p_chunk.size()
	p_state.mutex.unlock()


static func _append_drained_stderr(p_state: _PipeDrainState, p_chunk: PackedByteArray) -> void:
	p_state.mutex.lock()
	var previous_size: int = p_state.stderr_tail_buffer.size()
	var updated: Dictionary[String, Variant] = Framing.append_bounded_tail(
			p_state.stderr_tail_buffer,
			p_chunk,
			p_state.max_stderr_bytes
	)
	p_state.stderr_tail_buffer = updated["tail"] as PackedByteArray
	p_state.stderr_total_bytes += p_chunk.size()
	var newly_dropped: int = previous_size + p_chunk.size() - p_state.stderr_tail_buffer.size()
	if newly_dropped > 0:
		p_state.stderr_dropped_bytes += newly_dropped
	p_state.mutex.unlock()


static func _canonicalize_project_root(p_root: String) -> String:
	var candidate: String = p_root.strip_edges()
	if candidate.is_empty():
		candidate = ProjectSettings.globalize_path("res://")
	elif candidate.begins_with("res://") or candidate.begins_with("user://"):
		candidate = ProjectSettings.globalize_path(candidate)
	return candidate.simplify_path().rstrip("/\\")
