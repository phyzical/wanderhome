extends Node3D
## Builds the 3D house from the generated layout: floor planes, low walls,
## room labels, and an interactable marker per controllable entity.

const WALL_HEIGHT := 1.2
const WALL_THICKNESS := 0.15

var room_material := StandardMaterial3D.new()
var wall_material := StandardMaterial3D.new()
var floor_material := StandardMaterial3D.new()


func _ready() -> void:
	room_material.albedo_color = Color(0.35, 0.32, 0.42)
	room_material.roughness = 1.0
	wall_material.albedo_color = Color(0.85, 0.82, 0.75)
	wall_material.roughness = 1.0
	floor_material.albedo_color = Color(0.55, 0.5, 0.45)
	floor_material.roughness = 1.0


func build_floor(floor_data: Dictionary) -> void:
	# Clear previous
	for child in get_children():
		child.queue_free()

	for room in floor_data.get("rooms", []):
		_build_room(room)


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

	# Low walls on north and west edges (open schematic look)
	_add_wall(Vector3(center.x, WALL_HEIGHT / 2, center.y - size.y / 2), Vector3(size.x, WALL_HEIGHT, WALL_THICKNESS))
	_add_wall(Vector3(center.x - size.x / 2, WALL_HEIGHT / 2, center.y), Vector3(WALL_THICKNESS, WALL_HEIGHT, size.y))

	# Room name label
	var label3d := Label3D.new()
	label3d.text = str(room.get("name", "Room"))
	label3d.font_size = 48
	label3d.position = Vector3(center.x, WALL_HEIGHT + 0.6, center.y)
	label3d.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	add_child(label3d)

	# Entity markers
	var markers := Node3D.new()
	markers.name = "Markers_" + str(room.get("area_id", ""))
	markers.set_meta("area_id", str(room.get("area_id", "")))
	add_child(markers)
	_refresh_markers(markers, str(room.get("area_id", "")), center, size)

	# Watch for state changes to recolor markers
	if not HAClient.state_changed.is_connected(_on_state_changed):
		HAClient.state_changed.connect(_on_state_changed)


func _add_wall(pos: Vector3, dims: Vector3) -> void:
	var wall := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = dims
	wall.mesh = box
	wall.position = pos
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
		marker.position = Vector3(center.x + offset.x, 0.9, center.y + offset.y)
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
	return Color(1.0, 0.85, 0.3) if is_on else Color(0.4, 0.45, 0.55)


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