## Process handle contract wrapping a live OS pipe process or deterministic test double.
@tool
extends RefCounted

var _pid: int = -1
var _stdio: FileAccess
var _stderr: FileAccess
var _stdio_mutex: Mutex = Mutex.new()
var _stderr_mutex: Mutex = Mutex.new()
var _lifecycle_mutex: Mutex = Mutex.new()
var _pipes_closed: bool = false
var _reaped: bool = false
var _exit_code: int = -1
var _kill_called: bool = false


func _init(p_pid: int = -1, p_stdio: FileAccess = null, p_stderr: FileAccess = null) -> void:
	_pid = p_pid
	_stdio = p_stdio
	_stderr = p_stderr


## Returns whether this handle represents a validly spawned process with open pipes.
func is_valid() -> bool:
	return _pid > 0 and _stdio != null and _stderr != null


## Returns whether background reader threads should be started for this handle.
func uses_background_threads() -> bool:
	return true


## Returns the OS process identifier, or `-1` when unavailable.
func get_pid() -> int:
	return _pid


## Reads up to `p_max_bytes` from stdout without blocking the calling thread.
func read_stdout_chunk(p_max_bytes: int = 16384) -> PackedByteArray:
	_stdio_mutex.lock()
	var chunk: PackedByteArray = PackedByteArray()
	if not _pipes_closed and _stdio != null and _stdio.is_open():
		chunk = _stdio.get_buffer(p_max_bytes)
	_stdio_mutex.unlock()
	return chunk


## Reads up to `p_max_bytes` from stderr without blocking the calling thread.
func read_stderr_chunk(p_max_bytes: int = 16384) -> PackedByteArray:
	_stderr_mutex.lock()
	var chunk: PackedByteArray = PackedByteArray()
	if not _pipes_closed and _stderr != null and _stderr.is_open():
		chunk = _stderr.get_buffer(p_max_bytes)
	_stderr_mutex.unlock()
	return chunk


## Writes raw bytes to the process stdin pipe and flushes them safely.
func write_stdin_bytes(p_bytes: PackedByteArray) -> bool:
	_stdio_mutex.lock()
	var wrote: bool = false
	if not _pipes_closed and _stdio != null and _stdio.is_open():
		wrote = _stdio.store_buffer(p_bytes)
		_stdio.flush()
	_stdio_mutex.unlock()
	return wrote


## Returns whether the child process is still running.
func is_running() -> bool:
	_lifecycle_mutex.lock()
	if _reaped or _pid <= 0:
		_lifecycle_mutex.unlock()
		return false
	var running: bool = OS.is_process_running(_pid)
	if not running:
		_exit_code = OS.get_process_exit_code(_pid)
		_reaped = true
	_lifecycle_mutex.unlock()
	return running


## Reaps the child process exactly once and returns its exit code, or `-1` while still running.
func reap_exit_code() -> int:
	_lifecycle_mutex.lock()
	if _reaped:
		var cached: int = _exit_code
		_lifecycle_mutex.unlock()
		return cached
	if _pid <= 0:
		_reaped = true
		_exit_code = -1
		_lifecycle_mutex.unlock()
		return -1
	if OS.is_process_running(_pid):
		_lifecycle_mutex.unlock()
		return -1
	_exit_code = OS.get_process_exit_code(_pid)
	_reaped = true
	var final_code: int = _exit_code
	_lifecycle_mutex.unlock()
	return final_code


## Forcibly terminates the child process if it has not already exited or been reaped.
func kill_process() -> void:
	_lifecycle_mutex.lock()
	if _reaped or _pid <= 0 or _kill_called:
		_lifecycle_mutex.unlock()
		return
	_kill_called = true
	if OS.is_process_running(_pid):
		OS.kill(_pid)
	_lifecycle_mutex.unlock()


## Closes stdout/stdin and stderr pipes safely once.
func close_pipes() -> void:
	_stdio_mutex.lock()
	_stderr_mutex.lock()
	if not _pipes_closed:
		_pipes_closed = true
		if _stdio != null and _stdio.is_open():
			_stdio.close()
		if _stderr != null and _stderr.is_open():
			_stderr.close()
	_stderr_mutex.unlock()
	_stdio_mutex.unlock()
