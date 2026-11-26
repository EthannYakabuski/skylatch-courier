# Skylatch Courier

**Hold to swing. Lift to fly. Land to deliver.** Guide a courier across a miniature rooftop city using one-finger latch-and-release controls. Campaign play spans 60 authored routes in six districts, with Daily dispatches, Endless Post, earned upgrades, gifts, quests, 20 achievements and three records.

Android is primary; a single-threaded Web version provides browser play and local saves. The prototype uses a route-level delivery clock and time-based star grading. The separate timed-parcel priority mechanic proposed in the initial design was not implemented.

## Play locally

The development APK is `build/android/skylatch-courier-test.apk`. It has a verified disposable development signature. Its companion `build/android/skylatch-courier-debug.aab` is **unsigned**, so it is not a Play-ready release. Exact hashes, packed-resource checks and signature classifications are in [package evidence](docs/android-package-evidence.json) and [signature evidence](docs/package-signatures.json).

Serve the Web export from the project directory. On this Windows desktop, use the installed Python executable from PowerShell:

```powershell
& "$env:LOCALAPPDATA\Programs\Python\Python313\python.exe" -m http.server 8765 --bind 127.0.0.1 --directory build/site
```

Open `http://127.0.0.1:8765/play/index.html`. For another installation, substitute its Python executable; `python3 -m http.server ...` works where Python 3 is available under that name. Direct `file://` gameplay is unsupported. After review/site assembly, the styled review is at `build/site/index.html` and `build/site/review/index.html`.

## Verification status

The current runtime source is `d4b6f6d`. Its actual Web regression passed the declared UI, gameplay, populated-save/reload, payout and unavailable-reward fallback scope. Current-APK Android play completed Routes 18-51 online, with verified earned continuations on Routes 29, 48, 49 and 50, plus separate introductory wins on phone and tablet. Real Google test-ad callbacks, unearned dismissal without a grant, populated background/cold restore and local UI/layouts were exercised. Earlier full Daily/Endless and critical interruption tests retain their own APK identities and are explicitly qualified by packed-code proofs and current regressions. Testing used individually selected controls and reviewed finite SDK sequences, not human playtesting; the initial 35-90-second human pacing target remains unverified.

Overall native acceptance is **INCOMPLETE** because the requested offline-disconnection test is blocked. The verified core gameplay, ads, save/restart and UI scopes are accepted, with historical qualifications kept explicit. All 18 selected store views are reviewed: 12 original clean views and six fresh-save replacements; test-ad frames remain QA-only. Both task-owned emulators were restored to their original display profiles and closed with their recorded saves preserved. The final fresh-session Wi-Fi dump timed out before its first network-changing command, so offline gameplay is unverified. Physical-device performance, listening/haptics, production services and regional consent variants also remain unverified. See [verification](docs/VERIFICATION.md) and the artifact-specific receipts for the exact scope.

## Services and deliverables

AdMob uses Google test IDs. Home/results reserve banner space; interstitial opportunities occur after every third settled round on Next, Replay/Retry, Daily/Endless results' Back to the neighborhood, and failure-screen Back to the neighborhood. A successful campaign result's Home button bypasses this transition. A rewarded second chance is optional and requires the SDK earned callback, restores a checkpoint and requires explicit Resume. Web unavailability grants no ad reward. Production Play Games configuration is blank and disabled. [Platform setup](docs/PLATFORM_SETUP.md) documents later owner configuration.

The project includes store copy, category/tag suggestions, app/feature/splash artwork, original notices and a proposed Night Airmail expansion. Genuine Android captures retain their raw pixels and APK provenance; the selected store set contains six distinct views for each logical phone, 7-inch and 10-inch profile.

The achievement import ZIP is `marketing/play-games-achievements/skylatch-courier-achievements-google-play.zip`. It contains default-English metadata, the proven plural `AchievementsIconsMappings.csv` and 20 mapped 512-pixel icons. Its 855 points and Revealed states are disclosed prototype choices. Blank production-ID worksheets and validation instructions are in [achievement import](docs/ACHIEVEMENT_IMPORT.md). Nothing was imported into Play Console.

## Build

Use Godot 4.5.1 stable with matching export templates, Compatibility rendering, Java 17 and the documented Android SDK. Substitute your installed Godot path in these templates:

```powershell
$gamePython = "$env:LOCALAPPDATA\Programs\Python\Python313\python.exe"
& $gamePython tools/run_checks.py --godot '<Godot-4.5.1-executable>'
pwsh -File tools/build.ps1 -Godot '<Godot-4.5.1-executable>' -Python $gamePython -Target Web
pwsh -File tools/build.ps1 -Godot '<Godot-4.5.1-executable>' -Python $gamePython -Target 'Android Test APK' -AndroidTemplate '<android_source.zip>'
pwsh -File tools/build.ps1 -Godot '<Godot-4.5.1-executable>' -Python $gamePython -Target Android -AndroidTemplate '<android_source.zip>'
```

Serialize imports and exports. Tests use isolated profiles; strict final-capture requirements must remain intact. Keep keys, SDK settings, real saves and private logs out of source. A delivery bundle must bind accepted native evidence, a clean source revision and exact-commit local checks. Its `verification/receipts/local-checks.json` records the actual local result and named steps for that revision; historical fixture results are separate.

## Publication and licenses

The public repository is [EthannYakabuski/skylatch-courier](https://github.com/EthannYakabuski/skylatch-courier). [Publication history](docs/publication-status.json) is a dated creation record: fresh owner authorization enabled one successful normal-path creation, following two historical nonexecuted denials. It is not a live push or CI status.

Use [GitHub Actions](https://github.com/EthannYakabuski/skylatch-courier/actions/workflows/ci.yml) for revision-specific runs. The delivered bundle's `verification/receipts/publication_final.json` records the actual final source SHA, verified remote main and exact CI run/job outcomes; it is authoritative for that handoff. Local and CI-built artifacts keep their separate identities. Pages is **NOT_DEPLOYED** and requires separate approval. No Play submission or purchase occurred.

Original work is Apache-2.0. Kenney assets, Godot and service plugins retain their original notices in [NOTICE](NOTICE), `LICENSES/` and the [asset audit](docs/ASSET_AUDIT.md).
