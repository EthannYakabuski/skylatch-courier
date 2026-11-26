extends SceneTree
## Renderer/model integration fixtures, not screenshots or native acceptance.
## No profile or genuine save is read or written. Root serializes engine use.

const World = preload("res://game/world.gd")
const Routes = preload("res://game/routes.gd")
const Run = preload("res://game/run.gd")

var checks: int = 0
var failures: Array[String] = []
var viewport: SubViewport
var world: Node3D


func _initialize() -> void:
	call_deferred("_run")


func check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures.append(message)
		push_error("WORLD: " + message)


func _run() -> void:
	viewport = SubViewport.new()
	viewport.name = "IsolatedWorldFixture"
	viewport.own_world_3d = true
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(viewport)
	world = World.new()
	viewport.add_child(world)
	for dimensions: Vector2i in [Vector2i(540, 960), Vector2i(600, 960), Vector2i(800, 1280)]:
		viewport.size = dimensions
		await process_frame
		var field := Rect2(0, 150, dimensions.x, dimensions.y - 280)
		world.set_playfield(field)
		for index: int in [0, 10, 20, 30, 40, 50]:
			var run = Run.new(Routes.get_route(index))
			world.build(run.route)
			world.set_frozen(false)
			world.set_reduced_motion(false)
			world.sync(run.view(), 0.0)
			await process_frame
			var label := "route%d %dx%d" % [index + 1, dimensions.x, dimensions.y]
			var metrics: Dictionary = world.debug_metrics()
			check(int(metrics.district) == index / 10, label + " district")
			check(int(metrics.roofs) == run.route.roofs.size(), label + " real roof count")
			check(int(metrics.anchors) == run.route.anchors.size(), label + " real anchor count")
			check(int(metrics.pickups) == run.route.pickups.size(), label + " real mail count")
			check(int(metrics.models) >= run.route.roofs.size() * 2, label + " populated supplied-model world")
			check(float(metrics.camera_size) >= 22.0 and float(metrics.camera_size) <= 72.0, label + " bounded world visibility")
			_check_projection(run, field, label + " launch")
			# Real held input updates the run. Fitting is checked at a moving view,
			# with zero-delta first-view refresh explicitly exercising save restore.
			for frame in range(45):
				run.tick(1.0 / 60.0, true)
			world.reset_feedback()
			world.sync(run.view(), 0.0)
			_check_projection(run, field, label + " restored mid-swing")
			var view: Dictionary = run.view()
			var actual: Dictionary = world.debug_metrics().anchor_positions
			for anchor_id in range(view.anchor_positions.size()):
				check(actual[anchor_id].is_equal_approx(view.anchor_positions[anchor_id]), label + " moving anchor %d uses actual simulation point" % anchor_id)
			await process_frame
	await _test_frozen()
	await _test_reduced_motion()
	await _test_json_checkpoint_presentation()
	await _test_endless_extension()
	world.queue_free()
	await process_frame
	viewport.queue_free()
	await process_frame
	if failures.is_empty():
		print("WORLD PASS checks=", checks)
	else:
		print("WORLD FAIL checks=", checks, " failures=", failures.size())
	quit(0 if failures.is_empty() else 1)


func _check_projection(run, field: Rect2, label: String) -> void:
	var view: Dictionary = run.view()
	_check_point(view.position, field, label + " courier center")
	_check_point(view.position - Vector2(0, float(view.get("radius", 0.45))), field, label + " courier feet")
	var anchor_id: int = int(view.current_anchor) if int(view.current_anchor) >= 0 else int(view.next_anchor)
	if anchor_id >= 0 and anchor_id < view.anchor_positions.size():
		var point: Vector2 = view.anchor_positions[anchor_id]
		_check_point(point, field, label + " eligible/attached anchor")
		_check_point(point + Vector2(0, 0.91), field, label + " anchor cue")
	var next_roof: Dictionary = {}
	for roof: Dictionary in run.route.roofs:
		if bool(roof.delivery) and not run.delivered.has(int(roof.id)):
			next_roof = roof
			break
	if not next_roof.is_empty():
		var middle := Vector2(float(next_roof.x), float(next_roof.height))
		_check_point(middle, field, label + " next landing center")
		_check_point(middle - Vector2(float(next_roof.width) * 0.5, 0), field, label + " next landing left edge")
		_check_point(middle + Vector2(float(next_roof.width) * 0.5, 0), field, label + " next landing right edge")
		_check_point(middle + Vector2(0, 2.12), field, label + " delivery sign")


func _check_point(point: Vector2, field: Rect2, label: String) -> void:
	var projected: Vector2 = world.world_to_screen(point)
	check(is_finite(projected.x) and is_finite(projected.y), label + " finite projection")
	check(field.grow(1.0).has_point(projected), label + " inside unobscured playfield: " + str(projected) + " in " + str(field))


func _test_frozen() -> void:
	viewport.size = Vector2i(540, 960)
	world.set_playfield(Rect2(0, 150, 540, 680))
	var run = Run.new(Routes.get_route(0))
	world.build(run.route)
	world.set_reduced_motion(false)
	world.set_frozen(false)
	world.sync(run.view(), 0.0)
	for frame in range(36):
		run.tick(1.0 / 60.0, true)
		world.sync(run.view(), 1.0 / 60.0)
	world.set_frozen(true)
	await process_frame
	var before: Dictionary = world.debug_metrics()
	var run_before: Dictionary = run.snapshot()
	for frame in range(4):
		world.sync(run.view(), 0.25)
		await process_frame
	var after: Dictionary = world.debug_metrics()
	check(before.clock == after.clock, "Frozen presentation clock cannot advance")
	check(before.camera_focus == after.camera_focus and before.camera_size == after.camera_size, "Frozen camera cannot advance")
	check(before.cloud_sample == after.cloud_sample and before.flag_sample == after.flag_sample, "Frozen ambient scenery cannot advance")
	check(after.animation_speed == 0.0 and is_equal_approx(float(before.animation_position), float(after.animation_position)), "Imported courier animation freezes through endcards")
	check(before.particles == after.particles, "Frozen particle lifetime cannot advance")
	check(run.snapshot() == run_before, "World sync has no gameplay/reward side effects")
	world.set_frozen(false)
	world.sync(run.view(), 0.04)
	check(float(world.debug_metrics().clock) > float(after.clock), "Explicit unfreeze resumes presentation")
	check(float(world.debug_metrics().animation_speed) > 0.0, "Explicit unfreeze resumes character animation")


func _test_reduced_motion() -> void:
	var run = Run.new(Routes.get_route(50))
	world.build(run.route)
	world.set_frozen(false)
	world.set_reduced_motion(true)
	world.sync(run.view(), 0.0)
	var before: Dictionary = world.debug_metrics()
	for frame in range(60):
		run.tick(1.0 / 60.0, false)
		world.sync(run.view(), 1.0 / 60.0)
	var after: Dictionary = world.debug_metrics()
	check(bool(after.reduced_motion), "Reduced motion preference is active")
	check(before.cloud_sample == after.cloud_sample and before.flag_sample == after.flag_sample, "Reduced motion removes decorative oscillation")
	check(after.courier_tilt == 0.0, "Reduced motion removes cosmetic hero tilt")
	var moving_id: int = -1
	for anchor: Dictionary in run.route.anchors:
		if str(anchor.motion) == "vertical":
			moving_id = int(anchor.id)
			break
	check(moving_id >= 0, "Reduced-motion fixture includes an authored elevator anchor")
	if moving_id >= 0:
		check(not before.anchor_positions[moving_id].is_equal_approx(after.anchor_positions[moving_id]), "Essential elevator movement remains visible")
		check(after.anchor_positions[moving_id].is_equal_approx(run.anchor_position(moving_id)), "Reduced motion preserves authoritative anchor geometry")
	run.tick(1.0 / 60.0, true)
	world.sync(run.view(), 1.0 / 60.0)
	check(int(world.debug_metrics().particles) == 0, "Reduced motion suppresses latch bursts")
	world.set_reduced_motion(false)


func _test_endless_extension() -> void:
	var caller_course: Dictionary = Routes.endless(1729)
	var initial_roofs: int = caller_course.roofs.size()
	var initial_anchors: int = caller_course.anchors.size()
	var run = Run.new(caller_course)
	# The same run-owned Dictionary must be attached, because Run deep-copies input.
	world.build(run.route)
	world.set_frozen(false)
	world.sync(run.view(), 0.0)
	check(int(world.debug_metrics().roofs) == initial_roofs, "Endless starts with the exact run-owned geometry")
	var peak_roofs: int = 0
	var peak_models: int = 0
	var peak_meshes: int = 0
	for stage in range(50):
		var action: Dictionary = _find_delivery_action(run)
		check(not action.is_empty(), "Endless ordinary-input witness found for delivery %d" % (stage + 1))
		if action.is_empty():
			return
		for frame in range(int(action.hold)):
			run.tick(1.0 / 60.0, true)
		for frame in range(int(action.release) + 10):
			run.tick(1.0 / 60.0, false)
		check(run.delivered.size() == stage + 1, "Endless canonical input replay physically delivered %d" % (stage + 1))
		world.sync(run.view(), 1.0 / 60.0)
		var current: Dictionary = world.debug_metrics()
		peak_roofs = maxi(peak_roofs, int(current.roofs))
		peak_models = maxi(peak_models, int(current.models))
		peak_meshes = maxi(peak_meshes, int(current.meshes))
		check(int(current.source_roofs) == run.route.roofs.size(), "Delivery%d renderer stays bound to complete run-owned course" % (stage + 1))
		check(int(current.roofs) <= World.ENDLESS_MAX_VISIBLE_ROOFS, "Delivery%d live rooftop geometry remains bounded" % (stage + 1))
		check(current.visible_roof_ids.has(stage + 1), "Delivery%d current checkpoint remains visible" % (stage + 1))
		check(current.visible_roof_ids.has(maxi(0, stage - 1)), "Delivery%d retains two previous recovery rooftops" % (stage + 1))
		check(current.visible_roof_ids.has(stage + 2), "Delivery%d next landing rooftop remains visible" % (stage + 1))
		check(current.visible_anchor_ids.has(int(run.next_anchor)), "Delivery%d actual eligible anchor remains visible" % (stage + 1))
		check(int(current.particles) <= 64, "Delivery%d feedback remains bounded" % (stage + 1))
		if stage + 1 in [7, 8, 15, 16, 20, 30, 40, 50]:
			world.reset_feedback()
			world.sync(run.view(), 0.0)
			_check_projection(run, Rect2(0, 150, 540, 680), "Endless delivery%d page camera" % (stage + 1))
		# Release retired queued nodes just as a normal app frame does.
		await process_frame
	check(run.route.roofs.size() > initial_roofs, "Actual deliveries extend Endless roofs")
	check(run.route.anchors.size() > initial_anchors, "Actual deliveries extend Endless anchors")
	check(run.delivered.size() == 50 and run.status == "playing", "Fifty ordinary-input deliveries preserve active Endless gameplay")
	check(caller_course.roofs.size() == initial_roofs, "Caller route remains unchanged: renderer must bind the Run copy")
	var metrics: Dictionary = world.debug_metrics()
	check(int(metrics.source_roofs) == run.route.roofs.size(), "Renderer retains full authoritative Endless roof history")
	check(int(metrics.source_anchors) == run.route.anchors.size(), "Renderer retains full authoritative Endless anchor history")
	check(int(metrics.source_pickups) == run.route.pickups.size(), "Renderer retains full authoritative Endless pickup history")
	check(not metrics.visible_roof_ids.has(0) and not metrics.visible_anchor_ids.has(0), "Distant completed geometry is retired from the live scene")
	check(peak_roofs <= World.ENDLESS_MAX_VISIBLE_ROOFS and peak_models <= 200 and peak_meshes <= 900, "Fifty-delivery scene population has finite presentation budgets")
	check(int(metrics.particles) <= 64, "Endless feedback remains bounded")
	world.reset_feedback()
	world.sync(run.view(), 0.0)
	_check_projection(run, Rect2(0, 150, 540, 680), "Endless appended route camera")
	check(float(world.debug_metrics().camera_focus.x) > float(caller_course.roofs[3].x), "Camera follows the actual advanced courier after rebuild")
	print("WORLD ENDLESS deliveries=", run.delivered.size(), " source_roofs=", run.route.roofs.size(), " peak_visible_roofs=", peak_roofs, " peak_models=", peak_models, " peak_primitive_meshes=", peak_meshes, " provenance=model-and-scene-fixture-not-native-performance")
	await process_frame


func _find_delivery_action(run) -> Dictionary:
	var before: Dictionary = run.snapshot()
	var stage: int = run.delivered.size()
	var durations: Array[int] = []
	for seconds: float in [1.15, 1.35, 1.55, 1.75, 1.95, 2.15, 0.95, 0.75, 2.35, 2.55, 2.75]:
		durations.append(int(round(seconds * 60)))
	for frames in range(21, 174, 2):
		if not durations.has(frames):
			durations.append(frames)
	for hold_frames: int in durations:
		var candidate = Run.new(run.route)
		if not candidate.restore(before):
			return {}
		for frame in range(hold_frames):
			candidate.tick(1.0 / 60.0, true)
		var release_frames: int = 0
		while candidate.status == "playing" and (not candidate.grounded or candidate.delivered.size() == stage) and release_frames < 300:
			candidate.tick(1.0 / 60.0, false)
			release_frames += 1
			if candidate.grounded and candidate.delivered.size() == stage:
				break
		if candidate.delivered.size() == stage + 1 and candidate.status == "playing" and candidate.clean >= stage + 1:
			return {"hold": hold_frames, "release": release_frames}
	return {}


func _test_json_checkpoint_presentation() -> void:
	var original = Run.new(Routes.get_route(0))
	for frame in range(81):
		original.tick(1.0 / 60.0, true)
	for frame in range(300):
		original.tick(1.0 / 60.0, false)
		if original.grounded:
			break
	check(original.delivered == [1] and original.collected == [0], "Presentation roundtrip fixture reaches genuine model delivery")
	for failed_checkpoint: bool in [false, true]:
		if failed_checkpoint:
			for frame in range(3600):
				original.tick(1.0 / 60.0, false)
		var restored = Run.new()
		check(restored.restore(JSON.parse_string(JSON.stringify(original.snapshot()))), "Presentation fixture restores actual JSON snapshot")
		if failed_checkpoint:
			check(restored.reset_to_checkpoint(), "Presentation fixture consumes cold checkpoint once")
		world.build(restored.route)
		world.set_frozen(true)
		world.sync(restored.view(), 0.0)
		await process_frame
		var completed: Dictionary = world.get("_roofs")[1]
		var upcoming: Dictionary = world.get("_roofs")[2]
		var pickups: Dictionary = world.get("_pickups")
		check(completed.label.text == "DELIVERED" and completed.label.visible, "JSON-restored completed roof stays labelled DELIVERED")
		check(not completed.beacon.visible and completed.parcel.visible, "JSON-restored completed rooftop shows parcel without delivery beacon")
		check(upcoming.label.text == "DROP HERE" and upcoming.label.visible and upcoming.beacon.visible, "JSON-restored next rooftop remains the visible delivery target")
		check(not pickups[0].node.visible and pickups[2].node.visible, "JSON-restored collected Stamp stays hidden and next Stamp remains visible")
		_check_projection(restored, world.get("_playfield"), "JSON-restored completed checkpoint")
	world.set_frozen(false)
