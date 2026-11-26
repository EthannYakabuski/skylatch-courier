"""Run callback fixtures in a fresh project and user-data sandbox, without owner saves."""
from pathlib import Path
from datetime import datetime, timezone
import argparse, json, os, re, shutil, subprocess, uuid

parser = argparse.ArgumentParser()
parser.add_argument('--godot', required=True)
args = parser.parse_args()
root = Path(__file__).resolve().parents[2]
work = root / 'build' / ('platform-tests-' + uuid.uuid4().hex[:12])
work.mkdir(parents=True)
(work / 'userdata').mkdir()
(work / 'config').mkdir()
(work / 'fixture-storage').mkdir()
(work / 'fixture-storage/.gdignore').touch()
(root / 'build/.gdignore').touch()
for folder in ('addons', 'platform'):
    shutil.copytree(root / folder, work / folder, ignore=shutil.ignore_patterns('*.aar', '*.import', '__pycache__'))
(work / 'project.godot').write_text('''config_version=5
[application]
config/name="Skylatch Courier Platform Fixtures"
run/main_scene="res://platform/tests/test_services.tscn"
[autoload]
GodotPlayGameServices="*res://addons/GodotPlayGameServices/scripts/autoloads/godot_play_game_services.gd"
[rendering]
renderer/rendering_method="gl_compatibility"
''', encoding='utf-8')
env = os.environ.copy()
env['APPDATA'] = str(work / 'userdata')
env['LOCALAPPDATA'] = str(work / 'userdata')
env['XDG_DATA_HOME'] = str(work / 'userdata')
env['XDG_CONFIG_HOME'] = str(work / 'config')
env['SKYLATCH_PLATFORM_FIXTURE_ROOT'] = str(work.resolve())
commands = [
    [args.godot, '--log-file', str((work / 'import.engine.log').resolve()), '--headless', '--path', str(work), '--editor', '--import', '--quit'],
    [args.godot, '--log-file', str((work / 'fixtures.engine.log').resolve()), '--headless', '--path', str(work), '--quit-after', '600'],
]
results = []
for index, command in enumerate(commands):
    started = datetime.now(timezone.utc).isoformat()
    process = subprocess.Popen(command, env=env, cwd=work, text=True, encoding='utf-8', errors='replace', stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    ownership = {'pid': process.pid, 'command': command, 'started_utc': started, 'status': 'running', 'control_actions': []}
    control_path = work / f'{index}.process.json'
    control_path.write_text(json.dumps(ownership, indent=2), encoding='utf-8')
    print(f'Owned platform fixture process: {process.pid}; stage={index}; project={work}', flush=True)
    try:
        stdout, stderr = process.communicate(timeout=180)
    except subprocess.TimeoutExpired:
        process.kill()
        ownership['control_actions'].append('Killed this runner-owned child after its 180-second timeout')
        stdout, stderr = process.communicate(timeout=30)
        ownership['status'] = 'timeout'
    else:
        ownership['status'] = 'exited'
    ownership['exit_code'] = process.returncode
    ownership['finished_utc'] = datetime.now(timezone.utc).isoformat()
    control_path.write_text(json.dumps(ownership, indent=2), encoding='utf-8')
    run = subprocess.CompletedProcess(command, process.returncode, stdout, stderr)
    (work / f'{index}.stdout.txt').write_text(run.stdout, encoding='utf-8')
    (work / f'{index}.stderr.txt').write_text(run.stderr, encoding='utf-8')
    results.append({'command': command, 'returncode': run.returncode, 'stdout': run.stdout, 'stderr': run.stderr})
    print(run.stdout[-2000:])
    print(run.stderr[-10000:])
    known_host_warning = 'ERROR: Failed to read the root certificate store.'
    engine_log = Path(command[command.index('--log-file') + 1])
    if not engine_log.is_file():
        raise SystemExit('Missing explicit writable engine log')
    engine_output = engine_log.read_text(encoding='utf-8', errors='replace')
    errors = [line for line in (run.stdout + '\n' + run.stderr + '\n' + engine_output).splitlines() if any(marker in line for marker in ('ERROR:', 'SCRIPT ERROR', 'Parse Error', 'Assertion failed', 'ObjectDB instances leaked', 'resources still in use at exit', 'Pages in use exist at exit')) and line.strip() != known_host_warning]
    if run.returncode or errors:
        raise SystemExit(run.returncode or 1)
    if index == 1:
        markers = re.findall(r'PLATFORM_FIXTURES (\{[^\n]+\})', run.stdout)
        receipt = json.loads(markers[0]) if len(markers) == 1 else {}
        if not isinstance(receipt.get('checks'), int) or receipt['checks'] <= 0 or receipt.get('failures') != [] or receipt.get('native_sdk_proof') is not False:
            raise SystemExit('Missing or failing fixture receipt')
(work / 'result.json').write_text(json.dumps(results, indent=2), encoding='utf-8')
print(f'Platform fixture evidence: {work}')
