extends Node3D
## Presentation only. All playable coordinates and rewards come from CourierRun.
## The simulation's x/y plane maps directly to world x/y; z is scenery depth.

const STAR_TEXTURE: Texture2D = preload("res://assets/ui/star_filled.png")
const SPARK_TEXTURE: Texture2D = preload("res://assets/particles/spark_01.png")
const PALETTES: Array[Dictionary] = [
	{"sky": Color("c5dce5"), "horizon": Color("f9dfb9"), "far": Color("7e9ca7"), "roof": Color("bf6658"), "wall": Color("f2d8b5"), "trim": Color("405f69"), "plant": Color("517c64"), "accent": Color("ffc361")},
	{"sky": Color("b8d9e2"), "horizon": Color("e5e8d5"), "far": Color("628c9e"), "roof": Color("537f89"), "wall": Color("dedbc3"), "trim": Color("345c70"), "plant": Color("497b70"), "accent": Color("f1b571")},
	{"sky": Color("d2e1d0"), "horizon": Color("f7e0bc"), "far": Color("7c9a87"), "roof": Color("69816a"), "wall": Color("e5d7bb"), "trim": Color("3e6862"), "plant": Color("397559"), "accent": Color("e9a789")},
	{"sky": Color("cfccd2"), "horizon": Color("f2d1ab"), "far": Color("818896"), "roof": Color("95584c"), "wall": Color("c3b299"), "trim": Color("3c5664"), "plant": Color("5c7360"), "accent": Color("ffbd64")},
	{"sky": Color("35465f"), "horizon": Color("a8777f"), "far": Color("58627e"), "roof": Color("6e5774"), "wall": Color("d0ae95"), "trim": Color("293f55"), "plant": Color("3d7068"), "accent": Color("ffd095")},
	{"sky": Color("adcfe4"), "horizon": Color("eef0df"), "far": Color("7c9fb8"), "roof": Color("637c91"), "wall": Color("e5e3d4"), "trim": Color("3b647c"), "plant": Color("63847d"), "accent": Color("f8c58e")},
]
const INK := Color("203f4b")
const MINT := Color("8ef1c6")
const GOLD := Color("ffc768")
const CREAM := Color("fff3d9")
const MODEL_ROOT := "res://assets/models/"
const BACKGROUND_MODELS: Array[String] = ["building-a", "building-c", "building-e", "building-g", "building-i", "building-k", "building-m"]
const ENDLESS_PAGE_SIZE := 8
const ENDLESS_ROOFS_BEHIND := 2
const ENDLESS_PAGE_LAST_OFFSET := 13
const ENDLESS_MAX_VISIBLE_ROOFS := 16

var _course: Dictionary = {}
var _palette: Dictionary = PALETTES[0]
var _district: int = 0
var _scene: Node3D
var _camera: Camera3D
var _environment: WorldEnvironment
var _hero: Node3D
var _hero_art: Node3D
var _hero_animation: AnimationPlayer
var _scarf: Node3D
var _rope: MeshInstance3D
var _rope_thread: MeshInstance3D
var _hero_shadow: MeshInstance3D
var _anchors: Dictionary = {}
var _roofs: Dictionary = {}
var _pickups: Dictionary = {}
var _clouds: Array[Dictionary] = []
var _flags: Array[Dictionary] = []
var _particles: Array[Dictionary] = []
var _wind_marks: Array[Dictionary] = []
var _materials: Dictionary = {}
var _model_cache: Dictionary = {}
var _model_bounds: Dictionary = {}
var _playfield: Rect2 = Rect2()
var _frozen: bool = false
var _reduced_motion: bool = false
var _clock: float = 0.0
var _camera_focus := Vector3.ZERO
var _camera_size: float = 32.0
var _camera_snap: bool = true
var _has_view: bool = false
var _last_attached: int = -1
var _last_delivered: Array = []
var _last_collected: Array = []
var _last_animation: StringName = &""
var _last_player := Vector2.ZERO
var _scene_models: int = 0
var _scene_meshes: int = 0
var _route_bounds: Rect2 = Rect2()
var _visible_roof_data: Array[Dictionary] = []
var _visible_anchor_data: Array[Dictionary] = []
var _visible_pickup_data: Array[Dictionary] = []
var _visible_wind_data: Array[Dictionary] = []
var _window_page: int = 0
var _source_roof_count: int = 0


func build(course: Dictionary, focus_roof: int = 0) -> void:
	_course = course
	_district = clampi(int(course.get("district", 0)), 0, 5)
	_palette = PALETTES[_district]
	_select_geometry(focus_roof)
	if is_instance_valid(_scene):
		remove_child(_scene)
		_scene.queue_free()
	_scene = Node3D.new()
	_scene.name = "RouteDiorama"
	add_child(_scene)
	_anchors.clear()
	_roofs.clear()
	_pickups.clear()
	_clouds.clear()
	_flags.clear()
	_particles.clear()
	_wind_marks.clear()
	_materials.clear()
	_hero_animation = null
	_last_animation = &""
	_scene_models = 0
	_scene_meshes = 0
	_clock = 0.0
	_camera_snap = true
	_has_view = false
	_last_attached = -1
	_last_delivered = []
	_last_collected = []
	_build_environment()
	_measure_course()
	_build_skyline()
	for item: Dictionary in _visible_roof_data:
		_build_roof(item)
	for item: Dictionary in _visible_anchor_data:
		_build_anchor(item)
	for item: Dictionary in _visible_pickup_data:
		_build_pickup(item)
	_build_wind()
	_build_courier()
	_rope = _segment(_scene, Vector3.ZERO, Vector3.UP, 0.057, INK)
	_rope.name = "AuthoritativeAttachedRope"
	_rope_thread = _segment(_scene, Vector3.ZERO, Vector3.UP, 0.026, GOLD)
	_rope.visible = false
	_rope_thread.visible = false
	var start: Vector2 = course.get("start", Vector2(0.0, 3.0))
	_last_player = start
	_hero.position = Vector3(start.x, start.y - 0.45, 0.25)
	_frame_camera(start, -1, -1, [], [], 0.0)


func _select_geometry(focus_roof: int) -> void:
	# Retain the complete authoritative course. Only presentation is windowed.
	_visible_roof_data.clear()
	_visible_anchor_data.clear()
	_visible_pickup_data.clear()
	_visible_wind_data.clear()
	var all_roofs: Array = _course.get("roofs", [])
	_source_roof_count = all_roofs.size()
	var first: int = 0
	var last: int = all_roofs.size() - 1
	_window_page = 0
	if str(_course.get("mode", "campaign")) == "endless":
		_window_page = maxi(0, focus_roof) / ENDLESS_PAGE_SIZE
		var page_start: int = _window_page * ENDLESS_PAGE_SIZE
		first = maxi(0, page_start - ENDLESS_ROOFS_BEHIND)
		last = mini(last, page_start + ENDLESS_PAGE_LAST_OFFSET)
	for index in range(first, last + 1):
		_visible_roof_data.append(all_roofs[index])
	for anchor: Dictionary in _course.get("anchors", []):
		var id: int = int(anchor.id)
		if id >= maxi(0, first - 1) and id < last:
			_visible_anchor_data.append(anchor)
	if _visible_roof_data.is_empty():
		return
	var left: float = float(_visible_roof_data.front().x) - float(_visible_roof_data.front().width) * 0.5 - 3.0
	var right: float = float(_visible_roof_data.back().x) + float(_visible_roof_data.back().width) * 0.5 + 3.0
	for pickup: Dictionary in _course.get("pickups", []):
		var p: Vector2 = pickup.position
		if p.x >= left and p.x <= right:
			_visible_pickup_data.append(pickup)
	for zone: Dictionary in _course.get("wind", []):
		if float(zone.get("to", 0)) >= left and float(zone.get("from", 0)) <= right:
			_visible_wind_data.append(zone)


func _rebuild_window(focus_roof: int) -> void:
	# Chunk transitions happen at actual checkpoints. Preserve camera continuity,
	# ambient phase and the previous event counters through bounded reconstruction.
	var clock_before: float = _clock
	var focus_before: Vector3 = _camera_focus
	var size_before: float = _camera_size
	var had_view: bool = _has_view
	var attached_before: int = _last_attached
	var delivered_before: Array = _last_delivered
	var collected_before: Array = _last_collected
	build(_course, focus_roof)
	_clock = clock_before
	_camera_focus = focus_before
	_camera_size = size_before
	_camera_snap = not had_view
	_has_view = had_view
	_last_attached = attached_before
	_last_delivered = delivered_before
	_last_collected = collected_before


func set_playfield(rect: Rect2) -> void:
	if _playfield != rect:
		_camera_snap = true
	_playfield = rect


func set_reduced_motion(enabled: bool) -> void:
	_reduced_motion = enabled


func set_frozen(enabled: bool) -> void:
	_frozen = enabled
	if is_instance_valid(_hero_animation):
		_hero_animation.speed_scale = 0.0 if enabled else 1.0


func reset_feedback() -> void:
	for item: Dictionary in _particles:
		if is_instance_valid(item.node):
			item.node.queue_free()
	_particles.clear()
	_last_attached = -1
	_has_view = false


func sync(view: Dictionary, delta: float) -> void:
	if not is_instance_valid(_scene) or view.is_empty():
		return
	# Endless appends real geometry to the same course. Retire visual pages,
	# while retaining the full course and all persistent gameplay history.
	var checkpoint: int = int(view.get("checkpoint_roof", view.get("roof_id", 0)))
	var page: int = maxi(0, checkpoint) / ENDLESS_PAGE_SIZE
	var page_changed: bool = str(_course.get("mode", "campaign")) == "endless" and page != _window_page
	if _course.get("roofs", []).size() != _source_roof_count or page_changed:
		_rebuild_window(checkpoint)
	var step: float = 0.0 if _frozen else clampf(delta, 0.0, 0.08)
	_clock += step
	var position_2d: Vector2 = view.get("position", _last_player)
	var velocity: Vector2 = view.get("velocity", Vector2.ZERO)
	var attached: int = int(view.get("current_anchor", -1))
	var next_anchor: int = int(view.get("next_anchor", -1))
	var delivered: Array = view.get("delivered", [])
	var collected: Array = view.get("collected", [])
	var positions: Array = view.get("anchor_positions", [])
	var status: String = str(view.get("status", "playing"))
	var grounded: bool = bool(view.get("grounded", false))
	var radius: float = float(view.get("radius", 0.45))
	_hero.position = Vector3(position_2d.x, position_2d.y - radius, 0.25)
	_hero_art.rotation.z = 0.0 if grounded or _reduced_motion else clampf(-velocity.x * 0.011, -0.21, 0.21)
	_hero_art.rotation.y = 0.92 if velocity.x >= -0.5 else -0.92
	_scarf.rotation.z = 0.0 if _reduced_motion else sin(_clock * 8.0) * 0.12
	_update_animation(attached, grounded, velocity, status)
	for key: Variant in _anchors:
		var id: int = int(key)
		var anchor: Dictionary = _anchors[id]
		var point: Vector2 = anchor.base
		if id >= 0 and id < positions.size():
			point = positions[id]
		anchor.node.position = Vector3(point.x, point.y, 0.28)
		var target: bool = id == next_anchor or id == attached
		anchor.outer.material_override = _material(GOLD if target else Color("567682"), true)
		anchor.inner.material_override = _material(CREAM if id == attached else MINT if target else Color("adc6c7"), true)
		var pulse: float = 1.0 + (sin(_clock * 3.4) * 0.07 if target and not _reduced_motion else 0.0)
		anchor.outer.scale = Vector3.ONE * pulse
		anchor.label.visible = target and status == "playing"
		anchor.label.text = "LIFT" if id == attached else "HOLD"
		_segment_to(anchor.chain, anchor.mount, Vector3(point.x, point.y + 0.23, -0.13))
	_rope.visible = attached >= 0 and _anchors.has(attached)
	_rope_thread.visible = _rope.visible
	if _rope.visible:
		var hand := Vector3(position_2d.x, position_2d.y + 0.23, 0.52)
		var hook: Vector3 = _anchors[attached].node.position + Vector3(0, 0, 0.22)
		_segment_to(_rope, hand, hook)
		_segment_to(_rope_thread, hand + Vector3(0, 0, 0.035), hook + Vector3(0, 0, 0.035))
		if _has_view and attached != _last_attached:
			_burst(hook, GOLD, 7, 0.85)
	_update_roofs(position_2d, delivered, status)
	for key: Variant in _pickups:
		var id: int = int(key)
		var token: Dictionary = _pickups[id]
		token.node.visible = not collected.has(id)
		var point: Vector2 = token.base
		token.node.position.y = point.y + (sin(_clock * 2.4 + id) * 0.08 if not _reduced_motion else 0.0)
		if _has_view and collected.has(id) and not _last_collected.has(id):
			_burst(Vector3(point.x, point.y, 0.45), GOLD, 6, 0.9)
	_update_ambient(step)
	_update_particles(step)
	_update_shadow(position_2d, radius)
	_frame_camera(position_2d, attached, next_anchor, delivered, positions, step)
	_last_attached = attached
	_last_delivered = delivered.duplicate()
	_last_collected = collected.duplicate()
	_last_player = position_2d
	_has_view = true


func world_to_screen(point: Vector2) -> Vector2:
	if not is_instance_valid(_camera):
		return Vector2.ZERO
	return _camera.unproject_position(Vector3(point.x, point.y, 0.25))


func screen_player() -> Vector2:
	return world_to_screen(_last_player)


func debug_metrics() -> Dictionary:
	var actual_anchors: Dictionary = {}
	for key: Variant in _anchors:
		var p: Vector3 = _anchors[key].node.position
		actual_anchors[key] = Vector2(p.x, p.y)
	var animation_position: float = _hero_animation.current_animation_position if is_instance_valid(_hero_animation) else -1.0
	var animation_speed: float = _hero_animation.speed_scale if is_instance_valid(_hero_animation) else -1.0
	var cloud_sample: Vector3 = _clouds[0].node.position if not _clouds.is_empty() else Vector3.ZERO
	var flag_sample: Vector3 = _flags[0].node.rotation if not _flags.is_empty() else Vector3.ZERO
	return {"district": _district, "roofs": _roofs.size(), "anchors": _anchors.size(), "pickups": _pickups.size(), "source_roofs": _course.get("roofs", []).size(), "source_anchors": _course.get("anchors", []).size(), "source_pickups": _course.get("pickups", []).size(), "visible_roof_ids": _roofs.keys(), "visible_anchor_ids": _anchors.keys(), "window_page": _window_page, "models": _scene_models, "meshes": _scene_meshes, "camera_size": _camera_size, "camera_focus": _camera_focus, "course_bounds": _route_bounds, "particles": _particles.size(), "frozen": _frozen, "playfield": _playfield, "clock": _clock, "animation_position": animation_position, "animation_speed": animation_speed, "anchor_positions": actual_anchors, "reduced_motion": _reduced_motion, "cloud_sample": cloud_sample, "flag_sample": flag_sample, "courier_tilt": _hero_art.rotation.z if is_instance_valid(_hero_art) else 0.0}


func _build_environment() -> void:
	_environment = WorldEnvironment.new()
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = _palette.sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("b6cbd4") if _district != 4 else Color("9faacb")
	environment.ambient_light_energy = 0.78 if _district != 4 else 0.64
	environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	_environment.environment = environment
	_scene.add_child(_environment)
	var sun := DirectionalLight3D.new()
	sun.name = "WarmAfternoonKey"
	sun.rotation_degrees = Vector3(-46.0, -28.0, -12.0)
	sun.light_color = Color("fff0d4") if _district != 4 else Color("c9d9ff")
	sun.light_energy = 1.05 if _district != 4 else 0.72
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 90.0
	sun.shadow_bias = 0.07
	_scene.add_child(sun)
	_camera = Camera3D.new()
	_camera.name = "PlayablePlaneCamera"
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_camera.keep_aspect = Camera3D.KEEP_HEIGHT
	_camera.near = 0.1
	_camera.far = 180.0
	_camera.current = true
	_scene.add_child(_camera)


func _measure_course() -> void:
	var start: Vector2 = _course.get("start", Vector2.ZERO)
	if not _visible_roof_data.is_empty():
		start = Vector2(float(_visible_roof_data.front().x), float(_visible_roof_data.front().height))
	var low := start
	var high := start
	for roof: Dictionary in _visible_roof_data:
		low.x = minf(low.x, float(roof.x) - float(roof.width) * 0.5)
		low.y = minf(low.y, float(roof.height))
		high.x = maxf(high.x, float(roof.x) + float(roof.width) * 0.5)
		high.y = maxf(high.y, float(roof.height))
	for anchor: Dictionary in _visible_anchor_data:
		var p: Vector2 = anchor.position
		high.y = maxf(high.y, p.y + float(anchor.get("amplitude", 0.0)))
	_route_bounds = Rect2(low, high - low)


func _build_skyline() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(_course.get("id", 0))) + _district * 7919
	var mid: float = _route_bounds.get_center().x
	var length: float = maxf(_route_bounds.size.x + 95.0, 150.0)
	var sky := MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = Vector2(length, 95.0)
	sky.mesh = quad
	sky.position = Vector3(mid, 25.0, -60.0)
	var shader := Shader.new()
	shader.code = "shader_type spatial; render_mode unshaded, cull_disabled; uniform vec4 upper:source_color; uniform vec4 lower:source_color; void fragment(){ALBEDO=mix(upper.rgb,lower.rgb,smoothstep(0.05,0.95,UV.y));}"
	var sky_material := ShaderMaterial.new()
	sky_material.shader = shader
	sky_material.set_shader_parameter("upper", _palette.sky)
	sky_material.set_shader_parameter("lower", _palette.horizon)
	sky.material_override = sky_material
	_scene.add_child(sky)
	# Two separated skyline layers create parallax without obscuring the play plane.
	var count: int = mini(48, maxi(15, int(length / 6.5)))
	for index in range(count):
		var x: float = _route_bounds.position.x - 33.0 + index * 6.8
		var height: float = rng.randf_range(6.0, 15.0) + (_district * 0.6)
		var source: String = "commercial/" + BACKGROUND_MODELS[index % BACKGROUND_MODELS.size()] + ".glb"
		if _district == 3:
			source = "industrial/" + ["building-a", "building-e", "building-h", "building-n", "building-r"][index % 5] + ".glb"
		elif _district == 5:
			source = "commercial/building-skyscraper-" + ["a", "b", "c", "d", "e"][index % 5] + ".glb"
		var building: Node3D = _model(source, _scene, Vector3(x, -7.0, -28.0 - rng.randf_range(0.0, 6.0)), Vector3(rng.randf_range(4.0, 6.5), height, 4.0))
		_tint_silhouette(building, Color(_palette.far).lerp(Color(_palette.sky), 0.16 + (index % 3) * 0.06))
	for index in range(mini(22, maxi(8, int(length / 12.0)))):
		var x: float = _route_bounds.position.x - 20.0 + index * 12.5
		var source: String = "suburban/building-type-" + ["a", "c", "f", "j", "n"][index % 5] + ".glb"
		var middle: Node3D = _model(source, _scene, Vector3(x, -4.8, -13.5), Vector3(6.5, rng.randf_range(3.5, 7.5), 5.0))
		_tint_silhouette(middle, Color(_palette.far).lerp(Color(_palette.wall), 0.3))
		_model("nature/tree_default.glb", _scene, Vector3(x + 3.0, -4.8, -11.7), Vector3(2.0, 3.7, 2.0))
	_box(_scene, Vector3(mid, -5.3, -10.5), Vector3(length, 0.45, 16), Color(_palette.trim).lightened(0.05))
	if _district == 1:
		_box(_scene, Vector3(mid, -5.04, -8.5), Vector3(length, 0.1, 5.0), Color("77bbca"), true)
		for index in range(10):
			_box(_scene, Vector3(_route_bounds.position.x + index * 12.0, -4.97, -8.0), Vector3(5.0, 0.025, 0.12), Color("c2e2df"), true)
	for index in range(12):
		var cloud := Node3D.new()
		_scene.add_child(cloud)
		var origin := Vector3(_route_bounds.position.x - 25.0 + index * length / 11.0, rng.randf_range(17.0, 29.0), -39.0 - index % 3)
		cloud.position = origin
		var cloud_color: Color = Color(_palette.horizon).lerp(Color.WHITE, 0.58)
		if _district == 4:
			cloud_color = Color("9d95aa")
		for lobe in range(4):
			_sphere(cloud, Vector3((lobe - 1.5) * 1.2, sin(lobe * 1.5) * 0.35, 0), Vector3(1.8, 0.7 + (lobe % 2) * 0.3, 0.6), cloud_color, true)
		_clouds.append({"node": cloud, "origin": origin, "phase": index * 0.7})
	# A small celestial accent is background geometry, never a gameplay target.
	_sphere(_scene, Vector3(_route_bounds.position.x + 20.0, 31.0, -55.0), Vector3(4.5, 4.5, 1.0), Color("f6d9ac") if _district != 4 else Color("f6e1bc"), true)


func _build_roof(roof: Dictionary) -> void:
	var id: int = int(roof.id)
	var x: float = float(roof.x)
	var top: float = float(roof.height)
	var width: float = float(roof.width)
	var base_y: float = -4.6
	var building_height: float = top - base_y
	var source: String = "modular/building-sample-" + ["house-a", "house-b", "house-c", "tower-a", "tower-b", "tower-c"][id % 6] + ".glb"
	if _district == 3:
		source = "industrial/" + ["building-a", "building-e", "building-h", "building-n", "building-r"][id % 5] + ".glb"
	elif _district == 5:
		source = "commercial/building-skyscraper-" + ["a", "b", "c", "d", "e"][id % 5] + ".glb"
	_model(source, _scene, Vector3(x, base_y, -1.85), Vector3(width * 0.96, building_height - 0.08, 4.0))
	_box(_scene, Vector3(x, top - 0.12, -1.6), Vector3(width + 0.16, 0.24, 4.55), _palette.roof)
	_box(_scene, Vector3(x, top + 0.025, -1.6), Vector3(width, 0.075, 4.35), Color(_palette.wall).darkened(0.12))
	# The front roof edge is exactly the simulation's landing interval.
	_box(_scene, Vector3(x, top - 0.08, 0.67), Vector3(width, 0.18, 0.13), _palette.trim)
	_box(_scene, Vector3(x, top + 0.21, -3.75), Vector3(width, 0.42, 0.15), _palette.roof)
	var dressing_x: float = x - width * 0.31
	if _district == 2:
		_model("nature/tree_default.glb", _scene, Vector3(dressing_x, top + 0.06, -2.5), Vector3(1.25, 2.5, 1.25))
		_model("furniture/pottedPlant.glb", _scene, Vector3(x + width * 0.33, top + 0.06, -1.9), Vector3(0.8, 1.4, 0.8))
	elif _district == 3:
		_model("industrial/chimney-basic.glb", _scene, Vector3(dressing_x, top + 0.06, -2.8), Vector3(0.8, 2.2, 0.8))
		_model("industrial/solar-panel-landscape.glb", _scene, Vector3(x + width * 0.24, top + 0.06, -2.9), Vector3(1.4, 0.6, 1.2))
	elif _district == 5:
		_model("industrial/windmill.glb", _scene, Vector3(dressing_x, top + 0.06, -3.0), Vector3(1.3, 3.2, 1.0))
	else:
		_model("modular/detail-ac-a.glb", _scene, Vector3(dressing_x, top + 0.06, -2.8), Vector3(1.1, 0.75, 0.9))
		_model("suburban/planter.glb", _scene, Vector3(x + width * 0.31, top + 0.06, -2.4), Vector3(1.0, 0.6, 0.8))
		_model("nature/plant_bush.glb", _scene, Vector3(x + width * 0.31, top + 0.45, -2.4), Vector3(0.9, 0.65, 0.75))
	var flag_root := Node3D.new()
	flag_root.position = Vector3(x + width * 0.4, top + 0.15, -3.0)
	_scene.add_child(flag_root)
	_cylinder(flag_root, Vector3(0, 0.95, 0), 0.035, 1.9, _palette.trim)
	var flag: MeshInstance3D = _box(flag_root, Vector3(0.32, 1.65, 0), Vector3(0.65, 0.35, 0.035), _palette.accent, true)
	_flags.append({"node": flag, "phase": id * 0.8})
	var pad: MeshInstance3D = _box(_scene, Vector3(x, top + 0.08, 0.03), Vector3(minf(width * 0.65, 3.4), 0.11, 1.1), INK)
	var pad_light: MeshInstance3D = _box(_scene, Vector3(x, top + 0.15, 0.12), Vector3(minf(width * 0.59, 3.0), 0.045, 0.82), MINT, true)
	var beacon := Node3D.new()
	beacon.position = Vector3(x, top + 1.3, -0.3)
	_scene.add_child(beacon)
	_envelope(beacon, Vector3.ZERO, 1.0)
	var label: Label3D = _label(_scene, "DROP", Vector3(x, top + 2.12, -0.25), MINT, 54)
	var parcel: Node3D = _model("furniture/cardboardBoxClosed.glb", _scene, Vector3(x - 0.8, top + 0.17, -0.45), Vector3(0.5, 0.5, 0.5))
	parcel.visible = false
	var windows: Array[MeshInstance3D] = []
	for column in range(3):
		var window: MeshInstance3D = _box(_scene, Vector3(x + (column - 1) * width * 0.24, top - 1.15, 0.22), Vector3(width * 0.12, 0.48, 0.035), Color("485f6a"), true)
		windows.append(window)
	var delivery: bool = bool(roof.get("delivery", false))
	pad.visible = delivery
	pad_light.visible = delivery
	beacon.visible = delivery
	label.visible = delivery
	_roofs[id] = {"data": roof, "pad": pad, "light": pad_light, "beacon": beacon, "label": label, "parcel": parcel, "windows": windows}
	if id == 0:
		_label(_scene, "SKYLATCH POST", Vector3(x, top - 1.95, 0.35), CREAM, 37)
	if _district == 4:
		for lamp_index in range(3):
			var lx: float = x + (lamp_index - 1) * 1.2
			_segment(_scene, Vector3(lx, top + 1.7, -2.6), Vector3(lx, top + 1.2, -2.6), 0.02, INK)
			_sphere(_scene, Vector3(lx, top + 1.15, -2.6), Vector3(0.3, 0.38, 0.3), Color("ffd092"), true)


func _build_anchor(anchor: Dictionary) -> void:
	var id: int = int(anchor.id)
	var point: Vector2 = anchor.position
	var node := Node3D.new()
	node.name = "Anchor_%d" % id
	node.position = Vector3(point.x, point.y, 0.28)
	_scene.add_child(node)
	var outer: MeshInstance3D = _ring(node, 0.42, 0.54, INK)
	var inner: MeshInstance3D = _ring(node, 0.23, 0.34, MINT)
	inner.position.z = 0.06
	_sphere(node, Vector3(0, 0, 0.08), Vector3(0.22, 0.22, 0.13), CREAM, true)
	var label: Label3D = _label(node, "HOLD", Vector3(0.0, 0.91, 0.0), CREAM, 48)
	label.visible = false
	var closest: Dictionary = {}
	var distance: float = INF
	for roof: Dictionary in _visible_roof_data:
		var d: float = absf(float(roof.x) - point.x)
		if d < distance:
			distance = d
			closest = roof
	var mount := Vector3(point.x, point.y + float(anchor.get("amplitude", 0.0)) + 1.4, -0.13)
	if not closest.is_empty():
		var mast_x: float = float(closest.x) + signf(point.x - float(closest.x)) * float(closest.width) * 0.32
		var mast_base := Vector3(mast_x, float(closest.height) + 0.2, -2.1)
		var mast_top := Vector3(mast_x, mount.y, -2.1)
		_segment(_scene, mast_base, mast_top, 0.095, _palette.trim)
		_segment(_scene, mast_top, mount, 0.085, _palette.trim)
		_segment(_scene, mast_top + Vector3(0, -1.7, 0), mount, 0.045, Color(_palette.trim).lightened(0.2))
		_sphere(_scene, mount, Vector3(0.19, 0.19, 0.19), _palette.accent, true)
	var chain: MeshInstance3D = _segment(_scene, mount, Vector3(point.x, point.y + 0.23, -0.13), 0.025, Color(_palette.trim).lightened(0.1))
	_anchors[id] = {"node": node, "base": point, "outer": outer, "inner": inner, "label": label, "chain": chain, "mount": mount}


func _build_pickup(pickup: Dictionary) -> void:
	var point: Vector2 = pickup.position
	var node := Node3D.new()
	node.position = Vector3(point.x, point.y, 0.6)
	_scene.add_child(node)
	_envelope(node, Vector3.ZERO, 0.61)
	_pickups[int(pickup.id)] = {"node": node, "base": point}


func _build_wind() -> void:
	for zone: Dictionary in _visible_wind_data:
		var from: float = float(zone.get("from", 0))
		var to: float = float(zone.get("to", from + 4))
		var direction: float = signf(float(zone.get("force", 0)))
		for index in range(3):
			var line: MeshInstance3D = _box(_scene, Vector3(lerpf(from, to, 0.25 + index * 0.2), 6.5 + index * 1.2, -0.75), Vector3(1.2, 0.035, 0.025), Color("d1ece7"), true)
			_wind_marks.append({"node": line, "origin": line.position, "direction": direction, "phase": index * 1.3})


func _build_courier() -> void:
	_hero = Node3D.new()
	_hero.name = "CourierAtSimulationPosition"
	_scene.add_child(_hero)
	_hero_art = Node3D.new()
	_hero.add_child(_hero_art)
	var model: Node3D = _model("characters/character-female-a.glb", _hero_art, Vector3.ZERO, Vector3(0, 1.35, 0), true)
	var animations: Array[Node] = model.find_children("*", "AnimationPlayer", true, false)
	if not animations.is_empty():
		_hero_animation = animations[0] as AnimationPlayer
		_hero_animation.play(&"idle")
		_last_animation = &"idle"
	var satchel: Node3D = _model("furniture/cardboardBoxClosed.glb", _hero_art, Vector3(-0.27, 0.45, -0.23), Vector3(0.48, 0.48, 0.34))
	satchel.rotation.z = -0.12
	_scarf = Node3D.new()
	_scarf.position = Vector3(0, 0.94, -0.05)
	_hero_art.add_child(_scarf)
	_box(_scarf, Vector3(-0.32, 0.0, -0.05), Vector3(0.65, 0.12, 0.17), Color("d85f4b"))
	_hero_shadow = _box(_scene, Vector3.ZERO, Vector3(0.9, 0.025, 0.42), Color(0.1, 0.22, 0.25, 0.28), true)
	_hero_shadow.name = "LandingRoofShadow"


func _update_animation(attached: int, grounded: bool, velocity: Vector2, status: String) -> void:
	if not is_instance_valid(_hero_animation):
		return
	var wanted: StringName = &"holding-both" if attached >= 0 else &"idle" if grounded else &"jump" if velocity.y > 0 else &"fall"
	if status == "won" or status == "banked":
		wanted = &"emote-yes"
	elif status == "failed":
		wanted = &"sit"
	if wanted != _last_animation and _hero_animation.has_animation(wanted):
		_hero_animation.play(wanted, 0.12)
		_last_animation = wanted
	_hero_animation.speed_scale = 0.0 if _frozen else 1.0


func _update_roofs(player: Vector2, delivered: Array, status: String) -> void:
	var next_id: int = -1
	for roof: Dictionary in _visible_roof_data:
		if bool(roof.get("delivery", false)) and not delivered.has(int(roof.id)):
			next_id = int(roof.id)
			break
	for key: Variant in _roofs:
		var id: int = int(key)
		var roof: Dictionary = _roofs[id]
		var done: bool = delivered.has(id)
		var delivery: bool = bool(roof.data.get("delivery", false))
		var next: bool = id == next_id and status == "playing"
		roof.light.material_override = _material(MINT if done or next else Color("6e9293"), true)
		roof.beacon.visible = delivery and not done
		roof.label.visible = delivery and (done or next)
		roof.label.text = "DELIVERED" if done else "DROP HERE"
		roof.label.modulate = CREAM if done else MINT
		roof.label.font_size = 42 if done else 54
		roof.parcel.visible = done
		for window: MeshInstance3D in roof.windows:
			window.material_override = _material(Color("ffda8f") if done or _district == 4 else Color("4d6570"), true)
		if next and not _reduced_motion:
			roof.beacon.position.y = float(roof.data.height) + 1.3 + sin(_clock * 2.6) * 0.10
		if _has_view and done and not _last_delivered.has(id):
			_burst(Vector3(float(roof.data.x), float(roof.data.height) + 0.65, 0.7), MINT, 18, 1.5)
			_burst(Vector3(player.x, player.y, 0.8), GOLD, 6, 1.0)


func _update_shadow(player: Vector2, radius: float) -> void:
	_hero_shadow.visible = false
	for roof: Dictionary in _visible_roof_data:
		if absf(player.x - float(roof.x)) <= float(roof.width) * 0.5 and player.y >= float(roof.height):
			var altitude: float = maxf(0.0, player.y - radius - float(roof.height))
			_hero_shadow.visible = altitude < 9.0
			_hero_shadow.position = Vector3(player.x, float(roof.height) + 0.18, 0.2)
			_hero_shadow.scale = Vector3.ONE * clampf(1.0 - altitude * 0.06, 0.45, 1.0)
			return


func _frame_camera(player: Vector2, attached: int, next: int, delivered: Array, positions: Array, delta: float) -> void:
	var lower := player - Vector2(2.1, 2.4)
	var upper := player + Vector2(2.3, 2.5)
	var target_anchor: int = attached if attached >= 0 else next
	if _anchors.has(target_anchor):
		var point: Vector2 = _anchors[target_anchor].base
		if target_anchor < positions.size():
			point = positions[target_anchor]
		lower.x = minf(lower.x, point.x - 1.7)
		upper.x = maxf(upper.x, point.x + 1.9)
		upper.y = maxf(upper.y, point.y + 2.5)
	for roof: Dictionary in _visible_roof_data:
		if bool(roof.get("delivery", false)) and not delivered.has(int(roof.id)) and float(roof.x) >= player.x - float(roof.width):
			lower.y = minf(lower.y, float(roof.height) - 1.2)
			upper.x = maxf(upper.x, float(roof.x) + float(roof.width) * 0.55)
			break
	var viewport_size: Vector2 = get_viewport().get_visible_rect().size
	if viewport_size.x < 1.0 or viewport_size.y < 1.0:
		viewport_size = Vector2(540, 960)
	var field: Rect2 = _playfield
	if field.size.x < 1.0 or field.size.y < 1.0:
		field = Rect2(0, viewport_size.y * 0.157, viewport_size.x, viewport_size.y * 0.703)
	var aspect: float = viewport_size.x / viewport_size.y
	var width_need: float = (upper.x - lower.x) * viewport_size.x / maxf(1.0, field.size.x * 0.92)
	var height_need: float = (upper.y - lower.y) * viewport_size.y / maxf(1.0, field.size.y * 0.91)
	var wanted_size: float = maxf(22.0, maxf(width_need / aspect, height_need))
	wanted_size = minf(wanted_size, 72.0)
	var center: Vector2 = (lower + upper) * 0.5
	var offset: Vector2 = field.get_center() - viewport_size * 0.5
	var target := Vector3(center.x - offset.x / viewport_size.y * wanted_size, center.y + offset.y / viewport_size.y * wanted_size, 0.0)
	if _camera_snap or not _has_view:
		_camera_focus = target
		_camera_size = wanted_size
		_camera_snap = false
	elif delta > 0:
		var blend: float = 1.0 - exp(-delta * 4.0)
		_camera_focus = _camera_focus.lerp(target, blend)
		_camera_size = lerpf(_camera_size, wanted_size, blend)
	_camera.size = _camera_size
	_camera.position = _camera_focus + Vector3(0.0, 5.2, 30.0)
	_camera.look_at(_camera_focus, Vector3.UP)


func _update_ambient(delta: float) -> void:
	if delta <= 0.0 or _reduced_motion:
		return
	for cloud: Dictionary in _clouds:
		cloud.node.position.x = cloud.origin.x + sin(_clock * 0.08 + cloud.phase) * 1.8
	for flag: Dictionary in _flags:
		flag.node.rotation.y = sin(_clock * 3.2 + flag.phase) * 0.18
	for wind: Dictionary in _wind_marks:
		wind.node.position.x = wind.origin.x + sin(_clock * 1.6 + wind.phase) * 0.65 * wind.direction


func _burst(point: Vector3, color: Color, amount: int, strength: float) -> void:
	if _frozen or _reduced_motion:
		return
	var count: int = mini(amount, 64 - _particles.size())
	for index in range(count):
		var angle: float = float(index) / maxf(1, count) * TAU + _clock
		var velocity := Vector3(cos(angle) * strength * 1.8, 1.4 + sin(angle) * strength, 0.2)
		var node := Sprite3D.new()
		node.texture = STAR_TEXTURE if index % 3 == 0 else SPARK_TEXTURE
		node.pixel_size = 0.005 if index % 3 == 0 else 0.0008
		node.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		node.no_depth_test = false
		node.modulate = color
		node.position = point
		_scene.add_child(node)
		_particles.append({"node": node, "velocity": velocity, "age": 0.0, "life": 0.65 + (index % 3) * 0.12, "color": color})


func _update_particles(delta: float) -> void:
	for index in range(_particles.size() - 1, -1, -1):
		var particle: Dictionary = _particles[index]
		particle.age += delta
		if particle.age >= particle.life:
			particle.node.queue_free()
			_particles.remove_at(index)
			continue
		particle.velocity.y -= delta * 3.0
		particle.node.position += particle.velocity * delta
		var c: Color = particle.color
		c.a = 1.0 - float(particle.age) / float(particle.life)
		particle.node.modulate = c


func _envelope(parent: Node3D, origin: Vector3, size: float) -> void:
	_box(parent, origin, Vector3(0.83, 0.59, 0.07) * size, INK, true)
	_box(parent, origin + Vector3(0, 0, 0.05 * size), Vector3(0.72, 0.48, 0.035) * size, CREAM, true)
	_segment(parent, origin + Vector3(-0.35, 0.2, 0.08) * size, origin + Vector3(0, -0.03, 0.08) * size, 0.018 * size, _palette.trim)
	_segment(parent, origin + Vector3(0.35, 0.2, 0.08) * size, origin + Vector3(0, -0.03, 0.08) * size, 0.018 * size, _palette.trim)
	_box(parent, origin + Vector3(0.23, 0.11, 0.10) * size, Vector3(0.13, 0.14, 0.025) * size, GOLD, true)


func _label(parent: Node3D, text: String, location: Vector3, color: Color, size: int) -> Label3D:
	var node := Label3D.new()
	node.text = text
	node.position = location
	node.font_size = size
	node.pixel_size = 0.011
	node.outline_size = 10
	node.outline_modulate = INK
	node.modulate = color
	node.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	node.no_depth_test = false
	parent.add_child(node)
	return node


func _material(color: Color, unshaded: bool = false) -> StandardMaterial3D:
	var key: String = color.to_html() + str(unshaded)
	if _materials.has(key):
		return _materials[key]
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.86
	if unshaded:
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	if color.a < 0.999:
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_materials[key] = material
	return material


func _box(parent: Node3D, location: Vector3, dimensions: Vector3, color: Color, unshaded: bool = false) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = dimensions
	node.mesh = mesh
	node.position = location
	node.material_override = _material(color, unshaded)
	parent.add_child(node)
	_scene_meshes += 1
	return node


func _sphere(parent: Node3D, location: Vector3, dimensions: Vector3, color: Color, unshaded: bool = false) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var mesh := SphereMesh.new()
	mesh.radius = 0.5
	mesh.height = 1.0
	mesh.radial_segments = 12
	mesh.rings = 6
	node.mesh = mesh
	node.position = location
	node.scale = dimensions
	node.material_override = _material(color, unshaded)
	parent.add_child(node)
	_scene_meshes += 1
	return node


func _cylinder(parent: Node3D, location: Vector3, radius: float, height: float, color: Color) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = 8
	node.mesh = mesh
	node.position = location
	node.material_override = _material(color)
	parent.add_child(node)
	_scene_meshes += 1
	return node


func _ring(parent: Node3D, inner: float, outer: float, color: Color) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var mesh := TorusMesh.new()
	mesh.inner_radius = inner
	mesh.outer_radius = outer
	mesh.rings = 16
	mesh.ring_segments = 8
	node.mesh = mesh
	node.rotation.x = PI * 0.5
	node.material_override = _material(color, true)
	parent.add_child(node)
	_scene_meshes += 1
	return node


func _segment(parent: Node3D, from: Vector3, to: Vector3, radius: float, color: Color) -> MeshInstance3D:
	var node: MeshInstance3D = _cylinder(parent, Vector3.ZERO, radius, 1.0, color)
	_segment_to(node, from, to)
	return node


func _segment_to(node: Node3D, from: Vector3, to: Vector3) -> void:
	var vector: Vector3 = to - from
	var length: float = maxf(vector.length(), 0.001)
	node.position = (from + to) * 0.5
	node.quaternion = Quaternion(Vector3.UP, vector / length)
	node.scale = Vector3(1.0, length, 1.0)


func _model(relative: String, parent: Node3D, location: Vector3, target: Vector3, uniform: bool = false) -> Node3D:
	var path: String = MODEL_ROOT + relative
	if not _model_cache.has(path):
		_model_cache[path] = load(path) as PackedScene
	var packed: PackedScene = _model_cache[path]
	var holder := Node3D.new()
	holder.name = relative.get_file().get_basename()
	holder.position = location
	parent.add_child(holder)
	if packed == null:
		push_error("Required Kenney model could not load: " + relative)
		return holder
	var normalizer := Node3D.new()
	holder.add_child(normalizer)
	var model: Node3D = packed.instantiate() as Node3D
	normalizer.add_child(model)
	var bounds: AABB
	if _model_bounds.has(path):
		bounds = _model_bounds[path]
	else:
		var collected: Array[AABB] = []
		_collect_mesh_bounds(model, Transform3D.IDENTITY, collected)
		if collected.is_empty():
			push_error("Required Kenney model has no mesh: " + relative)
			return holder
		bounds = collected[0]
		for item: AABB in collected:
			bounds = bounds.merge(item)
		_model_bounds[path] = bounds
	var scale_value := Vector3.ONE
	if uniform:
		var factor: float = target.y / maxf(bounds.size.y, 0.001)
		scale_value = Vector3.ONE * factor
	else:
		scale_value = Vector3(target.x / maxf(bounds.size.x, 0.001), target.y / maxf(bounds.size.y, 0.001), target.z / maxf(bounds.size.z, 0.001))
	# Keep the imported root/animation transforms intact inside a sizing parent.
	normalizer.scale = scale_value
	normalizer.position = -Vector3(bounds.get_center().x, bounds.position.y, bounds.get_center().z) * scale_value
	_scene_models += 1
	return holder


func _collect_mesh_bounds(node: Node3D, inherited: Transform3D, output: Array[AABB]) -> void:
	var transform_here: Transform3D = inherited * node.transform
	if node is MeshInstance3D:
		var mesh_node := node as MeshInstance3D
		if mesh_node.mesh != null:
			output.append(transform_here * mesh_node.get_aabb())
	for child: Node in node.get_children():
		if child is Node3D:
			_collect_mesh_bounds(child as Node3D, transform_here, output)


func _tint_silhouette(node: Node3D, color: Color) -> void:
	for child: Node in node.find_children("*", "MeshInstance3D", true, false):
		var mesh_node := child as MeshInstance3D
		mesh_node.material_override = _material(color, true)
		mesh_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
