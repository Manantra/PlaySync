# SPDX-License-Identifier: GPL-3.0-or-later
# Modified for PlaySync on 2026-11-29.
from ps5 import fetch_state, GameState, ConsoleUnreachable, fetch_param, NATIVE_PORT
from titles import TitleInfo, title_from_param, lookup_ps4_title, lookup_patch_site, find_icon_by_name
from discord_ipc import DiscordIPC, DiscordUnavailable, APP_ID, default_discord_path
import time
import logging
import argparse
import ipaddress
from concurrent.futures import Future
from threading import Thread

log = logging.getLogger(__name__)

PAYLOAD_PORT = NATIVE_PORT
METADATA_RETRY_SECONDS = 60
METADATA_RETRY_MAX_SECONDS = 900
TITLE_CACHE_LIMIT = 128


def background_lookup(function, *args):
    """One bounded-in-flight lookup; slow network I/O must not block shutdown."""
    future = Future()

    def run():
        if not future.set_running_or_notify_cancel():
            return
        try:
            future.set_result(function(*args))
        except Exception as exc:
            future.set_exception(exc)

    Thread(target=run, daemon=True, name="playsync-metadata").start()
    return future


class PresenceClient:
    def __init__(self, host: str, port: int, discord_path: str | None = None, *, submit_lookup=background_lookup):
        self.host = host
        self.port = port
        self.ipc = DiscordIPC(APP_ID, discord_path)
        self.previous_id = None
        self.previous_elapsed = None
        self.last_poll = None
        self.desired = None
        self.synced = False
        self.discord_down = False
        self.title_cache = {}
        self.metadata_retry = {}
        self._submit_lookup = submit_lookup
        self._pending_lookup = None

        self.title_id: str | None = None
        self.title: TitleInfo | None = None
        self.started_at: int | None = None  # Unix time the game started

    @property
    def console_reachable(self) -> bool:
        return self.previous_id != "unreachable"

    @property
    def discord_connected(self) -> bool:
        return self.ipc.connected

    def resolve_title(self, title_id: str) -> TitleInfo | None:
        cached = self.title_cache.get(title_id)
        retry_at, _ = self.metadata_retry.get(title_id, (0, 0))
        if cached is not None and cached.image_url:
            log.debug("title cache hit for %s", title_id)
            return cached
        if time.monotonic() < retry_at:
            return cached

        info = self._lookup_title(title_id)
        info = info if info is not None else cached
        self._remember_title(title_id, info)
        return info

    def _lookup_title(self, title_id: str) -> TitleInfo | None:
        # Only the polling thread owns the cache and Discord state.
        # 1. The game's own param.json, from the console (PS5 titles, homebrew).
        try:
            param = fetch_param(self.host, self.port, expected_title=title_id)
        except ConsoleUnreachable:
            log.warning("could not fetch title info for %s, console unreachable", title_id)
            return None

        info = title_from_param(param) if param is not None else None
        source = "param.json"

        # 2. Sony's title metadata service (PS4 titles, which have no param.json).
        if info is None:
            log.debug("no param.json for %s, trying the metadata service", title_id)
            info = lookup_ps4_title(title_id)
            source = "metadata service"

        # 3. PROSPEROPatches (PS5) / ORBISPatches (PS4), for a name or cover the
        #    Sony services did not give.
        if info is None or info.image_url is None:
            log.debug("no %s for %s, trying the patch sites", "cover" if info else "title info", title_id)
            fallback = lookup_patch_site(title_id)
            if fallback is not None:
                if info is None:
                    info = fallback
                    source = "patch site"
                elif fallback.image_url:
                    info.image_url = fallback.image_url
                    source += ", cover from patch site"

        # 4. Still no cover: the same game, found by name, under another
        #    region's title ID.
        if info is not None and info.image_url is None:
            icon = find_icon_by_name(title_id, info.name)
            if icon:
                info.image_url = icon
                source += ", cover matched by name"

        if info is None:
            log.info("no title info for %s, using the title ID", title_id)
        else:
            log.info("resolved %s -> %s (from %s)", title_id, info.name, source)
        return info

    def _remember_title(self, title_id, info):
        # Retain known names during outages, but never permanently cache
        # an incomplete lookup. Limit both the cache and retry bookkeeping.
        self.title_cache.pop(title_id, None)
        self.title_cache[title_id] = info
        if info is not None and info.image_url:
            self.metadata_retry.pop(title_id, None)
        else:
            _, failures = self.metadata_retry.get(title_id, (0, 0))
            delay = min(METADATA_RETRY_SECONDS * 2**min(failures, 4), METADATA_RETRY_MAX_SECONDS)
            self.metadata_retry[title_id] = (time.monotonic() + delay, failures+1)
        while len(self.title_cache) > TITLE_CACHE_LIMIT:
            oldest = next(iter(self.title_cache))
            del self.title_cache[oldest]
            self.metadata_retry.pop(oldest, None)

    def _collect_metadata(self):
        if self._pending_lookup is None:
            return
        title_id, future = self._pending_lookup
        if not future.done():
            return
        self._pending_lookup = None
        try:
            info = future.result()
        except Exception as exc:
            log.debug("metadata lookup failed for %s: %r", title_id, exc)
            info = None
        if info is None:
            info = self.title_cache.get(title_id)
        self._remember_title(title_id, info)

    def _refresh_metadata(self, state: GameState):
        self._collect_metadata()
        cached = self.title_cache.get(state.title_id)
        if (cached is None or cached.image_url is None) and self._pending_lookup is None:
            retry_at, _ = self.metadata_retry.get(state.title_id, (0, 0))
            if time.monotonic() >= retry_at:
                self._pending_lookup = (state.title_id, self._submit_lookup(self._lookup_title, state.title_id))
                self._collect_metadata()
                cached = self.title_cache.get(state.title_id)
        if cached is not None and cached != self.title:
            self.title = cached
            self.desired = build_activity(state, cached)
            if self.started_at is not None:
                self.desired["timestamps"]["start"] = self.started_at
            self.synced = False

    def step(self) -> None:
        # 1. What is the console doing?
        try:
            state = fetch_state(self.host, self.port)
            current_id = state.title_id if state else None

            now = time.monotonic()
            restarted = (state is not None and self.previous_elapsed is not None
                         and self.last_poll is not None
                         and state.elapsed + 3 < self.previous_elapsed + now - self.last_poll)
            self.previous_elapsed = state.elapsed if state else None
            self.last_poll = now

            if current_id != self.previous_id or restarted:
                if state is not None:
                    info = self.title_cache.get(state.title_id)
                    log.info("game started: %s (%s, elapsed %ss)",
                             info.name if info else state.title_id, state.title_id, state.elapsed)
                    self.desired = build_activity(state, info)
                    self.synced = False
                    self.title_id = state.title_id
                    self.title = info
                    self.started_at = self.desired["timestamps"]["start"]
                else:
                    log.info("console idle, clearing presence")
                    self.desired = None
                    self.synced = False
                    self._clear_game()
                self.previous_id = current_id
            if state is not None:
                self._refresh_metadata(state)
            else:
                self._collect_metadata()

        except ConsoleUnreachable:
            if self.previous_id != "unreachable":
                log.warning("console unreachable at %s:%s, clearing presence", self.host, self.port)
                self.desired = None
                self.synced = False
                self._clear_game()
            self.previous_id = "unreachable"
            self.previous_elapsed = None
            self.last_poll = None

        # 2. Did Discord go away while nothing else changed?
        if self.synced and not self.ipc.is_alive():
            log.warning("lost the connection to Discord")
            self.ipc.close()
            self.synced = False

        # 3. Bring Discord in line with what should be showing.
        if not self.synced:
            try:
                if not self.ipc.connected:
                    self.ipc.connect()
                    log.info("connected to Discord at %s", self.ipc.path)
                self.ipc.set_activity(self.desired)
                self.synced = True
                self.discord_down = False
                log.debug("presence %s", "updated" if self.desired else "cleared")
            except DiscordUnavailable:
                if not self.discord_down:
                    log.warning("Discord is not reachable (%s). Is it running? Will keep retrying.",
                                self.ipc.requested_path or "looked in the usual places")
                self.discord_down = True

    def _clear_game(self) -> None:
        self.title_id = None
        self.title = None
        self.started_at = None

    def close(self) -> None:
        if self._pending_lookup is not None:
            self._pending_lookup[1].cancel()
            self._pending_lookup = None
        try:
            if self.ipc.connected:
                self.ipc.set_activity(None)
        except DiscordUnavailable:
            pass
        finally:
            self.ipc.close()


def build_activity(state: GameState, info: TitleInfo | None) -> dict:
    activity = {
        "name": info.name if info else state.title_id,
        "details": info.name if info else state.title_id,
        "state": "PlayStation 5",
        "timestamps": {"start": int(time.time()) - state.elapsed},
    }
    if info and info.image_url:
        activity["assets"] = {"large_image": info.image_url}

    log.debug("built activity: %s", activity)
    return activity


def valid_ipv4(ip_str: str) -> str:
    """For argparse validation"""
    try:
        ip = ipaddress.ip_address(ip_str)
    except ValueError:
        raise argparse.ArgumentTypeError(f"'{ip_str}' is not a valid IPv4 address.") from None
    if ip.version != 4:
        raise argparse.ArgumentTypeError(f"'{ip_str}' is an IPv6 address, expected IPv4.")
    return ip_str


def positive_seconds(value: str) -> float:
    """For argparse validation"""
    try:
        seconds = float(value)
    except ValueError:
        raise argparse.ArgumentTypeError(f"'{value}' is not a number.") from None
    if seconds <= 0:
        raise argparse.ArgumentTypeError("the interval must be greater than 0.")
    return seconds


def main():
    parser = argparse.ArgumentParser(
        prog='playsync',
        description='A Discord Rich Presence client for PlayStation 5 game activity display'
    )

    parser.add_argument('ps5_ip', type=valid_ipv4, help="Target PS5 IP Address (e.g, 192.168.1.1)")
    parser.add_argument('--discord', '-d', default=None, metavar='PATH',
                        help="Path to Discord's IPC socket or pipe, if auto-detection fails "
                             f"(usually {default_discord_path()})".replace('%', '%%'))
    parser.add_argument('--interval', '-i', type=positive_seconds, default=5,
                        help="Activity refresh interval in seconds (default: %(default)s)")
    parser.add_argument('--verbose', '-v', action='store_true', help="Enable verbose logging")

    args = parser.parse_args()

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
        datefmt="%H:%M:%S",
    )

    client = PresenceClient(args.ps5_ip, PAYLOAD_PORT, args.discord)
    try:
        while True:
            client.step()
            time.sleep(args.interval)
    except KeyboardInterrupt:
        log.info("stopping")
    finally:
        client.close()


if __name__ == "__main__":
    main()