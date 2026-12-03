import sys
import tempfile
import threading
import unittest
from concurrent.futures import Future
from pathlib import Path
from unittest.mock import patch, Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from auto_payload import AutoPayload
from console_tools import deploy, LoaderNotReady, AutoLoadPaused
from ps5 import ConsoleUnreachable

HOST = "192.168.1.50"


def inline(function, *args):
    f = Future()
    try:
        f.set_result(function(*args))
    except Exception as exc:
        f.set_exception(exc)
    return f


class AutoPayloadTests(unittest.TestCase):
    def setUp(self):
        self.now = 100
        self.stop = threading.Event()
        self.auto = AutoPayload(HOST, "payload.elf", self.stop,
                                submit=inline, clock=lambda: self.now)

    def advance(self, reachable=False):
        self.auto.tick(reachable)
        self.auto.tick(reachable)

    def test_first_success_required_before_automatic_loading(self):
        auto = AutoPayload(HOST, "payload.elf", self.stop,
                           submit=inline, clock=lambda: self.now,
                           await_first_connection=True)
        with patch("auto_payload.discover", return_value=[{"host": HOST, "firmware": "12.00"}]) as find, \
             patch("auto_payload.deploy", return_value={"message": "started"}) as send:
            for _ in range(3):
                auto.tick(False)
                self.now += 60
            find.assert_not_called()
            send.assert_not_called()
            self.assertEqual(auto.message, "Connect successfully once to enable automatic loading.")
            auto.tick(True)
            send.assert_not_called()
            auto.tick(False)
            auto.tick(False)
            send.assert_called_once()

    def test_reports_loader_wait_and_progress_without_claiming_connection(self):
        def send(host, path, *, automatic, stop, progress):
            progress("checking_loader", "checking")
            self.assertEqual(self.auto.phase, "checking_loader")
            raise LoaderNotReady("not ready")
        with patch("auto_payload.discover", return_value=[{"host": HOST, "firmware": "11.40"}]), \
             patch("auto_payload.deploy", side_effect=send):
            self.advance()
            self.assertEqual(self.auto.phase, "waiting_loader")
            self.advance(True)
            self.assertEqual(self.auto.phase, "connected")

    def test_waits_until_loader_then_does_not_repeat(self):
        with patch("auto_payload.discover", return_value=[{"host": HOST, "firmware": "11.40"}]), \
             patch("auto_payload.deploy", side_effect=[LoaderNotReady(), {"message": "started"}, {"message": "started"}]) as send:
            self.advance(True)
            send.assert_not_called()
            self.advance()
            self.assertEqual(send.call_count, 1)
            self.now += 9
            self.advance()
            self.assertEqual(send.call_count, 1)
            self.now += 1
            self.advance()
            self.assertEqual(send.call_count, 2)
            self.now += 100
            self.advance()
            self.assertEqual(send.call_count, 2)
            self.advance(True)
            self.advance()
            self.assertEqual(send.call_count, 3)

    def test_waits_for_configured_host_even_on_untested_firmware(self):
        with patch("auto_payload.discover", side_effect=[
            OSError("network unavailable"),
            [{"host": "192.168.1.51", "firmware": "11.40"}],
            [{"host": HOST, "firmware": "12.00"}],
        ]), patch("auto_payload.deploy", return_value={"message": "started"}) as send:
            self.advance()
            self.assertFalse(self.auto.paused)
            self.now += 10
            self.advance()
            send.assert_not_called()
            self.now += 10
            self.advance()
            self.assertFalse(self.auto.paused)
            send.assert_called_once_with(HOST, "payload.elf", automatic=True, stop=self.stop, progress=self.auto.progress)

    def test_no_firmware_allowlist(self):
        for version in ["4.03", "5.50", "7.61", "9.60", "11.40", "12.00", "14.10", "99.99", ""]:
            with self.subTest(version=version), \
                 patch("auto_payload.discover", return_value=[{"host": HOST, "firmware": version}]), \
                 patch("auto_payload.deploy", return_value={"message": "started"}) as send:
                auto = AutoPayload(HOST, "payload.elf", self.stop, submit=inline, clock=lambda: self.now)
                auto.tick(False)
                auto.tick(False)
                self.assertFalse(auto.paused)
                send.assert_called_once()

    def test_network_loss_before_send_can_retry(self):
        with patch("console_tools.fetch_state", side_effect=ConsoleUnreachable), \
             patch("console_tools.socket.create_connection", side_effect=OSError("network unavailable")) as connect:
            with self.assertRaises(LoaderNotReady):
                deploy(HOST, "unused", automatic=True)
            connect.assert_called_once_with((HOST, 8001), timeout=2)

    def test_uncertain_transmission_pauses(self):
        with patch("auto_payload.discover", return_value=[{"host": HOST, "firmware": "11.40"}]), \
             patch("auto_payload.deploy", side_effect=RuntimeError("uncertain")) as send, \
             self.assertLogs("auto_payload", level="ERROR"):
            self.advance()
            self.assertTrue(self.auto.paused)
            self.now += 100
            self.advance()
            self.advance(True)
            self.advance()
            send.assert_called_once()

    def test_cancelled_and_public_targets_do_not_send(self):
        with patch("auto_payload.discover") as discover, patch("auto_payload.deploy") as send:
            self.stop.set()
            self.advance()
            discover.assert_not_called()
            self.stop.clear()
            self.auto.host = "8.8.8.8"
            self.advance()
            self.assertTrue(self.auto.paused)
            discover.assert_not_called()
            send.assert_not_called()

    def test_existing_service_does_not_open_loader(self):
        with patch("console_tools.fetch_state", return_value=None), \
             patch("console_tools.socket.create_connection") as connect:
            self.assertEqual(deploy(HOST, "unused", automatic=True)["message"],
                             "PlaySync payload is already running.")
            connect.assert_not_called()

    def test_occupied_service_does_not_open_loader(self):
        with patch("console_tools.fetch_state", side_effect=ConsoleUnreachable), \
             patch("console_tools.socket.create_connection") as connect:
            with self.assertRaises(RuntimeError):
                deploy(HOST, "unused", automatic=True)
            connect.assert_called_once_with((HOST, 8001), timeout=2)

    def test_wrong_payload_digest_does_not_open_loader(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "wrong.elf"
            path.write_bytes(b"\x7fELFnot-the-tested-payload")
            with patch("console_tools.fetch_state", side_effect=ConsoleUnreachable), \
                 patch("console_tools.socket.create_connection", side_effect=ConnectionRefusedError) as connect:
                with self.assertRaises(AutoLoadPaused):
                    deploy(HOST, path, automatic=True)
                connect.assert_called_once_with((HOST, 8001), timeout=2)


if __name__ == "__main__":
    unittest.main()
