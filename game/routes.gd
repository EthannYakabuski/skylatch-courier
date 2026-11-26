extends RefCounted
## Hand-sequenced skyline grammar: each token is an authored spatial challenge,
## not a random obstacle roll. Adjacent heights accumulate, so order matters.
const DISTRICTS := ["Sunporch Row", "Canal Terraces", "Garden Heights", "Foundry Quarter", "Lantern Market", "Cloudpost Summit"]
const ROUTES := [
	["First-Class Flight", "AA"], ["Two Doors Down", "ABA"], ["A Little Lift", "ACDA"], ["Porchlight Parcels", "BACDAB"], ["Sunny Side Up", "ACFCDA"],
	["Corner Shop Hop", "BADABCA"], ["The Long Balcony", "ABEADBA"], ["Garden Gate", "ACBADFA"], ["Golden Hour Round", "BAFCDABA"], ["Sunporch Special", "ACBEDFABA"],
	["Across the Canal", "BEADAB"], ["Lockkeeper Letters", "BCEDBA"], ["Terrace to Terrace", "CEADFCBA"], ["The Blue Footbridge", "BEBAKDAB"], ["Waterwheel Way", "ACEBKDFA"],
	["Gullwatch Post", "EACDEBCA"], ["Canal Bend", "BCEKABEDA"], ["Bridgehouse Bells", "CEBFADKEA"], ["Evening Reflections", "EBACDKBEA"], ["Canal Express", "CEBKAFDEBA"],
	["Above the Planters", "FCJDAFCA"], ["Greenhouse Rise", "CFCJDKBA"], ["Fern Ladder", "FCFCJDKA"], ["Windowbox Waltz", "ACJDFCEBA"], ["Gentle Garden Breeze", "CGADFCJBA"],
	["Rooftop Orchard", "CJFADGCBA"], ["The Hanging Garden", "FCJDGECBA"], ["Vineyard Vista", "CGFCJDKFA"], ["The Tallest Tree", "JCFGCJDKBA"], ["Garden Grand Tour", "FCJDGACEKBA"],
	["Crane Crossing", "ABHDEBCA"], ["Copper Courtyards", "BEHGADFA"], ["Foundry Lift", "CHADJDKBA"], ["Rivet Rhythm", "BHABHDEBA"], ["Steam and Stamps", "GCHADKBEA"],
	["The Moving Gantry", "AHCHDBEGA"], ["Switchyard Skyline", "BHGECKDBA"], ["Clocktower Mail", "CHJADHBKFA"], ["Last Shift Letters", "GBHACJDHBA"], ["Foundry Night Run", "CHBGJDHKEBA"],
	["Lantern Lane", "BIADHFCBA"], ["Market Opening", "CGIBADHFA"], ["Silk Awning Sprint", "EHIADGJBA"], ["Spicehouse Shortcut", "CHIBDKGFA"], ["The Paper Lantern", "GJHADICBA"],
	["Bellflower Bazaar", "IBHGCJDKBA"], ["Twilight Deliveries", "CHGIBADJFA"], ["Midnight Market", "EHICGJDKBA"], ["Festival of Flight", "GCHIBJDAKFA"], ["Lantern Last Call", "IHCGJDKBEHFA"],
	["Cloudpost Welcome", "CJLABDKGFA"], ["Above the Weather", "GJLCIDKBA"], ["Elevator Express", "CLJADHLKFA"], ["Highline Letters", "ILCGJDKHBA"], ["Summit Switchback", "JCLDKGIBHA"],
	["Silver Cloud Route", "GLCIJDHKEBA"], ["The Highest Balcony", "CJLHIDKGFBA"], ["Top of the City", "LJCGIDHKBFA"], ["Skyline Signature", "IGLJCDHKBEFA"], ["The Grand Dispatch", "CJLGIHDKBEHFA"]
]
# gap, change in roof height, roof width, anchor fraction, anchor height,
# wind acceleration, vertical anchor amplitude. All distances are metres.
const MOTIFS := {
	"A": [10.0, 0.0, 6.4, 0.48, 7.5, 0.0, 0.0],
	"B": [12.0, 0.0, 6.0, 0.50, 7.8, 0.0, 0.0],
	"C": [10.5, 1.6, 6.0, 0.52, 7.7, 0.0, 0.0],
	"D": [11.5, -1.6, 6.2, 0.46, 7.8, 0.0, 0.0],
	"E": [14.0, 0.0, 5.8, 0.50, 8.2, 0.0, 0.0],
	"F": [9.5, 0.8, 5.6, 0.52, 7.5, 0.0, 0.0],
	"G": [12.0, 0.0, 5.8, 0.50, 8.0, -1.0, 0.0],
	"H": [12.0, 0.4, 5.8, 0.50, 8.2, 0.0, 0.65],
	"I": [11.5, 0.0, 4.7, 0.48, 7.9, 0.0, 0.0],
	"J": [12.5, 1.8, 5.6, 0.53, 8.0, 0.4, 0.0],
	"K": [14.0, -2.2, 6.2, 0.46, 8.0, 0.0, 0.0],
	"L": [12.0, 0.5, 5.8, 0.51, 8.5, -0.5, 0.9]
}

static func all() -> Array:
	var result: Array = []
	for index in ROUTES.size():
		result.append(get_route(index))
	return result

static func get_route(index: int) -> Dictionary:
	index = clampi(index, 0, ROUTES.size() - 1)
	var definition: Array = ROUTES[index]
	return _build("route-%02d" % (index + 1), index, str(definition[0]), str(definition[1]), "campaign", index / 10, 0)

static func daily(date_key: String) -> Dictionary:
	var seed_value := 2166136261
	for byte in date_key.to_utf8_buffer():
		seed_value = ((seed_value ^ byte) * 16777619) & 0x7fffffff
	var alphabet := "ABCD EFGH".replace(" ", "")
	var sequence := "A"
	for i in 7:
		seed_value = (1103515245 * seed_value + 12345) & 0x7fffffff
		sequence += alphabet[seed_value % alphabet.length()]
	sequence += "A"
	var result := _build("daily-" + date_key, -1, "Daily Dispatch", sequence, "daily", seed_value % 6, seed_value)
	result["date_key"] = date_key
	return result

static func endless(seed_value: int) -> Dictionary:
	var result := _build("endless-%d" % seed_value, -1, "Endless Post", "ABACDBEFAB", "endless", posmod(seed_value, 6), seed_value)
	result["time_limit"] = 75.0
	return result

static func _build(id: String, index: int, title: String, sequence: String, mode: String, district: int, seed_value: int) -> Dictionary:
	var roofs: Array = [{"id": 0, "x": 0.0, "width": 7.0, "height": 2.0, "delivery": false, "checkpoint": true}]
	var anchors: Array = []
	var pickups: Array = []
	var winds: Array = []
	var x := 0.0
	var height := 2.0
	for stage in sequence.length():
		var token := sequence[stage]
		var motif: Array = MOTIFS[token]
		var next_height := clampf(height + float(motif[1]), 1.5, 10.0)
		var next_x := x + float(motif[0])
		var anchor_position := Vector2(lerpf(x, next_x, float(motif[3])), maxf(height, next_height) + float(motif[4]))
		anchors.append({"id": stage, "position": anchor_position, "radius": 16.0, "motion": "vertical" if float(motif[6]) > 0.0 else "fixed", "amplitude": float(motif[6]), "period": 4.6 + float(stage % 3) * 0.5, "phase": float(stage) * 0.8, "motif": token})
		roofs.append({"id": stage + 1, "x": next_x, "width": float(motif[2]), "height": next_height, "delivery": true, "checkpoint": true, "motif": token})
		pickups.append({"id": stage * 2, "position": Vector2(anchor_position.x + 1.8, maxf(height, next_height) + 1.2)})
		if stage % 3 == 2:
			pickups.append({"id": stage * 2 + 1, "position": Vector2(anchor_position.x + 3.4, maxf(height, next_height) + 3.0)})
		if not is_zero_approx(float(motif[5])):
			winds.append({"from": x + 2.0, "to": next_x - 2.0, "force": float(motif[5])})
		x = next_x
		height = next_height
	var limit := 35.0 + sequence.length() * 6.5
	return {"schema": 1, "id": id, "index": index, "name": title, "district": district, "district_name": DISTRICTS[district], "mode": mode, "seed": seed_value, "pattern": sequence, "anchors": anchors, "roofs": roofs, "pickups": pickups, "wind": winds, "start": Vector2(0.0, 2.45), "finish_x": x, "time_limit": limit, "star_time": 9.0 + sequence.length() * 4.5, "stamp_target": maxi(1, int(ceil(sequence.length() * 0.65))), "hint": "Hold to latch. Lift to fly. Land on every glowing rooftop."}

static func extend_endless(course: Dictionary) -> void:
	if course.get("mode") != "endless":
		return
	var roofs: Array = course["roofs"]
	var anchors: Array = course["anchors"]
	var pickups: Array = course["pickups"]
	var alphabet := "ABCDE FGH IJKL".replace(" ", "")
	var seed_value := int(course.get("seed", 1))
	for i in 8:
		var stage := anchors.size()
		var token := alphabet[posmod(seed_value + stage * 7 + stage * stage, mini(alphabet.length(), 6 + stage / 8))]
		var motif: Array = MOTIFS[token]
		var previous: Dictionary = roofs.back()
		var x := float(previous["x"])
		var height := float(previous["height"])
		var next_height := clampf(height + float(motif[1]), 1.5, 10.0)
		var next_x := x + float(motif[0])
		var anchor_position := Vector2(lerpf(x, next_x, float(motif[3])), maxf(height, next_height) + float(motif[4]))
		anchors.append({"id": stage, "position": anchor_position, "radius": 16.0, "motion": "vertical" if float(motif[6]) > 0.0 else "fixed", "amplitude": float(motif[6]), "period": 5.0, "phase": stage * 0.8, "motif": token})
		roofs.append({"id": stage + 1, "x": next_x, "width": float(motif[2]), "height": next_height, "delivery": true, "checkpoint": true, "motif": token})
		pickups.append({"id": stage * 2, "position": Vector2(anchor_position.x + 1.8, maxf(height, next_height) + 1.2)})
		if not is_zero_approx(float(motif[5])):
			course["wind"].append({"from": x + 2.0, "to": next_x - 2.0, "force": float(motif[5])})
	course["finish_x"] = float(roofs.back()["x"])
