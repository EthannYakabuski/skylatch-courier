# Native acceptance and screenshot plan

This is an acceptance plan, not a completion receipt. Record actual outcomes, package identity, defects and remaining limits in `docs/native-acceptance.json`. Root coordinates exports and the task-owned emulator. Preserve every unrelated editor, emulator, save, SDK/Gradle operation and user file. Do not use production credentials, change security settings or publish/import to Play Console.

## Ordinary gameplay and application coverage

Install the final development APK and verify its installed `base.apk` hash equals the local artifact. Launch through the normal Android entry point. Exercise the one-finger hold/release loop with ordinary input, complete the introductory route and representative intermediate/late routes, and observe clean/missed landings, stamps, stars, timing, failure and retry. Record differences between model reachability tests and routes actually played. Do not use injected progress as evidence that content was completed normally.

Exercise Home/Next, every district on the route map, Workshop upgrades including insufficient currency, Daily dispatch/gift/quests with once-only settlement, Endless Post with explicit banking, Journal achievements and all three records, Settings (music/effects/vibration/reduced motion), About/licenses/privacy, pause/resume and Android Back. Inspect scrolling, controls, title clipping, safe areas, ad spacing and readability across all three logical display profiles.

Use an isolated task-owned QA save. Verify earned progress, purchases and settings across ordinary restart. Background during an active run and cold-restart it; the recovered run must wait for explicit Resume. Confirm abandonment/failure cannot pay rewards repeatedly. Keep genuine user saves untouched. Store corruption/recovery and concurrency failure tests belong to isolated source fixtures unless actually exercised on Android; label them accordingly.

For the ordinary background test, first inspect the live active route, then run `tools/native_qa.py` with the common target options and action `background`. This sends only Android `KEYCODE_HOME`, after verifying the task-owned emulator, installed APK, exact game launcher and fresh focused non-ad observation. Return with the same helper's `launch` action, which resolves and starts the launcher without force-stopping the package. Inspect that the route is paused with saved progress and requires the visible **Resume delivery** button before time or movement advances. `restart` is the separate force-stop/cold-start test; it must not be substituted for background/foreground acceptance. A command completion alone is not acceptance, and an input timeout remains uncertain without automatic retry.

## Native service observations

With Google test IDs, verify actual banner load, a natural interstitial opportunity after three settled rounds and explicit Next/Retry, and an opt-in rewarded failure continuation. The game must freeze throughout fullscreen presentation and until explicit Resume. Verify early close or show failure grants nothing. An earned callback persists an entitlement; dismissal restores a useful checkpoint exactly once. Test dismissal/cold restart and duplicate/stale callback protections with truthful distinction between SDK observations and source-level fixtures. Preserve SDK callback sequence and paused simulation observations in sanitized evidence. Test ads are not production policy/account verification. Blank/disabled Play Games production maps mean real account/backend achievement or leaderboard verification remains untested.

### AdActivity diagnostic/control boundary

When Google AdActivity is foreground, Godot may pause and its periodic UI observation naturally becomes stale. Do not call that stale record fresh gameplay evidence. Ordinary `native_qa.py` tap/swipe/Back/background/stop require the actual launcher component and a fresh focused non-ad game observation, even without `--expect-view`. Do not remove those checks to dismiss an ad.

Use `tools/native_ad_qa.py` for the distinct native ad screen. First inspect the final APK manifest and record the verified own-package component in the private emulator session as `ad_activity_component: com.piledrivegames.skylatchcourier/com.google.android.libraries.ads.mobile.sdk.common.AdActivity` and `ad_component_verified_from: final_apk_manifest`. This exact class is declared by the pinned next-generation `ads-mobile-sdk:1.6.0` dependency; the legacy `com.google.android.gms.ads.AdActivity` is not accepted. Manifest verification does not assert it has appeared at runtime; every ad inspection/control then checks the actual resumed component exactly. If the actual artifact uses another component, stop and review the source/allowlist rather than guessing or matching only the package.

1. While the game is still focused, run the helper's `arm --kind rewarded` from a real failure or `arm --kind interstitial` from a settled result with a due natural opportunity. The helper records a fresh private pre-ad frame, verified profile/cadence baseline, run ID, APK, emulator session and boot ID. Its `qa_arm_id` is a local QA receipt, **not an SDK request token**.
2. Use ordinary, observed game UI input to request the optional ad or Next/Retry. Then run `inspect --arm <returned-project-relative-arm-path>`. It verifies the live AdActivity and reads the actual durable request: a checksummed profile token/run for rewarded ads, or a cadence transition bound to the previously settled run for interstitials. Consumed cadence alone does not prove presentation or an earned callback.
3. Inspect the returned raw private PNG. Use `close --frame <returned-frame-json> <x> <y> --observed-close-control` only for the visible close/dismiss control, never an advertisement CTA. Coordinates are not inferred by the helper. Frames expire after 60 seconds; refresh the diagnostic if needed. Add `--require-unearned` to check the persisted pre-close state or `--require-earned` when testing a durable earned entitlement.
4. For the critical earned-before-dismiss cold-restart test, `stop --frame <frame-json> --require-earned` force-stops only this verified package. It requires the real persisted earned state; if the callback has not yet reached durable game storage, the condition is unavailable and must not be fabricated. Restart through the normal launcher and inspect the resulting paused save/recovery behavior.

Pass common `--adb`, `--serial`, `--session` and `--apk` options before the action. Every inspected frame is single-use for control and is durably consumed before input. A timeout is uncertain; do not repeat the action blindly. Inspect actual state first. A completed close command is not a verified dismissal or reward. These private ad diagnostics stay under ignored `build/native/ads/`, never in the store screenshot manifest. No current game-telemetry freshness, physical-device evidence or production backend acceptance is inferred from them.

## Required final store views

Capture **all six** distinct views for **each** profile: `phone`, `tablet7`, `tablet10`.

| View | Meaning and inspection |
| --- | --- |
| `home` | Fully visible title, next route and primary action. |
| `route_map` | Route/district progression and real grading stars. |
| `active_gameplay` | An actual active route, courier, rope/anchor and destination visible. |
| `results` | Settled success/failure results, grade and payout accurately captioned. |
| `workshop` | Equipment, prices, current levels and scroll behavior. |
| `journal` | Actual achievement/record presentation with correct icons. |

Additional Settings, Daily, Endless, About and pause views are useful but do not substitute for those six. A failure/results frame cannot be labelled active gameplay. Avoid six essentially identical shots. Inspect the images visually; checksum success alone does not prove meaningful visual variety or playable content. A 7-inch or 10-inch emulator layout is a logical display profile, not physical hardware. Listening, haptics and physical-device performance need separate evidence.

Keep raw PNG framebuffer bytes unchanged. No resize, crop, retouch, generated replacement, composited UI or reconstruction qualifies as a native screenshot. The capture manifest at `marketing/screenshots/provenance.json` uses `schema_version: 2`, game `Skylatch Courier`, a `sources` map and `final_source_id`. Each source is `kind: android_apk`, package `com.piledrivegames.skylatchcourier`, exact `apk_sha256`, public project-relative `build_evidence`, and optional `artifact_path` under `build/`. Historical artifacts remain separate source IDs.

The coordinator writes the verified private emulator session receipt before using `tools/native_qa.py` or `tools/capture_android.py`. Each helper checks the named emulator, AVD, boot ID, installed APK and foreground package. Command dispatches are journaled before execution; a timeout remains uncertain and is not automatically retried. Captures compare fresh Android UI observations before and after acquisition, keep diagnostic images outside the public manifest, and never send input. If a later build replaces a mutable APK filename, preserve each earlier artifact at an immutable path and keep its source binding accurate. Do not silently point an old capture at new bytes.

Each capture includes project-relative path; SHA-256 and identical `raw_sha256`; width/height; profile; view; accurate description; method/device class; capture kind `android_emulator` or `physical_android`; truthful physical-device boolean; source ID; bounded timezone-aware acquisition timestamps; `installed_apk_sha256`; foreground package; `pixels_modified: false`; and `state_evidence` with the observed screen string and `active_run` boolean. Active gameplay requires a live run; settled results require no active run. Public manifests must not contain machine/user paths, private profile data, tokens or credentials.

Run `python tools/validate_store.py` only for final strict acceptance. It requires all 18 profile/view combinations for the declared final APK and rejects missing/stale/mislabeled structural evidence. `--staging` is an explicitly incomplete local asset check, never a CI substitute. `python tools/assemble_review.py` regenerates the review from final evidence. Build/source/package receipts, actual native interactions and visual review remain necessary in addition to this integrity gate.

## Web and delivery distinction

Use the isolated browser entry point for real Web play, save/reload, pause and native-service fallback. This is separate from Android tests. `tools/assemble_site.py build/site --require-clean --expected-sha <commit>` preserves all existing Web bytes, renders the review and records source/Web identities. Assembly never enables hosting or deploys. Final CI and any approved deployment must correspond to the exact final source commit; never reinterpret an unrun or gated stage as passing.
