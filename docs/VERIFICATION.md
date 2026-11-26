# Verification status

This record is an interim handoff for the sole November 25, 2026 prototype. It is not a claim that all acceptance has completed. The coordinator updates artifact-specific results after actual exports and play. The original quality bar and strict gates remain unchanged.

## Completed independent checks

- Coordinator-verified runtime fixtures before the local source baseline: core 829 checks (profile 258, catalog 171, model 400), UI 262, world 1434 and platform 74. These are source/engine fixtures, not Android device or live ad acceptance. The core witness covers all 60 campaign routes with base gear; representative native play remains separate work.
- Catalog-driven packaging tests: 25 passing tests, including exact definition/target preservation, private-path rejection, raw image hashes, installed APK binding, six distinct final views per profile, truthful emulator labelling and immutable Web assembly.
- Achievement archive validator: 33 passing adversarial cases, including actual ZIP CRC corruption, PNG CRC/dimensions, wrong schema/targets/points/mappings, duplicate icons and reproducible bytes.
- Headerless UTF-8/CRLF metadata and blank-ID worksheets generated for 20 achievements and three leaderboards. Proposed achievement points total 855; all initial states are Revealed.
- Final-icon achievement archive generated and read back, then independently rechecked against deterministic regeneration: 615679 bytes, 22 entries, SHA-256 `28699beefcc5c274882def9ee0f97846119ee89c4c27ee4930e3a66d7b4bca81`. Eight standard and twelve incremental definitions match the actual catalog. No Console import was attempted.
- Native SDK helper fixtures: 22 passing tests for task/session/boot/APK/component boundaries, fresh focused game state, bounded ordinary input and durable failed/uncertain command receipts. The approved gesture ceiling accepts 3000 ms and rejects 3001 ms, accommodating the actual campaign witness maximum of 1950 ms without autoplay or time acceleration. Capture helper fixtures: 14 passing tests for exact raw bytes, before/after live state, labels, display identity, archive history and atomic manifest writes. All SDK interaction in these suites is mocked; no emulator was accessed by these tests.
- Dedicated AdActivity helper: 22 passing mocked cases for actual-component allowlisting, private pre-ad/frame receipts, checksummed reward tokens, interstitial cadence transitions, session/run/hash/freshness mismatches and one-use control receipts. Ad frames never claim fresh paused Godot telemetry and never enter the store gallery. This prepares a test method; actual AdMob callback/dismissal/restart observations remain unrun.
- Store staging validation checked final generated artwork exports, their original-image hashes, all 23 unique icon dimensions/hashes and canonical/marketing byte identity, copy lengths, licenses and delivery documents. It returned **INCOMPLETE**, with all 18 final native views still required.
- Removed 27 Godot-generated CSV import/translation sidecars after adding import-ignore markers. Original worksheet/Console CSVs and achievement ZIP hashes remained unchanged; archive revalidation passed. These generated sidecars were not authored localizations and are excluded from delivery.
- The exact successful Beacon reference archive was inspected: SHA-256 `856729c69788cb15340513ee3e911697d1485b66681646e4e5ce860ad3a9db5f`; plural `AchievementsIconsMappings.csv`, flat icons, CRC pass.
- Styled review scaffold generated and checked. It explicitly reports no native capture evidence until genuine final-APK records are added.

These Python fixtures use synthetic PNGs in temporary test directories to challenge the validator. They are not Android play, runtime screenshots or acceptance evidence. The achievement ZIP receipt is authoritative for its current bytes; regenerate/recheck if the catalog or icon assets change.

## Pending coordinator acceptance

Actual final Android/Web export identities and per-artifact signature checks; native ordinary-touch gameplay, representative routes, success/failure and all app areas; pause/cold restart and save persistence; actual test-AdMob banner/interstitial/rewarded callback/dismissal observations; final phone/7-inch/10-inch screenshot sets; isolated browser play/reload; final source/privacy audit; exact-commit remote CI and any separately authorized hosting; final deliverable archive and Library result.

No physical-device testing, listening/haptic acceptance, production Play backend verification or Play Console import/publication is claimed. A checksum or capture manifest pass alone does not establish playable content or full application coverage. Read `docs/native-acceptance.json`, `docs/android-package-evidence.json` and final coordinator receipts when they exist; historical artifacts must remain distinguished from the final tested APK.

The substantive model configuration requested for this project is `gpt-6-astra` with ultra reasoning, as explicitly selected by the owner. Tool acceptance of a requested configuration and independently observable serving-model identity are different facts; no unexposed backend guarantee is asserted here.
