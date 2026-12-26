"""Install a verified Linux bundle while the running app still owns its files."""

import contextlib
import ctypes
import fcntl
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tarfile
import tempfile


TRIAL = ".caldo-update-trial"
READY_FD = "CALDO_UPDATE_READY_FD"
TRIAL_LOCK_FD = "CALDO_UPDATE_LOCK_FD"
DATABASE_FILES = ("caldo.db", "caldo.db-wal", "caldo.db-journal", "caldo.db-shm")
MAX_BYTES = 1024 * 1024 * 1024
MAX_ENTRIES = 20_000
LIBC = ctypes.CDLL(None, use_errno=True)


class LegacyBundle(ValueError):
    """The official asset predates the recovery protocol."""


def sync_dir(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


@contextlib.contextmanager
def lock_parent(installed, *, wait):
    # The directory exists across renames and remains the same lock target.
    fd = os.open(installed.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
        yield
    finally:
        os.close(fd)


def journal_of(installed):
    return installed.parent / (".caldo-update-" + installed.name)


def exchange(a, b):
    # Two renames would leave the desktop entry pointing at an absent app.
    rename = getattr(LIBC, "renameat2", None)
    if rename is None:
        raise OSError("Atomic directory exchange is unavailable")
    at_cwd, rename_exchange = -100, 2
    if rename(at_cwd, os.fsencode(a), at_cwd, os.fsencode(b), rename_exchange):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), str(a))


def copy(source, target):
    with source.open("rb") as reader, target.open("xb") as writer:
        shutil.copyfileobj(reader, writer)
        os.fchmod(writer.fileno(), 0o600)
        writer.flush()
        os.fsync(writer.fileno())


def extract(archive, digest, stage):
    if not re.fullmatch(r"[a-f0-9]{64}", digest):
        raise ValueError("Invalid Linux artifact digest")
    with tempfile.TemporaryFile(dir=stage) as verified:
        hashed = hashlib.sha256()
        packed = 0
        with archive.open("rb") as source:
            for block in iter(lambda: source.read(1024 * 1024), b""):
                packed += len(block)
                if packed > MAX_BYTES:
                    raise ValueError("Linux archive exceeds its size limit")
                hashed.update(block)
                verified.write(block)
        if not hmac.compare_digest(hashed.hexdigest(), digest):
            raise ValueError("Linux artifact SHA-256 mismatch")
        verified.seek(0)
        total = 0
        with tarfile.open(fileobj=verified, mode="r|gz") as bundle:
            for index, member in enumerate(bundle):
                parts = member.name.rstrip("/").split("/")
                total += member.size
                if (
                    index >= MAX_ENTRIES
                    or total > MAX_BYTES
                    or member.size < 0
                    or parts[0] != "caldo"
                    or any(part in ("", ".", "..", TRIAL) for part in parts)
                    or any(ord(char) < 32 for char in member.name)
                ):
                    raise ValueError("Unexpected Linux archive member")
                target = stage.joinpath(*parts)
                if member.isdir():
                    target.mkdir(parents=True, exist_ok=True)
                elif member.type in (tarfile.REGTYPE, tarfile.AREGTYPE) and not member.sparse:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with bundle.extractfile(member) as reader, target.open("xb") as writer:
                        shutil.copyfileobj(reader, writer)
                        # Release assets need only ordinary permissions.
                        os.fchmod(writer.fileno(), 0o644 | (member.mode & 0o111))
                        writer.flush()
                        os.fsync(writer.fileno())
                else:
                    raise ValueError("Linux archive contains a link or special file")
    fresh = stage / "caldo"
    if (
        not os.access(fresh / "caldo", os.X_OK)
        or not os.access(fresh / "caldo-bin", os.X_OK)
        or not (fresh / "data/caldo_update.py").is_file()
        or not (fresh / "data/flutter_assets/version.json").is_file()
    ):
        raise LegacyBundle("Linux archive predates recoverable startup")
    (fresh / TRIAL).touch()
    for root, _, _ in os.walk(stage, topdown=False):
        sync_dir(root)


def snapshot(database_dir, journal):
    saved = journal / "database"
    saved.mkdir()
    for name in DATABASE_FILES:
        source = database_dir / name
        if source.exists() or source.is_symlink():
            if not stat.S_ISREG(source.lstat().st_mode):
                raise ValueError("Unexpected SQLite file in Caldo's data directory")
            copy(source, saved / name)
    sync_dir(saved)
    (journal / "trial.lock").touch(exist_ok=False)
    with (journal / "database.json").open("x") as record:
        json.dump(str(database_dir), record)
        record.flush()
        os.fsync(record.fileno())
    sync_dir(journal)


def restore_database(journal):
    directory = Path(json.loads((journal / "database.json").read_text()))
    saved = journal / "database"
    directory.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".caldo-restore-", dir=directory) as work:
        for name in DATABASE_FILES:
            original = saved / name
            destination = directory / name
            if original.exists():
                replacement = Path(work) / name
                copy(original, replacement)
                replacement.replace(destination)
            else:
                destination.unlink(missing_ok=True)
    sync_dir(directory)


def retire(journal):
    # Remove the active name before deleting any part of the backup.
    retired = Path(tempfile.mkdtemp(prefix=".caldo-cleanup-", dir=journal.parent))
    journal.replace(retired)
    sync_dir(journal.parent)
    shutil.rmtree(retired)


def recover(installed, journal):
    if not journal.exists():
        return False
    if journal.is_symlink() or not (journal / "recover.py").is_file():
        raise ValueError("Unexpected Caldo update journal")
    trial = installed / TRIAL
    committed = (journal / "healthy").is_file()
    rolling_back = trial.exists() and not committed
    if rolling_back:
        # Keep the trial marker visible until the previous data is durable.
        with (journal / "trial.lock").open("rb") as lock:
            # Even after the supervisor is killed, finish waiting for its
            # child to release the database before restoring the old files.
            fcntl.flock(lock, fcntl.LOCK_EX)
            restore_database(journal)
        exchange(installed, journal / "caldo")
        sync_dir(journal)
        sync_dir(installed.parent)
    elif committed:
        # Keep the recorded decision through interruption during cleanup.
        sync_dir(journal)
        trial.unlink(missing_ok=True)
        sync_dir(installed)
    retire(journal)
    return rolling_back


def program(installed):
    candidate = installed / "caldo-bin"
    return candidate if candidate.is_file() else installed / "caldo"


def start_trial(installed, journal, timeout):
    supervisor = os.getpid()

    def cancel_with_supervisor():
        # A dead supervisor cannot leave a trial using the database during recovery.
        if LIBC.prctl(1, signal.SIGKILL, 0, 0, 0) or os.getppid() != supervisor:
            os._exit(1)

    with contextlib.ExitStack() as stack:
        local, remote = socket.socketpair()
        stack.enter_context(local)
        stack.enter_context(remote)
        with (journal / "trial.lock").open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            child = subprocess.Popen(
                [program(installed)],
                env={
                    **os.environ,
                    READY_FD: str(remote.fileno()),
                    TRIAL_LOCK_FD: str(lock.fileno()),
                    "CALDO_UPDATE_TRIAL": "1",
                    "CALDO_UPDATE_ROLLED_BACK": "0",
                },
                pass_fds=(remote.fileno(), lock.fileno()),
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                preexec_fn=cancel_with_supervisor,
            )
        remote.close()
        committed = False
        try:
            local.settimeout(timeout)
            if local.recv(1) != b"r":
                return False
            with (journal / "healthy").open("xb") as decision:
                os.fsync(decision.fileno())
            sync_dir(journal)
            committed = True
            local.sendall(b"c")
            # The runner has disabled its supervisor-death signal before exiting
            # this handshake. A normal app exit can also close the socket.
            local.settimeout(5)
            local.recv(1)
        except (ConnectionError, TimeoutError):
            pass
        finally:
            if not committed:
                child.kill()
                child.wait()
    return committed


def install(installed, archive, digest, database_dir, timeout=60):
    journal = journal_of(installed)
    restart = False
    rolled_back = False
    with lock_parent(installed, wait=False):
        recover(installed, journal)
        stage = Path(tempfile.mkdtemp(prefix=".caldo-staging-", dir=installed.parent))
        try:
            extract(archive, digest, stage)
            copy(Path(__file__).resolve(), stage / "recover.py")
            sync_dir(stage)
            stage.rename(journal)
            sync_dir(journal.parent)
        finally:
            if stage.exists():
                shutil.rmtree(stage)
        try:
            print("ready", flush=True)
            # Dart commits, then exiting closes the pipe. SQLite and the
            # single-instance GTK registration are gone before the swap.
            if sys.stdin.read() != "install\n":
                return
            restart = True
            snapshot(database_dir, journal)
            exchange(installed, journal / "caldo")
            sync_dir(journal)
            sync_dir(installed.parent)
            restart = not start_trial(installed, journal, timeout)
        finally:
            rolled_back = recover(installed, journal)
            if restart:
                subprocess.Popen(
                    [program(installed)],
                    env={
                        **os.environ,
                        "CALDO_UPDATE_TRIAL": "0",
                        "CALDO_UPDATE_ROLLED_BACK": "1",
                        "CALDO_UPDATE_FAILED_DIGEST": digest,
                    },
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
    if not restart and not rolled_back:
        archive.unlink(missing_ok=True)


def launch(installed, args):
    with lock_parent(installed, wait=True):
        if recover(installed, journal_of(installed)):
            os.environ["CALDO_UPDATE_ROLLED_BACK"] = "1"
    binary = program(installed)
    os.execv(binary, [str(binary), *args])


if __name__ == "__main__":
    try:
        action, bundle, *args = sys.argv[1:]
        if action == "install":
            archive, digest, database = args
            install(Path(bundle), Path(archive), digest, Path(database))
        elif action == "launch":
            launch(Path(bundle), args)
        else:
            raise ValueError("Unknown Caldo update action")
    except LegacyBundle:
        print("manual", flush=True)
    except (OSError, ValueError, tarfile.TarError) as error:
        print(f"Linux update: {error}", file=sys.stderr)
        sys.exit(1)
