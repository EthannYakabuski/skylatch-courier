"""Render a truthful review from store copy, generated art and raw runtime evidence.

This tool writes only review/index.html and review/review-manifest.json. It never
deploys, creates screenshots, changes pixels or changes the exported Web game.
"""
from __future__ import annotations

import argparse
from html import escape
import json
from pathlib import Path

from build_achievement_import import require
from validate_store import REQUIRED_VIEWS, is_store_eligible, read_json, validate_captures

ROOT = Path(__file__).resolve().parents[1]


def esc(value: object) -> str:
    return escape(str(value), quote=True)


def prepare_context(staging: bool = False, play_exists: bool = False) -> dict:
    listing = read_json(ROOT / "marketing/store/listing-en-US.json")
    cards = read_json(ROOT / "marketing/store/selling-cards.json").get("cards", [])
    require(len(cards) == 3 and all(isinstance(c, dict) and c.get("title") and c.get("body") for c in cards), "Three described selling cards required")
    integrity = validate_captures(staging=staging, root=ROOT)
    manifest_path = ROOT / "marketing/screenshots/provenance.json"
    manifest = read_json(manifest_path) if manifest_path.is_file() else {}
    final_source = manifest.get("final_source_id")
    captures = [item for item in manifest.get("captures", [])
                if item.get("source_id") == final_source and item.get("view") in REQUIRED_VIEWS
                and is_store_eligible(item)]
    # Filter before deduplication so retained QA evidence cannot hide a clean view.
    # All original captures remain in the provenance manifest and are validated.
    unique = {}
    for item in captures:
        unique.setdefault((item["profile"], item["view"]), item)
    captures = [unique[key] for key in sorted(unique)]
    native_path = ROOT / "docs/native-acceptance.json"
    native = read_json(native_path) if native_path.is_file() else None
    return {"listing": listing, "cards": cards, "integrity": integrity,
            "captures": captures, "native": native, "play_exists": play_exists,
            "staging": staging, "final_source_id": final_source}


TEMPLATE = '''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Skylatch Courier · Prototype review</title><meta name="description" content="Hold to swing. Lift to fly. Land to deliver. A cozy rooftop courier arcade prototype.">
<meta name="theme-color" content="#12393d"><link rel="icon" href="__ROOT__marketing/app-icon-512.png">
<style>
:root{color-scheme:light;--paper:#fff5df;--ink:#143b3c;--soft:#416469;--accent:#ec774f;--mint:#b5e4c8;--line:#cbd5bc}*{box-sizing:border-box}html{scroll-behavior:smooth}body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.6 system-ui,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}a{color:inherit}a:focus-visible,button:focus-visible{outline:3px solid var(--accent);outline-offset:5px}.wrap{width:min(1160px,calc(100% - 40px));margin:auto}header{padding:24px 0;display:flex;align-items:center;justify-content:space-between;gap:20px}.brand{display:flex;align-items:center;gap:12px;font-weight:850;text-decoration:none;letter-spacing:.02em}.brand img{width:48px;height:48px;border-radius:14px}.stamp{border:1px solid var(--line);padding:7px 12px;font-size:11px;font-weight:750;letter-spacing:.1em;text-transform:uppercase}.hero{padding:24px 0 48px;display:grid;grid-template-columns:1fr;gap:24px}.eyebrow{font-size:12px;font-weight:800;letter-spacing:.14em;text-transform:uppercase;color:#a94b2e}h1{font-size:clamp(48px,7.5vw,90px);line-height:.98;letter-spacing:-.06em;max-width:930px;margin:18px 0 22px}h2{font-size:clamp(30px,4vw,48px);line-height:1.08;letter-spacing:-.04em;margin:10px 0 20px}h3{font-size:24px;line-height:1.2;letter-spacing:-.03em;margin:10px 0 14px}p{margin:0 0 20px}.lede{font-size:21px;max-width:790px;color:var(--soft)}.actions{display:flex;gap:12px;flex-wrap:wrap;margin:24px 0}.button{min-height:48px;padding:12px 22px;border-radius:99px;background:var(--ink);color:var(--paper);font-weight:750;text-decoration:none;display:inline-flex;align-items:center;justify-content:center;font-size:14px}.button.secondary{background:transparent;color:var(--ink);border:1px solid var(--ink)}.facts{display:flex;gap:8px;flex-wrap:wrap}.facts span{font-size:12px;font-weight:650;padding:6px 11px;background:#eee8cb;border-radius:50px}.hero figure{margin:12px 0 0}.hero figure img{display:block;width:100%;height:auto;border-radius:28px}.quiet,figcaption{font-size:12px;color:var(--soft)}figcaption{margin-top:10px}section{padding:48px 0;border-top:1px solid var(--line)}.cards{display:grid;grid-template-columns:repeat(3,1fr);gap:18px}.card{border:1px solid var(--line);border-radius:20px;padding:26px;background:#fff9ed}.card p{font-size:15px;color:var(--soft);margin:0}.loop{display:grid;grid-template-columns:.7fr 1fr;gap:60px;align-items:center}.splash{margin:0;max-width:350px}.splash img{width:100%;height:auto;border-radius:24px;box-shadow:0 20px 50px #143b3c20}.steps{list-style:none;padding:0;counter-reset:step}.steps li{position:relative;padding:0 0 24px 50px;color:var(--soft);counter-increment:step}.steps li:before{content:counter(step);width:32px;height:32px;border-radius:50%;background:var(--mint);position:absolute;left:0;top:2px;text-align:center;line-height:32px;color:var(--ink);font-weight:800}.steps strong{display:block;color:var(--ink);font-size:19px}.split{display:grid;grid-template-columns:1fr 1fr;gap:24px}.split article{border:1px solid var(--line);border-radius:20px;padding:28px}.split p,.split li{color:var(--soft);font-size:15px}.badges{display:flex;gap:16px;flex-wrap:wrap}.badges img{width:80px;height:80px;border-radius:14px}.status{padding:20px 24px;border-left:4px solid var(--accent);background:#f5e7c7;margin:24px 0}.status p{margin:6px 0 0;font-size:14px;color:var(--soft)}.filters{display:flex;gap:10px;flex-wrap:wrap;margin:24px 0}.filters button{font:700 13px system-ui;border:1px solid var(--ink);background:transparent;color:var(--ink);border-radius:30px;padding:11px 18px;cursor:pointer}.filters button[aria-pressed=true]{background:var(--ink);color:var(--paper)}.gallery{display:grid;grid-template-columns:repeat(3,1fr);gap:24px}.capture{margin:0}.capture img{display:block;width:100%;height:auto;border:1px solid var(--line);border-radius:18px;background:var(--ink)}.capture[hidden]{display:none}.capture strong,.capture span{display:block}.capture strong{font-size:13px}.capture span{font-size:11px;margin-top:4px}.pending{grid-column:1/-1;border:1px dashed var(--line);border-radius:18px;padding:28px;color:var(--soft)}footer{padding:30px 0 45px;border-top:1px solid var(--line);font-size:12px;color:var(--soft);display:flex;gap:20px;justify-content:space-between;flex-wrap:wrap}details{margin-top:24px}summary{cursor:pointer;font-weight:700}details p{margin-top:12px;color:var(--soft);font-size:14px}@media(max-width:740px){.wrap{width:calc(100% - 28px)}.stamp{display:none}.hero{padding-top:8px}.cards,.split{grid-template-columns:1fr}.loop{grid-template-columns:1fr;gap:30px}.splash{margin:auto;max-width:275px}.gallery{grid-template-columns:repeat(2,1fr);gap:14px}section{padding:34px 0}.hero figure img{border-radius:16px}.card{padding:22px}}@media(prefers-reduced-motion:reduce){html{scroll-behavior:auto}}
</style></head><body><div class="wrap"><header><a class="brand" href="#"><img src="__ROOT__marketing/app-icon-512.png" alt="">SKYLATCH COURIER</a><span class="stamp">Android prototype · 25 November 2026</span></header>
<main><div class="hero"><div><span class="eyebrow">Good things come by rooftop</span><h1>A little leap.<br>A lovely delivery.</h1><p class="lede">Hold to swing, lift to fly, and land a parcel on a glowing rooftop. A tiny city lights up one satisfying delivery at a time.</p><div class="actions">__PLAY__<a class="button secondary" href="#runtime">See genuine runtime captures</a></div><div class="facts"><span>60 authored routes</span><span>Six skyline districts</span><span>One-finger controls</span><span>Offline local progress</span></div></div><figure><img src="__ROOT__marketing/feature-graphic-1024x500.png" width="1024" height="500" alt="Original Skylatch Courier key art: a saffron courier crossing a warm miniature city."><figcaption>Generated promotional illustration. This is artwork; the runtime gallery below uses captured game pixels.</figcaption></figure></div>
<section aria-label="Three reasons to play"><div class="cards">__CARDS__</div></section>
<section class="loop"><figure class="splash"><img src="__ROOT__marketing/splash-1080x1920.png" width="1080" height="1920" alt="Skylatch Courier portrait splash illustration" loading="lazy"><figcaption>Generated portrait splash artwork.</figcaption></figure><div><span class="eyebrow">The whole loop fits in your hand</span><h2>Latch. Arc. Deliver.</h2><ol class="steps"><li><strong>Hold to swing.</strong>Grip the highlighted forward anchor. Read the rooftop ahead as the rope pulls taut.</li><li><strong>Lift to fly.</strong>Release into an arc, catch optional Stamps, and aim for a soft landing.</li><li><strong>Land to deliver.</strong>Stamp the parcel, light up the neighborhood and bring your earnings home.</li></ol><p class="quiet">From Sunporch Row to Cloudpost Summit, the city's sky posts keep neighbors connected. A good courier learns every little shortcut.</p></div></section>
<section id="runtime"><span class="eyebrow">Actual build evidence</span><h2>A view from the rooftops.</h2><p class="lede">Unmodified Android framebuffer images, tied to the final tested APK. Emulator layouts are identified explicitly and do not establish physical-device performance.</p>__STATUS__<div class="filters" role="group" aria-label="Screenshot display profile"><button data-profile="phone" aria-pressed="true">Phone</button><button data-profile="tablet7" aria-pressed="false">7-inch layout</button><button data-profile="tablet10" aria-pressed="false">10-inch layout</button></div><div class="gallery">__GALLERY__</div><p class="quiet" style="margin-top:24px">Select any image to inspect its original pixels. Screenshot integrity and gameplay acceptance are separate checks.</p></section>
<section><div class="split"><article><span class="eyebrow">A city worth learning</span><h3>Grow your courier craft.</h3><p>Campaign routes, a seeded Daily dispatch and Endless Post offer different ways to travel. Earn Stamps and courier XP, improve five bounded equipment branches and collect twenty illustrated achievements.</p><div class="badges"><img src="__ROOT__marketing/achievements/first_post.png" alt="First Post achievement"><img src="__ROOT__marketing/achievements/first_constellation.png" alt="First Constellation achievement"><img src="__ROOT__marketing/achievements/senior_courier.png" alt="Senior Courier achievement"></div></article><article><span class="eyebrow">Monetization</span><h3>A pause between deliveries.</h3><ul><li>Banner space on Home and results.</li><li>Interstitial opportunity after every third durably settled round, when choosing Next/Replay/Retry, leaving a failed run, or returning from a Daily/Endless result.</li><li>One explicitly chosen rewarded second chance after failure. An earned SDK callback is required; the player resumes afterward.</li><li>Ordinary retries stay available when ads are unavailable.</li></ul><p>Google test ad IDs only. Production Play Games IDs are blank and disabled. Web play keeps local progress and grants no pretend ad rewards.</p></article></div><details><summary>Technical and release notes</summary><p>Godot 4.5.1 Compatibility; scenic 3D with deterministic movement in a 2D plane; Kenney models and UI; generated brand illustrations; original music and Kenney sound effects. Physical-device performance, production services, release signing, final consent/audience settings and Play Console acceptance require separate release work. This review neither imports nor publishes anything. Website assembly does not enable hosting.</p><p><a href="__ROOT__docs/ACHIEVEMENT_IMPORT.md">Achievement import instructions</a> · <a href="__ROOT__docs/NATIVE_TEST_PLAN.md">Native acceptance plan</a> · <a href="__ROOT__marketing/store/privacy-data-draft.md">Privacy and data draft</a></p></details></section></main>
<footer><span>Skylatch Courier · Original project Apache-2.0 · Kenney assets CC0</span><span>Prototype review · Android primary · Web secondary</span></footer></div>
<script>const tabs=[...document.querySelectorAll('[data-profile]')],shots=[...document.querySelectorAll('.capture')];function select(p){tabs.forEach(t=>t.setAttribute('aria-pressed',String(t.dataset.profile===p)));shots.forEach(s=>s.hidden=s.dataset.captureProfile!==p)}tabs.forEach(t=>t.addEventListener('click',()=>select(t.dataset.profile)));select('phone');if(location.protocol==='file:'){document.querySelectorAll('[data-play]').forEach(a=>{a.textContent='Web play requires HTTP';a.removeAttribute('href')})}</script></body></html>'''


def render(context: dict, destination: str = "review") -> tuple[str, dict]:
    require(destination in ("review", "public"), "Unknown review destination")
    prefix = "../" if destination == "review" else ""
    captures = [item for item in context["captures"] if is_store_eligible(item)]
    cards = "".join(f'<article class="card"><span class="eyebrow">0{i + 1}</span><h3>{esc(card["title"])}</h3><p>{esc(card["body"])}</p></article>' for i, card in enumerate(context["cards"]))
    gallery = []
    for item in captures:
        origin = "Physical Android device" if item["physical_device"] else "Android emulator; logical display profile"
        gallery.append(f'<figure class="capture" data-capture-profile="{esc(item["profile"])}"><a href="__ROOT__{esc(item["path"])}" target="_blank" rel="noopener"><img src="__ROOT__{esc(item["path"])}" alt="{esc(item["description"])}" width="{item["width"]}" height="{item["height"]}" loading="lazy"></a><figcaption><strong>{esc(item["description"])}</strong><span>{esc(origin)} · {item["width"]} × {item["height"]}</span></figcaption></figure>')
    gallery_html = "".join(gallery) or '<p class="pending">Native screenshot evidence is pending. No static mockup or generated image is presented as gameplay.</p>'
    integrity = context["integrity"]
    native = context["native"]
    native_status = esc(native.get("status", "RECORDED")) if native else "NOT RECORDED"
    receipt_link = '<p><a href="__ROOT__docs/native-acceptance.json">Read the artifact-specific acceptance receipt and limitations</a></p>' if native else ""
    status = f'<div class="status"><strong>Capture integrity: {esc(integrity["status"])} · Native acceptance receipt: {native_status}</strong><p>{len(captures)} store-eligible final-APK images selected. Required coverage: six different views on each of phone, logical 7-inch and logical 10-inch profiles.</p>{receipt_link}</div>'
    play = '<a class="button" data-play href="__ROOT__play/index.html">Play the Web prototype →</a>' if context["play_exists"] else '<span class="button">Local Android prototype</span>'
    output = TEMPLATE.replace("__CARDS__", cards).replace("__GALLERY__", gallery_html).replace("__STATUS__", status).replace("__PLAY__", play).replace("__ROOT__", prefix)
    require(not any(marker in output for marker in ("__CARDS__", "__GALLERY__", "__STATUS__", "__PLAY__", "__ROOT__")), "Unresolved review template")
    manifest = {"game": "Skylatch Courier", "staging": context["staging"], "capture_integrity": integrity,
                "gallery_paths": [item["path"] for item in captures],
                "screenshots_modified": False, "native_acceptance_receipt": "docs/native-acceptance.json" if native else None,
                "native_acceptance_status": native.get("status") if native else "NOT_RECORDED",
                "generated_art_is_gameplay_evidence": False, "web_link_present": context["play_exists"],
                "hosting_settings_changed": False, "assembly_is_deployment": False}
    return output, manifest


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--staging", action="store_true")
    parser.add_argument("--check", action="store_true", help="Render in memory and compare committed review bytes")
    args = parser.parse_args()
    output, manifest = render(prepare_context(staging=args.staging))
    target = ROOT / "review"
    manifest_text = json.dumps(manifest, indent=2) + "\n"
    if args.check:
        require((target / "index.html").read_bytes() == output.encode("utf-8"), "Review HTML is stale")
        require((target / "review-manifest.json").read_bytes() == manifest_text.encode("utf-8"), "Review manifest is stale")
    else:
        target.mkdir(parents=True, exist_ok=True)
        (target / "index.html").write_text(output, encoding="utf-8", newline="\n")
        (target / "review-manifest.json").write_text(manifest_text, encoding="utf-8", newline="\n")
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
