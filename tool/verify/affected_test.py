import subprocess
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from affected import ALL, SMOKE, flutter_targets, from_diff, jobs_for


class VerifySelectionTest(unittest.TestCase):
    def test_isolated_changes_select_only_their_dependencies(self):
        self.assertEqual(jobs_for(['lib/widgets/chat_composer.dart']), {'flutter'})
        self.assertEqual(jobs_for(['android/app/src/main/Widget.kt']), {'android'})
        self.assertEqual(jobs_for(['supabase/functions/push/handler.ts']), {'edge'})
        self.assertEqual(jobs_for(['linux/caldo_update.py']), {'linux', 'flutter'})
        self.assertEqual(jobs_for(['README.md']), set())

    def test_shared_contracts_select_their_consumers(self):
        self.assertEqual(jobs_for(['supabase/migrations/next.sql']),
                         {'database', 'edge', 'flutter'})
        self.assertEqual(jobs_for(['test/fixtures/chat_titles.json', 'test/civil_dates_test.dart']),
                         {'edge', 'flutter', 'zones'})
        self.assertEqual(jobs_for(['lib/services/chat_send_queue.dart']), ALL)
        self.assertEqual(jobs_for(['pubspec.lock']), ALL)

    def test_no_diff_base_selects_everything(self):
        self.assertEqual(from_diff(None, 'HEAD'), (ALL, []))

    @patch('affected.git', side_effect=subprocess.CalledProcessError(1, 'git diff'))
    def test_unavailable_diff_selects_everything(self, _git):
        self.assertEqual(from_diff('base', 'head'), (ALL, []))

    @patch('affected.git', side_effect=[b'pubspec.yaml\0', b'version: 1.0.0\n', b'version: 1.1.0\n'])
    def test_a_version_bump_alone_selects_no_toolchain(self, _git):
        self.assertEqual(from_diff('base', 'head'), (set(), []))

    @patch('affected.git', side_effect=[b'pubspec.yaml\0', b'version: 1.0.0\n', b'version: 1.1.0\ndependencies:\n'])
    def test_version_bump_with_dependency_change_selects_everything(self, _git):
        self.assertEqual(from_diff('base', 'head'), (ALL, []))

    def test_isolated_flutter_changes_follow_transitive_and_conditional_imports(self):
        with TemporaryDirectory() as worktree:
            root = Path(worktree)
            files = {
                'test/pane_test.dart': "import 'package:caldo/screens/pane.dart';",
                'test/unrelated_test.dart': 'void main() {}',
                'lib/screens/pane.dart': "export '../widgets/placeholder.dart'\n"
                                         "    if (dart.library.io) '../widgets/host.dart';",
                'lib/widgets/placeholder.dart': '',
                'lib/widgets/host.dart': '',
            }
            for name, content in files.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(content)

            self.assertEqual(flutter_targets({'lib/widgets/host.dart'}, root),
                             sorted(SMOKE | {'test/pane_test.dart'}))
            self.assertEqual(flutter_targets({'test/unrelated_test.dart'}, root),
                             sorted(SMOKE | {'test/unrelated_test.dart'}))
            self.assertEqual(flutter_targets({'lib/widgets/deleted.dart'}, root), [])
            self.assertEqual(flutter_targets({'test/support/harness.dart'}, root), [])


if __name__ == '__main__':
    unittest.main()
