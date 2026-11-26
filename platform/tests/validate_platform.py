"""Validate inactive service configuration and optionally packaged native ELF ABIs."""
from pathlib import Path
import argparse, hashlib, importlib.util, json, re, struct, zipfile
import fnmatch

parser = argparse.ArgumentParser()
parser.add_argument('--artifact', type=Path)
args = parser.parse_args()
root = Path(__file__).resolve().parents[2]
config = json.loads((root / 'platform/config.json').read_text(encoding='utf-8'))
catalog = json.loads((root / 'game/catalog.json').read_text(encoding='utf-8'))
presets = (root / 'export_presets.cfg').read_text(encoding='utf-8')
assert len(catalog['achievements']) == 20 and len(catalog['leaderboards']) == 3
for row in catalog['achievements']:
    assert row['type'] in ('STANDARD', 'INCREMENTAL'), row['id']
    assert isinstance(row['threshold'], int) and row['threshold'] > 0, row['id']
    if row['type'] == 'INCREMENTAL':
        assert isinstance(row['steps'], int) and 2 <= row['steps'] <= 2000000000, row['id']
        assert row['steps'] == row['threshold'], 'Current catalog uses one metric unit per incremental step'
    else:
        assert row.get('steps', 0) in (0, None, ''), row['id']
assert config['schema_version'] == 1
assert config['admob']['test_mode'] is True
assert all(config['admob'][kind + '_unit_id'] == '' for kind in ('banner','interstitial','rewarded')), 'Production unit placeholders must remain blank'
project = (root / 'project.godot').read_text(encoding='utf-8')
assert 'general/android/app_id="ca-app-pub-3940256099942544~3347511713"' in project, 'Operative manifest app ID must be Google sample'
autoloads = re.findall(r'^([A-Za-z][A-Za-z0-9_]*)="\*res://.*"$', project, re.M)
assert 'GodotPlayGameServices' in autoloads and 'Services' in autoloads
assert autoloads.index('GodotPlayGameServices') < autoloads.index('Services'), 'Native wrapper autoload must precede adapter'
assert config['admob']['app_id'] == 'ca-app-pub-3940256099942544~3347511713'
assert config['play_games']['enabled'] is False and config['play_games']['game_id'] == ''
for section in ('achievements', 'leaderboards'):
    assert set(config['play_games'][section]) == {row['id'] for row in catalog[section]}, section
    assert all(value == '' for value in config['play_games'][section].values()), section
for index in (0, 2):
    block = presets.split(f'[preset.{index}.options]')[1].split('[preset.')[0]
    for required in ('gradle_build/use_gradle_build=true', 'gradle_build/min_sdk="24"', 'gradle_build/target_sdk="36"',
                     'architectures/arm64-v8a=true', 'architectures/x86_64=true', 'architectures/x86=true',
                     'package/unique_name="com.piledrivegames.skylatchcourier"', 'godot_play_game_services/game_id=""'):
        assert required in block, required
assert 'gradle_build/export_format=1' in presets.split('[preset.1]')[0]
web = presets.split('[preset.1.options]')[1].split('[preset.2]')[0]
assert 'variant/thread_support=false' in web
runtime_json_paths = {'game/catalog.json', 'platform/config.json', 'assets/audio/manifest.json'}
discovered_json_paths = set()
for folder in ('game', 'platform'):
    for source in (root / folder).rglob('*.gd'):
        if 'tests' in source.relative_to(root).parts:
            continue
        discovered_json_paths.update(re.findall(r'FileAccess\.(?:get_file_as_string|open|file_exists)\(\s*"res://([^"\r\n]+\.json)"', source.read_text(encoding='utf-8')))
assert discovered_json_paths <= runtime_json_paths, 'New runtime FileAccess JSON needs an explicit packed contract: ' + str(discovered_json_paths - runtime_json_paths)
for include in re.findall(r'^include_filter="([^"]+)"$', presets, re.M):
    for path in runtime_json_paths:
        assert any(fnmatch.fnmatchcase(path, pattern) for pattern in include.split(',')), 'Missing runtime JSON export include: ' + path
assert 'package/unique_name="com.piledrivegames.skylatchcourier"' in presets
assert 'skylatch_platform_pending_v1.json' in (root / 'platform/services.gd').read_text(encoding='utf-8')
assert (root / 'android/.gdignore').exists(), 'Generated Android assets must never be scanned as project resources'
assert not list((root / 'addons/admob').rglob('admob_sample*')), 'unused sample translations must be absent'
ad_exporter = (root / 'addons/admob/android/bin/ads/poing_godot_admob_ads.gd').read_text(encoding='utf-8')
ads_sdk_versions = re.findall(r'com\.google\.android\.libraries\.ads\.mobile\.sdk:ads-mobile-sdk:([^"\s]+)', ad_exporter)
assert ads_sdk_versions == ['1.6.0'], 'Pin the SDK with the official earned-before-dismiss callback-order fix'
libraries = []
for path in sorted((root / 'addons').rglob('*.aar')):
    with zipfile.ZipFile(path) as archive:
        assert 'classes.jar' in archive.namelist(), path
    libraries.append({'path': path.relative_to(root).as_posix(), 'sha256': hashlib.sha256(path.read_bytes()).hexdigest()})
assert len(libraries) == 6, 'Expected PGS debug/release and Poing core+ads debug/release'
expected_libraries = json.loads((root / 'platform/plugin-binaries.json').read_text(encoding='utf-8'))['libraries']
assert {row['path']: row['sha256'] for row in libraries} == {row['path'] : row['sha256'] for row in expected_libraries}, 'Plugin binary hash mismatch'
report = {'configuration': 'pass', 'ads_sdk_version': ads_sdk_versions[0], 'catalog_achievements': len(catalog['achievements']), 'catalog_boards': len(catalog['leaderboards']), 'libraries': libraries}
if args.artifact:
    expected = {'arm64-v8a': (2, 183), 'x86_64': (2, 62), 'x86': (1, 3)}
    abis = {}
    with zipfile.ZipFile(args.artifact) as archive:
        specification = importlib.util.spec_from_file_location('skylatch_runtime_pack', root / 'tools/verify_web_export.py')
        runtime_pack = importlib.util.module_from_spec(specification)
        specification.loader.exec_module(runtime_pack)
        allowed_asset_prefixes = ('base/assets/', 'assetPackInstallTime/assets/') if args.artifact.suffix.lower() == '.aab' else ('assets/',)
        matching_prefixes = [prefix for prefix in allowed_asset_prefixes if prefix + 'platform/config.json' in archive.namelist()]
        assert len(matching_prefixes) == 1, 'Missing or ambiguous packaged Godot runtime asset location'
        asset_prefix = matching_prefixes[0]
        runtime_names = [name.removeprefix(prefix) for name in archive.namelist() for prefix in allowed_asset_prefixes if name.startswith(prefix)]
        forbidden = [name for name in runtime_names if runtime_pack.unwanted_runtime_entry(name)]
        assert not forbidden, 'Private or non-runtime asset in Android package: ' + ', '.join(forbidden)
        runtime_data = runtime_pack.runtime_json_contract(root, lambda path: archive.read(asset_prefix + path), [name.removeprefix(asset_prefix) for name in archive.namelist() if name.startswith(asset_prefix)])
        for name in archive.namelist():
            match = re.search(r'(?:^|/)lib/([^/]+)/([^/]+\.so)$', name)
            if not match:
                continue
            abi, library = match.groups()
            content = archive.read(name)
            assert content[:4] == b'\x7fELF', name
            endian = '<' if content[5] == 1 else '>'
            assert (content[4], struct.unpack_from(endian + 'H', content, 18)[0]) == expected[abi], name
            abis.setdefault(abi, set()).add(library)
    assert {'arm64-v8a', 'x86_64', 'x86'} <= set(abis), abis
    assert abis['x86'] <= abis['x86_64'], 'Every x86 native library requires its x86_64 counterpart'
    assert abis['arm64-v8a'] == abis['x86_64'], '64-bit native payloads must match'
    report['artifact'] = {'path': str(args.artifact), 'sha256': hashlib.sha256(args.artifact.read_bytes()).hexdigest(), 'native_libraries': {key: sorted(value) for key, value in abis.items()}, 'runtime_entries': len(runtime_names), 'forbidden_runtime_entries': forbidden, 'packed_configuration_and_catalog_match_source': True}
    report['artifact'].update(runtime_data)
print(json.dumps(report, indent=2))
