#!/usr/bin/env python3
"""Static/logic self-test for scripts/root_release.py (no GitHub, no macOS runner needed)."""
import contextlib
import hashlib
import importlib.util
import io
import json
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('root_release', HERE / 'root_release.py')
rr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rr)

FAILED = []


def check(condition, message):
    if condition:
        print(f'PASS {message}')
    else:
        print(f'FAIL {message}')
        FAILED.append(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def base_board():
    return {
        'board': {'os_profile': 'macos-27.3-26C5035r'},
        'ipsw': {'url': 'https://example.invalid/ipsw', 'product': 'Mac17,11', 'version': '27.3',
                 'build': '26C5035r', 'device_class': 'k114cap', 'chip_id': 24656, 'board_id': 4},
        'userdata': {'first_lba': 3094592, 'last_lba': 64007162, 'lba_bytes': 4096,
                     'windows': [{'name': 'OS', 'component': 'OS'},
                                 {'name': 'SystemOS', 'component': 'Cryptex1,SystemOS', 'optional': True},
                                 {'name': 'App', 'component': 'Cryptex1,AppOS', 'optional': True}]},
        'root': {'os_volume_uuid': '84581E99-85BE-4957-AC53-2947E887B3E4',
                 'os_image_sha256': 'a' * 64,
                 'systemos_volume_uuid': '6678E466-2F88-4C56-9408-DC7361BAA0BA',
                 'systemos_image_sha256': 'b' * 64,
                 'app_volume_uuid': 'F2AEA010-C8EB-4AF8-92A9-4B90781CD668',
                 'app_image_sha256': 'c' * 64},
        'payload': {'runtime': {'data_gib': 210}},
        # Not root-image inputs: mutating these must not change the fingerprint.
        'kernel': {'defconfig': 'sheng_macos_defconfig', 'archives': ['component:ShengUfs']},
        'payload_runtime_pages': 16384,
    }


def make_tree(root, os_name='macos-27.3-26C5035r'):
    tree = root / 'tree'
    runtime = root / 'runtime'
    for index, window in enumerate(('OS', 'SystemOS', 'App')):
        directory = tree / 'build' / f'verified-root-{window}'
        directory.mkdir(parents=True, exist_ok=True)
        (directory / 'hashes.bin').write_bytes(f'vroot-{window}-v{index}'.encode())
        # Signed policy files are intentionally NOT fingerprint inputs.
        (directory / 'manifest.header.bin').write_bytes(b'header')
        (directory / 'trusted-key.bin').write_bytes(b'key')
        (directory / 'verification.json').write_text('{}')
    runtime.mkdir(parents=True, exist_ok=True)
    (runtime / 'data.dbr').write_bytes(b'fake-seed-bytes')
    (runtime / 'inputs.json').write_text(json.dumps({
        'inputs': {'data_ramdisk': {'sha256': sha(b'fake-seed-bytes')}},
        'data_volume_uuid': '11111111-2222-3333-4444-555555555555',
    }))
    return tree, runtime


def run_cli(args):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        rc = rr.main(args)
    return rc, out.getvalue()


def test_fingerprint(tmp):
    tree, runtime = make_tree(tmp / 'fp')
    board = base_board()
    snapshot = rr.build_snapshot(board, device=tmp, tree=tree, runtime_dir=runtime)
    check(snapshot['fingerprint'] == rr.fingerprint_for(snapshot), 'fingerprint is deterministic')
    check(snapshot['userdata']['capacity_bytes'] == (64007162 - 3094592 + 1) * 4096,
          'capacity bytes derived from userdata geometry')
    check(all(w['vroot_sha256'] for w in snapshot['windows']), 'vroot hashes captured')
    check(snapshot['data']['data_volume_uuid'] == '11111111-2222-3333-4444-555555555555',
          'Data seed UUID captured')
    check(snapshot['data']['data_gib'] == 210, 'Data capacity captured')

    unrelated = json.loads(json.dumps(board))
    unrelated['kernel']['defconfig'] = 'changed_kernel'
    unrelated['payload']['runtime']['addon'] = 'new-addon'
    unrelated['ipsw']['page_size'] = '16k'
    unchanged = rr.build_snapshot(unrelated, device=tmp, tree=tree, runtime_dir=runtime)
    check(unchanged['fingerprint'] == snapshot['fingerprint'],
          'kernel/addon/page-size changes do not change root fingerprint')

    changed_tree = json.loads(json.dumps(board))
    (tree / 'build' / 'verified-root-OS' / 'hashes.bin').write_bytes(b'vroot-OS-changed')
    changed = rr.build_snapshot(changed_tree, device=tmp, tree=tree, runtime_dir=runtime)
    check(changed['fingerprint'] != snapshot['fingerprint'], '.vroot hash change changes fingerprint')

    # Signed policy headers/signatures change every run with a fresh owner key; they must not matter.
    (tree / 'build' / 'verified-root-OS' / 'trusted-key.bin').write_bytes(b'different-key')
    resigned = rr.build_snapshot(board, device=tmp, tree=tree, runtime_dir=runtime)
    check(resigned['fingerprint'] == changed['fingerprint'],
          'signed root policy key/header changes do not change root fingerprint')

    # Changing Data UUID changes fingerprint.
    (runtime / 'inputs.json').write_text(json.dumps({
        'inputs': {'data_ramdisk': {'sha256': sha(b'fake-seed-bytes')}},
        'data_volume_uuid': 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE',
    }))
    data_changed = rr.build_snapshot(board, device=tmp, tree=tree, runtime_dir=runtime)
    check(data_changed['fingerprint'] != changed['fingerprint'], 'Data seed UUID change changes fingerprint')

    # Changing partition geometry changes fingerprint.
    geometry = json.loads(json.dumps(board))
    geometry['userdata']['last_lba'] -= 1
    geom_changed = rr.build_snapshot(geometry, device=tmp, tree=tree, runtime_dir=runtime)
    check(geom_changed['fingerprint'] != data_changed['fingerprint'], 'userdata geometry change changes fingerprint')

    # Missing vroot must fail planning rather than silently reusing/building a wrong image.
    missing = tmp / 'fp-missing'
    tree2, runtime2 = make_tree(missing)
    (tree2 / 'build' / 'verified-root-OS' / 'hashes.bin').unlink()
    snap2 = rr.build_snapshot(board, device=missing, tree=tree2, runtime_dir=runtime2)
    snap_path = missing / 'root-inputs.json'
    rr.write_json(snap_path, snap2)
    try:
        run_cli(['plan', '--snapshot', str(snap_path)])
        check(False, 'missing .vroot rejects plan')
    except SystemExit as exc:
        check('no .vroot' in str(exc), 'missing .vroot rejects plan')
    return snapshot, tree, runtime


def test_plan(tmp, snapshot):
    snap_path = tmp / 'root-inputs.json'
    rr.write_json(snap_path, snapshot)
    fp = snapshot['fingerprint']
    out = tmp / 'plan.json'
    gh_out = tmp / 'github-output.txt'
    rc, _ = run_cli(['plan', '--snapshot', str(snap_path), '--out', str(out), '--github-output', str(gh_out)])
    plan = json.loads(out.read_text())
    check(rc == 0 and plan['decision'] == 'build' and 'no published root' in plan['reason'],
          'first build without existing root')
    gh = gh_out.read_text()
    check(f'fingerprint={fp}' in gh and 'decision=build' in gh and 'reuse=false' in gh,
          'plan writes GitHub outputs')

    existing = tmp / 'existing.json'
    rr.write_json(existing, {'fingerprint': fp, 'complete': True, 'parts': [{'name': 'p', 'url': 'u'}]})
    out_reuse = tmp / 'plan-reuse.json'
    run_cli(['plan', '--snapshot', str(snap_path), '--existing', str(existing), '--out', str(out_reuse)])
    plan_reuse = json.loads(out_reuse.read_text())
    check(plan_reuse['decision'] == 'reuse' and plan_reuse['existing'] is not None,
          'matching existing root is reused')

    out_force = tmp / 'plan-force.json'
    run_cli(['plan', '--snapshot', str(snap_path), '--existing', str(existing), '--force', 'true',
             '--out', str(out_force)])
    plan_force = json.loads(out_force.read_text())
    check(plan_force['decision'] == 'build' and 'forced' in plan_force['reason'],
          'explicit force rebuild overrides reuse')

    old = tmp / 'existing-old.json'
    rr.write_json(old, {'fingerprint': '0' * 64, 'complete': True, 'parts': [{'name': 'p', 'url': 'u'}]})
    out_changed = tmp / 'plan-changed.json'
    run_cli(['plan', '--snapshot', str(snap_path), '--existing', str(old), '--out', str(out_changed)])
    plan_changed = json.loads(out_changed.read_text())
    check(plan_changed['decision'] == 'build' and 'changed' in plan_changed['reason'],
          'changed fingerprint triggers rebuild')

    incomplete = tmp / 'existing-incomplete.json'
    rr.write_json(incomplete, {'fingerprint': fp, 'complete': False, 'parts': []})
    out_inc = tmp / 'plan-incomplete.json'
    run_cli(['plan', '--snapshot', str(snap_path), '--existing', str(incomplete), '--out', str(out_inc)])
    plan_inc = json.loads(out_inc.read_text())
    check(plan_inc['decision'] == 'build' and 'incomplete' in plan_inc['reason'],
          'incomplete existing index triggers rebuild')


def test_discover(tmp):
    index = {'fingerprint': 'f' * 64, 'complete': True, 'parts': [{'name': 'p'}]}
    releases = [
        {'tag_name': 'old', 'created_at': '2026-12-20T00:00:00Z', 'draft': False,
         'assets': [{'name': 'root-index-' + 'f' * 64 + '.json', 'content': index}]},
        {'tag_name': 'draft', 'created_at': '2026-12-24T00:00:00Z', 'draft': True,
         'assets': [{'name': 'root-index-' + 'f' * 64 + '.json', 'content': {'fingerprint': 'x'}}]},
        {'tag_name': 'other', 'created_at': '2026-12-24T00:00:00Z', 'draft': False,
         'assets': [{'name': 'boot.img'}]},
    ]
    releases_file = tmp / 'releases.json'
    rr.write_json(releases_file, releases)
    out = tmp / 'discovered.json'
    rc, _ = run_cli(['discover', '--repo', 'o/r', '--fingerprint', 'f' * 64,
                     '--releases-file', str(releases_file), '--out', str(out)])
    check(rc == 0 and json.loads(out.read_text())['fingerprint'] == 'f' * 64,
          'discover finds published root index and skips drafts')

    buffer = io.StringIO()
    with contextlib.redirect_stdout(buffer):
        rc_missing = rr.main(['discover', '--repo', 'o/r', '--fingerprint', 'e' * 64,
                              '--releases-file', str(releases_file), '--out', str(tmp / 'none.json')])
    check(rc_missing == 3, 'discover reports missing root as exit code 3')


def write_boot_artifacts(directory):
    directory.mkdir(parents=True, exist_ok=True)
    files = {
        'boot-12gb.img': b'boot-image-bytes' * 100,
        'payload.img': b'payload-bytes' * 50,
        'kernel.macho': b'kernel-bytes' * 50,
        'package.manifest.json': b'{"manifest": true}\n',
        'data.dbr': b'seed',
    }
    for name, data in files.items():
        (directory / name).write_bytes(data)
    return directory


def verify_sums(directory):
    for line in (directory / 'SHA256SUMS.txt').read_text().splitlines():
        digest, name = line.split('  ', 1)
        if not (directory / name).is_file() or rr.sha256_file(directory / name) != digest:
            return False
    return True


def test_finalize(tmp, snapshot):
    fp = snapshot['fingerprint']
    snap_path = tmp / 'root-inputs.json'
    artifacts = write_boot_artifacts(tmp / 'build-artifacts')
    raw = b'compressed-root' * 200  # 3000 bytes -> 3 parts with 1000-byte parts
    (artifacts / 'userdata-root.img.zst').write_bytes(raw)
    rr.write_json(artifacts / 'userdata-root.json', {
        'image_bytes': 999999, 'image_sha256': '1' * 64, 'manifest_sha256': '2' * 64})
    tag = 'full-package-16k-all-20261224-77'
    rc, _ = run_cli(['finalize', '--artifacts', str(artifacts), '--mode', 'build', '--fingerprint', fp,
                     '--snapshot', str(snap_path), '--tag', tag, '--repo', 'owner/repo',
                     '--commit', 'abc123', '--page-size', '16k', '--ram', 'all',
                     '--part-bytes', '1000', '--created-at', '2026-12-24T00:00:00Z'])
    parts = sorted(artifacts.glob('userdata-root.img.zst.part-*'))
    check(rc == 0 and len(parts) == 3, 'build finalize splits compressed root into 3 parts')
    check(not (artifacts / 'userdata-root.img.zst').exists(), 'full compressed root removed after split')
    check(b''.join(p.read_bytes() for p in parts) == raw, 'parts rejoin to compressed root')
    index = json.loads((artifacts / f'root-index-{fp}.json').read_text())
    check(index['fingerprint'] == fp and len(index['parts']) == 3 and not index['reused'],
          'root index describes built parts')
    check(all(part['url'] == f'https://github.com/owner/repo/releases/download/{tag}/{part["name"]}'
              for part in index['parts']), 'built parts carry release download URLs')
    parts_doc = json.loads((artifacts / 'parts.json').read_text())
    check(parts_doc['reused'] is False and parts_doc['source_tag'] == tag and len(parts_doc['parts']) == 3,
          'parts.json describes new build')
    lock = json.loads((artifacts / 'release.lock.json').read_text())
    names = [item['name'] for item in lock['boot_artifacts']]
    check('boot-12gb.img' in names and 'kernel.macho' in names
          and all(not n.startswith(('userdata-root', 'root-index-')) for n in names),
          'release.lock boot_artifacts excludes root assets')
    check(lock['root']['fingerprint'] == fp and lock['root_fingerprint'] == fp,
          'release.lock references root fingerprint')
    check(verify_sums(artifacts), 'SHA256SUMS covers every artifact')

    # Reuse path in a new release directory: only boot files + descriptors, old root parts referenced.
    reuse_dir = write_boot_artifacts(tmp / 'reuse-artifacts')
    (reuse_dir / 'boot-12gb.img').write_bytes(b'new-boot-image-bytes' * 100)
    existing = tmp / 'existing-index.json'
    existing.write_bytes((artifacts / f'root-index-{fp}.json').read_bytes())
    new_tag = 'full-package-16k-all-20261224-78'
    rc, _ = run_cli(['finalize', '--artifacts', str(reuse_dir), '--mode', 'reuse', '--fingerprint', fp,
                     '--existing', str(existing), '--snapshot', str(snap_path), '--tag', new_tag,
                     '--repo', 'owner/repo', '--commit', 'def456', '--page-size', '16k', '--ram', 'all',
                     '--created-at', '2026-12-24T01:00:00Z'])
    check(rc == 0 and not list(reuse_dir.glob('userdata-root.img.zst.part-*')),
          'reuse finalize uploads no root parts')
    check(not (reuse_dir / f'root-index-{fp}.json').exists(), 'reuse finalize creates no new root index asset')
    reuse_parts = json.loads((reuse_dir / 'parts.json').read_text())
    check(reuse_parts['reused'] is True and reuse_parts['source_tag'] == tag
          and reuse_parts['parts'][0]['url'] == index['parts'][0]['url']
          and reuse_parts['parts'][0]['sha256'] == index['parts'][0]['sha256'],
          'reuse parts.json references old release URL and SHA-256')
    reuse_lock = json.loads((reuse_dir / 'release.lock.json').read_text())
    check(reuse_lock['root']['reused'] is True and reuse_lock['root']['source_tag'] == tag
          and reuse_lock['root_fingerprint'] == fp,
          'reuse release.lock references old root release')
    check(verify_sums(reuse_dir), 'reuse SHA256SUMS valid')

    # None path (root_storage=false): boot package only.
    none_dir = write_boot_artifacts(tmp / 'none-artifacts')
    rc, _ = run_cli(['finalize', '--artifacts', str(none_dir), '--mode', 'none', '--tag', new_tag,
                     '--repo', 'owner/repo', '--commit', 'def456', '--page-size', '4k', '--ram', '12gb',
                     '--created-at', '2026-12-24T02:00:00Z'])
    none_lock = json.loads((none_dir / 'release.lock.json').read_text())
    check(rc == 0 and none_lock['root'] is None and not (none_dir / 'parts.json').exists()
          and verify_sums(none_dir), 'none mode writes boot-only release.lock without parts.json')


def main():
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        # Keep one shared fixture for plan/finalize.
        case = tmp / 'case'
        tree, runtime = make_tree(case)
        snapshot = rr.build_snapshot(base_board(), device=case, tree=tree, runtime_dir=runtime)
        test_fingerprint(tmp)
        test_plan(tmp, snapshot)
        test_discover(tmp)
        test_finalize(tmp, snapshot)
    if FAILED:
        print(f'\n{len(FAILED)} CHECK(S) FAILED')
        return 1
    print('\nALL ROOT RELEASE CHECKS PASSED')
    return 0


if __name__ == '__main__':
    sys.exit(main())