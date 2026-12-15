## Executable locator and version verifier for the gdtest CLI and Godot 4.7 binary.
@tool
extends RefCounted

## Availability states reported when resolving and probing the gdtest CLI executable.
enum Status {
	READY,
	MISSING_EXECUTABLE,
	UNSUPPORTED_HOST,
	NOT_EXECUTABLE,
	BAD_VERSION,
	SPAWN_FAILED,
}

## Pure typed dictionary helper script.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

## Environment variable with highest priority override for the editor bridge executable.
const ENV_EDITOR_BIN: String = "GDTEST_EDITOR_BIN"
## Secondary environment variable override for the gdtest CLI executable.
const ENV_CLI_BIN: String = "GDTEST_BIN"

const _SUPPORTED_HOSTS: Dictionary[String, String] = {
	"macOS:arm64": "macos-arm64",
	"macOS:x86_64": "macos-x86_64",
	"macOS:amd64": "macos-x86_64",
	"Linux:arm64": "linux-arm64",
	"Linux:aarch64": "linux-arm64",
	"Linux:x86_64": "linux-x86_64",
	"Linux:amd64": "linux-x86_64",
}

const _WRAPPER_MARKER: String = "$script_dir/bin/$binary"

var _environment_overrides: Dictionary[String, String] = {}
var _use_environment_overrides: bool = false
var _version_probe_callable: Callable = Callable()
var _host_override: String = ""
var _godot_path_override: String = ""


## Configures deterministic overrides for unit and harness tests without mutating OS state.
func configure_test_overrides(
		p_environment: Dictionary[String, String],
		p_version_probe_callable: Callable = Callable(),
		p_host_slice: String = "",
		p_godot_path: String = ""
) -> void:
	_environment_overrides = p_environment.duplicate()
	_use_environment_overrides = true
	_version_probe_callable = p_version_probe_callable
	_host_override = p_host_slice
	_godot_path_override = p_godot_path


## Clears any test overrides and restores live OS environment and version probing.
func clear_test_overrides() -> void:
	_environment_overrides.clear()
	_use_environment_overrides = false
	_version_probe_callable = Callable()
	_host_override = ""
	_godot_path_override = ""


## Resolves the host slice name (`macos-arm64`, `macos-x86_64`, `linux-arm64`, `linux-x86_64`).
func detect_host_slice() -> String:
	if not _host_override.is_empty():
		return _host_override
	var os_name: String = OS.get_name()
	var architecture_name: String = Engine.get_architecture_name()
	var host_key: String = "%s:%s" % [os_name, architecture_name]
	return _SUPPORTED_HOSTS.get(host_key, "")


## Resolves the active Godot executable path so `--godot` targets the running editor binary.
func resolve_godot_executable() -> String:
	if not _godot_path_override.is_empty():
		return _godot_path_override
	return OS.get_executable_path()


## Locates and verifies the `gdtest` CLI executable for `p_project_root` without shell commands.
func locate_and_verify(
		p_project_root: String,
		p_expected_product_version: String = ""
) -> Dictionary[String, Variant]:
	var host_slice: String = detect_host_slice()
	var godot_path: String = resolve_godot_executable()
	if host_slice.is_empty():
		var host_label: String = "%s/%s" % [OS.get_name(), Engine.get_architecture_name()]
		return _make_result(
				Status.UNSUPPORTED_HOST,
				"unsupported_host",
				"",
				godot_path,
				"",
				"",
				"",
				"",
				"Unsupported host platform",
				(
						"gdtest editor supports macos-arm64, macos-x86_64, linux-arm64, and "
						+ "linux-x86_64. Detected %s." % host_label
				),
				host_label
		)

	var candidate: Dictionary[String, Variant] = _resolve_candidate_executable(
			p_project_root,
			host_slice
	)
	var candidate_status: int = int(candidate.get("status", Status.MISSING_EXECUTABLE))
	if candidate_status != Status.READY:
		return _make_result(
				candidate_status,
				str(candidate.get("code", "missing_executable")),
				str(candidate.get("path", "")),
				godot_path,
				host_slice,
				str(candidate.get("source", "")),
				"",
				"",
				str(candidate.get("summary", "gdtest CLI executable not found")),
				str(candidate.get("guidance", "")),
				str(candidate.get("detail", ""))
		)

	var executable_path: String = str(candidate.get("path", ""))
	var source: String = str(candidate.get("source", ""))
	return verify_cli_version(
			executable_path,
			p_expected_product_version,
			godot_path,
			host_slice,
			source
	)


## Runs `gdtest version` directly (without shell interpolation) and validates compatibility.
func verify_cli_version(
		p_executable_path: String,
		p_expected_product_version: String = "",
		p_godot_path: String = "",
		p_host_slice: String = "",
		p_source: String = ""
) -> Dictionary[String, Variant]:
	var godot_path: String = (
			p_godot_path if not p_godot_path.is_empty()
			else resolve_godot_executable()
	)
	var host_slice: String = p_host_slice if not p_host_slice.is_empty() else detect_host_slice()
	var probe_result: Dictionary[String, Variant] = _execute_version_probe(p_executable_path)
	var exit_code: int = int(probe_result.get("exit_code", -1))
	var output_text: String = str(probe_result.get("output", "")).strip_edges()
	if exit_code != 0:
		var error_detail: String = (
				output_text if not output_text.is_empty()
				else "exit code %d" % exit_code
		)
		return _make_result(
				Status.SPAWN_FAILED,
				"spawn_failed",
				p_executable_path,
				godot_path,
				host_slice,
				p_source,
				"",
				"",
				"Failed to run gdtest CLI",
				(
						"Could not execute `%s version` (%s). Verify the binary is valid for %s, "
						+ "then click Retry."
				) % [p_executable_path, error_detail, host_slice],
				error_detail
		)

	var parsed: Dictionary[String, Variant] = parse_version_output(output_text)
	if not bool(parsed.get("valid", false)):
		return _make_result(
				Status.BAD_VERSION,
				"bad_version",
				p_executable_path,
				godot_path,
				host_slice,
				p_source,
				"",
				"",
				"Incompatible gdtest CLI version",
				(
						"Executable at %s returned unexpected version output (`%s`). "
						+ "Install a matching gdtest CLI and click Retry."
				) % [p_executable_path, output_text.left(120)],
				output_text.left(200)
		)

	var cli_version: String = str(parsed.get("version", ""))
	var cli_build_id: String = str(parsed.get("build_id", ""))
	if not p_expected_product_version.is_empty() and cli_version != p_expected_product_version:
		return _make_result(
				Status.BAD_VERSION,
				"version_mismatch",
				p_executable_path,
				godot_path,
				host_slice,
				p_source,
				cli_version,
				cli_build_id,
				"Incompatible gdtest CLI version",
				(
						"Detected CLI %s at %s, but this project's editor/runtime requires %s. "
						+ "Update the gdtest CLI, runtime, or editor plugin so all match, then click Retry."
				) % [cli_version, p_executable_path, p_expected_product_version],
				"cli=%s runtime=%s" % [cli_version, p_expected_product_version]
		)

	return _make_result(
			Status.READY,
			"ready",
			p_executable_path,
			godot_path,
			host_slice,
			p_source,
			cli_version,
			cli_build_id,
			"gdtest CLI ready",
			"",
			"%s (%s)" % [cli_version, cli_build_id]
	)


## Parses a `gdtest version` output line (`gdtest <version> (<build>)`).
static func parse_version_output(p_output: String) -> Dictionary[String, Variant]:
	var first_line: String = p_output.strip_edges().split("\n")[0].strip_edges()
	if not first_line.begins_with("gdtest "):
		return { "valid": false, "version": "", "build_id": "" }
	var remainder: String = first_line.substr("gdtest ".length()).strip_edges()
	if remainder.is_empty():
		return { "valid": false, "version": "", "build_id": "" }
	var open_parenthesis: int = remainder.find("(")
	var version_token: String = remainder
	var build_id: String = ""
	if open_parenthesis >= 0:
		version_token = remainder.substr(0, open_parenthesis).strip_edges()
		var close_parenthesis: int = remainder.find(")", open_parenthesis + 1)
		if close_parenthesis > open_parenthesis:
			build_id = remainder.substr(
					open_parenthesis + 1,
					close_parenthesis - open_parenthesis - 1
			).strip_edges()
	if version_token.is_empty() or version_token.contains(" "):
		return { "valid": false, "version": "", "build_id": "" }
	return { "valid": true, "version": version_token, "build_id": build_id }


func _resolve_candidate_executable(
		p_project_root: String,
		p_host_slice: String
) -> Dictionary[String, Variant]:
	var environment_candidate: Dictionary[String, Variant] = _resolve_environment_override()
	if not environment_candidate.is_empty():
		return environment_candidate
	var project_candidate: Dictionary[String, Variant] = _resolve_project_executable(
			p_project_root,
			p_host_slice
	)
	if not project_candidate.is_empty():
		return project_candidate
	var path_candidate: Dictionary[String, Variant] = _resolve_path_executable()
	if not path_candidate.is_empty():
		return path_candidate
	return {
		"status": Status.MISSING_EXECUTABLE,
		"code": "missing_executable",
		"path": "",
		"source": "",
		"summary": "gdtest CLI executable not found",
		"guidance": (
				"Searched addons/gdtest/bin/%s/gdtest, PATH, and %s / %s. "
				+ "Install the packaged host slice with `gpm install` or place `gdtest` on PATH, "
				+ "then click Retry."
		) % [p_host_slice, ENV_EDITOR_BIN, ENV_CLI_BIN],
		"detail": "host=%s" % p_host_slice,
	}


func _resolve_environment_override() -> Dictionary[String, Variant]:
	for environment_name: String in [ENV_EDITOR_BIN, ENV_CLI_BIN]:
		var override_path: String = _get_environment(environment_name).strip_edges()
		if not override_path.is_empty():
			return _validate_explicit_path(override_path, environment_name)
	return {}


func _resolve_project_executable(
		p_project_root: String,
		p_host_slice: String
) -> Dictionary[String, Variant]:
	var clean_root: String = p_project_root.rstrip("/\\")
	if clean_root.is_empty():
		return {}
	var slice_binary: String = clean_root.path_join("addons/gdtest/bin/%s/gdtest" % p_host_slice)
	if FileAccess.file_exists(slice_binary):
		return _check_project_binary(slice_binary, "project_bin")
	var root_binary: String = clean_root.path_join("addons/gdtest/gdtest")
	if FileAccess.file_exists(root_binary) and not _is_unpopulated_wrapper(root_binary):
		return _check_project_binary(root_binary, "project_root")
	return {}


func _check_project_binary(p_binary_path: String, p_source: String) -> Dictionary[String, Variant]:
	if _is_executable_file(p_binary_path):
		return { "status": Status.READY, "path": p_binary_path, "source": p_source }
	return {
		"status": Status.NOT_EXECUTABLE,
		"code": "not_executable",
		"path": p_binary_path,
		"source": p_source,
		"summary": "gdtest CLI is not executable",
		"guidance": (
				"Found %s, but it does not have execute permission. "
				+ "Run `chmod +x` or reinstall via `gpm install`, then click Retry."
		) % p_binary_path,
		"detail": p_binary_path,
	}


func _resolve_path_executable() -> Dictionary[String, Variant]:
	var path_environment: String = _get_environment("PATH")
	var separator: String = ";" if OS.get_name() == "Windows" else ":"
	for raw_directory: String in path_environment.split(separator):
		var directory: String = raw_directory.strip_edges()
		if directory.is_empty():
			continue
		var candidate_path: String = directory.path_join("gdtest")
		if FileAccess.file_exists(candidate_path) and _is_executable_file(candidate_path):
			return { "status": Status.READY, "path": candidate_path, "source": "path" }
	return {}


func _validate_explicit_path(
		p_path: String,
		p_environment_name: String
) -> Dictionary[String, Variant]:
	if DirAccess.dir_exists_absolute(p_path):
		return {
			"status": Status.NOT_EXECUTABLE,
			"code": "override_is_directory",
			"path": p_path,
			"source": "env",
			"summary": "Invalid gdtest CLI override",
			"guidance": (
					"%s points to a directory (%s). Set it to the gdtest executable, "
					+ "then click Retry."
			) % [p_environment_name, p_path],
			"detail": "%s=%s" % [p_environment_name, p_path],
		}
	if not FileAccess.file_exists(p_path):
		return {
			"status": Status.MISSING_EXECUTABLE,
			"code": "override_missing",
			"path": p_path,
			"source": "env",
			"summary": "Configured gdtest CLI not found",
			"guidance": (
					"%s points to missing path %s. Verify the path or clear %s, "
					+ "then click Retry."
			) % [p_environment_name, p_path, p_environment_name],
			"detail": "%s=%s" % [p_environment_name, p_path],
		}
	if not _is_executable_file(p_path):
		return {
			"status": Status.NOT_EXECUTABLE,
			"code": "not_executable",
			"path": p_path,
			"source": "env",
			"summary": "Configured gdtest CLI is not executable",
			"guidance": (
					"%s points to %s without execute permission. Run `chmod +x`, "
					+ "then click Retry."
			) % [p_environment_name, p_path],
			"detail": "%s=%s" % [p_environment_name, p_path],
		}
	return { "status": Status.READY, "path": p_path, "source": "env" }


func _execute_version_probe(p_executable_path: String) -> Dictionary[String, Variant]:
	if _version_probe_callable.is_valid():
		var fake_result: Variant = _version_probe_callable.call(p_executable_path)
		if typeof(fake_result) == TYPE_DICTIONARY:
			return Framing.to_string_dict(fake_result)
		return { "exit_code": -1, "output": "invalid test version probe response" }
	var output_lines: Array[Variant] = []
	var exit_code: int = OS.execute(
			p_executable_path,
			PackedStringArray(["version"]),
			output_lines,
			true,
			false
	)
	var joined: String = ""
	for line_variant: Variant in output_lines:
		joined += str(line_variant)
	return { "exit_code": exit_code, "output": joined }


func _get_environment(p_key: String) -> String:
	if _use_environment_overrides:
		return _environment_overrides.get(p_key, "")
	if OS.has_environment(p_key):
		return OS.get_environment(p_key)
	return ""


static func _is_executable_file(p_path: String) -> bool:
	if DirAccess.dir_exists_absolute(p_path):
		return false
	if not FileAccess.file_exists(p_path):
		return false
	if OS.get_name() == "Windows":
		return true
	var permissions: int = FileAccess.get_unix_permissions(p_path)
	if permissions < 0:
		return false
	return permissions & 0x49 != 0


static func _is_unpopulated_wrapper(p_path: String) -> bool:
	var file_handle: FileAccess = FileAccess.open(p_path, FileAccess.READ)
	if file_handle == null:
		return false
	var head: PackedByteArray = file_handle.get_buffer(512)
	file_handle.close()
	if head.size() < 2 or head[0] != 35 or head[1] != 33:
		return false
	return _contains_ascii_bytes(head, _WRAPPER_MARKER.to_utf8_buffer())


static func _contains_ascii_bytes(p_haystack: PackedByteArray, p_needle: PackedByteArray) -> bool:
	var needle_size: int = p_needle.size()
	if needle_size == 0 or p_haystack.size() < needle_size:
		return false
	var limit: int = p_haystack.size() - needle_size + 1
	var first_byte: int = p_needle[0]
	for start_index: int in range(limit):
		if p_haystack[start_index] != first_byte:
			continue
		var matched: bool = true
		for offset: int in range(1, needle_size):
			if p_haystack[start_index + offset] != p_needle[offset]:
				matched = false
				break
		if matched:
			return true
	return false


static func _make_result(
		p_status: int,
		p_code: String,
		p_executable_path: String,
		p_godot_path: String,
		p_host_slice: String,
		p_source: String,
		p_cli_version: String,
		p_cli_build_id: String,
		p_summary: String,
		p_guidance: String,
		p_detail: String
) -> Dictionary[String, Variant]:
	return {
		"ready": p_status == Status.READY,
		"status": p_status,
		"code": p_code,
		"executable_path": p_executable_path,
		"godot_path": p_godot_path,
		"host_slice": p_host_slice,
		"source": p_source,
		"cli_version": p_cli_version,
		"cli_build_id": p_cli_build_id,
		"summary": p_summary,
		"guidance": p_guidance,
		"detail": p_detail,
	}
