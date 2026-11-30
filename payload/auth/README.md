# Authenticated protocol prototype

This is an experimental read-only service, separate from the released v1
payload. It is not selected by the normal app or release build. The test
ELF uses port 8002 and exits after approximately 120 seconds.

Build with:

    ./scripts/build-payload.sh auth-test-build

The service requires a regular, non-symlink file at
`/data/playsync/auth-test.key` containing exactly 64 lowercase hex digits
representing 32 cryptographically random bytes, with an optional final LF.
Group and other permission bits must be zero. Missing or invalid keys
prevent startup. No default key or plaintext fallback is provided.

The key must be provisioned separately through a trusted local mechanism.
Never commit the key, transmit it through the unencrypted ELF loader,
paste it into a command-line argument, or publish a personalized binary.
The Python prototype takes key bytes directly, not via command-line arguments.
Mac Keychain integration and secure provisioning are future work.

## Wire format

One request per connection. All textual fields are ASCII.
The client sends AUTH2, a 32-byte random nonce (hex), and STATUS or META,
separated by spaces and terminated by LF. The server sends CHALLENGE2,
its own 32-byte kernel-random nonce and a keyed BLAKE2b-256 proof.
The client checks that proof, then sends PROOF2 with its own proof.
Different domain labels distinguish both proofs and the response.

The MAC input is the ASCII domain label followed by NUL, the raw client
nonce, raw server nonce, ASCII command, then NUL. The response MAC also
covers the four-byte big-endian response size and the exact response
bytes. The response consists of that size, the legacy JSON status line
and optional metadata, then the 32-byte MAC. Clients verify the MAC
before parsing any response. The prototype does not negotiate or
fall back to v1.

The shared key authenticates the two endpoints and protects message
integrity; fresh challenges prevent simple replay. This is **not
encryption**: game information remains visible to network observers.
It is not an independently audited protocol and does not prevent
denial of service or traffic analysis. Keep both services and the ELF
loader on a trusted LAN. The existing v1 service remains unauthenticated.

The macOS host simulation covers valid requests, wrong keys, replay,
tampering, v1 rejection, invalid key files, malformed and oversized
frames, incomplete responses, idle connections and recovery after invalid
requests. The PS5 cross-build
has succeeded, but kernel entropy, file permissions and the entire
protocol still need validation on physical hardware.

## Dependency

Monocypher 4.0.3, commit
`ab2b16dd619ad5f6979a4fbe69cfa324a6fcc35f`, is vendored unchanged
in `vendor/`. Upstream: https://github.com/LoupVaillant/Monocypher.
It is dual-licensed BSD-2-Clause or CC0-1.0; original notices are
retained. Python uses its standard-library hashlib implementation.

The CI pipeline also compiles the experimental ELF separately. It is not
included in release artifacts.
