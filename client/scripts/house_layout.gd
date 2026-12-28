class_name HouseLayout
## Generates a walkable schematic layout of the home from HA floor/area data.
## Rooms are placed on a grid per floor using a simple adjacency-aware
## packing algorithm; no geometric floorplan data is required.

const ROOM_SIZE := Vector2(10.0, 8.0)   # metres per room cell
const WALL_GAP := 1.0                    # corridor gap between rooms
const MAX_COLS := 4

## floor_id -> { name, level, rooms: [ { area_id, name, icon, grid: Vector2i, center: Vector2 } ] }
static func generate(snapshot: Dictionary) -> Dictionary:
	var floors := {}
	var areas: Array = snapshot.get("areas", [])
	var floor_list: Array = snapshot.get("floors", [])

	# Index floors
	var floor_names := {}
	var floor_levels := {}
	for f in floor_list:
		floor_names[str(f.get("floor_id", f.get("id", "")))] = str(f.get("name", "Floor"))
		floor_levels[str(f.get("floor_id", f.get("id", "")))] = int(f.get("level", 0))

	# Group areas by floor
	var areas_by_floor := {}
	for a in areas:
		var fid := str(a.get("floor_id", ""))
		if fid == "":
			fid = "_unassigned"
		if not areas_by_floor.has(fid):
			areas_by_floor[fid] = []
		areas_by_floor[fid].append(a)

	# Unassigned floor always exists so the app works even with no floor config
	if not floors.has("_unassigned"):
		floors["_unassigned"] = {
			"name": "Home",
			"level": 0,
			"rooms": [],
		}

	for fid in areas_by_floor.keys():
		if not floors.has(fid):
			floors[fid] = {
				"name": floor_names.get(fid, "Floor"),
				"level": floor_levels.get(fid, 0),
				"rooms": [],
			}
		_place_rooms(floors[fid], areas_by_floor[fid])

	return floors


static func _place_rooms(floor_data: Dictionary, areas: Array) -> void:
	var cols := mini(ceili(areas.size() / 2.0), MAX_COLS)
	cols = maxi(cols, 1)
	for i in areas.size():
		var a: Dictionary = areas[i]
		var col := i % cols
		var row := int(i / cols)
		var grid := Vector2i(col, row)
		var center := _grid_to_world(grid)
		floor_data["rooms"].append({
			"area_id": str(a.get("area_id", a.get("id", ""))),
			"name": str(a.get("name", "Room")),
			"icon": str(a.get("icon", "mdi:home")),
			"grid": grid,
			"center": center,
		})


static func _grid_to_world(grid: Vector2i) -> Vector2:
	var step := ROOM_SIZE + Vector2(WALL_GAP, WALL_GAP)
	return Vector2(grid.x * step.x, grid.y * step.y)


## Bounding box of all rooms on a floor (for camera framing)
static func floor_bounds(floor_data: Dictionary) -> Rect2:
	if floor_data["rooms"].is_empty():
		return Rect2(Vector2.ZERO, Vector2(20, 20))
	var min_v := Vector2(INF, INF)
	var max_v := Vector2(-INF, -INF)
	for r in floor_data["rooms"]:
		var c: Vector2 = r["center"]
		var half := ROOM_SIZE / 2.0
		min_v = Vector2(minf(min_v.x, c.x - half.x), minf(min_v.y, c.y - half.y))
		max_v = Vector2(maxf(max_v.x, c.x + half.x), maxf(max_v.y, c.y + half.y))
	return Rect2(min_v, max_v - min_v)