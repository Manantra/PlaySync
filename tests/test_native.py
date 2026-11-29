import json
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
import ps5


@unittest.skipUnless(shutil.which("cc"), "C compiler required")
class NativeProtocolTests(unittest.TestCase):
    def test_compiled_service(self):
        with tempfile.TemporaryDirectory() as temp:
            with socket.socket() as reserve:
                reserve.bind(("127.0.0.1", 0))
                port = reserve.getsockname()[1]
            binary = str(Path(temp) / "payload-test")
            peer_file = Path(temp) / "allowed-peer"
            metadata = Path(temp) / "PPSA12345" / "param.json"
            metadata.parent.mkdir()
            metadata.write_text('{"contentId":"test","localizedParameters":{}}')
            subprocess.run(["cc", "-std=c11", "-D_DARWIN_C_SOURCE", "-Wall", "-Wextra",
                            "-Werror", f"-DPLAYSYNC_PORT={port}", f'-DPLAYSYNC_METADATA_ROOT="{temp}"', f'-DPLAYSYNC_PEER_FILE="{peer_file}"', str(ROOT / "payload/playsync.c"),
                            str(ROOT / "tests/mock_console.c"), "-o", binary], check=True)
            process = subprocess.Popen([binary])
            try:
                for attempt in range(30):
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=.2):
                            break
                    except OSError:
                        time.sleep(.05)
                else:
                    self.fail("Service did not start")
                with patch.object(ps5, "NATIVE_PORT", port):
                    state, _ = ps5.read_native("127.0.0.1", "STATUS")
                    self.assertEqual(state.title_id, "PPSA12345")
                    time.sleep(1.1)
                    next_state, _ = ps5.read_native("127.0.0.1", "STATUS")
                    self.assertGreaterEqual(next_state.elapsed, state.elapsed + 1)
                    _, metadata = ps5.read_native("127.0.0.1", "META")
                    self.assertEqual(metadata["contentId"], "test")
                    self.assertIsNone(ps5.fetch_param("127.0.0.1", port, expected_title="PPSA00000"))
                with socket.create_connection(("127.0.0.1", port), timeout=2) as conn:
                    conn.sendall(b"QUIT\n")
                    self.assertEqual(json.loads(conn.makefile("rb").readline())["error"], "unknown command")
                self.assertIsNone(process.poll())
            finally:
                process.terminate()
                process.wait(timeout=5)

            peer_file.write_text("127.0.0.2\n")
            process = subprocess.Popen([binary])
            try:
                for attempt in range(30):
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=.2):
                            break
                    except OSError:
                        time.sleep(.05)
                else:
                    self.fail("Restricted service did not start")
                with self.assertRaises(ps5.ConsoleUnreachable):
                    ps5.fetch_state("127.0.0.1", port)
                self.assertIsNone(process.poll())
            finally:
                process.terminate()
                process.wait(timeout=5)

            peer_file.write_text("not an IP")
            result = subprocess.run([binary], timeout=2)
            self.assertNotEqual(result.returncode, 0)

    def test_timed_service_exits(self):
        with tempfile.TemporaryDirectory() as temp:
            with socket.socket() as reserve:
                reserve.bind(("127.0.0.1", 0))
                port = reserve.getsockname()[1]
            binary = str(Path(temp) / "timed-payload")
            subprocess.run(["cc", "-std=c11", "-D_DARWIN_C_SOURCE", "-Wall", "-Wextra",
                            "-Werror", f"-DPLAYSYNC_PORT={port}", "-DPLAYSYNC_TEST_SECONDS=1",
                            f'-DPLAYSYNC_PEER_FILE="{temp}/allowed-peer"',
                            str(ROOT / "payload/playsync.c"), str(ROOT / "tests/mock_console.c"),
                            "-o", binary], check=True)
            start = time.monotonic()
            result = subprocess.run([binary], timeout=4)
            self.assertEqual(result.returncode, 0)
            self.assertLess(time.monotonic() - start, 4)
