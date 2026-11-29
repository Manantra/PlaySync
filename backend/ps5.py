# SPDX-License-Identifier: GPL-3.0-or-later
# Modified for PlaySync on 2026-11-29.
"""Talking to the presence payload running on the PS5."""
import json
import logging
import socket
import re
from dataclasses import dataclass

log = logging.getLogger(__name__)


# Classes
@dataclass
class GameState:
    title_id: str
    elapsed: int


class ConsoleUnreachable(Exception): pass


# Functions
def parse_game(message: list[str]) -> GameState | None:
    if not message:
        raise ConsoleUnreachable
    if message[0] == "IDLE":
        return None
    elif (len(message) == 3 and message[0] == "GAME"
          and re.fullmatch(r"[A-Za-z0-9_-]{1,31}", message[1])):
        try:
            elapsed = int(message[2])
        except ValueError as exc:
            raise ConsoleUnreachable from exc
        if not 0 <= elapsed <= 2**31 - 1:
            raise ConsoleUnreachable
        return GameState(message[1], elapsed)
    else:
        raise ConsoleUnreachable


NATIVE_PORT = 8001
LEGACY_PORT = 8000
MAX_METADATA = 1024 * 1024


def read_native(host: str, command: str) -> tuple[GameState | None, dict | None]:
    with socket.create_connection((host, NATIVE_PORT), timeout=1) as sock:
        sock.settimeout(3)
        sock.sendall((command + "\n").encode("ascii"))
        with sock.makefile("rb") as stream:
            line = stream.readline(512)
            try:
                data = json.loads(line)
                if (not isinstance(data, dict) or data.get("protocol") != 1
                        or data.get("payload") != "PlaySync"):
                    raise ValueError("Unexpected payload")
                if data.get("state") == "idle":
                    return None, None
                if data.get("state") != "game":
                    raise ValueError("Unexpected state")
                title_id = data["title_id"]
                elapsed = data["elapsed"]
                if not isinstance(title_id, str) or type(elapsed) is not int:
                    raise ValueError("Invalid game state")
                state = parse_game(["GAME", title_id, str(elapsed)])
                if command != "META":
                    return state, None
                body = stream.read(MAX_METADATA + 1)
                if len(body) > MAX_METADATA:
                    return state, None
                param = json.loads(body) if body else None
                return state, param if isinstance(param, dict) else None
            except (ValueError, KeyError, TypeError) as exc:
                raise ConsoleUnreachable from exc


def fetch_state(host: str, port: int = LEGACY_PORT) -> GameState | None:
    if port in (LEGACY_PORT, NATIVE_PORT):
        try:
            return read_native(host, "STATUS")[0]
        except (OSError, ConsoleUnreachable):
            if port == NATIVE_PORT:
                raise ConsoleUnreachable
    try:
        with socket.create_connection((host, port), timeout=3) as sock:
            with sock.makefile("r", encoding="utf-8", errors="replace") as stream:
                return parse_game(stream.readline(256).split())
    except OSError as exc:
        raise ConsoleUnreachable from exc


def fetch_param(host: str, port: int = LEGACY_PORT, expected_title: str | None = None) -> dict | None:
    if port in (LEGACY_PORT, NATIVE_PORT):
        try:
            state, metadata = read_native(host, "META")
            if expected_title and (state is None or state.title_id != expected_title):
                return None
            return metadata
        except (OSError, ConsoleUnreachable):
            if port == NATIVE_PORT:
                raise ConsoleUnreachable
    try:
        with socket.create_connection((host, port), timeout=3) as sock:
            sock.sendall(b"PARAM\n")
            with sock.makefile("rb") as stream:
                state = parse_game(stream.readline(256).decode("ascii").split())
                if expected_title and (state is None or state.title_id != expected_title):
                    return None
                body = stream.read(MAX_METADATA + 1)
                if len(body) > MAX_METADATA:
                    return None
                try:
                    metadata = json.loads(body)
                    return metadata if isinstance(metadata, dict) else None
                except ValueError:
                    return None
    except (OSError, UnicodeError) as exc:
        raise ConsoleUnreachable from exc
