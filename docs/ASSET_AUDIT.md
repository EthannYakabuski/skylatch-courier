# Skylatch Courier asset audit

The supplied `AllOfKennysAssets` library was inventoried before the concept was chosen: 43 Kenney packs plus the separate mobile-controls pack, 24,675 files, 1,287 GLBs and 498 OGGs. Every pack has a CC0 root license. The selected original files and exact SHA-256 hashes are recorded in `assets/asset_manifest.json`; source names are relative to that supplied library and contain no private machine paths.

The visual design uses a saffron courier against cream/coral rooftops and deep teal structural details. Sunporch Row, Canal Terraces, Garden Heights, Foundry Quarter, Lantern Market and Cloudpost Summit have distinct palettes and actual scene dressing. Architecture and the animated courier are supplied Kenney models. Roof landing outlines, ropes, anchors, tiny envelopes, flags, cloud lobes and decorative wind lines are simple game-native geometry. They are presentation, never separate physics or simulated evidence.

## Selected packs

| Pack | Purpose |
| --- | --- |
| Mini Characters | Animated courier and available resident variants; 32 animations in the inspected models. |
| Modular Buildings | Main roofs, small buildings, rooftop ventilation and facade details. |
| City Kit Commercial | Layered skyline and Cloudpost towers. |
| City Kit Industrial | Foundry buildings, chimneys, water tower, solar panels and summit windmill. |
| City Kit Suburban | Near skyline, planters, trees and fences. |
| Nature Kit | Garden roofs, vegetation and district dressing. |
| Furniture Kit | Real parcel model, plants and available rooftop furniture. |
| UI Pack | Actual filled/empty grading stars, buttons, arrows and Kenney heading fonts. |
| Input Prompts / Mobile Controls | Tap/hold instructional icons. |
| Particle Pack | Transparent particles for short, bounded feedback bursts. |

The renderer's primary character is `characters/character-female-a.glb`. Its imported animation names include `idle`, `jump`, `fall`, `holding-both`, `pick-up` and `emote-yes`. It carries the supplied cardboard-box model as a satchel. The model is mapped onto the authoritative physics center with the feet offset by the run's radius.

## Preservation and dependencies

All selected GLBs, PNGs, fonts and licenses were copied unchanged. Several GLBs use an external `Textures/colormap.png`; each selected pack retains its own relative palette rather than combining incompatible palettes. Original notices in `LICENSES/Kenney-*.txt` are byte-preserved and excluded from Git text normalization. The selected particle notice includes the original filter-template credits. The fantasy-border sample font was not copied or treated as a bundled license.

The manifest covers only the copied source assets. Generated Godot `.import` metadata and platform texture conversions are separate artifacts. Final package validation must compare the actual exported/imported textures to accepted source; a source hash alone does not prove an APK contains current art.

## World interface and fidelity checks

`game/world.gd` exposes `build(course)`, `sync(run.view(), delta)`, `set_playfield(Rect2)`, `set_frozen(bool)`, `set_reduced_motion(bool)`, `reset_feedback()`, `world_to_screen(Vector2)` and `debug_metrics()`. UI coordinates passed to `set_playfield` must be in the viewport's own visible coordinate system. The camera fits the current courier, selected/attached anchor and upcoming landing roof into that region, with a minimum orthographic world span. The renderer consumes actual moving-anchor positions, delivered roof IDs and collected pickup IDs. It does not advance gameplay or award anything.

UI pause/ad/endcard handling must call `set_frozen(true)` and stop simulation. This also freezes imported character animation, ambient flags/clouds, camera motion and feedback. Reduced motion removes decorative oscillation/bursts; it does not alter physics or conceal essential target movement. Endless extensions rebuild from the same actual appended route data.

Pure asset/hash/GLB dependency checks can run without Godot. Engine import, shader/property correctness, viewport fitting, animation orientation, native performance and visual acceptance must be verified by the root's serialized engine and actual runtime tests. No generated mockup, fixture or source inspection is native gameplay evidence.

`tests/test_world.gd` is an isolated Godot scene/model fixture. It checks actual camera projections for six districts at 540x960, 600x960 and 800x1280, freeze and reduced-motion behavior, and fifty Endless deliveries reached by ordinary held/released model input. It prints `WORLD PASS checks=N` only after every assertion passes. It captures no screenshots and cannot establish Android rendering, touch input, ad behavior or device acceptance. The renderer must bind `run.route`, including after any restore/rollback that replaces that dictionary; the caller's initial course is a different object.

Endless retains its entire authoritative course, checkpoints and saved history. Presentation uses pages of eight checkpoints, with at most sixteen live rooftop groups: at least the current checkpoint, two previous rooftops and six upcoming rooftops where authored data exists. Anchors, pickups, dressing and wind cues use the same visible window. Retired scene groups are freed; background population and particles are independently bounded. Rebuilds retain camera and ambient phase. The fixture checks population budgets and actual target retention over fifty deliveries; these finite scene counts are not a measured native frame-rate claim.

## Benchmarks and exclusions

Read-only benchmarks included InfiniteSlash, PiratePlunder, Open Road Ramble, The Final Outlaw, Cinderbrook Brigade, Prism Quarry and Popline Park. Popline already occupies the skateboarding idea and Corner Market Rush occupies shop restocking, so neither was repeated. Skylatch's continuous grip/release motion and rooftop delivery identity are original to this project. No gameplay code, production identity, credential or save from those benchmarks is part of this asset copy.
