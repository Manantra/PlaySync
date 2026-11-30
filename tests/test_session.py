import json
import socket
import socketserver
import struct
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch
from concurrent.futures import Future

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from main import PresenceClient
from ps5 import ConsoleUnreachable, fetch_param, fetch_state, parse_state
from titles import TitleInfo
from worker import snapshot

class ConsoleHandler(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(2)
        command = self.request.makefile("rb").readline(64).strip()
        self.request.sendall(self.server.reply)
        if command == b"META":
            self.request.sendall(b'{"localizedParameters":{"defaultLanguage":"en-US","en-US":{"titleName":"Test game"}}}')

def game(elapsed):
    return (json.dumps({"protocol": 1, "payload": "PlaySync", "state": "game",
                        "title_id": "CUSA12345", "elapsed": elapsed}) + "\n").encode()

IDLE = b'{"protocol":1,"payload":"PlaySync","state":"idle"}\n'

class DiscordHandler(socketserver.BaseRequestHandler):
    def handle(self):
        stream = self.request.makefile("rb")
        with stream:
            while True:
                header = stream.read(8)
                if not header:
                    return
                opcode, length = struct.unpack("<II", header)
                request = json.loads(stream.read(length))
                self.server.messages.append((opcode, request))
                reply = {"evt": "READY"} if opcode == 0 else {"cmd": "SET_ACTIVITY", "nonce": request["nonce"]}
                body = json.dumps(reply).encode()
                self.request.sendall(struct.pack("<II", 1, len(body)) + body)

def start(server):
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server

def inline_lookup(function, *args):
    result = Future()
    try:
        result.set_result(function(*args))
    except Exception as exc:
        result.set_exception(exc)
    return result


class SessionTests(unittest.TestCase):
    def test_invalid_console_response(self):
        for value in (None, {}, {"protocol": True}, {"protocol": 1, "payload": "PlaySync", "state": "game"},
                      {"protocol": 1, "payload": "PlaySync", "state": "game", "title_id": "CUSA12345", "elapsed": -1}):
            with self.subTest(value=value), self.assertRaises(ConsoleUnreachable):
                parse_state(value)

    def test_game_idle_disconnect_and_reconnect(self):
        with tempfile.TemporaryDirectory() as folder:
            path = str(Path(folder) / "ipc")
            with socketserver.ThreadingTCPServer(("127.0.0.1", 0), ConsoleHandler) as console, socketserver.ThreadingUnixStreamServer(path, DiscordHandler) as discord:
                console.reply = game(90)
                discord.messages = []
                start(console)
                start(discord)
                host, port = console.server_address
                client = PresenceClient(host, port, path, submit_lookup=inline_lookup)
                try:
                    self.assertEqual(fetch_state(host, port).elapsed, 90)
                    self.assertEqual(fetch_param(host, port)["localizedParameters"]["en-US"]["titleName"], "Test game")
                    with patch.object(client, "_lookup_title", return_value=TitleInfo("Test game", "https://example.com/cover.png")):
                        client.step()
                        state = snapshot(client)
                        self.assertTrue(state["console"])
                        self.assertTrue(state["discord"])
                        self.assertEqual(state["title"], "Test game")
                        activity = discord.messages[-1][1]["args"]["activity"]
                        self.assertEqual(activity["assets"]["large_image"], "https://example.com/cover.png")
                        self.assertAlmostEqual(activity["timestamps"]["start"], time.time()-90, delta=3)
                        count = len(discord.messages)
                        client.step()
                        self.assertEqual(len(discord.messages), count)
                        console.reply = game(2)
                        client.step()
                        self.assertAlmostEqual(client.started_at, time.time()-2, delta=3)
                        console.reply = IDLE
                        client.step()
                        self.assertIsNone(discord.messages[-1][1]["args"]["activity"])
                        console.reply = b"broken\n"
                        client.step()
                        self.assertFalse(snapshot(client)["console"])
                        console.reply = game(10)
                        client.step()
                        self.assertTrue(snapshot(client)["console"])
                        client.ipc.close()
                        client.step()
                        self.assertTrue(snapshot(client)["discord"])
                        self.assertEqual(discord.messages[-1][1]["args"]["activity"]["name"], "Test game")
                finally:
                    client.close()
                    console.shutdown()
                    discord.shutdown()
                self.assertIsNone(discord.messages[-1][1]["args"]["activity"])

if __name__ == "__main__":
    unittest.main()
