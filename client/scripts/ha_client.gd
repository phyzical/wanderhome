extends Node
## Autoload singleton: connects to the wanderhome proxy and exposes the home
## snapshot plus live state updates.

signal connected
signal disconnected
signal snapshot_ready(snapshot: Dictionary)
signal state_changed(entity_id: String, new_state: String, attributes: Dictionary)
signal error_occurred(message: String)
signal ha_result(request_id: int, result)

var ws := WebSocketPeer.new()
var connected_ok := false
var snapshot := {}
## entity_id -> { state: String, attributes: Dictionary }
var states := {}
## entity_id -> area_id
var entity_area := {}
## area_id -> floor_id
var area_floor := {}

var _hello_sent := false
var _connecting := false
var _connect_deadline := 0.0
const CONNECT_TIMEOUT_SEC := 10.0

# Snapshot chunk reassembly: the proxy splits the snapshot JSON into pieces
# because Godot's WebSocketPeer rejects frames over ~1MB (close code 1009).
var _chunk_id := ""
var _chunk_total := 0
var _chunk_parts := PackedStringArray()

# Request/response correlation for ha_request passthrough calls
var _request_seq := 0
var _pending_requests := {}  # request_id -> Callable callback


func connect_to(url: String) -> void:
	ws.close()
	var err := ws.connect_to_url(url)
	if err != OK:
		error_occurred.emit("Could not connect to %s (error %d)" % [url, err])
		return
	_connecting = true
	_connect_deadline = Time.get_ticks_msec() / 1000.0 + CONNECT_TIMEOUT_SEC
	_chunk_id = ""
	_chunk_total = 0
	_chunk_parts = PackedStringArray()


func _process(_delta: float) -> void:
	ws.poll()
	var state := ws.get_ready_state()
	if state == WebSocketPeer.STATE_OPEN and not connected_ok:
		connected_ok = true
		_connecting = false
		_hello_sent = false
		print("[ha_client] connected")
		connected.emit()
	elif state == WebSocketPeer.STATE_CLOSED and connected_ok:
		connected_ok = false
		print("[ha_client] disconnected (code %d: %s)" % [ws.get_close_code(), ws.get_close_reason()])
		disconnected.emit()
	elif state == WebSocketPeer.STATE_CLOSED and _connecting:
		_connecting = false
		var code := ws.get_close_code()
		var reason := ws.get_close_reason()
		print("[ha_client] connection failed (code %d: %s)" % [code, reason])
		var hint := ""
		if code == 1009:
			hint = " (message too big for the WebSocket frame limit)"
		elif code == 1006 or code == -1:
			hint = " (connection refused or dropped - is the proxy running?)"
		error_occurred.emit("Connection failed: %s%s" % [reason if reason != "" else "socket closed", hint])
	elif _connecting and Time.get_ticks_msec() / 1000.0 > _connect_deadline:
		_connecting = false
		ws.close()
		error_occurred.emit("Connection timed out after %d seconds" % int(CONNECT_TIMEOUT_SEC))

	if connected_ok and not _hello_sent:
		_hello_sent = true
		_send({"type": "hello"})

	while ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		ws.poll()
		if ws.get_available_packet_count() == 0:
			break
		var pkt := ws.get_packet()
		if ws.was_string_packet():
			_handle_message(pkt.get_string_from_utf8())


func _send(msg: Dictionary) -> void:
	if ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		ws.send_text(JSON.stringify(msg))


func _handle_message(text: String) -> void:
	var msg = JSON.parse_string(text)
	if typeof(msg) != TYPE_DICTIONARY:
		return
	match msg.get("kind", ""):
		"snapshot":
			_emit_snapshot(str(msg.get("data", {})))
		"snapshot_chunk":
			_handle_snapshot_chunk(msg)
		"ha_event":
			_handle_state_event(msg.get("event", {}).get("data", {}))
		"result":
			_handle_result(msg)
		"error":
			# Resolve any pending request that failed so callers don't hang.
			# JSON parses numeric ids as floats; pending keys are ints, so cast.
			var rid := int(msg.get("id", -1))
			if _pending_requests.has(rid):
				var cb: Callable = _pending_requests[rid]
				_pending_requests.erase(rid)
				if cb.is_valid():
					cb.call(null)
			error_occurred.emit(str(msg.get("message", "unknown error")))


func _handle_result(msg: Dictionary) -> void:
	var rid := int(msg.get("id", -1))
	if _pending_requests.has(rid):
		var cb: Callable = _pending_requests[rid]
		_pending_requests.erase(rid)
		cb.call(msg.get("result"))
	ha_result.emit(rid, msg.get("result"))


## Send an arbitrary Home Assistant WebSocket command through the proxy's
## ha_request passthrough. Calls `callback(result)` when the result arrives.
func ha_request(request_type: String, params: Dictionary = {}, callback: Callable = Callable()) -> void:
	_request_seq += 1
	var rid := _request_seq
	if callback.is_valid():
		_pending_requests[rid] = callback
	_send({"type": "ha_request", "id": rid, "request_type": request_type, "params": params})


func _handle_snapshot_chunk(msg: Dictionary) -> void:
	var id := str(msg.get("id", ""))
	var index := int(msg.get("index", -1))
	var total := int(msg.get("total", 0))
	if total <= 0 or index < 0 or index >= total:
		return
	if id != _chunk_id:
		_chunk_id = id
		_chunk_total = total
		_chunk_parts = PackedStringArray()
		_chunk_parts.resize(total)
	if _chunk_parts.size() < total:
		_chunk_parts.resize(total)
	_chunk_parts[index] = str(msg.get("data", ""))
	for part in _chunk_parts:
		if part == "":
			return
	var joined := "".join(_chunk_parts)
	_chunk_id = ""
	_chunk_total = 0
	_chunk_parts = PackedStringArray()
	print("[ha_client] snapshot reassembled from %d chunks (%d chars)" % [total, joined.length()])
	# The reassembled text is the full {kind, data} envelope; parse it and
	# hand the inner snapshot dictionary to _emit_snapshot.
	var envelope = JSON.parse_string(joined)
	if typeof(envelope) != TYPE_DICTIONARY or typeof(envelope.get("data")) != TYPE_DICTIONARY:
		error_occurred.emit("Could not parse reassembled snapshot")
		return
	_emit_snapshot(envelope.get("data"))


func _emit_snapshot(data) -> void:
	var parsed = data if typeof(data) == TYPE_STRING else JSON.stringify(data)
	snapshot = JSON.parse_string(parsed)
	if typeof(snapshot) != TYPE_DICTIONARY:
		error_occurred.emit("Could not parse home snapshot")
		return
	print("[ha_client] snapshot received: %d floors, %d areas, %d states" % [
		snapshot.get("floors", []).size(),
		snapshot.get("areas", []).size(),
		snapshot.get("states", []).size(),
	])
	_index_snapshot()
	snapshot_ready.emit(snapshot)


func _handle_state_event(data: Dictionary) -> void:
	var eid := str(data.get("entity_id", ""))
	if eid == "":
		return
	var new_state = data.get("new_state")
	if new_state == null or typeof(new_state) != TYPE_DICTIONARY:
		states.erase(eid)
		state_changed.emit(eid, "", {})
		return
	var s := str(new_state.get("state", ""))
	var attrs: Dictionary = new_state.get("attributes", {})
	states[eid] = {"state": s, "attributes": attrs}
	state_changed.emit(eid, s, attrs)


func _index_snapshot() -> void:
	states.clear()
	entity_area.clear()
	area_floor.clear()

	for area in snapshot.get("areas", []):
		area_floor[str(area.get("area_id", area.get("id", "")))] = str(area.get("floor_id", ""))

	# entity_catalog: entity_id -> area_id, built by the proxy from the entity registry
	var catalog: Dictionary = snapshot.get("entity_catalog", {}) if typeof(snapshot.get("entity_catalog")) == TYPE_DICTIONARY else {}
	for eid in catalog.keys():
		entity_area[str(eid)] = str(catalog[eid])

	for entity in snapshot.get("states", []):
		var eid := str(entity.get("entity_id", ""))
		var attrs: Dictionary = entity.get("attributes", {}) if typeof(entity.get("attributes")) == TYPE_DICTIONARY else {}
		states[eid] = {"state": str(entity.get("state", "")), "attributes": attrs}
		if attrs.has("assumed_area"):
			entity_area[eid] = str(attrs["assumed_area"])


func get_entities_for_area(area_id: String) -> Array:
	var result := []
	for eid in states.keys():
		if entity_area.get(eid, "") == area_id:
			result.append(eid)
	return result


func call_service(domain: String, service: String, entity_id: String, service_data: Dictionary = {}) -> void:
	_send({
		"type": "call_service",
		"domain": domain,
		"service": service,
		"target": {"entity_id": entity_id},
		"service_data": service_data,
	})