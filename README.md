# Skylatch Courier

**Hold to swing. Lift to fly. Land to deliver.** A portrait Android arcade prototype built in Godot 4.5.1 Compatibility, with scenic miniature-city 3D and deterministic movement in a 2D plane.

Sixty authored routes cross six districts, from Sunporch Row to Cloudpost Summit. Complete deliveries, chase clean landings and optional airborne Stamps, improve five bounded equipment branches and return for Daily dispatches or Endless Post. Local progression includes courier XP, stars, quests, daily gifts, 20 achievements and three records. Production Play Games configuration is deliberately blank/disabled; AdMob uses Google test IDs only.

This is a development prototype. Source fixtures, native Android observations, Web play and production service verification are different evidence classes. See [verification status](docs/VERIFICATION.md), the [initial design](INITIAL_VECTOR_PROMPT.txt) and the [native acceptance plan](docs/NATIVE_TEST_PLAN.md). Do not infer completion from the presence of code or promotional artwork.

## Build and checks

Open `project.godot` in Godot **4.5.1** using the Compatibility renderer. Android exports require matching templates, an Android SDK/JDK and the documented plugin preparation. Follow [platform setup](docs/PLATFORM_SETUP.md); never reuse another game's production credentials, IDs or signing keys. The source uses Google test advertising configuration and local progress when native services are unavailable.

```text
python tests/test_packaging.py
python tools/build_achievement_import.py --self-test
python tools/build_achievement_import.py --check
python tools/run_checks.py --godot <Godot-4.5.1-executable>
```

`run_checks.py` includes the strict final native screenshot gate. Before genuine captures exist, its incomplete result is expected and must not be relabelled passing. For an explicitly incomplete material inspection only, use `python tools/validate_store.py --staging`.

Use `tools/build.ps1` for serialized Android/Web exports after reading its options and platform setup. Build outputs, local SDK settings, signing material, real saves and raw test logs remain under ignored/local paths. The APK uses development signing. The AAB's actual signing state must be read from its per-artifact signature receipt; the repository does not claim Play release readiness.

After a Web export exists at `build/site/play/index.html`, assemble a review without changing those game bytes:

```text
python tools/assemble_review.py
python tools/assemble_site.py build/site --require-clean --expected-sha <final-commit>
python -m http.server 8765 --bind 127.0.0.1 --directory build/site
```

Open `http://127.0.0.1:8765/` through an isolated supported browser. Godot Web must be served over HTTP rather than opened directly from disk. Site assembly records the source commit and exact Web file hashes. It neither configures hosting nor deploys; any CI/deployment links and results must be separately recorded against the exact revision.

## Store and achievement materials

The [HTML review](review/index.html) distinguishes generated artwork from unmodified Android runtime screenshots. Store descriptions, tags, privacy/data draft, story and future Night Airmail proposal live in `marketing/store/`. `assets/brand/art-manifest.json` records generated art and derived icon/store exports. Kenney assets and their notices are documented in `docs/ASSET_AUDIT.md` and `LICENSES/`.

The [achievement import guide](docs/ACHIEVEMENT_IMPORT.md) describes the deterministic ZIP, 20 catalog-derived achievements, 855 proposed points, icon mappings and blank-ID worksheets. The ZIP's location is `marketing/play-games-achievements/skylatch-courier-achievements-google-play.zip`. No Play Console import or publication is performed by these tools.

Original project work is Apache-2.0. Third-party assets/plugins retain their own licenses; see [NOTICE](NOTICE) and the preserved license files.
