## Injectable process spawner wrapping `OS.execute_with_pipe` without shell interpolation.
@tool
extends RefCounted

## Pure typed dictionary helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")
## Process handle contract script.
const ProcessHandle = preload("res://addons/gdtest_editor/process_handle.gd")

var _spawn_override: Callable = Callable()


## Installs a deterministic spawn callable `(executable, arguments) -> ProcessHandle` for tests.
func set_spawn_override(p_callable: Callable) -> void:
	_spawn_override = p_callable


## Clears any test spawn override so spawns use `OS.execute_with_pipe`.
func clear_spawn_override() -> void:
	_spawn_override = Callable()


## Spawns `p_executable` with explicit `PackedStringArray` arguments and non-blocking pipes.
func spawn(p_executable: String, p_arguments: PackedStringArray) -> ProcessHandle:
	if _spawn_override.is_valid():
		var custom_handle: Variant = _spawn_override.call(p_executable, p_arguments)
		if custom_handle is ProcessHandle:
			return custom_handle as ProcessHandle
		return null
	if p_executable.is_empty():
		return null
	var pipe_info: Dictionary[String, Variant] = Framing.to_string_dict(
			OS.execute_with_pipe(p_executable, p_arguments, false)
	)
	if pipe_info.is_empty():
		return null
	var pid: int = int(pipe_info.get("pid", -1))
	var stdio_variant: Variant = pipe_info.get("stdio")
	var stderr_variant: Variant = pipe_info.get("stderr")
	if pid <= 0 or not stdio_variant is FileAccess or not stderr_variant is FileAccess:
		return null
	return ProcessHandle.new(pid, stdio_variant as FileAccess, stderr_variant as FileAccess)
