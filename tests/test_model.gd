extends SceneTree
const Routes = preload("res://game/routes.gd")
const Run = preload("res://game/run.gd")
const Upgrades = preload("res://game/upgrades.gd")
var checks := 0
var failures: Array = []
var endless_witness: Dictionary = {}

func _initialize() -> void:
	call_deferred("_run")

func check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures.append(message)
		push_error(message)

func _run() -> void:
	var patterns := {}
	var witnesses: Array = []
	for index in 60:
		var course := Routes.get_route(index)
		check(not patterns.has(course["pattern"]), "Unique authored sequence %d" % index)
		patterns[course["pattern"]] = true
		var witness := solve(course)
		check(bool(witness.get("ok", false)), "Base-gear input reachability route %d %s: %s" % [index + 1, course["name"], str(witness)])
		if not bool(witness.get("ok", false)):
			continue
		var replay := Run.new(course)
		for action in witness["actions"]:
			for frame in int(action["frames"]):
				replay.tick(1.0 / 60.0, bool(action["held"]))
		check(replay.status == "won", "Fresh ordinary-input witness wins route %d" % (index + 1))
		check(replay.delivered.size() == course["roofs"].size() - 1, "All parcel pads physically landed %d" % index)
		check(replay.clean == replay.delivered.size(), "Clean base-gear witness %d" % index)
		check(replay.stamps >= int(course["stamp_target"]), "Airborne Stamp grading target accessible %d" % index)
		witnesses.append({"route": course["id"], "frames_per_second": 60, "actions": witness["actions"], "time": replay.time, "stamps": replay.stamps, "grade": replay.grade(), "provenance": "Godot headless model; ordinary held/released input, no teleport or progress injection. Not native gameplay."})
		print("ROUTE ", index + 1, " ", course["name"], " time=", snappedf(replay.time, .01), " stamps=", replay.stamps, " grade=", replay.grade())
		if index in [0, 9, 19, 29, 39, 49, 59]:
			var forty_five := solve(course, 45)
			check(bool(forty_five.get("ok", false)), "45fps timing and swept landing route %d" % index)
	var daily_a := Routes.daily("2026-11-25")
	var daily_b := Routes.daily("2026-11-25")
	check(daily_a == daily_b, "Date seed repeatable")
	check(daily_a["pattern"] != Routes.daily("2026-11-26")["pattern"], "Distinct date changes route")
	check(bool(solve(daily_a).get("ok", false)), "Daily dispatch playable with base gear")
	_test_boundaries()
	var report := {"schema": 1, "provenance": "Model-level Godot input witnesses only. Native Android/Web ordinary gameplay is separate acceptance.", "checks": checks, "failures": failures, "witnesses": witnesses, "endless_witness": endless_witness}
	var path := "res://build/model-witnesses.json"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path).get_base_dir())
	var output := FileAccess.open(path, FileAccess.WRITE)
	check(output != null, "Input witness report written to isolated build output")
	report["checks"] = checks
	if output:
		output.store_string(JSON.stringify(report, "\t"))
		output.close()
	print("MODEL CHECKS ", checks, " FAILURES ", failures.size(), " REPORT ", ProjectSettings.globalize_path(path))
	if failures.is_empty():
		print("MODEL PASS checks=", checks)
	else:
		print("MODEL FAIL checks=", checks, " failures=", failures.size())
	quit(0 if failures.is_empty() else 1)

## Search only hold/release durations, then replay the selected input tape from
## a fresh run. Branch snapshots are an optimization, never route acceptance.
static func solve(course: Dictionary, fps: int = 60, stop_after: int = -1) -> Dictionary:
	var run := Run.new(course)
	var actions: Array = []
	var target_count: int = course["roofs"].size() - 1 if stop_after < 0 else stop_after
	for stage in target_count:
		var before := run.snapshot()
		var best: Dictionary = {}
		var best_score := -INF
		var durations: Array = []
		for seconds in [1.15, 1.35, 1.55, 1.75, 1.95, 2.15, .95, .75, 2.35, 2.55, 2.75]:
			durations.append(int(round(seconds * fps)))
		for frames in range(int(.35 * fps), int(2.9 * fps), maxi(1, int(fps / 30))):
			if not durations.has(frames):
				durations.append(frames)
		for hold_frames in durations:
			var candidate := Run.new(course)
			if not candidate.restore(before):
				return {"ok": false, "stage": stage, "reason": "invalid own snapshot"}
			for frame in hold_frames:
				candidate.tick(1.0 / fps, true)
			var released_frames := 0
			while candidate.status == "playing" and (not candidate.grounded or candidate.delivered.size() == stage) and released_frames < fps * 5:
				candidate.tick(1.0 / fps, false)
				released_frames += 1
				if candidate.grounded and candidate.delivered.size() == stage:
					break
			if candidate.delivered.size() != stage + 1 or candidate.status == "failed" or candidate.clean < stage + 1:
				continue
			var target: Dictionary = candidate.route["roofs"][stage + 1]
			var score := -absf(candidate.position.x - float(target["x"])) + float(candidate.stamps - run.stamps) * 2.5
			if score > best_score:
				best_score = score
				best = {"snapshot": candidate.snapshot(), "held_frames": hold_frames, "released_frames": released_frames}
			if candidate.stamps > run.stamps and absf(candidate.position.x - float(target["x"])) < 1.0:
				break
		if best.is_empty():
			return {"ok": false, "stage": stage, "position": run.position, "time": run.time}
		actions.append({"held": true, "frames": best["held_frames"]})
		actions.append({"held": false, "frames": best["released_frames"] + int(ceil(.15 * fps))})
		# Replay on the canonical model; no chosen-state injection.
		for frame in int(best["held_frames"]):
			run.tick(1.0 / fps, true)
		for frame in int(best["released_frames"]) + int(ceil(.15 * fps)):
			run.tick(1.0 / fps, false)
		if run.delivered.size() != stage + 1:
			return {"ok": false, "stage": stage, "reason": "canonical replay diverged"}
	return {"ok": run.status == "won" or (stop_after > 0 and run.delivered.size() == stop_after), "actions": actions, "snapshot": run.snapshot()}

func _test_boundaries() -> void:
	var idle := Run.new(Routes.get_route(0))
	for i in 120:
		idle.tick(1.0 / 60.0, false)
	check(idle.grounded and idle.delivered.is_empty() and idle.position.is_equal_approx(Vector2(0.0, 2.45)), "No passive delivery or movement")
	var held_forever := Run.new(Routes.get_route(0))
	for i in 600:
		held_forever.tick(1.0 / 60.0, true)
	check(held_forever.delivered.size() <= 1 and held_forever.status != "won", "Holding forever cannot auto-complete the route")
	var falling := Run.new(Routes.get_route(0))
	for i in 12:
		falling.tick(1.0 / 60.0, true)
	for i in 600:
		falling.tick(1.0 / 60.0, false)
	check(falling.status == "failed", "Early release fails through physical miss")
	check(falling.reset_to_checkpoint(), "Checkpoint continuation valid once")
	check(falling.continuation_used and falling.grounded and falling.remaining_time() >= 29.9, "Continuation restores useful safe position and time")
	check(not falling.reset_to_checkpoint(), "Cannot duplicate continuation")
	var attached := Run.new(Routes.get_route(0))
	for i in 40:
		attached.tick(1.0 / 60.0, true)
	var clone := Run.new()
	check(clone.restore(attached.snapshot()), "Airborne snapshot restores")
	for i in 30:
		attached.tick(1.0 / 60.0, i < 10)
		clone.tick(1.0 / 60.0, i < 10)
	check(attached.snapshot() == clone.snapshot(), "Cold model restore preserves physical trajectory")
	var corruption := attached.snapshot()
	corruption["position"] = [NAN, 4.0]
	check(not clone.restore(corruption), "Reject nonfinite position")
	corruption = attached.snapshot()
	corruption["delivered"] = [2]
	check(not clone.restore(corruption), "Reject out-of-order delivery snapshot")
	for field in ["anchors", "roofs", "pickups", "wind"]:
		corruption = attached.snapshot()
		corruption["route"][field] = [null]
		check(not clone.restore(corruption), "Reject malformed nested " + field)
	corruption = attached.snapshot()
	corruption["checkpoint"]["position"] = [INF]
	check(not clone.restore(corruption), "Reject corrupt checkpoint before recovery")
	corruption = attached.snapshot()
	corruption["time_bonus"] = NAN
	check(not clone.restore(corruption), "Reject nonfinite continuation budget")
	corruption = attached.snapshot()
	corruption["gear"] = {"reach": 99}
	check(not clone.restore(corruption), "Reject out-of-bounds gear in snapshot")
	var after := clone.snapshot()
	clone.tick(-1.0, true)
	clone.tick(NAN, true)
	check(clone.snapshot() == after, "Reject invalid deltas without mutating")
	for key in Upgrades.KEYS:
		check(Upgrades.cost(3) == -1 and Upgrades.level({key: 100}, key) == 3, "Equipment cap " + key)
	var endless_course := Routes.endless(20261125)
	var endless := Run.new(endless_course)
	check(not endless.bank_endless(), "Cannot bank an empty run")
	var solved := solve(endless_course, 60, 50)
	check(bool(solved.get("ok", false)), "Endless first fifty deliveries use ordinary input")
	if bool(solved.get("ok", false)):
		endless_witness = solved.duplicate(true)
		endless_witness["frames_per_second"] = 60
		endless_witness["provenance"] = "Godot headless model; fifty deliveries reached through ordinary held/released input, then explicitly banked. Not native gameplay."
		endless.restore(solved["snapshot"])
		check(endless.route["roofs"].size() > endless_course["roofs"].size(), "Endless appends reachable authored geometry before initial course ends")
		check(endless.can_bank() and endless.bank_endless(), "Safe bank available on parcel roof")
		check(endless.status == "banked" and not endless.bank_endless(), "Bank terminal exactly once")
		endless_witness["end_action"] = "bank_endless"
		endless_witness["banked_status"] = endless.status
		print("ENDLESS INPUT WITNESS deliveries=", endless.delivered.size(), " authored_roofs=", endless.route["roofs"].size(), " time=", snappedf(endless.time, .01), " banked=", endless.status)
		var terminal := endless.snapshot()
		endless.tick(1.0 / 60.0, true)
		check(endless.snapshot() == terminal, "Banked world does not advance")
