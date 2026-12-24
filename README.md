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
    │ what the next phases add: client, pairing, Signal, messaging     │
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
handshake down to the binary XML codec. **Nothing has been compiled yet.**
The Rattle compiler needs an x86-64 machine with AVX2, 16 GiB of memory and
about six hours for the first bootstrap; the machine this was written on has
none of that, so the code is unbuilt and the tests are unrun. Everything the
test suite checks is written to be checkable by hand and by vector, and the
two numerical test vectors (the Noise handshake and zlib unpacking) were
computed independently with Python's `cryptography` and `zlib`.

| Module | State | Notes |
|---|---|---|
| `jid` | written, tests | parse/format regular and AD JIDs, server/JID constants |
| `tokens` | generated | 236 single-byte tokens, 4 × 256 double-byte tokens, dict version 3 |
| `binary` | written, tests | Node model, encoder, decoder, nibble/hex packing, zlib `unpack` via `compress` |
| `proto` | written, tests | wire types 0/1/2/5, `HandshakeMessage` (`ClientHello`, `ServerHello`, `ClientFinish`) |
| `noise` | written, tests | handshake state machine + transport cipher, checked against a reference vector |
| `certificate` | written, tests | chain parsing, all structural checks; XEdDSA signatures go through `SignatureVerifier` |
| `frame` | written, tests | 3-byte frames, connection header once, split/rejoined messages, Noise frames |
| `transport`, `ws_transport` | written | `Transport` trait; `wss://` with TLS 1.3 and X.509 checks from the stack |
| `store` | written, tests | `Device`, `KeyPair`, `PreKey`, `DeviceStore`, `MemoryStore` |
| `handshake` | written, tests | full client handshake, end-to-end test with an in-memory server thread |

What is deliberately **not** here yet (see [docs/ROADMAP.md](docs/ROADMAP.md)):
XEdDSA signing and verification (needed to check the server certificate's
signatures and to sign prekeys), the Signal protocol (X3DH, double ratchet,
sender keys), the `ClientPayload` protobuf, pairing and the client loop, and
everything about messages, media and app state. Until the Signal phase
lands, `certificate::RejectAll` is the only verifier shipped: the handshake
will refuse at the certificate, by design, rather than trust a server it
cannot check.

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

Everything needs the Rattle compiler, which is built from source:

1. Get an x86-64 Linux machine with AVX2, 16 GiB of RAM (32 GiB and 12 cores
   for the four-to-six-hour bootstrap) and about 10 GiB of disk:
   ```
   git clone https://github.com/openrattleorg/rattle
   cd rattle/rattle && rustup target add x86_64-unknown-linux-musl && ./bootstrap.sh
   ```
   The result is `rattle/build/rattle`. (`stack/rattle-compiler.sh` fetches
   the compiler the stack's CI uses and `stack/rattle-std.sh` builds `std/`
   beside it.)
2. This crate uses Open Rattle's stack crates: `crypto` (SHA-2, HMAC, HKDF,
   AES-256-GCM, X25519, OS random), `compress` (zlib), `ws`, `tls`, `x509`
   and `client`. They are part of the Rattle repository (`stack/`), so the
   build script points at a checkout of it:
   ```
   RATTLE_SRC=~/Projects/rattle scripts/build.sh ~/path/to/compiler-package
   ```
   `PACKAGE` is a folder with `rattle` and `std/` in it. The script runs the
   same `interface` → `bodies` → `object` → `link` steps as
   `stack/rattle.sh`, in dependency order, all `--unproved`.
3. To run this crate's tests:
   ```
   RUN_TESTS=1 RATTLE_SRC=~/Projects/rattle scripts/build.sh ~/path/to/compiler-package
   ```
   The script builds the crate with `--tests`, links `bazel/harness/plain.rt`
   and runs each `#[test]` in its own process, as `stack/rattle.sh` does.

The script has not been run either: no compiler was available where this crate
was written. It is a transcription of `stack/rattle.sh`'s proven steps with
this crate's dependency closure. Build logs go to `$OUT/log`.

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
