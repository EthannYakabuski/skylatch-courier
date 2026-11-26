"""Adversarial packed runtime-data fixtures; no Godot/SDK or playback claims."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('runtime_pack', ROOT / 'tools/verify_web_export.py')
pack = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(pack)


class RuntimeDataTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(prefix='skylatch-runtime-data-')
        self.root = Path(self.folder.name)
        self.entries = {
            'game/catalog.json': b'{"achievements": []}\n',
            'platform/config.json': b'{"schema_version": 1}\n',
            'assets/audio/manifest.json': json.dumps({'music': {'menu': 'res://assets/audio/menu.ogg'}, 'sfx': {'tap': 'res://assets/audio/tap.ogg'}}).encode(),
            'assets/audio/menu.ogg.import': b'[remap]\npath="res://.godot/imported/menu.ogg-a.oggvorbisstr"\n',
            '.godot/imported/menu.ogg-a.oggvorbisstr': b'fixture, not real audio',
            'assets/audio/tap.ogg': b'fixture, not real audio',
        }
        for path in pack.RUNTIME_JSON_PATHS:
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(self.entries[path])

    def tearDown(self):
        self.folder.cleanup()

    def validate(self):
        return pack.runtime_json_contract(self.root, self.entries.__getitem__, self.entries)

    def test_exact_manifest_and_direct_or_imported_targets(self):
        receipt = self.validate()
        self.assertEqual(receipt['packed_audio_resource_count'], 2)
        self.assertFalse(receipt['audio_playback_or_listening_tested'])

    def test_missing_manifest_fails(self):
        del self.entries['assets/audio/manifest.json']
        with self.assertRaisesRegex(ValueError, 'Missing runtime JSON'):
            self.validate()

    def test_semantically_equal_but_different_packed_bytes_fail(self):
        self.entries['platform/config.json'] = b'{"schema_version":1}'
        with self.assertRaisesRegex(ValueError, 'differs from source bytes'):
            self.validate()

    def test_missing_audio_resource_fails(self):
        del self.entries['assets/audio/tap.ogg']
        with self.assertRaisesRegex(ValueError, 'Missing packed audio resource'):
            self.validate()

    def test_import_metadata_without_its_payload_fails(self):
        del self.entries['.godot/imported/menu.ogg-a.oggvorbisstr']
        with self.assertRaisesRegex(ValueError, 'Missing packed audio import target'):
            self.validate()

    def test_import_metadata_without_a_remap_target_fails(self):
        self.entries['assets/audio/menu.ogg.import'] = b'[remap]\n'
        with self.assertRaisesRegex(ValueError, 'Missing packed audio import target'):
            self.validate()

    def test_windows_import_line_endings_preserve_the_same_target(self):
        self.entries['assets/audio/menu.ogg.import'] = self.entries['assets/audio/menu.ogg.import'].replace(b'\n', b'\r\n')
        self.assertEqual(self.validate()['packed_audio_resource_count'], 2)


if __name__ == '__main__':
    unittest.main(verbosity=2)
