extends Node3D
## Builds the 3D house from the generated layout: floor planes, low walls,
## room labels, and an interactable marker per controllable entity.

const WALL_HEIGHT := 2.6
const WALL_THICKNESS := 0.15

var room_material := StandardMaterial3D.new()
var wall_material := StandardMaterial3D.new()
var floor_material := StandardMaterial3D.new()


func _ready() -> void:
	room_material.albedo_color = Color(0.35, 0.32, 0.42)
	room_material.roughness = 1.0
	wall_material.albedo_color = Color(0.85, 0.82, 0.75)
	wall_material.roughness = 1.0
	floor_material.albedo_color = Color(0.95, 0.95, 0.95)
	floor_material.roughness = 1.0


func build_floor(floor_data: Dictionary) -> void:
	# Clear previous
	for child in get_children():
		child.queue_free()

	var walls: Array = floor_data.get("walls", [])
	if not walls.is_empty():
		_build_floorplan_floor(floor_data, walls)
	else:
		for room in floor_data.get("rooms", []):
			_build_room(room)


## ---- Floorplan (polygon) mode -------------------------------------------

func _build_floorplan_floor(floor_data: Dictionary, walls: Array) -> void:
	var wall_height := float(floor_data.get("wall_height", WALL_HEIGHT))
	for room in floor_data.get("rooms", []):
		_build_polygon_room(room)
	for w in walls:
		_build_wall_segment(w, wall_height)
	for room in floor_data.get("rooms", []):
		_add_room_label(str(room.get("name", "")), room.get("center", Vector2.ZERO), wall_height)
		_add_markers_for_area(str(room.get("area_id", "")), room.get("center", Vector2.ZERO), room.get("points", []))
	if not HAClient.state_changed.is_connected(_on_state_changed):
		HAClient.state_changed.connect(_on_state_changed)


func _build_polygon_room(room: Dictionary) -> void:
	var points: Array = room.get("points", [])
	if points.size() < 3:
		return
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	# Fan triangulation from the first vertex; fine for the mostly-convex
	# room polygons Easy Floorplan produces.
	for i in range(1, points.size() - 1):
		var p0: Vector2 = points[0]
		var p1: Vector2 = points[i]
		var p2: Vector2 = points[i + 1]
		# Wind so the face normal points up (+Y)
		st.add_vertex(Vector3(p0.x, 0.01, p0.y))
		st.add_vertex(Vector3(p2.x, 0.01, p2.y))
		st.add_vertex(Vector3(p1.x, 0.01, p1.y))
	var slab := MeshInstance3D.new()
	slab.mesh = st.commit()
	slab.material_override = floor_material
	add_child(slab)


func _build_wall_segment(w: Dictionary, wall_height: float) -> void:
	var a: Vector2 = w["a"]
	var b: Vector2 = w["b"]
	var thickness := float(w.get("thickness", WALL_THICKNESS))
	var height := float(w.get("height", wall_height))
	var gaps: Array = w.get("gaps", [])
	var vec := b - a
	var length := vec.length()
	if length < 1e-6:
		return
	var angle := atan2(vec.y, vec.x)
	var mid := (a + b) / 2.0

	if gaps.is_empty():
		_add_wall(Vector3(mid.x, height / 2.0, mid.y), Vector3(length, height, thickness), angle)
		return

	# Emit solid pieces between door/window gaps along the wall
	var sorted := gaps.duplicate()
	sorted.sort_custom(func(x, y): return float(x[0]) < float(y[0]))
	var cursor := 0.0
	for gap in sorted:
		var start := clampf(float(gap[0]), 0.0, 1.0)
		var end := clampf(float(gap[1]), 0.0, 1.0)
		if start > cursor:
			_emit_wall_piece(a, vec, cursor, start, thickness, height, angle)
		cursor = maxf(cursor, end)
	if cursor < 1.0:
		_emit_wall_piece(a, vec, cursor, 1.0, thickness, height, angle)


func _emit_wall_piece(a: Vector2, vec: Vector2, t0: float, t1: float, thickness: float, height: float, angle: float) -> void:
	var piece_len := (t1 - t0) * vec.length()
	if piece_len < 0.01:
		return
	var center := a + vec * ((t0 + t1) / 2.0)
	_add_wall(Vector3(center.x, height / 2.0, center.y), Vector3(piece_len, height, thickness), angle)


func _add_room_label(name: String, center: Vector2, wall_height: float) -> void:
	if name == "":
		return
	var label3d := Label3D.new()
	label3d.text = name
	label3d.font_size = 48
	label3d.position = Vector3(center.x, wall_height + 0.6, center.y)
	label3d.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	add_child(label3d)


func _add_markers_for_area(area_id: String, center: Vector2, points: Array) -> void:
	var markers := Node3D.new()
	markers.name = "Markers_" + area_id
	markers.set_meta("area_id", area_id)
	add_child(markers)
	_refresh_markers_polygon(markers, area_id, center, points)


func _refresh_markers_polygon(markers: Node3D, area_id: String, center: Vector2, points: Array) -> void:
	for child in markers.get_children():
		child.queue_free()
	var entities := HAClient.get_entities_for_area(area_id)
	var controllable := entities.filter(func(e): return _is_controllable(e))
	var bounds := _points_bounds(points)
	var i := 0
	var cols := maxi(ceili(controllable.size() / 2.0), 1)
	var rows := maxi(ceili(controllable.size() / float(cols)), 1)
	for eid in controllable:
		var col := i % cols
		var row := int(i / cols)
		var pos := center
		if bounds.size.x > 2.0 and bounds.size.y > 2.0:
			# Scatter inside the room bounds, inset from walls
			var inset := Vector2(1.0, 1.0)
			var usable := bounds.size - inset * 2.0
			var fx := (float(col) + 0.5) / float(cols)
			var fy := (float(row) + 0.5) / float(rows)
			pos = bounds.position + inset + Vector2(usable.x * fx, usable.y * fy)
		var marker := _make_marker(eid)
		marker.position = Vector3(pos.x, 1.4, pos.y)
		markers.add_child(marker)
		i += 1


static func _points_bounds(points: Array) -> Rect2:
	if points.is_empty():
		return Rect2(Vector2.ZERO, Vector2.ZERO)
	var min_v := Vector2(INF, INF)
	var max_v := Vector2(-INF, -INF)
	for p in points:
		min_v = Vector2(minf(min_v.x, p.x), minf(min_v.y, p.y))
		max_v = Vector2(maxf(max_v.x, p.x), maxf(max_v.y, p.y))
	return Rect2(min_v, max_v - min_v)


## ---- Grid (fallback) mode ------------------------------------------------

func _build_room(room: Dictionary) -> void:
	var center: Vector2 = room["center"]
	var size := HouseLayout.ROOM_SIZE

	# Floor slab
	var slab := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = size
	plane.subdivide_depth = 1
	slab.mesh = plane
	slab.position = Vector3(center.x, 0.0, center.y)
	slab.material_override = floor_material
	add_child(slab)

	# Walls on all four edges so the player is enclosed and can't see over them.
	_add_wall(Vector3(center.x, WALL_HEIGHT / 2, center.y - size.y / 2), Vector3(size.x, WALL_HEIGHT, WALL_THICKNESS))
	_add_wall(Vector3(center.x, WALL_HEIGHT / 2, center.y + size.y / 2), Vector3(size.x, WALL_HEIGHT, WALL_THICKNESS))
	_add_wall(Vector3(center.x - size.x / 2, WALL_HEIGHT / 2, center.y), Vector3(WALL_THICKNESS, WALL_HEIGHT, size.y))
	_add_wall(Vector3(center.x + size.x / 2, WALL_HEIGHT / 2, center.y), Vector3(WALL_THICKNESS, WALL_HEIGHT, size.y))

	# Room name label
	_add_room_label(str(room.get("name", "Room")), center, WALL_HEIGHT)

	# Entity markers
	var markers := Node3D.new()
	markers.name = "Markers_" + str(room.get("area_id", ""))
	markers.set_meta("area_id", str(room.get("area_id", "")))
	add_child(markers)
	_refresh_markers(markers, str(room.get("area_id", "")), center, size)

	# Watch for state changes to recolor markers
	if not HAClient.state_changed.is_connected(_on_state_changed):
		HAClient.state_changed.connect(_on_state_changed)


func _add_wall(pos: Vector3, dims: Vector3, angle := 0.0) -> void:
	var wall := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = dims
	wall.mesh = box
	wall.position = pos
	wall.rotation.y = -angle
	wall.material_override = wall_material
	add_child(wall)


func _refresh_markers(markers: Node3D, area_id: String, center: Vector2, size: Vector2) -> void:
	for child in markers.get_children():
		child.queue_free()
	var entities := HAClient.get_entities_for_area(area_id)
	var controllable := entities.filter(func(e): return _is_controllable(e))
	var i := 0
	var cols := maxi(ceili(controllable.size() / 2.0), 1)
	for eid in controllable:
		var col := i % cols
		var row := int(i / cols)
		var offset := Vector2(
			(float(col) - (cols - 1) / 2.0) * 2.2,
			float(row) * 2.2 - 1.0
		)
		var marker := _make_marker(eid)
		marker.position = Vector3(center.x + offset.x, 1.4, center.y + offset.y)
		markers.add_child(marker)
		i += 1


func _is_controllable(entity_id: String) -> bool:
	var domain := entity_id.get_slice(".", 0)
	return domain in ["light", "switch", "fan", "climate", "cover", "media_player", "vacuum", "lock", "humidifier", "water_heater"]


func _make_marker(entity_id: String) -> Node3D:
	var root := Node3D.new()
	root.set_meta("entity_id", entity_id)

	var mesh := MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = 0.35
	sphere.height = 0.7
	mesh.mesh = sphere
	root.add_child(mesh)

	var mat := StandardMaterial3D.new()
	mat.albedo_color = _color_for(entity_id)
	mesh.material_override = mat
	root.set_meta("material", mat)

	var label := Label3D.new()
	label.text = entity_id.get_slice(".", 1).replace("_", " ")
	label.font_size = 28
	label.position = Vector3(0, 0.8, 0)
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	root.add_child(label)

	return root


func _color_for(entity_id: String) -> Color:
	var data: Dictionary = HAClient.states.get(entity_id, {})
	var is_on := str(data.get("state", "")) in ["on", "open", "playing", "home", "unlocked", "heat", "cool"]
	return Color(1.0, 0.85, 0.0) if is_on else Color(0.5, 0.5, 0.5)


func _on_state_changed(entity_id: String, _new_state: String, _attrs: Dictionary) -> void:
	for markers in _find_markers():
		for marker in markers.get_children():
			if str(marker.get_meta("entity_id", "")) == entity_id:
				var mat: StandardMaterial3D = marker.get_meta("material", null)
				if mat != null:
					mat.albedo_color = _color_for(entity_id)


func _find_markers() -> Array:
	var result := []
	for child in get_children():
		if child is Node3D and child.get_meta_list().has("area_id"):
			result.append(child)
	return result