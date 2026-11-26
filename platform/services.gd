extends Node
## Android-only native integrations. Web and editor never simulate ad entitlement.

signal availability_changed
signal service_notice(message: String)
signal menu_bottom_reserve_changed
signal play_games_notice(message: String)
signal fullscreen_pending(reason: String)
signal fullscreen_visibility_changed(showing: bool)
signal reward_earned
## Genuine callback checkpoint only; gameplay finalizes on reward_finished after dismissal.
signal reward_finished(earned: bool)
signal interstitial_finished(shown: bool)
signal services_updated

var settings: Dictionary = {}
var _consent_showing := false
var _native_ads := false
var _ads_ready := false
var _pgs_ready := false
var _signed_in := false
var _menu_visible := true
var _round_count := 0
var _last_interstitial_round := 0
var _catalog: Dictionary = {}
var _reward_generation := 0
var _interstitial_generation := 0
var _interstitial_presented := false
var _ads_initializing := false
var _interstitial_loading := false
var _rewarded_loading := false
var _ad_retry_elapsed := 0.0
var _ad_load_generation := 0
var _banner: AdView
var _interstitial: InterstitialAd
var _rewarded: RewardedAd
var _reward_callback := Callable()
var _reward_granted := false
var _reward_showing := false
var _reward_presented := false
var _reward_context := ""
var _interstitial_showing := false
var _sign_in_client: PlayGamesSignInClient
var _achievements_client: PlayGamesAchievementsClient
var _leaderboards_client: PlayGamesLeaderboardsClient
var _pending_unlocks: Dictionary = {}
var _pending_scores: Dictionary = {}
var _pending_steps: Dictionary = {}
var _confirmed_steps: Dictionary = {}
var _last_step_attempts: Dictionary = {}
var _submitted_unlocks: Dictionary = {}
var _submitted_scores: Dictionary = {}
var _inflight_unlocks: Dictionary = {}
var _inflight_scores: Dictionary = {}
var _uncertain_score_ids: Dictionary = {}
var _uncertain_unlock_ids: Dictionary = {}
var _last_unlock_attempts: Dictionary = {}
var _last_score_attempts: Dictionary = {}
var _progress_flush_scheduled := false
var _pgs_clock := 0.0
var _pgs_retry_at := 30.0
var _pgs_auth_pending := false
var _pgs_auth_interactive := false
var _pgs_manual_sign_in_requested := false
var _pgs_auth_started := 0.0
var _pgs_needs_auth_check := false
var _pgs_pending_view := ""
var _notice := "Offline progress is available."
var _menu_metric_elapsed := 0.0
var _menu_metric_key := ""
var _menu_metric_signal_pending := false

# Google sample units are selected for every debug build, even when release
# configuration contains production IDs. No device registration is needed for
# these sample units; test_mode also opts release builds into this safe path.
const TEST_AD_UNIT_IDS := {
	"banner": "ca-app-pub-3940256099942544/6300978111",
	"interstitial": "ca-app-pub-3940256099942544/1033173712",
	"rewarded": "ca-app-pub-3940256099942544/5224354917",
}

const DEFAULT_PENDING_PATH := "user://skylatch_platform_pending_v1.json"
const QA_PROFILE_PATTERN := "^user://qa-[A-Za-z0-9][A-Za-z0-9_-]{0,95}\\.json$"
var pending_path := DEFAULT_PENDING_PATH
const PGS_RETRY_SECONDS := 30.0
const PGS_REQUEST_TIMEOUT_SECONDS := 20.0

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	pending_path = journal_path_for_arguments(OS.get_cmdline_user_args())
	if pending_path.is_empty():
		# Invalid QA arguments must not silently read or mutate the real journal.
		_notice = "Invalid isolated QA profile; service storage and native initialization are disabled."
		set_process(false)
		return
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://platform/config.json"))
	if parsed is Dictionary:
		settings = parsed
	_load_pending()
	if OS.get_name() != "Android":
		_notice = "Local play: Android ads and Play Games are unavailable on this platform."
		return
	get_viewport().size_changed.connect(_refresh_menu_metrics)
	_refresh_menu_metrics()
	_start_play_games()
	_native_ads = Engine.has_singleton("PoingGodotAdMob")
	if not _native_ads:
		_notice = "Native AdMob is unavailable; the game remains fully playable."
		return
	_refresh_consent()

static func journal_path_for_arguments(arguments: PackedStringArray) -> String:
	var supplied: Array[String] = []
	for argument in arguments:
		if argument.begins_with("--qa-profile"):
			supplied.append(argument)
	if supplied.is_empty():
		return DEFAULT_PENDING_PATH
	if supplied.size() != 1 or not supplied[0].begins_with("--qa-profile="):
		return ""
	var profile_path := supplied[0].trim_prefix("--qa-profile=")
	var pattern := RegEx.new()
	if pattern.compile(QA_PROFILE_PATTERN) != OK or pattern.search(profile_path) == null:
		return ""
	return profile_path.trim_suffix(".json") + ".platform.json"

func _process(delta: float) -> void:
	_process_play_games(delta)
	if _native_ads and _ads_ready and not fullscreen_ad_active():
		_ad_retry_elapsed += maxf(delta, 0.0)
		if _ad_retry_elapsed >= 30.0:
			_ad_retry_elapsed = 0.0
			_load_interstitial()
			_load_rewarded()
	if OS.get_name() != "Android" or not _menu_visible:
		return
	_menu_metric_elapsed += delta
	if _menu_metric_elapsed >= 0.5:
		_menu_metric_elapsed = 0.0
		_refresh_menu_metrics()

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_RESUMED and OS.get_name() == "Android":
		_refresh_menu_metrics.call_deferred()
		_refresh_play_games_connection.call_deferred()

## Bottom margin in reference-local units. Use the unscaled owner/root when
## fitting a child stage, to avoid feeding a stage's changed scale back into itself.
func menu_bottom_reserve(reference: CanvasItem = null) -> float:
	if OS.get_name() != "Android" or not _menu_visible:
		return 0.0
	var metrics := _read_menu_metrics()
	return _menu_reserve_from_pixels(metrics.native_banner_pixels, metrics.safe_bottom_pixels, metrics.density, _menu_pixels_per_unit(reference))

func menu_layout_metrics(reference: CanvasItem = null) -> Dictionary:
	if OS.get_name() != "Android":
		return {"active": false, "reserve": 0.0}
	var metrics := _read_menu_metrics()
	metrics["active"] = _menu_visible
	metrics["pixels_per_local_unit"] = _menu_pixels_per_unit(reference)
	metrics["reserve"] = menu_bottom_reserve(reference)
	return metrics

static func _menu_reserve_from_pixels(native_banner_pixels: float, safe_bottom_pixels: float, density: float, pixels_per_local_unit: float) -> float:
	if is_nan(density) or is_inf(density) or density <= 0.0:
		density = 1.0
	if is_nan(pixels_per_local_unit) or is_inf(pixels_per_local_unit) or pixels_per_local_unit <= 0.0:
		pixels_per_local_unit = 1.0
	if is_nan(native_banner_pixels) or is_inf(native_banner_pixels):
		native_banner_pixels = 0.0
	if is_nan(safe_bottom_pixels) or is_inf(safe_bottom_pixels):
		safe_bottom_pixels = 0.0
	var pixels := maxf(native_banner_pixels, 50.0 * density) + maxf(0.0, safe_bottom_pixels) + 12.0 * density
	return ceilf(pixels / pixels_per_local_unit)

func _menu_pixels_per_unit(reference: CanvasItem) -> float:
	if is_instance_valid(reference) and reference.is_inside_tree():
		# CanvasItem.get_screen_transform() uses the popup transform, which can
		# be identity when subwindows are embedded and omit canvas_items stretch.
		var local_to_pixels := reference.get_viewport().get_screen_transform() * reference.get_global_transform_with_canvas()
		var scale_y := local_to_pixels.y.length()
		if scale_y > 0.0 and not is_nan(scale_y) and not is_inf(scale_y):
			return scale_y
	var viewport_height := get_viewport().get_visible_rect().size.y
	var window_height := float(DisplayServer.window_get_size().y)
	return window_height / viewport_height if viewport_height > 0.0 and window_height > 0.0 else 1.0

func _read_menu_metrics() -> Dictionary:
	var window_size := DisplayServer.window_get_size()
	var screen_size := DisplayServer.screen_get_size()
	var safe_area := DisplayServer.get_display_safe_area()
	var dpi := DisplayServer.screen_get_dpi()
	var density := maxf(1.0, float(dpi) / 160.0)
	# Non-edge-to-edge Godot/Android safe-area coordinates may already omit the
	# top bar. Preserve a conservative standard 48dp navigation allowance rather
	# than assuming a zero/underreported deficit means no bottom obstruction.
	var immersive := DisplayServer.window_get_mode() in [DisplayServer.WINDOW_MODE_FULLSCREEN, DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN]
	var safe_bottom := _menu_safe_bottom_pixels(window_size.y, screen_size.y, safe_area.end.y, safe_area.size.y, density, immersive)
	var native_height := 0.0
	if is_instance_valid(_banner):
		native_height = maxf(0.0, float(_banner.get_height_in_pixels()))
	return {"window_pixels": window_size, "screen_pixels": screen_size, "safe_area_pixels": safe_area, "dpi": dpi, "density": density, "native_banner_pixels": native_height, "safe_bottom_pixels": safe_bottom, "viewport_units": get_viewport().get_visible_rect().size, "menu_visible": _menu_visible}

static func _menu_safe_bottom_pixels(window_height: float, screen_height: float, safe_end_y: float, safe_height: float, density: float, immersive: bool) -> float:
	# Insets can be unavailable during startup. An empty rectangle must not
	# reserve the entire screen and make every menu control inaccessible.
	if safe_height <= 0.0:
		return 48.0 * density
	var bottom := maxf(0.0, maxf(window_height, screen_height) - safe_end_y)
	return bottom if immersive else maxf(bottom, 48.0 * density)

func _refresh_menu_metrics() -> void:
	if OS.get_name() != "Android" or not is_inside_tree():
		return
	var metrics := _read_menu_metrics()
	metrics["reference"] = "root_viewport"
	metrics["pixels_per_local_unit"] = _menu_pixels_per_unit(null)
	metrics["reserve"] = _menu_reserve_from_pixels(metrics.native_banner_pixels, metrics.safe_bottom_pixels, metrics.density, metrics.pixels_per_local_unit) if _menu_visible else 0.0
	var key := JSON.stringify(metrics)
	if key == _menu_metric_key:
		return
	_menu_metric_key = key
	print("NATIVE_MENU_METRICS ", key)
	if not _menu_metric_signal_pending:
		_menu_metric_signal_pending = true
		_emit_menu_metric_change.call_deferred()

func _emit_menu_metric_change() -> void:
	_menu_metric_signal_pending = false
	menu_bottom_reserve_changed.emit()

func status() -> String:
	return _notice

func _set_notice(message: String) -> void:
	_notice = message
	service_notice.emit(message)
	availability_changed.emit()
	services_updated.emit()

func _refresh_consent() -> void:
	if not Engine.has_singleton("PoingGodotAdMobUserMessagingPlatform") or not Engine.has_singleton("PoingGodotAdMobConsentInformation"):
		_set_notice("Consent service unavailable; ad requests are paused.")
		return
	var parameters := ConsentRequestParameters.new()
	parameters.tag_for_under_age_of_consent = bool(settings.get("admob", {}).get("tag_for_under_age_of_consent", false))
	UserMessagingPlatform.consent_information.update(parameters, _consent_updated, _consent_update_failed)

func _consent_updated() -> void:
	var information := UserMessagingPlatform.consent_information
	if information.get_consent_status() == ConsentInformation.ConsentStatus.REQUIRED and information.get_is_consent_form_available():
		UserMessagingPlatform.load_consent_form(_consent_form_loaded, _consent_update_failed)
	else:
		_finish_consent()

func _consent_form_loaded(form: ConsentForm) -> void:
	UserMessagingPlatform.active_consent_form = form
	_consent_showing = true
	fullscreen_pending.emit("consent")
	fullscreen_visibility_changed.emit(true)
	form.show(func(_error: FormError) -> void:
		_consent_showing = false
		fullscreen_visibility_changed.emit(false)
		_finish_consent()
	)

func _consent_update_failed(error: FormError) -> void:
	_set_notice("Consent update unavailable: " + error.message)
	_finish_consent()

func _finish_consent() -> void:
	var consent_status := UserMessagingPlatform.consent_information.get_consent_status()
	if consent_status not in [ConsentInformation.ConsentStatus.OBTAINED, ConsentInformation.ConsentStatus.NOT_REQUIRED]:
		_ads_ready = false
		_destroy_loaded_ads()
		_set_notice("Ads are paused until consent information is available. Local play is unaffected.")
		return
	if _ads_ready or _ads_initializing:
		return
	_ads_initializing = true
	var request_configuration := RequestConfiguration.new()
	request_configuration.max_ad_content_rating = RequestConfiguration.MAX_AD_CONTENT_RATING_PG
	request_configuration.tag_for_under_age_of_consent = RequestConfiguration.TagForUnderAgeOfConsent.TRUE if bool(settings.get("admob", {}).get("tag_for_under_age_of_consent", false)) else RequestConfiguration.TagForUnderAgeOfConsent.UNSPECIFIED
	MobileAds.set_request_configuration(request_configuration)
	var listener := OnInitializationCompleteListener.new()
	listener.on_initialization_complete = _on_ads_initialized.bind(_ad_load_generation)
	MobileAds.initialize(listener)

func privacy_options() -> void:
	if fullscreen_ad_active():
		return
	if OS.get_name() == "Android" and Engine.has_singleton("PoingGodotAdMobUserMessagingPlatform"):
		if not privacy_options_required():
			_set_notice("No advertising privacy form is currently required by the consent service.")
			return
		_ads_ready = false
		_destroy_loaded_ads()
		_consent_showing = true
		fullscreen_pending.emit("privacy")
		fullscreen_visibility_changed.emit(true)
		UserMessagingPlatform.show_privacy_options_form(func(_error: FormError) -> void:
			_consent_showing = false
			fullscreen_visibility_changed.emit(false)
			_refresh_consent()
		)
	else:
		_set_notice("Privacy options for advertising are available in the Android app.")

func privacy_options_required() -> bool:
	return OS.get_name() == "Android" and Engine.has_singleton("PoingGodotAdMobConsentInformation") and UserMessagingPlatform.consent_information.get_privacy_options_requirement_status() == ConsentInformation.PrivacyOptionsRequirementStatus.REQUIRED

func _on_ads_initialized(_initialization: InitializationStatus, generation: int) -> void:
	if generation != _ad_load_generation:
		return
	_ads_initializing = false
	if _consent_showing:
		return
	if UserMessagingPlatform.consent_information.get_consent_status() not in [ConsentInformation.ConsentStatus.OBTAINED, ConsentInformation.ConsentStatus.NOT_REQUIRED]:
		return
	_ads_ready = true
	_load_banner()
	_load_interstitial()
	_load_rewarded()
	_set_notice("Android test ads are enabled." if _use_test_ads() else "Android ad services are ready.")

func _use_test_ads() -> bool:
	return Engine.is_editor_hint() or OS.is_debug_build() or bool(settings.get("admob", {}).get("test_mode", true))

func _ad_id(kind: String) -> String:
	return _ad_id_for_build(settings, kind, Engine.is_editor_hint() or OS.is_debug_build())

static func _ad_id_for_build(config: Dictionary, kind: String, development_build: bool) -> String:
	if not TEST_AD_UNIT_IDS.has(kind):
		return ""
	var admob: Dictionary = config.get("admob", {})
	if development_build or bool(admob.get("test_mode", true)):
		return str(TEST_AD_UNIT_IDS[kind])
	return str(admob.get(kind + "_unit_id", ""))

func set_menu_visible(visible: bool) -> void:
	_menu_visible = visible
	if is_instance_valid(_banner):
		if visible:
			_banner.show()
		else:
			_banner.hide()
	_refresh_menu_metrics()

func _load_banner() -> void:
	if not _ads_ready or _ad_id("banner").is_empty():
		return
	_banner = AdView.new(_ad_id("banner"), AdSize.BANNER, AdPosition.BOTTOM)
	var generation := _ad_load_generation
	var listener := AdListener.new()
	listener.on_ad_loaded = func() -> void:
		if generation != _ad_load_generation:
			return
		set_menu_visible(_menu_visible)
		_refresh_menu_metrics()
	listener.on_ad_failed_to_load = func(error: LoadAdError) -> void:
		if generation == _ad_load_generation:
			_set_notice("Banner unavailable: " + error.message)
	_banner.ad_listener = listener
	_banner.load_ad(AdRequest.new())
	_refresh_menu_metrics()
	if not _menu_visible:
		_banner.hide()

func _load_interstitial() -> void:
	if not _ads_ready or _ad_id("interstitial").is_empty() or is_instance_valid(_interstitial) or _interstitial_loading:
		return
	_interstitial_loading = true
	var generation := _ad_load_generation
	var callback := InterstitialAdLoadCallback.new()
	callback.on_ad_loaded = func(ad: InterstitialAd) -> void: _interstitial_loaded(ad, generation)
	callback.on_ad_failed_to_load = func(error: LoadAdError) -> void: _ad_load_failed("interstitial", error, generation)
	InterstitialAdLoader.new().load(_ad_id("interstitial"), AdRequest.new(), callback)

func _interstitial_loaded(ad: InterstitialAd, generation: int) -> void:
	if generation != _ad_load_generation:
		ad.destroy()
		return
	_interstitial_loading = false
	if not _ads_ready or is_instance_valid(_interstitial):
		ad.destroy()
		return
	_interstitial = ad
	services_updated.emit()

## Call only after the game's settlement commit. IDs and consumed opportunities
## remain durable across process restarts; the game also guards old paid run IDs.
const MAX_CADENCE_IDS := 256
var _completed_round_ids: Dictionary = {}
func record_round_completed(round_id: String = "") -> void:
	if round_id.is_empty() or round_id.length() > 128 or _completed_round_ids.has(round_id):
		return
	_round_count += 1
	_completed_round_ids[round_id] = _round_count
	_prune_completed_round_ids()
	_save_pending()

func _prune_completed_round_ids() -> void:
	var ids := _completed_round_ids.keys()
	ids.sort_custom(func(a: String, b: String) -> bool: return int(_completed_round_ids[a]) < int(_completed_round_ids[b]))
	for index in range(maxi(0, ids.size() - MAX_CADENCE_IDS)):
		_completed_round_ids.erase(ids[index])

func request_interstitial_at_transition() -> bool:
	if _interstitial_showing:
		return false
	# Consume each opportunity even if unavailable: no surprise delayed ads.
	var due := _round_count > 0 and _round_count % 3 == 0 and _last_interstitial_round != _round_count
	if not due or fullscreen_ad_active():
		interstitial_finished.emit.call_deferred(false)
		return false
	_last_interstitial_round = _round_count
	# Commit consumption before showing. A crash during the SDK activity cannot
	# replay this opportunity; unavailable opportunities also remain consumed.
	if not _save_pending():
		interstitial_finished.emit.call_deferred(false)
		return false
	if not _native_ads or not _ads_ready or not is_instance_valid(_interstitial):
		interstitial_finished.emit.call_deferred(false)
		_load_interstitial()
		return false
	_interstitial_generation += 1
	var token := _interstitial_generation
	_interstitial_showing = true
	_interstitial_presented = false
	var content := FullScreenContentCallback.new()
	content.on_ad_showed_full_screen_content = func() -> void:
		if token == _interstitial_generation and _interstitial_showing:
			_interstitial_presented = true
			fullscreen_visibility_changed.emit(true)
			_ad_diagnostic("interstitial_presented")
	content.on_ad_dismissed_full_screen_content = func() -> void: _interstitial_closed(token)
	content.on_ad_failed_to_show_full_screen_content = func(error: AdError) -> void:
		_set_notice("Interstitial unavailable: " + error.message)
		_interstitial_closed(token)
	_interstitial.full_screen_content_callback = content
	fullscreen_pending.emit("interstitial")
	_interstitial.show()
	return true

func _interstitial_closed(token: int) -> void:
	if token != _interstitial_generation or not _interstitial_showing:
		return
	var shown := _interstitial_presented
	_interstitial_showing = false
	if is_instance_valid(_interstitial):
		_interstitial.destroy()
	_interstitial = null
	fullscreen_visibility_changed.emit(false)
	interstitial_finished.emit(shown)
	_ad_diagnostic("interstitial_dismissed")
	_load_interstitial()

func _load_rewarded() -> void:
	if not _ads_ready or _ad_id("rewarded").is_empty() or is_instance_valid(_rewarded) or _rewarded_loading:
		return
	_rewarded_loading = true
	var generation := _ad_load_generation
	var callback := RewardedAdLoadCallback.new()
	callback.on_ad_loaded = func(ad: RewardedAd) -> void: _rewarded_loaded(ad, generation)
	callback.on_ad_failed_to_load = func(error: LoadAdError) -> void: _ad_load_failed("rewarded", error, generation)
	RewardedAdLoader.new().load(_ad_id("rewarded"), AdRequest.new(), callback)

func _rewarded_loaded(ad: RewardedAd, generation: int) -> void:
	if generation != _ad_load_generation:
		ad.destroy()
		return
	_rewarded_loading = false
	if not _ads_ready or is_instance_valid(_rewarded):
		ad.destroy()
		return
	_rewarded = ad
	availability_changed.emit()
	services_updated.emit()

func _ad_load_failed(kind: String, error: LoadAdError, generation: int) -> void:
	if generation != _ad_load_generation:
		return
	if kind == "rewarded":
		_rewarded_loading = false
	else:
		_interstitial_loading = false
	_set_notice(kind.capitalize() + " unavailable: " + error.message)

func fullscreen_ad_active() -> bool:
	return _reward_showing or _interstitial_showing or _consent_showing

func fullscreen_request_state() -> Dictionary:
	# Read-only observations, never a command or an entitlement authority. Only
	# the native presentation callback can make an ad's presented field true.
	if _reward_showing:
		return {"schema_version": 1, "kind": "rewarded", "generation": _reward_generation,
			"active": true, "pending": not _reward_presented, "presented": _reward_presented,
			"earned_callback_received": _reward_granted, "context": _reward_context}
	if _interstitial_showing:
		return {"schema_version": 1, "kind": "interstitial", "generation": _interstitial_generation,
			"active": true, "pending": not _interstitial_presented, "presented": _interstitial_presented,
			"earned_callback_received": false, "context": "round_transition"}
	if _consent_showing:
		# This wrapper has no consent-form presentation callback. Report a
		# pending form rather than inventing observed Android visibility.
		return {"schema_version": 1, "kind": "consent", "generation": 0,
			"active": true, "pending": true, "presented": false,
			"earned_callback_received": false, "context": "privacy"}
	return {"schema_version": 1, "kind": "none", "generation": 0,
		"active": false, "pending": false, "presented": false,
		"earned_callback_received": false, "context": ""}

func can_reward() -> bool:
	return _native_ads and _ads_ready and is_instance_valid(_rewarded) and not fullscreen_ad_active()

func request_rewarded_continue() -> bool:
	# Repeated button input during a real request must not deliver a false
	# completion for the original request, nor replace its earned listener.
	if _reward_showing:
		return false
	if not can_reward():
		reward_finished.emit.call_deferred(false)
		_set_notice("No rewarded ad is available. You can retry normally.")
		_load_rewarded()
		return false
	_reward_generation += 1
	var token := _reward_generation
	_reward_granted = false
	_reward_showing = true
	_reward_presented = false
	_reward_context = "continue"
	var content := FullScreenContentCallback.new()
	content.on_ad_showed_full_screen_content = func() -> void:
		if token == _reward_generation and _reward_showing:
			_reward_presented = true
			fullscreen_visibility_changed.emit(true)
			_ad_diagnostic("rewarded_presented")
	content.on_ad_dismissed_full_screen_content = func() -> void: _rewarded_closed(token)
	content.on_ad_failed_to_show_full_screen_content = func(error: AdError) -> void:
		_set_notice("Rewarded ad unavailable: " + error.message)
		_rewarded_closed(token, true)
	_rewarded.full_screen_content_callback = content
	var listener := OnUserEarnedRewardListener.new()
	listener.on_user_earned_reward = func(item: RewardedItem) -> void: _earned_reward(item, token)
	fullscreen_pending.emit("rewarded")
	_rewarded.show(listener)
	availability_changed.emit()
	return true

func _earned_reward(_item: RewardedItem, token: int) -> void:
	if token != _reward_generation or not _native_ads or not _reward_showing or _reward_granted:
		return
	# Only the native earned callback records entitlement. The game may persist
	# a pending entitlement now, without advancing or unpausing the route.
	# Finalization remains deferred until dismissal; cold recovery stays paused.
	_reward_granted = true
	reward_earned.emit()
	_ad_diagnostic("rewarded_earned")

func _rewarded_closed(token: int, failed: bool = false) -> void:
	if token != _reward_generation or not _reward_showing:
		return
	var earned := _reward_granted and not failed
	_reward_showing = false
	_reward_presented = false
	_reward_granted = false
	if is_instance_valid(_rewarded):
		_rewarded.destroy()
	_rewarded = null
	_reward_context = ""
	fullscreen_visibility_changed.emit(false)
	reward_finished.emit(earned)
	_ad_diagnostic("rewarded_dismissed", "earned" if earned else "unearned")
	_load_rewarded()
	availability_changed.emit()

func _ad_diagnostic(event: String, context: String = "") -> void:
	if OS.get_name() == "Android" and OS.is_debug_build() and _native_ads:
		print("NATIVE_AD_EVENT ", JSON.stringify({"event": event, "context": context}))

func _destroy_loaded_ads() -> void:
	_ad_load_generation += 1
	_ads_initializing = false
	_interstitial_loading = false
	_rewarded_loading = false
	for ad in [_banner, _interstitial, _rewarded]:
		if is_instance_valid(ad):
			ad.destroy()
	_banner = null
	_interstitial = null
	_rewarded = null

func set_banner_visible(visible: bool) -> void:
	set_menu_visible(visible)

func request_privacy_options() -> void:
	privacy_options()

func request_sign_in() -> void:
	sign_in()

func configure_catalog(catalog: Dictionary) -> void:
	_catalog = catalog.duplicate(true)

func submit_metrics(metrics: Dictionary) -> void:
	for entry in _catalog.get("achievements", []):
		if not entry is Dictionary:
			continue
		var key := str(entry.get("id", entry.get("key", "")))
		var value := _metric_value(metrics, str(entry.get("metric", "")))
		if str(entry.get("type", "STANDARD")).to_upper() == "INCREMENTAL":
			set_steps(key, mini(value, int(entry.get("steps", 0))))
		elif value >= int(entry.get("threshold", 1)):
			unlock(key)
	for entry in _catalog.get("leaderboards", []):
		if entry is Dictionary:
			var value := _metric_value(metrics, str(entry.get("metric", "")))
			if value >= 0:
				submit(str(entry.get("id", entry.get("key", ""))), value)

static func _metric_value(metrics: Dictionary, key: String) -> int:
	var value: Variant = metrics.get(key, -1)
	if not (value is int or value is float):
		return -1
	if not is_finite(float(value)) or float(value) < 0.0 or float(value) >= 9223372036854775807.0 or floorf(float(value)) != float(value):
		return -1
	return int(value)

func _start_play_games() -> void:
	if _pgs_ready:
		return
	var pgs := _play_games_settings()
	var game_id := str(pgs.get("game_id", "")).strip_edges()
	if not bool(pgs.get("enabled", false)) or not game_id.is_valid_int() or game_id.to_int() <= 0:
		_pgs_notice("Play Games is not configured. Achievements and records remain local.")
		return
	if OS.get_name() != "Android":
		_pgs_notice("Play Games sign-in is available in the Android app. Your local progress is safe.")
		return
	var plugin := get_node_or_null("/root/GodotPlayGameServices")
	if plugin == null or not Engine.has_singleton("GodotPlayGameServices"):
		_pgs_notice("Play Games is unavailable in this Android build. Your local progress is safe.")
		return
	# The supplied plugin's initialize() returns an error on a second call.
	if plugin.get("android_plugin") == null and plugin.initialize() != 0:
		_pgs_notice("Play Games could not start. Your local progress is safe.")
		return
	_bind_play_games_clients(PlayGamesSignInClient.new(), PlayGamesAchievementsClient.new(), PlayGamesLeaderboardsClient.new())

func _bind_play_games_clients(sign_in_client: PlayGamesSignInClient, achievements_client: PlayGamesAchievementsClient, leaderboards_client: PlayGamesLeaderboardsClient) -> void:
	_sign_in_client = sign_in_client
	_achievements_client = achievements_client
	_leaderboards_client = leaderboards_client
	_sign_in_client.user_authenticated.connect(_authentication_changed)
	_achievements_client.achievement_unlocked.connect(_achievement_submitted)
	_achievements_client.achievements_loaded.connect(_achievement_steps_loaded)
	_leaderboards_client.score_submitted.connect(_score_submitted)
	add_child(_sign_in_client)
	add_child(_achievements_client)
	add_child(_leaderboards_client)
	_pgs_ready = true
	_request_play_games_auth(false)

func sign_in() -> void:
	if not _pgs_ready:
		_start_play_games()
	if not _pgs_ready:
		_pgs_pending_view = ""
		return
	_request_play_games_auth(true)

func _refresh_play_games_connection() -> void:
	if _pgs_ready:
		_request_play_games_auth(false)

func _request_play_games_auth(interactive: bool) -> void:
	if not _pgs_ready:
		return
	if _pgs_auth_pending:
		_pgs_manual_sign_in_requested = _pgs_manual_sign_in_requested or (interactive and not _pgs_auth_interactive)
		return
	_invalidate_play_games_requests()
	_signed_in = false
	_pgs_auth_pending = true
	_pgs_auth_interactive = interactive
	_pgs_auth_started = _pgs_clock
	_pgs_retry_at = _pgs_clock + PGS_RETRY_SECONDS
	if interactive:
		_pgs_notice("Connecting to Google Play Games...")
		_sign_in_client.sign_in()
	else:
		_sign_in_client.is_authenticated()

func _invalidate_play_games_requests() -> void:
	# Native score callbacks contain only an ID, not the submitted value/token.
	# A timed-out/previous-session callback must not acknowledge a newer score.
	for remote_id in _inflight_scores:
		_uncertain_score_ids[remote_id] = true
	for remote_id in _inflight_unlocks:
		_uncertain_unlock_ids[remote_id] = true
	_inflight_unlocks.clear()
	_inflight_scores.clear()

func _authentication_changed(authenticated: bool) -> void:
	_pgs_auth_pending = false
	_pgs_needs_auth_check = false
	_pgs_retry_at = _pgs_clock + PGS_RETRY_SECONDS
	_invalidate_play_games_requests()
	_signed_in = authenticated
	if not authenticated and _pgs_manual_sign_in_requested:
		_pgs_manual_sign_in_requested = false
		_request_play_games_auth(true)
		return
	_pgs_manual_sign_in_requested = false
	if authenticated:
		# Acknowledgements are deliberately session-only: another account must be
		# able to receive this device's legitimate retained progress after sign-in.
		_submitted_unlocks.clear()
		_submitted_scores.clear()
		_confirmed_steps.clear()
		_last_step_attempts.clear()
		_last_unlock_attempts.clear()
		_last_score_attempts.clear()
		_queue_progress_flush()
		_pgs_notice("Signed in to Google Play Games. Syncing achievements and records.")
		var view := _pgs_pending_view
		_pgs_pending_view = ""
		if view == "achievements":
			open_achievements()
		elif view.begins_with("leaderboard:"):
			open_leaderboards(view.trim_prefix("leaderboard:"))
	else:
		_pgs_pending_view = ""
		_pgs_notice("Play Games sign-in was unavailable or cancelled. Your local progress is safe.")

func _process_play_games(delta: float) -> void:
	if not _pgs_ready:
		return
	_pgs_clock += maxf(delta, 0.0)
	if _pgs_auth_pending and _pgs_clock - _pgs_auth_started >= PGS_REQUEST_TIMEOUT_SECONDS:
		var manual_requested := _pgs_manual_sign_in_requested
		_pgs_auth_pending = false
		_pgs_manual_sign_in_requested = false
		_signed_in = false
		if manual_requested:
			_request_play_games_auth(true)
		else:
			_pgs_pending_view = ""
			_pgs_notice("Play Games did not respond. Your local progress is safe; you can reconnect.")
	if _pgs_clock < _pgs_retry_at:
		return
	_pgs_retry_at = _pgs_clock + PGS_RETRY_SECONDS
	if not _signed_in or _pgs_needs_auth_check:
		_request_play_games_auth(false)
		return
	for remote_id in _inflight_unlocks.keys():
		if _pgs_clock - float(_inflight_unlocks[remote_id].started) >= PGS_REQUEST_TIMEOUT_SECONDS:
			_uncertain_unlock_ids[remote_id] = true
			_inflight_unlocks.erase(remote_id)
	for remote_id in _inflight_scores.keys():
		if _pgs_clock - float(_inflight_scores[remote_id].started) >= PGS_REQUEST_TIMEOUT_SECONDS:
			_uncertain_score_ids[remote_id] = true
			_inflight_scores.erase(remote_id)
	_queue_progress_flush()

func _play_games_settings() -> Dictionary:
	var value: Variant = settings.get("play_games", {})
	return value if value is Dictionary else {}

func _play_games_ids(section: String) -> Dictionary:
	var value: Variant = _play_games_settings().get(section, {})
	return value if value is Dictionary else {}

func _pgs_notice(message: String) -> void:
	_set_notice(message)
	play_games_notice.emit(message)

func unlock(key: String) -> void:
	if not _play_games_ids("achievements").has(key):
		return
	if not _pending_unlocks.has(key):
		_pending_unlocks[key] = true
		_save_pending()
	_queue_progress_flush()

func submit(key: String, value: int) -> void:
	if value < 0 or not _play_games_ids("leaderboards").has(key):
		return
	if not _pending_scores.has(key) or value > int(_pending_scores[key]):
		_pending_scores[key] = value
		_save_pending()
	_queue_progress_flush()

func set_steps(key: String, value: int) -> void:
	# Absolute set-at-least is idempotent across callbacks, reconnect and restart.
	# Never use increment(delta), whose ambiguous retry could award duplicate steps.
	if value <= 0 or value > 2000000000 or not _play_games_ids("achievements").has(key):
		return
	if value > int(_pending_steps.get(key, 0)):
		_pending_steps[key] = value
		_save_pending()
	_queue_progress_flush()

func _queue_progress_flush() -> void:
	if not _progress_flush_scheduled:
		_progress_flush_scheduled = true
		_flush_pending.call_deferred()

func _flush_pending() -> void:
	_progress_flush_scheduled = false
	if not _pgs_ready or not _signed_in or _pgs_needs_auth_check:
		return
	var achievements := _play_games_ids("achievements")
	var leaderboards := _play_games_ids("leaderboards")
	for key in _pending_steps:
		var remote_id := str(achievements.get(key, "")).strip_edges()
		var value := int(_pending_steps[key])
		var confirmed: Dictionary = _confirmed_steps.get(key, {})
		if remote_id.is_empty() or (confirmed.get("remote_id", "") == remote_id and int(confirmed.get("value", 0)) >= value):
			continue
		var last: Dictionary = _last_step_attempts.get(remote_id, {})
		if value <= int(last.get("value", 0)) and _pgs_clock - float(last.get("started", -PGS_RETRY_SECONDS)) < PGS_RETRY_SECONDS:
			continue
		_last_step_attempts[remote_id] = {"value": value, "started": _pgs_clock}
		_achievements_client.set_achievement_steps(remote_id, value)
	for key in _pending_unlocks.keys():
		var remote_id := str(achievements.get(key, "")).strip_edges()
		if remote_id.is_empty() or _submitted_unlocks.get(key, "") == remote_id or _inflight_unlocks.has(remote_id):
			continue
		if _uncertain_unlock_ids.has(remote_id) and _pgs_clock - float(_last_unlock_attempts.get(remote_id, -PGS_RETRY_SECONDS)) < PGS_RETRY_SECONDS:
			continue
		_inflight_unlocks[remote_id] = {"key": key, "started": _pgs_clock}
		_last_unlock_attempts[remote_id] = _pgs_clock
		_achievements_client.unlock_achievement(remote_id)
	for key in _pending_scores.keys():
		var remote_id := str(leaderboards.get(key, "")).strip_edges()
		var value := int(_pending_scores[key])
		var sent: Dictionary = _submitted_scores.get(key, {})
		if remote_id.is_empty() or _inflight_scores.has(remote_id):
			continue
		if sent.get("remote_id", "") == remote_id and int(sent.get("value", -1)) >= value:
			continue
		var last: Dictionary = _last_score_attempts.get(remote_id, {})
		if _uncertain_score_ids.has(remote_id) and value <= int(last.get("value", -1)) and _pgs_clock - float(last.get("started", -PGS_RETRY_SECONDS)) < PGS_RETRY_SECONDS:
			continue
		_inflight_scores[remote_id] = {"key": key, "value": value, "started": _pgs_clock}
		_last_score_attempts[remote_id] = {"value": value, "started": _pgs_clock}
		_leaderboards_client.submit_score(remote_id, value)

func _achievement_submitted(success: bool, remote_id: String) -> void:
	if _last_step_attempts.has(remote_id):
		# The plugin returns is_unlocked, not request success, for incremental
		# achievements. A false value can be a successful partial update. Confirm
		# actual current_steps through a fresh SDK load; never infer an upload pass.
		if _pgs_ready and _signed_in and not _pgs_needs_auth_check:
			_achievements_client.load_achievements(true)
		return
	if not success:
		for key in _play_games_ids("achievements"):
			if str(_play_games_ids("achievements")[key]).strip_edges() == remote_id:
				_submitted_unlocks.erase(key)
				_pgs_needs_auth_check = true
	if not _inflight_unlocks.has(remote_id):
		return
	var key := str(_inflight_unlocks[remote_id].key)
	_inflight_unlocks.erase(remote_id)
	if success:
		if not _uncertain_unlock_ids.has(remote_id):
			_submitted_unlocks[key] = remote_id
	else:
		_pgs_needs_auth_check = true
		_pgs_notice("An achievement upload is pending. Play Games will retry; device progress is unchanged.")

func _achievement_steps_loaded(achievements: Array[PlayGamesAchievement]) -> void:
	if not _pgs_ready or not _signed_in or _pgs_needs_auth_check:
		return
	for achievement in achievements:
		if achievement.type != PlayGamesAchievement.Type.TYPE_INCREMENTAL:
			continue
		for key in _pending_steps:
			var remote_id := str(_play_games_ids("achievements").get(key, "")).strip_edges()
			if remote_id.is_empty() or achievement.achievement_id != remote_id:
				continue
			var observed := achievement.current_steps
			if achievement.state == PlayGamesAchievement.State.STATE_UNLOCKED:
				observed = maxi(observed, achievement.total_steps)
			var previous: Dictionary = _confirmed_steps.get(key, {})
			if observed >= 0:
				_confirmed_steps[key] = {"remote_id": remote_id, "value": maxi(observed, int(previous.get("value", 0)) if previous.get("remote_id", "") == remote_id else 0)}

func _score_submitted(success: bool, remote_id: String) -> void:
	if not success:
		# A late failure still schedules retry even if a timeout replaced its flight.
		var recognized := false
		for key in _play_games_ids("leaderboards"):
			if str(_play_games_ids("leaderboards")[key]).strip_edges() == remote_id:
				_submitted_scores.erase(key)
				recognized = true
		_pgs_needs_auth_check = _pgs_needs_auth_check or recognized
	if not _inflight_scores.has(remote_id):
		return
	var request: Dictionary = _inflight_scores[remote_id]
	_inflight_scores.erase(remote_id)
	var key := str(request.key)
	if success:
		if not _uncertain_score_ids.has(remote_id):
			_submitted_scores[key] = {"remote_id": remote_id, "value": int(request.value)}
		if int(_pending_scores.get(key, 0)) > int(request.value):
			_queue_progress_flush()
	else:
		_pgs_notice("A leaderboard upload is pending. Play Games will retry; device records are unchanged.")
	# Desired progress stays durable even after success. Retry/reconnect is
	# idempotent; the backend keeps the larger score, including whole seconds.

func open_achievements() -> void:
	if _pgs_ready and _signed_in:
		_achievements_client.show_achievements()
	else:
		_pgs_pending_view = "achievements"
		sign_in()

func open_leaderboards(key: String = "") -> void:
	if not _pgs_ready or not _signed_in:
		_pgs_pending_view = "leaderboard:" + key
		sign_in()
		return
	var remote_id := str(_play_games_ids("leaderboards").get(key, "")).strip_edges()
	if key.is_empty():
		_leaderboards_client.show_all_leaderboards()
	elif remote_id.is_empty():
		_pgs_notice("This leaderboard has no configured Play Games ID. Its record remains local.")
	else:
		_leaderboards_client.show_leaderboard(remote_id)

static func _valid_pending_journal(value: Variant) -> bool:
	if not value is Dictionary:
		return false
	var version: Variant = value.get("schema_version", 0)
	if not (version is int or version is float):
		return false
	return version == 1 and value.get("unlocks") is Dictionary and value.get("scores") is Dictionary

static func _valid_cadence(value: Variant) -> bool:
	if not value is Dictionary or not value.get("completed_ids") is Dictionary:
		return false
	var count := _metric_value(value, "round_count")
	var consumed := _metric_value(value, "consumed_round")
	if count < 0 or count > 1000000000000 or consumed < 0 or consumed > count or consumed % 3 != 0 or value.completed_ids.size() > MAX_CADENCE_IDS:
		return false
	for id in value.completed_ids:
		if not id is String or id.is_empty() or id.length() > 128:
			return false
		var ordinal := _metric_value(value.completed_ids, id)
		if ordinal < 1 or ordinal > count:
			return false
	return true

func _load_pending() -> void:
	if pending_path.is_empty():
		return
	_pending_unlocks.clear()
	_pending_scores.clear()
	_pending_steps.clear()
	_round_count = 0
	_last_interstitial_round = 0
	_completed_round_ids.clear()
	# Recover the union/best records from an interrupted write or last good file.
	for path in [pending_path, pending_path + ".bak", pending_path + ".tmp"]:
		if not FileAccess.file_exists(path):
			continue
		var parser := JSON.new()
		if parser.parse(FileAccess.get_file_as_string(path)) != OK:
			continue
		var parsed: Variant = parser.data
		if not _valid_pending_journal(parsed):
			continue
		var cadence: Variant = parsed.get("ad_cadence", {})
		if _valid_cadence(cadence):
			_round_count = maxi(_round_count, int(cadence.round_count))
			_last_interstitial_round = maxi(_last_interstitial_round, int(cadence.consumed_round))
			for id in cadence.completed_ids:
				_completed_round_ids[id] = maxi(int(_completed_round_ids.get(id, 0)), int(cadence.completed_ids[id]))
		var unlocks: Variant = parsed.get("unlocks", {})
		var scores: Variant = parsed.get("scores", {})
		var steps: Variant = parsed.get("steps", {})
		if steps is Dictionary:
			for key in steps:
				var value := _metric_value(steps, str(key))
				if key is String and _play_games_ids("achievements").has(key) and value > 0 and value <= 2000000000:
					_pending_steps[key] = maxi(value, int(_pending_steps.get(key, 0)))
		if unlocks is Dictionary:
			for key in unlocks:
				if key is String and unlocks[key] is bool and unlocks[key] and _play_games_ids("achievements").has(key):
					_pending_unlocks[key] = true
		if scores is Dictionary:
			for key in scores:
				var value: Variant = scores[key]
				if key is String and _play_games_ids("leaderboards").has(key) and (value is int or value is float):
					if is_finite(float(value)) and float(value) >= 0.0 and float(value) < 9223372036854775807.0 and floorf(float(value)) == float(value):
						_pending_scores[key] = maxi(int(value), int(_pending_scores.get(key, 0)))

	_prune_completed_round_ids()

func _save_pending() -> bool:
	if pending_path.is_empty():
		return false
	var data := JSON.stringify({"schema_version": 1, "unlocks": _pending_unlocks, "scores": _pending_scores, "steps": _pending_steps, "ad_cadence": {"round_count": _round_count, "consumed_round": _last_interstitial_round, "completed_ids": _completed_round_ids}})
	var file := FileAccess.open(pending_path + ".tmp", FileAccess.WRITE)
	if file == null:
		_pgs_notice("Service progress storage is unavailable. Fullscreen ad opportunities are skipped; your game save is separate.")
		return false
	file.store_string(data)
	file.flush()
	var error := file.get_error()
	file.close()
	if error != OK:
		_pgs_notice("Service progress storage is unavailable. Fullscreen ad opportunities are skipped; your game save is separate.")
		return false
	if FileAccess.file_exists(pending_path):
		var old := FileAccess.get_file_as_string(pending_path)
		var parser := JSON.new()
		var parsed: Variant = parser.data if parser.parse(old) == OK else null
		if _valid_pending_journal(parsed):
			var backup := FileAccess.open(pending_path + ".bak", FileAccess.WRITE)
			if backup == null:
				_pgs_notice("Service progress backup is unavailable. The ad opportunity is skipped.")
				return false
			backup.store_string(old)
			backup.flush()
			var backup_error := backup.get_error()
			backup.close()
			if backup_error != OK:
				_pgs_notice("Service progress backup could not be written. The ad opportunity is skipped.")
				return false
		else:
			# Preserve unreadable original bytes before replacing the journal. This
			# is separate from the game's profile and never deletes a real save.
			var corrupt_path := pending_path + ".corrupt-%d-%d" % [int(Time.get_unix_time_from_system()), Time.get_ticks_usec()]
			if DirAccess.copy_absolute(ProjectSettings.globalize_path(pending_path), ProjectSettings.globalize_path(corrupt_path)) != OK:
				_pgs_notice("Unreadable service progress could not be preserved. The ad opportunity is skipped.")
				return false
	if DirAccess.rename_absolute(ProjectSettings.globalize_path(pending_path + ".tmp"), ProjectSettings.globalize_path(pending_path)) != OK:
		_pgs_notice("Service progress replacement is pending. The ad opportunity is skipped.")
		return false
	return true

func _exit_tree() -> void:
	if is_instance_valid(_banner):
		_banner.destroy()
	if is_instance_valid(_interstitial):
		_interstitial.destroy()
	if is_instance_valid(_rewarded):
		_rewarded.destroy()
