<p align="center">
  <img src="assets/playsync.svg" alt="PlaySync" width="112">
</p>

# PlaySync

A macOS menu bar app that shows what you're playing on your PS5 in Discord.

PlaySync reads the current game from a compatible payload on your console. It looks up the title and artwork, tracks the session time, and updates Discord through its local desktop IPC connection. No Discord bot or account token is needed.

## Requirements

- macOS 13 or later (Apple silicon tested).
- A jailbroken PS5 with a compatible game-presence payload.
- The Mac and PS5 on the same local network.
- Discord's desktop app, with activity sharing enabled.

The client was tested on PS5 firmware 11.40. Other firmware versions have not been verified. The payload is not distributed with PlaySync.

## Getting started

1. Start a compatible presence payload on your console.
2. Open PlaySync and allow local network access if macOS asks.
3. Use **Find PS5** or enter the console's IPv4 address.
4. Click **Connect**. The app will retry if the console or Discord is unavailable.

If you have a compatible ELF file, **Load Payload…** lets you select it and send it to your console's existing ELF loader. Only load files you trust and that support your firmware. A mismatched payload can crash the console.

Close the window to keep the app running in the menu bar. Disconnect or quit to clear its activity. The application ID and Discord IPC socket can be changed in Advanced settings.

## Build

Install Xcode or the Command Line Tools, and [uv](https://docs.astral.sh/uv/).

```sh
./scripts/build.sh
open dist/PlaySync.app
```

The build uses SwiftUI for the interface and packages a Python worker into the app. It is locally ad-hoc signed, not notarized by Apple. No Python installation is needed to run the packaged app.

Build on the target architecture. The current local build is arm64; Intel support has not been tested.

```sh
python3 -m unittest discover -s tests -v
```

## Payload compatibility

PlaySync expects a TCP presence service on port 8000. Opening a connection returns one line:

```text
IDLE
GAME PPSA12345 120
```

The second form contains the title ID and elapsed seconds. Sending `PARAM\n` requests game metadata JSON following the state line. The separate ELF loader, when used, must be listening on TCP port 9021.

Keep both services on your trusted local network; do not forward their ports to the internet.

## Privacy

The app communicates with your console and the local Discord desktop app. Game IDs and, when needed, game names are sent to external title and artwork services (PlayStation, PROSPEROPatches and ORBISPatches). These services are undocumented and may change. A failed lookup does not prevent the title ID or timer from working.

Discord activity visibility follows your Discord privacy settings.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
