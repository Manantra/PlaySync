import sys
import tempfile
import json
import threading
import unittest
from concurrent.futures import Future
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from saved_consoles import SavedConsoleSession, saved_addresses
from ps5 import ConsoleUnreachable

A, B, OTHER = "192.168.1.50", "192.168.1.51", "192.168.1.99"


class SavedConsoleTests(unittest.TestCase):
    def setUp(self):
        self.now = 0
        self.online = set()
        self.standby = set()
        self.connected = set()
        self.events = []
        self.scans = 0
        self.target_checks = []
        self.stop = threading.Event()
        outer = self

        class Client:
            def __init__(self, host, port, discord):
                self.host = host
                self.ipc = SimpleNamespace(client_id=None)
                self.console_reachable = False
                outer.events.append(("open", host))
            def step(self):
                self.console_reachable = self.host in outer.connected
            def close(self):
                outer.events.append(("close", self.host))

        class Loader:
            def __init__(self, host, path, stop):
                self.host = host
                self.pending = None
                self.message = None
                self.paused = False
            def collect(self):
                if self.pending is not None and self.pending.done():
                    self.pending = None
            def tick(self, reachable):
                if not reachable:
                    outer.events.append(("load-check", self.host))

        def scan():
            self.scans += 1
            return [{"host": h, "available": True} for h in self.online] + [
                {"host": h, "available": False} for h in self.standby]
        def target_scan(host):
            self.target_checks.append(host)
            return [{"host": host, "available": True}] if host in self.online else []
        def probe(host, port):
            if host not in self.connected:
                raise ConsoleUnreachable()
        self.factory = lambda hosts, **kwargs: SavedConsoleSession(hosts, "fixture.elf", self.stop, "123", None,
                                           clock=lambda: self.now, scan=scan, probe=probe,
                                           client_factory=Client, loader_factory=Loader, target_scan=target_scan, **kwargs)
        self.session = self.factory([A, B])

    def advance(self):
        self.now += 11
        self.session.step()

    def test_priority_and_non_preemption_then_failover(self):
        self.online.update([A, B, OTHER])
        self.connected.update([A, B, OTHER])
        self.advance()
        self.assertEqual(self.session.host, A)
        self.assertEqual(self.session.phase, "console_found")
        self.advance()
        self.connected.remove(A)
        self.online.remove(A)
        self.advance()
        self.advance()
        self.assertEqual(self.session.host, B)
        self.assertEqual(self.events[0], ("open", A))
        self.assertLess(self.events.index(("close", A)), self.events.index(("open", B)))
        self.online.add(A)
        self.connected.add(A)
        self.advance()
        self.assertEqual(self.session.host, B)
        self.assertNotIn(("open", OTHER), self.events)

    def test_waits_for_saved_only_and_ignores_standby(self):
        self.online.add(OTHER)
        self.standby.add(A)
        self.advance()
        self.assertIsNone(self.session.host)
        self.online.add(B)
        self.advance()
        self.assertEqual(self.session.host, B)
        self.assertEqual(self.session.phase, "console_found")
        self.advance()
        self.assertIn(("load-check", B), self.events)
        self.assertNotIn(("load-check", A), self.events)

    def test_does_not_switch_during_pending_transfer(self):
        self.online.add(A)
        self.advance()
        loader = self.session.loaders[A]
        loader.pending = Future()
        self.online.remove(A)
        self.online.add(B)
        self.advance()
        self.advance()
        self.assertEqual(self.session.host, A)
        loader.pending.set_result(None)
        self.advance()
        self.advance()
        self.assertEqual(self.session.host, B)

    def test_discovery_optional_for_existing_service(self):
        self.connected.add(B)
        self.advance()
        self.assertEqual(self.session.host, B)
        self.advance()
        self.assertTrue(self.session.client.console_reachable)

    def test_one_time_setup_can_stop_loading_after_success(self):
        self.online.add(A)
        self.connected.add(A)
        self.advance()
        self.advance()
        self.assertEqual(self.session.phase, "connected")
        self.assertIsNotNone(self.session.last_check)
        self.session.loading_enabled = False
        self.connected.clear()
        self.advance()
        self.advance()
        self.assertEqual(self.session.phase, "waiting_payload")
        self.assertNotIn(("load-check", A), self.events)

    def test_manual_target_never_scans_other_consoles(self):
        self.session = self.factory([A], fixed=True)
        self.online.add(B)
        for _ in range(3):
            self.advance()
        self.assertEqual(self.session.host, A)
        self.assertEqual(self.scans, 0)
        self.assertFalse(self.session.console_found)
        self.assertTrue(all(host == A for host in self.target_checks))
        self.online.add(A)
        self.advance()
        self.assertTrue(self.session.console_found)
        self.assertEqual(self.session.host, A)

    def test_auto_found_then_wait_for_loader_without_rescanning(self):
        self.online.update([A, B])
        self.advance()
        self.assertEqual(self.session.phase, "console_found")
        self.assertTrue(self.session.console_found)
        for _ in range(4):
            self.advance()
        self.assertEqual(self.session.phase, "waiting_loader")
        self.assertEqual(self.session.host, A)
        self.assertEqual(self.scans, 1)
        self.assertTrue(all(host == A for host in self.target_checks))

    def test_live_priority_change_only_reorders_authorized_hosts(self):
        with tempfile.TemporaryDirectory() as folder:
            priority = Path(folder) / "priority.json"
            priority.write_text(json.dumps([A, B]))
            self.session = self.factory([A, B], priority_file=priority)
            self.online.update([A, B])
            self.connected.update([A, B])
            self.advance()
            self.advance()
            self.assertEqual(self.session.host, A)
            priority.write_text(json.dumps([B, A]))
            self.advance()
            self.assertEqual(self.session.host, A)
            self.connected.clear()
            self.online.clear()
            self.advance()
            self.advance()
            self.assertIsNone(self.session.host)
            self.online.update([A, B])
            self.advance()
            self.assertEqual(self.session.host, B)
            priority.write_text(json.dumps([OTHER, A]))
            self.session._refresh_priority()
            self.assertEqual(self.session.hosts, [B, A])

    def test_address_validation(self):
        self.assertEqual(saved_addresses([A, A, B]), [A, B])
        for invalid in [[], ["127.0.0.1"], ["8.8.8.8"], [A, "bad"]]:
            with self.assertRaises(ValueError):
                saved_addresses(invalid)


if __name__ == "__main__":
    unittest.main()
