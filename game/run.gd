extends RefCounted
## Deterministic fixed-step spring/pendulum courier. Input alone supplies launch
## and latch decisions; deliveries require a swept downward roof intersection.
const Routes = preload("res://game/routes.gd")
const Upgrades = preload("res://game/upgrades.gd")
const STEP := 1.0 / 120.0
const BODY_RADIUS := 0.45
const GRAVITY := 15.0
const MAX_SPEED := 23.0
const SPRING := 30.0
const RADIAL_DAMPING := 5.0

var route: Dictionary
var gear: Dictionary
var status := "playing"
var run_id := ""
var position := Vector2.ZERO
var velocity := Vector2.ZERO
var current_anchor := -1
var next_anchor := 0
var delivered: Array = []
var collected: Array = []
var stamps := 0
var time := 0.0
var clean := 0
var combo := 0
var best_combo := 0
var grounded := true
var roof_id := 0
var events: Array = []
var current_checkpoint: Dictionary = {}
var continuation_used := false
var failure_reason := ""
var rope_length := 0.0
var _rope_goal := 0.0
var _held := false
var _latched_this_press := false
var _accumulator := 0.0
var _release_cooldown := 0.0
var _landing_lock := 0.0
var _effects: Dictionary
var _time_bonus := 0.0

func _init(course: Dictionary = {}, equipment: Dictionary = {}) -> void:
	route = (Routes.get_route(0) if course.is_empty() else course).duplicate(true)
	gear = equipment.duplicate(true)
	_effects = Upgrades.effects(gear)
	position = _vector(route.get("start", Vector2(0.0, 2.45)))
	current_checkpoint = _checkpoint()

func tick(delta: float, held: bool) -> void:
	if status != "playing" or not is_finite(delta) or delta <= 0.0:
		return
	# Long stalls do not simulate a hidden half-second of gameplay on resume.
	_accumulator += minf(delta, 0.1)
	if held != _held:
		_held = held
		_latched_this_press = false
		if not held and current_anchor >= 0:
			_event("release", current_anchor)
			current_anchor = -1
			_release_cooldown = 0.14
	while _accumulator + 0.0000001 >= STEP and status == "playing":
		# The comparison tolerates sub-step rounding; its subtraction must not
		# turn a legitimate frame into a negative, unsaveable remainder.
		_accumulator = maxf(0.0, _accumulator - STEP)
		_step(STEP)

func _step(delta: float) -> void:
	time += delta
	_release_cooldown = maxf(0.0, _release_cooldown - delta)
	_landing_lock = maxf(0.0, _landing_lock - delta)
	if time >= deadline():
		_fail("The dispatch clock ran out.")
		return
	next_anchor = mini(delivered.size(), route["anchors"].size() - 1)
	if _held and not _latched_this_press and current_anchor < 0 and _release_cooldown <= 0.0 and _landing_lock <= 0.0:
		_try_latch()
	if grounded:
		velocity = Vector2.ZERO
		return
	var previous := position
	var acceleration := Vector2(0.0, -GRAVITY)
	for pocket in route.get("wind", []):
		if position.x >= float(pocket["from"]) and position.x <= float(pocket["to"]):
			acceleration.x += float(pocket["force"]) * float(_effects["wind_scale"])
	if current_anchor >= 0:
		var anchor := anchor_position(current_anchor)
		var anchor_velocity := (anchor_position(current_anchor, time + 0.01) - anchor) / 0.01
		rope_length = move_toward(rope_length, _rope_goal, delta * 7.0)
		var offset := anchor - position
		var distance := offset.length()
		if distance > 0.001:
			var direction := offset / distance
			var radial_speed := (velocity - anchor_velocity).dot(direction)
			var tension := clampf((distance - rope_length) * SPRING - radial_speed * RADIAL_DAMPING, 0.0, 90.0)
			acceleration += direction * tension
	velocity += acceleration * delta
	velocity = velocity.limit_length(MAX_SPEED)
	position += velocity * delta
	_collect(previous)
	if velocity.y <= 0.0:
		_land(previous)
	if status == "playing" and (position.y < -7.0 or position.x < -12.0 or position.x > float(route["finish_x"]) + 16.0):
		_fail("Missed the rooftop. Try releasing a little earlier.")

func _try_latch() -> void:
	if next_anchor < 0 or next_anchor >= route["anchors"].size():
		return
	var anchor := anchor_position(next_anchor)
	# Only the highlighted next anchor is eligible. After a lift, a fresh press
	# is required; holding through a landing cannot silently launch the player.
	if position.distance_to(anchor) > float(_effects["reach"]):
		return
	current_anchor = next_anchor
	_latched_this_press = true
	rope_length = position.distance_to(anchor)
	_rope_goal = clampf(rope_length * 0.66, 5.5, 6.8)
	if grounded:
		grounded = false
		velocity = Vector2(7.0, 5.0)
		position.y += 0.025
	_event("latch", current_anchor)

func _land(previous: Vector2) -> void:
	for roof in route["roofs"]:
		var plane := float(roof["height"]) + BODY_RADIUS
		if previous.y < plane - 0.001 or position.y > plane or previous.y <= position.y:
			continue
		var alpha := clampf((previous.y - plane) / (previous.y - position.y), 0.0, 1.0)
		var impact_x := lerpf(previous.x, position.x, alpha)
		var half_width := float(roof["width"]) * 0.5 - BODY_RADIUS * 0.35
		if absf(impact_x - float(roof["x"])) > half_width:
			continue
		var landing_speed := absf(velocity.y)
		position = Vector2(impact_x, plane)
		velocity = Vector2.ZERO
		grounded = true
		roof_id = int(roof["id"])
		current_anchor = -1
		_latched_this_press = true
		_landing_lock = 0.12
		_event("land", roof_id, {"clean": landing_speed <= float(_effects["clean_speed"]), "speed": landing_speed})
		if bool(roof["delivery"]) and not delivered.has(roof_id):
			# Order is explicit: skipping a glowing parcel does not silently count.
			if roof_id != delivered.size() + 1:
				_fail("A parcel rooftop was skipped. Follow the glowing pads in order.")
				return
			delivered.append(roof_id)
			if landing_speed <= float(_effects["clean_speed"]):
				clean += 1
				combo += 1
				best_combo = maxi(best_combo, combo)
			else:
				combo = 0
			_event("delivery", roof_id, {"clean": landing_speed <= float(_effects["clean_speed"]), "combo": combo})
			if route.get("mode") == "endless":
				_time_bonus += 8.0
				if delivered.size() >= route["roofs"].size() - 4:
					Routes.extend_endless(route)
					_event("course_extended")
			current_checkpoint = _checkpoint()
			_event("checkpoint", roof_id)
			if route.get("mode") != "endless" and delivered.size() == route["roofs"].size() - 1:
				status = "won"
				_event("win")
		return

func _collect(previous: Vector2) -> void:
	for pickup in route.get("pickups", []):
		var id := int(pickup["id"])
		if collected.has(id):
			continue
		var point := _vector(pickup["position"])
		var nearest := Geometry2D.get_closest_point_to_segment(point, previous, position)
		if nearest.distance_to(point) <= 1.2:
			collected.append(id)
			stamps += 1
			_event("stamp", id, {"position": point})

func anchor_position(index: int, at_time: float = -1.0) -> Vector2:
	if index < 0 or index >= route["anchors"].size():
		return position
	var anchor: Dictionary = route["anchors"][index]
	var result := _vector(anchor["position"])
	if anchor.get("motion", "fixed") == "vertical":
		result.y += sin((time if at_time < 0.0 else at_time) * TAU / float(anchor.get("period", 5.0)) + float(anchor.get("phase", 0.0))) * float(anchor.get("amplitude", 0.0))
	return result

func deadline() -> float:
	return float(route.get("time_limit", 90.0)) + float(_effects["extra_time"]) + _time_bonus

func remaining_time() -> float:
	return maxf(0.0, deadline() - time)

func grade() -> int:
	if status != "won" and status != "banked":
		return 0
	var result := 1
	if stamps >= int(route.get("stamp_target", 1)):
		result += 1
	if time <= float(route.get("star_time", 0.0)) and clean >= delivered.size():
		result += 1
	return result

func can_bank() -> bool:
	return route.get("mode") == "endless" and status == "playing" and grounded and not delivered.is_empty()

func bank_endless() -> bool:
	if not can_bank():
		return false
	status = "banked"
	_event("win", -1, {"banked": true})
	return true

func _fail(reason: String) -> void:
	status = "failed"
	failure_reason = reason
	current_anchor = -1
	_event("fail", -1, {"reason": reason})

func reset_to_checkpoint() -> bool:
	if status != "failed" or continuation_used or current_checkpoint.is_empty():
		return false
	position = _vector(current_checkpoint["position"])
	velocity = Vector2.ZERO
	delivered = _integer_ids(current_checkpoint["delivered"])
	collected = _integer_ids(current_checkpoint["collected"])
	stamps = int(current_checkpoint["stamps"])
	clean = int(current_checkpoint["clean"])
	combo = 0
	roof_id = int(current_checkpoint["roof_id"])
	current_anchor = -1
	next_anchor = delivered.size()
	grounded = true
	status = "playing"
	failure_reason = ""
	continuation_used = true
	_time_bonus += maxf(0.0, 30.0 - remaining_time())
	_held = false
	_latched_this_press = false
	_release_cooldown = 0.0
	_accumulator = 0.0
	_event("continue")
	return true

func _checkpoint() -> Dictionary:
	return {"position": [position.x, position.y], "delivered": delivered.duplicate(), "collected": collected.duplicate(), "stamps": stamps, "clean": clean, "roof_id": roof_id}

func view() -> Dictionary:
	var anchor_positions: Array = []
	for index in route["anchors"].size():
		anchor_positions.append(anchor_position(index))
	return {"position": position, "velocity": velocity, "radius": BODY_RADIUS, "current_anchor": current_anchor, "next_anchor": next_anchor, "anchor_positions": anchor_positions, "delivered": delivered, "collected": collected, "stamps": stamps, "time": time, "remaining_time": remaining_time(), "clean": clean, "combo": combo, "best_combo": best_combo, "grounded": grounded, "roof_id": roof_id, "status": status, "checkpoint_roof": int(current_checkpoint.get("roof_id", 0)), "rope_length": rope_length, "can_bank": can_bank(), "failure_reason": failure_reason}

func drain_events() -> Array:
	var result := events.duplicate(true)
	events.clear()
	return result

func _event(type: String, id: int = -1, details: Dictionary = {}) -> void:
	var event := {"type": type, "id": id, "position": position}
	event.merge(details, true)
	events.append(event)

func snapshot() -> Dictionary:
	return {"schema": 1, "run_id": run_id, "route": _encode(route), "gear": gear.duplicate(true), "status": status, "position": [position.x, position.y], "velocity": [velocity.x, velocity.y], "current_anchor": current_anchor, "next_anchor": next_anchor, "delivered": delivered.duplicate(), "collected": collected.duplicate(), "stamps": stamps, "time": time, "clean": clean, "combo": combo, "best_combo": best_combo, "grounded": grounded, "roof_id": roof_id, "checkpoint": current_checkpoint.duplicate(true), "continuation_used": continuation_used, "failure_reason": failure_reason, "rope_length": rope_length, "rope_goal": _rope_goal, "time_bonus": _time_bonus, "held": _held, "latched_this_press": _latched_this_press, "release_cooldown": _release_cooldown, "landing_lock": _landing_lock, "accumulator": _accumulator}

func restore(saved: Dictionary) -> bool:
	if not valid_snapshot(saved):
		return false
	route = _decode_route(saved["route"])
	gear = saved.get("gear", {}).duplicate(true)
	_effects = Upgrades.effects(gear)
	run_id = str(saved.get("run_id", ""))
	status = str(saved["status"])
	position = _vector(saved["position"])
	velocity = _vector(saved["velocity"])
	current_anchor = int(saved.get("current_anchor", -1))
	next_anchor = int(saved.get("next_anchor", 0))
	delivered = _integer_ids(saved["delivered"])
	collected = _integer_ids(saved["collected"])
	stamps = int(saved["stamps"])
	time = float(saved["time"])
	clean = int(saved["clean"])
	combo = int(saved.get("combo", 0))
	best_combo = int(saved.get("best_combo", 0))
	grounded = bool(saved["grounded"])
	roof_id = int(saved["roof_id"])
	current_checkpoint = saved["checkpoint"].duplicate(true)
	current_checkpoint["delivered"] = _integer_ids(current_checkpoint["delivered"])
	current_checkpoint["collected"] = _integer_ids(current_checkpoint["collected"])
	continuation_used = bool(saved.get("continuation_used", false))
	failure_reason = str(saved.get("failure_reason", ""))
	rope_length = float(saved.get("rope_length", 0.0))
	_rope_goal = float(saved.get("rope_goal", 0.0))
	_time_bonus = float(saved.get("time_bonus", 0.0))
	_held = bool(saved.get("held", false))
	_latched_this_press = bool(saved.get("latched_this_press", false))
	_release_cooldown = float(saved.get("release_cooldown", 0.0))
	_landing_lock = float(saved.get("landing_lock", 0.0))
	_accumulator = float(saved.get("accumulator", 0.0))
	events.clear()
	return true

static func valid_snapshot(saved: Dictionary) -> bool:
	if int(saved.get("schema", 0)) != 1 or not saved.get("route") is Dictionary:
		return false
	if not _valid_course(saved["route"]):
		return false
	if not str(saved.get("status", "")) in ["playing", "won", "failed", "banked"]:
		return false
	for key in ["position", "velocity"]:
		if not saved.get(key) is Array or saved[key].size() != 2:
			return false
		for value in saved[key]:
			if not (value is float or value is int) or not is_finite(float(value)) or absf(float(value)) > 1000000.0:
				return false
	for key in ["time", "stamps", "clean", "roof_id"]:
		var value = saved.get(key, -1)
		if not (value is float or value is int) or not is_finite(float(value)) or float(value) < 0.0 or float(value) > 10000000.0:
			return false
	for key in ["rope_length", "rope_goal", "time_bonus", "release_cooldown", "landing_lock", "accumulator"]:
		if not _finite_number(saved.get(key, 0.0), 0.0, 10000000.0):
			return false
	for key in ["grounded", "continuation_used", "held", "latched_this_press"]:
		if not saved.get(key, false) is bool:
			return false
	if not saved.get("gear", {}) is Dictionary:
		return false
	for key in saved.get("gear", {}):
		if not key in Upgrades.KEYS or not _finite_number(saved["gear"][key], 0.0, 3.0) or float(saved["gear"][key]) != floorf(float(saved["gear"][key])):
			return false
	if not saved.get("delivered") is Array or not saved.get("collected") is Array or not saved.get("checkpoint") is Dictionary:
		return false
	var course: Dictionary = saved["route"]
	for key in ["roofs", "anchors", "pickups", "wind"]:
		if not course.get(key) is Array:
			return false
	if course["roofs"].size() < 2 or course["anchors"].size() != course["roofs"].size() - 1 or course["roofs"].size() > 10000:
		return false
	if saved["delivered"].size() > course["anchors"].size() or int(saved["stamps"]) != saved["collected"].size() or int(saved["clean"]) > saved["delivered"].size():
		return false
	for i in saved["delivered"].size():
		if not _finite_number(saved["delivered"][i], i + 1, i + 1):
			return false
	if int(saved.get("current_anchor", -1)) < -1 or int(saved.get("current_anchor", -1)) >= course["anchors"].size():
		return false
	if int(saved.get("next_anchor", -1)) < 0 or int(saved.get("next_anchor", -1)) >= course["anchors"].size() or int(saved["roof_id"]) >= course["roofs"].size():
		return false
	if not _valid_collected(saved["collected"], course["pickups"]):
		return false
	if saved["status"] == "won" and (course.get("mode") == "endless" or saved["delivered"].size() != course["anchors"].size()):
		return false
	if saved["status"] == "banked" and (course.get("mode") != "endless" or saved["delivered"].is_empty() or not saved["grounded"]):
		return false
	var checkpoint: Dictionary = saved["checkpoint"]
	if not _valid_point(checkpoint.get("position")) or not checkpoint.get("delivered") is Array or not checkpoint.get("collected") is Array:
		return false
	if not _finite_number(checkpoint.get("roof_id"), 0.0, course["roofs"].size() - 1) or not _finite_number(checkpoint.get("clean"), 0.0, saved["clean"]) or not _finite_number(checkpoint.get("stamps"), 0.0, saved["stamps"]):
		return false
	if int(checkpoint["roof_id"]) != checkpoint["delivered"].size() or checkpoint["delivered"].size() > saved["delivered"].size() or int(checkpoint["stamps"]) != checkpoint["collected"].size() or not _valid_collected(checkpoint["collected"], course["pickups"]):
		return false
	for i in checkpoint["delivered"].size():
		if not _finite_number(checkpoint["delivered"][i], i + 1, i + 1):
			return false
	var checkpoint_roof: Dictionary = course["roofs"][int(checkpoint["roof_id"])]
	if absf(float(checkpoint["position"][1]) - float(checkpoint_roof["height"]) - BODY_RADIUS) > 0.01 or absf(float(checkpoint["position"][0]) - float(checkpoint_roof["x"])) > float(checkpoint_roof["width"]) * .5:
		return false
	return true

static func _finite_number(value, minimum: float = -1000000.0, maximum: float = 1000000.0) -> bool:
	return (value is float or value is int) and is_finite(float(value)) and float(value) >= minimum and float(value) <= maximum

static func _valid_point(value) -> bool:
	return value is Array and value.size() == 2 and _finite_number(value[0]) and _finite_number(value[1])

static func _valid_id(value) -> bool:
	return _finite_number(value, 0.0, 100000.0) and float(value) == floorf(float(value))

static func _integer_ids(values: Array) -> Array:
	# valid_snapshot checks IDs before this boundary. Godot JSON parses numbers
	# as floats, while Array.has distinguishes them from live integer IDs.
	var result: Array = []
	for value in values:
		result.append(int(value))
	return result

static func _valid_collected(values: Array, pickups: Array) -> bool:
	var allowed := {}
	for pickup in pickups:
		allowed[int(pickup["id"])] = true
	var seen := {}
	for value in values:
		if not _valid_id(value) or not allowed.has(int(value)) or seen.has(int(value)):
			return false
		seen[int(value)] = true
	return true

static func _valid_course(course: Dictionary) -> bool:
	if not str(course.get("mode", "")) in ["campaign", "daily", "endless"] or not course.get("id") is String or not _valid_point(course.get("start")):
		return false
	for key in ["time_limit", "star_time", "finish_x", "stamp_target"]:
		if not _finite_number(course.get(key), 0.0, 1000000.0):
			return false
	for key in ["roofs", "anchors", "pickups", "wind"]:
		if not course.get(key) is Array or course[key].size() > 10000:
			return false
	var last_x := -INF
	for i in course["roofs"].size():
		var roof = course["roofs"][i]
		if not roof is Dictionary or not _finite_number(roof.get("id"), i, i) or not _finite_number(roof.get("x")) or not _finite_number(roof.get("height"), 0.0, 100.0) or not _finite_number(roof.get("width"), 1.0, 100.0) or not roof.get("delivery") is bool:
			return false
		if float(roof["x"]) <= last_x:
			return false
		last_x = float(roof["x"])
	for i in course["anchors"].size():
		var anchor = course["anchors"][i]
		if not anchor is Dictionary or not _finite_number(anchor.get("id"), i, i) or not _valid_point(anchor.get("position")) or not str(anchor.get("motion", "")) in ["fixed", "vertical"] or not _finite_number(anchor.get("period"), .1, 100.0) or not _finite_number(anchor.get("phase")) or not _finite_number(anchor.get("amplitude"), 0.0, 10.0):
			return false
	var ids := {}
	for pickup in course["pickups"]:
		if not pickup is Dictionary or not _valid_id(pickup.get("id")) or not _valid_point(pickup.get("position")) or ids.has(int(pickup["id"])):
			return false
		ids[int(pickup["id"])] = true
	for wind in course["wind"]:
		if not wind is Dictionary or not _finite_number(wind.get("from")) or not _finite_number(wind.get("to")) or not _finite_number(wind.get("force"), -20.0, 20.0) or float(wind["from"]) > float(wind["to"]):
			return false
	return true

static func _vector(value) -> Vector2:
	if value is Vector2:
		return value
	if value is Array and value.size() == 2:
		return Vector2(float(value[0]), float(value[1]))
	return Vector2.ZERO

static func _encode(value):
	if value is Vector2:
		return [value.x, value.y]
	if value is Dictionary:
		var result := {}
		for key in value:
			result[key] = _encode(value[key])
		return result
	if value is Array:
		var result := []
		for entry in value:
			result.append(_encode(entry))
		return result
	return value

static func _decode_route(saved: Dictionary) -> Dictionary:
	var result := saved.duplicate(true)
	result["start"] = _vector(result.get("start", [0.0, 2.45]))
	for anchor in result["anchors"]:
		anchor["position"] = _vector(anchor["position"])
	for pickup in result["pickups"]:
		pickup["position"] = _vector(pickup["position"])
	return result
