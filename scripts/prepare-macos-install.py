#!/usr/bin/env python3
"""Prepare a fresh macOS Data seed and signed root windows for sheng packaging."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tomllib

DEVICE = Path(__file__).resolve().parents[1]
ROOT = Path(os.environ.get('UNIXNU_ROOT') or
            (DEVICE / tomllib.loads((DEVICE / 'board.toml').read_text())['package']['unixnu'])).resolve()
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(DEVICE / 'scripts'))
from unixnu.cli import parser as cli_parser, prepare
from unixnu.config import Context
from unixnu.ipsw import Ipsw
from unixnu.userdata import disk_blocks, image_size
from root_release import write_context_snapshot


def emit_root_snapshot(ctx, target):
    if not target:
        return
    snapshot = write_context_snapshot(ctx, target)
    print(f"root inputs fingerprint {snapshot['fingerprint']} -> {target}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reuse-policies', action='store_true', help='use the selected profile\'s signed root headers and public key')
    parser.add_argument('--allow-new-seed', action='store_true',
                        help='explicit first-install: generate a new Data seed when none is preserved (also accepts UNIXNU_ALLOW_NEW_SEED=1)')
    parser.add_argument('--root-inputs', default=os.environ.get('UNIXNU_ROOT_INPUTS_PATH', ''),
                        help='write the deterministic userdata-root input snapshot/fingerprint to this path')
    args = parser.parse_args()
    allow_new_seed = (args.allow_new_seed or
                      os.environ.get('UNIXNU_ALLOW_NEW_SEED', '').strip().lower() in ('1', 'true', 'yes', 'on'))
    subprocess.run([sys.executable, str(DEVICE / 'scripts/extract-files.py'),
                    '--device', str(DEVICE)], check=True)
    subprocess.run([sys.executable, str(Path(__file__).resolve().parents[1] /
                                      'drivers/Ath12kWifi/tools/fetch-sources.py')], check=True)
    ctx = Context(cli_parser().parse_args(['build', 'kernel', '-D', str(Path(__file__).resolve().parents[1]),
                                      '--os', 'macos-27']))
    prepare(ctx, ['kernel'])
    source = Ipsw(ctx)
    runtime = ctx.work / 'runtime'
    runtime.mkdir(parents=True, exist_ok=True)
    seed = Path(ctx.args.data_ramdisk).expanduser().resolve() if ctx.args.data_ramdisk else runtime / 'data.dbr'
    if ctx.args.data_ramdisk and not seed.is_file():
        raise SystemExit(f'Preserved Data seed not found: {seed}')
    if not seed.exists():
        # A missing Actions cache must never regenerate a new Data UUID on a normal build. Creating a
        # seed is an explicit first-install operation only: --allow-new-seed or UNIXNU_ALLOW_NEW_SEED=1.
        if not allow_new_seed:
            raise SystemExit(
                f'No preserved Data seed at {seed}. A cache miss must not regenerate the Data UUID automatically. '
                'Restore the saved seed (Actions cache / runtime/data.dbr) or pass an existing installation with '
                '--data-ramdisk; for an explicit FIRST installation set UNIXNU_ALLOW_NEW_SEED=1 (or --allow-new-seed) '
                'and provide UNIXNU_LAB_PASSWORD.')
        password = os.environ.get('UNIXNU_LAB_PASSWORD', '')
        if not password or '\0' in password:
            raise SystemExit('Set UNIXNU_LAB_PASSWORD to create the macOS administrator account')
        subprocess.run(['sudo', sys.executable, str(ROOT / 'scripts/make-macos-data-seed.py'),
                        str(source.disk_image('OS')), str(seed), '--gib',
                        str(ctx.board['payload']['runtime']['data_gib']), '--skip-setup',
                        '--user-stdin', '--auto-login'],
                       input=json.dumps({'name': 'unixnu', 'password': password}).encode(), check=True)
        subprocess.run(['sudo', 'chown', str(os.getuid()), str(seed)], check=True)
    policies = ctx.work / 'policies'
    shipped_policies = ctx.device / 'scripts/policies' / ctx.work.parent.name
    if args.reuse_policies:
        def has_policy_files(base):
            return all((base / window['name'] / name).is_file()
                       for window in ctx.board['userdata']['windows']
                       for name in ('manifest.header.bin', 'trusted-key.bin', 'verification.json'))
        if not has_policy_files(policies) and not has_policy_files(shipped_policies):
            raise SystemExit('Import the selected boot image policies with scripts/import-root-policies.py before reusing them')
        print('Reusing the selected profile signed root policy inputs.')
        emit_root_snapshot(ctx, args.root_inputs)
        return
    policies.mkdir(parents=True, exist_ok=True)
    for window in ctx.board['userdata']['windows']:
        name = window['name']
        image = source.disk_image(window['component'])
        raw = runtime / f'{name}.raw'
        size = image_size(image)
        try:
            with raw.open('wb') as output:
                for block in disk_blocks(image, size):
                    output.write(block)
            volume = ctx.board['root'][name.lower() + '_volume_uuid']
            subprocess.run([sys.executable, str(ROOT / 'scripts/make-root-policies.py'),
                            '--tree', str(ctx.tree), '--output', str(policies),
                            '--window', f'{name}={raw}:{volume}'], check=True)
        finally:
            raw.unlink(missing_ok=True)
    emit_root_snapshot(ctx, args.root_inputs)


if __name__ == '__main__':
    main()
