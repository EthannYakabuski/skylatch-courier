# Runtime capture inventory

These are unmodified Android emulator framebuffer images. Each capture is bound to its actual installed APK, display profile, acquisition time and raw image hash in `provenance.json`. Logical phone, 7-inch and 10-inch profiles are not physical-device testing.

The inventory preserves both visual acceptance evidence and the curated store selection. A capture with `store_eligible: false` is **QA evidence only** and must not be uploaded as a store screenshot. For example, a genuine results screen containing Google test-ad creative proves an advertising observation but is excluded from store selection. Its original pixels remain intact.

Use only eligible captures from the manifest's `final_source_id` for the store set. The generated review and its `review-manifest.json` identify the selected paths. The strict validator requires six eligible, distinct views for each profile: Home, route map, active gameplay, results, Workshop and Journal. Historical APK images cannot satisfy that requirement.

Clean offline captures, when recorded, are still real screens from the same APK. They do not establish online ad behavior; the separate native acceptance receipt records actual test-ad callback and dismissal observations. Generated app, splash and feature illustrations elsewhere in `marketing/` are promotional artwork, not gameplay captures.
