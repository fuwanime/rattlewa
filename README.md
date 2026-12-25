rattlewa
========

A WhatsApp Web (multi-device) protocol library written in Rattle, the
Rust-like language with machine-checked proofs.

rattlewa speaks the same protocol as whatsmeow (Go), hypermeow (a whatsmeow
fork), Baileys (TypeScript) and zapo (Go): a WebSocket to
`wss://web.whatsapp.com/ws/chat`, a Noise XX handshake over it, and then
binary XML nodes carrying protobuf messages. This repository is that protocol
stack, module by module, in Rattle's Rust dialect, built on Open Rattle's
stack crates for the cryptography, TLS and WebSockets.

    ┌──────────────────────────────────────────────────────────────────┐
    │ what the next phases add: pairing, Signal, messaging            │
    ├──────────────────────────────────────────────────────────────────┤
    │ client.rs       the session: iq/ack correlation, keepalive,     │
    │                 event queue, the login ClientPayload             │
    │ base64.rs       RFC 4648 and PEM, for the TLS root bundle        │
    │ roots.rs        the system's certificate authorities             │
    ├──────────────────────────────────────────────────────────────────┤
    │ handshake.rs    Noise XX as WhatsApp runs it (client side)       │
    │ certificate.rs  the server's Noise certificate chain             │
    ├──────────────────────────────────────────────────────────────────┤
    │ noise.rs        Noise_XX_25519_AESGCM_SHA256: state + cipher     │
    │ proto.rs        protobuf wire format + HandshakeMessage          │
    ├──────────────────────────────────────────────────────────────────┤
    │ frame.rs        3-byte length frames, plain and Noise-encrypted  │
    │ transport.rs    trait: a channel of binary messages              │
    │ ws_transport.rs wss:// over TLS 1.3 (stack: client/ws/tls/x509)   │
    ├──────────────────────────────────────────────────────────────────┤
    │ binary.rs       WhatsApp's binary XML: Node, encode, decode      │
    │ tokens.rs       the token tables (generated from whatsmeow)      │
    │ jid.rs          WhatsApp identifiers (JID, AD JID)               │
    ├──────────────────────────────────────────────────────────────────┤
    │ store.rs        the device: keys, registration id, store trait   │
    └──────────────────────────────────────────────────────────────────┘

Status
------

The protocol core is written: everything from the WebSocket and the Noise
handshake down to the binary XML codec. **It compiles with the Rattle
compiler and its tests pass: 65 of 65**, built and run on an Instabox sandbox
(4 vCPU, 8 GB, AVX2) with the CI-built compiler artifact at commit
`a43b4aa87c1c0a1c4d4ce4b2f973978d974b2659`:

    compiler  rattle-a43b4aa87c1c0a1c4d4ce4b2f973978d974b2659 (bootstrap.yml artifact,
              sha256 of the zip 8054d3fa...fa0b1ee), its std built by stack/rattle-std.sh
    deps      stack crates at main (0c2948e): crypto, compress, http, http2, ws,
              runtime, tls, x509, server, client, foreign
    result    all 11 stack libraries ok, rattlewa ok, 65/65 tests ok
    example   examples/bot links and runs; a live connection to web.whatsapp.com
              completes the Noise handshake and the server answers the login
              with a 401 (the test device is not paired), as expected

Compiling for the first time took four small fixes to the crate: the
generated `tokens.rt` had been written with stray commas by an off-by-one in
the generator, `Node::attr_jid` was defined twice (the builder is now
`jid_attr`), two error enums needed `#[derive(Debug)]` for
`std::error::Error`, and one format call used `Display` on `client::Error`,
which has only `Debug`. No protocol logic changed. Two test expectations
were corrected against whatsmeow's own behaviour (a JID on the `bot` server
is a bot; the depth test needed more bytes than it had). The Noise handshake
vector — computed separately with Python's `cryptography` and `hashlib` —
matches the Rattle build exactly, and the end-to-end handshake test (client
and stand-in server in two threads) passes.

| Module | State | Notes |
|---|---|---|
| `jid` | compiled, tests pass | parse/format regular and AD JIDs, server/JID constants |
| `tokens` | generated | 236 single-byte tokens, 4 × 256 double-byte tokens, dict version 3 |
| `binary` | compiled, tests pass | Node model, encoder, decoder, nibble/hex packing, zlib `unpack` via `compress` |
| `proto` | compiled, tests pass | wire types 0/1/2/5, `HandshakeMessage` (`ClientHello`, `ServerHello`, `ClientFinish`) |
| `noise` | compiled, tests pass | handshake state machine + transport cipher, checked against a reference vector |
| `certificate` | compiled, tests pass | chain parsing, all structural checks; XEdDSA signatures go through `SignatureVerifier` |
| `frame` | compiled, tests pass | 3-byte frames, connection header once, split/rejoined messages, Noise frames |
| `transport`, `ws_transport` | compiled | `Transport` trait; `wss://` with TLS 1.3 and X.509 checks from the stack |
| `store` | compiled, tests pass | `Device`, `KeyPair`, `PreKey`, `DeviceStore`, `MemoryStore` |
| `handshake` | compiled, tests pass | full client handshake, end-to-end test with an in-memory server thread |
| `client` | compiled, tests pass | session loop over the Noise socket: `ping`, `set_passive`, `ack`, `query`/`iq` by id, event queue, login `ClientPayload` |
| `base64` | compiled, tests pass | RFC 4648 encode/decode, PEM certificate blocks |
| `roots` | compiled, tests pass | the system CA bundle into `client::Roots` (skips certificates `x509` cannot read) |
| `xeddsa` | compiled, tests pass | Ed25519 signatures over Curve25519 keys as libsignal makes them; `XEdDSA` is the real `SignatureVerifier` |

The server's Noise certificate is now checked with the real verifier:
`xeddsa::XEdDSA` against `certificate::WA_CERT_PUB_KEY`, as whatsmeow does.
A live connection to `web.whatsapp.com` completes the handshake with that
check enabled and gets the expected 401 for an unpaired test device.

What is deliberately **not** here yet (see [docs/ROADMAP.md](docs/ROADMAP.md)):
the Signal protocol (X3DH, double ratchet, sender keys), the registration
`ClientPayload` and `DeviceProps`, pairing (the QR flow), message encryption,
media and app state.

A bot over this library is in [`examples/bot/main.rt`](examples/bot/main.rt).
It connects for real (TLS, WebSocket, Noise handshake, login payload, ping,
active iq, ack of `message`/`receipt`, event loop); it cannot pair, and it
cannot read the `<enc>` payload of a message because Signal is not written
yet.

Quick look
----------

```rust
use rattlewa::binary::{self, Node};

let node = Node::new("iq")
    .attr("id", "1")
    .attr("type", "get")
    .children(vec![Node::new("ping")]);
let bytes = binary::encode(&node).unwrap();
assert_eq!(binary::decode(&bytes).unwrap(), node);
```

The Noise handshake is a state machine, and its test vector is the one to
read first:

```rust
use rattlewa::noise::{NoiseHandshake, WA_CONN_HEADER, PROTOCOL_NAME};

let mut h = NoiseHandshake::start(PROTOCOL_NAME.as_bytes(), &WA_CONN_HEADER).unwrap();
h.authenticate(&client_ephemeral_public);
h.mix_shared_secret(&client_ephemeral_secret, &server_ephemeral_public).unwrap();
let encrypted_static = h.decrypt(&server_hello.static_key).unwrap();
// ... and certificate::verify_cert_chain over the decrypted chain, then finish().
```

Building
--------

The build runs on an x86-64 Linux machine with AVX2: the Rattle compiler
needs it, and the compiler's own bootstrap (not needed here) wants 16-32 GiB
and four to six hours. What is needed here is the **prebuilt CI compiler**
and a checkout of the Rattle repository's `stack/`:

1. **Compiler and standard library.** `stack/rattle-compiler.sh` on main does
   exactly this: it asks GitHub for the artifact `rattle-<commit>` left by a
   `bootstrap.yml` run on main, checks its sha256, and builds `std/` from the
   library sources of that same commit with `stack/rattle-std.sh`. It needs
   `gh` with a login (GitHub does not give artifacts to anonymous callers):
   ```
   git clone --depth 1 https://github.com/openrattleorg/rattle
   rattle/stack/rattle-compiler.sh /data/work/compiler-package
   ```
   The pinned commit at the time of writing is `a43b4aa8...`; if the artifact
   has expired, follow the script's message and name a newer good run.
2. **Stack sources.** Use `stack/` from **main**, while `std/` comes from the
   compiler's own commit. The remaining packages (crypto, compress, ws, tls,
   x509, client and their dependencies) are taken from `stack/` as plain
   crates; `scripts/build.sh` reads their order and dependencies from
   `stack/test.sh` and builds the closure of rattlewa's dependencies.
   (With the `a43b4aa` tree, `stack/http` still carries both `head.rs` and
   `head.rt` and `stack/runtime` calls `io::Error::last_os_error`, which that
   compiler's std lacks; both are fixed on main.)
3. **Build, and test:**
   ```
   RATTLE_SRC=/path/to/rattle scripts/build.sh /data/work/compiler-package
   RUN_TESTS=1 RATTLE_SRC=/path/to/rattle scripts/build.sh /data/work/compiler-package
   ```
   `PACKAGE` is what step 1 made (it holds `rattle` and `std/`). `OUT=dir`
   picks where artifacts and logs go (default: a fresh directory under
   `/tmp`). `SKIP_BUILT=1` reuses stack crates already in `OUT/lib` for fast
   iterations. The script runs the same `interface` → `bodies` → `object` →
   `link` steps as `stack/rattle.sh`, all `--unproved`; for the tests it
   builds with `--tests`, links `rattle/bazel/harness/plain.rt` and runs each
   `#[test]` in its own process.

That is exactly how the 45/45 run was made: on an Instabox 4 vCPU / 8 GB
sandbox, `std/` built in about forty seconds and the whole dependency
closure plus rattlewa and its tests in a few minutes.

Layout
------

    src/            the library: one module per file
    scripts/        gen_tokens.py (token tables), build.sh (build with the stack)
    docs/           ARCHITECTURE.md, ROADMAP.md
    Rattle.json     the package manifest (crates and their dependencies)
    rattle.toml     license, description, repository
    LICENSE         MPL-2.0
    NOTICE          what the protocol knowledge and tables come from

Tests
-----

Every module has `#[cfg(test)]` tests: exact encoded bytes for the binary XML,
protobuf vectors, JID parse/format cases, frame splitting and reassembly, the
Noise handshake vector, certificate chain checks, and a handshake that runs a
client and a stand-in server in two threads over an in-memory pipe and ends
with an encrypted ping/pong.

License
-------

MPL-2.0. The protocol details, the token tables and the certificate authority
key follow whatsmeow and hypermeow (MPL-2.0); see [NOTICE](NOTICE).
