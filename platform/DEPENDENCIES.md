# Retained dependency provenance

Selected test-only platform infrastructure was adapted from the completed Cinderbrook Brigade prototype. Its gameplay, levels, save files, production configuration, service IDs, signing keys, build cache and runtime evidence were not copied. Skylatch Courier has its own package identity, profile path, catalog and receipts.

The two native plugins are Poing AdMob **5.1.0** and Godot Play Games Services **3.4.0**, retaining original notices. Six AARs are reused byte-for-byte from the verified local test integration and recorded in `plugin-binaries.json`; they are not claimed to be freshly downloaded or independently rebuilt. The recorded `matches_owner_supplied_bundle` describes the earlier provenance comparison: true for PGS; false for AdMob because that supplied source bundle did not contain AARs.

Retained patches: the AdMob editor registers existing Android dependencies without its optional iOS installer and preserves project settings on shutdown. Its exporter pins Google ads-mobile-sdk 1.6.0 for the rewarded callback-order correction. The PGS exporter keeps an explicit runtime autoload and emits no missing game-ID string reference when the ID is blank. Native AAR bytes are not modified. Irrelevant examples, download caches, generated `.import` files and iOS static libraries are omitted; source exporters required for plugin parsing remain.

Plugin original licenses are at `addons/admob/LICENSE` and `addons/GodotPlayGameServices/LICENSE`, with corresponding retained notices in LICENSES. New adapter changes retain the project's Apache-2.0 license. Current dependency/policy checks and their limits are described in `docs/PLATFORM_SETUP.md`.
