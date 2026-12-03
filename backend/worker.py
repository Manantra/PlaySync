# SPDX-License-Identifier: GPL-3.0-or-later
"""JSON-lines interface between the menu bar app and the presence client."""
import argparse
import json
import logging
import signal
import threading
import time

from discord_ipc import APP_ID
from main import PresenceClient, valid_ipv4, main as cli_main, PAYLOAD_PORT


def snapshot(client):
    return {
        "console": client.console_reachable,
        "discord": client.discord_connected and client.synced,
        "titleID": client.title_id,
        "title": client.title.name if client.title else client.title_id,
        "imageURL": client.title.image_url if client.title else None,
        "startedAt": client.started_at,
    }


def run():
    import sys
    if len(sys.argv) == 2 and sys.argv[1] == "check-tls":
        from titles import metadata_tls_context
        import ssl
        context = metadata_tls_context()
        if not context.check_hostname or context.verify_mode != ssl.CERT_REQUIRED or not context.cert_store_stats()["x509_ca"]:
            sys.exit("Metadata TLS trust check failed")
        print("Metadata TLS trust check passed")
        return
    if len(sys.argv) > 1 and sys.argv[1] in ("discover", "deploy"):
        from console_tools import run_command
        sys.exit(run_command(sys.argv[1:]))
    if len(sys.argv) > 1 and sys.argv[1] == "cli":
        del sys.argv[1]
        cli_main()
        return

    parser = argparse.ArgumentParser()
    parser.add_argument("host", type=valid_ipv4)
    parser.add_argument("--interval", type=int, choices=range(2, 31), default=5)
    parser.add_argument("--application-id", default=APP_ID)
    parser.add_argument("--discord")
    parser.add_argument("--auto-payload", metavar="BUNDLED_ELF")
    parser.add_argument("--await-first-connection", action="store_true")
    parser.add_argument("--saved-console", action="append", type=valid_ipv4, default=[])
    parser.add_argument("--setup-console", action="store_true")
    parser.add_argument("--priority-file")
    args = parser.parse_args()
    if not args.application_id.isascii() or not args.application_id.isdecimal():
        parser.error("Application ID must be numeric")

    logging.basicConfig(level=logging.WARNING)
    stop = threading.Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda *_: stop.set())

    if args.saved_console or args.setup_console:
        from saved_consoles import SavedConsoleSession
        try:
            session = SavedConsoleSession(args.saved_console or [args.host], args.auto_payload, stop,
                                          args.application_id, args.discord, fixed=args.setup_console,
                                          priority_file=args.priority_file)
        except ValueError as exc:
            parser.error(str(exc))
        try:
            while not stop.is_set():
                session.step()
                if stop.is_set():
                    break
                state = snapshot(session.client) if session.client is not None else {
                    "console": False, "discord": False, "titleID": None,
                    "title": None, "imageURL": None, "startedAt": None}
                state["activeHost"] = session.host
                state["consoleFound"] = session.console_found
                state["autoPayloadNote"] = ("Waiting for the configured PS5." if args.setup_console and session.host is None else session.message)
                state["connectionPhase"] = session.phase
                state["lastCheck"] = session.last_check
                if args.setup_console and state["console"]:
                    # One-time manual permission is not persistent Auto Connect.
                    session.loading_enabled = False
                print(json.dumps(state, ensure_ascii=True), flush=True)
                stop.wait(args.interval)
        finally:
            session.close()
        return

    auto_payload = None
    if args.auto_payload:
        from auto_payload import AutoPayload
        auto_payload = AutoPayload(args.host, args.auto_payload, stop,
                                   await_first_connection=args.await_first_connection)
    client = PresenceClient(args.host, PAYLOAD_PORT, args.discord)
    client.ipc.client_id = args.application_id
    try:
        while not stop.is_set():
            client.step()
            if stop.is_set():
                break
            state = snapshot(client)
            state["connectionPhase"] = "connected" if state["console"] else "waiting_payload"
            state["lastCheck"] = int(time.time())
            if auto_payload is not None:
                auto_payload.tick(state["console"])
                state["autoPayloadNote"] = auto_payload.message
                state["connectionPhase"] = "connected" if state["console"] else auto_payload.phase
            print(json.dumps(state, ensure_ascii=True), flush=True)
            stop.wait(args.interval)
    finally:
        client.close()


if __name__ == "__main__":
    run()
