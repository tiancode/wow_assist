"""Back up settings and selected add-ons, install the packages, and verify the copied files."""
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo
import argparse
import fcntl
import hashlib
import json
import os
import re
import shutil
import tempfile

CLIENT = Path('/home/tianshuai/Games/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_')
ADDONS = ['NaiMaAssist', 'GTFO', 'DBM-Core', 'DBM-GUI', 'DBM-StatusBarTimers', 'DBM-VPVEM', 'DBM-Party-Vanilla', 'DBM-Party-Forever']
CUSTOM_ADDONS = ['NaiMaAssist', 'WoWMCP', 'AuctionScanForever', 'BigFootWorldJoin']
LOCAL_ADDONS = set(CUSTOM_ADDONS)


def supports_forever(source):
    for toc in source.glob('*.toc'):
        for line in toc.read_text(encoding='utf-8-sig', errors='replace').splitlines():
            field, _, versions = line.partition(':')
            if re.fullmatch(r'##\s*Interface', field.strip(), re.IGNORECASE):
                if '16001' in (value.strip() for value in versions.split(',')):
                    return True
    return False


def _validate_addon(name, source, target):
    if source.is_symlink() or target.is_symlink():
        raise SystemExit(f'{name}: unexpected symlink')
    for entry in source.rglob('*'):
        relative = entry.relative_to(source)
        if entry.is_symlink() or (target / relative).is_symlink():
            raise SystemExit(f'{name}/{relative}: unexpected symlink')
    if not supports_forever(source):
        raise SystemExit(f'{name}: missing Forever 16001 interface declaration')


def _create_backup(base, client, manifest_path, stamp):
    backup = base / 'backups' / stamp
    try:
        backup.mkdir(parents=True)
    except FileExistsError:
        backup = Path(tempfile.mkdtemp(prefix=stamp + '-', dir=backup.parent))
    if manifest_path.exists():
        shutil.copy2(manifest_path, backup / 'install-manifest-before.json')
    if (client / 'WTF').exists():
        shutil.copytree(client / 'WTF', backup / 'WTF', ignore=shutil.ignore_patterns('*.lock'))
    return backup


def _copy_and_verify(name, source, target, backup):
    if target.exists():
        shutil.copytree(target, backup / 'AddOns' / name, symlinks=True)
    # Merge to preserve files absent from the package.
    shutil.copytree(source, target, dirs_exist_ok=True)
    hashes = {}
    for entry in source.rglob('*'):
        if entry.is_file():
            relative = entry.relative_to(source)
            expected = hashlib.sha256(entry.read_bytes()).hexdigest()
            if hashlib.sha256((target / relative).read_bytes()).hexdigest() != expected:
                raise SystemExit(f'Copy verification failed: {name}/{relative}')
            hashes[str(relative)] = expected
    return {'files': len(hashes), 'sha256': hashes}


def _write_json_atomic(path, payload):
    pending = tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=path.parent, delete=False)
    try:
        with pending:
            json.dump(payload, pending, ensure_ascii=False, indent=2)
            pending.write('\n')
        Path(pending.name).replace(path)
    finally:
        Path(pending.name).unlink(missing_ok=True)


def install(base, client, selected):
    # Full and custom-only installs share a manifest and destination.
    lock = os.open(base, os.O_RDONLY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        _install_selected(base, client, selected)
    finally:
        os.close(lock)


def _install_selected(base, client, selected):
    if not (client / 'Wow.exe').is_file():
        raise SystemExit(f'WoW executable not found in {client}')
    destination = client / 'Interface/AddOns'
    sources = {name: base / name if name in LOCAL_ADDONS else base / 'staging/AddOns' / name for name in selected}
    for name, source in sources.items():
        _validate_addon(name, source, destination / name)

    manifest_path = base / 'install-manifest.json'
    previous = json.loads(manifest_path.read_text(encoding='utf-8')) if manifest_path.exists() else {}
    stamp = datetime.now(ZoneInfo('Asia/Shanghai')).strftime('%Y%m%d-%H%M%S')
    backup = _create_backup(base, client, manifest_path, stamp)

    manifest = {
        'date': stamp, 'client': str(client), 'backup': str(backup), 'updated_addons': selected,
        'addons': previous.get('addons', {}) if previous.get('client') == str(client) else {},
    }
    for name, source in sources.items():
        record = _copy_and_verify(name, source, destination / name, backup)
        manifest['addons'][name] = record
        print(f"Installed and verified {name}: {record['files']} files")
    _write_json_atomic(manifest_path, manifest)
    print('Backup:', backup)


def build_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument('--custom-only', dest='selected', action='store_const', const=['NaiMaAssist'],
                       help='Update only NaiMaAssist')
    group.add_argument('--mcp-only', dest='selected', action='store_const', const=['WoWMCP'],
                       help='Install only the read-only WoW MCP state panel')
    group.add_argument('--auctions-only', dest='selected', action='store_const', const=['AuctionScanForever'],
                       help='Install only the auction house scanner')
    group.add_argument('--worldchat-only', dest='selected', action='store_const', const=['BigFootWorldJoin'],
                       help='Install only the BigFoot world channel auto-join addon')
    group.add_argument('--all-custom', dest='selected', action='store_const', const=list(CUSTOM_ADDONS),
                       help='Install all four local custom addons with a single backup and SHA-256 verification pass')
    return parser


def parse_args(argv=None):
    args = build_parser().parse_args(argv)
    return list(args.selected or ADDONS)


if __name__ == '__main__':
    install(Path(__file__).resolve().parents[1], CLIENT, parse_args())
