class_name FloorplanLayout
## Converts an Easy Floorplan card config into the same room/wall structure
## HouseBuilder consumes. Canvas units are scaled to metres (default
## 100 units = 1 m) and canvas Y (down) maps to Godot Z (forward).

const UNITS_PER_METRE := 100.0
const MIN_WALL_HEIGHT := 1.0
const MAX_WALL_HEIGHT := 3.0

## plan: normalized plan from FloorplanFetcher (width/height/wall_height/floors)
## floor_index: which floor of the plan to build
## Returns { name, rooms: [...], walls: [...] } in the HouseBuilder format.
static func generate(plan: Dictionary, floor_index: int = 0) -> Dictionary:
	var floors: Array = plan.get("floors", [])
	if floors.is_empty():
		return {"name": "Home", "rooms": [], "walls": []}
	var floor: Dictionary = floors[clampi(floor_index, 0, floors.size() - 1)]
	var scale := UNITS_PER_METRE
	var wall_h := clampf(float(plan.get("wall_height", 60.0)) / scale, MIN_WALL_HEIGHT, MAX_WALL_HEIGHT)

	var rooms := _build_rooms(floor, scale)
	var walls := _build_walls(floor, scale, wall_h)
	return {
		"name": str(floor.get("name", "Floor")),
		"rooms": rooms,
		"walls": walls,
		"wall_height": wall_h,
	}


static func _to_world(x: float, y: float, scale: float) -> Vector2:
	# Canvas Y grows downward; Godot Z grows "forward". Flip Y so the
	# plan reads the same as on screen.
	return Vector2(x / scale, y / scale)


static func _build_rooms(floor: Dictionary, scale: float) -> Array:
	var rooms := []
	for area in floor.get("areas", []):
		if typeof(area) != TYPE_DICTIONARY:
			continue
		var pts_raw: Array = area.get("points", [])
		var points := _polygon_points(pts_raw, scale)
		if points.size() < 3:
			continue
		var centroid := _centroid(points)
		rooms.append({
			"area_id": str(area.get("haArea", area.get("id", ""))),
			"name": str(area.get("name", "")),
			"points": points,
			"center": centroid,
		})
	return rooms


static func _polygon_points(pts_raw: Array, scale: float) -> Array:
	var points := []
	for p in pts_raw:
		if typeof(p) != TYPE_DICTIONARY:
			continue
		var x = p.get("x", p.get("'x'", null))
		var y = p.get("y", p.get("'y'", null))
		if x == null or y == null:
			continue
		points.append(_to_world(float(x), float(y), scale))
	return points


static func _centroid(points: Array) -> Vector2:
	# Area-weighted centroid of the polygon (fan triangulation from p0).
	var a := 0.0
	var cx := 0.0
	var cy := 0.0
	for i in range(1, points.size() - 1):
		var p0: Vector2 = points[0]
		var p1: Vector2 = points[i]
		var p2: Vector2 = points[i + 1]
		var cross := (p1 - p0).cross(p2 - p0)
		a += cross
		cx += (p0.x + p1.x + p2.x) / 3.0 * cross
		cy += (p0.y + p1.y + p2.y) / 3.0 * cross
	if absf(a) < 1e-6:
		# Degenerate: fall back to vertex average
		var sum := Vector2.ZERO
		for p in points:
			sum += p
		return sum / points.size()
	return Vector2(cx, cy) / a


static func _build_walls(floor: Dictionary, scale: float, wall_h: float) -> Array:
	var walls := []
	var openings: Array = floor.get("openings", [])
	for w in floor.get("walls", []):
		if typeof(w) != TYPE_DICTIONARY:
			continue
		var a := _to_world(float(w.get("x1", 0)), float(w.get("y1", 0)), scale)
		var b := _to_world(float(w.get("x2", 0)), float(w.get("y2", 0)), scale)
		var thickness := maxf(float(w.get("thickness", 8.0)) / scale, 0.08)
		var height := wall_h
		if w.has("height"):
			height = clampf(float(w.get("height", 60.0)) / scale, MIN_WALL_HEIGHT, MAX_WALL_HEIGHT)
		var gaps := _gaps_for_wall(a, b, openings, scale)
		walls.append({
			"a": a,
			"b": b,
			"thickness": thickness,
			"height": height,
			"gaps": gaps,
		})
	return walls


## For each opening near this wall segment, compute the [start, end]
## fractions (0..1 along the wall) where the wall should be cut.
static func _gaps_for_wall(a: Vector2, b: Vector2, openings: Array, scale: float) -> Array:
	var gaps := []
	var wall_vec := b - a
	var wall_len := wall_vec.length()
	if wall_len < 1e-6:
		return gaps
	var dir := wall_vec / wall_len
	for o in openings:
		if typeof(o) != TYPE_DICTIONARY:
			continue
		var kind := str(o.get("type", "door"))
		if kind == "skylight":
			continue  # ceiling element, not a wall cut
		var center := _to_world(float(o.get("x", 0)), float(o.get("y", 0)), scale)
		var length := maxf(float(o.get("length", 1.0)) / scale, 0.3)
		# Project opening center onto the wall line
		var t := (center - a).dot(dir)
		var closest := a + dir * t
		if closest.distance_to(center) > 0.75:
			continue  # opening belongs to a different wall
		var half := length / 2.0
		var start := clampf((t - half) / wall_len, 0.0, 1.0)
		var end := clampf((t + half) / wall_len, 0.0, 1.0)
		if end - start > 0.001:
			gaps.append([start, end])
	return gaps


## Bounding box of all rooms (for camera framing / spawn placement)
static func floor_bounds(layout: Dictionary) -> Rect2:
	var min_v := Vector2(INF, INF)
	var max_v := Vector2(-INF, -INF)
	for room in layout.get("rooms", []):
		for p in room.get("points", []):
			min_v = Vector2(minf(min_v.x, p.x), minf(min_v.y, p.y))
			max_v = Vector2(maxf(max_v.x, p.x), maxf(max_v.y, p.y))
	if min_v.x > max_v.x:
		return Rect2(Vector2.ZERO, Vector2(20, 20))
	return Rect2(min_v, max_v - min_v)