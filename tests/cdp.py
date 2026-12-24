"""A minimal DevTools protocol client (RFC 6455 over a plain socket) for the desktop apps' browser
tests. Only the standard library is used."""

import base64
import json
import os
import socket
import struct


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Cdp:
    """One persistent DevTools WebSocket. Registered init scripts live as long as this session."""

    def __init__(self, url, timeout=60.0):
        host_port, _, path = url[len("ws://"):].partition("/")
        host, _, port_s = host_port.partition(":")
        self.sock = socket.create_connection((host, int(port_s or 80)), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall(
            (f"GET /{path} HTTP/1.1\r\nHost: {host_port}\r\nUpgrade: websocket\r\n"
             f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode()
        )
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise RuntimeError("websocket handshake closed")
            buf += chunk
        head, self.left = buf.split(b"\r\n\r\n", 1)
        if b" 101 " not in head.split(b"\r\n", 1)[0] + b" ":
            raise RuntimeError(f"websocket handshake failed: {head[:80]!r}")
        self.n = 0

    def _recv(self, n):
        while len(self.left) < n:
            chunk = self.sock.recv(1 << 16)
            if not chunk:
                raise RuntimeError("websocket closed")
            self.left += chunk
        out, self.left = self.left[:n], self.left[n:]
        return out

    def send(self, method, params=None) -> int:
        """Sends a command without waiting for its reply; returns its id."""
        self.n += 1
        payload = json.dumps({"id": self.n, "method": method, "params": params or {}}).encode()
        mask = os.urandom(4)
        head = bytearray([0x81])
        n = len(payload)
        if n < 126:
            head.append(0x80 | n)
        elif n < 65536:
            head += bytes([0x80 | 126]) + struct.pack("!H", n)
        else:
            head += bytes([0x80 | 127]) + struct.pack("!Q", n)
        head += mask
        self.sock.sendall(bytes(head) + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))
        return self.n

    def read(self):
        """The next message: a reply or an event."""
        parts = []
        while True:
            b0, b1 = self._recv(2)
            n = b1 & 0x7F
            if n == 126:
                n = struct.unpack("!H", self._recv(2))[0]
            elif n == 127:
                n = struct.unpack("!Q", self._recv(8))[0]
            data = self._recv(n) if n else b""
            op = b0 & 0x0F
            if op == 8:
                raise RuntimeError("websocket closed by peer")
            if op in (0, 1):
                parts.append(data)
                if b0 & 0x80:
                    return json.loads(b"".join(parts))

    def call(self, method, params=None):
        mid = self.send(method, params)
        while True:
            msg = self.read()
            if msg.get("id") == mid:
                if "error" in msg:
                    raise RuntimeError(f"CDP {method}: {msg['error']}")
                return msg.get("result", {})

    def evaluate(self, expr):
        res = self.call("Runtime.evaluate", {"expression": expr, "awaitPromise": True, "returnByValue": True})
        if "exceptionDetails" in res:
            raise RuntimeError(f"JS error in page: {res['exceptionDetails']} :: {expr[:120]}")
        return res.get("result", {}).get("value")

    def close(self):
        self.sock.close()
