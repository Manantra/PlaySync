# PlaySync console service

The service polls the console's foreground application and serves its title ID
and elapsed time on TCP port 8001. Game metadata is available on request.

Build using the PS5 Payload SDK (see the root README). Source files in this
directory are GPL-3.0-or-later. SDK license notices apply to SDK components.

## Protocol 1

Each connection accepts one ASCII command terminated by LF and closes after
the response. Commands are case-sensitive.

- `STATUS`: returns a JSON object terminated by LF.
- `META`: returns the same JSON header followed by the raw contents of the
  foreground title's param.json, when available (at most 1 MiB).

Example:

```json
{"protocol":1,"payload":"PlaySync","version":"1.0.0","state":"game","title_id":"PPSA12345","elapsed":120}
```

When idle, the title ID is empty and elapsed is zero. Elapsed time counts
from the moment the service first observes the application, not necessarily
from the moment the game actually launched. The counter is monotonic.

The server accepts only private IPv4 and loopback peers, limits command size
and read time, and does not offer arbitrary file access or a remote shutdown
command. Payload 1.1 adds a total response deadline and an optional single-peer
restriction. To enable it, place a file named `/data/playsync/allowed-peer`
on the console containing only your Mac's private IPv4 address and restart
the payload. A missing file preserves the LAN-only default. An invalid
or unreadable file prevents startup. Keep a stable address for the Mac
(e.g. a DHCP reservation). This is an IP restriction, not cryptographic
authentication; it does not encrypt traffic. Run only on a trusted LAN;
never forward the service or ELF loader ports to the internet.

The new service can coexist with the legacy protocol on port 8000.
Restarting the console unloads it. The initial payload passed a hardware test
on firmware 11.40; compatibility with other versions is unverified.
The timed 1.1.0 build using SDK v0.39 passed on firmware 11.40:
status, metadata, unknown-command rejection, one-second idle request
timeout, coexistence with the original service and automatic shutdown
were verified. The permanent 1.1.0 ELF was also tested on firmware 11.40, including idle and active game states, metadata, timer, and invalid/idle requests. The optional IP restriction has only been tested with the host-side simulation.

For a separate hardware smoke test, run `./scripts/build-payload.sh test-build`
from the project root. It produces `payload/PlaySync-test.elf` on port 8002,
which exits automatically after about 120 seconds. This is not the release
binary. Loading any payload may still crash an incompatible console.
