# Skylatch Courier: artwork and sound

This package separates bespoke promotional illustrations from runtime screenshots. The three illustration originals were created with the built-in image_gen tool; no paid API/Runway fallback was used. Every original is retained in assets/brand. No generated image is a gameplay capture.

The app icon, landscape feature and portrait splash share the adult postal courier: dark bob, brass goggles, saffron jacket, teal clothing, coral satchel and cream parcel. The miniature city uses coral roofs, turquoise waterways and warm garden details. Output size from image generation was recorded as returned, not assumed from the requested size. tools/prepare_art.py uses Windows System.Drawing only for store-size resampling/cropping; it does not repaint pixels. The untouched originals, output hashes and dimensions are recorded in assets/brand/art-manifest.json.

Twenty achievement icons and three leaderboard icons use an authored SVG postal-stamp family. Each goal has its own pictogram (parcels, neighborhoods, maps, an album, clouds, equipment, calendars and safe returns), with genuine Kenney UI stars and selected Kenney icon motifs. The SVGs are the editable source. Canonical runtime PNGs live in assets/achievements and assets/leaderboards; marketing copies are byte-identical. Names, descriptions and IDs come from game/catalog.json. Points and revealed states are proposed prototype values from that catalog, not claims about a Play backend. Default English is the only locale.

Original Kenney notices are copied without modification under assets/brand/LICENSES and assets/audio/LICENSES. Asset-relative source paths and hashes are retained; no private workstation paths belong in the public manifests.

## Music

Seven original sixteen-bar compositions were authored for this game, with independent melodies, chord progressions, bass parts, rhythmic arrangements and answer phrases. They are not renamed copies of another game's music. The menu is “Letters on the Windowsill”; the districts use “Sunporch Paper Planes”, “Canal Postcards”, “An Envelope in the Garden”, “Brass and Brown Paper”, “A Thousand Lantern Letters”, and “Above the Cloudpost”. Felt keyboard, wood/marimba, plucked tones, celesta and restrained brushed percussion keep the texture clear under rope and landing sounds.

The score is stereo 32 kHz Vorbis, roughly 33–44 seconds per loop. OGG streaming avoids allocating large uncompressed PCM loops in Web. tools/prepare_audio.py composes deterministic samples, encodes using existing libsndfile, normalizes OGG serial/CRC fields, and decodes each output for validation. Source waveforms peak below full scale; the actual decoded OGGs, channel counts, sample rates, duration, DC offset and boundary delta are recorded in assets/audio/validation.json. Eight supplied Kenney OGG effects are copied unchanged for tap, latch, release, deliver, stamp, win, fail and purchase.

This is signal and codec QA, not a human listening claim. Physical speaker/headphone balance, native audible playback and vibration require separate runtime acceptance. The UI must apply its persisted music/SFX settings and pause audio appropriately through application/ad lifecycle changes.

## Regeneration

Run prepare_audio.py with a Python environment containing NumPy and --sndfile pointing to an installed libsndfile library. Run prepare_art.py on Windows with --inkscape pointing to an installed Inkscape executable; store-size raster exports use System.Drawing. Both accept --kenney for the original supplied asset directory. Neither downloads dependencies or accesses production services. Re-rendering icons requires game/catalog.json to retain the actual stable IDs; unknown IDs intentionally fail until their artwork is authored.

Store drafts are in marketing/store. They distinguish local records from disabled production Play Games, use Google test-ad wording, and make no claim that no SDK data is collected. The final store screenshot set must use genuine tested-build captures with provenance, supplied by native acceptance rather than these art tools.


## Asset acceptance and corrected defects

Final asset checks are recorded in assets/brand/validation.json: 20 achievement PNGs and three leaderboard PNGs are distinct, 512 square, and byte-identical to their marketing copies. The three store illustrations have exact required dimensions, valid PNG bytes, substantial real image content and matching source/export hashes. All were visually inspected, as was the complete icon contact sheet. Original generated PNGs passed CRC and decoder verification.

Visual review caught an installed Inkscape loader failure that silently drew a missing-image symbol for the valid generated originals. Store-size export now uses Windows System.Drawing; the originals remain unchanged. A repeat check confirmed actual artwork rather than the symbol. Icon header/footer collisions were corrected, genuine Kenney star paths are embedded as vectors rather than enlarged low-resolution image surfaces, and border resampling uses mirrored edge sampling. The earlier Python stderr decoding issue is corrected with explicit UTF-8 decoding.

All seven composed OGG loops and eight supplied OGG effects were decoded for signal/format validation. Music had no clipped samples; worst measured decoded loop-boundary delta was 0.010649 full scale. Independently regenerating the menu PCM reproduced its recorded SHA256. Codec/runtime/listening claims remain separate: audible native playback, physical speakers/headphones and haptics are not established by these checks.
