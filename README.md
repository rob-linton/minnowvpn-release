# MinnowVPN

*System design and thought experiment · Rob Linton*

## Introduction

MinnowVPN is a lean WireGuard implementation and a proposed path to FIPS 140-3. It is a thought experiment that explores one question: *how small can a complete, interoperable WireGuard client be, and does that smallness make a FIPS-approved WireGuard tractable?*

WireGuard has become the default modern VPN protocol because it is small, fast and easy to reason about. It is also, by design, unusable in regulated environments. Every one of its cryptographic primitives (Curve25519, ChaCha20-Poly1305, BLAKE2s) sits outside the FIPS 140-3 approved set. Organisations bound by FedRAMP, CMMC or government procurement rules therefore fall back to IPsec or TLS VPNs, which are larger, older and harder to configure correctly.

This is a research and reference codebase, not a production VPN. It has not been audited, and nothing here is FIPS 140-3 validated.

## Design summary

MinnowVPN is an experiment in closing that gap. It has two parts.

- **A lean, from-scratch WireGuard implementation in Rust.** It has a deliberately narrow cryptographic boundary: about 800 lines across four files. It interoperates with the official WireGuard implementations and is checked against Cloudflare's boringtun.
- **A complete management platform around it.** Enrolment, SSO, key rotation, an admin console and desktop clients test whether the idea holds up as a real product rather than a protocol demonstration.

The architecture is shaped around one goal: **a FIPS-approved variant of the WireGuard protocol**, with classical FIPS cryptography and an optional post-quantum layer, built on a CMVP-validated cryptographic module. This document describes the system as built and then [sets out that upgrade](#the-goal-a-fips-upgrade-to-wireguard).

| Plane | Component | Language | Approx. size |
|---|---|---|---|
| Data | [minnowvpn-service](minnowvpn-service/): protocol, crypto, tunnel, client and server loops | Rust | ~5,900 lines |
| Control | `minnowvpn-service` daemon mode: local REST API, SSE, persistence | Rust | ~4,200 lines |
| Management | [minnowvpn_server](minnowvpn_server/): REST API, enrolment, SSO, audit | Dart | ~17,600 lines |
| Management | [minnowvpn_console](minnowvpn_console/): admin web console | Flutter | ~12,000 lines |
| Endpoint UI | [minnowvpn_client](minnowvpn_client/): desktop client | Flutter | ~9,000 lines |

## Index

1. [Motivation](#motivation)
2. [Design principles](#design-principles)
3. [System architecture](#system-architecture)
4. [The data plane](#the-data-plane)
5. [The control plane](#the-control-plane)
6. [The management plane](#the-management-plane)
7. [Trust boundaries](#trust-boundaries)
8. [The goal: a FIPS upgrade to WireGuard](#the-goal-a-fips-upgrade-to-wireguard)
9. [Known limitations](#known-limitations)
10. [Repository map and building](#repository-map-and-building)
11. [Verification and deployment boundaries](#verification-and-deployment-boundaries)
12. [References](#references)
13. [History and licensing](#history-and-licensing)

## Motivation

### The thought experiment

WireGuard's reference implementation is famously small: roughly 4,000 lines in the Linux kernel. Userspace implementations tend to grow well beyond that once they add cross-platform TUN handling, routing, service management and a UI. MinnowVPN asks what a *complete* userspace implementation looks like when smallness is the primary constraint:

- Client and server roles in one binary.
- Cross-platform TUN and route management (macOS, Linux, Windows).
- A service mode a GUI can drive.
- Enough management to enrol real users and devices.

The second question follows from the first. If the cryptography is isolated behind a small, explicit boundary, how much of the system actually has to change to replace it?

### Why WireGuard is not FIPS-compliant

FIPS 140-3 requires that security functions use **approved algorithms**, implemented inside a **validated cryptographic module**. WireGuard fails the first test before the second is even considered:

| WireGuard primitive | Role | FIPS 140-3 status |
|---|---|---|
| X25519 (Curve25519 ECDH) | Static and ephemeral key agreement | Not approved as a standalone key-establishment scheme (as of 2026); acceptable only as the classical half of an approved hybrid |
| ChaCha20-Poly1305 | Transport and handshake AEAD | Not approved |
| XChaCha20-Poly1305 | Cookie encryption | Not approved |
| BLAKE2s | Hash, MAC1/MAC2 keyed MAC | Not approved |
| HMAC-BLAKE2s (HKDF-style) | Key derivation | Not approved (the HMAC construction is approved; the hash is not) |

WireGuard's crypto agility is deliberately zero: it has no cipher negotiation and no versioned suites. That is a strength for security, because it removes downgrade attacks. It also means a compliant WireGuard cannot be a configuration option. It has to be a **new protocol variant** with its own construction identifier, which is what [the FIPS upgrade](#the-goal-a-fips-upgrade-to-wireguard) proposes.

## Design principles

1. **Small over clever.** Prefer a single readable event loop to a high-throughput pipeline. Every line in the data plane should be reviewable by one person in a sitting.
2. **An explicit cryptographic boundary.** All primitives live in `crypto/` and are reached through free functions with fixed-size arrays. Nothing outside `crypto/` touches a cipher, hash or curve directly.
3. **Interoperability first.** The classic suite must interoperate with the official WireGuard implementations, and every KDF and MAC must be checked against known test vectors. A FIPS variant is only credible if the classic variant is demonstrably correct.
4. **Separate the planes.** The data plane (packets), control plane (local service API) and management plane (users, devices, policy) are separate processes with separate trust assumptions. The management plane never sees a client's private key when client-side key generation is in use.
5. **Userspace, not kernel.** Userspace trades throughput for portability, a simpler build, and the ability to link a validated cryptographic module. That last point is decisive for FIPS.

## System architecture

MinnowVPN is organised into three planes:

```mermaid
flowchart TB
    subgraph MP["Management plane"]
        Console["Admin console<br/>(Flutter web)"]
        API["REST API server<br/>(Dart / Shelf)"]
        PG[("PostgreSQL<br/>clients, users, keys, audit")]
        RD[("Redis<br/>pub/sub, presence, rate limits")]
        IdP["SSO providers<br/>(Entra ID, Okta, Google)"]
        Console -- "HTTPS + WebSocket" --> API
        API --> PG
        API --> RD
        API -- "OIDC / device code" --> IdP
    end

    subgraph EP["Endpoint (user device)"]
        App["Desktop client<br/>(Flutter: macOS, Windows, Linux)"]
        DaemonC["minnowvpn-service<br/>(Rust daemon, client role)"]
        App -- "Local REST + SSE<br/>127.0.0.1, bearer token" --> DaemonC
    end

    subgraph GW["Gateway"]
        DaemonS["minnowvpn-service<br/>(Rust daemon, server role)"]
    end

    App -- "Enrolment, config, heartbeat (HTTPS)" --> API
    API -- "Peer add/remove<br/>(local REST)" --> DaemonS
    DaemonC <== "WireGuard (UDP)" ==> DaemonS
    Stock["Stock WireGuard clients"] <== "WireGuard (UDP)" ==> DaemonS
```

Thick arrows are WireGuard tunnels and the only path for user traffic. Every other arrow is management or local control, and a failure there leaves established tunnels running. [minnowvpn-service](minnowvpn-service/) is the only component that handles tunnel packets. It runs on both ends, as a client on the user's device and as a server at the gateway.

## The data plane

### Module layout

| Module | Lines | Responsibility |
|---|---|---|
| `crypto/` | 784 | X25519, ChaCha20-Poly1305 / XChaCha20-Poly1305, BLAKE2s hash/MAC/HMAC/KDF, Noise state machine |
| `protocol/` | 2,196 | Wire formats, IKpsk2 handshake, transport, replay window, sessions and peers, cookies |
| `tunnel/` | 1,111 | TUN device (utun / `/dev/net/tun` / Wintun), route management, crash-safe route journal |
| `client.rs`, `server.rs` | 1,380 | Initiator and responder event loops |
| `config/` | 416 | Parser for standard WireGuard `.conf` files |
| `daemon/` | 4,190 | Service mode ([the control plane](#the-control-plane)) |

The crypto boundary is roughly 7% of the daemon. The protocol layer depends on it only through functions such as `aead::encrypt`, `blake2s::kdf2` and `x25519::dh`. That is what makes the upgrade in [the FIPS upgrade](#the-goal-a-fips-upgrade-to-wireguard) a bounded change rather than a rewrite.

### Cryptographic layer

The classic suite is WireGuard's `Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`, built on audited RustCrypto and dalek crates:

| Function | Implementation | Notes |
|---|---|---|
| `x25519::dh` | `x25519-dalek` 2.x | Static and ephemeral ECDH |
| `aead::encrypt/decrypt` | `chacha20poly1305` | 96-bit nonce = 32 zero bits ‖ 64-bit little-endian counter |
| `aead::xencrypt/xdecrypt` | `chacha20poly1305` (XChaCha) | 192-bit random nonce, used for cookie replies |
| `blake2s::hash` | `blake2` | 32-byte BLAKE2s-256 |
| `blake2s::mac` | `blake2` (keyed BLAKE2s-128) | MAC1 and MAC2 |
| `blake2s::hmac`, `kdf1/2/3` | `hmac::SimpleHmac<Blake2s256>` | RFC 2104 HMAC over BLAKE2s, **not** BLAKE2s keyed mode |

That last row is the subtlest interoperability detail in WireGuard. The KDF chain uses HMAC-BLAKE2s (RFC 2104) with a 64-byte block, not BLAKE2s's native keyed mode. Getting it wrong produces handshakes that look correct and silently fail against every other implementation.

`noise.rs` implements the Noise symmetric state (`MixHash`, `MixKey`, `MixKeyAndHash`, `EncryptAndHash`, `DecryptAndHash`). It initialises the chain from the construction string and the identifier `WireGuard v1 zx2c4 Jason@zx2c4.com`.

### Protocol

**Messages.** The four WireGuard message types are implemented as fixed-size structures with explicit serialisation:

| Type | Message | Size (bytes) |
|---|---|---|
| 1 | Handshake initiation | 148 |
| 2 | Handshake response | 92 |
| 3 | Cookie reply | 64 |
| 4 | Transport data | 16-byte header + ciphertext + 16-byte tag |

**Handshake (Noise IKpsk2).** The initiator already knows the responder's static key ("K"). It transmits its own static key encrypted ("I"). An optional pre-shared key is mixed in after the second message ("psk2"):

```mermaid
sequenceDiagram
    participant I as Initiator (client)
    participant R as Responder (server)
    Note over I: ck, h ← HASH(construction), HASH(h ‖ identifier ‖ S_r)
    I->>R: Initiation: sender_idx, E_i, AEAD(S_i), AEAD(TAI64N), MAC1, MAC2
    Note over R: verify MAC1 (before any DH)<br/>DH(E_i, S_r), DH(S_i, S_r)<br/>decrypt initiator static and timestamp
    R->>I: Response: sender_idx, receiver_idx, E_r, AEAD(empty), MAC1, MAC2
    Note over I,R: DH(E_i, E_r), DH(S_i, E_r), MixKeyAndHash(PSK)<br/>(T_send, T_recv) ← KDF2(ck, ∅)
    I->>R: First transport packet (confirms the session)
    R-->>I: Transport data
```

**Transport.** Each transport packet is encrypted with the session key and a 64-bit counter nonce. A received packet is authenticated and decrypted first. Only then is it checked against, and recorded in, a **128-packet sliding replay window**, so forged packets cannot advance the window. A session refuses to send after `2^64 − 8192` messages.

**Timers.** These are WireGuard's protocol constants, checked by a 10-second tick in each event loop:

| Constant | Value | Effect |
|---|---|---|
| `REKEY_AFTER_TIME` | 120 s | Initiate a new handshake; the old session stays valid meanwhile |
| `REJECT_AFTER_TIME` | 180 s | Stop accepting packets under an old session |
| `REKEY_TIMEOUT` | 5 s | Abandon a handshake attempt and retry |
| `PersistentKeepalive` | per config | Active keepalive for NAT traversal |

**DoS resistance.** The responder verifies MAC1 (keyed by its own public key) before performing any DH operation, so unauthenticated initiations cost only a hash. As an initiator, the daemon handles cookie replies: it decrypts the cookie (XChaCha20-Poly1305), holds it for 120 seconds and adds MAC2 to later initiations. The responder does not yet issue cookies under load ([known limitations](#known-limitations)).

### Event loop and concurrency

Each tunnel runs as **one async task** on the tokio runtime. It uses a single `tokio::select!` over four sources: TUN reads, UDP reads, the rekey tick and the keepalive tick.

- **Client role.** Handshake, then a loop of outbound packets (TUN → encrypt → UDP) and inbound packets (UDP → replay check → decrypt → TUN). Connection attempts retry with exponential backoff.
- **Server role.** The same loop plus a `PeerManager` holding per-peer sessions and `AllowedIPs`. When the daemon is running, the peer table sits behind a shared mutex. An `mpsc` channel lets the control plane add and remove peers without restarting the tunnel.

This is a deliberate trade. The loop processes one packet at a time with no segmentation offload or multi-core fan-out, so it will not match kernel WireGuard's throughput. It is, however, simple enough to reason about completely, and the thought experiment values that more.

### Tunnel and routing

The `tunnel/` module wraps `tun-rs` for utun (macOS), `/dev/net/tun` (Linux) and Wintun (Windows). Routing is where most userspace VPN bugs live, so it follows three rules:

1. **Bypass route after the handshake.** A host route to the VPN endpoint goes via the original default gateway, so encrypted traffic never loops back into the tunnel. It is installed only once the handshake succeeds.
2. **A crash-safe route journal.** Every route added is recorded in a state file (`/var/run/minnowvpn_routes.json`, or `%ProgramData%\MinnowVPN\routes.json`). On startup, if the recorded interface no longer exists, exactly those routes are removed. This avoids parsing the system routing table.
3. **Graceful shutdown.** SIGINT and SIGTERM remove all session routes and delete the journal.

### Verification

- **76 unit tests** across crypto, protocol, session, transport and config.
- **Test-vector binaries** (`src/bin/`) check HMAC, KDF, MAC1, AEAD, TAI64N and full initiation construction. The initial chaining key and hash are compared with boringtun's constants. The other programs print values to compare by hand.
- **Interop testing** of the client role against official WireGuard servers.
- **End-to-end tests** (Playwright) for the SSO device-code enrolment flow.

## The control plane

In daemon mode (`minnowvpn --daemon`), the service runs as a privileged system service: a LaunchDaemon, a systemd unit or a Windows Service. The unprivileged desktop app drives it through a local API.

| Aspect | Design |
|---|---|
| Transport | HTTP on `127.0.0.1` by default (by convention, 51820 for the client role and 51821 for the server role). The Docker image listens on every interface, see [known limitations](#known-limitations) |
| Authentication | A 32-byte random bearer token generated at start-up and written to a file readable only by root and the `minnowvpn` group (`0640`), or restricted by ACL on Windows |
| Commands | `connect`, `disconnect`, `status`, `config` (live update with validation and rollback); server role: `server/start`, `server/stop`, `server/peers` (list, add, remove) |
| Events | Server-Sent Events: `status_changed`, `config_updated`, `config_update_failed`, `auto_connect_retry`, `peer_connected`, `peer_disconnected`, `peer_added`, `peer_removed` |
| Persistence | Desired state and config are written before connecting. On boot the daemon reconnects with unbounded backoff (2 s → 5 s → 10 s → 30 s → 60 s, then every 60 s) until it connects or the user disconnects |

Using file-permission-gated tokens means local authorisation reuses the operating system's own access control. It does not invent a new credential store.

## The management plane

The management plane turns a protocol implementation into something an organisation could deploy. It never sits in the packet path.

### Server

`minnowvpn_server` is a Dart (Shelf) REST service backed by PostgreSQL and Redis.

- **Device enrolment** by one-time enrolment code (24-hour expiry, rate-limited redemption), deep link (`minnowvpn://enroll?...`), username and password, or SSO device-code flow (Entra ID, Okta, Google Workspace; RS256 tokens verified against cached JWKS).
- **Client-side key generation.** The desktop client generates its X25519 key pair locally and sends only the public key. The server returns a config without a `PrivateKey` line, and the client inserts its own key. Server-side generation remains available for unmanaged or legacy clients. Those private keys are encrypted at rest with AES-256-GCM.
- **Key lifecycle.** Key rotation (`/enrollment/rotate-key`), optional key expiry, and automatic recovery if a client's keystore is reset.
- **Device identity.** The first heartbeat locks a device record to a hostname. Mismatches are rejected, audited and surfaced as security alerts.
- **Gateway sync.** Enrolled, enabled and disabled devices are pushed to the gateway daemon's peer table through its local API on a best-effort basis.
- **Operations.** Audit, error and connection logs, SMTP notifications, feature flags, and a WebSocket feed (backed by Redis pub/sub) for the live dashboard.

### Admin console and desktop client

- **Console** (Flutter web): dashboard, client and user management, enrolment codes, logs, SSO and feature configuration.
- **Desktop client** (Flutter: macOS, Windows, Linux): system tray, login and SSO, credential storage in the platform keystore (Keychain, Credential Manager, libsecret), config and binary update checks, in-app uninstall.

### Deployment

A Docker Compose stack runs the API, console, gateway daemon (host network), PostgreSQL, Redis, a Caddy reverse proxy with automatic TLS, fail2ban, and an optional Prometheus and Grafana profile. Native installers produce a universal macOS PKG, `.deb` and `.rpm` packages (amd64 and arm64), and a Windows installer.

## Trust boundaries

| Boundary | Protection | Residual assumption |
|---|---|---|
| Network ↔ gateway | WireGuard: mutual static-key authentication, forward secrecy, transport replay window, MAC1 check before DH | Static keys are kept secret on endpoints; handshake replay and cookie gaps in [known limitations](#known-limitations) |
| Desktop app ↔ daemon | Loopback only, with a bearer token gated by OS file permissions or ACL | Local administrators are trusted |
| Client ↔ management API | HTTPS, JWT sessions with refresh rotation and revocation list, rate limiting, hostname locking | TLS terminates at a trusted reverse proxy |
| Management API ↔ gateway daemon | Local API with a separate token file | API server and gateway share a host or trusted network |
| Data at rest | AES-256-GCM for server-held private keys and SMTP credentials; bcrypt for passwords | The database encryption key is provisioned securely |
| Update channel | SHA-256 integrity; Ed25519 signature framework | Signature verification is incomplete (see [known limitations](#known-limitations)) |

## The goal: a FIPS upgrade to WireGuard

Everything above is shaped around one end state: **a WireGuard-derived protocol whose every security function is FIPS-approved and executed inside a CMVP-validated module**. It should keep WireGuard's structure, state machine, timers and simplicity.

### Primitive substitution

| WireGuard (classic) | FIPS suite (proposed) | Standard |
|---|---|---|
| X25519 | ECDH on **P-256** (or P-384 for CNSA 2.0), optionally hybrid with **ML-KEM** | SP 800-56A Rev 3; FIPS 203 |
| ChaCha20-Poly1305 | **AES-256-GCM**, same 96-bit counter nonce layout | SP 800-38D |
| XChaCha20-Poly1305 (cookie) | **AES-256-GCM** with a random 96-bit nonce (very low invocation count per key) | SP 800-38D |
| BLAKE2s-256 hash | **SHA-256** (SHA-384 for CNSA 2.0) | FIPS 180-4 |
| HMAC-BLAKE2s KDF chain | **HKDF-SHA-256** (extract and expand, same KDF1/2/3 shape) | SP 800-56C Rev 2 |
| Keyed BLAKE2s-128 (MAC1/MAC2) | **HMAC-SHA-256 truncated to 128 bits** | FIPS 198-1; SP 800-107 |
| OS RNG | **The module's DRBG** | SP 800-90A |
| TAI64N, counters, replay window, timers | Unchanged | Not cryptographic primitives |

The result is a Noise-style construction, `IKpsk2_P256_AESGCM_SHA256`. Noise itself defines only 25519 and 448 as DH functions, so this is a named profile rather than a standard Noise protocol name. It gets a distinct construction string and identifier, so classic and FIPS transcripts are cryptographically separated.

### Post-quantum layer

The `psk2` slot in IKpsk2 is the natural place for post-quantum key material. This follows the approach Rosenpass takes for WireGuard:

- A separate ML-KEM-768 exchange (ML-KEM-1024 for CNSA 2.0) derives a fresh 32-byte PSK every rekey interval. It is fed into `MixKeyAndHash`.
- The main handshake stays small. ML-KEM-768 encapsulation keys (1,184 bytes) and ciphertexts (1,088 bytes) would push an in-handshake hybrid beyond safe single-datagram sizes.
- An attacker must break **both** ECDH (classical) and ML-KEM (post-quantum) to recover session keys. This is the hybrid property the FIPS guidance recognises.

### Wire and protocol impact

- **Sizes.** Compressed P-256 points are 33 bytes rather than 32, so the initiation grows from 148 to about 150 bytes and the response from 92 to about 93. This is well within every MTU.
- **Message types.** The FIPS suite uses distinct message type values, so classic peers drop FIPS packets cleanly instead of mis-parsing them.
- **No negotiation.** The suite is fixed per interface by configuration (for example `CryptoSuite = fips-p256`), exactly as WireGuard fixes its own. There is no in-band negotiation and therefore no downgrade path.
- **Naming.** A FIPS variant is not interoperable with WireGuard and should not be presented as "WireGuard". WireGuard is a registered trademark of Jason A. Donenfeld.

### The validated module

Approved algorithms are not enough. FIPS 140-3 requires them to run inside a validated module operating in its approved mode. The proposed module boundary:

- **Linux gateways and clients:** `aws-lc-rs` built with its `fips` feature, backed by AWS-LC FIPS (a CMVP-validated FIPS 140-3 module; check the current certificate before relying on it). It supplies ECDH P-256/P-384, AES-GCM, SHA-2, HMAC, HKDF and a DRBG. Recent releases add ML-KEM.
- **macOS and Windows clients:** the FIPS `aws-lc-rs` build primarily targets Linux. Desktop endpoints would bind to the platform's validated modules instead: Apple corecrypto (through CryptoKit) and Windows CNG. Both expose the classical suite above.
- **Build hygiene:** the FIPS build must contain **no** RustCrypto or dalek primitives. `cargo tree` checks in CI should fail the build if `chacha20poly1305`, `blake2` or `x25519-dalek` appear in the dependency graph.
- **Module obligations:** power-on self-tests, an approved-mode indicator, and zeroisation of keys and other critical security parameters. The daemon needs explicit zeroisation of session and static keys anyway ([known limitations](#known-limitations)).

### Why the lean design matters

The bet behind the thought experiment is that a small codebase makes this upgrade bounded:

| Layer | Change for the FIPS suite |
|---|---|
| `crypto/` (784 lines) | A `CryptoSuite` trait with `Classic` and `Fips` implementations behind the existing function signatures |
| `protocol/messages.rs`, `handshake.rs`, `cookie.rs` | Parameterise key and point sizes and message type values by suite |
| `protocol/transport.rs`, `session.rs` | None. The nonce layout, replay window and timers carry over |
| `tunnel/`, `client.rs`, `server.rs`, `daemon/` | None beyond plumbing the configured suite |
| Management plane | P-256 key generation in the client and server, a suite field per device, approved password hashing (PBKDF2) or SSO-only authentication, ECDSA or ML-DSA update signing, and a validated TLS provider |

Well under a quarter of the daemon is expected to change, and the packet path, routing and service layers stay untouched.

### What the FIPS suite gives up

- **Interoperability** with stock WireGuard clients, mobile apps and kernel implementations. Gateways would run both suites on separate interfaces during any transition.
- **Performance on CPUs without AES acceleration.** ChaCha20 exists precisely because AES is slow without hardware support. Modern x86 and ARMv8 servers and desktops have that support.
- **Simplicity at the edges.** Platform-specific module bindings add code that the classic suite does not need.

### Roadmap

1. **Harden the classic suite.** Close the gaps in [known limitations](#known-limitations): handshake timestamp replay checks, responder cookies, zeroisation, constant-time MAC comparison, rejection of all-zero DH output, and IPv6 in the data path.
2. **Introduce the `CryptoSuite` abstraction** with no behaviour change, proven by the existing test vectors and interop tests.
3. **Add the `fips-p256` suite on `aws-lc-rs` (FIPS)** for Linux, with self-generated test vectors and a dependency-graph gate in CI.
4. **Add the ML-KEM PSK layer,** then a CNSA 2.0 profile (P-384, AES-256-GCM, SHA-384, ML-KEM-1024).
5. **Add desktop bindings** to corecrypto and CNG, plus FIPS-aligned management plane changes.
6. **Independent review** of the construction before any claim of suitability for regulated use.

## Known limitations

This is a thought experiment, and these are the known gaps in the current implementation:

- **Handshake timestamps are not checked.** The responder decrypts the TAI64N timestamp but does not reject replayed or older initiations, as WireGuard requires.
- **The responder does not issue cookie replies under load.** MAC1 is enforced, but MAC2/cookie rate limiting is initiator-side only.
- **No passive keepalive.** Only `PersistentKeepalive` is implemented; the 10-second passive keepalive is not.
- **IPv4-only forwarding** in the server data path. IPv6 packets are not routed to peers.
- **`DNS =` is parsed but not applied** to the operating system resolver.
- **MAC1 verification uses ordinary equality** rather than a constant-time comparison.
- **No explicit zeroisation** of static, ephemeral or session keys.
- **All-zero DH outputs are not rejected** (WireGuard requires this check for low-order points).
- **AllowedIPs lookup is a linear scan**, which is fine for hundreds of peers but not for tens of thousands.
- **Single-task packet loop** with no GSO/GRO or multi-core fan-out.
- **Update signatures are optional.** The desktop client verifies Ed25519 signatures on updates, but only when a public key was supplied at build time. Without one it accepts any update that matches its checksum. Planned: refuse unsigned updates in release builds.
- **The daemon API is reachable beyond loopback in the Docker stack.** The API server runs in another container, so the image binds to `0.0.0.0` on the host network and relies on its bearer token. Block TCP 51821 at the firewall. Planned: bind to the Docker bridge address only.
- **Known-answer tests.** The unit tests for the KDFs and MACs check lengths and consistency. Planned: assert against published vectors, which the FIPS variant will need anyway.
- **The Windows daemon does not answer the service control manager yet.** The installer registers it as a service, but the service entry point is still to be written.
- **SCIM provisioning** has its database tables and nothing else. Planned: the provisioning endpoints.

## Repository map and building

```
minnowvpn/
├── minnowvpn-service/   Rust daemon: data plane and control plane
├── minnowvpn_server/    Dart REST API: management plane
├── minnowvpn_console/   Flutter web admin console
├── minnowvpn_client/    Flutter desktop client (macOS, Windows, Linux)
├── installer/           macOS PKG, Linux deb/rpm, Windows, Docker Compose stack
├── scripts/             Unified version bump and release build
├── tests/e2e/           Playwright end-to-end tests
└── docs/                Development history
```

```bash
# Daemon
cd minnowvpn-service && cargo build --release && cargo test
sudo ./target/release/minnowvpn -c client.conf            # client role (peer has Endpoint)
sudo ./target/release/minnowvpn -c server.conf --server   # server role
sudo ./target/release/minnowvpn --daemon                  # service mode for the desktop client

# Management server (requires PostgreSQL and Redis; see installer/docker for a full stack)
cd minnowvpn_server && dart pub get && dart run bin/server.dart

# Console and desktop client
cd minnowvpn_console && flutter run -d chrome --dart-define=API_URL=http://localhost:8080/api/v1
cd minnowvpn_client && flutter run -d macos   # or linux, windows
```

Toolchain: Rust (stable), Dart 3, Flutter 3, PostgreSQL 14+, Redis 6+. Platform installers and the Docker deployment are documented in [`installer/`](installer/README.md).

## Verification and deployment boundaries

| Component | Checks performed | Outside those checks |
| --- | --- | --- |
| [Daemon](minnowvpn-service/) | 76 unit tests across cryptography, handshake, session, transport and configuration, run by the [test workflow](.github/workflows/ci.yml). [Verification programs](minnowvpn-service/src/bin/) print intermediate values to compare with boringtun | Throughput, fuzzing, independent cryptographic review and the gaps in [known limitations](#known-limitations) |
| [Management server](minnowvpn_server/) | Static analysis | Automated tests of the API, identity providers and database upgrades |
| [Console](minnowvpn_console/) and [desktop client](minnowvpn_client/) | Static analysis | Widget and interaction tests. The test files are placeholders |
| [Device-code enrolment](tests/e2e/) | A Playwright specification that needs your own Entra ID tenant | Other identity providers |

Nothing here is FIPS 140-3 validated. Read the [security notes](SECURITY.md) before running the daemon, which needs root privileges and changes the routing table.

## References

- J. A. Donenfeld, *WireGuard: Next Generation Kernel Network Tunnel*, NDSS 2017.
- T. Perrin, *The Noise Protocol Framework*, revision 34.
- A. Hülsing, K.-C. Ning, P. Schwabe, F. Weber, P. R. Zimmermann, *Post-quantum WireGuard*, IEEE S&P 2021.
- Rosenpass: post-quantum key exchange for WireGuard's PSK slot.
- NIST FIPS 140-3, *Security Requirements for Cryptographic Modules*.
- NIST SP 800-56A Rev 3 (ECDH) · SP 800-56C Rev 2 (key derivation) · SP 800-38D (GCM) · SP 800-90A (DRBG) · SP 800-107 (truncated HMAC).
- NIST FIPS 180-4 (SHA-2) · FIPS 198-1 (HMAC) · FIPS 203 (ML-KEM).
- NSA, *Commercial National Security Algorithm Suite 2.0*.
- Cloudflare boringtun: reference userspace WireGuard used for cross-verification.
- AWS-LC and `aws-lc-rs`: FIPS 140-3 validated cryptographic module and Rust bindings.

---

## History and licensing

The project began on 28 January 2026 under the working title SecureGuard. A functional client, server mode, the management server, the console and the desktop client all followed the next day, and it became MinnowVPN on 2 February. The [development history](docs/history.md) covers 191 imported commits with their original dates, including those of the daemon, which had a repository of its own for a time. It also explains what was removed for publication.

First-party code by Rob Linton is covered by the [MIT licence](LICENSE). The [third-party notices](THIRD_PARTY.md) cover dependencies, templates and the material used for cross-checking.

WireGuard is a registered trademark of Jason A. Donenfeld. MinnowVPN is an independent implementation and is not affiliated with or endorsed by the WireGuard project.
