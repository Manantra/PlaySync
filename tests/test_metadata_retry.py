import sys
from concurrent.futures import Future
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch, Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from main import PresenceClient, TITLE_CACHE_LIMIT
from ps5 import GameState, ConsoleUnreachable
from titles import TitleInfo


def inline_lookup(function, *args):
    future = Future()
    future.set_result(function(*args))
    return future


class MetadataRetryTests(unittest.TestCase):
    def test_cover_recovers_without_restarting_game(self):
        client = PresenceClient("127.0.0.1", 8001, submit_lookup=inline_lookup)
        client.ipc = Mock(connected=True)
        client.ipc.is_alive.return_value = True
        clock = [100.0]
        with patch("main.time.monotonic", side_effect=lambda: clock[0]), \
             patch("main.fetch_state", side_effect=lambda *_: GameState("PPSA12345", int(clock[0]))), \
             patch("main.fetch_param", return_value={}), \
             patch("main.title_from_param", side_effect=lambda *_: TitleInfo("Test game", None)), \
             patch("main.lookup_patch_site", return_value=None), \
             patch("main.find_icon_by_name", side_effect=[None, None, "https://example.com/cover.png"]) as lookup:
            client.step()
            started = client.started_at
            self.assertIsNone(client.title.image_url)
            self.assertEqual(lookup.call_count, 1)
            clock[0] = 159
            client.step()
            self.assertEqual(lookup.call_count, 1)
            clock[0] = 160
            client.step()
            self.assertEqual(lookup.call_count, 2)
            clock[0] = 279
            client.step()
            self.assertEqual(lookup.call_count, 2)
            clock[0] = 280
            client.step()
            self.assertEqual(lookup.call_count, 3)
            self.assertEqual(client.title.image_url, "https://example.com/cover.png")
            self.assertEqual(client.started_at, started)
            self.assertEqual(client.desired["timestamps"]["start"], started)
            self.assertEqual(client.ipc.set_activity.call_count, 2)
            self.assertEqual(client.desired["assets"]["large_image"], client.title.image_url)
            clock[0] = 1000
            client.step()
            self.assertEqual(lookup.call_count, 3)
            self.assertEqual(client.ipc.set_activity.call_count, 2)

    def test_retains_name_and_bounds_cache(self):
        client = PresenceClient("127.0.0.1", 8001, submit_lookup=inline_lookup)
        with patch("main.time.monotonic", return_value=100):
            client._remember_title("PPSA12345", TitleInfo("Known title", None))
        with patch("main.time.monotonic", return_value=161), \
             patch("main.fetch_param", side_effect=ConsoleUnreachable):
            self.assertEqual(client.resolve_title("PPSA12345").name, "Known title")
        for i in range(TITLE_CACHE_LIMIT+1):
            client._remember_title(f"PPSA{i:05d}", None)
        self.assertEqual(len(client.title_cache), TITLE_CACHE_LIMIT)
        self.assertEqual(len(client.metadata_retry), TITLE_CACHE_LIMIT)
        self.assertNotIn("PPSA12345", client.title_cache)


    def test_slow_lookup_does_not_block_status_or_show_old_game(self):
        client = PresenceClient("127.0.0.1", 8001)
        client.ipc = Mock(connected=True)
        client.ipc.is_alive.return_value = True
        entered = threading.Event()
        release = threading.Event()
        def lookup(title_id):
            if title_id == "PPSA12345":
                entered.set()
                if not release.wait(5):
                    raise TimeoutError("test release")
                return TitleInfo("Old game", "https://example.com/old.png")
            return TitleInfo("New game", "https://example.com/new.png")

        try:
            with patch.object(client, "_lookup_title", side_effect=lookup), patch("main.fetch_state") as state:
                state.return_value = GameState("PPSA12345", 10)
                client.step()
                self.assertTrue(entered.wait(2))
                pending = client._pending_lookup[1]
                self.assertFalse(pending.done())
                self.assertEqual(client.title_id, "PPSA12345")
                self.assertEqual(client.desired["name"], "PPSA12345")
                state.return_value = GameState("PPSA54321", 1)
                client.step()
                self.assertEqual(client.title_id, "PPSA54321")
                self.assertEqual(client.desired["name"], "PPSA54321")
                self.assertIsNone(client.title)
                release.set()
                pending.result(timeout=3)
                client.step()
                if client._pending_lookup is not None:
                    client._pending_lookup[1].result(timeout=3)
                    client.step()
                self.assertEqual(client.title.name, "New game")
                self.assertEqual(client.desired["assets"]["large_image"], "https://example.com/new.png")
                state.return_value = None
                client.step()
                self.assertIsNone(client.desired)
        finally:
            release.set()
            client.close()
