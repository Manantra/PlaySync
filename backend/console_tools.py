# SPDX-License-Identifier: GPL-3.0-or-later
"""Local console discovery and explicit payload loading."""
import ipaddress
import hashlib
import json
import socket
import time
from pathlib import Path

from ps5 import fetch_state, ConsoleUnreachable, NATIVE_PORT

BUNDLED_PAYLOAD_SHA256 = "f7c6aa1d6eb5cacb7c050bf1e4dce0f488e49a2cf614e49ba3e4727542ad7ddf"

class LoaderNotReady(Exception):
    """No connection to the loader was established and no ELF bytes were sent."""

class AutoLoadPaused(Exception):
    """A safety check failed or a transmission might have started."""

DISCOVERY = b"SRCH * HTTP/1.1\ndevice-discovery-protocol-version:00030010\n"

def discover(hosts=None, *, include_other=False, broadcast=True):
    devices = {}
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        sock.bind(("", 0))
        # Broadcast works on ordinary LANs; directed discovery also covers
        # networks which suppress broadcast replies.
        sent = False
        last_error = None
        for destination in (["255.255.255.255"] if broadcast else []) + list(hosts or []):
            try:
                sock.sendto(DISCOVERY, (destination, 9302))
                sent = True
            except OSError as exc:
                last_error = exc
        if not sent:
            raise OSError("Local network discovery is unavailable.") from last_error
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            sock.settimeout(max(.01, deadline - time.monotonic()))
            try:
                data, address = sock.recvfrom(8192)
            except TimeoutError:
                break
            lines = data.decode("utf-8", errors="replace").splitlines()
            if not lines or not lines[0].startswith("HTTP/1.1 "):
                continue
            fields = dict(line.split(":", 1) for line in lines[1:] if ":" in line)
            if fields.get("host-type", "").strip() != "PS5":
                continue
            ip = address[0]
            if hosts is not None and not include_other and ip not in hosts:
                continue
            version = fields.get("system-version", "").strip()
            if len(version) >= 4 and version[:4].isdigit():
                version = version[:2] + "." + version[2:4]
            devices[ip] = {"host": ip, "name": fields.get("host-name", "PlayStation 5").strip(), "firmware": version,
                           "available": lines[0].split()[1:2] == ["200"]}
    return sorted(devices.values(), key=lambda device: device["host"])

def deploy(host, path, *, automatic=False, stop=None, progress=None):
    address = ipaddress.IPv4Address(host)
    if not any(address in ipaddress.IPv4Network(net) for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")):
        raise ValueError("Payload loading is limited to private LAN addresses.")
    try:
        fetch_state(host, NATIVE_PORT)
        return {"message": "PlaySync payload is already running."}
    except ConsoleUnreachable:
        pass
    # Do not attempt to replace an unknown or restricted listener.
    try:
        with socket.create_connection((host, NATIVE_PORT), timeout=2):
            raise RuntimeError("Port 8001 is occupied. Check the running payload or peer restriction.")
    except ConnectionRefusedError:
        pass
    except TimeoutError as exc:
        if automatic:
            raise LoaderNotReady("Waiting for a reachable console.") from exc
        raise RuntimeError("Console service did not respond. Check connectivity before loading.") from exc
    except OSError as exc:
        if automatic:
            raise LoaderNotReady("Waiting for a reachable console.") from exc
        raise
    source = Path(path)
    if source.stat().st_size > 4 * 1024 * 1024:
        raise ValueError("Payload exceeds the size limit.")
    data = source.read_bytes()
    if not data.startswith(b"\x7fELF") or len(data) > 4 * 1024 * 1024:
        raise ValueError("Invalid bundled payload.")
    if automatic and hashlib.sha256(data).hexdigest() != BUNDLED_PAYLOAD_SHA256:
        raise AutoLoadPaused("Bundled payload integrity check failed.")
    if stop is not None and stop.is_set():
        raise LoaderNotReady("Monitoring stopped.")
    if progress is not None:
        progress("checking_loader", "PS5 found. Checking the ELF loader…")
    try:
        loader = socket.create_connection((host, 9021), timeout=4)
    except (ConnectionRefusedError, TimeoutError, OSError) as exc:
        if automatic:
            raise LoaderNotReady("Waiting for the ELF loader.") from exc
        raise
    with loader as sock:
        if stop is not None and stop.is_set():
            raise LoaderNotReady("Monitoring stopped.")
        if progress is not None:
            progress("loading", "ELF loader reachable. Loading PlaySync…")
        sock.settimeout(5)
        sock.sendall(data)
        sock.shutdown(socket.SHUT_WR)
    if progress is not None:
        progress("verifying", "Verifying the PlaySync payload…")
    for _ in range(8):
        if stop is not None and stop.is_set():
            raise AutoLoadPaused("Payload transmission may have completed. Check the console.")
        try:
            fetch_state(host, NATIVE_PORT)
            return {"message": "PlaySync payload is running."}
        except ConsoleUnreachable:
            time.sleep(1)
    raise RuntimeError("Payload did not respond. Check the console before retrying.")

def run_command(args):
    try:
        if args[0] == "discover":
            targets = args[1:]
            if any(not any(ipaddress.IPv4Address(host) in ipaddress.IPv4Network(net)
                           for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))
                   for host in targets):
                raise ValueError("Discovery targets must use private IPv4 addresses.")
            result = discover(targets or None, include_other=True)
        else:
            result = deploy(args[1], args[2])
        print(json.dumps(result), flush=True)
    except (OSError, ValueError, RuntimeError) as exc:
        print(json.dumps({"error": str(exc)}), flush=True)
        return 1
    return 0
