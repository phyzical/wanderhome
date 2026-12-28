extends Node3D
## Main scene root: shows login, then builds the house and hands control
## to the player.

const LoginScreen := preload("res://scenes/login.tscn")
const HouseBuilder := preload("res://scripts/house_builder.gd")
const PlayerScript := preload("res://scripts/player.gd")

var login_instance: Control
var house: Node3D
var player: Node3D
var floor_label: Label


func _ready() -> void:
	login_instance = LoginScreen.instantiate()
	add_child(login_instance)
	HAClient.snapshot_ready.connect(_on_snapshot_ready)
	HAClient.error_occurred.connect(func(m): print("HA error: ", m))


func _on_snapshot_ready(snapshot: Dictionary) -> void:
	login_instance.queue_free()
	login_instance = null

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
	print("Built floor '", floor_id, "' with ", floor_data.get("rooms", []).size(), " rooms")

	house = Node3D.new()
	house.name = "House"
	add_child(house)
	var builder := HouseBuilder.new()
	house.add_child(builder)
	builder.build_floor(floor_data)

	player = Node3D.new()
	player.name = "Player"
	add_child(player)
	player.set_script(PlayerScript)
	player.setup(house)

	# HUD
	var hud := CanvasLayer.new()
	add_child(hud)
	floor_label = Label.new()
	floor_label.text = str(floor_data.get("name", ""))
	floor_label.position = Vector2(16, 12)
	hud.add_child(floor_label)

	var help := Label.new()
	help.text = "WASD move · mouse look · click/E interact · Esc release mouse"
	help.position = Vector2(16, 690)
	hud.add_child(help)