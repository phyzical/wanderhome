extends Control
## Login screen: enter proxy URL (or HA URL) and connect.

@onready var url_edit: LineEdit = $Panel/VBox/URLEdit
@onready var status_label: Label = $Panel/VBox/StatusLabel
@onready var connect_button: Button = $Panel/VBox/ConnectButton


func _ready() -> void:
	url_edit.text = "ws://localhost:8787/ws"
	connect_button.pressed.connect(_on_connect)
	HAClient.connected.connect(_on_connected)
	HAClient.error_occurred.connect(func(m): status_label.text = m)


func _on_connect() -> void:
	status_label.text = "Connecting..."
	HAClient.connect_to(url_edit.text.strip_edges())


func _on_connected() -> void:
	status_label.text = "Connected. Loading your home..."