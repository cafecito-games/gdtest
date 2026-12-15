## Read-only runtime version and protocol inspector for the gdtest editor plugin.
@tool
extends RefCounted

## Health states reported when checking the project's gdtest runtime.
enum Status { READY, MISSING_RUNTIME, INCOMPATIBLE_RUNTIME }

## Product version embedded in this editor plugin release.
const EDITOR_PRODUCT_VERSION: String = "0.0.0-dev"
## Expected daemon-to-worker protocol version supported by this editor plugin.
const EXPECTED_WORKER_PROTOCOL_VERSION: int = 6
## Default project-relative path to the runtime version declaration script.
const DEFAULT_VERSION_SCRIPT_PATH: String = "res://addons/gdtest/version.gd"
## Default project-relative path to the gpm addon manifest.
const DEFAULT_GPM_MANIFEST_PATH: String = "res://addons.toml"

const _PRODUCT_VERSION_PREFIX: String = 'const PRODUCT_VERSION: String = "'
const _PROTOCOL_VERSION_PREFIX: String = "const WORKER_PROTOCOL_VERSION: int = "

## Overall compatibility status from the probe.
var status: Status:
	get:
		return _status

## Product version declared by `addons/gdtest/version.gd`, or empty when unavailable.
var detected_product_version: String:
	get:
		return _detected_product_version

## Protocol version declared by `addons/gdtest/version.gd`, or `-1` when unavailable.
var detected_protocol_version: int:
	get:
		return _detected_protocol_version

## Product version expected by this editor plugin.
var expected_product_version: String:
	get:
		return _expected_product_version

## Protocol version expected by this editor plugin.
var expected_protocol_version: int:
	get:
		return _expected_protocol_version

## Short headline describing the runtime state.
var summary: String:
	get:
		return _summary

## Actionable remediation guidance for missing or incompatible runtimes.
var guidance: String:
	get:
		return _guidance

## Path inspected for the runtime version script.
var version_script_path: String:
	get:
		return _version_script_path

var _status: Status = Status.MISSING_RUNTIME
var _detected_product_version: String = ""
var _detected_protocol_version: int = -1
var _expected_product_version: String = EDITOR_PRODUCT_VERSION
var _expected_protocol_version: int = EXPECTED_WORKER_PROTOCOL_VERSION
var _summary: String = ""
var _guidance: String = ""
var _version_script_path: String = DEFAULT_VERSION_SCRIPT_PATH


func _init(
		p_status: Status = Status.MISSING_RUNTIME,
		p_detected_product_version: String = "",
		p_detected_protocol_version: int = -1,
		p_expected_protocol_version: int = EXPECTED_WORKER_PROTOCOL_VERSION,
		p_summary: String = "",
		p_guidance: String = "",
		p_version_script_path: String = DEFAULT_VERSION_SCRIPT_PATH,
		p_expected_product_version: String = EDITOR_PRODUCT_VERSION
) -> void:
	_status = p_status
	_detected_product_version = p_detected_product_version
	_detected_protocol_version = p_detected_protocol_version
	_expected_product_version = p_expected_product_version
	_expected_protocol_version = p_expected_protocol_version
	_summary = p_summary
	_guidance = p_guidance
	_version_script_path = p_version_script_path


## Returns whether the installed runtime matches this editor plugin's protocol.
func is_ready() -> bool:
	return _status == Status.READY


## Inspects `addons/gdtest/version.gd` as plain text without loading or executing scripts.
func inspect(
		p_version_script_path: String = DEFAULT_VERSION_SCRIPT_PATH,
		p_gpm_manifest_path: String = DEFAULT_GPM_MANIFEST_PATH
) -> void:
	_version_script_path = p_version_script_path
	_expected_product_version = EDITOR_PRODUCT_VERSION
	_expected_protocol_version = EXPECTED_WORKER_PROTOCOL_VERSION
	var gpm_managed: bool = _is_gpm_managed(p_gpm_manifest_path)
	if not FileAccess.file_exists(p_version_script_path):
		_status = Status.MISSING_RUNTIME
		_detected_product_version = ""
		_detected_protocol_version = -1
		_summary = "gdtest runtime not found"
		_guidance = _missing_runtime_guidance(gpm_managed)
		return
	var file_handle: FileAccess = FileAccess.open(p_version_script_path, FileAccess.READ)
	if file_handle == null:
		_status = Status.INCOMPATIBLE_RUNTIME
		_detected_product_version = ""
		_detected_protocol_version = -1
		_summary = "Unable to read gdtest runtime metadata"
		_guidance = (
				"Could not open %s. Verify file permissions or reinstall "
				+ "the gdtest runtime."
		) % p_version_script_path
		return
	var content: String = file_handle.get_as_text()
	file_handle.close()
	var parsed_product_version: String = _parse_product_version(content)
	var parsed_protocol_version: int = _parse_protocol_version(content)
	_detected_product_version = parsed_product_version
	_detected_protocol_version = parsed_protocol_version
	if parsed_product_version.is_empty() or parsed_protocol_version < 0:
		var repair_step: String = _incompatible_runtime_guidance(gpm_managed)
		_status = Status.INCOMPATIBLE_RUNTIME
		_summary = "Unreadable gdtest runtime version metadata"
		_guidance = "Expected PRODUCT_VERSION and WORKER_PROTOCOL_VERSION in %s. %s" % [
			p_version_script_path,
			repair_step,
		]
		return
	if parsed_protocol_version != EXPECTED_WORKER_PROTOCOL_VERSION:
		var update_step: String = _incompatible_runtime_guidance(gpm_managed)
		_status = Status.INCOMPATIBLE_RUNTIME
		_summary = "Incompatible gdtest runtime version"
		_guidance = (
				"Detected runtime %s (protocol v%d), but this editor plugin requires "
				+ "protocol v%d. %s"
		) % [
			parsed_product_version,
			parsed_protocol_version,
			EXPECTED_WORKER_PROTOCOL_VERSION,
			update_step,
		]
		return
	if parsed_product_version != _expected_product_version:
		var version_update_step: String = _incompatible_runtime_guidance(gpm_managed)
		_status = Status.INCOMPATIBLE_RUNTIME
		_summary = "Incompatible gdtest runtime version"
		_guidance = "Detected runtime %s, but gdtest_editor %s requires matching gdtest %s. %s" % [
			parsed_product_version,
			_expected_product_version,
			_expected_product_version,
			version_update_step,
		]
		return
	_status = Status.READY
	_summary = "gdtest runtime ready"
	_guidance = ""


static func _is_gpm_managed(p_gpm_manifest_path: String) -> bool:
	if p_gpm_manifest_path.is_empty() or not FileAccess.file_exists(p_gpm_manifest_path):
		return false
	var file_handle: FileAccess = FileAccess.open(p_gpm_manifest_path, FileAccess.READ)
	if file_handle == null:
		return false
	var content: String = file_handle.get_as_text()
	file_handle.close()
	var lines: PackedStringArray = content.split("\n")
	for line: String in lines:
		if line.strip_edges() == "[addons.gdtest]":
			return true
	return false


static func _missing_runtime_guidance(p_gpm_managed: bool) -> String:
	if p_gpm_managed:
		return (
				"This project declares gdtest in addons.toml, but "
				+ "res://addons/gdtest/version.gd is missing. "
				+ "Run `gpm install` in the project directory, then re-check the runtime."
		)
	return (
			"Install the gdtest runtime at res://addons/gdtest/ before running tests. "
			+ "Run `gdtest init` (for standalone installs) or add gdtest with `gpm`, "
			+ "then re-check the runtime."
	)


static func _incompatible_runtime_guidance(p_gpm_managed: bool) -> String:
	if p_gpm_managed:
		return "Run `gpm update gdtest` to align the runtime and editor plugin, then re-check."
	return (
			"Update the runtime with `gdtest init` or reinstall the matching gdtest release, "
			+ "then re-check."
	)


static func _parse_product_version(p_content: String) -> String:
	var lines: PackedStringArray = p_content.split("\n")
	for raw_line: String in lines:
		var line: String = raw_line.strip_edges()
		if not line.begins_with(_PRODUCT_VERSION_PREFIX):
			continue
		var remainder: String = line.substr(_PRODUCT_VERSION_PREFIX.length())
		var closing_quote_index: int = remainder.find('"')
		if closing_quote_index <= 0:
			return ""
		return remainder.substr(0, closing_quote_index)
	return ""


static func _parse_protocol_version(p_content: String) -> int:
	var lines: PackedStringArray = p_content.split("\n")
	for raw_line: String in lines:
		var line: String = raw_line.strip_edges()
		if not line.begins_with(_PROTOCOL_VERSION_PREFIX):
			continue
		var remainder: String = line.substr(_PROTOCOL_VERSION_PREFIX.length()).strip_edges()
		var comment_index: int = remainder.find("#")
		if comment_index >= 0:
			remainder = remainder.substr(0, comment_index).strip_edges()
		if remainder.is_valid_int():
			return remainder.to_int()
		return -1
	return -1
