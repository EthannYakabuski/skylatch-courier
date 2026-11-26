extends RefCounted
## Comfort upgrades. Every campaign route is designed for level-zero equipment.

const MAX_LEVEL := 3
const COSTS := [45, 95, 160]
const KEYS := ["reach", "cushion", "steadiness", "satchel", "clock"]
const DEFINITIONS := {
	"reach": {"name": "Longline Grip", "description": "+1.2 m latch reach per level. Catch the next anchor earlier.", "unit": "m reach", "step": 1.2},
	"cushion": {"name": "Cloudsoles", "description": "+1.5 m/s clean-landing tolerance per level. Every safe landing still delivers.", "unit": "landing tolerance", "step": 1.5},
	"steadiness": {"name": "Windweave Cape", "description": "Reduce crosswind by 15% per level; flight and gravity stay predictable.", "unit": "% wind resistance", "step": 15},
	"satchel": {"name": "Stamp Satchel", "description": "+2 earned Stamps per completed route per level. No bonus for abandoning.", "unit": "completion Stamps", "step": 2},
	"clock": {"name": "Parcel Watch", "description": "+5 seconds to the dispatch deadline per level. Star targets stay unchanged.", "unit": "seconds", "step": 5}
}

static func level(gear: Dictionary, key: String) -> int:
	return clampi(int(gear.get(key, 0)), 0, MAX_LEVEL)

static func cost(current_level: int) -> int:
	return COSTS[current_level] if current_level >= 0 and current_level < MAX_LEVEL else -1

static func info(key: String, current_level: int = 0) -> Dictionary:
	var result: Dictionary = DEFINITIONS.get(key, {}).duplicate(true)
	if result.is_empty():
		return result
	result["id"] = key
	result["level"] = clampi(current_level, 0, MAX_LEVEL)
	result["max_level"] = MAX_LEVEL
	result["cost"] = cost(current_level)
	return result

static func all(gear: Dictionary = {}) -> Array:
	var result: Array = []
	for key in KEYS:
		result.append(info(key, level(gear, key)))
	return result

static func effects(gear: Dictionary = {}) -> Dictionary:
	return {"reach": 16.0 + 1.2 * level(gear, "reach"), "clean_speed": 12.0 + 1.5 * level(gear, "cushion"), "wind_scale": 1.0 - 0.15 * level(gear, "steadiness"), "stamp_bonus": 2 * level(gear, "satchel"), "extra_time": 5.0 * level(gear, "clock")}
