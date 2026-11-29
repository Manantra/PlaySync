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

The legacy client protocol was tested on PS5 firmware 11.40. Other firmware versions have not been verified. The new PlaySync payload has passed host-side tests, but has not yet been tested on a PS5. The public build does not bundle a payload binary.

## Getting started

1. Start a compatible presence payload on your console.
2. Open PlaySync and allow local network access if macOS asks.
3. Use **Find PS5** or enter the console's IPv4 address.
4. Click **Connect**. The app will retry if the console or Discord is unavailable.

If you have built the PlaySync ELF file, **Load Payload…** lets you select it and send it to your console's existing ELF loader. Only load files you trust and that support your firmware. A mismatched payload can crash the console.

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

The new PlaySync payload listens on TCP port 8001 and uses a versioned,
request-based protocol. Build it using the
[PS5 Payload SDK](https://github.com/ps5-payload-dev/sdk):

```sh
export PS5_PAYLOAD_SDK=/opt/ps5-payload-sdk
make -C payload
```

The resulting file is `payload/PlaySync.elf`. For a local build that bundles it:

```sh
INCLUDE_NATIVE_PAYLOAD=1 ./scripts/build.sh
```

The public macOS build does not contain the binary. See
[the protocol reference](payload/README.md) for details. The client still
accepts the legacy TCP port 8000 protocol as a fallback; the integrated
loader expects the new PlaySync payload.

## Privacy

The app communicates with your console and the local Discord desktop app. Game IDs and, when needed, game names are sent to external title and artwork services (PlayStation, PROSPEROPatches and ORBISPatches). These services are undocumented and may change. A failed lookup does not prevent the title ID or timer from working.

Discord activity visibility follows your Discord privacy settings.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
