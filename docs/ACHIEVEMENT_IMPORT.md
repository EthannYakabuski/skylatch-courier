# Skylatch Courier achievement import

The package is prepared for review, not imported or published. Default English is in metadata; no translations or Play Games IDs are invented. The runtime catalog at `game/catalog.json` is the source of truth for names, descriptions, type, target, metric and proposed points/state. Its 20 achievements total **855 proposed points**, leaving 1145 of the 2000-point allowance. All start Revealed. These are prototype choices for owner review, not existing Console configuration.

Build and inspect locally with Python 3:

```text
python tools/build_achievement_import.py --self-test
python tools/build_achievement_import.py
python tools/build_achievement_import.py --check
python tests/test_packaging.py
```

The output is `marketing/play-games-achievements/skylatch-courier-achievements-google-play.zip`. It contains exactly `AchievementsMetadata.csv`, **`AchievementsIconsMappings.csv`** and the 20 mapped 512 × 512 PNG icons at the ZIP root. The plural `Icons` spelling follows the successful Beacon Breakwater archive (SHA-256 `856729c69788cb15340513ee3e911697d1485b66681646e4e5ce860ad3a9db5f`). No README, worksheet, subdirectory or default-English localization file belongs inside the import ZIP.

Metadata is UTF-8 without BOM, CRLF, no header, seven columns: name; description; `True`/`False` incremental flag; incremental target or an empty standard field; initial state; points; list order. Mapping CSV has two columns and no header. Achievement names/descriptions contain no commas. Exact catalog targets are used; a standard achievement's metric threshold does not become an incremental target. The source's uppercase STANDARD/INCREMENTAL values are converted to Console booleans. Points and initial states are preserved, not rounded or silently replaced.

The generator's read-only validator checks catalog semantics, unique IDs/names/descriptions, each target and point value, aggregate points, flat archive layout, each ZIP CRC, actual PNG chunk CRCs and decompressed scanlines, 512 × 512 dimensions, unique icon bytes, mapping coverage and exact source-to-archive bytes. Stored ZIP entries have fixed timestamps/order/permissions, so output is reproducible without relying on a zlib version. `--check` regenerates in memory and compares the actual archive, metadata previews, worksheets and receipt. Adversarial self-tests include malformed CSV, singular mapping name, incorrect booleans/steps/state/points, invalid PNG dimensions/CRC, duplicate/missing icons, path traversal, wrong locale, actual ZIP corruption and source drift. Synthetic fixtures exist only in tests, never runtime/store evidence.

`validation-report.json` records actual archive hashes and checks. `achievement-id-mapping-and-points.csv` and `leaderboard-id-mapping.csv` remain outside the ZIP and have blank final ID columns. After a separately authorized owner import, enter returned IDs there, review the test-only platform configuration and follow `docs/PLATFORM_SETUP.md`. Generation refuses to overwrite nonempty owner-entered IDs. No imported-ID or real backend acceptance is claimed. Three leaderboard definitions and icons are included separately; this achievement ZIP does not configure them.

The current [Android achievement integration documentation](https://developer.android.com/games/pgs/integrate-achievements#zip-file-guidelines) specifies the plural mapping filename and default-locale metadata. The [Play Console help page](https://support.google.com/googleplay/android-developer/answer/2990418?hl=en) has a singular/plural discrepancy and stricter file-count/size limits; this package keeps the proven plural name and stays below both sets of limits. The [points rules](https://developer.android.com/games/pgs/achievements#points_and_experience_points) cap each value at 200, require multiples of five and cap the game at 2000. Sources were checked November 25, 2026. Local static validation cannot verify the current account's Console import behavior; no upload was attempted.
