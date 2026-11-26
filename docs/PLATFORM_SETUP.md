# Skylatch Courier platform setup

This is an Android development prototype. Package identity is `com.piledrivegames.skylatchcourier`; it is a new prototype configuration, not an assertion of an existing registered Play app. All Google Play Games IDs and production ad-unit fields are blank. No owner signing keys are included or required for the test APK. Play Console import, backend setup, release signing and publication are outside this prototype.

## Reproducible exports

Use Godot **4.5.1 stable**, Compatibility renderer, Java 17 and the official installed 4.5.1 Android source template. Android minimum API is 24 and target API is 36. Both Android presets contain arm64-v8a, x86_64 and x86; x86 is included for the existing emulator environment and every x86 native payload must have its x86_64 counterpart. The APK and AAB presets are separate. The Web export is single-threaded and uses the same gameplay and local profile code.

Run source checks first with `python tools/run_checks.py --godot <installed-godot-path>`. The tool imports in an isolated application-data environment and uses dedicated test profiles. It requires each model/profile/UI/world suite's positive completion marker, fails on script/import errors despite an exit code of zero, and invokes the strict store/runtime provenance gate. A source fixture pass does not establish browser or Android gameplay.

The source runner also requires both mocked native-helper suites (`tests/test_native_helpers.py` and `tests/test_native_capture.py`), allowing 360 seconds per source suite for durable Windows journal writes. These tests do not dispatch Android SDK commands or create native gameplay evidence. Explicit `--qa-profile=user://qa-<safe-basename>.json` selection uses a matching separate `.platform.json` service journal. Invalid or duplicate selectors refuse service storage and native initialization instead of falling back to the genuine journal. Ordinary entry has no QA argument and retains its existing profile and service paths.

On Windows, serialize these commands with other task-owned builds:

```powershell
pwsh -File tools/build.ps1 -Godot <installed-godot-path> -Python <python-path> -Target 'Android Test APK' -AndroidTemplate <installed-android_source.zip>
pwsh -File tools/build.ps1 -Godot <installed-godot-path> -Python <python-path> -Target Android -AndroidTemplate <installed-android_source.zip>
pwsh -File tools/build.ps1 -Godot <installed-godot-path> -Python <python-path> -Target Web
```

Outputs are `build/android/skylatch-courier-test.apk`, `build/android/skylatch-courier-debug.aab` and `build/site/play/index.html`. `platform/prepare_android.py` only expands an already-present source template into this project's ignored `android/build`; it rejects archive path traversal and repairs the POSIX Gradle launcher executable bit. It never installs a local SDK or changes an existing unrelated build.

Every engine launch owned by the build/check wrappers passes an explicit absolute `--log-file` under a unique writable project-build directory. Separate stdout, stderr and process ownership receipts remain available. This avoids depending on the Windows system user-log directory; it changes no global engine, security or permission settings. Platform callback fixtures run in their own copied build project and write journals only into that project's ignored `fixture-storage` directory.

For the local Windows workflow, `-Godot` accepts the private copy at `build/tooling/godot-4.5.1/Godot_v4.5.1-stable_win64.exe`. A `_sc_` marker sits beside that copy only, following [Godot's supported self-contained mode](https://docs.godotengine.org/en/4.5/tutorials/io/data_paths.html#self-contained-mode). Its `editor_data` contains fresh SDK/JDK settings and hash-checked copies of only the installed Android and single-threaded Web templates. The owner's original binary, editor configuration and keys are not copied or changed. The build wrapper prefers the portable source template and reads its separately generated disposable development-key configuration from ignored `editor_data/debug-signing.private.json`; official keystore overrides are passed only to the child process, without logging credentials. Preserve this local debug key across rebuilds so test APK upgrades retain the same development identity. Never add the portable editor data, key or signing configuration to source or public deliverable archives. CI keeps its independent disposable signing setup.

`tools/verify_native_alignment.py` examines the actual package's 64-bit ELF LOAD segments. It reports static 16 KiB alignment, not execution on a 16 KiB physical device, archive ZIP alignment, or Play eligibility. `tools/verify_web_export.py` checks the actual WASM header and all PCK entry checksums, required runtime files, single-threaded setting and accidental private/non-runtime entries. It does not substitute for playing the exported Web game.

All presets explicitly include the catalog, service configuration and `assets/audio/manifest.json` used by `FileAccess`. Both Android and Web validators compare their exact packed bytes to source, then require each declared music/SFX resource and its imported payload. Missing manifests, changed packed JSON and dangling audio-import metadata fail the checks. Packed presence still does not establish audible playback or listening acceptance.

## Signing is reported per artifact

`tools/verify_package_signatures.py --apk <apk> --aab <aab> --apksigner-jar <installed-build-tools/lib/apksigner.jar> --output <receipt.json>` invokes the official APK verifier and strict JAR verifier against existing files. Java's verification user home is temporary and empty, so no owner default keystore is read. Input SHA-256 hashes before and after must agree.

The APK must positively verify with a real signer and supported signature scheme. The development AAB may be genuinely unsigned; an unsigned JAR exit code of zero is explicitly **not** a signature pass. Partial, contradictory or unknown verification output fails. No AAB is described as signed or Play-ready merely because it exported. CI uses only a newly generated disposable debug key and writes the measured per-file classification into its artifact receipt.

## Ads and consent

Poing AdMob 5.1.0 is vendored with its original MIT license. Its Android exporter pins Google `ads-mobile-sdk:1.6.0`, preserving the earned-before-dismiss callback-order fix used by the verified prior integration. Google's current 1.7.0 release was reviewed on 2026-11-25; this prototype deliberately retains the tested 1.6.0 dependency instead of claiming to run the latest version. Six plugin AAR SHA-256 values and byte lengths are recorded in `platform/plugin-binaries.json`.

The manifest uses Google's sample application ID `ca-app-pub-3940256099942544~3347511713`. The runtime selects Google's fixed-size banner, interstitial and rewarded sample units. `test_mode` remains true, and debug/editor builds choose sample units even if a future configuration supplies other IDs. Production unit fields are blank. No device identifiers or production credentials are collected into source or test reports.

UMP consent information is refreshed at every Android launch. Unknown or still-required consent blocks ad requests. Required forms and privacy-options forms participate in the same fullscreen pause barrier as ads; the privacy entry point uses the SDK's requirement status. The vendored wrapper exposes consent status rather than modern `canRequestAds()`, so the adapter conservatively accepts only `OBTAINED` or `NOT_REQUIRED` after the SDK update/form callbacks. It does not manufacture consent locally. A PG maximum ad-content rating is requested; under-age configuration defaults unspecified for ad requests and false for UMP's developer audience tag. Target audience and regional consent configurations must be reviewed before a production release; neither an emulator test nor a sample app ID verifies every region or audience.

Home/results are the only intended banner contexts. `set_menu_visible()` and `menu_bottom_reserve()` reserve the measured native banner plus safe-area/navigation allowance. Gameplay hides the banner. After each successful durable round settlement the UI passes its stable run ID to `record_round_completed()`. Stable ID replay on startup closes the profile-to-service-journal interruption gap. Every third settled round offers an interstitial at explicit Next, Replay/Retry, Back to the neighborhood after failure, or return from a Daily/Endless result. Home from a successful campaign result returns without requesting an interstitial. The opportunity is consumed and persisted before presentation, including no-fill opportunities, so a late fill or restart cannot surprise the player with a delayed ad.

An optional failure continuation starts only through `request_rewarded_continue()`. `fullscreen_pending` is synchronous before SDK `show()`. `fullscreen_ad_active()` stays true through the native end card until dismissal. `reward_earned` is emitted once only for the current native earned callback, and the UI writes the matching profile entitlement immediately; it does not advance gameplay. `reward_finished(true)` follows dismissal. The UI calls `Profile.reward_dismiss(token, earned)` and `consume_continuation()` only after the durable earned record exists, then requires explicit Resume. A failed show, early close, stale/duplicate listener, Web fallback or storage failure cannot create a new reward. Pending earned profile entitlements recover paused after process death. A contradictory earned-then-failed-show result revokes the entitlement.

## Google Play Games

Godot Play Games Services 3.4.0 and original MIT license are retained. The runtime autoload order is the native wrapper, then Services. The exporter patch preserves an explicitly registered autoload and omits manifest game metadata while the game ID is blank. `platform/config.json` has the game's exact 20 achievement keys and three leaderboard keys, all mapped to empty strings; `enabled` is false. Local achievements and records work without sign-in.

Standard achievements use unlock requests. Incremental achievements persist the highest absolute metric count, clamp it to the catalog's actual target, and use `set_achievement_steps()` (set-at-least), never non-idempotent increment retries. The wrapper's incremental callback means **is unlocked**, so false is not treated as upload failure; only loaded SDK achievement `current_steps` values acknowledge progress. Ambiguous callbacks and reconnects retain desired progress and retry safely. Blank mappings never reach native clients. This integration and its fixtures do not claim real Play backend verification.

## CI and hosting

`ci.yml` runs on standard GitHub-hosted Ubuntu runners. It binds checks and artifact receipts to the checked-out `GITHUB_SHA`, installs the pinned official engine/templates after SHA-512 validation, executes source and strict native-provenance tests, exports Web, and builds/inspects both Android artifacts. It refuses a dirty checkout. Android CI artifacts are marked not runtime-tested because only the separately identified accepted local APK receives real interaction evidence.

`pages.yml` is manual-only. The repository owner must separately authorize/configure Actions Pages and `PAGES_DEPLOY_ENABLED=true`. Deployment requires successful **validate and android** jobs on the exact current main commit, then validates the downloaded Web artifact's SHA and individual bytes. These workflow files neither enable hosting nor establish hosting authorization.

## References checked 2026-11-25

- [Google sample ad units](https://developers.google.com/admob/android/test-ads).
- [Google Mobile Ads release notes](https://developers.google.com/admob/android/next-gen/rel-notes), including the 1.6.0 earned-callback ordering correction.
- [UMP consent and privacy-options guidance](https://developers.google.com/admob/android/privacy).
- [Current Play target API requirements](https://support.google.com/googleplay/android-developer/answer/11926878): new Android apps and updates target API 36 from August 31, 2026.
- [Android 16 KiB compatibility guidance](https://developer.android.com/guide/practices/page-sizes).
- [Godot 4.5.1 official release](https://godotengine.org/download/archive/4.5.1-stable/).
- [Official APK signature verifier](https://developer.android.com/tools/apksigner) and [JDK 17 jarsigner](https://docs.oracle.com/en/java/javase/17/docs/specs/man/jarsigner.html).
