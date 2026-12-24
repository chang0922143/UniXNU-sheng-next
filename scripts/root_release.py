#!/usr/bin/env python3
"""Fingerprint and immutable release descriptors for the reusable userdata root image.

The ~16+ GiB userdata-root image (the OS/SystemOS/App disk windows plus their NAME.vroot hash tables)
only depends on system-side inputs: OS profile/IPSW window pins, the deterministic .vroot hash tables,
userdata partition geometry, root policy inputs and the Data seed identity/capacity.  Kernel, driver,
addon and bootloader changes do not touch those inputs, so a normal build must not regenerate,
recompress or re-upload the root image; instead it references the previously published immutable
release assets by URL + SHA-256.

Workflow:
  1. prepare-macos-install.py writes a deterministic snapshot (root-inputs.json) after it prepared the
     root policies/hash tables and runtime Data seed.
  2. `discover` looks through published releases for `root-index-<fingerprint>.json` (newest match);
     `plan` compares that index's fingerprint with the computed one and decides reuse/build
     (an explicit --force forces build even when a matching index exists).
  3. `finalize` writes release.lock.json, parts.json, root-index-<fingerprint>.json (new builds only)
     and SHA256SUMS.txt; for reuse it carries the old release's part URL/SHA references forward.
"""
import argparse
import datetime
import hashlib
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

SCHEMA = 1
MIB = 1 << 20
CHUNK = 8 * MIB
DEFAULT_PART_BYTES = 1800 * MIB
ROOT_FORMAT = 'SHNGROOT-v2'
INDEX_PREFIX = 'root-index-'


def sha256_file(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as handle:
        for chunk in iter(lambda: handle.read(CHUNK), b''):
            digest.update(chunk)
    return digest.hexdigest()


def canonical_bytes(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=True).encode('utf-8')


def fingerprint_for(snapshot):
    body = {key: value for key, value in snapshot.items() if key != 'fingerprint'}
    return hashlib.sha256(canonical_bytes(body)).hexdigest()


def read_json(path):
    return json.loads(Path(path).read_text())


def write_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def parse_bool(value):
    if isinstance(value, bool):
        return value
    return str(value or '').strip().lower() in ('1', 'true', 'yes', 'on')


def build_snapshot(board, *, device, tree, runtime_dir):
    """Build the deterministic root-image input snapshot from the merged board config and build tree.

    Only system-side inputs that actually determine the bytes of userdata-root.img are included.
    Kernel/driver/addon/UEFI changes, page size and RAM target are deliberately excluded.  Signed
    policy headers are excluded as well: they are re-signed with the tree's owner key and go into the
    boot payload, while the root image only carries the deterministic .vroot hash tables.
    """
    userdata = board.get('userdata') or {}
    root = board.get('root') or {}
    os_profile = (board.get('board') or {}).get('os_profile')
    windows = []
    for window in userdata.get('windows') or []:
        name = window['name']
        local = Path(tree) / 'build' / f'verified-root-{name}'
        vroot = local / 'hashes.bin'
        windows.append({
            'name': name,
            'component': window.get('component'),
            'optional': bool(window.get('optional', False)),
            'image_sha256': root.get(name.lower() + '_image_sha256'),
            'volume_uuid': root.get(name.lower() + '_volume_uuid'),
            'vroot_sha256': sha256_file(vroot) if vroot.is_file() else None,
            'vroot_bytes': vroot.stat().st_size if vroot.is_file() else None,
        })
    geometry = {key: userdata.get(key) for key in ('first_lba', 'last_lba', 'lba_bytes')}
    if all(isinstance(geometry[key], int) for key in ('first_lba', 'last_lba', 'lba_bytes')):
        geometry['capacity_bytes'] = (geometry['last_lba'] - geometry['first_lba'] + 1) * geometry['lba_bytes']
    else:
        geometry['capacity_bytes'] = None
    ipsw_source = board.get('ipsw') or {}
    ipsw = {key: ipsw_source.get(key) for key in
            ('url', 'product', 'version', 'build', 'device_class', 'chip_id', 'board_id')}
    runtime = Path(runtime_dir)
    seed = runtime / 'data.dbr'
    seed_record = {}
    inputs_path = runtime / 'inputs.json'
    if inputs_path.is_file():
        try:
            seed_record = read_json(inputs_path)
        except ValueError:
            seed_record = {}
    recorded_seed = ((seed_record.get('inputs') or {}).get('data_ramdisk') or {}).get('sha256')
    seed_file_sha = sha256_file(seed) if seed.is_file() else None
    data = {
        'data_gib': ((board.get('payload') or {}).get('runtime') or {}).get('data_gib'),
        'data_volume_uuid': seed_record.get('data_volume_uuid'),
        'seed_sha256': recorded_seed or seed_file_sha,
        'seed_file_sha256': seed_file_sha,
        'seed_bytes': seed.stat().st_size if seed.is_file() else None,
    }
    snapshot = {
        'schema': SCHEMA,
        'format': ROOT_FORMAT,
        'os_profile': os_profile,
        'ipsw': ipsw,
        'userdata': geometry,
        'windows': windows,
        'root': root,
        'data': data,
    }
    snapshot['fingerprint'] = fingerprint_for(snapshot)
    return snapshot


def write_context_snapshot(ctx, out_path):
    """Entry called by prepare-macos-install.py with a UniXNU Context."""
    snapshot = build_snapshot(ctx.board, device=ctx.device, tree=ctx.tree,
                              runtime_dir=Path(ctx.work) / 'runtime')
    write_json(out_path, snapshot)
    return snapshot


def missing_vroots(snapshot):
    return [window['name'] for window in snapshot.get('windows', []) if not window.get('vroot_sha256')]


def github_request(url, token, accept):
    headers = {
        'Authorization': f'Bearer {token}',
        'Accept': accept,
        'User-Agent': 'sheng-root-release',
        'X-GitHub-Api-Version': '2022-11-28',
    }
    request = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(request, timeout=120) as response:
        return response.read()


def cmd_discover(args):
    target = f'{INDEX_PREFIX}{args.fingerprint}.json'
    if args.releases_file:
        releases = read_json(args.releases_file)
        token = os.environ.get('GH_TOKEN') or os.environ.get('GITHUB_TOKEN') or ''
    else:
        token = os.environ.get('GH_TOKEN') or os.environ.get('GITHUB_TOKEN') or ''
        if not token:
            print('GH_TOKEN/GITHUB_TOKEN is required to look up published root assets', file=sys.stderr)
            return 2
        releases = []
        page = 1
        while True:
            url = f'https://api.github.com/repos/{args.repo}/releases?per_page=100&page={page}'
            batch = json.loads(github_request(url, token, 'application/vnd.github+json'))
            if not isinstance(batch, list):
                raise SystemExit(f'unexpected releases response for {args.repo}')
            releases.extend(batch)
            if len(batch) < 100:
                break
            page += 1
    for release in sorted(releases, key=lambda item: item.get('created_at') or '', reverse=True):
        if release.get('draft'):
            continue
        for asset in release.get('assets') or []:
            if asset.get('name') != target:
                continue
            if 'content' in asset:
                payload = asset['content']
                data = payload.encode('utf-8') if isinstance(payload, str) else json.dumps(payload).encode('utf-8')
            else:
                api_url = asset.get('url') or asset.get('browser_download_url')
                if not api_url:
                    continue
                if asset.get('url') and token:
                    data = github_request(asset['url'], token, 'application/octet-stream')
                else:
                    data = github_request(api_url, token, 'application/octet-stream')
            try:
                index = json.loads(data.decode('utf-8'))
            except ValueError:
                continue
            if (index.get('fingerprint') == args.fingerprint and index.get('complete', True) is not False
                    and index.get('parts')):
                write_json(args.out, index)
                print(f'found published root {target} in release {release.get("tag_name")}')
                return 0
    print(f'no published root index {target}')
    return 3


def cmd_plan(args):
    snapshot = read_json(args.snapshot)
    computed = fingerprint_for(snapshot)
    recorded = snapshot.get('fingerprint')
    if recorded and recorded != computed:
        raise SystemExit(f'{args.snapshot}: recorded fingerprint {recorded} does not match computed {computed}')
    snapshot['fingerprint'] = computed
    absent = missing_vroots(snapshot)
    if absent:
        raise SystemExit('root input snapshot has no .vroot hash table for window(s): ' + ', '.join(absent)
                         + '; prepare-macos-install.py must generate them before planning the root image')
    force = parse_bool(args.force)
    existing = None
    if args.existing and Path(args.existing).is_file():
        try:
            existing = read_json(args.existing)
        except ValueError:
            existing = None
    valid = False
    if existing:
        if existing.get('fingerprint') != computed:
            reason = 'system inputs changed (fingerprint differs from published root)'
        elif existing.get('complete', True) is False or not existing.get('parts'):
            reason = 'existing root index is incomplete'
        else:
            valid = True
            reason = 'published root matches fingerprint'
    else:
        reason = 'no published root exists for this fingerprint'
    if force:
        decision, reason = 'build', 'forced by explicit force_root_rebuild'
    elif valid:
        decision = 'reuse'
    else:
        decision = 'build'
    plan = {
        'schema': SCHEMA,
        'fingerprint': computed,
        'decision': decision,
        'reason': reason,
        'force': force,
        'existing': existing if valid else None,
    }
    if args.out:
        write_json(args.out, plan)
    if args.github_output:
        with Path(args.github_output).open('a') as output:
            output.write(f'fingerprint={computed}\n')
            output.write(f'decision={decision}\n')
            output.write(f'reuse={"true" if decision == "reuse" else "false"}\n')
            output.write(f'reason={reason}\n')
    print(f'root fingerprint {computed}: {decision} ({reason})')
    return 0


def split_file(path, out_dir, part_bytes, prefix):
    path, out_dir = Path(path), Path(out_dir)
    parts = []
    full = hashlib.sha256()
    total = 0
    index = 0
    handle = None
    part_hash = None
    part_name = None
    part_written = 0

    def close_part():
        nonlocal handle, part_hash, part_name, part_written, index
        if handle is not None:
            handle.close()
            parts.append({'name': part_name, 'bytes': part_written, 'sha256': part_hash.hexdigest()})
            handle = None
            part_hash = None
            part_name = None
            part_written = 0
            index += 1

    with path.open('rb') as source:
        while True:
            chunk = source.read(CHUNK)
            if not chunk:
                break
            full.update(chunk)
            total += len(chunk)
            position = 0
            while position < len(chunk):
                if handle is None:
                    part_name = f'{prefix}{index:02d}'
                    handle = (out_dir / part_name).open('wb')
                    part_hash = hashlib.sha256()
                    part_written = 0
                take = min(part_bytes - part_written, len(chunk) - position)
                data = chunk[position:position + take]
                handle.write(data)
                part_hash.update(data)
                part_written += take
                position += take
                if part_written == part_bytes:
                    close_part()
        close_part()
    if not parts:
        raise SystemExit(f'{path}: compressed root image is empty')
    return parts, full.hexdigest(), total


def cmd_finalize(args):
    artifacts = Path(args.artifacts)
    if not artifacts.is_dir():
        raise SystemExit(f'{artifacts}: artifacts directory not found')
    mode = args.mode
    if mode not in ('build', 'reuse', 'none'):
        raise SystemExit(f'--mode must be build, reuse or none, got {mode!r}')
    tag, repo = args.tag, args.repo
    release_url = f'https://github.com/{repo}/releases/tag/{tag}'

    def download_url(name):
        return f'https://github.com/{repo}/releases/download/{tag}/{name}'

    root_meta = None
    if mode == 'build':
        fingerprint = args.fingerprint
        if not fingerprint:
            raise SystemExit('--fingerprint is required for build mode')
        compressed = artifacts / 'userdata-root.img.zst'
        if not compressed.is_file():
            raise SystemExit(f'{compressed}: missing compressed root image for build mode')
        report_path = artifacts / 'userdata-root.json'
        report = read_json(report_path) if report_path.is_file() else {}
        parts, compressed_sha, compressed_bytes = split_file(
            compressed, artifacts, args.part_bytes, 'userdata-root.img.zst.part-')
        compressed.unlink()
        for part in parts:
            part['url'] = download_url(part['name'])
        root_meta = {
            'schema': SCHEMA,
            'fingerprint': fingerprint,
            'complete': True,
            'reused': False,
            'source_tag': tag,
            'source_release_url': release_url,
            'image_bytes': report.get('image_bytes'),
            'image_sha256': report.get('image_sha256'),
            'manifest_sha256': report.get('manifest_sha256'),
            'compressed_sha256': compressed_sha,
            'compressed_bytes': compressed_bytes,
            'part_bytes': args.part_bytes,
            'parts': parts,
            'rejoin': 'cat userdata-root.img.zst.part-* > userdata-root.img.zst',
            'decompress': 'zstd -d userdata-root.img.zst -o userdata-root.img',
        }
        if report_path.is_file():
            root_meta['report'] = {'name': report_path.name, 'bytes': report_path.stat().st_size,
                                   'sha256': sha256_file(report_path)}
        if args.snapshot and Path(args.snapshot).is_file():
            root_meta['inputs'] = read_json(args.snapshot)
        write_json(artifacts / f'{INDEX_PREFIX}{fingerprint}.json', root_meta)
    elif mode == 'reuse':
        fingerprint = args.fingerprint
        if not args.existing or not Path(args.existing).is_file():
            raise SystemExit('reuse mode requires --existing root index JSON')
        existing = read_json(args.existing)
        if existing.get('fingerprint') != fingerprint or not existing.get('parts'):
            raise SystemExit('existing root index does not match this fingerprint or has no parts')
        root_meta = dict(existing)
        root_meta['reused'] = True
        # Keep the old release's source_tag/source_release_url and part URLs/SHA-256 untouched.

    if root_meta is not None:
        parts_doc = {key: root_meta.get(key) for key in
                     ('schema', 'fingerprint', 'reused', 'source_tag', 'source_release_url',
                      'image_bytes', 'image_sha256', 'manifest_sha256', 'compressed_sha256',
                      'compressed_bytes', 'part_bytes', 'parts', 'rejoin', 'decompress')}
        if 'report' in root_meta:
            parts_doc['report'] = root_meta['report']
        write_json(artifacts / 'parts.json', parts_doc)

    descriptors = {'release.lock.json', 'parts.json', 'SHA256SUMS.txt'}

    def is_root_asset(name):
        return name.startswith('userdata-root') or name.startswith(INDEX_PREFIX)

    boot_artifacts = []
    for path in sorted(artifacts.iterdir(), key=lambda item: item.name):
        if path.is_file() and path.name not in descriptors and not is_root_asset(path.name):
            boot_artifacts.append({'name': path.name, 'bytes': path.stat().st_size,
                                   'sha256': sha256_file(path)})
    lock = {
        'schema': SCHEMA,
        'tag': tag,
        'repository': repo,
        'commit': args.commit,
        'created_at': args.created_at or datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
        'page_size': args.page_size,
        'ram': args.ram,
        'root_fingerprint': root_meta.get('fingerprint') if root_meta else None,
        'root': root_meta,
        'boot_artifacts': boot_artifacts,
        'descriptors': (['parts.json'] if root_meta is not None else []) + ['SHA256SUMS.txt'],
    }
    write_json(artifacts / 'release.lock.json', lock)
    files = sorted((path for path in artifacts.iterdir()
                    if path.is_file() and path.name != 'SHA256SUMS.txt'), key=lambda item: item.name)
    lines = [f'{sha256_file(path)}  {path.name}' for path in files]
    (artifacts / 'SHA256SUMS.txt').write_text('\n'.join(lines) + '\n')
    root_summary = 'none'
    if root_meta is not None:
        root_summary = (f'{root_meta["fingerprint"][:12]} {"reused from " + root_meta["source_tag"] if root_meta.get("reused") else "built"} '
                        f'({len(root_meta.get("parts") or [])} parts)')
    print(f'release descriptors written for {tag}: root={root_summary}, boot={len(boot_artifacts)} files')
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)

    discover = sub.add_parser('discover', help='find root-index-<fingerprint>.json in published releases')
    discover.add_argument('--repo', required=True)
    discover.add_argument('--fingerprint', required=True)
    discover.add_argument('--out', required=True)
    discover.add_argument('--releases-file', help='file with GitHub releases JSON (offline test)')
    discover.set_defaults(func=cmd_discover)

    plan = sub.add_parser('plan', help='compare fingerprint with existing index and decide reuse/build')
    plan.add_argument('--snapshot', required=True)
    plan.add_argument('--existing')
    plan.add_argument('--force', nargs='?', const='true', default='false')
    plan.add_argument('--out')
    plan.add_argument('--github-output')
    plan.set_defaults(func=cmd_plan)

    finalize = sub.add_parser('finalize', help='write release.lock.json, parts.json and SHA256SUMS.txt')
    finalize.add_argument('--artifacts', required=True)
    finalize.add_argument('--mode', required=True, choices=('build', 'reuse', 'none'))
    finalize.add_argument('--fingerprint', default='')
    finalize.add_argument('--existing')
    finalize.add_argument('--snapshot')
    finalize.add_argument('--tag', required=True)
    finalize.add_argument('--repo', required=True)
    finalize.add_argument('--commit', required=True)
    finalize.add_argument('--page-size', default='')
    finalize.add_argument('--ram', default='')
    finalize.add_argument('--part-bytes', type=int, default=DEFAULT_PART_BYTES)
    finalize.add_argument('--created-at')
    finalize.set_defaults(func=cmd_finalize)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == '__main__':
    sys.exit(main())