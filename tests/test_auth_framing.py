"""Failure cases for the experimental client using loopback-only fixtures."""
import secrets
import socket
import struct
import sys
import threading
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from auth_protocol import MAX_RESPONSE, _mac, read_authenticated
from ps5 import ConsoleUnreachable


class AuthFramingTests(unittest.TestCase):
    def run_peer(self, mode):
        key = secrets.token_bytes(32)
        errors = []
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            listener.settimeout(3)
            port = listener.getsockname()[1]

            def peer():
                try:
                    conn, _ = listener.accept()
                    with conn, conn.makefile("rb") as stream:
                        conn.settimeout(3)
                        _, nonce, command = stream.readline(160).split()
                        client = bytes.fromhex(nonce.decode())
                        server = secrets.token_bytes(32)
                        if mode == "bad_challenge":
                            conn.sendall(b"CHALLENGE2 malformed\n")
                            return
                        if mode == "long_challenge":
                            conn.sendall(b"x"*160)
                            return
                        proof = _mac(key, b"PlaySync/2/server", client, server, command)
                        if mode == "wrong_server":
                            proof = bytes(32)
                        conn.sendall(b"CHALLENGE2 " + server.hex().encode() + b" " + proof.hex().encode() + b"\n")
                        if mode == "wrong_server":
                            self.assertEqual(stream.readline(160), b"")
                            return
                        self.assertTrue(stream.readline(160).startswith(b"PROOF2 "))
                        if mode == "oversize":
                            conn.sendall(struct.pack("!I", MAX_RESPONSE+1))
                        elif mode == "empty":
                            conn.sendall(bytes(4))
                        elif mode == "truncated":
                            conn.sendall(struct.pack("!I", 50) + b"short")
                        else:
                            data = b'{"protocol":1,"payload":"PlaySync","state":"idle"}\n'
                            size = struct.pack("!I", len(data))
                            tag = _mac(key, b"PlaySync/2/response", client, server, command, size+data)
                            conn.sendall(size + data + tag[:10])
                except Exception as exc:
                    errors.append(exc)

            thread = threading.Thread(target=peer)
            thread.start()
            try:
                with self.assertRaises(ConsoleUnreachable):
                    read_authenticated("127.0.0.1", "STATUS", key, port)
            finally:
                thread.join(timeout=5)
            self.assertFalse(thread.is_alive())
            self.assertEqual(errors, [])

    def test_invalid_frames(self):
        for mode in ("bad_challenge", "long_challenge", "wrong_server", "oversize",
                     "empty", "truncated", "truncated_tag"):
            with self.subTest(mode=mode):
                self.run_peer(mode)
