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
	await _test_daily_claim_state()
	await _test_touch_scrolling()
	await _test_responsive_layout()
	print("UI PROVENANCE: isolated entry-point/model/layout fixtures; not native SDK or browser gameplay evidence.")
	if failures.is_empty(): print("UI PASS checks=", checks)
	else: print("UI FAIL checks=", checks, " failures=", failures.size())
	for failure in failures: push_error(failure)
	watchdog.stop()
	watchdog.queue_free()
	app.queue_free()
	await process_frame
	# Headless frames can outrun the audio mixer; let its deferred playback
	# release finish after the nodes are freed before strict shutdown checks.
	await create_timer(0.15).timeout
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

func _test_daily_claim_state() -> void:
	app.show_daily()
	var balance_before = int(app.profile.state.stamps)
	var gift = _button("Open daily gift")
	_check(gift != null and not gift.disabled, "Unclaimed daily gift has an available action")
	if gift: gift.pressed.emit()
	var balance_after = int(app.profile.state.stamps)
	_check(balance_after > balance_before, "Daily gift entry point saves the earned payout")
	var claimed = _button("Gift opened today")
	_check(claimed != null and claimed.disabled, "Claimed daily gift is visibly complete and disabled")
	_check(_button("Open daily gift") == null, "Claimed screen no longer offers an available daily gift")
	app.home()
	app.show_daily()
	claimed = _button("Gift opened today")
	_check(claimed != null and claimed.disabled, "Reopening Daily preserves its claimed button state")
	app.queue_free()
	await process_frame
	app = Main.new()
	app.qa_profile_path = test_path
	app.qa_disable_services = true
	root.add_child(app)
	app.set_process(false)
	await process_frame
	app.show_daily()
	claimed = _button("Gift opened today")
	_check(claimed != null and claimed.disabled, "Cold reload derives gift availability from the durable claim")
	_check(int(app.profile.state.stamps) == balance_after, "Cold reload does not duplicate the daily gift payout")

func _test_touch_scrolling() -> void:
	# Viewport-delivered touchscreen-emulated pointer events exercise real hit
	# testing and ScrollContainer drag handling. No gui_input signal,
	# scroll offset, or purchase callback is manually changed to make a pass.
	# This fixture is separate from ordinary Android touch acceptance.
	var saved_mouse_emulation = Input.emulate_mouse_from_touch
	var saved_touch_emulation = Input.emulate_touch_from_mouse
	var saved_accumulation = Input.use_accumulated_input
	Input.emulate_mouse_from_touch = true
	Input.emulate_touch_from_mouse = true # Headless DisplayServer touch capability.
	Input.use_accumulated_input = false
	_check(DisplayServer.is_touchscreen_available(), "Touch-scroll fixture enables the engine touchscreen path")
	var saved_profile = app.profile.state.duplicate(true)
	app.profile.state.stamps = 0
	app.show_workshop()
	await _settle_layout()
	var description = _label_prefix("+1.5 m/s")
	_check(description != null and _visible_rect(description).has_area(), "Workshop body drag begins on visible card text")
	if description:
		await _touch_swipe(_visible_rect(description).get_center(), Vector2(0, -180))
	_check(app.page_scroll.scroll_vertical >= 100, "Touch drag over card text moves the actual workshop scroll offset")
	_check(app.screen == "workshop" and int(app.profile.state.stamps) == 0, "Card-body drag does not activate another area or change currency")
	print("UI_TOUCH card_body_offset=", app.page_scroll.scroll_vertical)
	app.show_workshop()
	await _settle_layout()
	var upgrade = _first_upgrade_button()
	_check(upgrade != null and upgrade.disabled, "Zero-Stamps fixture exposes a real disabled upgrade button")
	if upgrade: await _touch_swipe(_visible_rect(upgrade).get_center(), Vector2(0, -140))
	_check(app.page_scroll.scroll_vertical >= 80, "Touch drag starting on a disabled button still scrolls")
	_check(int(app.profile.state.stamps) == 0 and int(app.profile.state.gears.reach) == 0, "Disabled-button drag cannot purchase equipment")
	print("UI_TOUCH disabled_button_offset=", app.page_scroll.scroll_vertical)
	app.profile.state.stamps = 1000
	app.show_workshop()
	await _settle_layout()
	upgrade = _first_upgrade_button()
	_check(upgrade != null and not upgrade.disabled, "Funded fixture exposes an enabled upgrade button")
	if upgrade: await _touch_swipe(_visible_rect(upgrade).get_center(), Vector2(0, -140))
	_check(app.page_scroll.scroll_vertical >= 80, "Touch drag starting on an enabled button still scrolls")
	_check(app.screen == "workshop" and int(app.profile.state.stamps) == 1000 and int(app.profile.state.gears.reach) == 0, "Enabled-button drag cancels purchase")
	print("UI_TOUCH enabled_button_offset=", app.page_scroll.scroll_vertical)
	# Return by dragging the same scroll body, then tap the original button.
	await _touch_swipe(app.page_scroll.get_global_rect().get_center(), Vector2(0, 250))
	_check(app.page_scroll.scroll_vertical == 0, "Reverse touch drag can return to the top of the workshop")
	if upgrade: await _touch_tap(_visible_rect(upgrade).get_center())
	_check(int(app.profile.state.stamps) == 955 and int(app.profile.state.gears.reach) == 1, "A fresh ordinary tap after dragging buys exactly one displayed upgrade")
	await _settle_layout()
	var last_upgrade = _label_prefix("Parcel Watch")
	for attempt in range(8):
		if last_upgrade and _visible_rect(last_upgrade).size.y >= last_upgrade.size.y: break
		var area = app.page_scroll.get_global_rect()
		await _touch_swipe(area.position + area.size * Vector2(0.72, 0.72), Vector2(0, -240))
	_check(last_upgrade != null and _visible_rect(last_upgrade).size.y >= last_upgrade.size.y, "Repeated touch drags reveal the final Workshop upgrade")
	app.show_map()
	await _settle_layout()
	var first_route: Button
	for node in _all(app.ui):
		if node is Button and node.text.begins_with("01  ") and node.is_visible_in_tree(): first_route = node; break
	_check(first_route != null, "Route-map touch fixture starts on a real route button")
	if first_route: await _touch_swipe(_visible_rect(first_route).get_center(), Vector2(0, -100))
	_check(app.page_scroll.scroll_vertical >= 60 and app.screen == "map", "Route button touch drag scrolls without opening its brief")
	app.show_journal()
	await _settle_layout()
	var journal_icon: TextureRect
	for node in _all(app.ui):
		if node is TextureRect and _visible_rect(node).has_area(): journal_icon = node; break
	_check(journal_icon != null, "Journal touch fixture starts on a visible achievement icon")
	if journal_icon: await _touch_swipe(_visible_rect(journal_icon).get_center(), Vector2(0, -180))
	_check(app.page_scroll.scroll_vertical >= 100, "Touch drag over a nested achievement icon reaches the journal scroll container")
	# A scrolling fix must not make live HUD touches latch the courier below it.
	app._begin_route(Routes.get_route(0))
	await _settle_layout()
	var pause_button = _button("Pause")
	for position in [app.hud_delivery.get_global_rect().get_center(), pause_button.get_global_rect().get_center()]:
		var down = InputEventScreenTouch.new()
		down.index = 0
		down.position = position
		down.pressed = true
		root.push_input(down, true)
		_check(not app.held and app.pointer_id == -1, "Raw touchscreen contact on the HUD does not leak into flight controls")
		var up = InputEventScreenTouch.new()
		up.index = 0
		up.position = position
		up.pressed = false
		root.push_input(up, true)
	await _touch_tap(pause_button.get_global_rect().get_center())
	_check(app.screen == "pause" and not app.held, "Pause remains usable after protecting the HUD from touch passthrough")
	app.profile.abandon_active()
	Input.emulate_mouse_from_touch = saved_mouse_emulation
	Input.emulate_touch_from_mouse = saved_touch_emulation
	Input.use_accumulated_input = saved_accumulation
	app.profile.state = saved_profile
	app.home()
	await _settle_layout()

func _touch_swipe(start: Vector2, displacement: Vector2) -> void:
	# ScrollContainer consumes the emulated mouse stream produced by Android
	# touches. Headless has no OS event dispatcher, so deliver that stream via
	# Viewport's supported input API, never straight to a child Control.
	_touch_mouse_motion(start, Vector2.ZERO, false)
	_touch_mouse_button(start, true)
	await process_frame
	for step in range(1, 13):
		_touch_mouse_motion(start + displacement * float(step) / 12.0, displacement / 12.0, true)
		await process_frame
	_touch_mouse_button(start + displacement, false)
	await _settle_layout()

func _touch_tap(position: Vector2) -> void:
	_touch_mouse_motion(position, Vector2.ZERO, false)
	_touch_mouse_button(position, true)
	await process_frame
	_touch_mouse_button(position, false)
	await process_frame

func _touch_mouse_button(position: Vector2, pressed: bool) -> void:
	var event = InputEventMouseButton.new()
	event.device = -1 # Godot's touchscreen-mouse emulation device.
	event.position = position
	event.global_position = position
	event.button_index = MOUSE_BUTTON_LEFT
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	event.pressed = pressed
	root.push_input(event, true)

func _touch_mouse_motion(position: Vector2, relative: Vector2, pressed: bool) -> void:
	var event = InputEventMouseMotion.new()
	event.device = -1
	event.position = position
	event.global_position = position
	event.relative = relative
	event.screen_relative = relative
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	root.push_input(event, true)

func _visible_rect(control: Control) -> Rect2:
	if not is_instance_valid(control): return Rect2()
	var rect = control.get_global_rect().intersection(root.get_visible_rect())
	var ancestor = control.get_parent()
	while ancestor is Control:
		if ancestor.clip_contents: rect = rect.intersection(ancestor.get_global_rect())
		ancestor = ancestor.get_parent()
	return rect

func _label_prefix(prefix: String) -> Label:
	for node in _all(app.ui):
		if node is Label and node.text.begins_with(prefix) and node.is_visible_in_tree(): return node
	return null

func _first_upgrade_button() -> Button:
	for node in _all(app.ui):
		if node is Button and node.text.begins_with("Upgrade") and node.is_visible_in_tree(): return node
	return null

func _test_responsive_layout() -> void:
	# These are real Container allocations in isolated viewports, not guessed
	# rectangles or assertions of implementation flags. Native/browser visuals
	# still require separate inspection of the exported game.
	for dimensions: Vector2i in [Vector2i(432, 900), Vector2i(540, 1125), Vector2i(600, 960), Vector2i(800, 1280), Vector2i(1707, 960)]:
		var viewport = SubViewport.new()
		viewport.name = "IsolatedLayoutFixture"
		viewport.own_world_3d = true
		viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		viewport.size = dimensions
		root.add_child(viewport)
		var layout_app = Main.new()
		layout_app.qa_profile_path = test_path.get_base_dir().path_join("layout-%dx%d.json" % [dimensions.x, dimensions.y])
		layout_app.qa_disable_services = true
		viewport.add_child(layout_app)
		layout_app.set_process(false)
		await _settle_layout()
		var prefix = "%dx%d " % [dimensions.x, dimensions.y]
		_check_home_layout(layout_app, dimensions, "0 Stamps", prefix + "fresh ", 48)
		# Largest valid persisted balance/XP, retaining their exact numeric text.
		layout_app.profile.state.stamps = 2000000000
		layout_app.profile.state.xp = 2000000000
		layout_app.profile.state.rank = 50
		layout_app.home()
		await _settle_layout()
		_check_home_layout(layout_app, dimensions, "2000000000 Stamps", prefix + "high balance ", 96)
		layout_app._begin_route(Routes.get_route(0))
		await _settle_layout()
		_check_hud_layout(layout_app, dimensions, prefix + "fresh ")
		# A long-shift display stress fixture; no gameplay/progression is claimed.
		layout_app.run.stamps = 9999999
		layout_app.run.clean = 99999
		layout_app._update_hud()
		await _settle_layout()
		_check_hud_layout(layout_app, dimensions, prefix + "high counters ")
		print("UI_LAYOUT viewport=", dimensions, " hud=", layout_app.ui.get_node("HudSafeMargin").get_global_rect(), " stamps=", layout_app.hud_stamps.get_global_rect(), " provenance=container-layout-fixture")
		viewport.queue_free()
		await process_frame

func _settle_layout() -> void:
	for frame in range(8): await process_frame

func _check_home_layout(layout_app: Node3D, dimensions: Vector2i, balance_text: String, prefix: String, max_height: float) -> void:
	var balance: Label
	var map_button: Button
	for node in _all(layout_app.ui):
		if node is Label and node.text == balance_text and node.is_visible_in_tree(): balance = node
		if node is Button and node.text == "Route map" and node.is_visible_in_tree(): map_button = node
	_check(balance != null, prefix + "Home shows the exact Stamp balance")
	_check(map_button != null, prefix + "Home retains direct route-map navigation")
	if not balance or not map_button: return
	_check_label_fits(balance, dimensions, prefix + "Home balance", 1)
	var stats: Rect2 = balance.get_parent().get_global_rect()
	_check(stats.size.y <= max_height, prefix + "Home stats do not create a tall empty menu gap")
	var gap = map_button.get_global_rect().position.y - stats.end.y
	_check(gap >= 8 and gap <= 24, prefix + "Navigation follows the balance row with normal spacing")
	print("UI_LAYOUT_HOME viewport=", dimensions, " balance=", balance.get_global_rect(), " stats=", stats, " navigation_gap=", gap, " provenance=container-layout-fixture")
	for sibling in balance.get_parent().get_children():
		if sibling is Label: _check_label_fits(sibling, dimensions, prefix + "Home stat " + sibling.text, 3)

func _check_hud_layout(layout_app: Node3D, dimensions: Vector2i, prefix: String) -> void:
	for metric in [layout_app.hud_delivery, layout_app.hud_time, layout_app.hud_stamps]:
		_check_label_fits(metric, dimensions, prefix + "HUD " + metric.text, 1)
	var panel: Rect2 = layout_app.ui.get_node("HudSafeMargin").get_global_rect()
	var field: Rect2 = layout_app.world.debug_metrics().playfield
	_check(panel.size.y <= 145, prefix + "HUD stays compact enough for the promised playfield")
	_check(panel.end.y <= field.position.y, prefix + "HUD does not cover the camera's playable field")
	_check(panel.position.x >= 0 and panel.end.x <= dimensions.x, prefix + "HUD remains inside the visible viewport")
	_check(field.size.y >= dimensions.y * 0.60, prefix + "Most portrait height remains available for gameplay")

func _check_label_fits(label: Label, dimensions: Vector2i, description: String, max_lines: int) -> void:
	var rect = label.get_global_rect()
	_check(label.get_line_count() <= max_lines, description + " keeps readable text lines")
	_check(rect.size.x > 0 and rect.position.x >= 0 and rect.end.x <= dimensions.x, description + " allocation stays inside the viewport")
	var glyphs_fit = true
	for index in range(label.text.length()):
		var bounds = label.get_character_bounds(index)
		if bounds.has_area() and (bounds.position.x < -1 or bounds.end.x > rect.size.x + 1 or bounds.position.y < -1 or bounds.end.y > rect.size.y + 1):
			glyphs_fit = false
	_check(glyphs_fit, description + " visible glyphs fit their actual allocation")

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
