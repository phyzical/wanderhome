extends Node3D
## First-person "walking" controller: WASD + mouse look, click to interact
## with entity markers, E to toggle the nearest controllable entity.

const SPEED := 5.0
const MOUSE_SENSITIVITY := 0.0025
const INTERACT_DISTANCE := 4.0

var camera: Camera3D
var house: Node3D
var yaw := 0.0
var pitch := 0.0
var spawn_point := Vector3(0, 1.7, 6)
var _ignore_next_motion := false
var _motion_debug := false
var _middle_drag := false


func setup(house_node: Node3D) -> void:
	house = house_node
	print("[player] setup complete — WASD movement active")
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.55, 0.65, 0.75)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(1, 1, 1)
	env.ambient_light_energy = 1.0
	var world := WorldEnvironment.new()
	world.environment = env
	add_child(world)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -30, 0)
	sun.shadow_enabled = true
	add_child(sun)

	camera = Camera3D.new()
	camera.current = true
	camera.fov = 70.0
	camera.near = 0.1
	camera.far = 500.0
	add_child(camera)
	global_position = Vector3(spawn_point.x, 0.0, spawn_point.z)
	camera.position = Vector3(0.0, spawn_point.y, 0.0)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	_ignore_next_motion = true


func _unhandled_input(event: InputEvent) -> void:
	# Middle-mouse drag = orbit the camera around the player (like Blender /
	# CAD middle-click spin). This is a deliberate camera orbit, not a bug.
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_MIDDLE:
		_middle_drag = event.pressed
		get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion and _middle_drag:
		yaw -= event.relative.x * MOUSE_SENSITIVITY
		pitch = clampf(pitch - event.relative.y * MOUSE_SENSITIVITY, -1.2, 1.2)
		get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		# The first motion event after (re)capturing the mouse can carry a
		# huge bogus relative delta (cursor warp), which spins the view.
		if _ignore_next_motion:
			_ignore_next_motion = false
			return
		# Clamp absurd deltas: the OS can deliver bogus relative values
		# (cursor warps, high-polling mice) that would spin the view.
		if absf(event.relative.x) > 200.0 or absf(event.relative.y) > 200.0:
			if _motion_debug:
				print("[player] clamped motion delta: ", event.relative)
			return
		if _motion_debug:
			print("[player] motion: ", event.relative, " -> yaw=", yaw, " pitch=", pitch)
		yaw -= event.relative.x * MOUSE_SENSITIVITY
		pitch = clampf(pitch - event.relative.y * MOUSE_SENSITIVITY, -1.2, 1.2)
		rotation = Vector3.ZERO
		camera.rotation.x = pitch
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventKey and event.pressed and event.keycode == KEY_E:
		_interact_nearest()
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		if Input.mouse_mode == Input.MOUSE_MODE_VISIBLE:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			_ignore_next_motion = true
			get_viewport().set_input_as_handled()
		else:
			_interact_nearest()


func _physics_process(delta: float) -> void:
	rotation.y = yaw
	var input_dir := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	if input_dir.length() > 0:
		var direction := (transform.basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()
		global_position += direction * SPEED * delta


func _interact_nearest() -> void:
	if house == null:
		return
	var best: Node3D = null
	var best_dist := INTERACT_DISTANCE
	# Marker containers live under house -> builder -> Markers_<area>, so
	# collect them recursively instead of only checking direct children.
	for markers in _find_marker_containers(house):
		for marker in markers.get_children():
			var dist := camera.global_position.distance_to(marker.global_position)
			if dist < best_dist:
				best_dist = dist
				best = marker
	if best != null:
		_toggle_entity(str(best.get_meta("entity_id", "")))
	else:
		print("[player] nothing to interact with within ", INTERACT_DISTANCE, "m")


func _find_marker_containers(node: Node) -> Array:
	var out: Array = []
	if node is Node3D and node.get_meta_list().has("area_id"):
		out.append(node)
	for child in node.get_children():
		out.append_array(_find_marker_containers(child))
	return out


func _toggle_entity(entity_id: String) -> void:
	var domain := entity_id.get_slice(".", 0)
	match domain:
		"light", "switch", "fan":
			var data: Dictionary = HAClient.states.get(entity_id, {})
			var turn_on := str(data.get("state", "")) != "on"
			HAClient.call_service(domain, "turn_on" if turn_on else "turn_off", entity_id)
		"media_player":
			var data: Dictionary = HAClient.states.get(entity_id, {})
			var turn_on := str(data.get("state", "")) != "on"
			HAClient.call_service(domain, "media_play" if turn_on else "media_pause", entity_id)
		"vacuum":
			HAClient.call_service(domain, "start_pause", entity_id)
		"climate":
			var data: Dictionary = HAClient.states.get(entity_id, {})
			var attrs: Dictionary = data.get("attributes", {})
			var current := float(attrs.get("temperature", 20))
			var target := current + 1.0 if str(data.get("state", "")) == "heat" else current - 1.0
			HAClient.call_service(domain, "set_temperature", entity_id, {"temperature": target})
		"cover":
			var data: Dictionary = HAClient.states.get(entity_id, {})
			var open := str(data.get("state", "")) != "open"
			HAClient.call_service(domain, "open_cover" if open else "close_cover", entity_id)
		"lock":
			var data: Dictionary = HAClient.states.get(entity_id, {})
			var locked := str(data.get("state", "")) == "locked"
			HAClient.call_service(domain, "unlock" if locked else "lock", entity_id)
		"humidifier", "water_heater":
			var data: Dictionary = HAClient.states.get(entity_id, {})
			var on := str(data.get("state", "")) != "on"
			HAClient.call_service(domain, "turn_on" if on else "turn_off", entity_id)