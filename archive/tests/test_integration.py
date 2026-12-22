#!/usr/bin/env python3
"""Integration tests for md-archive."""

import concurrent.futures
import os
import random
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
import zipfile
import io

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "zig-out", "bin", "md-archive")
TAP = os.path.join(ROOT, "md-archive.tap")


def run(cmd, env=None, input_bytes=None, timeout=30, check=False):
    p = subprocess.run(
        cmd,
        env=env,
        input=input_bytes,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout,
    )
    if check and p.returncode != 0:
        raise AssertionError(
            f"Command failed ({p.returncode}): {cmd}\n"
            f"stdout: {p.stdout.decode(errors='replace')}\n"
            f"stderr: {p.stderr.decode(errors='replace')}"
        )
    return p


def make_raw_zstd_frame(payload: bytes) -> bytes:
    """Create a valid Zstandard frame using raw (uncompressed) blocks (RFC 8878).
    Works without needing external zstd binary."""
    out = bytearray()
    # Frame magic (LE)
    out += struct.pack("<I", 0xFD2FB528)
    # Frame_Header_Descriptor: Single_Segment=1 (bit 5), FCS_Flag=2 (4-byte size)
    # Actually use Single_Segment=0, Window_Descriptor=0, no checksum, no dict, FCS=4 bytes (0x80)
    fhd = (2 << 6) | (1 << 5)  # FCS=4 bytes, Single_Segment=1 (no window descriptor)
    out.append(fhd)
    out += struct.pack("<I", len(payload))
    # Emit blocks <= 128 KiB each
    pos = 0
    total = len(payload)
    while pos < total or (total == 0 and pos == 0):
        chunk = payload[pos : pos + 65536]
        pos += len(chunk)
        last = 1 if pos >= total else 0
        block_type = 0  # Raw_Block
        hdr = last | (block_type << 1) | (len(chunk) << 3)
        out += struct.pack("<I", hdr)[:3]
        out += chunk
        if total == 0:
            break
    return bytes(out)


def mount_archive(arch, env=None, idle_timeout=60, cache_cap_mb=64):
    p = run(
        [BIN, "mount", "--idle-timeout", str(idle_timeout), "--cache-cap-mb", str(cache_cap_mb), arch],
        env=env,
        timeout=20,
        check=True,
    )
    mp = p.stdout.decode().strip()
    assert mp and os.path.isdir(mp), f"Bad mountpoint: {mp!r}"
    return mp


def umount_archive(target):
    run([BIN, "umount", target], timeout=15)


def make_mock_dialog(bin_dir, responses):
    """Create a fake md-dialog script on PATH that reads lines from state file."""
    state_file = os.path.join(bin_dir, "pw_state")
    log_file = os.path.join(bin_dir, "dialog.log")
    with open(state_file, "w") as f:
        for r in responses:
            f.write(r + "\n")
    script = os.path.join(bin_dir, "md-dialog")
    with open(script, "w") as f:
        f.write(f"""#!/usr/bin/env python3
import sys, os
args = sys.argv[1:]
with open({log_file!r}, 'a') as lf:
    lf.write(' '.join(args) + '\\n')
if '--password' in args:
    with open({state_file!r}, 'r') as sf:
        lines = sf.read().splitlines()
    if not lines:
        sys.exit(1)
    nxt = lines[0]
    with open({state_file!r}, 'w') as sf:
        sf.write('\\n'.join(lines[1:]) + ('\\n' if len(lines) > 1 else ''))
    if nxt == '__CANCEL__':
        sys.exit(1)
    print(nxt)
    sys.exit(0)
if '--progress' in args:
    sys.stdin.read()
    sys.exit(0)
if '--error' in args or '--info' in args or '--warning' in args:
    sys.exit(0)
if '--question' in args:
    sys.exit(1)
if '--forms' in args:
    print('tap_out|zip')
    sys.exit(0)
if '--file-selection' in args:
    if os.path.exists({state_file!r}):
        with open({state_file!r}) as sf:
            txt = sf.read().strip()
        if txt:
            print(txt.splitlines()[0])
            sys.exit(0)
    sys.exit(1)
sys.exit(0)
""")
    os.chmod(script, 0o755)
    return script, log_file


def verify_tree(mp, expected):
    """Verify every relative path in expected {rel: bytes} exists in mp with exact contents."""
    for rel, data in expected.items():
        full = os.path.join(mp, rel)
        assert os.path.exists(full), f"Missing in mount: {rel}"
        with open(full, "rb") as f:
            got = f.read()
        assert got == data, f"Mismatch for {rel}: got {len(got)} bytes, want {len(data)}"


def test_all():
    assert os.path.isfile(BIN) and os.access(BIN, os.X_OK), f"Binary missing: {BIN}"
    base_tmp = tempfile.mkdtemp(prefix="md-archive-test-")
    results = []
    latency_info = {}

    def record(name, ok, detail=""):
        results.append((name, ok, detail))
        status = "PASS" if ok else "FAIL"
        print(f"  [{status}] {name}" + (f" -- {detail}" if detail else ""))

    try:
        # Prepare isolated XDG_RUNTIME_DIR inside tmp so we never clutter user's runtime dir
        rt_dir = os.path.join(base_tmp, "rt")
        os.makedirs(rt_dir, mode=0o700)
        base_env = os.environ.copy()
        base_env["XDG_RUNTIME_DIR"] = rt_dir
        # Ensure real md-dialog/zenity doesn't pop up during non-dialog tests
        empty_bin = os.path.join(base_tmp, "no_dialog")
        os.makedirs(empty_bin)
        make_mock_dialog(empty_bin, [])
        base_env["PATH"] = f"{empty_bin}:{base_env.get('PATH', '')}"

        # ---- Build sample source tree ----
        src_dir = os.path.join(base_tmp, "src")
        os.makedirs(os.path.join(src_dir, "sub dir"))
        files = {
            "hello.txt": b"Hello from md-archive!\n" * 100,
            "sub dir/unicodé file.txt": "Unicode content: café 日本語 🚀\n".encode("utf-8"),
            "empty.txt": b"",
            "binary.bin": bytes(range(256)) * 64,
        }
        for rel, data in files.items():
            full = os.path.join(src_dir, rel)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "wb") as f:
                f.write(data)

        # Large file for streaming latency measurement (8 MiB semi-compressible pattern)
        large_dir = os.path.join(base_tmp, "large")
        os.makedirs(large_dir)
        large_path = os.path.join(large_dir, "big.bin")
        rng = random.Random(42)
        chunk = bytearray()
        for i in range(65536):
            chunk.append((i * 31 + rng.randint(0, 7)) & 0xFF)
        large_bytes = bytes(chunk) * 128  # 8 MiB
        with open(large_path, "wb") as f:
            f.write(large_bytes)

        # Nested archive (inner zip)
        inner_zip = os.path.join(base_tmp, "inner.zip")
        run([BIN, "create", "--no-dialog", "--format", "zip", "--name", "inner", "--folder", base_tmp,
             os.path.join(src_dir, "hello.txt")], env=base_env, check=True)
        shutil.copy2(inner_zip, os.path.join(src_dir, "nested.zip"))
        with open(inner_zip, "rb") as f:
            files["nested.zip"] = f.read()

        # Expected relative paths when created from src_dir entries
        src_items = [os.path.join(src_dir, n) for n in sorted(os.listdir(src_dir))]

        # ---- 1. Create archives with md-archive create ----
        fix_dir = os.path.join(base_tmp, "fixtures")
        os.makedirs(fix_dir)
        format_archives = {}
        for fmt, ext in [
            ("zip", ".zip"),
            ("7z", ".7z"),
            ("tar", ".tar"),
            ("tar.gz", ".tar.gz"),
            ("tar.xz", ".tar.xz"),
            ("tar.bz2", ".tar.bz2"),
        ]:
            p = run(
                [BIN, "create", "--no-dialog", "--format", fmt, "--name", f"sample", "--folder", fix_dir] + src_items,
                env=base_env, check=True,
            )
            out_path = os.path.join(fix_dir, f"sample{ext}")
            assert os.path.isfile(out_path), f"Missing created archive: {out_path}"
            format_archives[fmt] = out_path
            record(f"create {fmt}", True, f"{os.path.getsize(out_path)} bytes")

        # Create .tar.zst using pure-Python raw zstd frame wrapping tar
        tar_buf = io.BytesIO()
        with tarfile.open(fileobj=tar_buf, mode="w") as tf:
            for rel, data in files.items():
                ti = tarfile.TarInfo(rel)
                ti.size = len(data)
                tf.addfile(ti, io.BytesIO(data))
        zst_tar_path = os.path.join(fix_dir, "sample.tar.zst")
        with open(zst_tar_path, "wb") as f:
            f.write(make_raw_zstd_frame(tar_buf.getvalue()))
        format_archives["tar.zst"] = zst_tar_path
        record("fixture tar.zst (raw zstd frame)", True, f"{os.path.getsize(zst_tar_path)} bytes")

        # Single-file .gz / .bz2 / .xz / .zst fixtures
        import gzip, bz2, lzma
        single_payload = b"Single stream test payload!\n" * 500
        with gzip.open(os.path.join(fix_dir, "single.txt.gz"), "wb") as f:
            f.write(single_payload)
        with bz2.open(os.path.join(fix_dir, "single.txt.bz2"), "wb") as f:
            f.write(single_payload)
        with lzma.open(os.path.join(fix_dir, "single.txt.xz"), "wb") as f:
            f.write(single_payload)
        with open(os.path.join(fix_dir, "single.txt.zst"), "wb") as f:
            f.write(make_raw_zstd_frame(single_payload))

        # ---- 2. List & FUSE mount byte-for-byte verification for every format ----
        for fmt, arch in format_archives.items():
            lp = run([BIN, "list", arch], env=base_env, check=True)
            lout = lp.stdout.decode(errors="replace")
            assert "hello.txt" in lout and "unicodé file.txt" in lout, f"Missing entries in list for {fmt}: {lout}"
            mp = mount_archive(arch, env=base_env)
            try:
                verify_tree(mp, files)
                # Read-only check (EROFS)
                ro_ok = False
                try:
                    with open(os.path.join(mp, "should_fail.txt"), "w") as f:
                        f.write("nope")
                except OSError as e:
                    ro_ok = (e.errno == 30)  # EROFS
                assert ro_ok, f"Expected EROFS on write in {fmt}"
                # Backward seek check
                with open(os.path.join(mp, "binary.bin"), "rb") as f:
                    f.seek(4096)
                    b2 = f.read(128)
                    f.seek(0)
                    b1 = f.read(128)
                assert b1 == files["binary.bin"][:128] and b2 == files["binary.bin"][4096:4224]
                # Nested archive mount check on zip
                if fmt == "zip":
                    nested_in_mp = os.path.join(mp, "nested.zip")
                    nmp = mount_archive(nested_in_mp, env=base_env)
                    try:
                        with open(os.path.join(nmp, "hello.txt"), "rb") as nf:
                            assert nf.read() == files["hello.txt"]
                    finally:
                        umount_archive(nmp)
                    record("nested archive mount", True)
                record(f"mount+verify+EROFS+seek {fmt}", True)
            finally:
                umount_archive(mp)

        # ---- 2b. Single-file compressed streams ----
        for ext in [".gz", ".bz2", ".xz", ".zst"]:
            arch = os.path.join(fix_dir, f"single.txt{ext}")
            lp = run([BIN, "list", arch], env=base_env, check=True)
            mp = mount_archive(arch, env=base_env)
            try:
                entries = os.listdir(mp)
                assert len(entries) == 1, f"Expected 1 file in {ext}, got {entries}"
                with open(os.path.join(mp, entries[0]), "rb") as f:
                    got = f.read()
                assert got == single_payload, f"{ext} mismatch: {len(got)} vs {len(single_payload)}"
                record(f"single-file {ext}", True, f"{len(got)} bytes")
            finally:
                umount_archive(mp)

        # ---- 3. Concurrent reads test ----
        mp = mount_archive(format_archives["zip"], env=base_env)
        try:
            def read_file(rel):
                with open(os.path.join(mp, rel), "rb") as f:
                    return rel, f.read()
            with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
                futs = [ex.submit(read_file, rel) for rel in files.keys()]
                for fut in concurrent.futures.as_completed(futs):
                    rel, got = fut.result()
                    assert got == files[rel], f"Concurrent mismatch for {rel}"
            record("concurrent reads (zip, 4+ threads)", True)
        finally:
            umount_archive(mp)

        # ---- 4. Streaming / partial-read latency test ----
        for fmt in ["zip", "7z", "tar.gz"]:
            large_arch = os.path.join(fix_dir, f"large.{fmt}")
            run([BIN, "create", "--no-dialog", "--format", fmt, "--name", "large", "--folder", fix_dir, large_path],
                env=base_env, check=True)
            mp = mount_archive(large_arch, env=base_env)
            try:
                fp = os.path.join(mp, "big.bin")
                t0 = time.monotonic()
                with open(fp, "rb") as f:
                    first = f.read(65536)
                    t_first = (time.monotonic() - t0) * 1000.0
                    rest = f.read()
                    t_full = (time.monotonic() - t0) * 1000.0
                assert first + rest == large_bytes, f"Large mismatch for {fmt}"
                latency_info[fmt] = (t_first, t_full)
                record(f"streaming read 8MiB ({fmt})", True, f"first 64KiB={t_first:.1f}ms, full={t_full:.1f}ms")
            finally:
                umount_archive(mp)

        # ---- 5. Empty archive test ----
        empty_zip = os.path.join(fix_dir, "empty.zip")
        with zipfile.ZipFile(empty_zip, "w"):
            pass
        lp = run([BIN, "list", empty_zip], env=base_env, check=True)
        mp = mount_archive(empty_zip, env=base_env)
        try:
            assert os.listdir(mp) == [], f"Expected empty dir, got {os.listdir(mp)}"
            record("empty archive (zip)", True)
        finally:
            umount_archive(mp)

        # ---- 6. Multipart split .7z.001 / .7z.002 tests ----
        with open(format_archives["7z"], "rb") as f:
            raw7z = f.read()
        mid = len(raw7z) // 2
        part1 = os.path.join(fix_dir, "split.7z.001")
        part2 = os.path.join(fix_dir, "split.7z.002")
        with open(part1, "wb") as f:
            f.write(raw7z[:mid])
        with open(part2, "wb") as f:
            f.write(raw7z[mid:])

        # Open via .001
        mp = mount_archive(part1, env=base_env)
        try:
            verify_tree(mp, files)
            record("split .7z.001 mount+verify", True)
        finally:
            umount_archive(mp)

        # Open via .002 redirects to .001
        mp = mount_archive(part2, env=base_env)
        try:
            verify_tree(mp, files)
            record("split .7z.002 redirects to .001", True)
        finally:
            umount_archive(mp)

        # Selecting both .001 and .002 extracts ONCE
        ext_split = os.path.join(base_tmp, "ext_split")
        run([BIN, "extract", "--no-dialog", "--to", ext_split, part1, part2], env=base_env, check=True)
        assert os.listdir(ext_split).count("hello.txt") == 1
        assert not os.path.exists(os.path.join(ext_split, "hello.txt.1")), "Should not extract twice!"
        record("split dedup selection extracts once", True)

        # Missing volume error (only .002, no .001)
        miss_dir = os.path.join(base_tmp, "miss1")
        os.makedirs(miss_dir)
        shutil.copy2(part2, os.path.join(miss_dir, "only.7z.002"))
        p = run([BIN, "extract", "--no-dialog", "--to", miss_dir, os.path.join(miss_dir, "only.7z.002")], env=base_env)
        err_txt = p.stderr.decode(errors="replace")
        assert p.returncode != 0 and "only.7z.001" in err_txt, f"Bad missing-first msg: {err_txt}"
        record("missing first volume error", True, err_txt.strip())

        # Missing middle volume gap (.001 + .003, missing .002)
        gap_dir = os.path.join(base_tmp, "gap")
        os.makedirs(gap_dir)
        with open(os.path.join(gap_dir, "gap.7z.001"), "wb") as f:
            f.write(raw7z[:mid])
        with open(os.path.join(gap_dir, "gap.7z.003"), "wb") as f:
            f.write(raw7z[mid:])
        p = run([BIN, "extract", "--no-dialog", "--to", gap_dir, os.path.join(gap_dir, "gap.7z.001")], env=base_env)
        err_txt = p.stderr.decode(errors="replace")
        assert p.returncode != 0 and "gap.7z.002" in err_txt, f"Bad gap msg: {err_txt}"
        record("missing middle volume error", True, err_txt.strip())

        # ---- 7. Password tests (via mock md-dialog, zero passwords in argv!) ----
        pw_secret = "s3cr3t-P@ss!"
        # Create encrypted zip (AES-256), encrypted 7z, and header-encrypted 7z
        enc_zip = os.path.join(fix_dir, "enc.zip")
        run([BIN, "create", "--no-dialog", "--format", "zip", "--name", "enc", "--folder", fix_dir,
             "--password-stdin", os.path.join(src_dir, "hello.txt")],
            env=base_env, input_bytes=(pw_secret + "\n").encode(), check=True)
        enc_7z = os.path.join(fix_dir, "enc.7z")
        run([BIN, "create", "--no-dialog", "--format", "7z", "--name", "enc", "--folder", fix_dir,
             "--password-stdin", os.path.join(src_dir, "hello.txt")],
            env=base_env, input_bytes=(pw_secret + "\n").encode(), check=True)
        enc_7z_he = os.path.join(fix_dir, "enc_he.7z")
        run([BIN, "create", "--no-dialog", "--format", "7z", "--name", "enc_he", "--folder", fix_dir,
             "--password-stdin", "--encrypt-headers", os.path.join(src_dir, "hello.txt")],
            env=base_env, input_bytes=(pw_secret + "\n").encode(), check=True)

        # Verify list sees encrypted flag on enc.zip and enc.7z
        lp = run([BIN, "list", enc_zip], env=base_env, check=True)
        assert "encrypted" in lp.stdout.decode(), f"enc.zip should show encrypted flag: {lp.stdout.decode()}"
        record("encrypted zip detection (list)", True)

        lp = run([BIN, "list", enc_7z], env=base_env, check=True)
        assert "encrypted" in lp.stdout.decode(), f"enc.7z should show encrypted flag: {lp.stdout.decode()}"
        record("encrypted 7z detection (list)", True)

        # Helper to make env with mock md-dialog
        def mock_env(responses, tag):
            mdir = os.path.join(base_tmp, f"mdlg_{tag}")
            os.makedirs(mdir, exist_ok=True)
            _, lf = make_mock_dialog(mdir, responses)
            e = os.environ.copy()
            e["XDG_RUNTIME_DIR"] = rt_dir
            e["PATH"] = f"{mdir}:{e.get('PATH', '')}"
            return e, lf

        # enc.zip: lazy prompt on first read via FUSE, retry on wrong password
        e_zip, _ = mock_env(["wrongpw", pw_secret], "zip")
        mp = mount_archive(enc_zip, env=e_zip)
        try:
            with open(os.path.join(mp, "hello.txt"), "rb") as f:
                assert f.read() == files["hello.txt"]
            record("enc.zip AES lazy prompt + wrong-pw retry (FUSE)", True)
        finally:
            umount_archive(mp)

        # enc_he.7z: header-encrypted prompts at mount time, retry on wrong password
        e_he, _ = mock_env(["bad1", pw_secret], "7z_he")
        mp = mount_archive(enc_7z_he, env=e_he)
        try:
            with open(os.path.join(mp, "hello.txt"), "rb") as f:
                assert f.read() == files["hello.txt"]
            record("enc_he.7z header-encrypted upfront prompt + retry (FUSE)", True)
        finally:
            umount_archive(mp)

        # enc_he.7z: cancel cleanly
        e_cancel, _ = mock_env(["__CANCEL__"], "cancel")
        p = run([BIN, "mount", enc_7z_he], env=e_cancel, timeout=10)
        assert p.returncode != 0, "Cancelled password should fail mount"
        record("enc_he.7z password cancel cleanly", True)

        # enc.7z: extract via mock dialog
        e_ext, _ = mock_env(["bad", pw_secret], "ext7z")
        ext_pw = os.path.join(base_tmp, "ext_pw")
        run([BIN, "extract", "--to", ext_pw, enc_7z], env=e_ext, check=True)
        with open(os.path.join(ext_pw, "hello.txt"), "rb") as f:
            assert f.read() == files["hello.txt"]
        record("enc.7z extract with dialog retry", True)

        # ---- 8. Safety tests: path traversal & symlink escape ----
        evil_zip = os.path.join(fix_dir, "evil.zip")
        with zipfile.ZipFile(evil_zip, "w") as zf:
            zf.writestr("../escape1.txt", b"EVIL1")
            zf.writestr("a/../../escape2.txt", b"EVIL2")
            zf.writestr("safe.txt", b"SAFE")
        evil_out = os.path.join(base_tmp, "evil_out")
        os.makedirs(evil_out)
        run([BIN, "extract", "--no-dialog", "--to", evil_out, evil_zip], env=base_env, check=True)
        assert not os.path.exists(os.path.join(base_tmp, "escape1.txt"))
        assert not os.path.exists(os.path.join(base_tmp, "escape2.txt"))
        assert os.path.isfile(os.path.join(evil_out, "safe.txt"))
        mp = mount_archive(evil_zip, env=base_env)
        try:
            assert os.listdir(mp) == ["safe.txt"], f"Evil zip exposed: {os.listdir(mp)}"
            record("path-traversal zip rejected (extract + FUSE)", True)
        finally:
            umount_archive(mp)

        # Symlink escape tar
        evil_tar = os.path.join(fix_dir, "evil_sym.tar")
        outside_target = os.path.join(base_tmp, "outside_pwn.txt")
        with tarfile.open(evil_tar, "w") as tf:
            ti = tarfile.TarInfo("lnk")
            ti.type = tarfile.SYMTYPE
            ti.linkname = "../"
            tf.addfile(ti)
            ti2 = tarfile.TarInfo("lnk/outside_pwn.txt")
            data = b"PWNED"
            ti2.size = len(data)
            tf.addfile(ti2, io.BytesIO(data))
            ti3 = tarfile.TarInfo("ok.txt")
            okd = b"OK"
            ti3.size = len(okd)
            tf.addfile(ti3, io.BytesIO(okd))
        sym_out = os.path.join(base_tmp, "sym_out")
        os.makedirs(sym_out)
        run([BIN, "extract", "--no-dialog", "--to", sym_out, evil_tar], env=base_env)
        assert not os.path.exists(outside_target), "Symlink escape wrote outside target!"
        record("symlink-escape tar blocked", True)

        # ---- 9. Smart extract (--here single vs multi, non-clashing) ----
        single_zip = os.path.join(fix_dir, "single_top.zip")
        run([BIN, "create", "--no-dialog", "--format", "zip", "--name", "single_top", "--folder", fix_dir,
             os.path.join(src_dir, "hello.txt")], env=base_env, check=True)
        here_dir = os.path.join(base_tmp, "here")
        os.makedirs(here_dir)
        run([BIN, "extract", "--no-dialog", "--here", "--folder", here_dir, single_zip], env=base_env, check=True)
        assert os.path.isfile(os.path.join(here_dir, "hello.txt"))
        # Second extract must NOT overwrite silently -> creates hello.txt.1
        run([BIN, "extract", "--no-dialog", "--here", "--folder", here_dir, single_zip], env=base_env, check=True)
        assert os.path.isfile(os.path.join(here_dir, "hello.txt.1"))
        # Multi top-level goes into named folder
        run([BIN, "extract", "--no-dialog", "--here", "--folder", here_dir, format_archives["zip"]], env=base_env, check=True)
        assert os.path.isdir(os.path.join(here_dir, "sample"))
        record("smart extract (--here single, non-clash, multi)", True)

        # ---- 10. Idle auto-unmount test ----
        mp_idle = mount_archive(format_archives["zip"], env=base_env, idle_timeout=2)
        assert os.path.isfile(os.path.join(mp_idle, "hello.txt"))
        deadline = time.monotonic() + 8.0
        unmounted = False
        while time.monotonic() < deadline:
            p = run([BIN, "umount", mp_idle], env=base_env)
            if p.returncode != 0:
                unmounted = True
                break
            time.sleep(0.5)
        assert unmounted, "Idle mount did not auto-unmount"
        record("idle auto-unmount (2s timeout)", True)

        # ---- 11. .tap script test ----
        tap_dir = os.path.join(base_tmp, "tap_test")
        os.makedirs(tap_dir)
        e_tap, _ = mock_env([tap_dir], "tap")
        e_tap["PATH"] = f"{os.path.dirname(BIN)}:{e_tap['PATH']}"
        run([TAP, "extract-here", tap_dir, single_zip], env=e_tap, check=True)
        assert os.path.isfile(os.path.join(tap_dir, "hello.txt"))
        tap_to = os.path.join(base_tmp, "tap_to")
        os.makedirs(tap_to)
        e_tap2, _ = mock_env([tap_to], "tap2")
        e_tap2["PATH"] = f"{os.path.dirname(BIN)}:{e_tap2['PATH']}"
        run([TAP, "extract-to", tap_dir, single_zip], env=e_tap2, check=True)
        assert os.path.isfile(os.path.join(tap_to, "hello.txt"))
        e_tap3, _ = mock_env([], "tap3")
        e_tap3["PATH"] = f"{os.path.dirname(BIN)}:{e_tap3['PATH']}"
        run([TAP, "create", tap_dir, os.path.join(src_dir, "hello.txt")], env=e_tap3, check=True)
        assert os.path.isfile(os.path.join(tap_dir, "tap_out.zip"))
        record("md-archive.tap (extract-here, extract-to, create)", True)

        # ---- 12. Fuzz / corruption resilience ----
        rng_f = random.Random(12345)
        fuzz_dir = os.path.join(base_tmp, "fuzz")
        os.makedirs(fuzz_dir)
        fuzz_cases = 0
        for fmt in ["zip", "7z", "tar.gz", "tar.xz"]:
            with open(format_archives[fmt], "rb") as f:
                orig = f.read()
            for trial in range(10):
                b = bytearray(orig)
                mode = trial % 3
                if mode == 0:
                    # Truncate
                    b = b[: rng_f.randint(0, max(1, len(b) - 1))]
                elif mode == 1:
                    # Flip random bytes
                    for _ in range(rng_f.randint(1, 20)):
                        if b:
                            idx = rng_f.randrange(len(b))
                            b[idx] ^= rng_f.randint(1, 255)
                else:
                    # Random header garbage
                    for idx in range(min(32, len(b))):
                        b[idx] = rng_f.randint(0, 255)
                fpath = os.path.join(fuzz_dir, f"fuzz_{fmt}_{trial}")
                with open(fpath, "wb") as f:
                    f.write(b)
                p = run([BIN, "list", fpath], env=base_env, timeout=5)
                assert p.returncode >= 0, f"Crash (signal {p.returncode}) on {fpath}"
                fuzz_cases += 1
        record(f"fuzz/corruption resilience ({fuzz_cases} cases)", True)

        print("\n=== SUMMARY ===")
        passed = sum(1 for _, ok, _ in results if ok)
        print(f"Passed: {passed}/{len(results)}")
        if latency_info:
            print("Streaming latency (8 MiB file):")
            for fmt, (t1, tf) in latency_info.items():
                print(f"  {fmt:8s}: first 64 KiB = {t1:.1f} ms, full read = {tf:.1f} ms")
        if passed != len(results):
            sys.exit(1)

    finally:
        # Ensure nothing remains mounted under base_tmp
        shutil.rmtree(base_tmp, ignore_errors=True)


if __name__ == "__main__":
    test_all()
