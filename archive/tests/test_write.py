#!/usr/bin/env python3
"""Tests of changing mounted archives. The same changes are made in a mount and in a plain folder,
and the archive that was saved must then hold what the folder holds."""

import concurrent.futures
import errno
import os
import random
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import zipfile
from pathlib import Path

from test_integration import BIN, make_mock_dialog, run

FORMATS = ["zip", "7z", "tar", "tar.gz", "tar.xz", "tar.bz2"]


class Box:
    """Folders of its own for one test, with a stand-in md-dialog that gives the passwords."""

    def __init__(self, root, name, passwords=()):
        self.dir = Path(root, name)
        for sub in ("rt", "bin", "cache", "work"):
            (self.dir / sub).mkdir(parents=True, mode=0o700)
        make_mock_dialog(str(self.dir / "bin"), list(passwords))
        self.env = {**os.environ, "XDG_RUNTIME_DIR": str(self.dir / "rt"), "XDG_CACHE_HOME": str(self.dir / "cache"),
                    "PATH": f"{self.dir / 'bin'}:{os.environ['PATH']}"}
        self.work = self.dir / "work"

    def md(self, *args, check=True, **kw):
        return run([BIN, *map(str, args)], env=self.env, check=check, **kw).stdout.decode().strip()

    def create(self, fmt, source, *args, **kw):
        names = sorted(str(p) for p in source.iterdir())
        return Path(self.md("create", "--no-dialog", "--format", fmt, "--name", "a", "--folder", self.work, *args, *names, **kw))

    def mount(self, archive, *args):
        return Path(self.md("mount", *args, archive))

    def leftovers(self):
        """Files of the write layer that should be gone."""
        found = [p for base in ("rt/minidesktop", "cache/minidesktop") for p in (self.dir / base / "changes").glob("*")]
        return found + list(self.work.glob(".md-archive*"))


def fill(folder):
    (folder / "sub/deep").mkdir(parents=True)
    (folder / "hello.txt").write_bytes(b"hello\n" * 500)
    (folder / "empty").touch()
    (folder / "sub/unicodé 日本.bin").write_bytes(random.Random(1).randbytes(300_000))
    (folder / "sub/deep/run.sh").write_bytes(b"#!/bin/sh\n")
    (folder / "sub/deep/run.sh").chmod(0o755)
    (folder / "sub/keep.txt").write_bytes(b"unchanged" * 1000)
    (folder / "link").symlink_to("sub/keep.txt")
    os.utime(folder / "sub/keep.txt", (1_500_000_000, 1_500_000_000))


def tree(folder, times=()):
    """What a folder holds: {path: (kind, executable or not, contents)}."""
    out = {}
    for base, dirs, files in os.walk(folder):
        for name in dirs + files:
            path = Path(base, name)
            rel, st = str(path.relative_to(folder)), path.lstat()
            if stat.S_ISLNK(st.st_mode):
                out[rel] = ("link", os.readlink(path))
            elif stat.S_ISDIR(st.st_mode):
                out[rel] = ("dir",)
            else:
                out[rel] = ("file", bool(st.st_mode & 0o100), path.read_bytes())
            if rel in times:
                out[rel] += (int(st.st_mtime),)
    return out


def change(top):
    """Every kind of change, the way programs make them."""
    (top / "new.txt").write_text("new file")
    (top / "new dir/inner").mkdir(parents=True)
    (top / "new dir/inner/big.bin").write_bytes(random.Random(2).randbytes(3_000_000))
    with open(top / "hello.txt", "ab") as f:
        f.write(b"appended")
    with open(top / "sub/unicodé 日本.bin", "r+b") as f:
        f.seek(200_000)
        f.write(b"X" * 1000)
        f.truncate(250_000)
    (top / "sub/keep.txt").rename(top / "sub/moved.txt")
    (top / "sub/deep").rename(top / "new dir/deep")
    (top / "empty").unlink()
    (top / "empty dir").mkdir()
    (top / "new link").symlink_to("new.txt")
    (top / "new.txt").chmod(0o755)
    temp = top / ".new.txt.tmp"  # an editor's save
    temp.write_text("saved by an editor")
    temp.replace(top / "new.txt")
    os.utime(top / "sub/moved.txt", (1_600_000_000, 1_600_000_000))
    shutil.copytree(top / "new dir", top / "copy", symlinks=True)
    shutil.rmtree(top / "copy/inner")


def test_changes(root, fmt):
    box = Box(root, f"changes-{fmt}")
    plain = box.dir / "plain"
    fill(plain)
    archive = box.create(fmt, plain)
    archive.chmod(0o640)
    mount = box.mount(archive)
    assert tree(mount) == tree(plain), "differs before any change"
    change(mount)
    change(plain)
    times = ("sub/moved.txt",)
    assert tree(mount, times) == tree(plain, times), "differs while mounted"
    box.md("umount", archive)
    assert not mount.exists() and box.leftovers() == [], box.leftovers()
    assert stat.S_IMODE(archive.stat().st_mode) == 0o640
    # Read by something else than md-archive where Python can.
    out = box.dir / "out"
    if fmt == "zip":
        with zipfile.ZipFile(archive) as z:
            assert z.testzip() is None
            names = {n.rstrip("/") for n in z.namelist()}
        assert names == set(tree(plain)), names ^ set(tree(plain))
    elif fmt.startswith("tar"):
        with tarfile.open(archive) as t:
            t.extractall(out, filter="fully_trusted")
        assert tree(out, times) == tree(plain, times)
    mount = box.mount(archive)
    assert tree(mount, times) == tree(plain, times), "differs when mounted again"
    for path in sorted(mount.iterdir()):  # and down to nothing
        shutil.rmtree(path) if path.is_dir() and not path.is_symlink() else path.unlink()
    box.md("umount", archive)
    mount = box.mount(archive)
    assert list(mount.iterdir()) == []
    box.md("umount", archive)


def test_random(root, fmt):
    """Random changes over several mounts."""
    box = Box(root, f"random-{fmt}")
    plain = box.dir / "plain"
    fill(plain)
    archive = box.create(fmt, plain)
    rng = random.Random(fmt)
    for _ in range(4):
        mount = box.mount(archive)
        for _ in range(60):
            dirs = ["."] + sorted(k for k, v in tree(plain).items() if v[0] == "dir")
            files = sorted(k for k, v in tree(plain).items() if v[0] == "file")
            op, folder, name = rng.choice("wwwarmtdux"), rng.choice(dirs), f"n{rng.randrange(40)}"
            some, seed = rng.choice(files or ["none"]), rng.randrange(1 << 30)
            if folder == "." and op in "mx":
                continue
            results = []
            for top in (mount, plain):
                data = random.Random(seed).randbytes(seed % 20_000)
                try:
                    if op == "w": (top / folder / name).write_bytes(data)
                    elif op == "a": (top / some).open("ab").write(data)
                    elif op == "r": os.rename(top / some, top / folder / name)
                    elif op == "m": os.rename(top / folder, top / rng_pick(dirs, seed) / name)
                    elif op == "t": os.truncate(top / some, seed % 5000)
                    elif op == "d": (top / folder / name).mkdir()
                    elif op == "u": (top / some).unlink()
                    elif op == "x": os.rmdir(top / folder)
                    results.append(None)
                except OSError as e:
                    results.append(e.errno)
            assert results[0] == results[1], (op, folder, name, some, results)
        assert tree(mount) == tree(plain)
        box.md("umount", archive)
    mount = box.mount(archive)
    assert tree(mount) == tree(plain)
    box.md("umount", archive)
    assert box.leftovers() == []


def rng_pick(items, seed):
    return items[seed % len(items)]


def test_saves_by_itself(root):
    box = Box(root, "autosave")
    plain = box.dir / "plain"
    fill(plain)
    archive = box.create("zip", plain)
    mount = box.mount(archive)

    def names():
        with zipfile.ZipFile(archive) as z:
            return z.namelist()

    with open(mount / "slow.txt", "w") as f:
        f.write("half")
        f.flush()
        time.sleep(3)
        assert "slow.txt" not in names(), "saved while a file was being written"
    wait_for(lambda: "slow.txt" in names())
    (mount / "second.txt").write_text("2")  # after a save, on top of it
    assert (mount / "slow.txt").read_text() == "half" and (mount / "hello.txt").read_bytes() == b"hello\n" * 500
    wait_for(lambda: "second.txt" in names())
    # Logging out: the daemon gets a signal.
    (mount / "third.txt").write_text("3")
    pid = daemon_of(archive)
    os.kill(pid, signal.SIGTERM)
    wait_for(lambda: not Path(f"/proc/{pid}").exists())
    assert {"slow.txt", "second.txt", "third.txt"} <= set(names())
    assert not mount.exists() and box.leftovers() == []


def wait_for(done, seconds=10):
    end = time.monotonic() + seconds
    while not done():
        assert time.monotonic() < end, "nothing happened"
        time.sleep(0.05)


def daemon_of(archive):
    out = subprocess.run(["pgrep", "-f", f"mount --foreground .*{archive}"], stdout=subprocess.PIPE).stdout.split()
    assert len(out) == 1, out
    return int(out[0])


def test_idle(root):
    """An open file keeps the mount; without one it goes, saved."""
    box = Box(root, "idle")
    plain = box.dir / "plain"
    fill(plain)
    archive = box.create("7z", plain)
    mount = box.mount(archive, "--idle-timeout", "2")
    with open(mount / "x", "w") as f:
        time.sleep(3.5)
        f.write("late")
    wait_for(lambda: not mount.exists())
    mount = box.mount(archive)
    assert (mount / "x").read_text() == "late"
    box.md("umount", archive)


def test_changed_elsewhere(root):
    """A newer version of the archive's file is not overwritten."""
    box = Box(root, "elsewhere")
    plain = box.dir / "plain"
    fill(plain)
    archive = box.create("zip", plain)
    mount = box.mount(archive)
    (mount / "mine.txt").write_text("mine")
    archive.unlink()
    archive.write_bytes(b"theirs")
    box.md("umount", mount)
    assert archive.read_bytes() == b"theirs"
    with zipfile.ZipFile(f"{archive}.1") as z:
        assert z.read("mine.txt") == b"mine"


def test_failed_save(root):
    """Files that could not be saved are kept with their names."""
    box = Box(root, "failed")
    plain = box.dir / "plain"
    fill(plain)
    archive = box.create("zip", plain)
    before = archive.read_bytes()
    mount = box.mount(archive)
    (mount / "sub/precious.txt").write_text("precious")
    box.work.chmod(0o500)
    box.md("umount", archive)
    box.work.chmod(0o700)
    assert archive.read_bytes() == before
    kept = list((box.dir / "cache").rglob("precious.txt"))
    assert len(kept) == 1 and kept[0].read_text() == "precious" and kept[0].parts[-2:] == ("sub", "precious.txt"), kept


def test_encrypted(root, fmt, names):
    box = Box(root, f"encrypted-{fmt}-{names}", ["wrong", "secret"])
    plain = box.dir / "plain"
    fill(plain)
    archive = box.create(fmt, plain, "--password-stdin", *(["--encrypt-headers"] if names else []), input_bytes=b"secret\n")
    mount = box.mount(archive)
    (mount / "top-secret.txt").write_text("for your eyes only")
    assert not list((box.dir / "cache").rglob("*")), "plain text on disk"
    (mount / "hello.txt").unlink()
    box.md("umount", archive)
    raw = archive.read_bytes()
    assert (b"top-secret" in raw) == (fmt == "zip") and "top-secret".encode("utf-16-le") not in raw or not names
    listing = box.md("list", archive, check=False) if not names else ""
    assert names or all("encrypted" in l for l in listing.splitlines() if l.startswith("- ") and " 0 " not in l), listing
    # The same password opens it, and only that one.
    make_mock_dialog(str(box.dir / "bin"), ["secret"])
    mount = box.mount(archive)
    assert (mount / "top-secret.txt").read_text() == "for your eyes only"
    assert (mount / "sub/keep.txt").read_bytes() == b"unchanged" * 1000 and not (mount / "hello.txt").exists()
    box.md("umount", archive)
    make_mock_dialog(str(box.dir / "bin"), ["__CANCEL__"])
    if not names:
        mount = box.mount(archive)
        try:
            (mount / "x").write_text("x")
            raise AssertionError("wrote without the password")
        except PermissionError:
            pass
        box.md("umount", archive)


def test_read_only(root):
    """What can't be changed without loss is mounted read-only."""
    box = Box(root, "read-only")
    plain = box.dir / "plain"
    fill(plain)
    twice = box.work / "twice.tar"
    hard = box.work / "hard.tar"
    with tarfile.open(twice, "w") as t:
        t.add(plain / "hello.txt", "a")
        t.add(plain / "empty", "a")
    os.link(plain / "hello.txt", plain / "hard")
    with tarfile.open(hard, "w") as t:
        t.add(plain, ".")
    evil = box.work / "evil.zip"
    with zipfile.ZipFile(evil, "w") as z:
        z.writestr("../out", "x")
    single = box.work / "one.txt.gz"
    single.write_bytes(__import__("gzip").compress(b"one"))
    fixed = box.create("zip", plain)
    fixed.chmod(0o400)
    for archive in (twice, hard, evil, single, fixed):
        mount = box.mount(archive)
        try:
            (mount / "x").touch()
            raise AssertionError(f"{archive} is writable")
        except OSError as e:
            assert e.errno == errno.EROFS, e
        box.md("umount", archive)


def test_dot_paths(root):
    """`tar -C dir .` has "./" and paths that begin with it."""
    box = Box(root, "dot")
    plain = box.dir / "plain"
    fill(plain)
    archive = box.work / "dot.tar.gz"
    with tarfile.open(archive, "w:gz") as t:
        t.add(plain, ".")
    for top in (box.mount(archive), plain):
        (top / "sub").rename(top / "bus")
        (top / "n").write_text("n")
    box.md("umount", archive)
    out = box.dir / "out"
    with tarfile.open(archive) as t:
        t.extractall(out, filter="fully_trusted")
    assert tree(out) == tree(plain)


def test_details(root):
    box = Box(root, "details")
    plain = box.dir / "plain"
    fill(plain)
    archive = box.create("zip", plain)
    moved = archive.rename(box.work / "comma, and space.zip")
    mount = box.mount(moved)
    try:
        (mount / ".Trash-1000").mkdir()
        raise AssertionError("made a trash folder")
    except PermissionError:
        pass
    with open(mount / "gone", "w+") as f:  # removed while open
        f.write("still here")
        f.flush()
        (mount / "gone").unlink()
        f.seek(0)
        assert f.read() == "still here"
    many = mount / "many"
    many.mkdir()
    for i in range(3000):
        (many / f"{i:05}").touch()
    assert len(os.listdir(many)) == 3000
    shutil.rmtree(many)  # removes while it lists
    assert os.statvfs(mount).f_bavail > 0
    # An archive inside the archive.
    inner = box.dir / "inner.zip"
    with zipfile.ZipFile(inner, "w") as z:
        z.writestr("a", "a")
    shutil.copy(inner, mount / "inner.zip")
    nested = box.mount(mount / "inner.zip")
    (nested / "b").write_text("b")
    box.md("umount", nested)
    # Opening it again at once waits until it is saved.
    (mount / "last").write_text("last")
    subprocess.run(["fusermount3", "-u", mount], check=True)
    mount = box.mount(moved)
    assert (mount / "last").read_text() == "last"
    with zipfile.ZipFile(mount / "inner.zip") as z:
        assert sorted(z.namelist()) == ["a", "b"]
    box.md("umount", moved)


def main():
    root = tempfile.mkdtemp(prefix="md-archive-write-")
    tests = [(test_changes, f) for f in FORMATS] + [(test_random, f) for f in FORMATS]
    tests += [(test_encrypted, "zip", False), (test_encrypted, "7z", False), (test_encrypted, "7z", True)]
    tests += [(t,) for t in (test_saves_by_itself, test_idle, test_changed_elsewhere, test_failed_save,
                             test_read_only, test_dot_paths, test_details)]
    failed = 0
    try:
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            running = [(t, pool.submit(t[0], root, *t[1:])) for t in tests]
            for test, result in running:
                name = " ".join([test[0].__name__.removeprefix("test_").replace("_", " "), *map(str, test[1:])])
                try:
                    result.result()
                    print(f"  [PASS] {name}")
                except Exception as e:
                    failed += 1
                    line = e.__traceback__
                    while line.tb_next:
                        line = line.tb_next
                    print(f"  [FAIL] {name}: {type(e).__name__}: {str(e)[:1500]} (line {line.tb_lineno})")
    finally:
        for mount in Path(root).glob("*/rt/minidesktop/archives/*/"):
            subprocess.run(["fusermount3", "-uz", mount], stderr=subprocess.DEVNULL)
        shutil.rmtree(root, ignore_errors=True)
    print(f"Passed: {len(tests) - failed}/{len(tests)}")
    sys.exit(failed > 0)


if __name__ == "__main__":
    main()
