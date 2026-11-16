#!/usr/bin/env python3
"""Copy a prepared app outside its checkout and verify resources with checkout reads denied."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import uuid


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--deny-checkout', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=False)
    spec = importlib.util.spec_from_file_location('resources', Path(__file__).with_name('check-localization.py'))
    resources = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(resources)
    report = {'source_app': str(args.app.resolve()), 'denied_checkout': str(args.deny_checkout.resolve()), 'languages': []}
    with tempfile.TemporaryDirectory(prefix='winductor-isolated-', dir='/private/tmp') as temp:
        directory = Path(temp)
        app = directory / 'Winductor.app'
        shutil.copytree(args.app, app, symlinks=True)
        binary = app / 'Contents/MacOS/Winductor'
        report['binary_sha256'] = hashlib.sha256(binary.read_bytes()).hexdigest()
        report['isolated_app'] = str(app)
        bundle = app / 'Contents/Resources/Winductor_Localization.bundle'
        # SwiftPM normalizes localization directory names in the processed bundle.
        resource_dir = bundle / "Contents/Resources" if (bundle / "Contents/Resources").is_dir() else bundle
        normalized = directory / 'resource-audit'
        normalized.mkdir()
        for language in resources.LANGUAGES:
            candidates = [p for p in resource_dir.iterdir() if p.name.lower() == f'{language}.lproj'.lower()]
            if len(candidates) != 1:
                raise ValueError(f'missing packaged language {language}')
            shutil.copytree(candidates[0], normalized / f'{language}.lproj')
        report['resources'] = resources.audit(normalized)
        denied = str(args.deny_checkout.resolve())
        profile = '(version 1)(allow default)(deny file-read* (subpath ' + json.dumps(denied) + '))'
        probe = subprocess.run(['/usr/bin/sandbox-exec', '-p', profile, '/bin/cat', str(args.deny_checkout / 'Package.swift')], cwd=temp, capture_output=True, text=True)
        report['checkout_read_probe'] = {'exit_code': probe.returncode, 'stderr': probe.stderr}
        if probe.returncode == 0:
            raise ValueError('checkout read denial did not take effect')
        for language, title in [('en', 'Language'), ('zh-Hans', '语言'), ('zh-Hant', '語言')]:
            env = {'PATH': '/usr/bin:/bin', 'WINDUCTOR_LANGUAGE_PREFERENCES_DOMAIN': f'test.winductor.package.{uuid.uuid4()}',
                   'PACKAGE_RESOURCE_BUNDLE_PATH': '/unavailable', 'PACKAGE_RESOURCE_BUNDLE_URL': '/unavailable'}
            command = ['/usr/bin/sandbox-exec', '-p', profile, str(binary), '--localization-check', '-AppleLanguages', f'({language})']
            run = subprocess.run(command, cwd=temp, env=env, capture_output=True, text=True)
            lines = run.stdout.splitlines()
            matches = len(lines) == 2 and lines[0] == f'{language}: {title}' and Path(lines[1]).resolve() == bundle.resolve()
            result = {'language': language, 'exit_code': run.returncode, 'stdout': run.stdout, 'stderr': run.stderr,
                      'passed': run.returncode == 0 and matches}
            report['languages'].append(result)
            (args.out / f'{language}.log').write_text(run.stdout + run.stderr)
        report['passed'] = report['resources']['status'] == 'passed' and all(x['passed'] for x in report['languages'])
    report['isolated_copy_removed'] = not Path(report['isolated_app']).exists()
    (args.out / 'report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False) + '\n')
    print(json.dumps(report, indent=2, ensure_ascii=False))
    return not report['passed']


if __name__ == '__main__':
    raise SystemExit(main())
