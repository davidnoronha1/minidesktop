"""Private Wayland server. Only the mock-PAM binary ever receives key events."""
import contextlib
import os
import select
import sys
import socket
import struct
import subprocess
import tempfile


def words(*values):
    return struct.pack(f"={len(values)}I", *values)


def string(value):
    raw = value.encode() + b"\0"
    return words(len(raw)) + raw.ljust((len(raw) + 3) & ~3, b"\0")


class Server:
    def __init__(self, peer):
        self.peer = peer
        self.pending = bytearray()
        self.fds = []
        self.interfaces = {}

    def event(self, target, opcode, data=b"", fd=None):
        msg = words(target, ((8 + len(data)) << 16) | opcode) + data
        if fd is None:
            self.peer.sendall(msg)
        else:
            socket.send_fds(self.peer, [msg], [fd])

    def read(self, size):
        while len(self.pending) < size:
            data, fds, _, _ = socket.recv_fds(self.peer, 65536, 64)
            if not data:
                raise EOFError
            self.pending.extend(data)
            self.fds.extend(fds)
        data = bytes(self.pending[:size])
        del self.pending[:size]
        return data

    def request(self):
        target, opcode, size = struct.unpack("=IHH", self.read(8))
        data = self.read(size - 8)
        return target, opcode, struct.unpack(f"={len(data)//4}I", data)

    def announce(self, supported=True):
        target, opcode, (registry,) = self.request()
        assert (target, opcode) == (1, 1)
        self.registry = registry
        target, opcode, (callback,) = self.request()
        assert (target, opcode) == (1, 0)
        globals = [("wl_compositor", 4), ("wl_shm", 1), ("wl_seat", 5), ("wl_output", 3)]
        if supported:
            globals.append(("ext_session_lock_manager_v1", 1))
        for name, (interface, version) in enumerate(globals, 1):
            self.event(registry, 0, words(name) + string(interface) + words(version))
        self.event(callback, 0, words(0))
        if not supported:
            return
        for _ in globals:
            target, opcode, args = self.request()
            assert (target, opcode) == (registry, 0)
            self.interfaces[globals[args[0]-1][0]] = args[-1]
        target, opcode, (self.lock,) = self.request()
        assert (target, opcode) == (self.interfaces["ext_session_lock_manager_v1"], 1)
        self.surface(self.interfaces["wl_output"])

    def surface(self, output):
        target, op, (self.wl_surface,) = self.request()
        assert (target, op) == (self.interfaces["wl_compositor"], 0)
        target, op, (self.role, surface, dest) = self.request()
        assert (target, op, surface, dest) == (self.lock, 1, self.wl_surface, output)

    def configure(self, width, height):
        self.event(self.role, 0, words(77, width, height))
        assert self.request() == (self.role, 1, (77,))
        return self.frame(width, height)

    def settle_entrance(self):
        latest = self.frame()
        while self.pending or select.select([self.peer], [], [], 0.15)[0]:
            latest = self.frame()
        return latest

    def frame(self, width=800, height=540, release=True, request=None):
        target, op, (pool, size) = request or self.request()
        assert (target, op, size) == (self.interfaces["wl_shm"], 0, width * height * 4)
        fd = self.fds.pop(0)
        pixels = os.pread(fd, size, 0)
        os.close(fd)
        assert len(pixels) == size and len(set(pixels)) > 1
        target, op, (buffer, *params) = self.request()
        assert (target, op, params) == (pool, 0, [0, width, height, width*4, 1])
        assert self.request() == (pool, 1, ())
        assert self.request() == (self.wl_surface, 1, (buffer, 0, 0))
        assert self.request() == (self.wl_surface, 9, (0, 0, width, height))
        assert self.request() == (self.wl_surface, 6, ())
        assert self.request() == (buffer, 0, ())
        if release:
            self.event(1, 1, words(pool))
            self.event(1, 1, words(buffer))
        # Compare just the password field, even across a clock minute change.
        return pixels[height*width*2+width*4*52:height*width*2+width*4*110]

    def keyboard(self, *, terminated):
        seat = self.interfaces["wl_seat"]
        self.event(seat, 0, words(2))
        target, op, (self.kbd,) = self.request()
        assert (target, op) == (seat, 1)
        # A seat can initially lack an XKB keymap. It must remain possible to
        # render the lock UI and accept a later keymap on this keyboard.
        with tempfile.TemporaryFile() as empty:
            self.event(self.kbd, 0, words(0, 0), empty.fileno())
        keymap = b'''xkb_keymap {
            xkb_keycodes { include "evdev+aliases(qwerty)" };
            xkb_types { include "complete" };
            xkb_compatibility { include "complete" };
            xkb_symbols { include "pc+us" };
        };'''
        # niri 26.04 sends the exact byte length, without the trailing NUL.
        if terminated:
            keymap += b"\0"
        with tempfile.TemporaryFile() as f:
            f.write(keymap)
            f.flush()
            self.event(self.kbd, 0, words(1, len(keymap)), f.fileno())

    def key(self, code):
        self.event(self.kbd, 3, words(1, 1, code, 1))


@contextlib.contextmanager
def session(mock=False, detach=False):
    with tempfile.TemporaryDirectory() as directory, socket.socket(socket.AF_UNIX) as listener:
        path = directory + "/display"
        listener.bind(path)
        listener.listen()
        listener.settimeout(5)
        env = dict(os.environ, WAYLAND_DISPLAY=path)
        env.pop("WAYLAND_SOCKET", None)
        program = sys.argv[2] if mock else sys.argv[1]
        with subprocess.Popen([program] + (["-f"] if detach else []), env=env) as proc:
            peer, _ = listener.accept()
            with peer:
                peer.settimeout(5)
                yield Server(peer), proc


with session() as (server, process):
    server.announce(supported=False)
    assert process.wait(3) != 0

for accept in (False, True):
    with session(detach=True) as (server, process):
        server.announce()
        server.configure(800, 540)
        assert process.poll() is None
        server.event(server.lock, 0 if accept else 1)
        assert (process.wait(3) == 0) == accept
        if accept:
            server.settle_entrance()
            server.event(server.registry, 0, words(6) + string("wl_output") + words(3))
            target, op, args = server.request()
            assert (target, op) == (server.registry, 0)
            server.surface(args[-1])
            server.configure(640, 480)
            server.configure(480, 640)
            server.event(server.registry, 1, words(6))
            assert server.request() == (server.role, 0, ())
            assert server.request() == (server.wl_surface, 0, ())
            assert server.request() == (args[-1], 0, ())

for crash, terminated in ((True, True), (False, True), (False, False)):
    with session(mock=True) as (server, process):
        server.announce()
        server.keyboard(terminated=terminated)
        server.configure(800, 540)
        server.key(45)  # ignore keystrokes before locked
        server.event(server.lock, 0)
        idle = server.settle_entrance()
        server.key(28)  # empty Enter ignored
        server.key(45)  # x
        one_dot = server.frame()
        assert one_dot != idle
        if not crash:
            server.key(45)
            assert server.frame() != one_dot
            server.key(14)  # Backspace removes the second dot.
            assert server.frame() == one_dot
            server.key(1)  # Escape
            assert server.frame() == idle
            server.key(30)  # a
            server.frame()
        server.key(28)
        server.frame(release=not crash)  # checking
        if crash:
            assert process.wait(3) != 0
            assert not server.peer.recv(1)
            continue
        assert server.frame() != idle  # rejected
        server.frame()  # cooldown expires
        server.event(server.kbd, 4, words(1, 1, 0, 0, 0))  # Shift
        server.key(30)
        server.frame()
        server.event(server.kbd, 4, words(2, 0, 0, 0, 0))
        server.key(45)
        server.key(14)  # Backspace
        server.key(48)  # b
        server.key(28)
        server.frame()
        request = server.request()
        exit_frames = []
        while request[0] == server.interfaces["wl_shm"]:
            exit_frames.append(server.frame(request=request))
            request = server.request()
        assert len(exit_frames) >= 2 and exit_frames[0] != exit_frames[-1]
        assert request == (server.lock, 2, ())
        target, opcode, (callback,) = server.request()
        assert (target, opcode) == (1, 0) and process.poll() is None
        server.event(callback, 0, words(0))
        assert process.wait(3) == 0
