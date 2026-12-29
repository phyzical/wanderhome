extends Node3D
## Main scene root: shows login, then builds the house and hands control
## to the player. Prefers Easy Floorplan geometry when a plan is found on
## the user's dashboards; falls back to the generated grid layout.

const LoginScreen := preload("res://scenes/login.tscn")
const HouseBuilder := preload("res://scripts/house_builder.gd")
const PlayerScript := preload("res://scripts/player.gd")

var login_instance: Control
var house: Node3D
var player: Node3D
var floor_label: Label
var fetcher: Node
var _last_snapshot: Dictionary = {}


func _ready() -> void:
	fetcher = FloorplanFetcher.new()
	add_child(fetcher)
	login_instance = LoginScreen.instantiate()
	add_child(login_instance)
	HAClient.snapshot_ready.connect(_on_snapshot_ready)
	HAClient.error_occurred.connect(func(m): print("HA error: ", m))


func _on_snapshot_ready(snapshot: Dictionary) -> void:
	_last_snapshot = snapshot
	login_instance.queue_free()
	login_instance = null
	fetcher.fetch(func(floorplans: Array):
		if floorplans.is_empty():
			print("[floorplan] no Easy Floorplan cards found; using generated layout")
			_build_from_grid(snapshot)
		else:
			_show_picker(floorplans)
	)


## ---- Easy Floorplan path --------------------------------------------------

func _show_picker(floorplans: Array) -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.custom_minimum_size = Vector2(420, 0)
	layer.add_child(panel)
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	panel.add_child(vbox)

	var title := Label.new()
	title.text = "Choose a floorplan"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(title)

	for i in floorplans.size():
		var plan: Dictionary = floorplans[i]
		var floors: Array = plan.get("floors", [])
		for fi in floors.size():
			var floor_name := str(floors[fi].get("name", "Floor %d" % (fi + 1)))
			var btn := Button.new()
			btn.text = "%s — %s" % [plan.get("title", "Plan"), floor_name]
			btn.pressed.connect(func():
				layer.queue_free()
				_build_from_floorplan(plan, fi)
			)
			vbox.add_child(btn)

	var fallback_btn := Button.new()
	fallback_btn.text = "Use generated layout instead"
	fallback_btn.pressed.connect(func():
		layer.queue_free()
		_build_from_grid(_last_snapshot)
	)
	vbox.add_child(fallback_btn)


func _build_from_floorplan(plan: Dictionary, floor_index: int) -> void:
	var layout := FloorplanLayout.generate(plan, floor_index)
	print("[floorplan] built '", layout.get("name", ""), "': ",
		layout.get("rooms", []).size(), " rooms, ", layout.get("walls", []).size(), " walls")
	_spawn_house(layout, FloorplanLayout.floor_bounds(layout))


## ---- Grid fallback path ---------------------------------------------------

func _build_from_grid(snapshot: Dictionary) -> void:
	var layout := HouseLayout.generate(snapshot)
	# For now show the floor with the most rooms; multi-floor nav is on the roadmap.
	var floor_id := ""
	var best_count := -1
	for fid in layout.keys():
		var count: int = layout[fid].get("rooms", []).size()
		if count > best_count:
			best_count = count
			floor_id = fid
	var floor_data: Dictionary = layout.get(floor_id, {"name": "Home", "rooms": []})
	_spawn_house(floor_data, HouseLayout.floor_bounds(floor_data))


## ---- Shared house spawn ---------------------------------------------------

func _spawn_house(floor_data: Dictionary, bounds: Rect2) -> void:
	house = Node3D.new()
	house.name = "House"
	add_child(house)
	var builder := HouseBuilder.new()
	house.add_child(builder)
	builder.build_floor(floor_data)

	player = Node3D.new()
	player.name = "Player"
	player.set_script(PlayerScript)
	add_child(player)
	# Spawn the player inside the floor bounds so they don't start outside the house.
	player.spawn_point = Vector3(bounds.get_center().x, 1.7, bounds.get_center().y)
	player.setup(house)

	# HUD
	var hud := CanvasLayer.new()
	add_child(hud)
	floor_label = Label.new()
	floor_label.text = str(floor_data.get("name", ""))
	floor_label.position = Vector2(16, 12)
	hud.add_child(floor_label)

	var help := Label.new()
	help.text = "WASD move · mouse look · click/E interact · middle-drag orbit · Esc release mouse"
	help.position = Vector2(16, 690)
	hud.add_child(help)
