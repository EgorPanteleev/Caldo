"""Exercise the installed Linux runner against a disposable account and profile."""

import base64
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import select
import socket
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time

import caldo_update as updater


HERE = Path(__file__).resolve().parent
USER = {"id": "00000000-0000-4000-8000-000000000123", "aud": "authenticated"}
FILE = "70000000-0000-4000-8000-000000000001/fixture.txt"


def wait_until(predicate):
    until = time.monotonic() + 15
    while time.monotonic() < until:
        if result := predicate():
            return result
        time.sleep(0.025)
    raise AssertionError("Startup fixture timed out")


def terminate(child):
    if child.poll() is None:
        child.terminate()
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait(timeout=5)


def session():
    def segment(data):
        return base64.urlsafe_b64encode(json.dumps(data).encode()).decode().rstrip("=")

    token = ".".join([
        segment({"alg": "HS256", "typ": "JWT"}),
        segment({"exp": int(time.time()) + 3600, "sub": USER["id"]}),
        "AA",
    ])
    return json.dumps({
        "access_token": token,
        "refresh_token": "fixture",
        "token_type": "bearer",
        "expires_in": 3600,
        "user": USER,
    })


class SyncFixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        self.server.requests.append((self.path, None))
        if self.path.startswith("/storage/v1/object/info/"):
            self.reply(404, {"message": "Legacy gateway has no metadata route"})
        else:
            self.reply(200, USER if self.path == "/auth/v1/user" else [])

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        storage_prefix = "/storage/v1/object/"
        if self.path == f"{storage_prefix}list/attachments":
            self.server.requests.append((self.path, json.loads(body)))
            self.reply(200, [])
            return
        if self.path.startswith(storage_prefix):
            self.server.requests.append((self.path, None))
            self.reply(200, {"Key": self.path.removeprefix(storage_prefix)})
            return
        value = json.loads(body) if body else {}
        self.server.requests.append((self.path, value))
        if self.path.endswith("/sync_push_task_edits"):
            self.reply(404, {"code": "PGRST202", "message": "Use the legacy RPC"})
        elif self.path.endswith("/sync_push"):
            self.reply(200, 1)
        elif self.path.endswith("/is_admin"):
            self.reply(200, False)
        else:
            self.reply(200, [])

    def reply(self, status, value):
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def seed_profile(root, bundle, env, address):
    data = root / "data/com.igor.caldo"
    data.mkdir(parents=True)
    prefs = data / "shared_preferences.json"
    prefs.write_text(json.dumps({"flutter.sync_server": ""}))
    db = data / "caldo.db"
    with subprocess.Popen([bundle / "caldo"], env=env) as app:
        try:
            wait_until(db.is_file)

            def has_schema():
                with sqlite3.connect(db) as connection:
                    return connection.execute("SELECT COUNT(*) FROM sqlite_master WHERE name='sync_state'").fetchone()[0]

            wait_until(has_schema)
        finally:
            terminate(app)
    with sqlite3.connect(db) as connection:
        connection.execute(
            "INSERT INTO tasks(title, created_at, attachments) VALUES (?, ?, ?)",
            ("Pending fixture", 10, json.dumps([{"name": "fixture", "file": FILE, "mime": "text/plain"}])),
        )
    prefs.write_text(json.dumps({
        "flutter.sync_server": address,
        "flutter.sync_session": session(),
        "flutter.auto_backup_days": 1,
        "flutter.auto_backup_folder": str(root / "backups"),
    }))
    (root / "backups").mkdir()
    attachment = data / "attachments" / FILE
    attachment.parent.mkdir(parents=True)
    attachment.write_text("referenced")
    orphan = attachment.with_name("expired-copy.txt")
    orphan.write_text("unreferenced")
    os.utime(orphan, (1, 1))
    return data, attachment, orphan


def supervise(mode, frame, installed, archive, digest, data):
    if mode == "reject":
        native_pair = socket.socketpair

        class RejectingSocket(socket.socket):
            def recv(self, size):
                data = super().recv(size)
                if data == b"r":
                    frame.touch()
                    # Let any premature background work surface while the
                    # real runner waits for its first-frame decision.
                    time.sleep(1.5)
                    return b"x"
                return data

        def reject_reply():
            local, remote = native_pair()
            return RejectingSocket(fileno=local.detach()), remote

        updater.socket.socketpair = reject_reply
    updater.install(installed, archive, digest, data)


def trial(root, bundle, env, server, *, reject):
    address = f"http://127.0.0.1:{server.server_port}"
    data, attachment, orphan = seed_profile(root, bundle, env, address)
    server.requests.clear()
    installed = root / "installed"
    installed.mkdir()
    prior = installed / "caldo-bin"
    prior.write_text("#!/bin/sh\nexit 0\n")
    prior.chmod(0o755)
    archive = root / "candidate.tar.gz"
    subprocess.run([
        "tar", "-czf", archive, "-C", bundle.parent, "--exclude=native_assets.json",
        f"--transform=s|^{bundle.name}|caldo|", bundle.name,
    ], check=True)
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    frame = root / "first-frame"
    mode = "reject" if reject else "accept"
    command = [
        sys.executable, "-B", __file__, "supervise", mode, str(frame),
        str(installed), str(archive), digest, str(data),
    ]
    with subprocess.Popen(
        command, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, text=True,
    ) as supervisor:
        try:
            assert select.select([supervisor.stdout], [], [], 20)[0], "Staging timed out"
            assert supervisor.stdout.readline() == "ready\n", supervisor.stderr.read()
            _, error = supervisor.communicate("install\n", timeout=75)
            assert supervisor.returncode == 0, error
        finally:
            terminate(supervisor)

    assert not updater.journal_of(installed).exists()
    assert attachment.read_text() == "referenced"
    if reject:
        assert frame.exists(), "The real runner never reached first frame"
        assert prior.read_text() == "#!/bin/sh\nexit 0\n", "Old bundle was not restored"
        with sqlite3.connect(data / "caldo.db") as db:
            assert db.execute("SELECT title, dirty FROM tasks").fetchall() == [("Pending fixture", 1)]
        paths = [path.split("?", 1)[0] for path, _ in server.requests]
        assert not paths, f"The rejected trial contacted sync: {paths}"
        assert orphan.read_text() == "unreferenced", "The rejected trial swept attachments"
        assert not list((root / "backups").iterdir()), "The rejected trial wrote a backup"
        print("Rejected real first frame: pending edit, attachments and backups preserved.")
    else:
        assert not archive.exists(), "The real update did not commit"
        wait_until(lambda: any(
            path.endswith("/sync_push")
            and any(row.get("data", {}).get("title") == "Pending fixture" for row in body["rows"])
            for path, body in server.requests
        ))
        key = FILE.split("/")[0]
        wait_until(lambda: any(
            path == f"/storage/v1/object/info/attachments/{USER['id']}/{key}"
            for path, _ in server.requests
        ))
        wait_until(lambda: any(
            path == "/storage/v1/object/list/attachments"
            and body["prefix"] == USER["id"] and body["search"] == key and body["limit"] == 2
            for path, body in server.requests
        ))
        wait_until(lambda: any(
            path == f"/storage/v1/object/attachments/{USER['id']}/{key}"
            for path, _ in server.requests
        ))
        wait_until(lambda: not orphan.exists())
        wait_until(lambda: any((root / "backups").iterdir()))
        print("Accepted real first frame: pending edit and attachment sent, obsolete attachment swept, backup saved.")


def run(bundle):
    with tempfile.TemporaryDirectory(prefix="caldo-startup-test-") as work:
        root = Path(work)
        display_read, display_write = os.pipe()
        xvfb = subprocess.Popen(
            ["Xvfb", "-displayfd", str(display_write), "-screen", "0", "1280x900x24", "-nolisten", "tcp"],
            pass_fds=(display_write,),
        )
        os.close(display_write)
        try:
            assert select.select([display_read], [], [], 10)[0], "Xvfb did not start"
            display = os.read(display_read, 16).decode().strip()
            with ThreadingHTTPServer(("127.0.0.1", 0), SyncFixture) as server:
                server.requests = []
                thread = threading.Thread(target=server.serve_forever)
                thread.start()
                try:
                    for case in ("reject", "accept"):
                        folder = root / case
                        runtime = folder / "runtime"
                        runtime.mkdir(mode=0o700, parents=True)
                        env = {
                            **os.environ, "DISPLAY": ":" + display, "GDK_BACKEND": "x11",
                            "NO_AT_BRIDGE": "1", "GTK_USE_PORTAL": "0", "CALDO_RENDERER": "skia",
                            "XDG_DATA_HOME": str(folder / "data"),
                            "XDG_CONFIG_HOME": str(folder / "config"),
                            "XDG_CACHE_HOME": str(folder / "cache"),
                            "XDG_RUNTIME_DIR": str(runtime),
                            "HTTPS_PROXY": "http://127.0.0.1:9",
                            "NO_PROXY": "127.0.0.1,localhost",
                        }
                        trial(folder, bundle, env, server, reject=case == "reject")
                finally:
                    server.shutdown()
                    thread.join()
        finally:
            os.close(display_read)
            terminate(xvfb)


if __name__ == "__main__":
    if sys.argv[1] == "supervise":
        _, mode, frame, installed, archive, digest, data = sys.argv[1:]
        supervise(mode, Path(frame), Path(installed), Path(archive), digest, Path(data))
    else:
        if "DBUS_SESSION_BUS_ADDRESS" not in os.environ:
            sys.exit("Run this fixture under dbus-run-session")
        run(Path(sys.argv[1]).resolve())
