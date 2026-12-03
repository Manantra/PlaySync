# SPDX-License-Identifier: GPL-3.0-or-later
"""Opt-in loading of the pinned, hardware-tested payload on one configured host."""
import ipaddress
import logging
import time

from console_tools import discover, deploy, LoaderNotReady
from main import background_lookup

log = logging.getLogger(__name__)
RETRY_SECONDS = 10


class AutoPayload:
    def __init__(self, host, path, stop, *, submit=background_lookup, clock=time.monotonic, await_first_connection=False):
        self.host = host
        self.path = path
        self.stop = stop
        self.submit = submit
        self.clock = clock
        self.next_check = 0
        self.pending = None
        self.paused = False
        self.sent = False
        self.message = None
        self.phase = "waiting_console"
        self.console_found = False
        self.await_first_connection = await_first_connection

    def progress(self, phase, message):
        self.phase = phase
        self.message = message

    def _attempt(self):
        if self.stop.is_set():
            return "waiting", None
        address = ipaddress.IPv4Address(self.host)
        if not any(address in ipaddress.IPv4Network(net) for net in
                   ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")):
            return "paused", "Automatic loading requires a private LAN address."
        try:
            matches = [device for device in discover([self.host], broadcast=False) if device["host"] == self.host and device.get("available", True)]
        except OSError:
            self.console_found = False
            self.phase = "waiting_console"
            return "waiting", "Waiting for the configured PS5."
        if len(matches) != 1:
            self.console_found = False
            self.phase = "waiting_console"
            return "waiting", "Waiting for the configured PS5."
        self.console_found = True
        # Firmware is informational, not an allowlist. Opt-in includes
        # experimental testing on unverified firmware. No discovery result
        # for the configured PS5 means no transmission.
        if self.stop.is_set():
            return "waiting", None
        self.progress("checking_loader", "PS5 found. Checking the ELF loader…")
        try:
            result = deploy(self.host, self.path, automatic=True, stop=self.stop, progress=self.progress)
        except LoaderNotReady as exc:
            self.phase = "waiting_loader"
            return "waiting", "Waiting for the ELF loader."
        # Any error after entering deploy other than a confirmed pre-send
        # condition is ambiguous. Never automatically repeat that attempt.
        return "sent", result["message"]

    def collect(self):
        if self.pending is not None and self.pending.done():
            future, self.pending = self.pending, None
            try:
                status, self.message = future.result()
                self.paused = status == "paused"
                self.sent = status == "sent"
                if self.paused: self.phase = "paused"
                if self.sent: self.phase = "verifying"
            except Exception:
                log.exception("automatic payload loading stopped")
                self.paused = True
                self.phase = "paused"
                self.message = "Automatic loading paused. Check the console before retrying."
            self.next_check = self.clock() + RETRY_SECONDS

    def tick(self, reachable):
        if self.await_first_connection:
            if not reachable:
                self.progress("setup", "Connect successfully once to enable automatic loading.")
                return
            self.await_first_connection = False
            self.message = None
        self.collect()
        if reachable:
            self.console_found = True
            # Successful protocol response proves the service is running.
            # Only then can another future outage be considered for loading.
            if not self.paused:
                self.sent = False
                if self.pending is None:
                    self.progress("connected", None)
            return
        if self.stop.is_set() or self.paused or self.sent or self.pending is not None:
            return
        if self.clock() >= self.next_check:
            self.progress("checking_loader", "Checking the selected PS5 and ELF loader…")
            self.pending = self.submit(self._attempt)
