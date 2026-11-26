extends SceneTree
const Upgrades = preload("res://game/upgrades.gd")
var checks := 0
var errors: Array = []

func _initialize() -> void:
	var file := FileAccess.open("res://game/catalog.json", FileAccess.READ)
	check(file != null, "catalog readable")
	if file == null:
		quit(1)
		return
	var catalog = JSON.parse_string(file.get_as_text())
	check(catalog is Dictionary, "catalog JSON object")
	var ids := {}
	var names := {}
	var total := 0
	var metrics := ["completed", "deliveries", "stamps", "clean_landings", "best_combo", "total_stars", "districts", "upgrades", "xp", "daily_completed", "endless_banked", "perfect_routes"]
	check(catalog["achievements"].size() == 20, "20 actual achievements")
	for entry in catalog["achievements"]:
		check(not ids.has(entry["id"]), "unique id " + entry["id"])
		check(not names.has(entry["name"]), "unique name " + entry["name"])
		ids[entry["id"]] = true
		names[entry["name"]] = true
		check(str(entry["name"]).length() <= 100 and str(entry["description"]).length() <= 500, "Play text limits " + entry["id"])
		check(metrics.has(entry["metric"]) and int(entry["threshold"]) > 0, "implemented metric " + entry["id"])
		check(int(entry["points"]) >= 5 and int(entry["points"]) % 5 == 0, "point multiple " + entry["id"])
		if entry["type"] == "INCREMENTAL":
			check(int(entry["steps"]) == int(entry["threshold"]) and int(entry["steps"]) > 1, "incremental target " + entry["id"])
		else:
			check(entry["type"] == "STANDARD" and int(entry["steps"]) == 0, "standard target " + entry["id"])
		check(entry["revealed"] is bool, "explicit initial state " + entry["id"])
		total += int(entry["points"])
	check(total <= 1000, "points total <=1000 actual " + str(total))
	check(catalog["leaderboards"].size() == 3, "three leaderboards")
	var boards := {}
	for entry in catalog["leaderboards"]:
		check(not boards.has(entry["id"]), "unique board")
		boards[entry["id"]] = true
		check(entry["metric"] in ["total_stars", "daily_best", "endless_best"], "implemented board metric")
	for key in Upgrades.KEYS:
		var prior := 0
		for level in Upgrades.MAX_LEVEL:
			var cost := Upgrades.cost(level)
			check(cost > prior, "progressive finite upgrade cost " + key)
			prior = cost
		check(Upgrades.cost(Upgrades.MAX_LEVEL) == -1, "max-level purchase unavailable " + key)
	print("CATALOG CHECKS ", checks, " FAILURES ", errors.size(), " PROPOSED POINTS ", total)
	if errors.is_empty():
		print("CATALOG PASS checks=", checks)
	else:
		print("CATALOG FAIL checks=", checks, " failures=", errors.size())
	quit(0 if errors.is_empty() else 1)

func check(value: bool, message: String) -> void:
	checks += 1
	if not value:
		errors.append(message)
		push_error(message)
