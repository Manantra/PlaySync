# PS5 firmware compatibility

PlaySync does not restrict its client or opt-in automatic payload loading to a fixed firmware list. Testing on other firmware versions is welcome. A working jailbreak and compatible ELF loader are required; the bundled payload may not work on every firmware.

## Confirmed on physical hardware

| PS5 firmware | Payload version | Result |
| --- | --- | --- |
| 11.40 | 1.1.0 | Working: idle state, game detection, metadata and session timer |

Only hardware-verified results belong in this table. Automated client tests and SDK compilation do not establish firmware compatibility.

## Other firmware versions

All other versions are currently unverified, not deliberately blocked. They may require a newer SDK or payload changes. An incompatible payload can crash the console. Automatic loading is disabled by default and requires explicit opt-in, including acknowledgement of experimental firmware testing.

## Submit a test result

Use the [firmware compatibility issue template](https://github.com/Manantra/PlaySync/issues/new?template=firmware-test.md). Report successful and unsuccessful tests. Include the exact firmware, PlaySync version, jailbreak and loader, and results for detection, loading, game changes and Discord synchronization. Do not include IP addresses, account credentials or other private information.

The table describes the payload tested on physical hardware; the new automatic loading path has automated tests but still requires physical-console verification.
