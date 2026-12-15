## Request-local framing and JSON decoding. Only the active job touches partial bytes.
@tool
extends RefCounted

## Pure validation and framing helpers.
const Framing = preload("res://addons/gdtest_editor/jsonl_stream_framing.gd")

var _pending: PackedByteArray = PackedByteArray()
var _results: Array[Dictionary] = []
var _limit: int
var _nesting: int
var _task: int = -1


func _init(p_limit: int, p_nesting: int) -> void:
	_limit = p_limit
	_nesting = p_nesting


## One bounded batch per request. The next batch cannot overtake a partial record.
func start(p_chunks: Array[PackedByteArray]) -> void:
	assert(_task == -1)
	_task = WorkerThreadPool.add_task(_decode.bind(p_chunks), false, "gdtest JSONL")


## True while the editor should yield to input instead of waiting for the decoder.
func busy() -> bool:
	return _task != -1 and not WorkerThreadPool.is_task_completed(_task)


## Join completed work before reading its output, or join on teardown and discard it.
func take() -> Array[Dictionary]:
	if _task != -1:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	var result: Array[Dictionary] = _results
	_results = []
	return result


## Synchronous entry for direct adapters, standalone parsers and unterminated EOF.
func decode(p_chunk: PackedByteArray, p_eof: bool = false) -> Array[Dictionary]:
	assert(_task == -1)
	if p_eof:
		_decode_line(_pending, true)
		_pending = PackedByteArray()
	else:
		_decode([p_chunk])
	return take()


func _decode(p_chunks: Array[PackedByteArray]) -> void:
	for chunk: PackedByteArray in p_chunks:
		var split: Dictionary[String, Variant] = Framing.extract_bounded_lines(
				_pending,
				chunk,
				_limit
		)
		_pending = split["pending"]
		for line: PackedByteArray in split["lines"]:
			if not _decode_line(line, false):
				return
		if split["overflow"]:
			_results.append(
					{
						"ok": false,
						"code": "stream.record_too_large",
						"message": "stream record exceeds maximum %d bytes" % _limit,
						"incomplete": true,
					}
			)
			return


func _decode_line(p_line: PackedByteArray, p_unterminated: bool) -> bool:
	var trimmed: PackedByteArray = Framing.trim_ascii_whitespace(p_line)
	if trimmed.is_empty():
		return true
	var outcome: Dictionary[String, Variant] = Framing.decode_json_object(
			trimmed,
			p_unterminated,
			_nesting
	)
	_results.append(outcome)
	return outcome["ok"]
