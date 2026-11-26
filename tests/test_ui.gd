extends SceneTree
## Isolated entry-point/UI regression tests. Synthetic state and callbacks below
## are explicit test fixtures, not native gameplay or real advertisement evidence.
const Main = preload("res://game/main.gd")
const Routes = preload("res://game/routes.gd")
const Profile = preload("res://game/profile.gd")
var app: Node3D
var checks = 0
var failures: Array[String] = []
var test_path = ""
var watchdog: Timer

class FakeServices:
	extends Node
	var allowed = true
	var show_result = true
	var interstitial = false
	var seen: Array = []
	func set_menu_visible(_visible): pass
	func menu_bottom_reserve(_item = null): return 0.0
	func can_reward(): return allowed
	func request_rewarded_continue(): return allowed and show_result
	func request_interstitial_at_transition(): return interstitial
	func record_round_completed(id):
		if not seen.has(id): seen.append(id)
	func submit_metrics(_metrics): pass

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	watchdog = Timer.new()
	watchdog.wait_time = 180.0
	watchdog.one_shot = true
	watchdog.timeout.connect(_timeout)
	root.add_child(watchdog)
	watchdog.start()
	test_path = "res://build/qa-ui-%d-%d/profile.json" % [int(Time.get_unix_time_from_system()), Time.get_ticks_usec()]
	app = Main.new()
	app.qa_profile_path = test_path
	app.qa_disable_services = true
	root.add_child(app)
	app.set_process(false)
	await process_frame
	await process_frame
	_check(app.profile.path == test_path, "UI uses an isolated QA profile")
	_check(app.screen == "home", "Fresh entry opens home")
	_check(_button("Deliver route 01") != null, "Home starts next route directly")
	_check(app.profile.restore_active().is_empty(), "Home preview does not create a run")
	_check(app.page_scroll != null, "Home has a real scrolling body")
	_check(app.page_scroll.horizontal_scroll_mode == ScrollContainer.SCROLL_MODE_DISABLED, "Body never requires horizontal scrolling")
	for node in _all(app.ui):
		if node is TextureRect and node.name == "HomeArtwork":
			_check(node.stretch_mode == TextureRect.STRETCH_KEEP_ASPECT_CENTERED, "Home artwork contains its entire title without cropping")
	var visits = [["map", "show_map"], ["workshop", "show_workshop"], ["daily", "show_daily"], ["endless", "show_endless"], ["journal", "show_journal"], ["settings", "show_settings"], ["about", "show_about"]]
	for visit in visits:
		app.call(visit[1])
		await process_frame
		await process_frame
		_check(app.screen == visit[0], "App area opens: " + visit[0])
		_check(app.page_scroll != null, "App area has scroll body: " + visit[0])
		_check(_button("Back") != null, "App area offers Back: " + visit[0])
		for node in _all(app.ui):
			if node is Button and node.is_visible_in_tree():
				_check(node.custom_minimum_size.y >= 48, "Touch target is at least 48 logical pixels: " + node.text)
				_check(node.clip_text, "Long button titles cannot widen the page: " + node.text)
	app.show_settings()
	var before = bool(app.profile.state.settings.music)
	var music_button = _button("On")
	_check(music_button != null, "Settings offers an actual toggle")
	music_button.pressed.emit()
	_check(bool(app.profile.state.settings.music) != before, "Music toggles through normal UI callback")
	var reload = Profile.new(test_path)
	_check(reload.load_profile().ok and reload.state.settings.music == (not before), "Settings persist across independent reload")
	app.home()
	_button("Deliver route 01").pressed.emit()
	_check(app.screen == "play", "Primary home button launches actual Run")
	_check(not app.profile.restore_active().is_empty(), "Run is durably saved before gameplay")
	_check(not app.run.run_id.is_empty(), "Runtime has durable settlement identity")
	_check(app.hud_time.text.ends_with("s left"), "HUD shows real deadline")
	_check(app.hud_delivery.text == "0 / 2 delivered", "Onboarding shows two actual deliveries")
	var press = InputEventScreenTouch.new()
	press.index = 2
	press.position = Vector2(270, 480)
	press.pressed = true
	app._unhandled_input(press)
	_check(app.held and app.pointer_id == 2, "Ordinary touch captures one finger")
	var other = InputEventScreenTouch.new()
	other.index = 3
	other.pressed = true
	app._unhandled_input(other)
	_check(app.pointer_id == 2, "Second finger cannot steal capture")
	app._process(0.025)
	_check(app.run.time > 0 and app.run.current_anchor >= 0, "Captured touch advances and latches real core model")
	var release = InputEventScreenTouch.new()
	release.index = 2
	release.pressed = false
	app._input(release)
	_check(not app.held and app.pointer_id == -1, "Release clears capture even outside playfield")
	app._pause("Fixture pause")
	var frozen = app.run.time
	app._process(1.0)
	_check(app.run.time == frozen, "Pause freezes core time")
	_check(_button("Resume delivery") != null, "Pause requires explicit resume")
	app.home()
	_check(_button("Resume your delivery") != null, "Home preserves unfinished delivery")
	app._process(1.0)
	_check(app.run.time == frozen, "Home preview cannot advance active delivery")
	app._pause()
	_button("Resume delivery").pressed.emit()
	_check(app.screen == "play", "Explicit Resume restores play")
	app._fullscreen_pending("fixture")
	app._unhandled_input(press)
	for index in range(30): app._process(0.05)
	_check(app.fullscreen and not app.held and app.run.time == frozen, "Fullscreen presentation blocks gameplay and new input")
	app._fullscreen_changed(false)
	_check(app.screen == "pause", "Dismissal never auto-resumes existing gameplay")
	app._play()
	app._notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	for index in range(30): app._process(0.05)
	_check(not app.focused and app.screen == "pause" and app.run.time == frozen, "Background pauses without hidden gameplay")
	app._notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	_check(app.focused and app.screen == "pause", "Foreground waits for Resume")
	app._play()
	app._back()
	_check(app.screen == "pause", "Android Back equivalent pauses")
	app._confirm_abandon(app.home)
	_check(app.screen == "abandon", "Abandon asks clear confirmation")
	_button("Abandon and continue").pressed.emit()
	_check(app.screen == "home" and app.profile.restore_active().is_empty(), "Confirmed abandon saves once and returns home")
	_check(int(app.profile.state.stamps) == 0, "Abandon pays no currency")
	await _test_rewards()
	await _test_settlement_and_transitions()
	await _test_button_drag()
	await _test_cold_restore()
	print("UI ACCEPTANCE: %d checks, %d failures (isolated entry-point/model fixtures; not native SDK evidence)." % [checks, failures.size()])
	for failure in failures: push_error(failure)
	watchdog.stop()
	watchdog.queue_free()
	app.queue_free()
	await process_frame
	quit(0 if failures.is_empty() else 1)

func _timeout() -> void:
	push_error("UI fixture timed out before its completion receipt; this is a failed test run.")
	quit(1)

func _test_rewards() -> void:
	var fake = FakeServices.new()
	root.add_child(fake)
	app.service = fake
	app._begin_route(Routes.get_route(0))
	var failed_run_id = app.run.run_id
	var rounds_before_failure = int(app.profile.state.rounds_settled)
	app.run.status = "failed"
	app.run.failure_reason = "Isolated UI fixture"
	app.profile.test_fail_stage = "open"
	app._persist_failure()
	_check(app.screen == "failure_save_retry" and app.run.status == "failed", "Failed storage holds failure without enabling reward or another round")
	app.profile.test_fail_stage = ""
	app._persist_failure()
	_check(app.screen == "failed", "Failure storage retry reaches recovery choices only after save")
	_check(app.profile.state.active.run_id == failed_run_id and not app.profile.state.settled.has(failed_run_id), "Death retains the active run and does not settle before recovery choice")
	_check(int(app.profile.state.rounds_settled) == rounds_before_failure and fake.seen.is_empty(), "Death alone does not count an interstitial round")
	_check(app.profile.save_active(app.run).ok, "Failed UI fixture persisted")
	app._failure()
	fake.allowed = false
	app._request_recovery()
	_check(app.reward_token.is_empty() and app.run.status == "failed", "Unavailable ad gives no reward or pending request")
	fake.allowed = true
	app._request_recovery()
	_check(not app.reward_token.is_empty(), "Reward request creates durable token")
	app._fullscreen_pending("reward fixture")
	var original = app.run.snapshot()
	app._reward_earned()
	_check(app.run.status == "failed" and app.run.snapshot() == original, "Earned callback only saves entitlement; does not restore or move run")
	_check(bool(app.profile.state.reward.earned), "Earned receipt is durable before dismissal")
	app._process(1.0)
	_check(app.run.snapshot() == original, "Earned fullscreen endcard still freezes game")
	app._fullscreen_changed(false)
	app._reward_finished(true)
	_check(app.screen == "pause" and app.run.status == "playing", "Earned dismissal restores checkpoint into explicit pause")
	_check(app.run.continuation_used and app.profile.state.reward.state == "consumed", "Continuation consumes once durably")
	_check(app.run.run_id == failed_run_id and app.profile.state.active.run_id == failed_run_id, "Second chance preserves the unsettled run identity")
	var after = app.run.snapshot()
	app._reward_finished(true)
	app._reward_earned()
	_check(app.run.snapshot() == after, "Duplicate stale UI callbacks cannot repeat recovery")
	app.profile.abandon_active()
	app._begin_route(Routes.get_route(0))
	app.run.status = "failed"
	app.profile.save_active(app.run)
	app._failure()
	app._request_recovery()
	var cancellation_token = app.reward_token
	app.profile.test_fail_stage = "open"
	app._reward_finished(false)
	_check(app.screen == "reward_save_retry" and app.reward_token == cancellation_token, "Reward cancellation storage failure retains token and explicit retry")
	app.profile.test_fail_stage = ""
	_button("Retry saving ad outcome").pressed.emit()
	_check(app.screen == "failed" and app.reward_token.is_empty() and app.profile.state.reward.state == "cancelled", "Cancellation retry durably clears the pending presentation")
	fake.show_result = false
	app._request_recovery()
	_check(app.reward_token.is_empty() and app.profile.state.reward.state == "cancelled", "Unavailable show cancels its durable request without granting recovery")
	fake.show_result = true
	app._request_recovery()
	app._reward_earned()
	app._reward_finished(false)
	_check(app.run.status == "failed" and not app.run.continuation_used, "Failed/early-close SDK outcome revokes contradictory earned fixture")
	_check(not app.profile.state.reward.earned, "Failed reward outcome persists cancellation")
	app._request_recovery()
	app.profile.test_fail_stage = "open"
	app._reward_earned()
	_check(app.reward_callback_seen and not app.profile.state.reward.earned, "Failed earned save retains only the real callback's in-memory receipt")
	app._reward_finished(true)
	_check(app.screen == "reward_save_retry" and app.run.status == "failed", "Earned storage failure does not falsely cancel or prematurely restore")
	app.profile.test_fail_stage = ""
	_button("Retry saving ad outcome").pressed.emit()
	_check(app.screen == "pause" and app.run.continuation_used, "Earned persistence retry applies once and requires Resume")
	app.profile.abandon_active()
	app.service = null
	fake.queue_free()
	await process_frame
	app._begin_route(Routes.endless(27))
	var original_roofs = int(app.world.debug_metrics().source_roofs)
	Routes.extend_endless(app.run.route)
	app.world.sync(app.run.view(), 0.0)
	_check(int(app.world.debug_metrics().source_roofs) > original_roofs, "Endless renderer receives appended model geometry")
	_check(int(app.world.debug_metrics().source_roofs) == app.run.route.roofs.size(), "Renderer shares authoritative run course instead of an unextended original copy")
	_check(int(app.world.debug_metrics().roofs) <= 16, "Endless view keeps a bounded scenery window without shortening the route")
	_check(app.world.debug_metrics().visible_anchor_ids.has(int(app.run.next_anchor)), "Current eligible anchor remains visible inside the Endless scenery window")
	app.profile.abandon_active()

func _test_settlement_and_transitions() -> void:
	app._begin_route(Routes.get_route(0))
	# Clearly synthetic completed route for settlement UI coverage, never a capture.
	app.run.delivered = [1, 2]
	app.run.clean = 2
	app.run.status = "won"
	app.run.time = 12.0
	app._settle_success()
	_check(app.screen == "results", "Won fixture opens results after durable settlement")
	_check(int(app.receipt.stars) == 2, "Results use actual grade, not a hard-coded three stars")
	_check(int(app.receipt.payout) > 0 and int(app.receipt.xp) > 0, "Results show earned payout and XP")
	_check(app.profile.restore_active().is_empty(), "Settled result clears active save")
	var stamps = int(app.profile.state.stamps)
	app._settle_success()
	_check(int(app.profile.state.stamps) == stamps, "Repeated results settle cannot pay twice")
	_check(_button("Deliver route 02") != null, "Win offers next unlocked route")
	var star_icons = 0
	for node in _all(app.ui):
		if node is TextureRect and node.is_visible_in_tree() and node.texture and "star_" in node.texture.resource_path: star_icons += 1
	_check(star_icons == 3, "Results use three real filled/empty star images")
	_button("Deliver route 02").pressed.emit()
	_check(app.screen == "play" and app.run.route.index == 1, "Next proceeds through delivered entry point")
	app._interstitial_finished(false)
	_check(app.screen == "play", "Late false interstitial completion cannot pause a new route")
	app.profile.abandon_active()
	var fake = FakeServices.new()
	fake.interstitial = true
	root.add_child(fake)
	app.service = fake
	app.home()
	app._transition(func(): app._begin_route(Routes.get_route(0)))
	_check(app.pending_transition.is_valid() and app.screen == "home", "Actual interstitial keeps transition pending")
	app._interstitial_finished(true)
	_check(app.screen == "pause" and not app.pending_transition.is_valid(), "Shown interstitial starts next route paused until explicit Resume")
	app.profile.abandon_active()
	app.service = null
	fake.queue_free()
	await process_frame

func _test_button_drag() -> void:
	app.home()
	var button = _button("Route map")
	var down = InputEventMouseButton.new()
	down.pressed = true
	down.button_index = MOUSE_BUTTON_LEFT
	down.global_position = Vector2(20, 20)
	button.gui_input.emit(down)
	var move = InputEventMouseMotion.new()
	move.button_mask = MOUSE_BUTTON_MASK_LEFT
	move.global_position = Vector2(20, 80)
	button.gui_input.emit(move)
	button.pressed.emit()
	_check(app.screen == "home", "Dragging a scrolling button cancels its action")
	button.gui_input.emit(down)
	button.pressed.emit()
	_check(app.screen == "map", "A fresh tap after drag works normally")
	await process_frame

func _test_cold_restore() -> void:
	app._begin_route(Routes.get_route(0))
	app._process(0.025)
	app._pause()
	var expected = app.run.snapshot()
	app.queue_free()
	await process_frame
	app = Main.new()
	app.qa_profile_path = test_path
	app.qa_disable_services = true
	root.add_child(app)
	app.set_process(false)
	await process_frame
	_check(app.screen == "pause", "Cold entry restores active route paused")
	_check(app.run.run_id == expected.run_id and is_equal_approx(app.run.time, expected.time), "Cold entry preserves exact active identity and time")
	app._process(2.0)
	_check(is_equal_approx(app.run.time, expected.time), "Cold restore never advances without explicit Resume")
	app.profile.abandon_active()
	var begun: Dictionary = app.profile.begin_run(Routes.get_route(0), app.profile.state.gears)
	_check(begun.ok, "Minimal begin-run recovery fixture created")
	app.queue_free()
	await process_frame
	app = Main.new()
	app.qa_profile_path = test_path
	app.qa_disable_services = true
	root.add_child(app)
	app.set_process(false)
	await process_frame
	_check(app.screen == "pause" and app.run.run_id == begun.run_id, "Cold interruption between begin and first snapshot reconstructs a paused real route")
	_check(app.profile.restore_active().has("position"), "Minimal metadata is upgraded to a complete durable snapshot before Resume")
	app.profile.abandon_active()

func _all(node: Node) -> Array:
	var result: Array = []
	for child in node.get_children():
		result.append(child)
		result.append_array(_all(child))
	return result

func _button(text: String) -> Button:
	for node in _all(app.ui):
		if node is Button and node.text == text and node.is_visible_in_tree(): return node
	return null

func _check(condition: bool, description: String) -> void:
	checks += 1
	if not condition: failures.append(description)
