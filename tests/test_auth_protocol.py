import hmac
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
from auth_protocol import read_authenticated, _mac
from ps5 import ConsoleUnreachable, fetch_state


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("cc"), "macOS C compiler required")
class AuthProtocolTests(unittest.TestCase):
    def test_native_authenticated_service(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder)
            binary = base / "auth-test"
            key_file = base / "key"
            key = secrets.token_bytes(32)
            key_file.write_text(key.hex() + "\n")
            key_file.chmod(0o600)
            metadata = base / "PPSA12345" / "param.json"
            metadata.parent.mkdir()
            metadata.write_text('{"contentId":"test"}')
            with socket.socket() as s:
                s.bind(("127.0.0.1", 0))
                port = s.getsockname()[1]
            subprocess.run(["cc", "-std=c11", "-D_DARWIN_C_SOURCE", "-Wall", "-Wextra", "-Werror",
                f"-DPLAYSYNC_PORT={port}", "-DPLAYSYNC_TEST_SECONDS=30",
                f'-DPLAYSYNC_KEY_FILE="{key_file}"', f'-DPLAYSYNC_PEER_FILE="{base}/peer"',
                f'-DPLAYSYNC_METADATA_ROOT="{base}"', str(ROOT / "payload/auth/service.c"),
                str(ROOT / "payload/auth/vendor/monocypher.c"), str(ROOT / "tests/mock_console.c"),
                "-o", str(binary)], check=True)
            process = subprocess.Popen([binary])
            try:
                for _ in range(30):
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=.2):
                            break
                    except OSError:
                        time.sleep(.05)
                else:
                    self.fail("Authenticated service did not start")
                state, metadata = read_authenticated("127.0.0.1", "META", key, port)
                self.assertEqual(state.title_id, "PPSA12345")
                self.assertEqual(metadata["contentId"], "test")
                with self.assertRaises(ConsoleUnreachable):
                    read_authenticated("127.0.0.1", "STATUS", secrets.token_bytes(32), port)
                with self.assertRaises(ConsoleUnreachable):
                    fetch_state("127.0.0.1", port)
                # Replay an old client proof against a fresh server nonce.
                nonce = secrets.token_bytes(32)
                def challenge():
                    conn = socket.create_connection(("127.0.0.1", port), timeout=2)
                    conn.sendall(b"AUTH2 " + nonce.hex().encode() + b" STATUS\n")
                    stream = conn.makefile("rb")
                    fields = stream.readline(160).split()
                    stream.close()
                    self.assertEqual(fields[0], b"CHALLENGE2")
                    server = bytes.fromhex(fields[1].decode())
                    self.assertTrue(hmac.compare_digest(bytes.fromhex(fields[2].decode()),
                        _mac(key, b"PlaySync/2/server", nonce, server, b"STATUS")))
                    return conn, server
                first, server1 = challenge()
                with first:
                    old = _mac(key, b"PlaySync/2/client", nonce, server1, b"STATUS")
                    first.sendall(b"PROOF2 " + old.hex().encode() + b"\n")
                    self.assertTrue(first.recv(4))
                second, server2 = challenge()
                with second:
                    self.assertNotEqual(server1, server2)
                    second.sendall(b"PROOF2 " + old.hex().encode() + b"\n")
                    self.assertEqual(second.recv(1), b"")
                for request in (b"AUTH2 invalid STATUS\n", b"AUTH2 " + b"0"*64 + b" QUIT\n",
                                b"AUTH2 " + b"x"*200 + b"\n", b"AUTH2 \x00\n"):
                    with socket.create_connection(("127.0.0.1", port), timeout=2) as conn:
                        conn.sendall(request)
                        try:
                            conn.shutdown(socket.SHUT_WR)
                            self.assertEqual(conn.recv(1), b"")
                        except ConnectionResetError:
                            # Unread invalid bytes may cause TCP reset on close.
                            pass
                with socket.create_connection(("127.0.0.1", port), timeout=3) as conn:
                    start = time.monotonic()
                    self.assertEqual(conn.recv(1), b"")
                    self.assertLess(time.monotonic()-start, 2)
                self.assertIsNotNone(read_authenticated("127.0.0.1", "STATUS", key, port)[0])
            finally:
                process.terminate()
                process.wait(timeout=5)
            key_file.chmod(0o644)
            self.assertNotEqual(subprocess.run([binary], timeout=2).returncode, 0)
            key_file.chmod(0o600)
            key_file.write_bytes(key.hex().encode() + b"\0")
            self.assertNotEqual(subprocess.run([binary], timeout=2).returncode, 0)
            key_file.unlink()
            self.assertNotEqual(subprocess.run([binary], timeout=2).returncode, 0)

    def test_client_rejects_tampered_response(self):
        key = secrets.token_bytes(32)
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            listener.settimeout(3)
            port = listener.getsockname()[1]
            def fake():
                conn, _ = listener.accept()
                with conn, conn.makefile("rb") as stream:
                    conn.settimeout(3)
                    _, nonce, command = stream.readline(160).split()
                    client, server = bytes.fromhex(nonce.decode()), secrets.token_bytes(32)
                    proof = _mac(key, b"PlaySync/2/server", client, server, command)
                    conn.sendall(b"CHALLENGE2 " + server.hex().encode() + b" " + proof.hex().encode() + b"\n")
                    stream.readline(160)
                    data = b'{"protocol":1,"payload":"PlaySync","state":"idle"}\n'
                    size = struct.pack("!I", len(data))
                    tag = _mac(key, b"PlaySync/2/response", client, server, command, size+data)
                    conn.sendall(size + data[:-2] + b"X\n" + tag)
            thread = threading.Thread(target=fake)
            thread.start()
            try:
                with self.assertRaisesRegex(ConsoleUnreachable, "Response authentication failed"):
                    read_authenticated("127.0.0.1", "STATUS", key, port)
            finally:
                thread.join(timeout=5)
                self.assertFalse(thread.is_alive())
