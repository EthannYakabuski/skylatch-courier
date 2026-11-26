extends RefCounted
## Durable local progress. Every economy mutation is staged and saved before it
## becomes visible. SDK callbacks are receipts; only a persisted earned receipt
## can restore one checkpoint, and restoration always returns paused.

const RunModel = preload("res://game/run.gd")

const FORMAT := "skylatch-profile-v1"
const DEFAULT_PATH := "user://skylatch-v1/profile.json"
const GEAR_KEYS := ["reach", "cushion", "steadiness", "satchel", "clock"]
const UPGRADE_COSTS := [45, 95, 160]
const GIFT_VALUES := [12, 15, 18, 22, 26, 32, 45]
const QUESTS := [
	{"id": "deliveries", "name": "Neighborhood round", "description": "Deliver 6 parcels in completed dispatches.", "target": 6, "payout": 18},
	{"id": "stamps", "name": "Stamp collector", "description": "Collect 12 stamps in completed dispatches.", "target": 12, "payout": 20},
	{"id": "clean_landings", "name": "Soft footsteps", "description": "Make 4 clean landings in completed dispatches.", "target": 4, "payout": 16}
]
const METRICS := ["completed", "deliveries", "stamps", "clean_landings", "best_combo", "total_stars", "districts", "upgrades", "xp", "daily_completed", "endless_banked", "perfect_routes", "endless_best", "daily_best"]

var path: String
var state: Dictionary = {}
var last_error := ""
var recovery_note := ""
var _revoked_tokens: Dictionary = {}
## Deliberate isolated-test fault hook. Production code never sets this.
var test_fail_stage := ""

func _init(save_path: String = DEFAULT_PATH) -> void:
	path = save_path
	state = _fresh()

func _fresh() -> Dictionary:
	var metrics := {}
	var gears := {}
	for key in METRICS:
		metrics[key] = 0
	for key in GEAR_KEYS:
		gears[key] = 0
	return {"schema": 1, "revision": 0, "stamps": 0, "xp": 0, "rank": 1,
		"unlocked_route": 0, "stars": {}, "gears": gears,
		"settings": {"music": true, "sfx": true, "vibration": true, "reduced_motion": false},
		"metrics": metrics, "active": {}, "settled": {}, "quests": {},
		"claimed_gifts": {}, "gift_last": "", "gift_day": 0, "daily_wins": {},
		"reward": {}, "run_counter": 0, "rounds_settled": 0,
		"leaderboards": {"campaign_mastery": 0, "endless_post": 0, "daily_dispatch": 0}}

func load_profile() -> Dictionary:
	last_error = ""
	recovery_note = ""
	if FileAccess.file_exists(path):
		var primary := _read(path)
		if primary.ok:
			state = primary.data
			var reconciled := _retire_interrupted_request()
			if not reconciled.ok:
				return reconciled
			return {"ok": true, "recovered": false, "reason": ""}
		if not _quarantine(path):
			return _error("Could not preserve the damaged save. Progress has not been replaced.")
		recovery_note = "Damaged primary save preserved. "
	if FileAccess.file_exists(path + ".bak"):
		var backup := _read(path + ".bak")
		if backup.ok:
			var restored := _write(backup.data)
			if not restored.ok:
				return restored
			state = backup.data
			var reconciled := _retire_interrupted_request()
			if not reconciled.ok:
				return reconciled
			recovery_note += "Recovered the previous verified save."
			return {"ok": true, "recovered": true, "reason": recovery_note}
		if not _quarantine(path + ".bak"):
			return _error("Could not preserve the damaged backup. Progress has not been replaced.")
		recovery_note += "Damaged backup preserved. "
	var fresh := _fresh()
	var created := _write(fresh)
	if created.ok:
		state = fresh
		if not recovery_note.is_empty():
			recovery_note += "Started a new local profile."
		return {"ok": true, "recovered": not recovery_note.is_empty(), "reason": recovery_note}
	return created

func _retire_interrupted_request() -> Dictionary:
	# A new process cannot inherit a fullscreen presentation. An earned receipt
	# survives; a mere request does not permanently block another explicit opt-in.
	if not state.reward.is_empty() and state.reward.get("state") == "requested" and not state.reward.get("earned", false):
		var next := state.duplicate(true)
		next.reward.state = "cancelled"
		return _commit(next)
	return {"ok": true, "reason": ""}

func save_profile() -> Dictionary:
	return _commit(state.duplicate(true))

func _commit(next: Dictionary) -> Dictionary:
	if not next.get("reward", {}).is_empty() and _revoked_tokens.has(next.reward.get("token", "")):
		next.reward.earned = false
		next.reward.state = "cancelled"
	if not _valid(next):
		return _error("Save data failed validation; existing progress was retained.")
	if FileAccess.file_exists(path):
		var current := _read(path)
		if not current.ok or int(current.data.revision) != int(state.revision):
			return _error("Progress changed on disk. Reload before applying another change.")
	next.revision = int(state.revision) + 1
	var result := _write(next)
	if result.ok:
		state = next
		last_error = ""
	return result

func _write(data: Dictionary) -> Dictionary:
	if not _valid(data):
		return _error("Invalid profile data.")
	var absolute := ProjectSettings.globalize_path(path)
	var make_dir := DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	if make_dir != OK:
		return _error("Storage folder is unavailable (%s)." % error_string(make_dir))
	var temporary := path + ".tmp"
	var payload := JSON.stringify(data, "", true, true)
	var envelope := JSON.stringify({"format": FORMAT, "sha256": payload.sha256_text(), "payload": payload})
	if test_fail_stage == "open":
		return _error("Isolated test: simulated storage open failure.")
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return _error("Could not open the temporary save (%s)." % error_string(FileAccess.get_open_error()))
	file.store_string(envelope)
	file.flush()
	var write_error := file.get_error()
	file.close()
	if write_error != OK or test_fail_stage == "write":
		return _error("Could not finish writing the temporary save.")
	var verified := _read(temporary)
	if not verified.ok:
		return _error("Temporary save verification failed.")
	# The verified old primary is retained as a backup. Never replace a known
	# good backup with a corrupt primary (load_profile quarantines it first).
	var moved_primary := false
	if FileAccess.file_exists(path):
		if not _read(path).ok:
			return _error("Existing save changed or is damaged; reload before saving.")
		if FileAccess.file_exists(path + ".bak"):
			var remove_error := DirAccess.remove_absolute(ProjectSettings.globalize_path(path + ".bak"))
			if remove_error != OK:
				return _error("Could not rotate the backup (%s)." % error_string(remove_error))
		var rotate_error := DirAccess.rename_absolute(absolute, absolute + ".bak")
		if rotate_error != OK:
			return _error("Could not preserve the previous save (%s)." % error_string(rotate_error))
		moved_primary = true
	var promote_error := ERR_CANT_CREATE if test_fail_stage == "promote" else DirAccess.rename_absolute(ProjectSettings.globalize_path(temporary), absolute)
	if promote_error != OK:
		if moved_primary:
			var rollback_error := DirAccess.rename_absolute(absolute + ".bak", absolute)
			if rollback_error != OK:
				return _error("Save promotion failed; the previous save remains in its backup and will recover on restart.")
		return _error("Save promotion failed; previous progress was retained.")
	return {"ok": true, "reason": ""}

func _read(file_path: String) -> Dictionary:
	var file := FileAccess.open(file_path, FileAccess.READ)
	if file == null:
		return {"ok": false}
	if file.get_length() > 8388608:
		file.close()
		return {"ok": false}
	var text := file.get_as_text()
	file.close()
	var parser := JSON.new()
	if parser.parse(text) != OK:
		return {"ok": false}
	var envelope = parser.data
	if not envelope is Dictionary or envelope.get("format") != FORMAT:
		return {"ok": false}
	if not envelope.get("payload") is String or not envelope.get("sha256") is String:
		return {"ok": false}
	if envelope.payload.sha256_text() != envelope.sha256:
		return {"ok": false}
	if parser.parse(envelope.payload) != OK:
		return {"ok": false}
	var data = parser.data
	if not data is Dictionary or not _valid(data):
		return {"ok": false}
	return {"ok": true, "data": data}

func _quarantine(file_path: String) -> bool:
	var stamp := "%d-%d" % [int(Time.get_unix_time_from_system()), Time.get_ticks_usec()]
	return DirAccess.rename_absolute(ProjectSettings.globalize_path(file_path), ProjectSettings.globalize_path(file_path + ".corrupt-" + stamp)) == OK

func _valid(data: Dictionary) -> bool:
	if data.get("schema") != 1:
		return false
	for key in ["revision", "stamps", "xp", "rank", "unlocked_route", "gift_day", "run_counter", "rounds_settled"]:
		if not _integer(data.get(key), 0, 2000000000):
			return false
	if data.rank < 1 or data.unlocked_route > 59 or data.gift_day > 7:
		return false
	for key in ["stars", "gears", "settings", "metrics", "active", "settled", "quests", "claimed_gifts", "daily_wins", "reward", "leaderboards"]:
		if not data.get(key) is Dictionary:
			return false
	if not data.get("gift_last") is String:
		return false
	for key in GEAR_KEYS:
		if not _integer(data.gears.get(key), 0, 3):
			return false
	for key in ["music", "sfx", "vibration", "reduced_motion"]:
		if not data.settings.get(key) is bool:
			return false
	for key in METRICS:
		if not _integer(data.metrics.get(key), 0, 2000000000):
			return false
	for key in data.stars:
		if not key is String or not _integer(data.stars[key], 0, 3):
			return false
	for key in data.settled:
		if not key is String or not data.settled[key] is Dictionary:
			return false
	for key in data.claimed_gifts:
		if not _date_valid(key) or not _integer(data.claimed_gifts[key], 1, 7):
			return false
	for key in data.daily_wins:
		if not _date_valid(key) or data.daily_wins[key] != true:
			return false
	for date in data.quests:
		if not _date_valid(date) or not data.quests[date] is Dictionary:
			return false
		for quest in QUESTS:
			var entry = data.quests[date].get(quest.id)
			if not entry is Dictionary or not _integer(entry.get("progress"), 0, 2000000000) or not entry.get("claimed") is bool:
				return false
	for key in ["campaign_mastery", "endless_post", "daily_dispatch"]:
		if not _integer(data.leaderboards.get(key), 0, 2000000000):
			return false
	if not data.active.is_empty():
		if not _snapshot_valid(data.active) or not data.active.get("resume_required", false):
			return false
	if not data.reward.is_empty():
		var reward: Dictionary = data.reward
		if not reward.get("token") is String or not reward.get("run_id") is String or not reward.get("state") in ["requested", "earned", "dismissed", "consumed", "cancelled"]:
			return false
		if not reward.get("earned") is bool:
			return false
	return _json_safe(data, 0)

func _integer(value, low: int, high: int) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floor(float(value)) and value >= low and value <= high

func _json_safe(value, depth: int) -> bool:
	if depth > 32:
		return false
	if value == null or value is bool or value is String or value is StringName or value is int:
		return true
	if value is float:
		return is_finite(value)
	if value is Array:
		for item in value:
			if not _json_safe(item, depth + 1):
				return false
		return true
	if value is Dictionary:
		for key in value:
			if not (key is String or key is StringName) or not _json_safe(value[key], depth + 1):
				return false
		return true
	return false

func _snapshot_valid(snap: Dictionary) -> bool:
	# Initial begin_run metadata deliberately has no physics schema. Once a
	# complete Run arrives, validate its nested geometry/checkpoint as well.
	if snap.has("schema") and not RunModel.valid_snapshot(snap):
		return false
	if not snap.get("run_id") is String or snap.run_id.is_empty():
		return false
	if not snap.get("route") is Dictionary or not snap.route.get("id") is String:
		return false
	if not snap.route.get("mode", "campaign") in ["campaign", "daily", "endless"]:
		return false
	if not snap.get("status", "playing") in ["playing", "won", "failed", "banked"]:
		return false
	for key in ["stamps", "clean"]:
		if not _integer(snap.get(key, 0), 0, 1000000):
			return false
	if not snap.get("delivered", []) is Array:
		return false
	if not (snap.get("time", 0) is int or snap.get("time", 0) is float) or not is_finite(float(snap.get("time", 0))) or float(snap.get("time", 0)) < 0:
		return false
	for key in ["position", "velocity"]:
		if snap.has(key):
			if not snap[key] is Array or snap[key].size() != 2:
				return false
			for n in snap[key]:
				if not (n is int or n is float) or not is_finite(float(n)) or absf(float(n)) > 10000000.0:
					return false
	return _json_safe(snap, 0)

func begin_run(route: Dictionary, gear: Dictionary = {}) -> Dictionary:
	if not state.active.is_empty():
		return _error("Resume or abandon the existing dispatch first.")
	if not route.get("id") is String or route.id.is_empty():
		return _error("Dispatch identity is missing.")
	var mode: String = route.get("mode", "campaign")
	var index := int(route.get("index", 0))
	if not mode in ["campaign", "daily", "endless"]:
		return _error("Unknown dispatch mode.")
	if mode == "campaign" and (index < 0 or index > int(state.unlocked_route)):
		return _error("Complete the previous route to unlock this dispatch.")
	var next := state.duplicate(true)
	next.run_counter += 1
	var run_id := "%s-%d-%d" % [route.id, int(Time.get_unix_time_from_system()), int(next.run_counter)]
	# Geometry is supplied by the route catalogue; the first save_active replaces
	# this minimal resumable metadata with a full validated Run snapshot.
	var route_meta := {}
	for key in ["id", "index", "name", "mode", "district", "star_time", "stamp_target", "time_limit", "date_key", "seed"]:
		if route.has(key):
			route_meta[key] = route[key]
	route_meta.mode = mode
	var equipped: Dictionary = state.gears.duplicate(true) if gear.is_empty() else gear.duplicate(true)
	for key in GEAR_KEYS:
		if not _integer(equipped.get(key), 0, int(state.gears[key])):
			return _error("Equipment exceeds owned levels.")
	next.active = {"run_id": run_id, "route": route_meta, "gear": equipped, "status": "playing", "stamps": 0, "clean": 0, "delivered": [], "time": 0.0, "continuation_used": false, "resume_required": true, "created_date": _today()}
	next.reward = {}
	var result := _commit(next)
	if result.ok:
		result.run_id = run_id
	return result

func save_active(run) -> Dictionary:
	var snap: Dictionary = run.snapshot() if run is Object else run.duplicate(true)
	if state.active.is_empty() or snap.get("run_id", "") != state.active.run_id:
		return _error("This dispatch is no longer active.")
	if not _snapshot_valid(snap):
		return _error("Dispatch checkpoint failed validation.")
	if not _route_matches(snap.route, state.active.route):
		return _error("Dispatch route does not match its saved identity.")
	if snap.get("gear", {}) != state.active.get("gear", {}):
		return _error("Equipment cannot change during an active dispatch.")
	var next := state.duplicate(true)
	snap["resume_required"] = true
	snap["created_date"] = state.active.get("created_date", _today())
	next.active = snap
	return _commit(next)

func restore_active() -> Dictionary:
	var restored: Dictionary = state.active.duplicate(true)
	if not restored.is_empty():
		restored.resume_required = true
	return restored

func abandon_active() -> Dictionary:
	if state.active.is_empty():
		return {"ok": true, "reason": "", "duplicate": true}
	var next := state.duplicate(true)
	next.settled[state.active.run_id] = {"outcome": "abandoned", "payout": 0, "xp": 0, "stars": 0}
	next.active = {}
	next.reward = {}
	return _commit(next)

func settle(run) -> Dictionary:
	var snap: Dictionary = run.snapshot() if run is Object else run.duplicate(true)
	var run_id: String = snap.get("run_id", "")
	if state.settled.has(run_id):
		var receipt: Dictionary = state.settled[run_id].duplicate(true)
		receipt.merge({"ok": true, "duplicate": true, "reason": ""})
		return receipt
	if state.active.is_empty() or state.active.run_id != run_id or not _snapshot_valid(snap):
		return _error("No matching active dispatch to settle.")
	if not _route_matches(snap.route, state.active.route):
		return _error("Dispatch identity does not match.")
	if not snap.status in ["won", "failed", "banked"]:
		return _error("Finish or bank the dispatch before settling.")
	var mode: String = snap.route.get("mode", "campaign")
	if (mode == "endless" and snap.status == "won") or (mode != "endless" and snap.status == "banked"):
		return _error("This outcome does not match the dispatch mode.")
	var success: bool = snap.status == "won" or (snap.status == "banked" and mode == "endless")
	if success and snap.delivered.is_empty():
		return _error("A completed dispatch must contain an actual delivery.")
	var next := state.duplicate(true)
	var payout := 0
	var xp := 0
	var stars := 0
	var deliveries: int = snap.delivered.size() if success else 0
	var collected: int = int(snap.get("stamps", 0)) if success else 0
	var clean: int = int(snap.get("clean", 0)) if success else 0
	if success:
		payout = 10 + deliveries * 5 + collected + 2 * int(state.active.get("gear", state.gears).get("satchel", 0))
		xp = 20 + deliveries * 10 + clean * 3
		stars = grade(snap) if mode == "campaign" else 0
		if mode == "campaign":
			next.stars[snap.route.id] = maxi(int(next.stars.get(snap.route.id, 0)), stars)
			next.unlocked_route = maxi(int(next.unlocked_route), mini(59, int(snap.route.get("index", 0)) + 1))
		if mode == "daily":
			var date: String = snap.route.get("date_key", state.active.get("created_date", _today()))
			if not _date_valid(date):
				return _error("Daily dispatch has an invalid date.")
			if not next.daily_wins.has(date):
				payout += 30
				next.daily_wins[date] = true
				next.metrics.daily_completed += 1
			var deadline := float(snap.route.get("time_limit", 0)) + 5.0 * int(state.active.get("gear", state.gears).get("clock", 0)) + float(snap.get("time_bonus", 0))
			var daily_score := deliveries * 100 + collected * 20 + maxi(0, int(deadline - float(snap.get("time", deadline))))
			next.leaderboards.daily_dispatch = maxi(int(next.leaderboards.daily_dispatch), daily_score)
			next.metrics.daily_best = next.leaderboards.daily_dispatch
		if mode == "endless":
			next.metrics.endless_banked += 1
			next.leaderboards.endless_post = maxi(int(next.leaderboards.endless_post), deliveries)
			next.metrics.endless_best = next.leaderboards.endless_post
		next.stamps += payout
		next.xp += xp
		next.rank = rank_for_xp(int(next.xp))
		next.metrics.completed += 1
		next.metrics.deliveries += deliveries
		next.metrics.stamps += collected
		next.metrics.clean_landings += clean
		next.metrics.best_combo = maxi(int(next.metrics.best_combo), int(snap.get("best_combo", 0)))
		next.metrics.xp = next.xp
		var total_stars := 0
		var perfect := 0
		for value in next.stars.values():
			total_stars += int(value)
			if int(value) == 3:
				perfect += 1
		next.metrics.total_stars = total_stars
		next.metrics.perfect_routes = perfect
		if mode == "campaign" and int(snap.route.get("index", 0)) % 10 == 9:
			# A district is cleared by completing its tenth route. Store the
			# authored district identity in the receipt, not a guessed route name.
			var cleared := {}
			for previous in next.settled.values():
				if previous.has("district_final"):
					cleared[str(previous.district_final)] = true
			cleared[str(snap.route.get("district", int(snap.route.get("index", 0)) / 10))] = true
			next.metrics.districts = cleared.size()
		next.leaderboards.campaign_mastery = total_stars
		var quest_date := _today()
		_ensure_quests(next, quest_date)
		for pair in [["deliveries", deliveries], ["stamps", collected], ["clean_landings", clean]]:
			next.quests[quest_date][pair[0]].progress += pair[1]
	next.rounds_settled += 1
	var receipt := {"outcome": snap.status, "payout": payout, "xp": xp, "stars": stars, "deliveries": deliveries, "mode": mode}
	if success and mode == "campaign" and int(snap.route.get("index", 0)) % 10 == 9:
		receipt.district_final = snap.route.get("district", int(snap.route.get("index", 0)) / 10)
	next.settled[run_id] = receipt
	next.active = {}
	next.reward = {}
	var result := _commit(next)
	if result.ok:
		result.merge(receipt)
		result.duplicate = false
	return result

static func grade(snap: Dictionary) -> int:
	if snap.get("status") != "won":
		return 0
	var route: Dictionary = snap.get("route", {})
	var stars := 1
	if int(snap.get("stamps", 0)) >= int(route.get("stamp_target", 1)):
		stars += 1
	# Run.time is elapsed simulation time; pausing and ad time never count.
	if float(snap.get("time", INF)) <= float(route.get("star_time", 0)) and int(snap.get("clean", 0)) >= snap.get("delivered", []).size():
		stars += 1
	return stars

static func rank_for_xp(xp: int) -> int:
	return mini(50, 1 + int(sqrt(maxi(0, xp) / 100.0)))

func buy_upgrade(key: String, expected_level: int = -1) -> Dictionary:
	if not key in GEAR_KEYS:
		return _error("Unknown equipment.")
	var level := int(state.gears[key])
	if expected_level >= 0 and expected_level != level:
		return _error("Equipment changed since this purchase was displayed. Refresh the workshop.")
	if level >= 3:
		return _error("This equipment is already at its maximum level.")
	var cost: int = UPGRADE_COSTS[level]
	if int(state.stamps) < cost:
		return _error("More stamps are needed.")
	var next := state.duplicate(true)
	next.stamps -= cost
	next.gears[key] = level + 1
	next.metrics.upgrades += 1
	var result := _commit(next)
	if result.ok:
		result.merge({"level": level + 1, "cost": cost})
	return result

func set_setting(key: String, value: bool) -> Dictionary:
	if not state.settings.has(key):
		return _error("Unknown setting.")
	var next := state.duplicate(true)
	next.settings[key] = value
	return _commit(next)

func claim_gift(date_key: String = "") -> Dictionary:
	var date := _today() if date_key.is_empty() else date_key
	if not _date_valid(date):
		return _error("Invalid local calendar date.")
	if state.claimed_gifts.has(date):
		return _error("Today's gift has already been collected.")
	if not state.gift_last.is_empty() and date < state.gift_last:
		return _error("The device date moved backwards; gifts resume on a new date.")
	var day := 1
	if not state.gift_last.is_empty() and _day_number(date) - _day_number(state.gift_last) == 1:
		day = int(state.gift_day) % 7 + 1
	var next := state.duplicate(true)
	var payout: int = GIFT_VALUES[day - 1]
	next.stamps += payout
	next.gift_day = day
	next.gift_last = date
	next.claimed_gifts[date] = day
	var result := _commit(next)
	if result.ok:
		result.merge({"payout": payout, "day": day})
	return result

func quest_list(date_key: String = "") -> Array:
	var date := _today() if date_key.is_empty() else date_key
	var out := []
	for definition in QUESTS:
		var entry: Dictionary = definition.duplicate(true)
		var saved: Dictionary = state.quests.get(date, {}).get(entry.id, {"progress": 0, "claimed": false})
		entry.progress = int(saved.progress)
		entry.claimed = bool(saved.claimed)
		entry.ready = entry.progress >= int(entry.target) and not entry.claimed
		out.append(entry)
	return out

func quest_claim(key: String, date_key: String = "") -> Dictionary:
	var date := _today() if date_key.is_empty() else date_key
	if not _date_valid(date):
		return _error("Invalid quest date.")
	for quest in quest_list(date):
		if quest.id != key:
			continue
		if quest.claimed:
			return _error("This quest reward was already collected.")
		if not quest.ready:
			return _error("Complete the quest before collecting its reward.")
		var next := state.duplicate(true)
		_ensure_quests(next, date)
		next.quests[date][key].claimed = true
		next.stamps += int(quest.payout)
		var result := _commit(next)
		if result.ok:
			result.payout = int(quest.payout)
		return result
	return _error("Unknown quest.")

func _ensure_quests(data: Dictionary, date: String) -> void:
	if data.quests.has(date):
		return
	var entries := {}
	for quest in QUESTS:
		entries[quest.id] = {"progress": 0, "claimed": false}
	data.quests[date] = entries

func reward_begin(run_id: String) -> Dictionary:
	if state.active.is_empty() or state.active.run_id != run_id or state.active.get("status") != "failed":
		return _error("A failed active dispatch is required for a second chance.")
	if state.active.get("continuation_used", false):
		return _error("This dispatch already used its second chance.")
	if not state.active.get("checkpoint", {}) is Dictionary or state.active.get("checkpoint", {}).is_empty():
		return _error("No safe delivery checkpoint is available.")
	if not state.reward.is_empty() and state.reward.get("state") in ["requested", "earned", "dismissed"]:
		return _error("A second-chance request is already pending.")
	var token := "%s:reward:%d" % [run_id, int(state.revision) + 1]
	var next := state.duplicate(true)
	next.reward = {"token": token, "run_id": run_id, "state": "requested", "earned": false}
	var result := _commit(next)
	if result.ok:
		result.token = token
	return result

func reward_earned(token: String) -> Dictionary:
	if not _reward_matches(token):
		return _error("Ignored a stale reward callback.")
	if _revoked_tokens.has(token):
		return _error("This presentation failed and cannot grant a reward.")
	if state.reward.earned:
		return {"ok": true, "reason": "", "duplicate": true}
	if state.reward.state != "requested":
		return _error("Ignored a reward callback outside its active presentation.")
	var next := state.duplicate(true)
	next.reward.earned = true
	next.reward.state = "earned"
	return _commit(next)

func reward_dismiss(token: String, sdk_earned: bool = true) -> Dictionary:
	if not _reward_matches(token):
		return _error("Ignored a stale dismissal callback.")
	if state.reward.state in ["consumed", "cancelled", "dismissed"]:
		return {"ok": true, "reason": "", "earned": bool(state.reward.earned), "duplicate": true}
	var next := state.duplicate(true)
	if not sdk_earned:
		# A failed presentation or explicitly unearned SDK outcome cannot leave
		# a pending entitlement behind, even after a contradictory callback.
		next.reward.earned = false
		_revoked_tokens[token] = true
	next.reward.state = "dismissed" if state.reward.earned else "cancelled"
	if not sdk_earned:
		next.reward.state = "cancelled"
	var result := _commit(next)
	if result.ok:
		result.earned = bool(next.reward.earned)
		_revoked_tokens.erase(token)
	return result

func has_pending_earned() -> bool:
	return not state.reward.is_empty() and state.reward.get("earned", false) and state.reward.get("state") in ["earned", "dismissed"] and not _revoked_tokens.has(state.reward.get("token", ""))

func _reward_matches(token: String) -> bool:
	return not state.reward.is_empty() and state.reward.get("token") == token and not state.active.is_empty() and state.reward.get("run_id") == state.active.run_id

func _route_matches(candidate: Dictionary, original: Dictionary) -> bool:
	for key in ["id", "index", "mode", "district", "star_time", "stamp_target", "time_limit", "date_key", "seed"]:
		if original.has(key) and candidate.get(key) != original[key]:
			return false
	return true

func consume_continuation(run) -> Dictionary:
	if not has_pending_earned():
		return _error("No earned second chance is available.")
	var before: Dictionary = run.snapshot()
	if not _reward_matches(state.reward.token) or before.get("run_id") != state.active.run_id or before.get("continuation_used", false):
		return _error("This second chance no longer belongs to the active dispatch.")
	if not run.reset_to_checkpoint():
		return _error("The saved checkpoint could not be restored.")
	var after: Dictionary = run.snapshot()
	after["resume_required"] = true
	after["created_date"] = state.active.get("created_date", _today())
	var next := state.duplicate(true)
	next.active = after
	next.reward.state = "consumed"
	var result := _commit(next)
	if not result.ok:
		run.restore(before)
	else:
		result.resume_required = true
	return result

func achievement_progress() -> Array:
	var file := FileAccess.open("res://game/catalog.json", FileAccess.READ)
	if file == null:
		return []
	var catalog = JSON.parse_string(file.get_as_text())
	file.close()
	if not catalog is Dictionary:
		return []
	var out := []
	for definition in catalog.get("achievements", []):
		var entry: Dictionary = definition.duplicate(true)
		entry.progress = int(state.metrics.get(entry.get("metric", ""), 0))
		entry.unlocked = entry.progress >= int(entry.get("threshold", 1))
		out.append(entry)
	return out

func _today() -> String:
	return Time.get_date_string_from_system()

func _date_valid(value) -> bool:
	if not value is String or value.length() != 10 or value.substr(4, 1) != "-" or value.substr(7, 1) != "-":
		return false
	var parts: PackedStringArray = value.split("-")
	if parts.size() != 3 or not parts[0].is_valid_int() or not parts[1].is_valid_int() or not parts[2].is_valid_int():
		return false
	var year := int(parts[0])
	var month := int(parts[1])
	var day := int(parts[2])
	if year < 2020 or year > 2200 or month < 1 or month > 12:
		return false
	var lengths := [31, 29 if (year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)) else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
	return day >= 1 and day <= lengths[month - 1]

func _day_number(date: String) -> int:
	return int(Time.get_unix_time_from_datetime_string(date + "T00:00:00") / 86400)

func _error(reason: String) -> Dictionary:
	last_error = reason
	return {"ok": false, "reason": reason}
