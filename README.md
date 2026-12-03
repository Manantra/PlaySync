<p align="center">
  <img src="assets/playsync.svg" alt="PlaySync" width="112">
</p>

# PlaySync

**Discord Rich Presence for your jailbroken PS5, right from your Mac.**

[Download PlaySync](https://github.com/Manantra/PlaySync/releases) · [Installation](#getting-started) · [Report a bug](https://github.com/Manantra/PlaySync/issues/new)

PlaySync is a free, open-source macOS menu bar utility. It detects your current game, finds its artwork, tracks your play session and updates the Discord desktop app — without a bot or account token.

## Features

- Compact native SwiftUI dashboard and separate settings window (0.8.0).
- Automatic game detection, session timer and cover artwork.
- Background monitoring, automatic reconnection and retrying incomplete metadata lookups.
- Built-in PS5 presence payload and local console discovery.
- Optional startup at login and verified update downloads.
- Apple silicon and Intel builds, English and German interface.

## Screenshots

<p align="center">
  <img src="docs/screenshots/compact-080-en.png" alt="PlaySync 0.8.0 compact dashboard in its disconnected state" width="360">
  <img src="docs/screenshots/settings-080-en.png" alt="PlaySync 0.8.0 separate settings window" width="360">
</p>

Actual 0.8.0 development build on macOS, with no console connected. The [earlier live game capture](docs/screenshots/playsync-macos.png) shows game detection on PS5 firmware 11.40.

### Installer

Starting with 0.8.4, the DMG has a custom Retina-ready Finder layout. Drag the real PlaySync app onto the Applications folder. The [installer preview](docs/screenshots/installer-preview.png) shows the design.

## Requirements

- macOS 13 or later (Apple silicon and Intel builds; live testing on Apple silicon).
- A jailbroken PS5 with a compatible game-presence payload.
- The Mac and PS5 on the same local network.
- Discord's desktop app, with activity sharing enabled.

The beta includes the tested PS5 ELF payload and corresponding source. The client does not block untested firmware versions. A compatible jailbreak and loader are required.

### Firmware compatibility

| Firmware | Hardware test |
| --- | --- |
| 11.40 | Working (payload 1.1.0); Auto Connect recovery verified with 0.8.6 on Apple silicon |
| All other firmware versions | Unverified; experimental testing welcome |

See [firmware compatibility](COMPATIBILITY.md) for verified results and how to submit your own test.

## Getting started

Download the beta from [Releases](https://github.com/Manantra/PlaySync/releases).
Choose the arm64 DMG for Apple silicon or the x86_64 DMG for Intel Macs.
Open the DMG and drag PlaySync to Applications. The beta is ad-hoc signed,
not notarized. macOS may require explicit approval in Privacy & Security.
Only approve a build you trust.

1. Start a compatible jailbreak and ELF loader on your own console.
2. Open PlaySync and allow local network access if macOS asks. Initial setup searches the local network for PS5 consoles without loading anything.
3. Open Settings, select the discovered PS5 (or enter its private IPv4 address), and confirm **Connect to selected PS5…**. PlaySync checks only the selected PS5 until you cancel. It waits for the compatible ELF loader and loads the bundled payload if needed.
4. After the first successful PlaySync response, the console is saved and **Auto Connect** becomes available. Enable it once to reconnect automatically on future launches.

The main dashboard shows the connection stage, mode and last completed check. All console setup and manual connection controls are in Settings. Change the preferred console (star) at any time; the new priority applies to the next automatic selection without interrupting the current connection. Cancel a pending connection to return to network discovery, or disconnect to forget an entry or connect another PS5. A reachable ELF loader is an indication of jailbreak readiness, not proof that the jailbreak is fully functional.

With Auto Connect enabled, PlaySync searches saved addresses in priority order, selects one reachable PS5, reports that the saved console was found, and waits for its compatible ELF loader before loading the bundled payload if needed. The current connected PS5 is never preempted by a newly available console. After a lost connection, the app searches again. Only one presence session controls Discord. Removing the last saved console disables Auto Connect.

No firmware allowlist is used. Automatic loading requires explicit opt-in and stops on ambiguous transmission results. It does not perform the jailbreak. Auto Connect recovery after a console restart and manually starting the jailbreak was verified on a physical PS5 with firmware 11.40, using PlaySync 0.8.6 on Apple silicon. Individual transfer timing was not recorded. Switching between multiple physical consoles remains unverified. A DHCP reservation is recommended; an IP address is not a cryptographically authenticated console identity. Existing read-only auto-connect settings do not grant permission to send a payload.

The compact main window shows your current game, session time and connection status. Open the gear button or choose Settings in the menu bar to configure the console, startup options and updates. Close the window to keep the app running in the menu bar. In PlaySync 0.6, **Open at Login** is optional and managed by macOS. **Automatically check for updates** optionally checks the public GitHub releases when the app starts. Manual checks are available in the menu bar; updates are downloaded manually. The app can select the native installer, verify its published SHA-256 checksum and save it to a user-selected location. Starting with 0.7.4, update checks only offer releases with a complete native DMG and checksum pair. The verified installer can be opened directly from the app or revealed in Finder. Quit PlaySync before replacing the installed app. The checksum is checked again before opening; this does not replace developer signing or notarization. Installation remains manual. Neither option is enabled automatically. Disconnect or quit to clear its activity. The application ID and Discord IPC socket can be changed in Advanced settings.

## Build

Install Xcode or the Command Line Tools, and [uv](https://docs.astral.sh/uv/).

```sh
./scripts/build.sh
open dist/PlaySync.app
```

The build uses SwiftUI for the interface and packages a Python worker into the app. It is locally ad-hoc signed, not notarized by Apple. No Python installation is needed to run the packaged app.

Build on the target architecture. CI builds and tests both arm64 and x86_64 separately. The Intel build has not yet been tested with a real console.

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

The resulting file is `payload/PlaySync.elf`. To build against the pinned
SDK release v0.39 on macOS, install `llvm@18` via Homebrew and run:

```sh
./scripts/build-payload.sh
```

The script verifies the SDK archive against its SHA-256 digest. The permanent pinned SDK build has compiled successfully.
The original hardware-tested build used a locally installed SDK. A separate timed 1.1.0 test build using pinned SDK v0.39 has now passed on firmware 11.40. The permanent 1.1.0 binary was then tested on firmware 11.40, including idle state, game detection, metadata and the session timer.

For a local build that bundles a payload built with your configured SDK:

```sh
INCLUDE_NATIVE_PAYLOAD=1 ./scripts/build.sh
```

A release candidate can be prepared with the exact ELF and matching SDK
source archive:

```sh
./scripts/prepare-payload-bundle.sh
PLAYSYNC_PAYLOAD_BUNDLE="$PWD/.build/payload-bundle" ./scripts/build.sh
```

The 0.7 build pipeline bundles the hardware-tested ELF and SDK source on both Mac architectures, verifying its exact SHA-256 digest. Versions 0.6.1 and earlier do not contain the ELF binary. See
[the protocol reference](payload/README.md) for details. PlaySync 0.5 and later
use port 8001 exclusively.

## Privacy

The app communicates with your console and the local Discord desktop app. Game IDs and, when needed, game names are sent to external title and artwork services (PlayStation, PROSPEROPatches and ORBISPatches). These services are undocumented and may change. A failed lookup does not prevent the title ID or timer from working.

Discord activity visibility follows your Discord privacy settings.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).

## Release workflow

Maintainers can run the **macOS build** workflow on the main branch with
`draft_release` enabled. After both architectures pass their tests and
installer verification, the workflow creates a beta release draft with
the DMGs and SHA-256 files. Existing releases and tags are not overwritten.
Review the notes and compatibility information before publishing the draft.
Regular pushes and pull requests never create releases.
