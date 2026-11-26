extends SceneTree
## Isolated model/storage acceptance. These checks do not represent native SDK
## callbacks, ordinary touch gameplay, or physical-device testing.

const Profile = preload("res://game/profile.gd")
const Run = preload("res://game/run.gd")
const Routes = preload("res://game/routes.gd")
var checks := 0
var failures: Array[String] = []
var folder := ""

class FakeRun:
	extends RefCounted
	var data: Dictionary
	var reset_count := 0
	func _init(snapshot: Dictionary) -> void:
		data = snapshot.duplicate(true)
	func snapshot() -> Dictionary:
		return data.duplicate(true)
	func restore(snapshot: Dictionary) -> bool:
		data = snapshot.duplicate(true)
		return true
	func reset_to_checkpoint() -> bool:
		if data.get("checkpoint", {}).is_empty():
			return false
		reset_count += 1
		data.status = "playing"
		data.continuation_used = true
		data.position = data.checkpoint.position.duplicate()
		data.velocity = [0.0, 0.0]
		return true

func _initialize() -> void:
	folder = "res://build/qa-profile-%d-%d" % [int(Time.get_unix_time_from_system()), Time.get_ticks_usec()]
	_test_defaults_and_settings()
	_test_settlement_and_grading()
	_test_failure_and_abandon()
	_test_upgrades_and_rollback()
	_test_gifts_and_quests()
	_test_daily_and_endless()
	_test_active_restore_validation()
	_test_rewards()
	_test_corruption_and_backup()
	_test_failed_promotion()
	_test_stale_writer()
	_test_catalog_progress()
	_test_real_run_momentum_restore()
	_test_variable_frame_autosave()
	_check(checks >= 100, "Minimum suite coverage executed; parse/runtime aborts cannot pass as zero checks")
	print("PROFILE ACCEPTANCE: %d checks, %d failures (isolated model/storage tests)." % [checks, failures.size()])
	if failures.is_empty():
		print("PROFILE PASS checks=", checks)
	else:
		print("PROFILE FAIL checks=", checks, " failures=", failures.size())
	for failure in failures:
		push_error(failure)
	quit(0 if failures.is_empty() else 1)

func _check(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures.append(label)

func _new(label: String):
	var profile = Profile.new(folder + "/" + label + ".json")
	_check(profile.load_profile().ok, label + ": create isolated profile")
	return profile

func _route(index: int = 0, mode: String = "campaign") -> Dictionary:
	return {"id": "route-%02d" % (index + 1) if mode == "campaign" else mode + "-test", "index": index, "district": int(index / 10), "mode": mode, "name": "Isolated storage fixture", "star_time": 50.0, "stamp_target": 4, "time_limit": 90.0, "date_key": "2026-11-25"}

func _start(profile, mode: String = "campaign", index: int = 0) -> FakeRun:
	var route := _route(index, mode)
	var begun: Dictionary = profile.begin_run(route)
	_check(begun.ok, "start " + mode + " fixture")
	var data := {"run_id": begun.get("run_id", "missing"), "route": route, "gear": profile.state.gears.duplicate(true), "status": "playing", "time": 20.0, "position": [2.0, 3.0], "velocity": [5.0, -1.0], "delivered": ["roof-a", "roof-b"], "collected": ["stamp-a", "stamp-b", "stamp-c", "stamp-d"], "stamps": 4, "clean": 2, "combo": 2, "best_combo": 2, "continuation_used": false, "checkpoint": {"position": [1.0, 2.0], "roof_id": "roof-a"}}
	var run := FakeRun.new(data)
	var saved: Dictionary = profile.save_active(run)
	_check(saved.ok, "full active snapshot saved: " + str(saved.get("reason", "")))
	return run

func _test_defaults_and_settings() -> void:
	var p = _new("defaults")
	_check(p.state.stamps == 0 and p.state.xp == 0 and p.state.rank == 1, "new player economy starts at zero")
	_check(p.state.unlocked_route == 0 and p.state.active.is_empty(), "only first route unlocked at start")
	for key in ["music", "sfx", "vibration", "reduced_motion"]:
		_check(p.set_setting(key, false).ok, "save setting " + key)
	_check(not p.set_setting("unknown", false).ok, "unknown setting rejected")
	var reloaded = Profile.new(p.path)
	_check(reloaded.load_profile().ok, "settings reload")
	for key in ["music", "sfx", "vibration", "reduced_motion"]:
		_check(reloaded.state.settings[key] == false, "setting survives cold reload " + key)
	_check(not p.begin_run(_route(1)).ok, "locked route cannot start")
	_check(Profile.rank_for_xp(0) == 1 and Profile.rank_for_xp(100) == 2 and Profile.rank_for_xp(400) == 3, "XP rank thresholds")

func _test_settlement_and_grading() -> void:
	var p = _new("settlement")
	var run := _start(p)
	_check(not p.settle(run).ok, "playing dispatch cannot pay out")
	run.data.status = "won"
	var result: Dictionary = p.settle(run)
	_check(result.ok and result.payout == 24 and result.xp == 46 and result.stars == 3, "earned completion pays exact documented rewards")
	_check(p.state.unlocked_route == 1 and p.state.metrics.total_stars == 3 and p.state.metrics.perfect_routes == 1, "completion unlocks next route and records stars")
	_check(p.state.metrics.deliveries == 2 and p.state.metrics.stamps == 4 and p.state.metrics.clean_landings == 2, "actual completion metrics recorded")
	_check(p.state.active.is_empty() and p.state.rounds_settled == 1, "successful settlement clears active once")
	var stamps := int(p.state.stamps)
	var repeated: Dictionary = p.settle(run)
	_check(repeated.ok and repeated.get("duplicate", false) and p.state.stamps == stamps and p.state.rounds_settled == 1, "duplicate settlement cannot pay twice")
	var cold = Profile.new(p.path)
	_check(cold.load_profile().ok and cold.settle(run).get("duplicate", false), "settlement ledger survives restart")
	_check(cold.state.stamps == stamps, "restart duplicate keeps exact balance")
	var grade := run.snapshot()
	grade.stamps = 3
	_check(Profile.grade(grade) == 2, "missing stamp target removes stamp star")
	grade.time = 51.0
	_check(Profile.grade(grade) == 1, "late route removes timing and clean star")
	grade.time = 49.0
	grade.clean = 1
	_check(Profile.grade(grade) == 1, "hard landing prevents clean star")
	grade.status = "failed"
	_check(Profile.grade(grade) == 0, "failed route awards no stars")
	var final_run := _start(p)
	final_run.data.route.index = 9
	final_run.data.route.district = 0
	final_run.data.status = "won"
	# Mutating route identity must not unlock an unrelated route.
	_check(not p.settle(final_run).ok, "route index tampering cannot change unlocks")

func _test_failure_and_abandon() -> void:
	var p = _new("failure")
	var run := _start(p)
	run.data.status = "failed"
	_check(p.save_active(run).ok, "failed run retained for optional second chance")
	_check(p.state.active.status == "failed" and p.state.stamps == 0, "failure has no implicit payout")
	_check(not p.state.settled.has(run.data.run_id) and p.state.rounds_settled == 0, "initial death retains the unsettled run ID for optional continuation")
	var result: Dictionary = p.settle(run)
	_check(result.ok and result.payout == 0 and result.xp == 0, "declined failure settles at zero")
	_check(p.state.metrics.completed == 0 and p.state.rounds_settled == 1, "failed round counted for cadence but not success")
	_check(p.settle(run).get("duplicate", false) and p.state.rounds_settled == 1, "repeated declined failure does not count another ad round")
	_check(not p.reward_begin(run.data.run_id).ok, "settled failure cannot obtain recovery")
	var abandoned := _start(p)
	_check(p.abandon_active().ok and p.state.active.is_empty(), "abandon clears saved run")
	abandoned.data.status = "won"
	var receipt: Dictionary = p.settle(abandoned)
	_check(receipt.get("duplicate", false) and receipt.payout == 0, "abandoned run cannot later pay")

func _test_upgrades_and_rollback() -> void:
	var p = _new("upgrades")
	_check(not p.buy_upgrade("reach").ok, "insufficient balance prevents purchase")
	p.state.stamps = 1200
	_check(p.save_profile().ok, "fund isolated upgrade fixture")
	_check(not p.buy_upgrade("invented").ok, "unknown upgrade rejected")
	for level in 3:
		var before := int(p.state.stamps)
		var result: Dictionary = p.buy_upgrade("reach")
		_check(result.ok and result.level == level + 1 and result.cost == [45, 95, 160][level], "correct upgrade price and level %d" % level)
		_check(int(p.state.stamps) == before - int(result.cost), "upgrade debits only its cost")
	_check(not p.buy_upgrade("reach").ok and p.state.gears.reach == 3, "upgrade cap enforced")
	p.test_fail_stage = "open"
	var before: Dictionary = p.state.duplicate(true)
	_check(not p.buy_upgrade("clock").ok, "write failure prevents purchase")
	_check(p.state == before, "failed purchase changes neither balance nor equipment")
	p.test_fail_stage = ""
	var cold = Profile.new(p.path)
	_check(cold.load_profile().ok and cold.state.gears.clock == 0 and cold.state.stamps == before.stamps, "failed purchase absent after restart")
	_check(p.state.metrics.upgrades == 3, "only purchased levels count toward achievement")

func _test_gifts_and_quests() -> void:
	var p = _new("calendar")
	var total := 0
	for day in range(1, 9):
		var result: Dictionary = p.claim_gift("2026-11-%02d" % day)
		var expected: int = Profile.GIFT_VALUES[(day - 1) % 7]
		total += expected
		_check(result.ok and result.payout == expected and result.day == (day - 1) % 7 + 1, "seven-day gift cycle day %d" % day)
	_check(p.state.stamps == total, "gift sum exact")
	_check(not p.claim_gift("2026-11-08").ok and not p.claim_gift("2026-11-04").ok, "duplicate and backwards gift dates rejected")
	_check(not p.claim_gift("2026-02-30").ok and not p.claim_gift("no-date").ok, "invalid calendar dates rejected")
	var gap: Dictionary = p.claim_gift("2026-11-10")
	_check(gap.ok and gap.day == 1, "missed day restarts streak fairly")
	_check(not p.quest_claim("deliveries").ok, "unfinished quest cannot pay")
	for i in 3:
		var run := _start(p)
		run.data.status = "won"
		_check(p.settle(run).ok, "complete dispatch for quest progress %d" % i)
	for quest in p.quest_list():
		_check(quest.ready, "quest progress comes from actual completed snapshots " + quest.id)
		var before := int(p.state.stamps)
		var result: Dictionary = p.quest_claim(quest.id)
		_check(result.ok and int(p.state.stamps) == before + int(quest.payout), "quest pays once " + quest.id)
		_check(not p.quest_claim(quest.id).ok, "duplicate quest claim rejected " + quest.id)
	var cold = Profile.new(p.path)
	_check(cold.load_profile().ok, "quest ledger reload")
	for quest in cold.quest_list():
		_check(quest.claimed and not quest.ready, "quest claims survive restart " + quest.id)

func _test_daily_and_endless() -> void:
	var p = _new("modes")
	var daily := _start(p, "daily")
	daily.data.status = "won"
	var first: Dictionary = p.settle(daily)
	_check(first.ok and first.payout == 54 and p.state.metrics.daily_completed == 1, "daily first clear includes once-per-day bonus")
	var repeat := _start(p, "daily")
	repeat.data.status = "won"
	var second: Dictionary = p.settle(repeat)
	_check(second.ok and second.payout == 24 and p.state.metrics.daily_completed == 1, "daily repeat earns play rewards but no duplicate bonus")
	_check(p.state.unlocked_route == 0 and p.state.stars.is_empty(), "alternate modes do not unlock campaign")
	var endless := _start(p, "endless")
	_check(not p.settle(endless).ok, "unbanked endless cannot pay")
	endless.data.status = "won"
	_check(not p.settle(endless).ok, "endless completion cannot replace an explicit bank")
	endless.data.status = "banked"
	var banked: Dictionary = p.settle(endless)
	_check(banked.ok and banked.payout == 24 and p.state.metrics.endless_banked == 1, "explicit endless bank pays earned haul")
	_check(p.state.leaderboards.endless_post == 2 and p.state.leaderboards.daily_dispatch == 350, "leaderboard values reflect delivery performance and documented formula")
	_check(p.settle(endless).get("duplicate", false) and p.state.metrics.endless_banked == 1, "endless banking is once only")
	var endless_failed := _start(p, "endless")
	endless_failed.data.status = "failed"
	_check(p.settle(endless_failed).payout == 0, "unbanked endless failure earns no haul")

func _test_active_restore_validation() -> void:
	var p = _new("active")
	var run := _start(p)
	_check(not p.begin_run(_route()).ok, "cannot replace an unacknowledged active dispatch")
	var cold = Profile.new(p.path)
	_check(cold.load_profile().ok, "active reload")
	var restored: Dictionary = cold.restore_active()
	_check(restored.resume_required and restored.run_id == run.data.run_id, "cold restore requires explicit Resume")
	_check(restored.position == [2.0, 3.0] and restored.velocity == [5.0, -1.0] and restored.delivered == ["roof-a", "roof-b"], "cold restore keeps actual position, momentum and parcels")
	restored.position[0] = 999
	_check(cold.state.active.position[0] == 2.0, "returned snapshot is a detached copy")
	var malformed := run.snapshot()
	malformed.position = [NAN, 1.0]
	_check(not p.save_active(malformed).ok, "non-finite position rejected")
	malformed = run.snapshot()
	malformed.stamps = -1
	_check(not p.save_active(malformed).ok, "negative collectible count rejected")
	malformed = run.snapshot()
	malformed.run_id = "other-run"
	_check(not p.save_active(malformed).ok, "stale run cannot overwrite active checkpoint")
	malformed = run.snapshot()
	malformed.route.id = "other-route"
	_check(not p.save_active(malformed).ok, "different route cannot overwrite checkpoint")

func _test_rewards() -> void:
	var p = _new("rewards")
	var run := _start(p)
	_check(not p.reward_begin(run.data.run_id).ok, "reward unavailable during healthy play")
	run.data.status = "failed"
	_check(p.save_active(run).ok, "save failed checkpoint before ad offer")
	var offered: Dictionary = p.reward_begin(run.data.run_id)
	_check(offered.ok, "failed run can request opt-in reward")
	_check(not p.reward_begin(run.data.run_id).ok, "concurrent reward request rejected")
	_check(not p.consume_continuation(run).ok, "request alone cannot grant continuation")
	_check(not p.reward_earned("stale-token").ok, "stale earned callback rejected")
	_check(p.reward_dismiss(offered.token, false).ok, "early close recorded")
	_check(not p.consume_continuation(run).ok and run.data.status == "failed", "unearned early close never restores gameplay")
	_check(not p.reward_earned(offered.token).ok, "late earned callback after cancellation rejected")
	var retry: Dictionary = p.reward_begin(run.data.run_id)
	_check(retry.ok and retry.token != offered.token, "fresh opt-in gets a fresh presentation token")
	p.test_fail_stage = "open"
	_check(not p.reward_earned(retry.token).ok and not p.state.reward.earned, "failed earned persistence cannot mint entitlement")
	p.test_fail_stage = ""
	_check(p.reward_earned(retry.token).ok, "real earned receipt persisted")
	_check(p.reward_earned(retry.token).get("duplicate", false), "duplicate earned callback idempotent")
	var cold = Profile.new(p.path)
	_check(cold.load_profile().ok and cold.state.reward.earned, "earned entitlement survives kill before dismissal")
	var resumed := FakeRun.new(cold.restore_active())
	cold.test_fail_stage = "open"
	var before: Dictionary = resumed.snapshot()
	_check(not cold.consume_continuation(resumed).ok and resumed.snapshot() == before, "failed consume persistence rolls runtime back to failed snapshot")
	cold.test_fail_stage = ""
	var consumed: Dictionary = cold.consume_continuation(resumed)
	_check(consumed.ok and consumed.resume_required and resumed.data.continuation_used, "earned recovery restores checkpoint but requires Resume")
	_check(cold.state.reward.state == "consumed" and cold.state.active.resume_required, "used entitlement and paused checkpoint durably committed together")
	_check(not cold.consume_continuation(resumed).ok, "duplicate consume cannot restore twice")
	_check(not cold.reward_begin(resumed.data.run_id).ok, "second chance limited to one per run")
	var final_cold = Profile.new(p.path)
	_check(final_cold.load_profile().ok and final_cold.state.active.continuation_used and final_cold.state.reward.state == "consumed", "consumed entitlement survives restart")
	_check(final_cold.state.rounds_settled == 0 and not final_cold.state.settled.has(resumed.data.run_id), "recovered dispatch has no premature failure settlement or ad cadence count")
	resumed.data.status = "won"
	var recovered_win: Dictionary = final_cold.settle(resumed)
	_check(recovered_win.ok and recovered_win.payout > 0 and recovered_win.xp > 0, "earned-cold-restart recovered win receives its normal payout")
	var recovered_balance := int(final_cold.state.stamps)
	_check(final_cold.state.rounds_settled == 1 and final_cold.state.metrics.completed == 1 and final_cold.state.active.is_empty(), "recovered win settles exactly one successful round")
	_check(final_cold.settle(resumed).get("duplicate", false) and int(final_cold.state.stamps) == recovered_balance and final_cold.state.rounds_settled == 1, "repeated recovered result cannot repay or double-count an ad round")
	var contradiction = _new("reward-failed-show")
	var failed_show := _start(contradiction)
	failed_show.data.status = "failed"
	_check(contradiction.save_active(failed_show).ok, "failed-show fixture checkpoint")
	var offer: Dictionary = contradiction.reward_begin(failed_show.data.run_id)
	_check(offer.ok and contradiction.reward_earned(offer.token).ok, "contradictory SDK fixture earned first")
	_check(contradiction.reward_dismiss(offer.token, false).ok and not contradiction.state.reward.earned, "failed-show outcome revokes contradictory pending receipt")
	_check(not contradiction.consume_continuation(failed_show).ok, "failed show cannot grant continuation")
	var storage_lost = _new("reward-cancel-write-failure")
	var storage_run := _start(storage_lost)
	storage_run.data.status = "failed"
	_check(storage_lost.save_active(storage_run).ok, "cancellation failure fixture saved")
	var storage_offer: Dictionary = storage_lost.reward_begin(storage_run.data.run_id)
	_check(storage_offer.ok and storage_lost.reward_earned(storage_offer.token).ok, "cancellation failure fixture earned")
	storage_lost.test_fail_stage = "open"
	_check(not storage_lost.reward_dismiss(storage_offer.token, false).ok, "cancellation write failure surfaced")
	_check(not storage_lost.has_pending_earned() and not storage_lost.consume_continuation(storage_run).ok, "failed presentation never consumed in current process despite storage failure")
	storage_lost.test_fail_stage = ""
	_check(storage_lost.save_profile().ok and not storage_lost.state.reward.earned, "next successful save durably records pending cancellation")
	var interrupted = _new("reward-interrupted")
	var interrupted_run := _start(interrupted)
	interrupted_run.data.status = "failed"
	_check(interrupted.save_active(interrupted_run).ok, "unearned interrupted fixture checkpoint")
	var pending: Dictionary = interrupted.reward_begin(interrupted_run.data.run_id)
	_check(pending.ok, "unearned request saved before process interruption")
	var restarted = Profile.new(interrupted.path)
	_check(restarted.load_profile().ok and restarted.state.reward.state == "cancelled" and not restarted.state.reward.earned, "cold start retires unearned presentation without granting reward")
	_check(restarted.reward_begin(interrupted_run.data.run_id).ok, "after unearned interruption another explicit opt-in is possible")

func _write_text(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	_check(file != null, "open isolated corruption fixture")
	if file != null:
		file.store_string(text)
		file.close()

func _test_corruption_and_backup() -> void:
	var p = _new("corrupt")
	_check(p.claim_gift("2026-11-25").ok, "create verified backup before corruption")
	_check(p.set_setting("music", false).ok, "preserve gift in rotated backup")
	_write_text(p.path, "{broken-save")
	var recovered = Profile.new(p.path)
	var result: Dictionary = recovered.load_profile()
	_check(result.ok and result.recovered and recovered.state.stamps == 12, "damaged primary recovers previous verified save")
	var dir := DirAccess.open(folder)
	var quarantined := false
	for name in dir.get_files():
		if name.begins_with("corrupt.json.corrupt-"):
			quarantined = true
	_check(quarantined, "corrupt primary preserved instead of deleted")
	var envelope = JSON.parse_string(FileAccess.get_file_as_string(recovered.path))
	var damaged = JSON.parse_string(envelope.payload)
	damaged.stamps = -100
	envelope.payload = JSON.stringify(damaged)
	envelope.sha256 = envelope.payload.sha256_text()
	_write_text(recovered.path, JSON.stringify(envelope))
	var validated = Profile.new(p.path)
	_check(validated.load_profile().ok and validated.state.stamps >= 0, "checksum-valid invalid economy still rejected")
	var empty = _new("no-backup")
	_write_text(empty.path, "truncated")
	var restarted = Profile.new(empty.path)
	_check(restarted.load_profile().ok and restarted.state.stamps == 0 and not restarted.recovery_note.is_empty(), "first-save corruption preserved and recovery disclosed")

func _test_failed_promotion() -> void:
	var p = _new("promotion")
	_check(p.claim_gift("2026-11-25").ok, "promotion fixture stable save")
	var before: Dictionary = p.state.duplicate(true)
	for stage in ["open", "write", "promote"]:
		p.test_fail_stage = stage
		_check(not p.claim_gift("2026-11-26").ok, "injected " + stage + " failure surfaced")
		_check(p.state == before, "injected " + stage + " leaves economy unchanged")
		var reloaded = Profile.new(p.path)
		_check(reloaded.load_profile().ok and reloaded.state.stamps == before.stamps and not reloaded.state.claimed_gifts.has("2026-11-26"), "injected " + stage + " retains prior durable save")
	p.test_fail_stage = ""
	_check(p.claim_gift("2026-11-26").ok and p.state.stamps == 27, "retry after storage recovery applies exactly once")
	# Simulate process interruption after old primary moved to backup but before
	# temporary promotion. This writes only this test's unique user directory.
	var absolute := ProjectSettings.globalize_path(p.path)
	_check(DirAccess.remove_absolute(absolute) == OK, "simulate missing primary at rotation boundary")
	var interrupted = Profile.new(p.path)
	var result: Dictionary = interrupted.load_profile()
	_check(result.ok and result.recovered and interrupted.state.stamps == 12, "rotation interruption recovers verified backup")

func _test_catalog_progress() -> void:
	var p = _new("catalog")
	var progress: Array = p.achievement_progress()
	_check(progress.size() == 20, "twenty actual catalogue achievements")
	for achievement in progress:
		_check(p.state.metrics.has(achievement.metric), "achievement uses implemented metric " + str(achievement.get("id", achievement.name)))
		_check(not achievement.unlocked, "new profile has no unearned achievement " + str(achievement.get("id", achievement.name)))

func _test_stale_writer() -> void:
	var p = _new("stale-writer")
	var stale = Profile.new(p.path)
	_check(stale.load_profile().ok, "load independent stale-view fixture")
	_check(p.claim_gift("2026-11-25").ok, "first writer commits gift")
	_check(not stale.claim_gift("2026-11-25").ok and stale.state.stamps == 0, "stale view cannot overwrite newer once-only ledger")
	_check(stale.load_profile().ok and stale.state.stamps == 12 and not stale.claim_gift("2026-11-25").ok, "stale view reload observes already-claimed gift")

func _test_real_run_momentum_restore() -> void:
	var p = _new("real-run")
	var route: Dictionary = Routes.get_route(0)
	var begun: Dictionary = p.begin_run(route)
	_check(begun.ok, "real authored route begins durably")
	var run = Run.new(route, p.state.gears)
	run.run_id = begun.get("run_id", "")
	for frame in 30:
		run.tick(1.0 / 60.0, true)
	_check(run.status == "playing" and not run.grounded and run.velocity.length() > 0.1, "ordinary hold produces real airborne movement before save")
	_check(p.save_active(run).ok, "real complete physics snapshot saves")
	var cold = Profile.new(p.path)
	_check(cold.load_profile().ok, "real physics profile cold reload")
	var snapshot: Dictionary = cold.restore_active()
	var restored = Run.new()
	_check(snapshot.resume_required and restored.restore(snapshot), "real physics restore validates and requires explicit Resume")
	_check(restored.position.distance_to(run.position) < 0.00001 and restored.velocity.distance_to(run.velocity) < 0.00001, "real cold restore preserves position and momentum")
	for frame in 30:
		var held: bool = frame < 10
		run.tick(1.0 / 60.0, held)
		restored.tick(1.0 / 60.0, held)
	_check(restored.position.distance_to(run.position) < 0.00001 and restored.velocity.distance_to(run.velocity) < 0.00001 and restored.status == run.status, "restored actual Run follows identical subsequent ordinary input")

func _test_variable_frame_autosave() -> void:
	var p = _new("variable-frame-autosave")
	var route: Dictionary = Routes.get_route(0)
	var begun: Dictionary = p.begin_run(route)
	_check(begun.ok, "variable-frame dispatch begins durably")
	var run = Run.new(route, p.state.gears)
	run.run_id = begun.get("run_id", "")
	_check(p.save_active(run).ok, "initial full checkpoint saved before variable frames")
	# Reproduce the actual autosave boundary without importing device progress:
	# 50 exact frames then a slightly shorter frame must still save at 0.85s.
	for frame in 50:
		run.tick(1.0 / 60.0, false)
	run.tick(1.0 / 60.0 - 0.00000005, false)
	_check(is_equal_approx(run.time, 0.85) and run.grounded, "near-step fixture reaches idle autosave boundary")
	_check(p.save_active(run).ok, "near-step autosave succeeds rather than leaving delivery paused")
	var cold = Profile.new(p.path)
	_check(cold.load_profile().ok, "near-step checkpoint reloads through real envelope/checksum path")
	var restored = Run.new()
	var active: Dictionary = cold.restore_active()
	_check(active.resume_required and restored.restore(active), "near-step cold restore is valid and explicitly paused")
	_check(is_equal_approx(restored.time, 0.85) and restored.position == run.position, "near-step cold restore preserves elapsed time and position")
	var jitter := [0.0166666, Run.STEP - 0.00000005, 1.0 / 144.0, 0.0217]
	for frame in 30:
		restored.tick(float(jitter[frame % jitter.size()]), true)
	_check(not restored.grounded and restored.velocity.length() > 0.1, "variable-frame continuation creates ordinary airborne movement")
	_check(cold.save_active(restored).ok, "variable-frame airborne checkpoint saves")
	var restarted = Profile.new(p.path)
	_check(restarted.load_profile().ok, "variable-frame airborne checkpoint cold loads")
	var resumed = Run.new()
	_check(resumed.restore(restarted.restore_active()), "variable-frame airborne Run restores")
	for frame in 24:
		var delta: float = jitter[frame % jitter.size()]
		var held: bool = frame < 8
		restored.tick(delta, held)
		resumed.tick(delta, held)
	_check(resumed.position.distance_to(restored.position) < 0.00001 and resumed.velocity.distance_to(restored.velocity) < 0.00001 and is_equal_approx(resumed.time, restored.time), "cold continuation preserves trajectory under subsequent variable input")
	_check(restarted.save_active(resumed).ok, "post-reload variable-frame progress saves again")
	_check(restarted.state.stamps == 0 and restarted.state.xp == 0 and restarted.state.rounds_settled == 0, "checkpoint saves never create settlement rewards")
	var prior_bytes := FileAccess.get_file_as_bytes(p.path)
	var prior_state: Dictionary = restarted.state.duplicate(true)
	for invalid in [-0.00000005, -1.0, NAN, INF, -INF, false, "0"]:
		var malformed: Dictionary = resumed.snapshot()
		malformed.accumulator = invalid
		_check(not restarted.save_active(malformed).ok, "malformed persisted remainder refused: %s" % str(invalid))
		_check(FileAccess.get_file_as_bytes(p.path) == prior_bytes and restarted.state == prior_state, "malformed remainder preserves durable bytes and in-memory progress: %s" % str(invalid))
	var intact = Profile.new(p.path)
	_check(intact.load_profile().ok and is_equal_approx(float(intact.state.active.time), resumed.time), "rejected malformed writes retain last valid checkpoint after cold reload")
