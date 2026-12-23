"""Select Verify jobs for a diff between the base and checked-out commit."""

import argparse
import os
import re
import subprocess
from functools import cache
from pathlib import Path


ALL = frozenset({'flutter', 'android', 'linux', 'database', 'edge', 'releases', 'zones'})
SMOKE = {'test/app_startup_test.dart', 'test/chat_worker_contract_test.dart'}
DIRECTIVE = re.compile(r'^\s*(?:import|export|part)\s+(?=[\'"])([^;]+);', re.M)
URI = re.compile(r'''['"]([^'"]+)['"]''')


def checks_for(path):
    if path == 'README.md' or path.startswith('docs/'):
        return set()
    if path.startswith('android/'):
        return {'android'}
    if path.startswith('linux/') or path.startswith('tool/desktop/'):
        return {'linux', 'flutter'}
    if path.startswith('supabase/functions/'):
        return {'edge'}
    if path.startswith('supabase/'):
        return {'database', 'edge', 'flutter'}
    if path.startswith('tool/releases/') or path == '.github/workflows/announce-release.yml':
        return {'releases', 'flutter'}
    if path == 'test/fixtures/chat_titles.json':
        return {'flutter', 'edge'}
    if path.startswith('lib/calendar/') or path in {'test/civil_dates_test.dart', 'test/dst_test.dart'}:
        return {'flutter', 'zones'}
    if path.startswith(('lib/db/', 'lib/models/', 'lib/providers/', 'lib/utils/')):
        return {'flutter', 'zones'}
    if path.startswith(('lib/screens/', 'lib/widgets/', 'lib/theme/', 'lib/l10n/',
                        'lib/presentation/', 'assets/', 'shaders/', 'test/')):
        return {'flutter'}
    return ALL


def jobs_for(paths, *, version_only=False):
    result = set()
    for path in paths:
        if path == 'pubspec.yaml' and version_only:
            continue
        result.update(checks_for(path))
    return result


def flutter_targets(paths, root=Path('.')):
    """Follow local Dart imports for isolated UI and test-file changes."""
    root = root.resolve()
    changed = {path for path in paths if checks_for(path)}
    if not changed or any(not re.fullmatch(
        r'lib/(?:screens|widgets|presentation)/[-\w/]+\.dart|test/[-\w/]+_test\.dart', path
    ) for path in changed):
        return []

    @cache
    def imports(path):
        found = set()
        for directive in DIRECTIVE.findall(path.read_text()):
            for uri in URI.findall(directive):
                if uri.startswith('package:caldo/'):
                    found.add(root / 'lib' / uri.removeprefix('package:caldo/'))
                elif ':' not in uri:
                    found.add((path.parent / uri).resolve())
        return {file for file in found if file.is_relative_to(root) and file.is_file()}

    matched = set()
    tests = set(SMOKE)
    for test in sorted((root / 'test').rglob('*_test.dart')):
        reachable = set()
        pending = [test]
        while pending:
            file = pending.pop()
            if file not in reachable:
                reachable.add(file)
                pending.extend(imports(file) - reachable)
        touched = changed.intersection(file.relative_to(root).as_posix() for file in reachable)
        if touched:
            matched.update(touched)
            tests.add(test.relative_to(root).as_posix())

    # A deleted file or a change outside the import graph needs the full suite.
    return sorted(tests) if matched == changed else []


def git(*args):
    return subprocess.check_output(['git', *args], stderr=subprocess.DEVNULL)


def from_diff(base, head):
    if not base:
        return ALL, []
    try:
        changed = git('diff', '--name-only', '--no-renames', '-z', base, head)
        paths = {os.fsdecode(name) for name in changed.split(b'\0') if name}
        version_only = False
        if 'pubspec.yaml' in paths:
            def without_version(revision):
                pubspec = git('show', f'{revision}:pubspec.yaml')
                return re.sub(rb'^version: [^\r\n]+$', b'version:', pubspec, flags=re.M)

            version_only = without_version(base) == without_version(head)
        checks = jobs_for(paths, version_only=version_only)
        targets = flutter_targets(paths) if checks == {'flutter'} else []
        return checks, targets
    except subprocess.CalledProcessError:
        # A missing base after a new ref or force push requires full verification.
        print('The diff is unavailable, so all checks will run.')
        return ALL, []


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base')
    parser.add_argument('--head', default='HEAD')
    args = parser.parse_args()
    enabled, targets = from_diff(args.base, args.head)
    print('Checks to run:', ', '.join(sorted(enabled)) or 'none')
    if targets:
        print('Flutter test files:', ', '.join(targets))
    if output := os.environ.get('GITHUB_OUTPUT'):
        with Path(output).open('a') as out:
            for name in sorted(ALL):
                print(f'{name}={str(name in enabled).lower()}', file=out)
            print('flutter_tests=' + ' '.join(targets), file=out)


if __name__ == '__main__':
    main()
