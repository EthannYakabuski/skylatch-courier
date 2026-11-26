# Skylatch Courier interface

The portrait entry point presents the full, uncropped generated cover illustration, a concise hold/lift promise and a direct **Deliver route 01** button. A saved delivery replaces that action with **Resume your delivery**. Sign-in is optional. Route selection, workshop, Daily, Endless, journal, settings and About are secondary choices.

## Layout and controls

The baseline is 540 × 960 logical pixels with `canvas_items` expansion. Native safe-area insets reserve space above and below the interface. The renderer receives the remaining playfield after the top HUD and bottom hold/lift cue; the camera must preserve the next anchor and landing target there. Menu and results pages reserve the actual native banner inset. Gameplay never carries a banner.

Pages use a real `ScrollContainer`, a fixed heading and Back action, and vertically stacked cards. Body text wraps. Buttons clip unusually long labels instead of forcing horizontal overflow and have at least 58 logical pixels of height; the compact gameplay Pause target is 52. Scroll gestures cancel a button tap after 18 pixels of movement. Native viewport and screenshot checks remain necessary: these rules are not evidence that every device has been inspected.

One finger owns the active hold. A second finger cannot steal it; release is observed even over an interface control. The game uses ordinary touch and mouse event paths, with no production autoplay or progression cheats. UI controls consume their own events before gameplay sees them. Hold grips only the core model's highlighted eligible anchor; lift releases. Contextual text distinguishes grounded launch, attached release and airborne catch.

## Persistence, fairness and interruption

A new dispatch is committed before it can move. Checkpoints and periodic snapshots save active state. Save failures pause play, preserve existing progress and offer retry. Startup reconstructs the minimal begin-run record if interruption occurred before its first complete snapshot. Full snapshots resume paused; completed-but-unsettled snapshots settle through the same once-only transaction as normal completion.

The core model advances only on the play screen while focused and outside any fullscreen presentation. Back, focus loss, backgrounding, fullscreen pending, and input release clear pointer ownership. Returning to the app or dismissing a fullscreen ad never implicitly resumes gameplay. Audio suspend is transition-driven to avoid repeated Web mixer restarts.

Results show the actual delivery count, clean landings, collected Stamps, elapsed time, payout, XP and grade. Three genuine Kenney filled/empty star textures represent the grade. The route brief states every criterion: complete all deliveries; collect the route's target Stamps; finish within its time target with all clean deliveries. A completion unlocks the next route regardless of grade. Workshop transactions pass the displayed level so a duplicate stale tap cannot purchase a second upgrade.

Failure retains the active dispatch for one optional rewarded recovery. Only the SDK earned callback may save the entitlement. It does not restore movement. Dismissal validates the SDK outcome, atomically consumes the saved entitlement and restores the last safe checkpoint into a pause screen. Early close, unavailable ads and Web cannot award recovery. A failed presentation revokes any contradictory earned callback. Cold-start entitlement recovery also requires explicit Resume.

Successful settlement and failed-round decline notify the service cadence journal only after a durable, nonduplicate profile commit. Startup replays the most recent settlement identities within the journal's deduplication window. Every-third interstitial opportunities occur at Next, Replay/Retry, Back to the neighborhood after failure, or the Daily/Endless result return to the neighborhood; Home from a successful campaign result does not request one. Deferred unavailable-ad callbacks are ignored after the transition was already handled, avoiding an accidental pause on the new route.

Endless banking is enabled only on a safe rooftop after a delivery. It ends and settles the shift once. Abandoning clearly confirms loss of the unfinished payout; previous completed progress remains intact. Daily completion bonuses, gifts and quest claims use the profile's once-only transaction APIs.

## Verification boundary

`tests/test_ui.gd` loads the actual entry script against a unique `res://build/qa-ui-…` profile inside the workspace. That programmatic fixture destination is accepted only by desktop debug code, never by release, Android, Web or command-line flags. Tests check all app areas, settings persistence, touch capture, pause/background/fullscreen freezes, explicit resume, drag cancellation, actual grade display, once-only settlement, deferred interstitial behavior and cold restore. Reward and completed-run states are explicitly synthetic fixtures. They are not native ad evidence, ordinary human gameplay, device captures or physical-device acceptance. Final Android and isolated Web testing must use the actual exported entry point separately.

The November 25 local Godot 4.5.1 fixture run completed **262 checks with zero failures**, exit code 0, without script errors or shutdown resource leaks. A Windows root-certificate-store read error remained an environment diagnostic; these tests do not exercise network services. The test command must supply a valid isolated `--qa-profile=user://qa-ui-services-<unique>.json` after `--` so the otherwise idle Services autoload also uses a separate journal. The programmatic UI fixture profile remains inside `build`.

Development builds expose a read-only `runtime-observation.json` alongside the selected profile. It records current screen, focus, freeze/input state, actual run identity and physics state, visible button bounds, and real service-request snapshots. Updates occur at screen/fullscreen/earned-callback transitions and at most once per second otherwise. It cannot input, unlock, award or alter saved progress. This helps bind genuine framebuffer captures to the actual runtime; it is not a substitute for those captures or their visual review.
