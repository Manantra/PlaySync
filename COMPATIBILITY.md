# PS5 firmware compatibility

PlaySync does not restrict its client or opt-in automatic payload loading to a fixed firmware list. Testing on other firmware versions is welcome. A working jailbreak and compatible ELF loader are required; the bundled payload may not work on every firmware.

## Confirmed on physical hardware

| PS5 firmware | Payload version | Result |
| --- | --- | --- |
| 11.40 | 1.1.0 | Working: idle state, game detection, metadata, session timer; Auto Connect on macOS (0.8.6, Apple silicon) |

Only hardware-verified results belong in this table. Automated client tests and SDK compilation do not establish firmware compatibility.

## Other firmware versions

All other versions are currently unverified, not deliberately blocked. They may require a newer SDK or payload changes. An incompatible payload can crash the console. Automatic loading is disabled by default and requires explicit opt-in, including acknowledgement of experimental firmware testing.

## Submit a test result

Use the [firmware compatibility issue template](https://github.com/Manantra/PlaySync/issues/new?template=firmware-test.md). Report successful and unsuccessful tests. Include the exact firmware, PlaySync version, jailbreak and loader, and results for detection, loading, game changes and Discord synchronization. Do not include IP addresses, account credentials or other private information.

## Auto Connect hardware check

On 2026-12-03, PlaySync 0.8.6 on Apple silicon was tested with a single saved PS5 on firmware 11.40 and bundled payload 1.1.0.

- Restarting the Mac app automatically reconnected to the existing PlaySync service and Discord.
- After a full console restart, with the jailbreak not yet started, the app found the saved console and displayed its ELF-loader waiting state. The PlaySync service did not respond.
- After the operator started the jailbreak, the same running Auto Connect session reported both PlayStation and Discord connected. An independent PlaySync STATUS request returned a valid idle response. No manual PlaySync payload transfer was performed as part of this test.

This confirms the observed end-to-end recovery on that setup. Individual loader-transfer events and precise loading time were not recorded. Automatic failover between multiple physical consoles, live Intel operation and other firmware versions remain unverified.
