extends Node3D
## The real entry point. UI owns time, pointer capture and explicit resume boundaries.
const Run = preload("res://game/run.gd")
const Routes = preload("res://game/routes.gd")
const Profile = preload("res://game/profile.gd")
const Upgrades = preload("res://game/upgrades.gd")
const World = preload("res://game/world.gd")
const INK = Color("143b42")
const CREAM = Color("fff4df")
const GOLD = Color("ffd06e")
const MINT = Color("8df2cd")
const MUTED = Color("b8d5d1")
const CORAL = Color("ff9b87")
const DISTRICTS = ["Sunporch Row", "Canal Terraces", "Garden Heights", "Foundry Quarter", "Lantern Market", "Cloudpost Summit"]
var profile: RefCounted
var run: RefCounted
var world: Node3D
var service: Node
var ui: Control
var screen = "home"
var focused = true
var fullscreen = false
var fullscreen_reason = ""
var held = false
var pointer_id = -1
var receipt: Dictionary = {}
var pending_transition: Callable
var reward_token = ""
var reward_requested = false
var reward_callback_seen = false
var save_clock = 0.0
var toast_clock = 0.0
var toast_label: Label
var hud_delivery: Label
var hud_time: Label
var hud_stamps: Label
var hud_hint: Label
var hud_grip: Label
var hud_meter: ProgressBar
var banner_spacer: Control
var page_scroll: ScrollContainer
var safe_top = 16.0
var safe_bottom = 12.0
var music: AudioStreamPlayer
var effects: Array[AudioStreamPlayer] = []
var music_key = ""
var audio_manifest: Dictionary = {}
var music_suspended = false
var catalog: Dictionary = {}
var observation_clock = 0.0
# Tests may select a separate QA directory; no progression, input, or reward cheats exist.
var qa_profile_path = ""
var qa_disable_services = false

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var path = "user://skylatch-v1/profile.json"
	var fixture_profile = qa_profile_path
	var qa_arguments: Array[String] = []
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--qa-profile"): qa_arguments.append(arg)
	if not qa_arguments.is_empty():
		var pattern = RegEx.new()
		pattern.compile("^user://qa-[A-Za-z0-9][A-Za-z0-9_-]{0,95}\\.json$")
		if qa_arguments.size() != 1 or not qa_arguments[0].begins_with("--qa-profile=") or pattern.search(qa_arguments[0].trim_prefix("--qa-profile=")) == null:
			push_error("Invalid isolated QA profile argument; no player profile was opened.")
			get_tree().quit(2)
			return
		qa_profile_path = qa_arguments[0].trim_prefix("--qa-profile=")
	if OS.is_debug_build() and not OS.has_feature("android") and not OS.has_feature("web") and fixture_profile.begins_with("res://build/qa-"):
		# Programmatic test-fixture destination inside the permitted workspace.
		# This path is never accepted from command-line flags or release builds.
		path = fixture_profile
	elif qa_profile_path.begins_with("user://qa-"): path = qa_profile_path
	profile = Profile.new(path)
	var loaded: Dictionary = profile.load_profile()
	if FileAccess.file_exists("res://game/catalog.json"):
		var parsed = JSON.parse_string(FileAccess.get_file_as_string("res://game/catalog.json"))
		if parsed is Dictionary: catalog = parsed
	_setup_audio()
	world = World.new()
	add_child(world)
	var layer = CanvasLayer.new()
	layer.name = "CourierInterface"
	add_child(layer)
	ui = Control.new()
	ui.name = "Interface"
	ui.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(ui)
	_setup_theme()
	_update_safe_area()
	if not qa_disable_services: service = get_node_or_null("/root/Services")
	if service:
		if service.has_method("configure_catalog"): service.configure_catalog(catalog)
		service.fullscreen_pending.connect(_fullscreen_pending)
		service.fullscreen_visibility_changed.connect(_fullscreen_changed)
		service.reward_earned.connect(_reward_earned)
		service.reward_finished.connect(_reward_finished)
		service.interstitial_finished.connect(_interstitial_finished)
		service.menu_bottom_reserve_changed.connect(_banner_changed)
		if service.has_signal("service_notice"): service.service_notice.connect(toast)
		fullscreen = service.fullscreen_ad_active()
	_replay_settlements()
	_sync_services()
	var active: Dictionary = profile.restore_active()
	if not active.is_empty():
		var route: Dictionary = _resolve_route(active.get("route", {}))
		run = Run.new(route, profile.state.gears)
		var restored = false
		if active.has("position"):
			restored = run.restore(active)
		else:
			run.run_id = str(active.get("run_id", ""))
			restored = profile.save_active(run).get("ok", false)
		if restored:
			world.build(run.route)
			world.sync(run.view(), 0.0)
			# A persisted earned callback is consumed once, never replayed as a new ad.
			if run.status == "failed":
				var recovered: Dictionary = profile.consume_continuation(run)
				# Failed persistence can restore a fresh route Dictionary. Rebind even
				# on rollback so future Endless extensions remain visible.
				world.build(run.route)
				world.sync(run.view(), 0.0)
				if recovered.get("ok", false):
					_pause("Your second chance is ready. Resume when you are.")
				else: _failure()
			elif run.status in ["won", "banked"]: _settle_success()
			else: _pause("Delivery saved. Take a breath, then resume.")
		else:
			run = null
			_preview()
			_state("restore_error")
			var body = _page("Your delivery is safe", "The active checkpoint could not be restored.")
			body.add_child(_label("Your completed progress has been retained. You can abandon the incomplete delivery and return home.", 20, MUTED))
			body.add_child(_button("Abandon incomplete delivery", func():
				var result: Dictionary = profile.abandon_active()
				if result.get("ok", false): home()
				else: toast(_reason(result, "The save is still unavailable."))
			))
	else:
		_preview()
		home()
	if loaded.get("recovered", false): toast(str(loaded.get("reason", "A backup save was recovered.")))
	get_viewport().size_changed.connect(_resized)
	if not loaded.get("ok", false): toast(_reason(loaded, "Local storage is unavailable."))

func _resolve_route(metadata: Dictionary) -> Dictionary:
	if metadata.has("anchors") and metadata.has("roofs"): return metadata
	match str(metadata.get("mode", "campaign")):
		"daily": return Routes.daily(str(metadata.get("date_key", _today())))
		"endless": return Routes.endless(int(metadata.get("seed", 1)))
		_: return Routes.get_route(int(metadata.get("index", 0)))

func _setup_theme() -> void:
	var theme = Theme.new()
	theme.default_font_size = 20
	theme.set_color("font_color", "Label", CREAM)
	theme.set_color("font_color", "Button", INK)
	theme.set_color("font_disabled_color", "Button", Color("a0b6b3"))
	theme.set_stylebox("normal", "Button", _button_style(GOLD))
	theme.set_stylebox("hover", "Button", _button_style(Color("ffe3a0")))
	theme.set_stylebox("pressed", "Button", _button_style(Color("e6b254"), true))
	theme.set_stylebox("disabled", "Button", _button_style(Color("35585d")))
	theme.set_stylebox("focus", "Button", _box(Color(0, 0, 0, 0), 12, MINT))
	ui.theme = theme

func _box(color: Color, radius: int = 20, border: Color = Color(0, 0, 0, 0)) -> StyleBoxFlat:
	var box = StyleBoxFlat.new()
	box.bg_color = color
	box.corner_radius_top_left = radius
	box.corner_radius_top_right = radius
	box.corner_radius_bottom_left = radius
	box.corner_radius_bottom_right = radius
	box.content_margin_left = 18
	box.content_margin_right = 18
	box.content_margin_top = 14
	box.content_margin_bottom = 14
	if border.a > 0:
		box.border_color = border
		box.set_border_width_all(2)
	return box

func _button_style(color: Color, pressed: bool = false) -> StyleBoxTexture:
	var box = StyleBoxTexture.new()
	# The neutral Kenney texture preserves the requested tint; tinting a blue
	# button gold would create a muddy green surface with poor text contrast.
	box.texture = load("res://assets/ui/button_muted.png")
	box.modulate_color = color
	for side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
		box.set_texture_margin(side, 12)
		box.set_content_margin(side, 12)
	if pressed:
		box.set_content_margin(SIDE_TOP, 14)
		box.set_content_margin(SIDE_BOTTOM, 10)
	return box

func _label(text: String, size: int = 20, color: Color = CREAM) -> Label:
	var label = Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label

func _stamp_text(count: int) -> String:
	return "%d %s" % [count, "Stamp" if count == 1 else "Stamps"]

func _metric_label(text: String, size: int = 20, color: Color = CREAM) -> Label:
	var label = _label(text, size, color)
	# A short counter needs its intrinsic width beside an expanding sibling.
	# Smart-wrapped labels can otherwise receive only a single glyph of width.
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	return label

func _button(text: String, action: Callable, secondary: bool = false) -> Button:
	var button = Button.new()
	button.text = text
	button.name = text.validate_node_name()
	button.clip_text = true
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.custom_minimum_size.y = 58
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.mouse_filter = Control.MOUSE_FILTER_PASS
	button.add_theme_font_size_override("font_size", 20)
	button.set_meta("drag_cancelled", false)
	button.set_meta("press_origin", Vector2.ZERO)
	if secondary:
		button.add_theme_stylebox_override("normal", _button_style(Color("315b63")))
		button.add_theme_stylebox_override("hover", _button_style(Color("487b80")))
		button.add_theme_color_override("font_color", CREAM)
	button.gui_input.connect(func(event: InputEvent):
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			button.set_meta("drag_cancelled", false)
			button.set_meta("press_origin", event.global_position)
		if event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			if event.global_position.distance_to(button.get_meta("press_origin")) > 18:
				button.set_meta("drag_cancelled", true)
	)
	button.pressed.connect(func():
		if fullscreen or not focused or not button.is_visible_in_tree() or button.get_meta("drag_cancelled"): return
		_sound("tap")
		action.call()
	)
	return button

func _row(parent: Control) -> HBoxContainer:
	var row = HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	parent.add_child(row)
	return row

func _space(parent: Control, height: float = 10) -> void:
	var spacer = Control.new()
	spacer.custom_minimum_size.y = height
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(spacer)

func _card(parent: Control, accent: Color = Color("244d55")) -> VBoxContainer:
	var panel = PanelContainer.new()
	# Scrolling cards pass drags up; the live HUD keeps its input barrier.
	panel.mouse_filter = Control.MOUSE_FILTER_PASS if is_instance_valid(page_scroll) and page_scroll.is_ancestor_of(parent) else Control.MOUSE_FILTER_STOP
	panel.add_theme_stylebox_override("panel", _box(Color(0.035, 0.125, 0.15, 0.97), 20, accent))
	parent.add_child(panel)
	var body = VBoxContainer.new()
	body.add_theme_constant_override("separation", 10)
	panel.add_child(body)
	return body

func _state(next: String) -> void:
	_clear_pointer()
	screen = next
	for child in ui.get_children():
		if child is CanvasItem: child.hide()
		child.queue_free()
	hud_delivery = null
	hud_time = null
	hud_stamps = null
	hud_hint = null
	hud_grip = null
	hud_meter = null
	toast_label = null
	banner_spacer = null
	page_scroll = null
	if service: service.set_menu_visible(next in ["home", "results"])
	var district = int(run.route.get("district", 0)) if run else 0
	_music("district_%02d" % (district + 1) if next in ["play", "pause", "failed", "results", "bank"] else "menu")
	_update_audio_pause()
	world.set_reduced_motion(bool(profile.state.settings.get("reduced_motion", false)))
	world.set_frozen(next != "play" or fullscreen or not focused)
	_observe_runtime()

func _page(title: String, subtitle: String, back: Callable = Callable()) -> VBoxContainer:
	var shade = ColorRect.new()
	shade.color = Color(0.02, 0.08, 0.11, 0.81)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(shade)
	var margin = MarginContainer.new()
	margin.name = "PageSafeMargin"
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.offset_left = 20
	margin.offset_right = -20
	margin.offset_top = safe_top
	margin.offset_bottom = -safe_bottom
	ui.add_child(margin)
	var layout = VBoxContainer.new()
	layout.add_theme_constant_override("separation", 12)
	margin.add_child(layout)
	var header = _row(layout)
	var title_box = VBoxContainer.new()
	title_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title_box)
	title_box.add_child(_label(title, 30, GOLD))
	if not subtitle.is_empty(): title_box.add_child(_label(subtitle, 17, MUTED))
	if back.is_valid():
		var back_button = _button("Back", back, true)
		back_button.size_flags_horizontal = Control.SIZE_SHRINK_END
		back_button.custom_minimum_size.x = 84
		header.add_child(back_button)
	page_scroll = ScrollContainer.new()
	page_scroll.name = "PageScroll"
	page_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	page_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	page_scroll.follow_focus = true
	page_scroll.scroll_deadzone = 14
	layout.add_child(page_scroll)
	var content = VBoxContainer.new()
	content.name = "PageBody"
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_theme_constant_override("separation", 14)
	page_scroll.add_child(content)
	banner_spacer = Control.new()
	banner_spacer.name = "BannerReserve"
	layout.add_child(banner_spacer)
	_banner_changed()
	return content

func _stars(parent: Control, amount: int, icon_size: int = 36) -> void:
	var row = _row(parent)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	for index in range(3):
		var icon = TextureRect.new()
		icon.texture = load("res://assets/ui/star_filled.png" if index < amount else "res://assets/ui/star_empty.png")
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.custom_minimum_size = Vector2(icon_size, icon_size)
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(icon)

func _preview() -> void:
	var preview = Run.new(Routes.get_route(clampi(int(profile.state.get("unlocked_route", 0)), 0, 59)), profile.state.gears)
	world.build(preview.route)
	world.sync(preview.view(), 0.0)

func home() -> void:
	_state("home")
	var frontier = clampi(int(profile.state.get("unlocked_route", 0)), 0, 59)
	var content = _page("SKYLATCH COURIER", "A little courage. A sky full of deliveries.")
	var hero = _card(content, Color("537c78"))
	var home_art_path = "res://assets/brand/feature-landscape.png" if ResourceLoader.exists("res://assets/brand/feature-landscape.png") else "res://assets/brand/splash-portrait.png"
	if ResourceLoader.exists(home_art_path):
		var art = TextureRect.new()
		art.name = "HomeArtwork"
		art.texture = load(home_art_path)
		art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		art.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		art.custom_minimum_size.y = minf(216, get_viewport().get_visible_rect().size.y * 0.24)
		hero.add_child(art)
	hero.add_child(_label("HOLD TO SWING  ·  LIFT TO FLY", 20, MINT))
	hero.add_child(_label("Land on glowing rooftops. Deliver a little joy.", 18, MUTED))
	var resume = not profile.restore_active().is_empty() and run != null
	hero.add_child(_button("Resume your delivery" if resume else "Deliver route %02d" % (frontier + 1), func():
		if resume: _pause("Your route is waiting. Resume when you are.")
		else: start_route(Routes.get_route(frontier))
	))
	var stats = _row(content)
	stats.add_child(_metric_label(_stamp_text(int(profile.state.get("stamps", 0))), 22, GOLD))
	var rank = _label("Rank %d · %d XP" % [int(profile.state.get("rank", 1)), int(profile.state.get("xp", 0))], 18, MUTED)
	rank.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rank.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	stats.add_child(rank)
	var nav = _row(content)
	nav.add_child(_button("Route map", show_map, true))
	nav.add_child(_button("Workshop", show_workshop, true))
	var modes = _row(content)
	modes.add_child(_button("Daily dispatch", show_daily, true))
	modes.add_child(_button("Endless Post", show_endless, true))
	var lower = _row(content)
	lower.add_child(_button("Journal", show_journal, true))
	lower.add_child(_button("Settings", show_settings, true))
	content.add_child(_button("About · credits · privacy", show_about, true))
	content.add_child(_label("No sign-in needed. Your progress stays on this device.", 15, MUTED))

func show_map() -> void:
	_state("map")
	var content = _page("Your sky routes", "Every delivery unlocks the next. Perfect stars are optional.", home)
	var routes: Array = Routes.all()
	for district in range(6):
		var card = _card(content)
		card.add_child(_label("%02d  %s" % [district + 1, DISTRICTS[district]], 23, GOLD))
		for index in range(district * 10, district * 10 + 10):
			var route: Dictionary = routes[index]
			var unlocked = index <= int(profile.state.get("unlocked_route", 0))
			var row = _row(card)
			var route_button = _button("%02d  %s" % [index + 1, str(route.get("name", "Sky route"))], func(): _route_brief(route), true)
			route_button.disabled = not unlocked
			row.add_child(route_button)
			var stars = VBoxContainer.new()
			stars.custom_minimum_size.x = 94
			row.add_child(stars)
			_stars(stars, int(profile.state.get("stars", {}).get(str(route.get("id", "")), 0)), 24)
			if not unlocked: stars.add_child(_label("Locked", 13, MUTED))

func _route_brief(route: Dictionary) -> void:
	_state("brief")
	var content = _page(str(route.get("name", "Sky route")), _district_name(route), show_map)
	var card = _card(content, MINT)
	card.add_child(_label("Your next delivery", 25, GOLD))
	card.add_child(_label(str(route.get("description", "Catch each highlighted anchor, lift to fly, and land on the mint rooftop pads."))))
	card.add_child(_label(_star_rules(route), 18, MUTED))
	card.add_child(_button("Let's deliver", func(): start_route(route)))
	content.add_child(_label("All routes are built for your starting gear. Workshop upgrades add comfort, never a required key.", 18, MUTED))

func _star_rules(route: Dictionary) -> String:
	var target = route.get("star_time", route.get("par_time", 65))
	return "Delivery star: land on every parcel rooftop.\nStamp star: collect at least %d airborne Stamps.\nExpress star: finish within %s seconds with every delivery a clean landing." % [int(route.get("stamp_target", 1)), str(target)]

func _district_name(route: Dictionary) -> String:
	return DISTRICTS[clampi(int(route.get("district", 0)), 0, 5)]

func show_workshop() -> void:
	_state("workshop")
	var content = _page("The courier workshop", "%s · useful upgrades, no required grind" % _stamp_text(int(profile.state.stamps)), home)
	for upgrade in Upgrades.all(profile.state.gears):
		var card = _card(content)
		card.add_child(_label(upgrade.name, 24, GOLD))
		card.add_child(_label(upgrade.description, 18, MUTED))
		card.add_child(_label("Level %d / %d" % [int(upgrade.level), int(upgrade.max_level)], 18, MINT))
		var buy = _button("Fully equipped" if int(upgrade.cost) < 0 else "Upgrade · %d Stamps" % int(upgrade.cost), func():
			var result: Dictionary = profile.buy_upgrade(upgrade.id, int(upgrade.level))
			if result.get("ok", false):
				_sound("purchase")
				show_workshop()
				toast("Upgrade fitted. Ready for your next route.")
			else: toast(_reason(result, "Not enough Stamps yet."))
		)
		buy.disabled = int(upgrade.cost) < 0 or int(profile.state.stamps) < int(upgrade.cost)
		card.add_child(buy)

func show_daily() -> void:
	_state("daily")
	var content = _page("Today's dispatch", _today() + " · a fresh sky route every day", home)
	var daily = _card(content, MINT)
	daily.add_child(_label("Same sky. One daily challenge.", 24, GOLD))
	daily.add_child(_label("Try today's seeded route as often as you like. The daily completion bonus pays once.", 18, MUTED))
	daily.add_child(_button("Fly today's dispatch", func(): start_route(Routes.daily(_today()))))
	var gift = _card(content)
	gift.add_child(_label("Your seven-day parcel", 23, GOLD))
	gift.add_child(_label("A small welcome gift, once each day. Your streak grows with each visit.", 18, MUTED))
	var gift_claimed = profile.state.claimed_gifts.has(_today())
	var open_gift = _button("Gift opened today" if gift_claimed else "Open daily gift", func():
		var result: Dictionary = profile.claim_gift(_today())
		if result.get("ok", false):
			_sound("deliver")
			show_daily()
			toast("Day %d parcel · +%d Stamps" % [int(result.get("day", 1)), int(result.get("payout", 0))])
		else: toast(_reason(result, "Today's parcel is already open. Come back tomorrow."))
	, true)
	open_gift.disabled = gift_claimed
	gift.add_child(open_gift)
	if gift_claimed: gift.add_child(_label("Your next parcel arrives tomorrow.", 17, MUTED))
	for quest in profile.quest_list(_today()):
		var card = _card(content)
		card.add_child(_label(str(quest.get("name", quest.get("title", "Daily errand"))), 22, GOLD))
		card.add_child(_label(str(quest.get("description", "")), 18, MUTED))
		card.add_child(_label("%d / %d · %d Stamps" % [int(quest.get("progress", 0)), int(quest.get("target", 1)), int(quest.get("payout", quest.get("reward", 0)))], 18, MINT))
		var claim = _button("Claimed" if quest.get("claimed", false) else "Collect errand reward", func():
			var result: Dictionary = profile.quest_claim(str(quest.get("id", quest.get("key", ""))), _today())
			if result.get("ok", false):
				show_daily()
				toast("Errand complete · +%d Stamps" % int(result.get("payout", 0)))
			else: toast(_reason(result, "Finish the errand first."))
		, true)
		claim.disabled = bool(quest.get("claimed", false)) or int(quest.get("progress", 0)) < int(quest.get("target", 1))
		card.add_child(claim)

func show_endless() -> void:
	_state("endless")
	var content = _page("Endless Post", "Keep the deliveries flowing. Know when to bank.", home)
	var card = _card(content, MINT)
	card.add_child(_label("How far will your satchel travel?", 25, GOLD))
	card.add_child(_label("Follow a continuous chain of rooftops. At a safe landing, bank your earned Stamps and finish the shift. A fall risks unbanked rewards; you may choose one rewarded second chance.", 20))
	card.add_child(_button("Start an endless shift", func(): start_route(Routes.endless(int(Time.get_unix_time_from_system())))))
	card.add_child(_label("Banking is always your choice. Nothing spends your Stamps here.", 17, MUTED))

func show_journal() -> void:
	_state("journal")
	var content = _page("The courier journal", "Little deliveries. Lasting memories.", home)
	var record = _card(content, MINT)
	record.add_child(_label("Rank %d  ·  %d XP" % [int(profile.state.get("rank", 1)), int(profile.state.get("xp", 0))], 25, GOLD))
	var metrics: Dictionary = profile.state.get("metrics", {})
	record.add_child(_label("Routes completed  %d\nParcels delivered  %d\nClean landings  %d\nBest endless shift  %d" % [int(metrics.get("completed", 0)), int(metrics.get("deliveries", 0)), int(metrics.get("clean_landings", 0)), int(profile.state.get("leaderboards", {}).get("endless_post", 0))], 20))
	for achievement in profile.achievement_progress():
		var card = _card(content)
		var row = _row(card)
		var icon_path = str(achievement.get("icon", "assets/achievements/%s.png" % str(achievement.get("id", ""))))
		if not icon_path.begins_with("res://"): icon_path = "res://" + icon_path
		if ResourceLoader.exists(icon_path):
			var icon = TextureRect.new()
			icon.texture = load(icon_path)
			icon.custom_minimum_size = Vector2(62, 62)
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			row.add_child(icon)
		var text = VBoxContainer.new()
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(text)
		text.add_child(_label(str(achievement.get("name", "Courier milestone")), 21, GOLD))
		text.add_child(_label(str(achievement.get("description", "")), 17, MUTED))
		text.add_child(_label("Stamped!" if achievement.get("unlocked", achievement.get("earned", false)) else "%d / %d" % [int(achievement.get("progress", 0)), int(achievement.get("threshold", 1))], 17, MINT))
	var boards = _card(content)
	boards.add_child(_label("Neighborhood noticeboard", 23, GOLD))
	boards.add_child(_label("Campaign stars · Endless deliveries · Daily dispatch\nLocal records work offline. Google Play Games is optional and waits for the developer's release configuration.", 18, MUTED))
	if service and service.has_method("request_sign_in"):
		boards.add_child(_button("Google Play Games", func(): service.request_sign_in(), true))
		boards.add_child(_button("Play Games achievements", func(): service.open_achievements(), true))
		boards.add_child(_button("Play Games leaderboards", func(): service.open_leaderboards(), true))

func show_settings() -> void:
	_state("settings")
	var content = _page("Make yourself at home", "Your choices are saved on this device.", home)
	for setting in [["music", "Music", "Warm rooftop melodies."], ["sfx", "Sound effects", "Latch, lift and parcel feedback."], ["vibration", "Vibration", "A light tap for a successful delivery."], ["reduced_motion", "Reduced motion", "Calmer scenery and celebrations."]]:
		var card = _card(content)
		card.add_child(_label(setting[1], 24, GOLD))
		card.add_child(_label(setting[2], 18, MUTED))
		var key = str(setting[0])
		var enabled = bool(profile.state.settings.get(key, key != "reduced_motion"))
		card.add_child(_button("On" if enabled else "Off", func():
			var result: Dictionary = profile.set_setting(key, not enabled)
			if result.get("ok", false):
				_apply_audio_settings()
				show_settings()
			else: toast(_reason(result, "Could not save that setting."))
		, not enabled))
	if service and service.has_method("privacy_options"):
		content.add_child(_button("Ad privacy choices", func(): service.privacy_options(), true))
	content.add_child(_label("The Android Back button pauses a delivery. Leaving the app also pauses; returning never resumes automatically.", 18, MUTED))

func show_about() -> void:
	_state("about")
	var content = _page("A sky worth delivering to", "Skylatch Courier · original November 2026 prototype", home)
	var story = _card(content)
	story.add_child(_label("Welcome to the roofline", 25, GOLD))
	story.add_child(_label("Every rooftop has a story waiting at its doorstep. You're the neighborhood's newest sky courier: one little satchel, a trusty line, and a whole city to brighten.", 20))
	var controls = _card(content)
	controls.add_child(_label("One finger, a little timing", 24, GOLD))
	controls.add_child(_label("Hold the playfield to grip the highlighted anchor. Lift to fly. Touch again to catch the next eligible anchor. Land on the mint pad to deliver. The pause button always gives you a breather.", 19))
	var privacy = _card(content)
	privacy.add_child(_label("Privacy & optional services", 24, GOLD))
	privacy.add_child(_label("Progress is saved locally on this device. This prototype uses Google's test advertisements. Rewarded ads are optional; a reward is granted only after the ad SDK reports it was earned. Fullscreen ads pause gameplay. Google Play Games is disabled until release IDs are supplied. Ads and sign-in may require an internet connection; the game works offline.", 18, MUTED))
	var credits = _card(content)
	credits.add_child(_label("Made with a little kindness", 24, GOLD))
	credits.add_child(_label("Godot Engine · MIT\nKenney models, interface, fonts and particles · CC0\nOriginal game code and content · Apache License 2.0\nGoogle Mobile Ads / UMP and Godot Play Games integrations retain their notices.\nGenerated branding and original audio are documented with the source.", 18, MUTED))
	credits.add_child(_label("Full licenses and asset provenance are included in the project LICENSES and asset manifest. No production account credentials are bundled.", 17, MUTED))

func start_route(route: Dictionary) -> void:
	if fullscreen: return
	if not profile.restore_active().is_empty() and run != null:
		_confirm_abandon(func(): _begin_route(route))
		return
	_begin_route(route)

func _begin_route(route: Dictionary) -> void:
	var started: Dictionary = profile.begin_run(route, profile.state.gears)
	if not started.get("ok", false):
		toast(_reason(started, "Could not save a new delivery. Please try again."))
		return
	run = Run.new(route, profile.state.gears)
	run.run_id = str(started.run_id)
	receipt = {}
	reward_token = ""
	reward_requested = false
	reward_callback_seen = false
	world.build(run.route)
	world.reset_feedback()
	var saved: Dictionary = profile.save_active(run)
	if not saved.get("ok", false):
		_pause("Could not save your delivery. Retry saving before you continue.")
		return
	_play()

func _play() -> void:
	if fullscreen or not focused:
		_pause("Your delivery is ready. Resume when you are.")
		return
	_state("play")
	save_clock = 0.0
	var top = MarginContainer.new()
	top.name = "HudSafeMargin"
	top.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	top.offset_left = 16
	top.offset_right = -16
	top.offset_top = safe_top
	ui.add_child(top)
	var body = _card(top)
	var heading = _row(body)
	hud_delivery = _label("", 22, CREAM)
	hud_delivery.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	heading.add_child(hud_delivery)
	var pause = _button("Pause", func(): _pause("Take your time. The sky can wait."), true)
	pause.size_flags_horizontal = Control.SIZE_SHRINK_END
	pause.custom_minimum_size = Vector2(90, 52)
	heading.add_child(pause)
	var counters = _row(body)
	hud_time = _label("", 19, GOLD)
	hud_time.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	counters.add_child(hud_time)
	hud_stamps = _metric_label("", 19, MINT)
	counters.add_child(hud_stamps)
	hud_meter = ProgressBar.new()
	hud_meter.custom_minimum_size.y = 7
	hud_meter.show_percentage = false
	for style_name in ["background", "fill"]:
		var meter_style = _box(MINT if style_name == "fill" else Color("345a60"), 4)
		# The slim progress meter has no text needing the card's vertical padding.
		meter_style.content_margin_top = 0
		meter_style.content_margin_bottom = 0
		hud_meter.add_theme_stylebox_override(style_name, meter_style)
	body.add_child(hud_meter)
	var bottom = MarginContainer.new()
	bottom.name = "ControlsSafeMargin"
	bottom.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	bottom.offset_left = 16
	bottom.offset_right = -16
	bottom.offset_top = -138 - safe_bottom
	bottom.offset_bottom = -safe_bottom
	bottom.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(bottom)
	var control = VBoxContainer.new()
	control.mouse_filter = Control.MOUSE_FILTER_IGNORE
	control.add_theme_constant_override("separation", 6)
	bottom.add_child(control)
	hud_grip = _label("HOLD TO SWING  ·  LIFT TO FLY", 23, GOLD)
	hud_grip.add_theme_color_override("font_outline_color", INK)
	hud_grip.add_theme_constant_override("outline_size", 8)
	hud_grip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	control.add_child(hud_grip)
	hud_hint = _label("", 18, CREAM)
	hud_hint.add_theme_color_override("font_outline_color", INK)
	hud_hint.add_theme_constant_override("outline_size", 6)
	hud_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	control.add_child(hud_hint)
	if str(run.route.get("mode", "campaign")) == "endless":
		control.add_child(_button("Bank this shift", _bank_prompt, true))
	_update_hud()
	_fit_playfield()

func _update_hud() -> void:
	if not run or not is_instance_valid(hud_delivery): return
	var view: Dictionary = run.view()
	var total = int(view.get("delivery_total", run.route.get("delivery_total", 0)))
	if total == 0:
		for roof in run.route.get("roofs", []):
			if roof.get("delivery", false): total += 1
	var endless = str(run.route.get("mode", "campaign")) == "endless"
	hud_delivery.text = "Endless · %d delivered" % run.delivered.size() if endless else "%d / %d delivered" % [run.delivered.size(), maxi(total, run.delivered.size())]
	hud_time.text = "%ds left" % ceili(run.remaining_time())
	hud_stamps.text = "%s  ·  %d clean" % [_stamp_text(int(run.stamps)), int(run.clean)]
	hud_meter.max_value = maxi(total, 1)
	hud_meter.value = run.delivered.size()
	hud_meter.visible = not endless
	if held and int(run.current_anchor) >= 0:
		hud_grip.text = "LIFT TO FLY"
		hud_hint.text = "Release toward the glowing rooftop."
	elif held and run.grounded:
		hud_grip.text = "LIFT, THEN HOLD AGAIN"
		hud_hint.text = "Your parcel landed. Get ready for the next rooftop."
	elif held:
		hud_grip.text = "LOOK FOR THE MINT ANCHOR"
		hud_hint.text = "Lift, then hold when an anchor is in reach."
	elif run.grounded:
		hud_grip.text = "HOLD TO SWING"
		hud_hint.text = "Grip the highlighted anchor to lift off."
	else:
		hud_grip.text = "HOLD TO CATCH"
		hud_hint.text = "Catch the next anchor, or land on the mint pad."

func _pause(message: String = "Delivery paused.") -> void:
	_clear_pointer()
	if run and run.status == "playing":
		var result: Dictionary = profile.save_active(run)
		if not result.get("ok", false): message = "Save unavailable. Your delivery is paused; retry before leaving."
	_state("pause")
	var content = _page("A little breather", message)
	var card = _card(content, MINT)
	card.add_child(_label(str(run.route.get("name", "Delivery paused")) if run else "Delivery paused", 26, GOLD))
	card.add_child(_label("Nothing moves until you choose Resume.", 20, MUTED))
	card.add_child(_button("Resume delivery", func():
		if run == null: home(); return
		var result: Dictionary = profile.save_active(run)
		if result.get("ok", false): _play()
		else: toast(_reason(result, "Your save is still unavailable."))
	))
	card.add_child(_button("Home · keep this delivery", home, true))
	card.add_child(_button("Abandon this delivery", func(): _confirm_abandon(home), true))

func _confirm_abandon(after: Callable) -> void:
	_state("abandon")
	var content = _page("Leave this delivery?", "Your completed routes and earned Stamps are safe.")
	var card = _card(content)
	card.add_child(_label("Unfinished deliveries do not pay out. A banked Endless shift is already safe; an unbanked one will be lost.", 21))
	card.add_child(_button("Keep delivering", func():
		if run and run.status == "failed": _failure()
		else: _pause()
	))
	card.add_child(_button("Abandon and continue", func():
		var result: Dictionary = profile.abandon_active()
		if result.get("ok", false):
			run = null
			after.call()
		else: toast(_reason(result, "Could not save. Your delivery has not been abandoned."))
	, true))

func _failure() -> void:
	_state("failed")
	var title := "A missed delivery"
	var message := "Your next flight can be the one."
	var tip := "Tip: adjust when you lift to land on the glowing pad."
	if run.failure_reason == "The dispatch clock ran out.":
		title = "Out of time"
		message = "The dispatch clock ran out."
		tip = "Tip: start the next swing soon after landing. Airborne Stamps are optional."
	elif run.failure_reason == "A parcel rooftop was skipped. Follow the glowing pads in order.":
		title = "A rooftop was skipped"
		message = "Every parcel needs its rooftop."
		tip = "Tip: land on each glowing pad in order before moving on."
	var content = _page(title, "Every courier has a tricky rooftop.")
	var card = _card(content, CORAL)
	card.add_child(_label(message, 26, GOLD))
	card.add_child(_label("Parcels delivered: %d · Collected Stamps: %d\nNo payout has been banked yet." % [run.delivered.size(), int(run.stamps)], 20, MUTED))
	card.add_child(_label(tip, 19))
	var used = bool(run.continuation_used)
	if profile.has_pending_earned():
		card.add_child(_button("Apply saved second chance", _apply_saved_recovery))
		card.add_child(_label("Your reward was earned and saved. No additional ad is needed.", 17, MINT))
	elif not used:
		card.add_child(_button("Watch ad · second chance", _request_recovery))
		card.add_child(_label("Optional: return to your last safe rooftop with useful time restored. Available only when a rewarded test ad loads. Closing before earning gives no reward.", 16, MUTED))
	card.add_child(_button("Try this route again", func(): _leave_failed(func(): _begin_route(run.route.duplicate(true))), true))
	card.add_child(_button("Back to the neighborhood", func(): _leave_failed(home), true))

func _persist_failure() -> void:
	var result: Dictionary = profile.save_active(run)
	if result.get("ok", false):
		_failure()
		return
	_state("failure_save_retry")
	var content = _page("Delivery paused safely", "We need to save the missed delivery before continuing.")
	content.add_child(_label(_reason(result, "Storage is unavailable."), 20, CORAL))
	content.add_child(_button("Retry saving", _persist_failure))

func _apply_saved_recovery() -> void:
	if fullscreen or run == null: return
	var consumed: Dictionary = profile.consume_continuation(run)
	world.build(run.route)
	world.sync(run.view(), 0.0)
	if consumed.get("ok", false):
		_pause("Second chance saved. Resume from your last safe rooftop.")
	else: toast(_reason(consumed, "Your earned second chance is saved. Retry when storage is available."))

func _leave_failed(after: Callable) -> void:
	var result: Dictionary = profile.settle(run)
	if not result.get("ok", false):
		toast(_reason(result, "Could not save. Please try again."))
		return
	_record_settlement(result)
	_sync_services()
	_transition(after)

func _results() -> void:
	_state("results")
	var content = _page("Signed, sealed, delivered!", _district_name(run.route))
	var card = _card(content, MINT)
	var mode = str(run.route.get("mode", "campaign"))
	if mode == "campaign": _stars(card, int(receipt.get("stars", 0)), 64)
	else: card.add_child(_label("SHIFT BANKED" if mode == "endless" else "DISPATCH COMPLETE", 25, MINT))
	card.add_child(_label(str(run.route.get("name", "A lovely delivery")), 28, GOLD))
	card.add_child(_label("%d deliveries  ·  %d clean landings\n%d collected Stamps  ·  %.1f seconds" % [run.delivered.size(), int(run.clean), int(run.stamps), float(run.time)], 20))
	card.add_child(_label("+%d Stamps   +%d XP" % [int(receipt.get("payout", 0)), int(receipt.get("xp", 0))], 27, MINT))
	if mode == "campaign": card.add_child(_label(_star_rules(run.route), 17, MUTED))
	if mode == "campaign":
		var next_index = clampi(int(run.route.get("index", 0)) + 1, 0, 59)
		card.add_child(_button("Deliver route %02d" % (next_index + 1), func(): _transition(func(): _begin_route(Routes.get_route(next_index)))))
	else:
		card.add_child(_button("Back to the neighborhood", func(): _transition(home)))
	card.add_child(_button("Fly this route again", func(): _transition(func(): _begin_route(run.route.duplicate(true))), true))
	if mode == "campaign": card.add_child(_button("Home", home, true))

func _bank_prompt() -> void:
	_clear_pointer()
	var saved: Dictionary = profile.save_active(run)
	if not saved.get("ok", false):
		_pause("Your shift is paused. Retry saving before you continue.")
		return
	_state("bank")
	var content = _page("Finish this shift?", "Bank from a safe rooftop.")
	var card = _card(content)
	card.add_child(_label("%d deliveries · %d collected Stamps" % [run.delivered.size(), int(run.stamps)], 24, GOLD))
	card.add_child(_label("Banking ends the shift and saves your earned payout once. Keep flying to build a bigger run.", 20))
	var bank = _button("Bank and finish", func():
		if run.bank_endless(): _settle_success()
		else: toast("Land on a rooftop before banking your shift.")
	)
	bank.disabled = not bool(run.grounded) or run.delivered.is_empty()
	card.add_child(bank)
	card.add_child(_button("Keep flying", _play, true))
	if bank.disabled: card.add_child(_label("You need a safe landing and at least one delivery to bank.", 17, MUTED))

func _settle_success() -> void:
	_clear_pointer()
	receipt = profile.settle(run)
	if not receipt.get("ok", false):
		_state("save_retry")
		var content = _page("Delivery complete", "Your result is ready. Saving needs another try.")
		content.add_child(_button("Save this result", _settle_success))
		content.add_child(_label(_reason(receipt, "Storage is unavailable. Stay here and retry."), 19, CORAL))
		return
	_record_settlement(receipt)
	_sync_services()
	_sound("win")
	_results()

func _transition(after: Callable) -> void:
	_clear_pointer()
	pending_transition = after
	_sync_services()
	if service and service.request_interstitial_at_transition(): return
	var action = pending_transition
	pending_transition = Callable()
	if action.is_valid(): action.call()

func _request_recovery() -> void:
	if fullscreen or reward_requested or run == null or run.status != "failed": return
	if service == null or not service.can_reward():
		toast("Rewarded ads are unavailable here. You can retry for free.")
		return
	var result: Dictionary = profile.reward_begin(run.run_id)
	if not result.get("ok", false):
		toast(_reason(result, "A second chance is unavailable for this delivery."))
		return
	reward_token = str(result.get("token", ""))
	reward_requested = true
	reward_callback_seen = false
	if not service.request_rewarded_continue():
		if not reward_token.is_empty(): _reward_finished(false)
		if screen == "failed": toast("No rewarded ad is ready. Your retry is always free.")

func _reward_earned() -> void:
	if reward_token.is_empty() or not reward_requested: return
	reward_callback_seen = true
	var result: Dictionary = profile.reward_earned(reward_token)
	_observe_runtime()
	if not result.get("ok", false): toast(_reason(result, "Could not save the earned second chance."))

func _reward_finished(sdk_earned: bool) -> void:
	if reward_token.is_empty(): return
	# A real callback may arrive while storage is unavailable. Keep its in-memory
	# receipt until it can be persisted, never infer an earned event from dismissal.
	if sdk_earned and reward_callback_seen and not profile.state.reward.get("earned", false):
		var earned_save: Dictionary = profile.reward_earned(reward_token)
		if not earned_save.get("ok", false):
			_reward_save_retry(sdk_earned, earned_save)
			return
	var result: Dictionary = profile.reward_dismiss(reward_token, sdk_earned)
	if not result.get("ok", false):
		_reward_save_retry(sdk_earned, result)
		return
	reward_requested = false
	reward_callback_seen = false
	reward_token = ""
	if result.get("earned", false):
		_failure()
		_apply_saved_recovery()
	else:
		_failure()
		toast("The ad closed without an earned reward. Try the route again for free.")

func _reward_save_retry(sdk_earned: bool, result: Dictionary) -> void:
	_state("reward_save_retry")
	var content = _page("The ad has closed", "Saving its outcome needs another try. Your delivery stays paused.")
	content.add_child(_label(_reason(result, "Local storage is unavailable."), 20, CORAL))
	content.add_child(_button("Retry saving ad outcome", func(): _reward_finished(sdk_earned)))

func _fullscreen_pending(reason_text: String = "") -> void:
	fullscreen = true
	fullscreen_reason = reason_text
	_clear_pointer()
	if world: world.set_frozen(true)
	if run and run.status == "playing": profile.save_active(run)
	_update_audio_pause()
	_observe_runtime()

func _fullscreen_changed(showing: bool) -> void:
	fullscreen = showing
	if not showing: fullscreen_reason = ""
	_clear_pointer()
	if world: world.set_frozen(showing or screen != "play" or not focused)
	_update_audio_pause()
	if not showing and screen == "play": _pause("The sky is ready. Resume when you are.")
	else: _observe_runtime()

func _interstitial_finished(shown: bool) -> void:
	if not pending_transition.is_valid(): return
	var action = pending_transition
	pending_transition = Callable()
	if action.is_valid(): action.call()
	# A new delivery opened after an ad must wait for an explicit human Resume.
	if shown and screen == "play": _pause("Your next route is ready. Resume when you are.")

func _record_settlement(result: Dictionary) -> void:
	if service and result.get("ok", false) and not result.get("duplicate", false):
		service.record_round_completed(run.run_id)

func _replay_settlements() -> void:
	if not service: return
	var ids: Array = profile.state.get("settled", {}).keys()
	ids.sort_custom(func(a, b):
		return int(str(a).get_slice("-", str(a).get_slice_count("-") - 1)) < int(str(b).get_slice("-", str(b).get_slice_count("-") - 1))
	)
	# Replay only the recent tail, inside the service's 256-ID deduplication window.
	for index in range(maxi(0, ids.size() - 128), ids.size()):
		var id = str(ids[index])
		if profile.state.settled[id].get("outcome", "") != "abandoned":
			service.record_round_completed(id)

func _sync_services() -> void:
	if not service or not profile: return
	var metrics: Dictionary = profile.state.get("metrics", {}).duplicate()
	metrics["endless_best"] = int(profile.state.get("leaderboards", {}).get("endless_post", 0))
	metrics["daily_best"] = int(profile.state.get("leaderboards", {}).get("daily_dispatch", 0))
	service.submit_metrics(metrics)

func _process(delta: float) -> void:
	observation_clock += delta
	if observation_clock >= 1.0:
		observation_clock = 0.0
		_observe_runtime()
	if toast_clock > 0:
		toast_clock -= delta
		if toast_clock <= 0 and is_instance_valid(toast_label): toast_label.hide()
	if run == null or screen != "play" or fullscreen or not focused: return
	run.tick(minf(delta, 0.05), held)
	world.sync(run.view(), delta)
	for event in run.drain_events():
		var type = str(event.get("type", ""))
		if type in ["latch", "release", "stamp", "fail"]: _sound(type)
		if type == "delivery": _sound("deliver")
		if type == "checkpoint":
			if bool(profile.state.settings.get("vibration", true)) and OS.has_feature("android"): Input.vibrate_handheld(28)
			var saved: Dictionary = profile.save_active(run)
			if not saved.get("ok", false): _pause("Save unavailable. Your delivery is paused safely."); return
	_update_hud()
	save_clock += delta
	if save_clock >= 1.0 and run.status == "playing":
		save_clock = 0.0
		var saved: Dictionary = profile.save_active(run)
		if not saved.get("ok", false): _pause("Save unavailable. Your delivery is paused safely."); return
	if run.status in ["won", "banked"]: _settle_success()
	elif run.status == "failed":
		_clear_pointer()
		_sound("fail")
		_persist_failure()

func _input(event: InputEvent) -> void:
	# Release is observed even when the finger ends over a UI control.
	if event is InputEventScreenTouch and not event.pressed and event.index == pointer_id: _clear_pointer()
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed and pointer_id == -2: _clear_pointer()
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		_back()
		get_viewport().set_input_as_handled()

func _unhandled_input(event: InputEvent) -> void:
	if screen != "play" or fullscreen or not focused: return
	if event is InputEventScreenTouch and event.pressed and pointer_id == -1:
		pointer_id = event.index
		held = true
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed and pointer_id == -1 and event.device != -1:
		pointer_id = -2
		held = true
		get_viewport().set_input_as_handled()

func _clear_pointer() -> void:
	held = false
	pointer_id = -1

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_APPLICATION_PAUSED:
		focused = false
		_clear_pointer()
		if is_instance_valid(ui) and run and screen == "play": _pause("Welcome back when you're ready. Your delivery is paused.")
		_update_audio_pause()
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN or what == NOTIFICATION_APPLICATION_RESUMED:
		focused = true
		_update_audio_pause()
	elif what == NOTIFICATION_WM_GO_BACK_REQUEST:
		_back()

func _back() -> void:
	if fullscreen: return
	if screen == "play": _pause()
	elif screen in ["pause", "failed", "save_retry", "failure_save_retry", "reward_save_retry", "restore_error"]: return
	elif screen in ["bank", "abandon"]: _pause()
	elif screen != "home": home()

func _update_safe_area() -> void:
	safe_top = 16
	safe_bottom = 12
	if OS.has_feature("android"):
		var native = DisplayServer.window_get_size()
		var safe = DisplayServer.get_display_safe_area()
		var logical = get_viewport().get_visible_rect().size
		if native.x > 0 and native.y > 0:
			safe_top = maxf(16, safe.position.y * logical.y / native.y + 8)
			safe_bottom = maxf(12, (native.y - safe.end.y) * logical.y / native.y + 8)

func _fit_playfield() -> void:
	if not world: return
	var size = get_viewport().get_visible_rect().size
	world.set_playfield(Rect2(0, safe_top + 145, size.x, maxf(200, size.y - safe_top - safe_bottom - 285)))

func _resized() -> void:
	_update_safe_area()
	for child in ui.get_children():
		if child.name == "PageSafeMargin":
			child.offset_top = safe_top
			child.offset_bottom = -safe_bottom
		elif child.name == "HudSafeMargin": child.offset_top = safe_top
		elif child.name == "ControlsSafeMargin":
			child.offset_top = -138 - safe_bottom
			child.offset_bottom = -safe_bottom
	_fit_playfield()
	# Containers resize without replacing active controls or restarting the route.
	_banner_changed()

func _banner_changed(_height: float = 0.0) -> void:
	if not is_instance_valid(banner_spacer): return
	banner_spacer.custom_minimum_size.y = float(service.menu_bottom_reserve(ui)) if service and screen in ["home", "results"] else 0.0

func toast(message: String) -> void:
	if not is_instance_valid(ui): return
	if not is_instance_valid(toast_label):
		toast_label = _label("", 18, INK)
		toast_label.name = "Toast"
		toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		toast_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
		toast_label.offset_left = -235
		toast_label.offset_right = 235
		toast_label.offset_top = -110 - safe_bottom
		toast_label.offset_bottom = -48 - safe_bottom
		toast_label.add_theme_stylebox_override("normal", _box(CREAM, 14))
		ui.add_child(toast_label)
	toast_label.text = message
	toast_label.show()
	toast_clock = 4.5

func _reason(result: Dictionary, fallback: String) -> String:
	return str(result.get("reason", result.get("error", fallback)))

func _today() -> String:
	return Time.get_date_string_from_system()

func _observe_runtime() -> void:
	# Read-only telemetry for inspection of development APKs. It cannot input,
	# unlock, settle, grant rewards, or alter the player's saved profile.
	if not OS.is_debug_build() or not profile or not is_instance_valid(ui): return
	var viewport = get_viewport().get_visible_rect().size
	var views = {"home": "home", "map": "route_map", "play": "active_gameplay", "results": "results", "workshop": "workshop", "journal": "journal"}
	var state = {"schema": 1, "game": "Skylatch Courier", "platform": OS.get_name(), "screen": screen,
		"capture_view": views.get(screen, screen), "focused": focused, "fullscreen_ad": fullscreen,
		"fullscreen_reason": fullscreen_reason, "reward_request": profile.state.get("reward", {}).duplicate(true),
		"paused": screen != "play" or fullscreen or not focused, "held": held, "pointer_id": pointer_id,
		"active_run": run != null and run.status == "playing" and screen == "play" and focused and not fullscreen,
		"utc_unix": Time.get_unix_time_from_system(), "monotonic_msec": Time.get_ticks_msec(), "frame": Engine.get_process_frames(),
		"viewport": [viewport.x, viewport.y], "buttons": []}
	if service and service.has_method("fullscreen_request_state"):
		state["fullscreen_request"] = service.fullscreen_request_state()
	if run:
		state["run"] = {"id": run.run_id, "route_id": run.route.get("id", ""), "route_index": run.route.get("index", -1),
			"mode": run.route.get("mode", "campaign"), "status": run.status, "position": [run.position.x, run.position.y],
			"time": run.time, "grounded": run.grounded, "delivered": run.delivered.size(), "stamps": run.stamps,
			"current_anchor": run.current_anchor, "next_anchor": run.next_anchor, "continuation_used": run.continuation_used}
	_observe_buttons(ui, state.buttons)
	var output = FileAccess.open(profile.path.get_base_dir().path_join("runtime-observation.json"), FileAccess.WRITE)
	if output:
		output.store_string(JSON.stringify(state))
		output.close()

func _observe_buttons(parent: Node, output: Array) -> void:
	for child in parent.get_children():
		if child is Button and child.is_visible_in_tree():
			var bounds: Rect2 = child.get_global_rect()
			var visible_bounds = bounds.intersection(get_viewport().get_visible_rect())
			var ancestor = child.get_parent()
			while ancestor is Control:
				if ancestor.clip_contents: visible_bounds = visible_bounds.intersection(ancestor.get_global_rect())
				ancestor = ancestor.get_parent()
			if visible_bounds.size.y >= 40 and visible_bounds.size.x >= 40:
				output.append({"text": child.text, "disabled": child.disabled, "rect": [visible_bounds.position.x, visible_bounds.position.y, visible_bounds.size.x, visible_bounds.size.y]})
		_observe_buttons(child, output)

func _setup_audio() -> void:
	if FileAccess.file_exists("res://assets/audio/manifest.json"):
		var parsed = JSON.parse_string(FileAccess.get_file_as_string("res://assets/audio/manifest.json"))
		if parsed is Dictionary: audio_manifest = parsed
	music = AudioStreamPlayer.new()
	music.volume_db = -15
	if OS.has_feature("web"): music.playback_type = AudioServer.PLAYBACK_TYPE_STREAM
	add_child(music)
	for index in range(8):
		var player = AudioStreamPlayer.new()
		player.volume_db = -8
		add_child(player)
		effects.append(player)

func _audio_path(section: String, key: String) -> String:
	var group = audio_manifest.get(section, {})
	var value = group.get(key, "") if group is Dictionary else ""
	if value is Dictionary: value = value.get("path", value.get("file", ""))
	var path = str(value)
	if path.is_empty(): return ""
	if not path.begins_with("res://"): path = "res://assets/audio/" + path.trim_prefix("assets/audio/")
	return path

func _music(key: String) -> void:
	if not music: return
	if key != music_key:
		var path = _audio_path("music", key)
		if path.is_empty(): path = _audio_path("music", "menu")
		music.stop()
		music.stream = load(path) if not path.is_empty() and ResourceLoader.exists(path) else null
		if music.stream is AudioStreamOggVorbis: music.stream.loop = true
		music_key = key
		if music.stream: music.play()
		# A new stream must inherit current suspension even if focus did not change.
		music_suspended = fullscreen or not focused
		music.stream_paused = music_suspended
	_apply_audio_settings()

func _sound(key: String) -> void:
	if not profile or not bool(profile.state.settings.get("sfx", true)) or fullscreen or not focused: return
	var path = _audio_path("sfx", key)
	if path.is_empty() or not ResourceLoader.exists(path): return
	for player in effects:
		if not player.playing:
			player.stream = load(path)
			player.play()
			return

func _apply_audio_settings() -> void:
	if not profile or not music: return
	music.volume_db = -15 if bool(profile.state.settings.get("music", true)) else -80
	if not bool(profile.state.settings.get("sfx", true)):
		for player in effects: player.stop()
	_update_audio_pause()

func _update_audio_pause() -> void:
	if not is_instance_valid(music): return
	var suspend = fullscreen or not focused
	# Do not assign stream_paused every frame: Web resume must not restart its mixer.
	if suspend != music_suspended:
		music.stream_paused = suspend
		music_suspended = suspend
	if suspend:
		for player in effects: player.stop()
