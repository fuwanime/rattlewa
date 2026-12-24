# Architecture

rattlewa is layered like the protocol is. Each layer takes bytes or values
from the one below and never reaches past it.

    client (P2)            pairing, reconnect, events, send_message
       │
    handshake              the client's Noise XX run, start to finish
       ├── certificate     CertChain parsing and checks (SignatureVerifier)
       ├── proto           protobuf wire format + HandshakeMessage
       └── noise           NoiseHandshake, NoiseCipher
              │
    frame                  http layer of WA: 3-byte frames, header once
       │                     NoiseFrameSocket = frame + NoiseCipher
    transport              trait: send_binary / recv_binary / close
       │
    ws_transport           wss:// via client + ws + tls + x509 (stack crates)
    ──────────────────────────────────────────────────────────────────────
    binary                 Node, encode, decode (+ zlib unpack via compress)
       ├── tokens          generated token tables
       └── jid             identifiers
    store                  Device, KeyPair, PreKey, DeviceStore

## Data flow

**Connecting.** `WebSocketTransport::whatsapp(roots, timeout)` opens
`wss://web.whatsapp.com/ws/chat`; it is a `Transport`, so it plugs into
`FrameSocket<T>`. `FrameSocket` adds the 3-byte length prefix, and puts the
four-byte connection header `WA\x06\x03` in front of its first frame only.

**Handshake.** `handshake::client_handshake` takes the `FrameSocket`, the
device's Noise key, the encoded `ClientPayload`, the certificate authority
key, a `SignatureVerifier` and the clock. It makes an ephemeral keypair,
sends `ClientHello` as a plain frame, reads `ServerHello`, decrypts the
static key and the certificate chain, calls
`certificate::verify_cert_chain`, sends `ClientFinish` (encrypted static key
and payload), and returns `NoiseFrameSocket<T>` whose cipher is the one
`NoiseHandshake::finish` yields.

**After the handshake.** `NoiseFrameSocket::send(payload)` encrypts with
`NoiseCipher` (AES-256-GCM, nonce = 8 zero bytes + 4-byte big-endian counter,
no additional data) and wraps the ciphertext in a frame. `recv` does the
reverse; a bad tag or a counter at its limit is an error, never a silent
reset. Payloads are binary-XML nodes: `binary::decode` handles the leading
compression flag and zlib, then reads the node.

**Identifiers.** `jid::Jid` is `{ user, server, device, agent, integrator }`,
with parsing and printing that follow whatsmeow's `types/jid.go`, including
the `user.agent:device@server` AD form and the short form that drops zero
parts. JIDs in node attributes are written as JIDs (`JID_PAIR`, `AD_JID`,
`FB_JID`, `INTEROP_JID`), not as their text, because the wire distinguishes
them.

## Design decisions

**Rust dialect, no contracts yet.** Every file is `.rt` with the crate root
marked `#![dialect(Rust)]`, so the code is ordinary Rattle with panic-on-bug
arithmetic and no proof obligations. The proofs are a later phase (see
`ROADMAP.md`): when a module is ready to be proved, its functions move to
plain Rattle one at a time. The dialect keeps the code testable today and
does not close the door on proving it.

**Crypto from the stack, not reimplemented.** SHA-256, HMAC, HKDF,
AES-256-GCM, X25519, constant-time compare and OS random come from Open
Rattle's `crypto` crate (its SHA-256, SHA-512, HMAC, HKDF and ChaCha20 are
proved; the rest is tested against RFC vectors and part of Wycheproof). The
zlib stream WhatsApp may put behind the compression flag comes from
`compress`. Writing our own would add risk and delay proofs, not remove them.

**No panics on input.** Parsers return `Result` values with small error enums
(`DecodeError`, `WireError`, `CertError`, `HandshakeError`, `FrameError`,
`NoiseError`, `EncodeError`, `JidError`). Limits are explicit: 64 levels of
node nesting, 16 MiB frames, 64 MiB of decompressed payload, at most ten bytes
of varint, 32-bit frame counters that refuse to wrap instead of reusing a
nonce.

**Errors name the layer.** `HandshakeError` wraps `FrameError`, `WireError`,
`NoiseError` and `CertError` so a caller can tell a forged certificate from a
dropped connection; `Display` gives the same words in logs.

**Bytes in, values out.** `proto::Reader` borrows its input; the binary
decoder borrows its slice; nothing in the protocol core allocates more than
the values it returns (plus one `Vec` copy where the decoder owns a body).
The binary decoder reads length fields only after checking them against the
bytes actually present, so a hostile length cannot force a large allocation
in the codec itself (the frame layer bounds what reaches it).

**Close to whatsmeow's structure.** Module and function names follow Go's
(`actual_agent`, `to_non_ad`, `signal_address_user`, `broadcast server` JID
constants, `write_jid`, `read_ad_jid`), which makes the two codebases
diffable. Differences are deliberate and listed where they occur: attribute
order is kept, bad input is an error, non-UTF-8 text is refused, and messages
are validated rather than panicked on.

## The Noise details that bite

- The protocol name is padded to 32 bytes with four zeros and is used as the
  first hash *as is*; shorter names would be SHA-256'd.
- `Start` also authenticates the four-byte header `WA\x06\x03` into the hash.
- The nonce is **not** the Noise spec's (4 zero bytes + 8-byte little-endian
  counter): WhatsApp uses 8 zero bytes + 4-byte big-endian counter. Both the
  handshake AEAD and the transport AEAD use it.
- After every `mix_into_key`, the payload counter resets to 0 and the read
  key becomes the next AEAD key; the write key becomes the new salt.
- The final transport keys are `HKDF-Expand(HKDF-Extract(salt, ∅), ∅, 64)`:
  first 32 bytes = initiator→responder, second 32 = responder→initiator.
- A failed `decrypt` still spends its counter, as in whatsmeow: the peer has
  moved on regardless.

## The certificate check

The server's encrypted payload is a `CertChain`: `leaf` and `intermediate`
`NoiseCertificate`s, each `details` bytes plus a 64-byte XEdDSA signature.
`verify_cert_chain` checks, in whatsmeow's order:

1. both signatures are 64 bytes;
2. the intermediate's signature verifies under `WA_CERT_PUB_KEY`;
3. the intermediate's `issuerSerial` is 0 and its key is 32 bytes;
4. the leaf's signature verifies under the intermediate's key;
5. the intermediate's validity window contains `now`;
6. the leaf's `issuerSerial` equals the intermediate's `serial`;
7. the leaf's key equals the server's static key that Noise decrypted;
8. the leaf's validity window contains `now`.

Steps 2 and 4 are the `SignatureVerifier` trait. The real XEdDSA verifier is
the first task of the Signal phase; until then `RejectAll` makes the handshake
stop at step 2. That is intentional: an implementation that skipped signature
checks would accept anyone who knows the server's static key copied from a
certificate.

## Testing

All tests below run under the Rattle compiler and pass (45 of 45 in the
build recorded in the README).

- **Vectors computed elsewhere.** The Noise handshake vector in `noise.rs` was
  computed with Python's `cryptography` (X25519, AESGCM) and `hashlib`
  (HMAC-based HKDF), following the same sequence of operations; the zlib bytes
  in `binary.rs` come from `zlib.compress(b"hello")`.
- **Exact bytes.** `binary.rs` checks the exact encoding of a small node,
  the token bytes for `"message"`, and that packed strings round-trip.
- **Round trips.** binary nodes (attributes, JIDs, children, 300 bytes of
  content), protobuf messages, frames split across messages.
- **Refusals.** truncated frames, oversized frames, unknown tokens, deep
  nesting, bad protobuf, short signatures, mismatched certificate keys,
  expired certificates, wrong issuer serials, tampered Noise frames, a
  rejecting verifier.
- **End to end.** `handshake.rs` runs a client and a stand-in server in two
  threads over an in-memory pipe: a real `ClientHello`/`ServerHello`/
  `ClientFinish` exchange, certificate verification with an accepting (test
  only) verifier, then an encrypted ping/pong through `NoiseFrameSocket`.

## Open security notes

- `crypto` is tested but not proved (except the named modules), and no
  machine checks constant-time behaviour; rattlewa adds no timing claims and
  does not wipe secrets from memory.
- Until the XEdDSA verifier exists, the handshake authenticates the server
  only as far as "it decrypted the certificate" — not cryptographically.
- The `ClientPayload` and pairing flow (P2) are where replay and downgrade
  considerations for login live; they are not implemented yet.
