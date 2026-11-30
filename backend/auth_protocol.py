# SPDX-License-Identifier: GPL-3.0-or-later
"""Experimental authenticated read-only protocol, separate from v1."""
import hashlib
import hmac
import json
import secrets
import socket
import struct
import time

from ps5 import ConsoleUnreachable, MAX_METADATA, parse_state

AUTH_PORT = 8002
MAX_RESPONSE = MAX_METADATA + 256


def _mac(key, label, client, server, command, extra=b""):
    return hashlib.blake2b(
        label + b"\0" + client + server + command + b"\0" + extra,
        key=key, digest_size=32,
    ).digest()


def _hex(value):
    if len(value) != 64 or any(c not in b"0123456789abcdef" for c in value):
        raise ValueError("Invalid authentication field")
    return bytes.fromhex(value.decode("ascii"))


def read_authenticated(host, command, key, port=AUTH_PORT):
    """Authenticate both peers and response; never fall back to plaintext v1."""
    if not isinstance(key, bytes) or len(key) != 32 or command not in ("STATUS", "META"):
        raise ValueError("Expected a 32-byte key and STATUS or META")
    cmd = command.encode("ascii")
    client = secrets.token_bytes(32)
    try:
        with socket.create_connection((host, port), timeout=2) as sock:
            deadline = time.monotonic() + 5

            def remaining():
                delay = deadline - time.monotonic()
                if delay <= 0:
                    raise TimeoutError("Authentication deadline")
                sock.settimeout(delay)

            def receive(n):
                data = bytearray()
                while len(data) < n:
                    remaining()
                    part = sock.recv(n-len(data))
                    if not part:
                        raise ConsoleUnreachable("Truncated authenticated response")
                    data.extend(part)
                return bytes(data)

            remaining()
            sock.sendall(b"AUTH2 " + client.hex().encode("ascii") + b" " + cmd + b"\n")
            line = bytearray()
            while len(line) < 160:
                char = receive(1)
                if char == b"\n":
                    break
                line.extend(char)
            else:
                raise ValueError("Invalid challenge")
            prefix, nonce, proof = line.split(b" ")
            if prefix != b"CHALLENGE2":
                raise ValueError("Invalid challenge")
            server = _hex(nonce)
            expected = _mac(key, b"PlaySync/2/server", client, server, cmd)
            if not hmac.compare_digest(expected, _hex(proof)):
                raise ConsoleUnreachable("Console authentication failed")
            proof = _mac(key, b"PlaySync/2/client", client, server, cmd)
            remaining()
            sock.sendall(b"PROOF2 " + proof.hex().encode("ascii") + b"\n")
            size = receive(4)
            length = struct.unpack("!I", size)[0]
            if not 0 < length <= MAX_RESPONSE:
                raise ValueError("Invalid response size")
            data, tag = receive(length), receive(32)
            expected = _mac(key, b"PlaySync/2/response", client, server, cmd, size+data)
            if not hmac.compare_digest(expected, tag):
                raise ConsoleUnreachable("Response authentication failed")
            header, separator, body = data.partition(b"\n")
            if not separator or len(header) > 255:
                raise ValueError("Invalid status")
            state = parse_state(json.loads(header))
            if command != "META" or state is None or not body:
                return state, None
            if len(body) > MAX_METADATA:
                raise ValueError("Metadata too large")
            metadata = json.loads(body)
            return state, metadata if isinstance(metadata, dict) else None
    except (OSError, ValueError) as exc:
        raise ConsoleUnreachable("Authenticated request failed") from exc
