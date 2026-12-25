# Roadmap

The goal is a WhatsApp Web (multi-device) library in Rattle with whatsmeow's
scope: pair a companion device, send and receive messages, groups, media,
history sync and app state. This file is the order of work and what each step
is checked against.

The phases are ordered so that each one can be tested against something that
already exists: a published vector, a recorded protocol transcript, or the
behaviour of whatsmeow on the same input.

## P0 — the protocol core (this repository)

Done, in the sense that the code and its tests are written:

- `jid`: regular and AD JIDs, parsing and formatting, server constants.
- `tokens` + `binary`: WhatsApp's binary XML (Node, encode, decode, nibble and
  hex packing, token dictionaries, zlib `unpack`).
- `proto`: protobuf wire format and `HandshakeMessage`.
- `noise`: `Noise_XX_25519_AESGCM_SHA256` handshake state and transport cipher,
  with a test vector computed independently with Python's `cryptography`.
- `certificate`: `CertChain` parsing and every check except the signatures.
- `frame`: 3-byte length frames, the connection header, split messages,
  Noise-encrypted frames.
- `transport` + `ws_transport`: the trait and its `wss://` implementation over
  the stack's `client`/`ws`/`tls`/`x509`.
- `store`: the device (keys, registration id, store trait).
- `handshake`: the client side of the Noise handshake, start to finish.

Still to do in P0:

- [x] Build with the Rattle compiler and make every test pass (65/65, on an
      Instabox sandbox; see README for the compiler/std/stack combination).
- [ ] Record one real handshake against `web.whatsapp.com` (with a proxy) and
      replay the server hello in a test, so the parser sees real bytes.
- [ ] Compare `binary::encode` byte-for-byte with whatsmeow on a corpus of
      recorded nodes (encoding is deterministic here, unlike Go's map order).

## P1 — Signal

This is the phase that unlocks pairing, because a `ClientPayload` carries a
signed prekey.

- [x] `xeddsa`: XEdDSA sign and verify over Curve25519 (the libsignal
      variant: SHA-512, edwards25519, `A` from the Montgomery key), with
      `XEdDSA` as the `certificate::SignatureVerifier`; checked against
      libsignal-protocol-go's own signatures and the live WhatsApp server's
      certificate chain.
- [ ] `signal::curve`: Curve25519 key types and the domain-separated 33-byte
      serializations (`0x05` DJB keys, `0x15` key bundles).
- [ ] `signal::messages`: the protobuf messages (`KeyExchangeMessage`,
      `PreKeyBundle`, `SignalMessage`, `PreKeySignalMessage`, `SenderKeyMessage`,
      `SenderKeyDistributionMessage`) — the same hand-written `proto::Reader`
      and `proto::Writer`, one function pair per message.
- [ ] `signal::ratchet`: X3DH session setup and the double ratchet
      (whatsmeow uses libsignal-protocol-go; the reference is the Signal
      protocol spec and libsignal's `Ratchet`/`SessionRecord`).
- [ ] `signal::sender_key`: group sender keys and their distribution messages.
- [ ] Prekey generation and the signed prekey (`Device.signed_pre_key`),
      with the registration payload's `DevicePairingData`.
- [ ] Test vectors: libsignal's own tests, and a round trip against
      libsignal-protocol-go driven through a small harness.

## P2 — pairing and the client

- [ ] `proto::client_payload`: `ClientPayload` (registration and login
      variants), `DeviceProps`, `UserAgent`, `WebInfo`,
      `DevicePairingRegistrationData`. The MD5 build hash of the web version
      is embedded for the default version (with a script to recompute it).
- [ ] `pair`: the QR pairing flow — `pair-device` iq, `ref` nodes, the QR
      string `2@…,3@…,1@…,4@…`, `pair-device-sign`, `pair-success` with the
      account identity, ADV secret key and the server's signed device
      identity; the phone-number pairing code variant.
- [x] `client`: the session loop over the Noise socket — `ping`, the
      `passive`/`active` iq, `ack` for `message`/`receipt`, `query`/`iq`
      correlation by id, the event queue, the login `ClientPayload`
      (`src/client.rt`); the reconnect loop and typed events are still open.
- [x] `login`: `ClientPayload` with username/device, `passive`/`pull`
      (login variant only; the registration variant is Signal's).
- [x] `base64` + `roots`: PEM and the system CA bundle for the TLS side
      (`src/base64.rt`, `src/roots.rt`).
- [x] `examples/bot`: a bot over the library; connects to `web.whatsapp.com`
      for real, gets the server's 401 on an unpaired device.
- [ ] `client`: the rest of the connection loop — reconnect with backoff,
      the server's `ib`/`stream:features` handling, typed event dispatch (as
      in whatsmeow's `types/events`), request timeouts.
- [ ] `store` back ends: SQLite through the stack's `db` crate; sessions,
      prekeys, identities, app-state keys, contacts, chat settings, message
      secrets.
- [ ] `Client::send_message`, `Client::send_presence`, `Client::send_receipt`,
      history sync request, `Client::Download` hooks.

## P3 — messages, media and app state

- [ ] `message`: `waE2E.Message` protobuf subset (text, media, reactions,
      polls, edits, deletes) and the envelope: `<message>` node attributes,
      device fan-out, retry receipts.
- [ ] `mediaconn`: the `media_conn` iq, host switching and the auth token
      cache; encrypted media upload and download (AES-CBC + HMAC-SHA-256,
      `enc` nodes, `mmg.whatsapp.net` URLs, media retry).
- [ ] `appstate`: patches, `LtHash` (the 64-byte value), app-state sync keys
      (`AppStateSyncKey`), `w:sync:app:state` nodes, collection snapshots.
- [ ] `groups`: group metadata queries, participant changes, invite links.
- [ ] `newsletter`: newsletter message send/react/revoke, `mex` queries.
- [ ] `appstate` and `history` tests against recorded payloads.

## P4 — proofs

Rattle's reason to exist is the proof checker. The order to verify is the
order of dependency, bottom up, and each phase's code is in the Rust dialect
so that a function can move to plain Rattle with contracts when its turn
comes:

- [ ] `jid::parse` and `Jid::as_string`: parse(format(j)) ≡ j and the byte
      length bounds; `specs/` in AnTT.
- [ ] `binary`: encode/decode round trip for the node model, bounded list
      sizes, and the decoder's depth and trailing-byte rules; the token
      lookup functions are simple enough for `grind`.
- [ ] `noise`: the state machine as a transition relation over byte lists,
      with HKDF/HMAC/SHA-256 taken from the proved `crypto` modules; the test
      vector becomes a lemma. What cannot be proved here is the security of
      Noise itself; what can is that the implementation computes the spec.
- [ ] `frame`: the length framing refuses short and oversized frames, and a
      stream of messages reassembles exactly; this is the classic "bytes in,
      frames out" parser proof.
- [ ] `certificate`: the check function is a total predicate over parsed
      fields; the signature oracle stays an assumption (it is XEdDSA over
      Curve25519 arithmetic, which can be proved separately).
- [ ] `proto`: varint decode/encode inverse on the bounded range; then the
      handshake message codecs.
- [ ] `signal`: the ratchet's chain-key advancement and message-number
      accounting, after the primitives are verified.
- [ ] Axioms: `crypto` uses `Prim.Axiom.lem`/`ac` where needed; list them in
      the crate and in the README so the trusted base stays visible.

## What the name of this crate means

`rattlewa` = Rattle + WA. The Go libraries keep the `-wa` shape (`whatsmeow`
itself was originally `whatsapp`), so the crate name mirrors what the
ecosystem already calls its libraries.
