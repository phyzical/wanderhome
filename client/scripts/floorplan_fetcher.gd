class_name FloorplanFetcher
extends Node
## Discovers Easy Floorplan cards on the user's Lovelace dashboards.
## The card (irori-org/easy-floorplan) stores all geometry in its YAML
## config, so we fetch dashboard configs via the proxy's ha_request
## passthrough and scan for `type: custom:easy-floorplan-card`.

signal floorplans_found(floorplans: Array)

const CARD_TYPE := "custom:easy-floorplan-card"

var _dashboards: Array = []
var _found: Array = []
var _fetching := false


func fetch(callback: Callable) -> void:
	if _fetching:
		return
	_fetching = true
	_dashboards = []
	_found = []
	HAClient.ha_request("lovelace/dashboards", {}, func(result):
		_on_dashboards(result, callback)
	)


func _on_dashboards(result, callback: Callable) -> void:
	if result == null:
		# YAML-mode Lovelace has no lovelace/dashboards endpoint; try the
		# default dashboard config directly (no url_path).
		print("[floorplan] lovelace/dashboards unavailable; trying default dashboard")
		_dashboards = [{"id": "default", "title": "Lovelace default"}]
		_fetch_next(callback)
		return
	if typeof(result) != TYPE_DICTIONARY:
		print("[floorplan] lovelace/dashboards returned unexpected data")
		_finish(callback)
		return
	var dashboards: Array = result.get("dashboards", [])
	if dashboards.is_empty():
		_finish(callback)
		return
	_dashboards = dashboards
	_fetch_next(callback)


func _finish(callback: Callable) -> void:
	_fetching = false
	floorplans_found.emit(_found)
	callback.call(_found)


func _fetch_next(callback: Callable) -> void:
	if _dashboards.is_empty():
		_finish(callback)
		return
	var dash: Dictionary = _dashboards.pop_front()
	var url_path := str(dash.get("url_path", ""))
	var req := {}
	if url_path != "" and url_path != str(dash.get("id", "")):
		# Only pass url_path for real dashboards; the YAML-mode default
		# dashboard must be requested without one.
		req = {"url_path": url_path}
	HAClient.ha_request("lovelace/config", req, func(result):
		_on_dashboard_config(dash, result, callback)
	)


func _on_dashboard_config(dash: Dictionary, result, callback: Callable) -> void:
	if result == null:
		print("[floorplan] could not fetch config for dashboard '", dash.get("title", dash.get("id", "?")), "'")
		_fetch_next(callback)
		return
	var title := str(dash.get("title", ""))
	if title == "":
		title = str(dash.get("url_path", "Dashboard"))
	var cards := _extract_cards(result)
	print("[floorplan] dashboard '", title, "': config ", typeof(result),
		" (", str(result).length(), " chars), ", cards.size(), " cards found")
	if cards.is_empty():
		# Dump a preview so unexpected shapes are diagnosable from the console.
		print("[floorplan] raw config preview: ", str(result).left(400))
	for card in cards:
		if str(card.get("type", "")) == CARD_TYPE:
			var plan = _make_plan(title, card)
			if plan != null:
				print("[floorplan] found plan '", plan.get("title", ""), "' on dashboard '", title, "'")
				_found.append(plan)
	_fetch_next(callback)


## lovelace/config returns either a dict (storage mode) or a YAML string
## (YAML mode). Handle both.
func _extract_cards(result) -> Array:
	if typeof(result) == TYPE_STRING:
		var parsed = _parse_yaml(result)
		if typeof(parsed) == TYPE_DICTIONARY and not parsed.is_empty():
			print("[floorplan] YAML parsed, top-level keys: ", parsed.keys())
			result = parsed
		else:
			print("[floorplan] YAML parse failed (empty result)")
			return []
	if typeof(result) == TYPE_ARRAY:
		# Some HA versions return the view list directly.
		result = {"views": result}
	if typeof(result) != TYPE_DICTIONARY:
		return []
	var views: Array = result.get("views", [])
	var cards: Array = []
	for view in views:
		if typeof(view) == TYPE_DICTIONARY:
			for card in view.get("cards", []):
				if typeof(card) == TYPE_DICTIONARY:
					cards.append(card)
	if cards.is_empty():
		print("[floorplan] no cards in ", views.size(), " views; view keys: ",
			views.map(func(v): return v.keys() if typeof(v) == TYPE_DICTIONARY else typeof(v)))
	else:
		print("[floorplan] card types: ", cards.map(func(c): return c.get("type", "?")))
	return cards


func _make_plan(dashboard_title: String, card: Dictionary):
	var config = card.get("config", card)
	if typeof(config) == TYPE_STRING:
		config = _parse_yaml(config)
	if typeof(config) != TYPE_DICTIONARY:
		return null
	var floors := _normalize_floors(config)
	if floors.is_empty():
		return null
	return {
		"title": str(config.get("title", dashboard_title)),
		"dashboard": dashboard_title,
		"width": float(config.get("width", 1000.0)),
		"height": float(config.get("height", 600.0)),
		"wall_height": float(config.get("wallHeight", 60.0)),
		"floors": floors,
	}


## Returns a list of { id, name, walls, openings, items, areas } — one entry
## per floor. If the config has no `floors:` list, the top-level geometry
## lists form a single implicit floor (per the card's documented rule).
func _normalize_floors(config: Dictionary) -> Array:
	var raw_floors: Array = config.get("floors", [])
	var result := []
	if raw_floors.is_empty():
		var single := {
			"id": "single",
			"name": str(config.get("title", "Home")),
			"walls": config.get("walls", []),
			"openings": config.get("openings", []),
			"items": config.get("items", []),
			"areas": config.get("areas", []),
		}
		if not _floor_has_geometry(single):
			return []
		result.append(single)
		return result
	for i in raw_floors.size():
		var f = raw_floors[i]
		if typeof(f) != TYPE_DICTIONARY:
			continue
		var floor := {
			"id": str(f.get("id", "floor_%d" % i)),
			"name": str(f.get("name", f.get("short", "Floor %d" % (i + 1)))),
			"walls": f.get("walls", []),
			"openings": f.get("openings", []),
			"items": f.get("items", []),
			"areas": f.get("areas", []),
		}
		if _floor_has_geometry(floor):
			result.append(floor)
	return result


func _floor_has_geometry(floor: Dictionary) -> bool:
	for key in ["walls", "openings", "items", "areas"]:
		var v = floor.get(key, [])
		if typeof(v) == TYPE_ARRAY and not v.is_empty():
			return true
	return false


## Minimal YAML-subset parser for Lovelace card configs. Handles the
## indentation-based mappings, sequences, inline flow lists/maps, quoted
## strings, numbers, booleans and nulls that Easy Floorplan configs use.
## Not a general YAML implementation — falls back to {} on anything odd.
func _parse_yaml(text: String) -> Dictionary:
	var lines := text.split("\n")
	var result = _parse_block(lines, [0, 0], 0)[0]
	return result if typeof(result) == TYPE_DICTIONARY else {}


func _parse_block(lines: Array, pos: Array, indent: int) -> Array:
	# Returns [value, new_pos]. Value is Dictionary or Array depending on
	# whether the first meaningful line at this indent starts with "- ".
	if pos[0] >= lines.size():
		return [null, pos]
	# Determine this block's kind from its first line
	var first = _meaningful(lines, pos[0])
	if first == null:
		return [null, pos]
	if str(first["text"]).begins_with("- "):
		return _parse_seq(lines, pos, indent)
	return _parse_map(lines, pos, indent)


func _meaningful(lines: Array, i: int) -> Variant:
	while i < lines.size():
		var line: String = lines[i]
		var stripped := line.strip_edges(false, true)
		if stripped == "" or stripped.begins_with("#"):
			i += 1
			continue
		return {"index": i, "text": stripped, "indent": _indent_of(line)}
	return null


func _indent_of(line: String) -> int:
	var n := 0
	for c in line:
		if c == " ":
			n += 1
		else:
			break
	return n


func _parse_map(lines: Array, pos: Array, indent: int) -> Array:
	var map := {}
	while pos[0] < lines.size():
		var m = _meaningful(lines, pos[0])
		if m == null:
			break
		if m["indent"] < indent:
			break
		if m["indent"] > indent:
			# Unexpected deeper indent; skip defensively
			pos[0] = m["index"] + 1
			continue
		var text: String = m["text"]
		if text.begins_with("- "):
			break  # sequence at this level belongs to parent
		var colon := _find_key_colon(text)
		if colon < 0:
			pos[0] = m["index"] + 1
			continue
		var key := text.substr(0, colon).strip_edges().trim_prefix("'").trim_suffix("'").trim_prefix("\"").trim_suffix("\"")
		var rest := text.substr(colon + 1).strip_edges()
		pos[0] = m["index"] + 1
		if rest != "":
			map[key] = _parse_scalar(rest)
		else:
			# Nested block: look ahead for deeper indent or a sequence
			var child = _parse_block(lines, pos, -1)
			var cv = child[0]
			pos[0] = child[1]
			map[key] = cv if cv != null else {}
	return [map, pos]


func _parse_seq(lines: Array, pos: Array, indent: int) -> Array:
	var seq := []
	while pos[0] < lines.size():
		var m = _meaningful(lines, pos[0])
		if m == null:
			break
		if m["indent"] < indent:
			break
		var text: String = m["text"]
		if not text.begins_with("- "):
			break
		pos[0] = m["index"] + 1
		var item_text := text.substr(2).strip_edges()
		if item_text == "":
			var child = _parse_block(lines, pos, -1)
			seq.append(child[0])
			pos[0] = child[1]
		elif _find_key_colon(item_text) >= 0:
			# Inline map start: "- key: value" — reparse as a map whose
			# first line is this item, at indent + 2
			var sub_lines := [lines[m["index"]].replace("- ", "  ", 1)]
			# Collect following lines that belong to this item
			var j: int = pos[0]
			while j < lines.size():
				var mm = _meaningful(lines, j)
				if mm == null or mm["indent"] <= m["indent"]:
					break
				sub_lines.append(lines[j])
				j += 1
			var sub_pos := [0]
			var parsed = _parse_map(sub_lines, sub_pos, 2)
			seq.append(parsed[0])
			pos[0] = j
		else:
			seq.append(_parse_scalar(item_text))
	return [seq, pos]


func _find_key_colon(text: String) -> int:
	# First colon outside quotes/brackets
	var in_single := false
	var in_double := false
	var depth := 0
	for i in text.length():
		var c := text[i]
		if c == "'" and not in_double:
			in_single = not in_single
		elif c == "\"" and not in_single:
			in_double = not in_double
		elif not in_single and not in_double:
			if c == "[" or c == "{":
				depth += 1
			elif c == "]" or c == "}":
				depth -= 1
			elif c == ":" and depth == 0:
				if i + 1 >= text.length() or text[i + 1] == " ":
					return i
	return -1


func _parse_scalar(text: String):
	text = text.strip_edges()
	if text.begins_with("["):
		return _parse_flow_seq(text)
	if text.begins_with("{"):
		return _parse_flow_map(text)
	if text.begins_with("'") and text.ends_with("'") and text.length() >= 2:
		return text.substr(1, text.length() - 2)
	if text.begins_with("\"") and text.ends_with("\"") and text.length() >= 2:
		return text.substr(1, text.length() - 2)
	if text == "true":
		return true
	if text == "false":
		return false
	if text == "null" or text == "~":
		return null
	if text.is_valid_int():
		return int(text)
	if text.is_valid_float():
		return float(text)
	return text


func _parse_flow_seq(text: String) -> Array:
	var inner := text.trim_prefix("[").trim_suffix("]")
	var result := []
	for part in _split_flow(inner):
		result.append(_parse_scalar(part.strip_edges()))
	return result


func _parse_flow_map(text: String) -> Dictionary:
	var inner := text.trim_prefix("{").trim_suffix("}")
	var map := {}
	for part in _split_flow(inner):
		var colon := _find_key_colon(part)
		if colon < 0:
			continue
		var key: String = part.substr(0, colon).strip_edges().trim_prefix("'").trim_suffix("'").trim_prefix("\"").trim_suffix("\"")
		map[key] = _parse_scalar(part.substr(colon + 1).strip_edges())
	return map


func _split_flow(text: String) -> Array:
	var parts := []
	var depth := 0
	var current := ""
	var in_single := false
	var in_double := false
	for c in text:
		if c == "'" and not in_double:
			in_single = not in_single
		elif c == "\"" and not in_single:
			in_double = not in_double
		elif not in_single and not in_double:
			if c == "[" or c == "{":
				depth += 1
			elif c == "]" or c == "}":
				depth -= 1
			elif c == "," and depth == 0:
				parts.append(current)
				current = ""
				continue
		current += c
	if current.strip_edges() != "":
		parts.append(current)
	return parts