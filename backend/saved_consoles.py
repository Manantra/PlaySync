# SPDX-License-Identifier: GPL-3.0-or-later
"""One presence client for an ordered list of explicitly saved consoles."""
import ipaddress
import json
from pathlib import Path
import time

from auto_payload import AutoPayload
from console_tools import discover
from main import PresenceClient, PAYLOAD_PORT
from ps5 import ConsoleUnreachable, fetch_state

SCAN_SECONDS = 10
PRIVATE = tuple(ipaddress.IPv4Network(n) for n in
                ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))


def saved_addresses(hosts):
    result = []
    for host in hosts:
        address = ipaddress.IPv4Address(host)
        if not any(address in net for net in PRIVATE):
            raise ValueError("Saved consoles must use private IPv4 addresses.")
        if host not in result:
            result.append(host)
    if not result or len(result) > 16:
        raise ValueError("Save between one and sixteen consoles.")
    return result


class SavedConsoleSession:
    """Select by priority when offline; never preempt a connected client."""
    def __init__(self, hosts, path, stop, application_id, discord_path,
                 *, clock=time.monotonic, scan=None, probe=fetch_state,
                 client_factory=PresenceClient, loader_factory=AutoPayload,
                 fixed=False, target_scan=None, priority_file=None):
        self.hosts = saved_addresses(hosts)
        self.fixed = fixed
        if fixed and len(self.hosts) != 1:
            raise ValueError("Manual setup requires exactly one selected console.")
        self.priority_file = priority_file
        self.authorized_hosts = frozenset(self.hosts)
        self.target_scan = target_scan or (lambda host: discover([host], broadcast=False))
        self.console_found = False
        self.next_target_check = 0
        self.stop = stop
        self.application_id = application_id
        self.discord_path = discord_path
        self.clock = clock
        self.scan = scan if scan is not None else lambda: discover(self.hosts)
        self.probe = probe
        self.client_factory = client_factory
        self.loaders = {host: loader_factory(host, path, stop) for host in self.hosts} if path else {}
        self.client = None
        self.host = None
        self.next_scan = 0
        self.message = "Waiting for a saved PS5."
        self.failures = 0
        self.phase = "searching"
        self.last_check = None
        self.loading_enabled = bool(path)
        if self.fixed:
            self._switch(self.hosts[0])
            self.phase = "checking_loader" if path else "waiting_payload"
            self.message = "Checking the selected PS5 and ELF loader…" if path else "Waiting for the selected PlaySync payload."

    def _refresh_priority(self):
        if not self.priority_file:
            return
        try:
            with Path(self.priority_file).open("rb") as handle:
                raw = handle.read(4097)
            if len(raw) > 4096:
                return
            values = json.loads(raw)
            if not isinstance(values, list) or not all(isinstance(v, str) for v in values):
                return
            ordered = saved_addresses(values)
            if len(ordered) == len(values) and frozenset(ordered) == self.authorized_hosts:
                self.hosts = ordered
        except (OSError, ValueError, TypeError):
            pass

    def _select(self):
        self._refresh_priority()
        try:
            discovered = {d["host"] for d in self.scan()
                          if d.get("available", True)}
        except OSError:
            discovered = set()
        for host in self.hosts:
            if self.stop.is_set():
                return None
            if host in discovered:
                return host
            # A running service can be reachable even without UDP discovery.
            try:
                self.probe(host, PAYLOAD_PORT)
                return host
            except ConsoleUnreachable:
                pass
        return None

    def _switch(self, host):
        if self.client is not None:
            self.client.close()
        self.client = None
        self.host = host
        self.console_found = False
        self.next_target_check = 0
        self.failures = 0
        if host is not None:
            self.client = self.client_factory(host, PAYLOAD_PORT, self.discord_path)
            self.client.ipc.client_id = self.application_id

    def step(self):
        if self.stop.is_set():
            return
        if self.client is not None:
            self.client.step()
            self.last_check = int(time.time())
            if self.client.console_reachable:
                self.failures = 0
                self.console_found = True
                self.next_target_check = self.clock() + SCAN_SECONDS
                loader = self.loaders.get(self.host)
                if loader is not None:
                    loader.tick(True)
                self.message = None
                self.phase = "connected"
                return
            self.failures += 1
        loader = self.loaders.get(self.host)
        # Never change selected console while a load attempt is in flight.
        if loader is not None and loader.pending is not None:
            loader.collect()
            if loader.pending is not None:
                self.console_found = self.console_found or getattr(loader, "console_found", False)
                self.message = loader.message
                self.phase = getattr(loader, "phase", "loading")
                return

        # An absent payload is NOT an absent PS5. Check only the selected
        # address while waiting; search other saved addresses only after loss.
        if self.host is not None and self.clock() >= self.next_target_check:
            try:
                self.console_found = any(
                    d["host"] == self.host and d.get("available", True)
                    for d in self.target_scan(self.host)
                )
            except OSError:
                self.console_found = False
            self.last_check = int(time.time())
            self.next_target_check = self.clock() + SCAN_SECONDS
            if not self.fixed and not self.console_found and self.failures >= 2:
                self._switch(None)
                self.next_scan = 0
        if not self.fixed and self.client is None and self.clock() >= self.next_scan:
            selected = self._select()
            self.last_check = int(time.time())
            self.next_scan = self.clock() + SCAN_SECONDS
            if selected is not None:
                self._switch(selected)
                self.console_found = True
                self.next_target_check = self.clock() + SCAN_SECONDS
                # Publish a distinct discovery result before checking the loader.
                self.phase = "console_found"
                self.message = "Saved PS5 found."
                return
        if self.client is None:
            self.message = "Waiting for a saved PS5."
            self.phase = "waiting_console"
            return
        loader = self.loaders.get(self.host)
        if loader is not None and self.loading_enabled:
            loader.tick(False)
            if getattr(loader, "console_found", False):
                self.console_found = True
            self.message = loader.message or "Waiting for the ELF loader."
            self.phase = getattr(loader, "phase", "waiting_loader")
            # A selected address remains the target even if its discovery
            # response is temporarily absent.
            if self.fixed and self.phase in ("searching", "waiting_console"):
                self.phase = "waiting_selected"
            elif self.console_found and self.phase in ("searching", "waiting_console"):
                self.phase = "waiting_loader"
        else:
            self.message = "Waiting for the selected PlaySync payload."
            self.phase = "waiting_payload"

    def close(self):
        if self.client is not None:
            self.client.close()
