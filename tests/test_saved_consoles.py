import sys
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
            return [{"host": h, "available": True} for h in self.online] + [
                {"host": h, "available": False} for h in self.standby]
        def probe(host, port):
            if host not in self.connected:
                raise ConsoleUnreachable()
        self.session = SavedConsoleSession([A, B], "fixture.elf", self.stop, "123", None,
                                           clock=lambda: self.now, scan=scan, probe=probe,
                                           client_factory=Client, loader_factory=Loader)

    def advance(self):
        self.now += 11
        self.session.step()

    def test_priority_and_non_preemption_then_failover(self):
        self.online.update([A, B, OTHER])
        self.connected.update([A, B, OTHER])
        self.advance()
        self.assertEqual(self.session.host, A)
        self.connected.remove(A)
        self.online.remove(A)
        self.advance()
        self.advance()
        self.assertEqual(self.session.host, B)
        self.assertEqual(self.events[:3], [("open", A), ("load-check", A), ("close", A)])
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
        self.assertEqual(self.session.host, B)

    def test_discovery_optional_for_existing_service(self):
        self.connected.add(B)
        self.advance()
        self.assertEqual(self.session.host, B)
        self.assertTrue(self.session.client.console_reachable)

    def test_one_time_setup_can_stop_loading_after_success(self):
        self.online.add(A)
        self.connected.add(A)
        self.advance()
        self.assertEqual(self.session.phase, "connected")
        self.assertIsNotNone(self.session.last_check)
        self.session.loading_enabled = False
        self.connected.clear()
        self.advance()
        self.advance()
        self.assertEqual(self.session.phase, "waiting_payload")
        self.assertNotIn(("load-check", A), self.events)

    def test_address_validation(self):
        self.assertEqual(saved_addresses([A, A, B]), [A, B])
        for invalid in [[], ["127.0.0.1"], ["8.8.8.8"], [A, "bad"]]:
            with self.assertRaises(ValueError):
                saved_addresses(invalid)


if __name__ == "__main__":
    unittest.main()
