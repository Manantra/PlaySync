# SPDX-License-Identifier: GPL-3.0-or-later
"""PlaySync protocol v1."""
import json
import re
import socket
import time
from dataclasses import dataclass

NATIVE_PORT = 8001
MAX_METADATA = 1024 * 1024
TITLE_ID = re.compile(r"[A-Za-z0-9_-]{1,31}")


@dataclass
class GameState:
    title_id: str
    elapsed: int


class ConsoleUnreachable(Exception):
    pass


def parse_state(data: dict) -> GameState | None:
    if (not isinstance(data, dict) or type(data.get("protocol")) is not int
            or data["protocol"] != 1 or data.get("payload") != "PlaySync"):
        raise ConsoleUnreachable("Unexpected payload")
    if data.get("state") == "idle":
        return None
    title, elapsed = data.get("title_id"), data.get("elapsed")
    if (data.get("state") != "game" or not isinstance(title, str)
            or not TITLE_ID.fullmatch(title) or type(elapsed) is not int
            or not 0 <= elapsed <= 2**31 - 1):
        raise ConsoleUnreachable("Invalid game state")
    return GameState(title, elapsed)


def read_native(host: str, command: str, port: int | None = None) -> tuple[GameState | None, dict | None]:
    try:
        with socket.create_connection((host, NATIVE_PORT if port is None else port), timeout=2) as sock:
            deadline = time.monotonic() + 4
            sock.sendall((command + "\n").encode("ascii"))
            pending = bytearray()

            def receive(limit: int) -> bytes:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError("Console response deadline exceeded")
                sock.settimeout(remaining)
                return sock.recv(limit)

            while b"\n" not in pending:
                chunk = receive(512 - len(pending))
                if not chunk:
                    raise ConsoleUnreachable("Incomplete status")
                pending.extend(chunk)
                if len(pending) == 512 and b"\n" not in pending:
                    raise ConsoleUnreachable("Status too large")
            line, _, body = pending.partition(b"\n")
            state = parse_state(json.loads(line))
            if command != "META" or state is None:
                return state, None
            while len(body) <= MAX_METADATA:
                chunk = receive(min(65536, MAX_METADATA + 1 - len(body)))
                if not chunk:
                    break
                body.extend(chunk)
            if not body or len(body) > MAX_METADATA:
                return state, None
            try:
                metadata = json.loads(body)
            except ValueError:
                return state, None
            return state, metadata if isinstance(metadata, dict) else None
    except (OSError, ValueError) as exc:
        raise ConsoleUnreachable from exc


def fetch_state(host: str, port: int | None = None) -> GameState | None:
    return read_native(host, "STATUS", port)[0]


def fetch_param(host: str, port: int | None = None, expected_title: str | None = None) -> dict | None:
    state, metadata = read_native(host, "META", port)
    if expected_title and (state is None or state.title_id != expected_title):
        return None
    return metadata
