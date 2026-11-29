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
command. It does not yet authenticate clients. Run only on a trusted LAN;
never forward the service or ELF loader ports to the internet.

The new service can coexist with the legacy protocol on port 8000.
Restarting the console unloads it. The initial payload passed a hardware test
on firmware 11.40; compatibility with other versions is unverified.
The pinned SDK build (v0.39) still requires a hardware test.
