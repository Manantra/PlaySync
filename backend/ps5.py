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


def fetch_state(host: str, port: int = 8000) -> GameState | None:
    try:
        with socket.create_connection((host, port), timeout=3) as sock:
            message = sock.makefile("r", encoding="utf-8", errors="replace").readline(256).split()
            state = parse_game(message)
            log.debug("polled %s:%s -> %s", host, port, state)
            return state
    except OSError as e:
        raise ConsoleUnreachable from e


def fetch_param(host: str, port: int = 8000) -> dict | None:
    """Ask the payload for the running game's param.json.

    Returns None when the console sent no file, which is the normal case for
    PS4 titles.
    """
    try:
        with socket.create_connection((host, port), timeout=3) as sock:
            sock.sendall(b"PARAM\n")
            data = sock.makefile("r", encoding="utf-8", errors="replace").read(1024 * 1024)
            line, _, rest = data.partition("\n")
            log.debug("PARAM reply: state line %r, %d bytes of JSON", line, len(rest))
            try:
                return json.loads(rest)
            except json.JSONDecodeError:
                return None

    except OSError as e:
        raise ConsoleUnreachable from e


if __name__ == "__main__":
    # Quick standalone check against the console.
    logging.basicConfig(level=logging.DEBUG)
    print(fetch_state("192.168.1.18"))