import hashlib
import io
import os
from pathlib import Path
import select
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest

import caldo_update as updater


LINUX = Path(__file__).resolve().parent
OLD = """#!/usr/bin/env python3
import os
from pathlib import Path
root = Path(os.environ["CALDO_FIXTURE"])
(root / "failed-digest").write_text(os.environ.get("CALDO_UPDATE_FAILED_DIGEST", ""))
(root / "old-started").write_text(os.environ.get("CALDO_UPDATE_ROLLED_BACK", "0"))
"""
TRIAL = """#!/usr/bin/env python3
import ctypes
import os
from pathlib import Path
import socket
import time
root = Path(os.environ["CALDO_FIXTURE"])
(root / "data/caldo.db").write_text("new schema")
(root / "data/caldo.db-wal").write_text("trial WAL")
(root / "trial-started").touch()
while not (root / "outcome").exists():
    time.sleep(0.01)
outcome = (root / "outcome").read_text()
if outcome in ("healthy", "interrupt"):
    with socket.socket(fileno=int(os.environ["CALDO_UPDATE_READY_FD"])) as peer:
        peer.sendall(b"r")
        assert peer.recv(1) == b"c"
        assert ctypes.CDLL(None).prctl(1, 0, 0, 0, 0) == 0
        if outcome == "interrupt":
            (root / "trial-committed").touch()
            peer.recv(1)
        else:
            peer.sendall(b"a")
            (root / "trial-committed").touch()
"""


class LinuxUpdateTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="caldo-updater-test-")
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.installed = self.root / "installed Caldo"
        self.installed.mkdir()
        (self.installed / "caldo").write_bytes((LINUX / "caldo").read_bytes())
        (self.installed / "caldo").chmod(0o755)
        (self.installed / "caldo-bin").write_text(OLD)
        (self.installed / "caldo-bin").chmod(0o755)
        self.archive = self.root / "download.tar.gz"
        self.data = self.root / "data"
        self.data.mkdir()
        (self.data / "caldo.db").write_text("old schema")
        self.journal = updater.journal_of(self.installed)
        self.environment = {**os.environ, "CALDO_FIXTURE": str(self.root)}

    def make_archive(self, *, extra=None, legacy=False):
        with tarfile.open(self.archive, "w:gz") as packed:
            files = {
                "caldo/caldo": ((LINUX / "caldo").read_bytes(), 0o755),
                "caldo/caldo-bin": (TRIAL.encode(), 0o755),
                "caldo/data/caldo_update.py": ((LINUX / "caldo_update.py").read_bytes(), 0o644),
                "caldo/data/flutter_assets/version.json": (b'{"version":"9.9.9"}', 0o644),
            }
            if legacy:
                files.pop("caldo/caldo-bin")
            for name, (payload, mode) in files.items():
                member = tarfile.TarInfo(name)
                member.size = len(payload)
                member.mode = mode
                packed.addfile(member, io.BytesIO(payload))
            if extra is not None:
                packed.addfile(extra)
        return hashlib.sha256(self.archive.read_bytes()).hexdigest()

    def start_install(self, digest, *, timeout=None):
        command = [sys.executable, "-I", str(LINUX / "caldo_update.py"), "install"]
        if timeout is not None:
            command = [
                sys.executable, "-I", "-c",
                "import sys; from pathlib import Path; sys.path.insert(0, sys.argv[1]); "
                "import caldo_update; a,b,c,d=sys.argv[2:6]; "
                "caldo_update.install(Path(a), Path(b), c, Path(d), float(sys.argv[6]))",
                str(LINUX),
            ]
        command.extend((str(self.installed), str(self.archive), digest, str(self.data)))
        if timeout is not None:
            command.append(str(timeout))
        child = subprocess.Popen(
            command,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env=self.environment, text=True,
        )
        self.addCleanup(self.stop, child)
        return child

    def stop(self, child):
        if child.poll() is None:
            child.kill()
        child.wait(timeout=5)
        for stream in (child.stdin, child.stdout, child.stderr):
            stream.close()

    def ready(self, child):
        readable, _, _ = select.select([child.stdout], [], [], 5)
        self.assertTrue(readable, "preparation timed out")
        self.assertEqual(child.stdout.readline(), "ready\n")

    def commit(self, child):
        child.stdin.write("install\n")
        child.stdin.flush()
        child.stdin.close()

    def wait_for(self, name):
        path = self.root / name
        limit = time.monotonic() + 5
        while not path.exists() and time.monotonic() < limit:
            time.sleep(0.01)
        self.assertTrue(path.exists(), f"did not see {name}")
        return path

    def assert_old(self):
        self.assertEqual((self.installed / "caldo-bin").read_text(), OLD)
        self.assertEqual((self.data / "caldo.db").read_text(), "old schema")
        self.assertFalse((self.data / "caldo.db-wal").exists())
        self.assertFalse(self.journal.exists())

    def test_keeps_previous_bundle_until_first_frame_and_cleans_up(self):
        child = self.start_install(self.make_archive())
        self.ready(child)
        self.assertEqual((self.installed / "caldo-bin").read_text(), OLD)
        self.commit(child)
        self.wait_for("trial-started")
        self.assertEqual((self.journal / "caldo/caldo-bin").read_text(), OLD)
        self.assertEqual((self.journal / "database/caldo.db").read_text(), "old schema")
        (self.root / "outcome").write_text("healthy")
        self.assertEqual(child.wait(timeout=5), 0)
        self.wait_for("trial-committed")
        self.assertEqual((self.installed / "caldo-bin").read_text(), TRIAL)
        self.assertEqual((self.data / "caldo.db").read_text(), "new schema")
        self.assertFalse(self.journal.exists())
        self.assertFalse((self.installed / updater.TRIAL).exists())
        self.assertFalse(self.archive.exists())
        self.assertFalse(list(self.root.glob(".caldo-cleanup-*")))

    def test_failed_launch_rolls_back_bundle_and_database(self):
        digest = self.make_archive()
        child = self.start_install(digest)
        self.ready(child)
        self.commit(child)
        self.wait_for("trial-started")
        (self.root / "outcome").write_text("fail")
        self.assertEqual(child.wait(timeout=5), 0)
        self.assertEqual(self.wait_for("old-started").read_text(), "1")
        self.assertEqual(self.wait_for("failed-digest").read_text(), digest)
        self.assert_old()

    def test_hung_candidate_is_stopped_and_rolled_back_at_timeout(self):
        child = self.start_install(self.make_archive(), timeout=0.5)
        self.ready(child)
        self.commit(child)
        self.wait_for("trial-started")
        self.assertEqual(child.wait(timeout=5), 0)
        self.assertEqual(self.wait_for("old-started").read_text(), "1")
        self.assert_old()

    def test_old_app_exit_before_commit_discards_prepared_update(self):
        child = self.start_install(self.make_archive())
        self.ready(child)
        child.stdin.close()
        self.assertEqual(child.wait(timeout=5), 0)
        self.assert_old()
        self.assertFalse((self.root / "trial-started").exists())

    def test_launcher_recovers_after_supervisor_is_killed_mid_trial(self):
        child = self.start_install(self.make_archive())
        self.ready(child)
        self.commit(child)
        self.wait_for("trial-started")
        child.kill()
        child.wait(timeout=5)
        self.assertTrue(self.journal.is_dir())
        subprocess.run(
            [self.installed / "caldo"],
            env=self.environment, check=True, timeout=5,
        )
        self.assertEqual(self.wait_for("old-started").read_text(), "1")
        self.assert_old()

    def test_interruption_after_health_confirmation_keeps_the_new_bundle(self):
        child = self.start_install(self.make_archive())
        self.ready(child)
        self.commit(child)
        self.wait_for("trial-started")
        (self.root / "outcome").write_text("interrupt")
        self.wait_for("trial-committed")
        child.kill()
        child.wait(timeout=5)
        self.assertTrue((self.journal / "healthy").is_file())
        self.assertFalse(updater.recover(self.installed, self.journal))
        self.assertEqual((self.installed / "caldo-bin").read_text(), TRIAL)
        self.assertEqual((self.data / "caldo.db").read_text(), "new schema")
        self.assertFalse(self.journal.exists())

    def test_wrong_digest_and_legacy_bundle_leave_installed_app_alone(self):
        digest = self.make_archive(legacy=True)
        invalid = self.start_install("0" * 64)
        self.assertEqual(invalid.wait(timeout=5), 1)
        self.assertIn("SHA-256 mismatch", invalid.stderr.read())
        self.assert_old()

        legacy = self.start_install(digest)
        self.assertEqual(legacy.wait(timeout=5), 0)
        self.assertEqual(legacy.stdout.read(), "manual\n")
        self.assert_old()

    def test_path_traversal_links_and_special_files_are_rejected(self):
        for name, kind in [
            ("caldo/../../escape", tarfile.REGTYPE),
            (str(self.root / "escape"), tarfile.REGTYPE),
            ("caldo/escape", tarfile.SYMTYPE),
            ("caldo/escape", tarfile.LNKTYPE),
            ("caldo/escape", tarfile.FIFOTYPE),
        ]:
            with self.subTest(name=name, kind=kind):
                member = tarfile.TarInfo(name)
                member.type = kind
                member.linkname = "../../escape"
                child = self.start_install(self.make_archive(extra=member))
                self.assertEqual(child.wait(timeout=5), 1)
                self.assert_old()
                self.assertFalse((self.root / "escape").exists())


if __name__ == "__main__":
    unittest.main()
