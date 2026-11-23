# macOS High Performance Screen Sharing: protocol facts

**Provenance.** Clean-room, facts-only specification written by the "dirty room" half of a clean-room process. It was derived by reading two AGPL-3.0 open-source clients and contains no source code, no code-shaped pseudocode and no copied comments or prose. Byte values, constants, formulas and numeric test vectors are facts about a wire protocol and are restated here in the author's own words and tables.

| Tag | Repository | Commit read | Notes |
|---|---|---|---|
| **P** | https://github.com/jonesy827/pippin (Rust) | `5f3cc89968287342b2ca329aef298e2a88da9abf` | newest client; has byte-level interop vectors in `src/interop_tests.rs` |
| **I** | https://github.com/renegadelink/iShareScreen (Python) | `9ab40d3a3151524f954cff9d6239d891197c1705` | original reverse-engineering; includes `docs/apple_vnc_rfc.md` (tag **D**) and `tools/dissector/` (tag **DS**) |
| **F** | https://github.com/jiong-han/iShareScreen (fork of I) | `e6b8a7ad9c491f7e7f858f08571173b39e2ada1d` | adds a Raspberry Pi profile, H.264 repair and an optional pointer coordinate space; protocol layer (`negotiation.py`, `offers.py`, `rfb.py`, `auth.py`, `srtp.py`, `rtcp.py`) is byte-identical to I |

Date written: 2026-11-22. Where a fact comes from one source only, or the sources disagree, the section says so and cites the file path. "Verified" below means: the author independently recomputed the value (SRTP/SRTCP bytes, record-layer bytes, key unwrap, pointer block, SetDisplayConfiguration bytes) with a separate implementation and matched the published vector exactly. Nothing else in this document was tested against a live Mac.

Source-confidence legend used in tables: **[PI]** both clients agree; **[P]** / **[I]** one client only; **[D]** only the prose document in I (derived from captures and static analysis of the macOS daemons, not exercised by either client); **[D!]** the prose document contradicts both clients' code (see §13).

---

## 0. Conventions

* All multi-byte integers are big-endian unless marked. IEEE-754 values are big-endian.
* "Record" = one unit of the encrypted control channel (§2). "Message" = the plaintext carried in a record (or sent bare during the cleartext prelude).
* Hex strings have no separators unless shown with spaces for readability.
* Message-type byte = first byte of a client-to-server message or of a server-to-client message. Numbers are given in hex.
* "Host" = the Mac (macOS Screen Sharing server on TCP 5900). "Viewer" = the client being specified.
* Encodings in RFB rectangle headers are signed 32-bit; both decimal and hex are shown (the clients use decimal; the prose document uses hex).

---

## 1. Connection and authentication (TCP 5900)

### 1.1 Transport and version exchange

1. Open TCP to host port 5900 (configurable in P; the media ports follow it, §4.1). IPv4 only in both clients: the media transport is IPv4, so a hostname must be resolved to an IPv4 address and the TCP connection must use that same address (I: `proxy/session.py`; P README "Limitations").
2. Host sends the 12 ASCII bytes `RFB 003.889\n` (`52 46 42 20 30 30 33 2e 38 38 39 0a`). Viewer replies with the identical 12 bytes. [PI] P accepts any banner starting `RFB `; I ignores the host banner content.
3. Host sends `u8 count` then `count` security-type bytes. If `count = 0`, a `u32` reason length and reason text follow (P handles this; the connection is then dead). Observed list on macOS: `04 1e 21 24 23` = types 30, 33, 36, 35 [D].
4. Both clients require type **33 (0x21)** and select it by sending the single byte `0x21` as the first byte of the authentication transcript. P aborts when 33 is not offered; I does not check and sends the selector regardless. Types 30, 35, 36 are described in §1.7 from [D] only; neither client implements them.

### 1.2 Optional pre-session probe connection ("warm-up")

Both clients open a first TCP connection, complete the version exchange and read the security-type list, close it, and wait ~1.4 s before opening the real session connection (P `proto/handshake.rs`, I `proxy/protocol/rfb.py`). I attributes this to observed behaviour of Apple's own viewer (two TCP connections) and says it lets the host session survive lock/login transitions. Evidence is observational only. P makes it configurable (default on), so it is believed optional.

### 1.3 Step 1 of type-33 auth: fetch the host RSA public key ("RSA1 init")

Both authentication paths (SRP and legacy) begin identically. Viewer sends 15 bytes (the selector plus the request):

```
21                      security type selection
00 00 00 0a             u32 length of what follows = 10
01 00                   version field (bytes 01 00; both clients write it as a little-endian u16 = 1)
52 53 41 31             "RSA1"
00 00                   authtype = 0 (public-key request)
00 00                   inner length = 0
```

Host replies: `u32 total_len`, then body = `2 bytes` (observed `00 01`) `|| u32 key_len || DER SubjectPublicKeyInfo` of an RSA-2048 key (key_len bytes). [PI]; D describes the same bytes as `u32_le 0x100 || u16 n` (identical on the wire when n < 65536, as it always is). The host key is persistent across reboots [D]; neither client pins or validates it.

### 1.4 SRP path (primary, "SRP-4096-SHA512-PBKDF2")

**Username and ordering.** The username is carried RSA-encrypted in message C1; the password never leaves the client (only the SRP proof does).

#### C1 (viewer to host): identity envelope, always 654 bytes on the wire

```
u32  650                            body length
01 00                               version bytes (little-endian u16 = 1)
"RSA1"
u16  0x0002                         authtype 2 (SRP)
u16  256                            length of the RSA ciphertext
byte[256]  RSA-2048 PKCS#1 v1.5 ciphertext of the identity plaintext
byte[384]  zero padding             (total body = 2+4+2+2+256+384 = 650)
```

Identity plaintext (before RSA): `u32 L` then `L` bytes, where those `L` bytes are `u32 username_len || username (UTF-8) || 00 00 00` (the three zero bytes are an empty `u16` string and an empty `u8` opaque). [PI] Both clients: the RSA PKCS#1 v1.5 encryption uses fresh random padding.

#### S1 (host to viewer): SRP challenge

`u32 total_len` then body (observed total 1165 bytes for a 4096-bit group; the clients treat any body shorter than 1000 bytes as meaning the host declined the SRP path, and retry with the legacy path on a new connection):

| Offset in body | Size | Field | Notes |
|---|---|---|---|
| 0 | 1 | step | observed small value; ignored |
| 1 | 4 | `x` | = payload_len + 4; ignored |
| 5 | 4 | payload_len | ignored by clients |
| 9 | 1 | control byte | must be `00` (both clients require 0) |
| 10 | 2 | length of N | observed `0x0201` = 513 |
| 12 | 513 | N | first byte `00` (sign byte), then the 512-byte modulus |
| 525 | 2 | length of g | `0x0001` |
| 527 | 1 | g | `05` |
| 528 | 1 | salt length | observed 32 |
| 529 | 32 | salt | |
| 561 | 2 | length of B | observed `0x0200` (may be shorter if B has leading zeros; read the length) |
| 563 | 512 | B | server public value |
| 1075 | 8 | iterations | `u64`, PBKDF2 cost, account-specific |
| 1083 | 2 | options length | 80 observed |
| 1085 | 80 | options string | ASCII, see below |

Arithmetic check: 9 + 1 + 2 + 513 + 3 + 33 + 2 + 512 + 8 + 2 + 80 = 1165 (matches the observed total). The two clients parse with fixed offsets (skip 12 bytes, require a 0x00 byte, then take 512 bytes of N), which is equivalent. [PI]; [D] lists N as 512 bytes and omits the sign byte (the grammar `%c %m %m %o %m %q %s` is right, the N length is 513 on the wire).

Options string (verbatim, must be echoed byte-for-byte in C2):
`mda=SHA-512,replay_detection,conf+int=ChaCha20-Poly1305,kdf=SALTED-SHA512-PBKDF2`

The `ChaCha20-Poly1305` token is advertised but the post-auth control channel is **not** AEAD; it is AES-128-CBC (§2). Both clients ignore the token.

Group: N is the 4096-bit MODP safe prime of RFC 5054 (RFC 3526 group 16), g = 5. Both clients use the N bytes received, not a built-in constant. Both cap `iterations` at 1,000,000 and abort above it (observed range 10,000 to 150,000 per I).

#### SRP computation (both clients identical)

Let H = SHA-512, `PAD(v)` = big-endian bytes of v, left-padded with zeros to 512 bytes. `Nb` = the 512 N bytes (without the leading 0x00 byte); `Bb` = B bytes exactly as received.

1. `dk = PBKDF2-HMAC-SHA512(password UTF-8, salt, iterations, dkLen = 128)`
2. `x = ( H( salt || H( ":" || dk ) ) mod N )`. The SRP identity is empty (the colon follows an empty string), which is why the username is only sent in C1.
3. `k = H( Nb || PAD(g) )` as a big integer (PAD(g) is 512 bytes, so g = 5 is hashed as 511 zero bytes plus `05`).
4. Pick `a` random, `a = (random 64 bytes mod (N-1)) + 1`; `A = g^a mod N`; transmit `PAD(A)` (512 bytes).
5. `u = H( PAD(A) || Bb )` as a big integer. Note: `Bb` is the exact transmitted bytes, not re-padded (the clients are identical here; if the host ever sends a B shorter than 512 bytes the padding question is open, see §14).
6. `S = (B - k * g^x) ^ (a + u*x) mod N`. Arithmetic is modulo N with the base reduced into [0, N).
7. `K = H( PAD(S) )` (64 bytes).
8. `M1 = H( (H(Nb) XOR H(PAD(g))) || H("") || salt || PAD(A) || Bb || K )` where `H("")` is the SHA-512 of the empty string (empty identity).
9. Session key for the control channel: `wrapKey = SHA-256(K)[0:16]` (first 16 bytes of the 32-byte digest). [PI]

#### C2 (viewer to host): proof, always 1080 bytes on the wire

```
u32  1076                  body length
01 00  "RSA1"  00 02      same 8-byte intro as C1 (version, tag, authtype 2)
u16  (len(sd) + 4)        sd = the inner payload below
u32  len(sd)
sd
zero padding to a body of 1076 bytes
```

`sd` = `u16 512 || PAD(A) || u8 64 || M1 || u16 optionsLen || options (echoed verbatim) || u8 16 || 16 random bytes`. With the observed 80-byte options string, `len(sd) = 2+512+1+64+2+80+1+16 = 678 = 0x02a6`, so the two length fields read `0x02aa` and `0x000002a6`. [PI]; this equals the capture quoted in [D]. The 16 random bytes ("client random") have no further use in either client.

#### S2 (host to viewer): server proof and result

`u32 m2_len` then `m2_len` bytes. The body starts with the same 9-byte outer header as S1 (step byte, `u32 x = payload_len + 4`, `u32 payload_len`) followed by the inner fields (grammar from [D]: `u8 64 || M2 (64 B) || u8 16 || server random (16 B) || u16 0 || u32 0`; the clients skip the whole body), then `u32 result`. `result = 0` is success; any other value is an authentication failure (P reports it as a credentials failure). Neither client verifies M2. [D] gives `M2 = H( PAD(A) || M1 || K )` [D only]. After success the host proceeds to ClientInit.

### 1.5 Legacy path (also type 33, authtype 1): RSA + AES-ECB credentials

Used by both clients when the host does not take the SRP path (the reply to C1 is shorter than 1000 bytes); the clients do the legacy attempt on a **fresh TCP connection**. [PI]; absent from [D].

After the RSA1 init (§1.3) the viewer sends:

```
u32  body length
01 00  "RSA1"  00 01            version, tag, authtype 1
byte[128]  AES-128-ECB( aesKey, userSlot[64] || passwordSlot[64] )
00 01
byte[256]  RSA-2048 PKCS#1 v1.5 ( aesKey )
```

* `aesKey`: 16 random bytes, fresh per attempt.
* Each slot is 64 bytes: the UTF-8 value, a NUL, then random padding (P: random bytes first, then value and NUL written over the front; I: pad after NUL with random bytes). Values longer than 63 bytes are truncated. The host does not care about the padding bytes.

Host replies with 4 bytes (padding) then `u32 result` (0 = success). The wrap key is `aesKey` itself (16 bytes), used as in §2.2.

### 1.6 After SecurityResult

Viewer sends **ClientInit** = the single byte `0xC1` (shared-flag byte; both clients). Host sends **ServerInit**: `u16 width, u16 height`, 16-byte pixel format, `u32 name_len`, `name_len` bytes. Both clients read a 24-byte head and then the name and only keep width/height. The initial ServerInit size is not the media canvas.

### 1.7 Other security types (not implemented by either client; [D] only)

| Type | Selector | Description per [D] (static analysis of the host daemon, no capture) |
|---|---|---|
| 30 | 0x1e | Diffie-Hellman, fixed 1024-bit server group, generator 2. Host sends `u16 g \|\| u16 keylen \|\| N \|\| B`. Viewer sends a 128-byte AES-128-CBC (zero IV) ciphertext of `username[64] \|\| password[64]` under `MD5(shared)` followed by its public value `A`. Initial wrap key is `MD5(shared)`. |
| 35 | 0x23 | Kerberos / GSS-API. The host generates a random 16-byte AES key and sends it inside the GSS channel; that key is the initial wrap key. Framing of bracketing zero words unconfirmed. |
| 36 | 0x24 | Direct SRP: same SRP profile as type 33, with the identity envelope sent in cleartext instead of RSA-encrypted (`u32 payload_len \|\| u16 0 \|\| u16 username_len \|\| username \|\| u16 0 \|\| u8 0`). Wrap key `SHA-256(K)[0:16]` as type 33. |

High-performance mode does not depend on which type authenticated [D]; the media offer is negotiated afterwards (§3).

---

## 2. Session key derivation and control-channel encryption

### 2.1 Key material

| Item | Value | Source |
|---|---|---|
| Wrap key (`wrapKey`) | 16 bytes: `SHA-256(K)[0:16]` for SRP (§1.4); the random `aesKey` for the legacy path (§1.5) | [PI] |
| Content key and IV | 16 bytes each, unwrapped from the host's re-key rectangle (§2.2) | [PI] |
| Cipher | AES-128 in CBC mode, **one CBC stream per direction** (each direction keeps its own chaining state; both start from the same IV) | [PI] |
| Integrity | plain **SHA-1** (not HMAC) over `u32_be(sequence) \|\| plaintext-before-tag` | [PI] |

The `ChaCha20-Poly1305` token in the SRP options string does not describe this channel.

### 2.2 The re-key rectangle (encoding 1103 = 0x44f)

During the cleartext prelude (§3) the host sends a standard RFB FramebufferUpdate (message type `00`, 1 pad byte, `u16 rect_count`) in which one rectangle has the 12-byte rectangle header (`x y w h` all zero per [D]; the clients do not check them) and encoding `1103`. Its payload is exactly 36 bytes:

```
u32      generation     observed 1; ignored by both clients
byte[16] AES-128-ECB(wrapKey, contentKey)    single block decrypt with wrapKey
byte[16] AES-128-ECB(wrapKey, contentIV)     single block decrypt with wrapKey
```

Unwrap: ECB-decrypt each 16-byte half separately with `wrapKey`; the results are `contentKey` and `contentIV`. Verified against the vector in §12.2. [PI]

[D] claims a second re-key would be unwrapped with the previous content key (rotation) and that the byte counters must not reset; neither client implements rotation (P logs and ignores a later 1103 rectangle) and no capture exercised it. Unverified.

The same FBU can also contain rectangles with encodings 1010/1011 (payload `u16 len || bytes`, §3.6), and 8-byte `0x14` messages may be interleaved before it (§3.6).

### 2.3 When encryption starts

* **Host to viewer:** every byte after the FramebufferUpdate that contained the 1103 rectangle is record-layer data. Both clients treat the stream that way (I: leftover bytes in the same TCP read go to the decryptor).
* **Viewer to host:** encryption starts after the viewer sends, in cleartext, the 8-byte message `12 00 00 02 00 01 00 00` (SetEncryption command 2; §3.7). Everything the viewer sends after it is a record. After sending it, P pauses 200 ms; I pauses 200 ms then drains and decrypts the host's backlog for 0.5 s to keep the receive counter aligned.
* Credentials for SessionSelect cmd 2 (§3.2) are AES-128-ECB under `wrapKey`; once the toggle is processed the host replaces its ECB key with `contentKey` (I's observation), and the encrypted-input wrapper (§7.2) uses `contentKey`.

### 2.4 Record format

```
u16  ctLen                                   non-zero multiple of 16 (reject otherwise)
byte[ctLen]  AES-128-CBC( contentKey, running IV, plaintext )

plaintext = u16 bodyLen || body[bodyLen] || pad || mac[20]
pad       = (-(2 + bodyLen + 20)) mod 16 bytes, i.e. the minimum to reach a 16-byte multiple
mac       = SHA-1( u32_be(seq) || u16 bodyLen || body || pad )
```

* The CBC chain runs across records: the last ciphertext block of record N is the IV of record N+1. Never reset it.
* `seq` is a per-direction `u32` counter starting at 0, +1 per record, not reset by anything.
* Both clients write zero padding; [D] says the host writes random padding. Never validate pad contents.
* `ctLen` is a `u16`, so a record holds at most 65 520 ciphertext bytes, i.e. a body of at most 65 498 bytes (derived). P asserts only that the body fits a `u16`; neither client splits an oversized outbound message (§14).
* One small message per record. The host may send a large payload (clipboard) as consecutive records; the continuation records carry no message-type byte and are simply appended in order (§9).

### 2.5 Receive-side counter tolerance (differs from [D])

[D] says the receiver counter is strict and a MAC mismatch must close the connection. Both clients instead accept a record whose MAC verifies under any counter value in the range **expected−1 … expected+5**, then set `expected = matched + 1`; a record that matches no value is dropped (its decryption already advanced the CBC state, so the stream stays in sync) and the expected counter still advances by one in P (I advances it by one too). Rationale in the sources: the host occasionally skips counter values. Keep this tolerance, since it was found empirically against real hosts.

### 2.6 Sending rules

* The sender must serialise counter assignment and the socket write: concurrent senders must not interleave records (I documents a desynchronisation under back-pressure otherwise).
* Cleartext messages sent before the toggle are bare RFB messages with no framing.

---

## 3. High Performance session negotiation

### 3.1 Order of events as performed by both working clients [PI]

(1) TCP connect, banner, type 33 auth (§1). (2) ClientInit (`0xC1`), read ServerInit. (3) Optionally handle SessionSelect (§3.2). (4) **cleartext** viewer messages in this order: ViewerInfo (+ the 12-byte `0x12` follow-up) in one write; pause 100 ms; SetDisplayConfiguration `0x1d`; SetEncodings. (5) Read host cleartext messages until the FBU carrying the 1103 rectangle (§2.2). (6) Send the cleartext toggle `12 00 00 02 00 01 00 00`. (7) Records from now on: SetEncodings again, the `0x1c` media offer, then FramebufferUpdateRequest. (8) Read the answer (§3.11). (9) Start the UDP flows' feedback loops (§4, §5).

The UDP sockets must be bound and "punched" **before** step 4 (§4.1): the host starts sending media immediately after it answers the offer.

[D!] [D] documents the native Screen Sharing.app order differently: ViewerInfo, SetEncryption(1), SetMode, SetEncryption(2) in the cleartext prelude, then SetDisplayConfiguration and SetEncodings as the first two **encrypted** messages. Both clients interoperate with the cleartext-0x1d order above; the native order is not required. See §13.

### 3.2 SessionSelect: shared console session vs separate ("alt") session [PI]

The host appends a 76-byte "session select" prompt right after ServerInit **only when the authenticating user is not the user logged in at the console** (I). Detection: after ClientInit, peek (without consuming) 4 bytes for up to ~1.5 s (P) / 2 s (I); they equal `00 4a 00 01`. If they do not, the console user is the authenticating user (or the host is not in session-select mode) and nothing is sent.

Prompt layout (76 bytes):

| Offset | Size | Meaning |
|---|---|---|
| 0 | 2 | `00 4a` (= 74, remaining length) |
| 2 | 2 | `00 01` |
| 4 | 4 | capability flags; bit *n* set means command *n* is available |
| 8 | 4 | unknown (ignored) |
| 12 | up to 64 | console user name, NUL-terminated UTF-8 |

Viewer answers with `u16 bodyLen || body` (cleartext, not a record):

| Mode | Command | `bodyLen` | Body |
|---|---|---|---|
| **Share** the console user's session (asks them to Allow) | 0 | 72 | `00 02` at 0; byte 6 = `00`; console user name from byte 8 (≤ 63 bytes, NUL-terminated), rest zero |
| **Alt**: log in as the authenticating user in a separate virtual session | 2 | 200 | `00 02` at 0; byte 6 = `02`; at 0x48: AES-128-ECB(`wrapKey`, username zero-padded to 64 bytes); at 0x88: the same for the password (64 bytes); rest zero |

If the flag bit for the chosen command is not set, both clients warn and send anyway.

**Alt mode uses two TCP connections** (both clients, mirroring Apple's viewer): after seeing the prompt on the first connection, close it, open a **new** connection, redo the complete type-33 authentication and ClientInit, read the prompt again, then send the command-2 body. The ECB key is the new connection's `wrapKey`. After sending either command the viewer waits up to 60 s for any bytes from the host (for command 0, a human at the Mac must click Allow). A timeout means "nobody answered"; the host closing the connection with no data means "declined". The content of the acknowledgement is opaque and discarded. The normal prelude (§3.1 step 4) then follows on the same connection.

The "alt" variant sets a different 0x1c flag (§3.9). I sends a `reserved = 7` descriptor byte on the alt path; since the same value is sent on every `0x1d` anyway it has no effect (and [D] reports it is not a branch selector; I's own comment says a live test showed no difference).

### 3.3 ViewerInfo (`0x21`) and the 12-byte `0x12` follow-up [PI]

Sent together in one TCP write, cleartext. ViewerInfo, 66 bytes:

```
21 00            type, pad
00 3e            u16 body length = 62 (bytes that follow this field)
00 01            u16 message version = 1
00 00 00 02      u32 viewer application id = 2
00 00 00 06 00 00 00 01 00 00 00 00      viewer version 6.1.0 as three u32
00 00 00 0f 00 00 00 03 00 00 00 00      reported macOS version 15.3.0 as three u32
byte[32] capability mask (below)
```

The 32-byte mask used by both clients: byte 0 = `b0`, byte 2 = `0c`, byte 3 = `03`, byte 4 = `90`, byte 10 = `40`, all other bytes zero. The mask is MSB-first (bit 0 is the top bit of byte 0), so set bits are {0, 2, 3, 20, 21, 30, 31, 32, 35, 81}. I states that placing these bits in the wrong bytes made the host withhold the ~2.1-second status tick (`0x14` cmd 12) and clipboard change pushes. [D] lists the set bits as {0, 2, 3, 20, 30, 31, 32, 35, 81} (no bit 21); the clients' bytes include bit 21 (`0c` = bits 20 and 21). Only bit 20 is tested by the host per [D]. Use the clients' bytes.

Follow-up (12 bytes): `12 00 00 01 00 01 00 01 00 00 00 01`. It is SetEncryption command 1 (type `0x12`, pad, `u16 command = 1`, `u16 methodCount = 1`, `u16 method = 1` (AES-128), `u32 1`). I reports an all-zero variant fails the handshake.

Full vector: §12.4.

### 3.4 SetDisplayConfiguration (`0x1d`) [PI]: requests a virtual display

Used for the initial display and, identically, for every later resize (§10). All fields big-endian.

Message header (12 bytes):

| Off | Size | Field | Value sent |
|---|---|---|---|
| 0 | 1 | type | `1d` |
| 1 | 1 | pad | 0 |
| 2 | 2 | message_size | total length − 4 (= 304 for one display with 5 modes) |
| 4 | 2 | version | 1 |
| 6 | 2 | display_count | 1 |
| 8 | 4 | flags | 0 |
| 12 | … | display descriptor | |

Display descriptor (offsets from the descriptor start; size `0x9c + 28 × mode_count`, 296 bytes for 5 modes):

| Off | Size | Field | Value sent / meaning |
|---|---|---|---|
| 0x00 | 2 | descriptor size | 296 |
| 0x02 | 120 | name | UTF-8 text, NUL padded (clients put their own app name; host does not care). NUL at 0x79 |
| 0x7a | 4 | display flags | `1` = dynamic resolution (bit 0). Sent by both clients on every message |
| 0x7e | 4 | display type | `4` = virtual display |
| 0x82 | 4 | physical width, mm | f32 369.4545593261719 |
| 0x86 | 4 | physical height, mm | f32 207.81817626953125 |
| 0x8a | 4 | max width, px | 3840 |
| 0x8e | 4 | max height, px | 2160 |
| 0x92 | 2 | current mode index | 0 |
| 0x94 | 2 | preferred mode index | 0 |
| 0x96 | 4 | "rotations" field | 7 (value copied from Apple's viewer; [D] says the host forwards it as a rotation value and branches on nothing) |
| 0x9a | 2 | mode count | 5 |
| 0x9c | 28 × n | mode table | below |

Mode entry (28 bytes): `u32 pixelWidth, u32 pixelHeight, u32 logicalWidth, u32 logicalHeight, f64 refreshHz (=60.0), u32 flags` (bit 0 = HDR, I sets it with its `hdr` option; P always 0).

How both clients fill the five modes from a request of logical size `W × H` and backing scale `s` (1.0 flat, 2.0 Retina; fractional scales are allowed because pixel and logical sizes are independent fields): take five template logical sizes `1920×1080, 1440×900, 1920×1080, 1440×810, 1312×848`; multiply by `W/1920` horizontally and `H/1080` vertically, add 0.5 and truncate to get the logical size; `pixel = truncate(logical × s + 0.5)`. Mode 0 is therefore exactly the requested size. Validation per [D]: `mode_count > 0` and both indexes `< mode_count`.

Worked example (verified): request 1600×900 at s = 2 produces the 308-byte message in §12.5; its modes are pixel/logical 3200×1800/1600×900, 2400×1500/1200×750, 3200×1800/1600×900, 2400×1350/1200×675, 2186×1414/1093×707.

**Host cap and fallback.** The host limits the backing size to about 3840×2160 on the machines tested; a larger request is answered with a host-chosen fallback geometry (I `proxy/protocol/rfb.py`, [D]). Treat the `0x451` layout and the 0x1c answer as authoritative (§3.11, §10). P derives the logical size from the window's pixel size by dividing by the scale, shrinking to stay inside the 3840×2160 backing cap, rounding to even numbers, with minimums of 640×360 (client policy, not protocol).

**Privacy ("curtain") and mirroring.** Sending `0x1d` is what makes the host create a virtual display for the session and blank (curtain) its physical screen; it renders on the virtual display. I has a "no curtain" mode that **omits** `0x1d`: the host then streams its physical screen and the screen remains visible locally ([I] `negotiation.py` comments; unverified outside I). P always sends `0x1d`. [D] also notes `0x1d` with the dynamic flag absent is an ordinary fixed display configuration and a bare one mid-session does not resize.

### 3.5 SetEncodings (`0x02`) [PI]

`02 00 u16 count` then `count` signed 32-bit encodings. Both clients send the same 13 values, once in cleartext (§3.1 step 4) and once encrypted (step 7):

`1010, 1011, 1002, 6, 16, 1104, 1100, -223, 1101, 1105, 1107, 1109, 1110` (hex vector in §12.4).

| Decimal | Hex | Meaning |
|---|---|---|
| 1010 | 0x3f2 | media-stream announcement; **also the container for the 0x1c answer** (§3.11) |
| 1011 | 0x3f3 | sibling of 1010 (skipped by both clients). [D] calls it "Multi-Variant Scaled" (a TCP tile codec), the dissector [DS] calls 0x3f3 "RFBMediaStreamMessage2" |
| 1002 | 0x3ea | skipped by both clients. [D] "High Quality 16-bit", [DS] "RFBMediaStreamMessage3" |
| 6 | | zlib (standard RFB) |
| 16 | | ZRLE (standard RFB) |
| 1104 | 0x450 | cursor image (§8) |
| 1100, 1101 | 0x44c, 0x44d | advertised by both clients; meaning not documented by either; neither client has a handler for them |
| -223 | | DesktopSize pseudo-encoding (standard RFB) |
| 1105 | 0x451 | display layout (§10) |
| 1107 | 0x453 | vendor keysym table |
| 1109 | 0x455 | keyboard input source |
| 1110 | 0x456 | device info |

Not advertised: 1103 (the host sends it anyway), 0x3e8/0x3e9 (low/medium still codecs), -239. The viewer never receives pixel data over TCP in this mode; the clients abort walking an FBU at the first unknown encoding.

### 3.6 Host cleartext messages before the re-key [PI]

Read until the FBU containing 1103 (§2.2). Allowed in this phase: (a) 8-byte `0x14` status messages (`14 00 u16 4 u16 1 u16 cmd`); (b) FBU (`00`) whose rectangles are 1103 (36-byte payload), or 1010/1011 (`u16 len || bytes`, skipped). Any other first byte means the host rejected or rate-limited the attempt; P's advice is to wait 10 to 15 s and retry (I: the same "no 1103" condition is raised and attributed to rate limiting).

### 3.7 SetEncryption command 2 (toggle) [PI]

`12 00 00 02 00 01 00 00` (8 bytes, cleartext, sent once, right after the re-key arrives). [D] labels command 1 "start" and command 2 "stop" encryption; the clients use command 2 as the "enter record layer" signal and I's note says the host swaps its ECB key at this point. See §2.3.

### 3.8 First encrypted messages [PI]

In this order, each as its own record: SetEncodings (§3.5), the `0x1c` offer (§3.9), FramebufferUpdateRequest `03 00 00 00 00 00 ff ff ff ff` (non-incremental, whole screen; I sends it right after the offer, P in the same burst).

### 3.9 `0x1c` MediaStreamOptions: the media offer (viewer to host) [PI]

The viewer generates **all** media key material and its own SSRCs (host answers do not carry them). Layout (offsets from the start of the message):

| Off | Size | Field | Value / notes |
|---|---|---|---|
| 0 | 1 | type | `1c` |
| 1 | 1 | pad | 0 |
| 2 | 2 | message_size | total length − 4 = `audioLen + videoLen + 0xd8` |
| 4 | 2 | message version | 3 |
| 6 | 4 | flags | **big-endian** `u32`, see below |
| 10 | 2 | audio offer length `A` | |
| 12 | 2 | video-1 offer length `V` | |
| 14 | 2 | video-2 offer length | 0 (clients never offer a second video stream) |
| 16 | 4 | reserved | 0 |
| 20 | 16 | UUID | fresh random UUID per message sent |
| 36 | 46 | audio key "v" (viewer to host) | |
| 82 | 46 | audio key "s" (host to viewer) | |
| 128 | `A` | audio offer | binary plist (§3.10) |
| 128+A | 46 | video key "v" | |
| 174+A | 46 | video key "s" | |
| 220+A | `V` | video offer | binary plist (§3.10) |

If a video-2 offer were present it would follow as `46 v-key || 46 s-key || offer`. Total = `A + V + 220`.

Each 46-byte key is `32-byte AES-256 master key || 14-byte master salt` (random). They are generated by the viewer, fresh per session; a mid-session re-offer (§10) reuses them (P and I both do and the host accepts; [D] says Apple's viewer rotates them each time).

Flags (stream configuration), value **0x00000007** in the normal case:

| Bit | Mask | Meaning |
|---|---|---|
| 0 | 0x01 | video stream 1 supports 60 fps |
| 1 | 0x02 | video stream 2 supports 60 fps; both clients clear it for an alt session |
| 2 | 0x04 | host must **not** draw its cursor into the video (the viewer renders the cursor from §8) |
| 3 | 0x08 | per [D]: viewer identifies as the Remote Desktop variant; unused by clients |

Typical values: share session = 7; alt session = 5; 30 fps request (a P option) = 4. For `message version ≤ 1` the host forces the 60 fps bits on [D].

[D!] [D] §10.3 says this field is host-endian (little-endian) and must be written `07 00 00 00`. Both clients write big-endian `00 00 00 07`; I's source records a live test in which the little-endian form made the host draw its own cursor into the video and the dissector [DS] reads the word as big-endian. Use big-endian.

### 3.10 The two offer plists and the MediaBlob protobuf [PI]

Each offer is a **binary property list** (`bplist00`) dictionary with four keys:

| Key | Type | Content |
|---|---|---|
| `avcMediaStreamOptionRemoteEndpointInfo` | data | tiny protobuf: `08 00 10 01` then string fields `1a len model`, `22 len "1.0.0"`, `2a len build` (informational; clients put `<OS>-<arch>`, a fixed version string and the kernel/OS build; each capped at 127 bytes) |
| `avcMediaStreamNegotiatorMode` | integer | **7** for the video offer, **8** for the audio offer |
| `avcMediaStreamNegotiatorMediaBlob` | data | **zlib** stream (RFC 1950) of the MediaBlob protobuf below |
| `avcMediaStreamOptionCallID` | string | uppercase UUID text; fresh per offer |

MediaBlob protobuf (varint field numbers; wire types 0/2 only):

| Field | Type | Video offer (mode 7) | Audio offer (mode 8) |
|---|---|---|---|
| 1 | varint | 1 | 1 |
| 2 | varint | 1 | 1 |
| 5 | bytes | video description (below) | (absent) |
| 3 | bytes | (absent) | audio description (below) |
| 6 | bytes | free-form client string | same |
| 8 | varint | 0 | 0 |
| 9 (×10) | bytes | audio bitrate tier list (below) | same list |
| 13 | varint | timestamp: nanoseconds since the Unix epoch | same |
| 14 | varint | 2 | 2 |
| 16 | varint | 0 | 0 |
| 18 | varint | 1 | 1 |

(Field order in the encoded message is 1, 2, 5|3, 6, 8, the ten 9s, 13, 14, 16, 18.)

**Video description** (field 5): `1`: our video SSRC as a varint (32-bit random; the host only accepts RTCP/RTP carrying the SSRC we offered, otherwise it times out after about 30 s [I]); `2`: 1 (RTCP feedback allowed; I sets it equal to the LTR flag instead, P keeps 1); `3` ×2: two codec banks, in this order; `6`: **tiles per frame = 4**; `7`: long-term-reference enabled (0/1); `8`: 63; `9`: 1; `12`: 1.

Bank A: `1` = 123; `2` ×4 = resolution entries [E1, E2, E1, E2]; `3` = parameter string; `4` = 1.
Bank B: `1` = 100; `2` ×2 = [E1, E2]; `3` = parameter string; `4` = 14.
Resolution entry E*n*: `1` = 1; `2` = *n* (1 or 2); `3` = 50115; `4` = 0.
Parameter strings (verbatim ASCII):
* bank A with LTR: `FLS;MS:-1;LF:-1;LTR;CABAC;POS:0;EOD:1;HTS:2;RR:3;AR:16/9,5/8;XR:16/9,5/8;` (without LTR: the same minus the `LTR;` segment)
* bank B: `FLS;LF:-1;POS:5;EOD:1;HTS:2;RR:3;POSE:4;AR:16/9,5/8;XR:16/9,5/8;`

Codec-bank behaviour (observed by both authors, counter-intuitive): the host answers a stream built from bank **B (code 100)** with **HEVC 4:4:4**, and bank **A (code 123)** with **H.264 4:2:0**. Offering both (A then B) lets the host choose HEVC; offering only A forces H.264 (I's AVC option, with tiles-per-frame 1). See §4.8.

**Audio description** (field 3): `1`: our audio SSRC; `2`: 0; `3`: 0; `4`: **24191** to receive audio, or **1000** to receive none (a request below about 5 kbps matches no tier and the host sends only silence/keepalive; the audio section itself is mandatory, an empty audio offer breaks the answer); `5`: 0; `6`: 0.

**Audio tier list** (field 9, repeated ten times, identical in both offers, order fixed): each entry is a protobuf `{1: a, 2: b, [3: c]}` for (a, b, c) =
(0, 40000000, 12288), (0, 6000000, 131072), (4074, 0, 16384), (16, 4100), (0, 75000000, 524288), (0, 20000000, 98304), (4, 6500), (0, 60000000, 262144), (1, 299), (0, 100000000, 1048576). Hex in §12.6.

All protobuf encodings (including the verified video-description vector with SSRC 5) are in §12.6.

### 3.11 Host answer to the offer [PI]

The answer is **not** a top-level `0x1c` message. It arrives in a normal FramebufferUpdate (`00`) rectangle with encoding 1010 (and may share the FBU with cursor/layout rectangles): payload `u16 length || data`, where `data` contains an embedded binary plist somewhere inside (find the `bplist` magic; the clients locate the plist end by checking for a valid trailer). The plist has the key `avcMediaStreamNegotiatorMediaBlob` (data, zlib → protobuf). In the protobuf, top-level **field 5** (bytes) is the video answer; inside it these varints are read:

| Field | Meaning |
|---|---|
| 4 | encoder canvas width, px |
| 5 | encoder canvas height, px |
| 6 | tile count (4) |
| 7 | LTR enabled as accepted by the host |

Both clients use nothing else from the answer. They do **not** read SRTP material, SSRCs, ports or codec details from it (those are viewer-chosen or fixed/learned, §4). If width or height is 0 the answer is "degenerate": the encoder has not settled (happens right after an agent transition). Re-send the identical `0x1c` bytes up to 16 times, 200 ms apart (I) with a 5 s wait for each answer (P). If still nothing, both continue and wait for video; P fails the session if no video packet arrives within 15 s of the connection.

### 3.12 Messages seen only in [D] (neither client sends them)

| Type | Direction | Layout | Note |
|---|---|---|---|
| `0x0a` SetMode | C→S | `0a 00 u16 mode` (0 observe, 1 control) | native app sends mode 1; omitted by clients, host streams anyway |
| `0x08` ScaleFactor | C→S | `08 00 f64 scale` (10 bytes), scale > 0 | |
| `0x09` AutoFrameBufferUpdate | C→S | 16 bytes: `09 00 u16 version=1 u32 screen(0xffffffff = all) u16 x y w h` | see §13, clients do **not** send it |
| `0x0d` SetDisplay | C→S | `0d u8 combineAll u16 0 u32 displayId` | native sends `0d 01 0000 00000000` |
| `0x1a` SetKeyboardInputSource | C→S | `1a pad u16 size u16 version u16 idLen id` | |
| `0x06` ClientCutText | C→S | standard RFB | host writes only the legacy clipboard; use §9 instead [I] |
| `0x14` MiscStatus | S→C | `14 00 u16 4 u16 1 u16 cmd`; cmd 12 = status tick (~2.1 s), 2 = host clipboard changed, 11 = user session changed, 4 = observed, unexplained | §9, §11 |

### 3.13 Defaults used by the clients' media offers

* Tile count requested: 4 (P fixed; I default 4, 1 for H.264).
* Frame rate request: 60 (flags 7), or 30 by clearing bits 0 and 1 (a P option; the host's response to this is unverified).
* LTR: enabled by default; disabling clears the `LTR;` text in bank A and field 7.
* Audio: field 4 gate as in §3.10.
* Alt session: flag bit 1 cleared.

---

## 4. Media transport (UDP, SRTP)

### 4.1 Ports and sockets [PI]

* Let `P` = the TCP port (5900). The viewer **binds local UDP sockets on `P` and `P+1`** (fixed numbers; this is why both clients support only one session per machine) and sends to the host's `P` and `P+1`. The host streams symmetrically: its `P+1` to the viewer's `P+1` for video, its `P` to the viewer's `P` for audio and RTCP. Destination address = the host address used for TCP (IPv4).
* The sockets must exist before the TCP handshake starts: the burst begins within a fraction of a second of the offer answer. P also uses a large receive buffer (8 MiB requested; 4 MiB in I) because a 4K stream can briefly queue ~670 KB.
* Port `P+1` carries **video** RTP (payload type 100) plus RTCP; port `P` carries **audio** RTP (payload type 101) plus RTCP. RTCP is multiplexed with RTP on each port (RFC 5761 style): a datagram is RTCP if its second byte masked with `0x7f` is in 200..207; otherwise it is RTP. [PI]; [D] §10.4.
* Receiver-side classification used by P: on port `P` an RTP datagram with PT ≠ 101 is dropped; on port `P+1` any RTP datagram that authenticates is treated as video.

### 4.2 Firewall/NAT punching [PI]

From the moment the UDP sockets are bound until the TCP handshake and offer exchange finish, send a **1-byte datagram with value `00`** from the viewer's `P` socket to host:`P` and from the viewer's `P+1` socket to host:`P+1`, every **100 ms**. This opens the local stateful firewall's return path for the host's media (inbound packets then count as replies); a stateful NAT/firewall needs no inbound rule afterward. A datagram sent before the host listens may bounce with ICMP port-unreachable and is harmless; one that arrives later establishes the flow. The 1-byte payload is too short to be RTP so the host ignores it. (I states that the host streams to the same port numbers it received from; P behaves the same way.)

### 4.3 Keepalives sent by the viewer [PI]

Every **500 ms** (one "tick"), on the `P` socket to host:`P`:

1. **Audio keepalive RTP**: an SRTP packet, payload type 101, payload bytes `00 68 34 00`, SSRC = the audio SSRC offered in the 0x1c audio offer, protected with the audio key "v". RTP header `80 65`, sequence starting at 0 incrementing by 1 per packet (ROC increments on wrap), timestamp starting at 0 incrementing by 480 per packet, marker 0. Verified vector in §12.1.
2. **RTCP receiver report** (plus an empty sender report every 10th tick, i.e. every 5 s), as SRTCP (§5.1). The host's liveness check seems to need the sender report: P and I both emit it for that reason.

[D] observes that the native viewer did not send a PT 101 keepalive in the captured session; both clients send it and say any 4-byte payload works as long as the SSRC is the negotiated one. Treat it as required for safety.

Also every tick, on the TCP channel: a 1×1 incremental FramebufferUpdateRequest (§8.3, §11.1).

### 4.4 SRTP profile [PI], verified (§12.1, §12.2)

Standard SRTP/SRTCP (RFC 3711), suite **AES_256_CM_HMAC_SHA1_80**:

* **Master key / salt.** Each 46-byte blob from the `0x1c` offer = `master key (32 bytes) || master salt (14 bytes)`.
* **Key derivation** (RFC 3711 §4.3.1, key_derivation_rate 0): for label L, `X = masterSalt XOR (label in byte 7 of the 14-byte field)`; the block fed to AES-256-ECB under the master key is `X(14 bytes) || u16 counter` (counter starts at 0); concatenate outputs and truncate. Labels: 0 = SRTP cipher key (32 bytes), 1 = SRTP auth key (20 bytes), 2 = SRTP session salt (14 bytes), 3 = SRTCP cipher key (32), 4 = SRTCP auth key (20), 5 = SRTCP salt (14).
* **SRTP keystream IV** (AES-CTR, 16 bytes): `IV = (sessionSalt || 00 00) XOR (SSRC << 64) XOR (index << 16)` with `index = (ROC << 16) | seq` (48-bit). Payload bytes after the RTP header (including any CSRC list and header extension, which are skipped using the CC and X bits) are XORed with the keystream. The RTP header stays in clear.
* **Auth tag**: `HMAC-SHA1(authKey, header || encryptedPayload || u32_be(ROC))` truncated to **10 bytes**, appended to the packet.
* **Rollover counter** tracked **per SSRC** (the four tile streams have independent sequence spaces; sharing one ROC froze tiles after ~65 k packets [I]). Receiver guess: if the new sequence number is more than 0x7fff above/below the highest seen, subtract/add one to ROC; try the guess, then guess+1, then guess−1 against the tag. Discard on mismatch, never close the connection for one failure.
* **SRTCP**: packet = `first 8 bytes (header + sender SSRC) in clear || encrypted remainder || u32 (0x80000000 | index) || 10-byte tag`. IV: `(sessionSalt(14) || 00 00)` with bytes 4..7 XORed with the SSRC (sender SSRC from the RTCP header word at offset 4) and bytes 10..13 XORed with the 31-bit index. Tag = `HMAC-SHA1(authKey, everything before the tag)`. The index starts at 0 and increments per packet; **one counter** is shared by all RTCP the viewer sends, regardless of destination port. The E bit is always 1.
* **Which key protects what** (naming: "v" = viewer-to-host key, the first of each pair in `0x1c`; "s" = host-to-viewer key, the second):

| Traffic | Key used |
|---|---|
| host video RTP (port `P+1`) | video "s" |
| host audio RTP (port `P`) | audio "s" |
| host RTCP on **either** port (SR, RR) | video "s" (both clients attempt this; a failure to authenticate is silent in P, so it is not independently confirmed) |
| viewer RTCP (RR, SR, FIR, PLI, NACK, LTR ack) | video "v" |
| viewer audio keepalive RTP | audio "v" |

Confirmed independently: [D] reports the video "s" key authenticates all host media and "v" does not.

### 4.5 RTP header and streams

* RTP version 2, header 12 bytes (+ CSRC, + optional extension). Video: payload type **100**, 90 kHz clock, marker bit set on the last packet of an access unit. Audio: payload type **101**, 48 kHz clock.
* **Video SSRCs.** The viewer's own video SSRC (from the offer) is the sender SSRC of all its RTCP. The host's SSRCs are not announced; learn them from traffic.
* **Tiles.** The host splits each picture into N horizontal strips (N = tile count from the answer, 4), each carried on its own SSRC, **consecutive SSRC values; the lowest SSRC is the top strip (tile 0)**. Several quality groups can stream at once; pick the group with the most packets. Both clients adopt a group when, for `N` consecutive SSRC values (a run), each SSRC has delivered at least **5** packets, after an initial settle of 300 ms (P); P re-evaluates every 50 ms and I enforces a 1.5 s cool-down between adoptions. A new group appears after a resize/re-offer/session transition together with new parameter sets and a fresh IDR; the old group goes quiet and is blacklisted so the clients never switch back. P allows replacing the current group when the stall exceeds 2 s with no decoded frame, when the group size differs from N, or within 5 s after a re-offer.
* **Access-unit grouping.** Group packets by `(SSRC, RTP timestamp)`; the marker bit ends the unit. A unit is complete if its sequence numbers are contiguous from the previous unit's end (or if it is a whole IRAP). P holds an incomplete unit briefly for NACK repairs (§5.4) and then gives it up.

### 4.6 HEVC RTP payload (Apple variant of RFC 7798, DONL everywhere) [PI]

After SRTP decryption each RTP payload is one of three shapes, determined by the NAL-unit type in the first byte (`(b0 >> 1) & 0x3f`):

| NAL type (first-byte test) | Name | Layout | Extract |
|---|---|---|---|
| 0..47 (other than 48/49) | single NAL | `2-byte NAL header \|\| u16 DONL \|\| NAL payload` | output = `header(2) \|\| payload` (drop the DONL) |
| 48 | aggregation packet | `2-byte header \|\| u16 DONL (once) \|\| { u16 size \|\| NAL }*` | no per-unit DOND; split by sizes; a size of 0 or an overrun ends parsing |
| 49 | fragmentation unit | `2-byte header \|\| 1-byte FU header \|\| u16 DONL \|\| fragment` | **DONL in every fragment**; FU header: bit7 start, bit6 end, bits 5..0 = original NAL type; first output NAL header = `byte0 = (hdr0 & 0x81) \| (type << 1)`, `byte1 = hdr1`; append each fragment's bytes after the DONL |

Stricter rule used by P: fragments are only joined if their RTP sequence numbers are consecutive; an unfinished FU is dropped.

**DONL.** 16-bit decoding-order number. The host increments it by 1 per access unit **across all tiles** (one counter for the whole coded sequence), so it defines decode order across SSRCs; within one SSRC use sequence order. For an access unit take the DONL of its first packet (payload bytes 2..3, or 3..4 for an FU). Ties across SSRCs fall back to tile order (P). It also feeds the LTR acknowledgement (§5.3).

### 4.7 Video coding facts

* Codec: **HEVC Range Extensions, 4:4:4 chroma, 8-bit** [PI], full-range; decodes to planar `yuv444p` or bi-planar `nv24`, or on Apple platforms `kCVPixelFormatType_444YpCbCr8BiPlanarFullRange` (`'444f'`). I recommends BT.709 full-range conversion in its shader.
* **One decoder for all tiles.** The encoder uses cross-tile references: P pictures on one SSRC reference pictures produced on another. A separate decoder per tile fails. Feed NAL units to a single decoder in DONL order. **IDR (IRAP) access units appear only on the base tile (lowest SSRC, tile 0)** and reset the shared reference buffer for every tile; the other tiles carry inter-coded pictures only. After any gap wait for the next IRAP before decoding (P default) or conceal. [PI]
* **Parameter sets** (VPS 32, SPS 33, PPS 34) are delivered **in-band** as NAL units: at session start as a few aggregation packets before ~50 fragment packets making up the first IDR; again with a new SSRC group after a resize. Cache the latest VPS/SPS and every PPS (key by PPS id) and re-present them before each IRAP; if the SPS changes, restart the decoder. [PI]; the count of roughly 50 fragment packets in the first burst is I's observation.
* **Apple VideoToolbox recipe (I, `vtdecode.py`):** build a format description from the VPS, SPS and all PPS with a 4-byte NAL length prefix; request pixel format `'444f'`; one decompression session shared by all tiles; submit **each VCL NAL (types 0..31) as its own length-prefixed sample** (skip NAL types ≥ 32 because the parameter sets live in the format description); decode synchronously on the receive thread. I found libavcodec's VideoToolbox hwaccel mishandles the reference buffer for this stream and that the direct session conceals missing references without stalling. [I only]
* **Tile geometry.** Tile *i* of the displayed picture starts at row `i × slotHeight`, where `slotHeight` is the decoded height of a tile picture (the encoder pads each strip to CTU alignment), width = canvas width. The last tile is cut off at the canvas height (its padding rows are not displayed). Observed: 3840×2160 canvas gives 4 strips of 544 rows (not 540) [D]; 1920×1200 gives 304 rows per strip [I comment]. Rule inferred from both data points: `slotHeight = roundUp16(ceil(canvasHeight / 4))` (inferred; use the real decoded picture height). The canvas size comes from the answer (§3.11) and from `0x451` (§10).
* On a static screen the host stops sending; do not interpret silence as failure. Tiles that did not change are simply not sent; P waits 4 ms of input quiet (max 25 ms) before presenting so that sibling tiles of one frame are shown together.

### 4.8 Optional H.264 4:2:0 stream [I, F only]

When only bank A (code 123, §3.10) is offered, the host sends H.264 4:2:0 (full-range, `yuvj420p`) instead; I requests 1 tile per frame in that case. Packetisation is RFC 6184 **without** DON: FU-A (type 28: 2-byte header, no DON), single NAL with no DON, STAP-A with a 2-byte DON at the start. Decoder configuration arrives not as SPS/PPS NAL units but as a packet whose first byte is `0x92` carrying an ISO base-media `avc1` sample entry whose `avcC` box contains the SPS and PPS. Keyframes are intra slices in ordinary NAL type 1 (no IDR type 5); re-keying happens with a fresh SSRC group. The stream declares 8 reference frames but uses up to 9 (7 short-term + 2 long-term); a decoder must have a larger DPB. All from I and F (`proxy/media/avc*.py`); not independently checked.

---

## 5. Video loss recovery (RTCP)

### 5.1 What the viewer sends, port and protection [PI]

All viewer RTCP is SRTCP-protected with the video "v" key (§4.4), sender SSRC = the viewer's video SSRC, and is sent to **host:`P` (the audio/control port)**, except the long-term-reference acknowledgement, which goes to **host:`P+1`**.

| Packet | Bytes (before SRTCP) |
|---|---|
| Empty receiver report | `80 c9 00 01 <senderSSRC>` (PT 201, length 1) |
| Receiver report with blocks | `8n c9 <len=1+6n> <senderSSRC>` then n×24-byte blocks: `ssrc, (fractionLost<<24 \| cumulativeLost24), extendedHighestSeq (ROC<<16 \| seq), jitter, lastSR, delaySinceLastSR`; RC ≤ 31. One block per tile SSRC. |
| Empty sender report | 28 bytes: `80 c8 00 06 <senderSSRC> <NTP sec> <NTP frac> <RTP ts> 00000000 00000000` (RTP ts = wall-clock seconds × 90000 mod 2³²) |
| AVPF Full Intra Request | `84 ce 00 04 <sender> 00000000 <targetSSRC> <seq u8> 00 00 00` (PT 206, FMT 4) |
| Picture Loss Indication | `81 ce 00 02 <sender> <targetSSRC>` (PT 206, FMT 1) |
| Legacy FIR (RFC 2032) | `80 c0 00 01 <targetSSRC>` (PT 192) |
| Generic NACK | `81 cd <len> <sender> <mediaSSRC>` then FCI list `u16 pid, u16 blp` (RFC 4585 §6.2.1, runs of up to 17 sequence numbers per entry; len = 2 + number of FCI words) |
| LTR acknowledgement | `80 cc 00 03 <sender> 00 00 00 05 <u32 value>` (PT 204 APP; the 4-byte "name" word is the number 5; value is the DONL, §5.3) |

Compound rule: every keyframe request and NACK is sent as a compound packet that **starts with an empty receiver report** (P and I both; I notes some peers reject feedback not starting with SR/RR). The default keyframe request in P is `emptyRR || FIR || PLI || legacyFIR` for one target tile, i.e. the three request forms together, because it has never been measured which one the host honours. I builds the same compound. [D] observed the native viewer sending only the legacy FIR (PT 192) plus RR/SDES and an APP packet. I reports that the host often ignores the AVPF FIR while the legacy FIR yields a fresh IDR. Vector: §12.3.

Periodic: **RR every 500 ms**; prefix an empty SR every 10th tick (every 5 s) in the same compound. P also computes RTT from the host's report blocks that echo the viewer's SR (RTT = now − LSR − DLSR, middle-32-bit NTP, discarding values over 1 s).

### 5.2 When a keyframe is requested

The target is the SSRC of the affected tile (or every tile SSRC for session-wide events). Triggers (P; I is similar with a 0.25 s per-tile limit):

* an access unit came out incomplete (missing packets after the hold); the decoder rejected a unit; a decoded picture reported missing references;
* a new SSRC group was adopted, or the media session was re-offered (all tiles);
* a keyframe arrived without parameter sets;
* no picture for 3 s while packets still flow (repeat every 1.5 s; decoder reset after 8 s).

Rate limiting: at most one request per tile per 500 ms (P) / 250 ms (I). **Suppress requests entirely when no video packet has arrived for 1.5 s** (the encoder is quiet on a static screen, requests are pointless and ignored).

### 5.3 LTR acknowledgement (APP packet, PT 204)

When long-term references are negotiated (flag + `LTR;` in the bank-A string + field 7), the viewer sends an acknowledgement after each cleanly decoded base-tile (tile 0) access unit, but only when the value changes: the 32-bit word at offset 12 is the **DONL (16-bit, zero-extended)** of that access unit. [I] states the host looks the exact value up in a fixed-size ring and maps it to an encoder reference; an unrelated counter (e.g. picture order count) silently fails. [PI] agree; P's test vector uses DONL 0x1234. I's module docstring describes the field as a per-frame increasing id, which is consistent with DONL. The intended host response (reference the last acknowledged picture instead of sending an IDR) is stated by I but not demonstrated by either client. Whether the host answers PLI/FIR with an LTR-referenced P picture instead of an IDR is unknown. P's ack goes to port `P+1`; [D] saw native acks on the video RTCP path with an incrementing counter payload (subtype 5).

### 5.4 NACK

When a gap of fewer than 32 sequence numbers is seen on a tile SSRC, P sends a NACK for the missing numbers, retries once after `rtt + 10 ms` (default RTT assumption 25 ms), and gives up when the assembler's hold expires (`min(300 ms, 2×(rtt+10 ms) + 5 ms)`). The host's response is unclear: P's README states the protocol does not retransmit and P has an "auto" policy that stops holding after 20 consecutive unfilled holds; I's H.264 path claims LAN retransmits arrive in a few ms. See §14.

---

## 6. Audio

* Codec: **AAC-ELD with SBR** (MPEG-4 AOT 39, low-delay SBR present), **48 kHz, stereo**, 480-sample frames, one raw access unit per RTP packet (no RFC 3640 AU headers), payload type **101**, ~100 packets/s (10 ms per packet at 48 kHz). Digital silence is sent as a 4-byte all-zero access unit. [PI] I's docstring gives 20 ms per packet; both clients' own packet rate (~100/s) and the 480-sample frame at 48 kHz imply 10 ms.
* AudioSpecificConfig (6 bytes): `f8 e6 51 32 e0 00`. Decoded facts: audio object type 39 (AAC-ELD, coded as the 5-bit escape `11111` plus extension `000111`), sampling-frequency index 3 (48 kHz), channel configuration 2 (stereo), frame-length flag 1 (480-sample frames), low-delay SBR present, remaining bits are the SBR header and the extension terminator. [PI] (I's source gives a field-by-field breakdown of the tail bits that is only approximate; use the six bytes as constants.)
* Apple AudioToolbox settings that work (I): input format ID `'aacf'` (kAudioFormatMPEG4AAC_ELD_SBR), 48000 Hz, 480 frames/packet, 0 bytes/packet (variable), 2 channels; output float32 packed stereo at 48 kHz; magic cookie (property `'dmgc'`) = the 43-byte MPEG-4 ES descriptor `03808080260000000480808018401400180000013880000000000580808006f8e65132e000068080800102`. P decodes with libfdk-aac configured with the 6-byte ASC in raw transport.
* Encryption: SRTP with audio "s" (§4.4); packets arrive on UDP port `P`. Packet-loss concealment: P conceals up to 3 consecutive lost packets via the decoder, longer gaps go quiet.
* Muting: request a sub-floor bitrate in the audio offer (§3.10, field 4 = 1000); the audio section stays in the offer.
* The host keeps sending silent packets whenever nothing plays; P closes the output device after 5 s of silence and jitter-buffers 40 ms (max 100 ms).

---

## 7. Input

All input messages are sent as ordinary client messages inside records (§2). Neither client sends macOS virtual key codes; keyboard input is X11 keysyms.

### 7.1 Keyboard: type `0x04` KeyEvent [PI]

Standard RFB layout: `04 down 00 00 u32 keysym`, with `down` = 1 for press, 0 for release (8 bytes). Example: Control_L pressed = `04 01 00 00 00 00 ff e3`.

Keysym conventions used by the clients:

| Key | Keysym | Notes |
|---|---|---|
| Shift L / R | 0xffe1 / 0xffe2 | sent by physical key |
| Control L / R | 0xffe3 / 0xffe4 | |
| Caps Lock | 0xffe5 | |
| **Alt L / R = Option** | 0xffe9 / 0xffea | |
| **Super L / R = Command** | 0xffeb / 0xffec | a Control-to-Command swap is optional client policy |
| Escape, Tab, BackSpace, Return | 0xff1b, 0xff09, 0xff08, 0xff0d | keypad Enter is also 0xff0d |
| Space | 0x20 | |
| Delete, Insert | 0xffff, 0xff63 | |
| Home, End, PageUp, PageDown | 0xff50, 0xff57, 0xff55, 0xff56 | |
| Left, Up, Right, Down | 0xff51, 0xff52, 0xff53, 0xff54 | |
| Help, Print | 0xff6a, 0xff61 | |
| F1 .. F20 | 0xffbe .. 0xffd1 (F1 = 0xffbe, F12 = 0xffc9, F13 = 0xffca, F20 = 0xffd1) | |
| printable characters | Latin-1 range (0x20..0x7e, 0xa0..0xff): the code point itself; otherwise `0x01000000 \| codepoint` | the character produced by the **local** layout, so non-US layouts type what the user sees |

Rules (both clients): when Control, Alt or Super is held, send the key as it would be **without** modifiers (Ctrl+C sends `c`, not a control character); remember the keysym sent on each press and send exactly that on release; on focus loss release every held key and button. There is no modifier-state message; modifiers are ordinary key events. The host announces its active input-source name in `0x455` (§3.5) and the vendor keysym table in `0x453` (four values 0x1008fd00..0x1008fd03, meaning unknown, [D]); neither client uses them.

### 7.2 Pointer: type `0x10` encrypted event wrapper [PI]

Apple's viewer sends **every** pointer event as `0x10`. Both clients do the same; I reports the plain `0x05` form also moves the pointer but misses side effects in the host's cursor tracking that the wrapper triggers. Layout, 18 bytes:

```
10 00                       type, pad
byte[16]  AES-128-ECB( contentKey, block )      one block, key = the record-layer content key (§2.1)

block (16 bytes):
  0..9    ignored by the host (zero)
  10      ff        marker, REQUIRED (the host drops the event if it is not 0xff)
  11      button mask
  12..13  u16 x
  14..15  u16 y
```

[D] says a `0xff` marker byte selects the event kind inside this wrapper (keyboard vs pointer); only the pointer form is documented by the clients. Verified vector: §12.7.

* **Button mask** (non-standard order, differs from RFC 6143): bit 0 left, bit 1 **right**, bit 2 **middle**, bit 3 scroll up, bit 4 scroll down.
* **Coordinates** are `u16` in the coordinate space of the **decoded canvas** (the backing pixel size from the answer/`0x451`, not the ServerInit size), clamped to `0 .. size−1`. Update the clamp bounds whenever the canvas changes, otherwise the host places the pointer wrongly after a resize. Both clients use this space. The fork F adds an alternative that rescales to the ServerInit size; it is off by default, and the question of whether the host's real mapping is backing or logical pixels is not settled by either source (§14).
* Send an event on every pointer motion (with the current button mask) and on every button change. Release all buttons when focus is lost.
* Plain RFB `05 buttons u16 x u16 y` is accepted by the host as well [I].

### 7.3 Scrolling [PI]

There is no scroll-wheel message and no precise/pixel scrolling message. Scroll is simulated with button bits 3 and 4: each **press + release pair** (two pointer events: mask `bit`, then mask 0; the other buttons' state is OR-ed in) is one wheel click, and the host scrolls **one point per click**. P: one wheel notch = 32 points; pixel-delta devices are converted to points (pixels ÷ window scale factor) with the fractional remainder carried over; at most 200 clicks per input event (the rest carried). Up = bit 3, down = bit 4. Horizontal scrolling is not supported. The host's HID handler is edge-triggered, so click pairs can be sent back to back at high rates.

---

## 8. Cursor shape pseudo-encoding 1104 (0x450) [PI]

* Appears in FramebufferUpdates on the encrypted TCP channel. Rectangle header (12 bytes): `x` = hotspot X, `y` = hotspot Y, `w` = cursor width, `h` = cursor height (all u16), encoding 1104. Payload: `u32 cacheId || u32 compressedLen || compressedLen bytes`.
* **Store** (`compressedLen > 0`): the data is a zlib stream ending in a sync-flush marker (no trailer, `0000ffff`), so it must be inflated incrementally and the missing end-of-stream tolerated. Inflated size = `w·h·5`: first `w·h·4` bytes are BGRA pixels, then `w·h` bytes of 8-bit alpha (a separate plane). To get RGBA: swap B and R of each pixel and replace the alpha with the mask byte. Keep the image, hotspot and size under `cacheId`.
* **Select** (`compressedLen = 0`): no pixels; rectangle geometry fields are zero. Apply the previously stored image for `cacheId` (use the remembered size and hotspot). On a miss fall back to a local default cursor. The host assigns ids counting up from 1000 (0x3e8); treat them as opaque handles with no fixed meaning.
* The message carries **shape only, never position**. Render the shape at the viewer's own locally tracked pointer position; pointer motion goes to the host as input (§7.2). To keep the host from baking its cursor into the video, set flag bit 2 in the `0x1c` offer (§3.9). Cache size is client policy (both cap at 64 entries).
* **Keeping the host sending cursor updates.** The host emits cursor rectangles only while it has an outstanding FramebufferUpdateRequest and re-arms after each rectangle. Both clients: (a) after any FBU that contained a cursor rectangle, send an **incremental 1×1 request** `03 01 00 00 00 00 00 01 00 01`; (b) also send it every 500 ms tick; (c) on every `0x451` layout (§10) send a non-incremental full-screen request `03 00 00 00 00 00 ff ff ff ff`; (d) the first full-screen request is sent right after the media offer (§3.8). The 1×1 region is deliberate: a full-screen incremental request makes the host push video over TCP and destabilises the RTP stream (I). Do not send `0x09` (see §13).
* Native Screen Sharing.app also sends AutoFrameBufferUpdate `0x09`; [D] requires it, I and P do not (§13).

---

## 9. Clipboard ("autopasteboard") [PI]

There are two directions and one rich payload message. No file transfer exists in either client or in [D]; P's README states it is not supported.

| Message | Dir | Bytes | Notes |
|---|---|---|---|
| `0x15` AutoPasteboard | C→S | `15 00 00 01 00 00 00 00` | the selector byte (offset 3) is 1 = start monitoring the host pasteboard and push changes; I reports the host rejects 2, so only 1 is useful. [D] says 1 start, 2 stop. Send once per session |
| `0x0b` ClipboardRequest | C→S | `0b 00 00 00 00 00 00 00` | **exactly 8 bytes** (a 9th byte is parsed by the host as the next message and breaks all further requests). Bit 0 of byte 1 = 1 asks for metadata only ("promise"), 0 asks for the full data. Send once at session start, then after every `0x14 cmd 2` |
| `0x14` MiscStatus cmd 2 | S→C | `14 00 00 04 00 01 00 02` | host pasteboard changed; reply with `0x0b` |
| `0x1f` ClipboardSend | both | header + zlib body (below) | host to viewer for changes/requests; viewer to host to set the host pasteboard |

Why not `0x06` ClientCutText: the host writes it only to the legacy scrap, so modern apps do not see it; use `0x1f` [I].

**`0x1f` layout.** 16-byte header: `1f 00 <promise byte> 00 <u32 reserved = 0> <u32 uncompressedSize> <u32 compressedSize>` then `compressedSize` bytes of a zlib stream (sync-flushed, may lack an end marker: inflate incrementally and accept a truncated end). If the compressed payload does not fit one record it continues in the following records: **only the first record has the 16-byte header; continuation records are bare payload with no type byte**; reassemble until `16 + compressedSize` bytes (truncate any excess). Inner archive after inflation:

```
u32 itemCount
per item:
  u32 utiLen || uti (UTF-8)
  u32 reserved (0)
  u32 aliasCount
    per alias: u32 nameLen || name || u32 valueLen || value
  u32 dataLen || data
```

An empty pasteboard is `uncompressedSize = 0` (a 7-byte deflate stream that inflates to nothing): treat a zero-length archive as "no items". Verified example in §12.8.

**Flavors and choice.**
* Host to viewer: text first. Preference used by P: `public.utf8-plain-text`; else any `public.*text*` flavor (a UTF-16 flavor decoded as UTF-16); else `com.apple.traditional-mac-plain-text` (bytes as Latin-1/Mac text). If no text: `public.png`, then `public.tiff` (P converts TIFF to PNG). Observed aliases on text items: `com.apple.ostype` = `utf8`, `com.apple.nspboard-type` = `NSStringPboardType`, `public.mime-type` = `text/plain;charset=utf-8`. The host often attaches several text flavors plus a rendered image to rich text.
* Viewer to host: one item, no aliases: `public.utf8-plain-text` with the UTF-8 bytes, or `public.png` with PNG bytes. Line endings: the host uses LF; P normalises CRLF to LF in both directions.
* Disagreement on UTF-16: [D] says the host's `public.utf16-plain-text` data is big-endian; P decodes a flavor name containing `utf16` as little-endian unless the name also contains `external`. Prefer the UTF-8 flavor, which accompanies text in all observed cases.
* Echo suppression is client policy (P keeps fingerprints of both sides; polls the local clipboard every 500 ms; size limits 8 MiB text and 32 MiB image).
* Large outbound payloads: neither client splits an outbound `0x1f` over several records; P would exceed the record body limit (§2.4). Whether the host accepts a multi-record client-to-host `0x1f` (the same continuation rule as host-to-viewer) is unverified.

---

## 10. Dynamic resize and layout changes

### 10.1 Sequence [PI]

1. The viewer (after its own debounce: P 500 ms; I 500 ms plus a 32-px minimum change per axis and a 2.5 s minimum interval between requests, minimum width 640) sends a full dynamic `0x1d` (§3.4) with the new logical size and backing scale. It must carry the dynamic flag, display type 4, the `7` field, valid mode indexes, max size and a populated mode table; a bare descriptor is not a resize request. I additionally sends a non-incremental full-screen FramebufferUpdateRequest and keyframe requests right after.
2. The host answers with a FramebufferUpdate containing a **`0x451` AppleDisplayLayout** rectangle (§10.2).
3. If the **backing size changed** compared with the previous layout (the first layout is not a change), the viewer **must re-send the media offer `0x1c`** (§3.9). P and I re-send the same offer bytes layout with the **same keys and SSRCs** (only the UUID changes, since a new one is generated per send) and then request keyframes. Without the re-offer the host stops sending video after the layout (stall). The re-offer's answer arrives as another 1010 rectangle; the layout size is authoritative.
4. The host restarts its encoder at the new canvas: a **new group of SSRCs**, new in-band VPS/SPS/PPS, a new IDR. The viewer adopts the new group (§4.5), discards the old parameter sets, and restarts its decoder.
5. **On every `0x451`**, including layouts with no geometry change (login window, lock, user switch), send a non-incremental full-screen FramebufferUpdateRequest to re-arm the cursor sender (§8).

No TCP reconnect, no re-authentication, no re-key, and the UDP flows continue ([D], I, P).

### 10.2 `0x451` AppleDisplayLayout (encoding 1105) [PI parse offsets; D layout differs]

Rectangle header (12 bytes, values ignored) + payload `u16 length || data`. Offsets in `data` as both parsers use them:

| Offset | Size | Field |
|---|---|---|
| 0 | 2 | version (observed 5) |
| 2 | 2 | scaled (logical) width |
| 4 | 2 | scaled height |
| 6 | 2 | backing (pixel) width |
| 8 | 2 | backing height |
| 10 | 4 | `ffffffff` sentinel |
| 14 | 4 | flags (a bit meaning "can be modified" per [D]) |
| 18 | 2 | display count `n` |
| 20 + 56·i | 56 | display record |

Display record (56 bytes): `f64 horizontal scale (1.0 = 3ff0000000000000)`, `f64 vertical scale`, `u32 displayID` (offset 16), logical rectangle as four `u16` in order **top, left, bottom, right** (offset 20), pixel (backing) rectangle in the same order (offset 28), then 20 bytes of trailing data (a display-flags word, and the pixel format: bits per pixel, depth, big-endian flag, true-colour flag, red/green/blue max `u16`s and shifts). Rectangles with right ≤ left or bottom ≤ top are skipped.

HiDPI: backing = 2 × scaled for a Retina request. With several physical displays (curtain mode off) the host reports one combined backing canvas plus one record per display; I crops the canvas per monitor with these rectangles. A layout reported smaller than requested (host cap) must be obeyed.

[D!] [D] describes the same message as `u16 payloadLen, u16 version, u32 current_display, u32 flags, u16 flag_word` then records. That does not match the offsets both working parsers use (scaled/backing sizes at offsets 2..9 of the data). Use the table above. Both parsers read the rectangle orders as (y0, x0, y1, x1); [D] writes `x, y, w, h`. P's test places a 1440 high / 2560 wide display with 1440 at offset 32 and 2560 at offset 34 of the record, consistent with (top, left, bottom, right).

---

## 11. Keepalive, timeouts, reconnect and teardown

### 11.1 Steady-state traffic

* Every 500 ms (viewer): audio-port RTP keepalive, RTCP RR (+SR every 5 s) on UDP; 1×1 incremental FramebufferUpdateRequest on TCP (§4.3, §5.1, §8).
* Host to viewer: `0x14` status messages; cmd 12 about every 2.1 s when the capability mask (§3.3) enables it; neither client uses it for liveness. cmd 2 = clipboard changed; cmd 11 = user session changed; cmd 4 seen repeatedly, meaning unknown.
* The writes on the control connection double as a liveness probe: P sets the TCP user timeout to **25 s** so a vanished host or network is detected instead of waiting for the kernel's retransmit limit (~15 min).

### 11.2 Timeouts and retries (client values)

| Item | Value | Source |
|---|---|---|
| TCP connect, read, write | 15 s | P |
| warm-up connection: connect / read | 10 s / 5 s; then wait ≈1.4 s | P, I |
| SessionSelect presence peek | ≈1.5 s (P), 2 s (I) | |
| wait for share/alt acknowledgement | 60 s | P, I |
| wait for the 1103 re-key | 10 s (I) / socket timeout 15 s (P); if absent: server is rate-limiting, wait 10 to 15 s | |
| wait for offer answer | 5 s per attempt; degenerate answer: re-send offer every 200 ms, up to 16 times | P, I |
| first video packet after the answer | 15 s (P) | |
| burst gathering (I) | wait for at least 100 packets up to 2 s, then 0.3 s settle; if starved (no RTP or no parameter sets) tear the connection down and redo the whole handshake, up to 3 attempts, 0.8 s apart | I |
| stall (no decoded picture) | keyframe requests after 3 s, decoder reset after 8 s (P); soft-dead after 5 s (I) | |

If media never arrives although the TCP side negotiated, both clients blame a firewall/VPN blocking UDP 5900 and 5901, or (I) a wedged host-side agent that needs Screen Sharing toggled off and on.

### 11.3 Reconnect (P, UI policy)

Delay starts at 1 s and doubles to a 30 s ceiling; the backoff only resets once video arrives; give up after 10 minutes with no video. Credentials failures, host policy errors, a host without High Performance and a host-ended session (clean TCP close) are not retried. A new session starts from the beginning of §3 (warm-up, auth, everything).

### 11.4 Teardown

There is no goodbye message in the protocol. Both clients close the control TCP connection with an **abortive close (RST, linger 0)**; I measured that the host tears down its encoder in milliseconds that way versus ~75 s waiting for FIN handling, and notes Apple's own viewer closes the same way. After close, the UDP ports are released so a new session can bind them; the fixed ports make one session per client machine the limit. The host side ends the session by closing TCP (the Mac's user ended sharing or logged out): the read fails with end-of-file.

---

## 12. Byte-level test vectors

Source: P `src/interop_tests.rs` (vectors generated by I's reference implementation from fixed inputs, so they pin P to I) and P's unit tests; plus the author's own constructions where marked **(derived)**. Every item marked **verified** was recomputed by the author with an independent implementation and matched byte for byte. No vector exists in either repository for SRP/legacy authentication, the 0x1c answer parse against a live host, or the cursor/clipboard against live captures; there is no capture data in either repository.

### 12.1 SRTP (AES-256-CM, HMAC-SHA1-80) **verified**

Key blob (46 bytes) = bytes `00 01 02 ... 2d`. Derived session values (derived):

| Label set | Cipher key (32) | Auth key (20) | Salt (14) |
|---|---|---|---|
| SRTP (labels 0,1,2) | `0e674e2db90fd074b7d117ff27482569aa7704a12a1a9bda69d33fcc7f96db40` | `db98d1dedda0ab3e59c2048a813e92d6061c78c2` | `2b6df10e137f6004526eda8495d9` |
| SRTCP (labels 3,4,5) | `9004e1799c7d6328215061142f155dbb404094381cd0399cf80eb78d123cad36` | `446c8d87910691569dc87926cc4ba447c91473d9` | `75df1762c998d13b9fd183f442bf` |

Sender: SSRC `11223344`, payload type 101, payload `00 68 34 00`, packet index 0 then 1, RTP timestamp 0 then 480.

| Packet | Expected bytes |
|---|---|
| index 0 | `806500000000000011223344e61ff78171622103f46bf9f375ef` |
| index 1 | `80650001000001e0112233442472631bdd1dc1bd4d9cf1d365d5` |

(Decrypting the index-1 packet with the same blob yields SSRC 0x11223344, seq 1, PT 101, payload `00683400`.) Rollover (P): a sender starting at index 0xfffe produces seq 0xfffe, 0xffff, 0, 1 and the receiver's extended sequence becomes 0x00010001.

### 12.2 Re-key unwrap and record layer **verified**

* `wrapKey` = bytes `10 11 ... 1f`.
* Re-key payload (36 bytes): `00000001f39ebcb1c9015b786c0d98dccd780bd82903f3e55692697a3b10bbaeaab20ac1`
* Result: `contentKey` = bytes `64 65 ... 73` (`6465666768696a6b6c6d6e6f70717273`, i.e. 100..115) and `contentIV` = bytes `c8 c9 ... d7` (`c8c9cacbcccdcecfd0d1d2d3d4d5d6d7`, i.e. 200..215). (The IV was computed by the author; the published test only asserts the key.)
* Sender with sequence 0: message `0400000100000061` (8 bytes) gives, on the wire,
  `0020b9240a240eb5b5e0533f37f46b64c974776d981fda19bff1e3e47a46836f8a17`
  (`ctLen` 0x20 = 32: 2 + 8 + 2 pad + 20 MAC).
* Next record, sequence 1 (CBC chaining continues), message = 40 bytes of `78` ("x"):
  `0040a4a57000855917519acce2d6c5af24776e85c012b42cffa32c4b73e3c6285fe202c9d74dd4309368957046c26e34e31a698f6d0db2b49bd8c9a3f8123f470d6d`
* A receiver must decode both in order with one persistent CBC context; it must also accept a record whose counter is 3 ahead of expected (the first record created with counter 3 decodes and sets expected to 4).

### 12.3 RTCP and SRTCP **verified**

Sender SSRC `aabbccdd`, media (target) SSRC `01020304`, FIR sequence number 7.

| Item | Plaintext (before SRTCP) |
|---|---|
| keyframe request, default compound "empty RR + FIR + PLI + legacy FIR" | `80c90001aabbccdd` `84ce0004aabbccdd0000000001020304 07000000` `81ce0002aabbccdd01020304` `80c0000101020304` (concatenated) |
| NACK for lost sequence numbers 100, 101, 103, 117, 140 (prefixed with empty RR) | `80c90001aabbccdd81cd0005aabbccdd010203040064000500750000008c0000` |
| LTR ack, DONL 0x1234 | `80cc0003aabbccdd0000000500001234` |
| receiver-report block layout | RR from SSRC 9 with one block {SSRC 0x11223344, fraction 0x40, cumulative lost 0x010203, extended seq 0x0001fffe, jitter 0x384, LSR 0xaabbccdd, DLSR 1.5 s = 0x00018000}: `81c900070000000911223344400102030001fffe00000384aabbccdd00018000` (derived) |

SRTCP key blob = bytes with value `(7·i + 3) mod 256`, i = 0..45 = `030a11181f262d343b424950575e656c737a81888f969da4abb2b9c0c7ced5dce3eaf1f8ff060d141b222930373e`; derived (SRTCP labels): cipher key `8270752381d441b000c6ce9b45ca301be1688fcc1f079fb4a555dce5f76e393e`, auth key `c9fcfa530efa1d049d8340ff7e0ebcf9c3788783`, salt `000535d5938ff3104b1772f2565f`.

| Input | SRTCP output |
|---|---|
| keyframe compound, SRTCP index 0 | `80c90001aabbccddf102c7a6d44d18b02b9e3ac6e4b100a82a0168497c4928ae84bfc52534aae5a266442f1eb3e99331800000006d09dc31795b00fa968e` |
| LTR ack, SRTCP index 1 | `80cc0003aabbccdd73321f1bfe80620d80000001fac37922258b4f79bafb` |

(Note the first 8 bytes stay in clear, then the encrypted remainder, then `80000000|index`, then the 10-byte tag.)

### 12.4 Cleartext prelude messages

| Message | Hex |
|---|---|
| ViewerInfo (66 bytes) | `2100003e0001000000020000000600000001000000000000000f0000000300000000b0000c0390000000000040000000000000000000000000000000000000000000` |
| `0x12` follow-up (SetEncryption cmd 1) | `120000010001000100000001` |
| SetEncodings (13 encodings, 56 bytes) | `0200000d000003f2000003f3000003ea0000000600000010000004500000044cffffff210000044d00000451000004530000045500000456` |
| toggle (SetEncryption cmd 2) | `1200000200010000` |
| FramebufferUpdateRequest, full screen, non-incremental | `030000000000ffffffff` |
| cursor poll, incremental 1×1 | `03010000000000010001` |
| KeyEvent Control_L down | `040100000000ffe3` |
| AutoPasteboard | `1500000100000000` |
| ClipboardRequest | `0b00000000000000` |

### 12.5 SetDisplayConfiguration, 1600×900 logical at 2.0 (308 bytes) **verified**

Name field text `pippin Virtual Display` (any text works). Hex:

`1d0001300001000100000000012870697070696e205669727475616c20446973706c61790000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000010000000443b8ba2f434fd17400000f00000008700000000000000007000500000c80000007080000064000000384404e0000000000000000000000000960000005dc000004b0000002ee404e0000000000000000000000000c80000007080000064000000384404e000000000000000000000000096000000546000004b0000002a3404e000000000000000000000000088a0000058600000445000002c3404e00000000000000000000`

Parsed: header `1d 00 0130 0001 0001 00000000`; descriptor size 296 (`0128`); name; flags at 0x7a = 1; type at 0x7e = 4; physical size f32 `43b8ba2f` (369.4545593261719) and `434fd174` (207.81817626953125); max 3840 and 2160; mode indexes 0 and 0; "rotations" 7; 5 modes of (pixel w, pixel h, logical w, logical h) = (3200, 1800, 1600, 900), (2400, 1500, 1200, 750), (3200, 1800, 1600, 900), (2400, 1350, 1200, 675), (2186, 1414, 1093, 707), each with refresh 60.0 (`404e000000000000`) and flags 0. Also from P's tests: a 1920×1080 request at scale 2 yields first mode 3840×2160 / 1920×1080; and P's window-sizing helper: pixels 5120×2880 at scale 1 stays within 3840×2160; pixels 2560×1440 at scale 2 gives logical 1280×720 and backing 2560×1440.

### 12.6 Media offer payload (derived; the video description matches the hand-written byte layout in P's own test by inspection)

* Video description (field-5 contents) for SSRC 5, LTR on, tile count 4 (239 bytes): `080510011a7f087b120a0801100118c387032000120a0801100218c387032000120a0801100118c387032000120a0801100218c3870320001a49464c533b4d533a2d313b4c463a2d313b4c54523b43414241433b504f533a303b454f443a313b4854533a323b52523a333b41523a31362f392c352f383b58523a31362f392c352f383b20011a5e0864120a0801100118c387032000120a0801100218c3870320001a40464c533b4c463a2d313b504f533a353b454f443a313b4854533a323b52523a333b504f53453a343b41523a31362f392c352f383b58523a31362f392c352f383b200e30043801403f48016001`
* Audio description for SSRC 5, audio on: `08051000180020ffbc0128003000` (the `ffbc01` is varint 24191)
* Ten audio-tier entries (field 9, including their tag/length bytes): `4a0a08001080b489131880604a0b080010809bee02188080084a0908ea1f1000188080014a0508101084204a0b080010c0d1e123188080204a0b08001080dac409188080064a05080410e4324a0b080010808ece1c188080104a05080110ab024a0b08001080c2d72f18808040`
* Offer header facts verified by P's tests: for default options the flags word is `00000007`; alt session `00000005`; 30 fps `00000004` (alt or not); `bplist` magic at offset 0x80 and at 0x80 + A + 0x5c; total length A + V + 0xd8 + 4; the video key "v" starts at 0x80 + A.
* Answer parse test (synthesised): protobuf `08012a0c080520801428a00b30043800` (field 1 = 1; field 5 = {1:5, 4:2560, 5:1440, 6:4, 7:0}), zlib-compressed into the plist key `avcMediaStreamNegotiatorMediaBlob`, embedded anywhere in a larger byte string, yields canvas 2560×1440, 4 tiles, LTR off.

### 12.7 Encrypted pointer event **verified**

`contentKey` = bytes `64..73` (as in §12.2); buttons = 1 (left), x = 1234, y = 567. Plaintext block `00000000000000000000ff0104d20237`. Message: `10005a8e07a1cd34c75988f2edfd55ccc3b4`.

### 12.8 Clipboard `0x1f` (verified by inflating and comparing with the author's own archive)

Message for the text `héllo` LF `world` (12 UTF-8 bytes), one item `public.utf8-plain-text`:

`1f000000000000000000003600000036789c62606060646060102b284dcac94cd62b2d49b3d02dc849ccccd32d49ad286140009e8cc32b7372f2b9caf38b725200000000ffff`

Header: `1f 00 00 00 | 00000000 | 00000036 (uncompressed 54) | 00000036 (compressed 54)`; payload starts `78 9c`. The inflated archive (54 bytes) is `00000001 | 00000016 "public.utf8-plain-text" | 00000000 | 00000000 | 0000000c 68c3a96c6c6f0a776f726c64`. Deflate bytes differ between zlib implementations, so compare the inflated archive, not the compressed bytes. Reassembly test (P): a message split into 700-byte pieces (one 16-byte-header record, the rest continuation) is complete once `16 + compressedSize` bytes have accumulated.

### 12.9 FramebufferUpdate walk, derived from P's test (verify with any parser)

`00 00 0003` + three rectangles:

`000000030000000000000000000003f30002aabb000000000000000000000451004c0000050002d00a0005a000000000000000000001000000000000000000000000000000000000000000000000000000000000000005a00a0000000000000000000000000000000000000000000004000500100010000004500000000900000000`

Rect 1: encoding 1011, payload length 2 (`aabb`), skipped. Rect 2: encoding 0x451, payload length 76: scaled 1280×720, backing 2560×1440, display count 1, record whose pixel-rectangle bottom edge is 1440 (record offset 32) and right edge is 2560 (record offset 34). Rect 3: encoding 1104, header hotspot (4, 5), size 16×16, payload `cacheId 9, compressedLen 0` = a select of cached cursor 9.

### 12.10 HEVC RTP payload vectors (from P's test)

* Aggregation packet, DONL 7: `6001 0007 0003 4001aa 0003 4201bb` = VPS NAL `40 01 aa` and SPS NAL `42 01 bb`.
* Fragmentation of an IDR slice (type 19) in three packets with DONL 7: `62019300070102` (start), `620113000703` (middle), `620153000704` (end). Joined NAL: `26 01 01 02 03 04`. If the middle fragment is missing the NAL is dropped.
* Single NAL with DONL 8: `020100080909` becomes NAL `02 01 09 09`.
* First DONL of the unit above is 7.
* PPS probes (Annex-B-less PPS NAL bytes): `44 01 c1 72 86 0c 46 24` has tiles disabled, wavefront enabled; `44 01 c1 72 86 0c 42 24` has both disabled. PPS id is the first `ue(v)` after the 2-byte NAL header: payload bits `1...` = 0, `010...` = 1, `00111...` = 6.

### 12.11 Audio

AudioSpecificConfig `f8e65132e000`; a silent access unit is `00000000` and decodes to 480 stereo samples of zero.

### 12.12 Message-size checks

* ViewerInfo = 4 + 62 bytes (+ 12 for the follow-up) = 78 bytes when sent together.
* `0x1d` for 5 modes = 12 + 296 = 308 bytes, `message_size` = 304.
* `0x1c` = audioLen + videoLen + 220 bytes.
* RSA1 C1 = 654 bytes; C2 = 1080 bytes; S1 observed 1165 + 4 bytes.

---

## 13. Where the sources disagree (and what to follow)

"D" is the prose document `docs/apple_vnc_rfc.md` in I; it was derived from packet captures and static analysis of the macOS daemons, not from running either client. Where D conflicts with what both working clients put on the wire, follow the clients (they are proven to run against real hosts); the D claim is listed for completeness.

| # | Topic | D says | P / I code says | Follow |
|---|---|---|---|---|
| 1 | Prelude order and 0x1d/SetEncodings | After ServerInit: ViewerInfo, SetEncryption(1), optional SetMode, SetEncryption(2) in cleartext; `0x1d` and `0x02` are the first two **encrypted** messages (native capture) | Cleartext: ViewerInfo+follow-up, 100 ms, `0x1d`, `0x02`; wait for 1103; cleartext toggle; encrypted: `0x02`, `0x1c`, FBU request. (P `proto/handshake.rs`, I `proxy/protocol/negotiation.py`) | Clients' order |
| 2 | `0x1c` flags byte order | Host-endian, little-endian `07 00 00 00` (D §10.3) | Big-endian `00 00 00 07`; I's source records that the little-endian form leaves the cursor baked into the video; DS parses it big-endian (P `proto/offers.rs`, I `negotiation.py`, DS `libs/mode_adaptive.py`) | Big-endian |
| 3 | Offer/answer container | Offer blobs are zlib protobuf; server returns a `0x1c` answer message | Each offer is a binary plist wrapping a zlib protobuf (plist keys in §3.10); the answer arrives inside a FramebufferUpdate rectangle with encoding 1010, not as a `0x1c` message (I `session.py` comment; P `session/control.rs`) | Clients |
| 3a | Answer contents | D §8.8 describes a 0x3f2 announcement with base UDP port and stream count; implies SRTP material and SSRCs come from the exchange | Clients read only canvas width/height, tiles, LTR flag. SRTP keys and viewer SSRCs are **chosen by the viewer** in the offer; host SSRCs are learned from traffic; UDP ports are fixed at `P` and `P+1` | Clients |
| 4 | `0x09` AutoFrameBufferUpdate and cursor | Must be sent at start and at every `0x451` (and with a full-screen request) | I's code and comments say it must **not** be sent: it makes the host push ~800 packets/s of video over TCP on an idle screen and the cursor works without it; they poll with a 1×1 incremental request and send a non-incremental request on each `0x451`. P does the same | Clients (do not send `0x09`) |
| 5 | Record MAC / sequence strictness | Strict counter; MAC mismatch closes the connection | Accept counter in [expected−1, expected+5]; drop bad records without closing | Clients |
| 6 | `0x451` layout | `u16 len, u16 version, u32 current_display, u32 flags, u16 flag_word`, then 56-byte records with `x,y,w,h` rectangles | Data begins `version, scaledW, scaledH, backingW, backingH, 0xffffffff, flags, count`, 56-byte records with (top, left, bottom, right) rectangles (§10.2) | Clients' offsets |
| 7 | SRP challenge N | N is 512 bytes (grammar `%m`) | The `%m` length is 513: a leading `00` sign byte + 512 bytes; the 1165-byte total only fits that way (§1.4) | 513 bytes incl. sign byte |
| 8 | Legacy RSA1 + AES-ECB path (authtype 1) | not described | Used by both clients as fallback on hosts that do not take SRP (§1.5) | Implement as fallback |
| 9 | Encoding 0x3ea / 0x3f3 | 0x3ea = High Quality still codec; 0x3f3 = Multi-Variant Scaled tile codec on TCP | DS labels 0x3ea/0x3f2/0x3f3 as "RFBMediaStreamMessage 3/1/2"; clients just skip these rectangles (`u16 len \|\| bytes`) | Skip; use one table (Appendix A) |
| 10 | Tile height | 4 strips of 540 rows (4×540 = 2160) while quoting 3840×544 strips | Renderers stack tiles at the **decoded picture height** and clip the last one to the canvas (§4.7) | Decoded height |
| 11 | Pointer coordinate space | does not say | Both: backing (decoded canvas) pixels. F adds an option to rescale to ServerInit size (default off) | Backing pixels; see §14 |
| 12 | RTCP details | Native sends legacy FIR (PT 192), SDES, APP PT 204 subtype 5 with an incrementing counter; no PT 101 keepalive in the capture | Clients send the AVPF FIR + PLI + legacy FIR compound, RR every 500 ms, SR every 5 s, a PT-101 audio keepalive; the APP payload is the DONL (I's code and comments) | Clients |
| 13 | Re-offer keys | Native generates new session id, call id and keys per resize round | Clients reuse the same keys and SSRCs; host accepts | Reuse works |
| 14 | ViewerInfo structure and capability bits | `u16 version, u16 app id, version strings, 32-byte bitmap`; bits {0,2,3,20,30,31,32,35,81} | `u16 version=1`, seven `u32` (app id 2, app version 6.1.0, OS version 15.3.0), mask with also bit 21 set (§3.3) | Clients' bytes |
| 15 | LTR flag field 2 | n/a | I ties field 2 of the video description to the LTR flag; P keeps it 1 (RTCP feedback allowed) | Either works |
| 16 | Audio packet duration | n/a | I: 20 ms per packet; ~100 packets/s and 480 samples at 48 kHz mean 10 ms (§6) | 10 ms |
| 17 | `SetEncryption` semantics | command 1 = start encryption, command 2 = stop | Command 1 is a fixed 12-byte prelude message; command 2 is the cleartext "enter record layer" signal (§3.7) | Clients |
| 18 | Wrap-key rotation on later re-keys | Next re-key is unwrapped with the previous content key | Not implemented; later 1103 rectangles are ignored | Open (§14) |
| 19 | Retransmission | both AVPF-style and native-style feedback are said to be accepted | P README: host does not retransmit; I (H.264 path): LAN retransmits arrive within a few ms | Open (§14) |
| 20 | Clipboard UTF-16 byte order | `public.utf16-plain-text` is big-endian | P decodes it as little-endian (unless the flavor name contains `external`) | Prefer UTF-8 flavor |
| 21 | Internal contradictions in I's comments | — | AutoPasteboard: a docstring in `protocol/clipboard.py` gives the selector as 2 for enable while its builder and the session send 1 (`15 00 00 01 …`); comments in `proxy/input.py` number the share-console command 1 while the builder uses command 0 for share and 2 for alt | Use the bytes in this document (they match P) |

---

## 14. Open questions / uncertainties

Ordered roughly by how likely they are to block an implementation.

1. **HEVC 4:4:4 hardware decode on the target device.** Everything known about decoding is from desktop systems: macOS VideoToolbox (I) decodes the stream to `'444f'`, Linux uses FFmpeg (P) with CUDA/VAAPI or CPU. Whether the target Apple device's hardware decoder accepts HEVC RExt 4:4:4 8-bit is not covered by either source. The fallback is the H.264 4:2:0 bank (§4.8), which is described only by I/F, was reverse-engineered mostly from captures plus a software decoder, and has two quirks (a non-NAL config packet and a 9-frame reference set).
2. **SRP has no test vector.** Both clients implement the same formulas but neither repository contains a challenge/response capture or fixed-input vector. Two details are unresolved: (a) `u` and `M1` hash `B` as received while `A` and `S` are padded to 512 bytes (what if the host sends a shorter B?); (b) server proof `M2` is never verified by anyone. A 4096-bit modular exponentiation and PBKDF2-SHA512 at up to 10⁶ iterations are needed (typically tens of thousands). Username normalisation and encoding beyond UTF-8 are untested.
3. **Order of the cleartext prelude.** Both clients put `0x1d`/`0x02` in cleartext before the re-key; D shows the native app doing it encrypted. Only the clients' order has been verified against real hosts; the D order might be equally valid but is unverified.
4. **Which keyframe request works, and whether recovery can be cheaper than an IDR.** P defaults to sending FIR + PLI + legacy FIR together because it never measured them separately; whether the host answers a PLI with an LTR-referenced P picture is undemonstrated (P and I both say so). The base-tile-only IDR means recovery has to wait for an IDR on tile 0.
5. **NACK/retransmit support** is contested (§13 #19). P measures it and adapts; an implementation should do the same or skip NACK.
6. **Tile geometry rule** (`roundUp16(ceil(H/4))`) is inferred from two data points. Prefer the decoded picture height, and confirm against the answer's canvas size and the `0x451` layout.
7. **Pointer mapping.** Backing pixels are used by both clients, but there is a variant in F that uses ServerInit-sized coordinates; D says nothing. Verify at scale 2.0 that the pointer lands correctly, and re-check after a resize.
8. **Later re-keys.** Whether the host ever sends a second 1103 rectangle mid-session, and whether the keys then rotate as D claims (new key becomes both the content key and the next wrap key; counters not reset), is untested.
9. **Large outbound clipboard messages.** Neither client splits a client-to-host `0x1f` across records; P's record sealer would overrun its length field for a message above 65 498 bytes. The host's acceptance of continuation records from the viewer is unverified.
10. **Unknown rectangles and fields.** Encodings 1100/1101 (0x44c, 0x44d) are advertised with no known meaning; payloads of 1010/1011/1002 beyond the length prefix and the answer's other protobuf fields; `0x14` cmd 4 and the whole cmd space; the 4 unknown bytes at offset 8 of the SessionSelect prompt and the bits of its flag word beyond 0 and 2; the `0x1c` flags bit 3; ViewerInfo bits 30, 31, 32, 35, 81; the trailing 20 bytes of each `0x451` record (partly a pixel format).
11. **Alt (separate) session behaviour** has not been exercised end to end by I (its author's account used a console user), and P's alt mode depends on the host agent. Display routing for the alt user (the `reserved = 7` field) is argued to be a no-op.
12. **Curtain/no-curtain mode** (omitting `0x1d`) is described by I only; its effect on privacy, and whether `0x1d` always blanks the physical screen, is not independently confirmed.
13. **Host cap and fallbacks.** 3840×2160 backing is the observed cap on test panels; other hosts may differ, and the fallback geometry for an oversized request is host chosen. HDR mode flag (mode flags bit 0) is set by I but untested.
14. **SRTP replay protection** is not implemented by either client (only per-SSRC ROC tracking).
15. **Host version coverage.** P requires macOS 14 or later on Apple silicon with High Performance enabled; I describes SRP as the path of newer macOS releases (15 and later) and keeps the legacy path for older hosts. Exact version thresholds are not established.
16. **Rate limiting.** After a failed or aborted handshake the host sometimes withholds the re-key; both clients advise waiting 10 to 15 s. The exact rule is unknown.
17. **Audio:** 10 ms versus 20 ms framing (§13 #16) does not change decoding, but the playout buffer targets (P: 40 ms prime, 100 ms max) are P's own.
18. **Implementation note (not from the sources):** the viewer must bind UDP ports 5900 and 5901 locally; on a platform where those are restricted or already used (for instance by the system's own Screen Sharing), this is a design constraint. Both sources treat the local ports as fixed and equal to the host's.

---

## Appendix A. Registries

### A.1 Client-to-server message types

| Type | Name | Sent by clients? | Section |
|---|---|---|---|
| 0x00 | SetPixelFormat (standard) | no | |
| 0x02 | SetEncodings | yes (twice) | 3.5 |
| 0x03 | FramebufferUpdateRequest | yes | 3.8, 8 |
| 0x04 | KeyEvent (X11 keysym) | yes | 7.1 |
| 0x05 | PointerEvent (plain) | no (works as an alternative) | 7.2 |
| 0x06 | ClientCutText | no | 9 |
| 0x08 | ScaleFactor | no [D] | 3.12 |
| 0x09 | AutoFrameBufferUpdate | no [D] | 3.12, 13 |
| 0x0a | SetMode | no [D] | 3.12 |
| 0x0b | ClipboardRequest | yes | 9 |
| 0x0d | SetDisplay | no [D] | 3.12 |
| 0x10 | EncryptedEvent (pointer) | yes | 7.2 |
| 0x12 | SetEncryption (cmd 1 follow-up, cmd 2 toggle) | yes | 3.3, 3.7 |
| 0x15 | AutoPasteboard | yes | 9 |
| 0x1a | SetKeyboardInputSource | no [D] | 3.12 |
| 0x1c | MediaStreamOptions (media offer) | yes | 3.9 |
| 0x1d | SetDisplayConfiguration | yes | 3.4, 10 |
| 0x1f | ClipboardSend | yes | 9 |
| 0x21 | ViewerInfo | yes | 3.3 |
| (no type byte) | SessionSelect answer: `u16 len \|\| body` | yes | 3.2 |

### A.2 Server-to-client messages

| Type | Name | Section |
|---|---|---|
| 0x00 | FramebufferUpdate (carries only the pseudo-encodings below on TCP in HP mode) | 3.6, 8, 10 |
| 0x02 | Bell (ignored) | |
| 0x14 | MiscStatus | 3.12, 9, 11 |
| 0x1f | ClipboardSend | 9 |
| `00 4a 00 01 …` | SessionSelect prompt (not RFB; 76 bytes after ServerInit) | 3.2 |

### A.3 Encodings seen in rectangles

| Decimal | Hex | Name | Payload | Section |
|---|---|---|---|---|
| 1010 | 0x3f2 | media announcement / offer answer container | `u16 len \|\| bytes` | 3.11 |
| 1011 | 0x3f3 | sibling | `u16 len \|\| bytes` (skip) | 3.5 |
| 1002 | 0x3ea | | `u16 len \|\| bytes` (skip) | 3.5 |
| 1103 | 0x44f | re-key | 36 bytes | 2.2 |
| 1104 | 0x450 | cursor image | `u32 id, u32 len, zlib` | 8 |
| 1105 | 0x451 | display layout | `u16 len \|\| data` | 10.2 |
| 1107 | 0x453 | vendor keysyms | `u16 len \|\| bytes` (22 bytes observed: `0014 0001 0004 1008fd00 1008fd01 1008fd02 1008fd03`) | 7.1 |
| 1109 | 0x455 | keyboard input source | `u16 len \|\| bytes` (D: `u16 prefix, u16 1, u32 flags, u16 idLen, id`; example id `com.apple.keylayout.ABC`) | |
| 1110 | 0x456 | device info | `u16 len \|\| bytes` (D: model string `hw.model` and colour strings) | |
| 6, 16, -223 | | zlib, ZRLE, DesktopSize | standard RFB; never received in HP mode | |

### A.4 Quick reference numbers

| Item | Value |
|---|---|
| TCP port | 5900 |
| UDP ports (local = remote) | 5900 audio+RTCP, 5901 video+RTCP |
| Version banner | `RFB 003.889\n` |
| Security type used | 33 (0x21) |
| ClientInit byte | 0xC1 |
| Video PT / audio PT | 100 / 101 |
| Video clock / audio clock | 90 kHz / 48 kHz |
| SRTP | AES_256_CM + HMAC_SHA1_80, 46-byte blobs (32 key + 14 salt) |
| Control channel | AES-128-CBC + plain SHA-1, record `u16 ctLen` |
| Offer message version | 3; flags 0x00000007 big-endian |
| Tiles | 4 horizontal strips, consecutive SSRCs, lowest = top; IRAP only on tile 0 |
| Tick | 500 ms; SR every 5 s; punch every 100 ms |
| Max backing canvas requested | 3840×2160 |

## Appendix B. End-to-end timeline (what both working clients do)

```
viewer                                                        host (Mac)
------                                                        ----------
bind UDP P and P+1; start 100 ms punch loop (1-byte 00 datagrams to host P, P+1)
[optional] TCP #1: banner exchange, read type list, close, wait ~1.4 s
TCP #2 connect                                                
  <-- "RFB 003.889\n"                                         
  --> "RFB 003.889\n"
  <-- 04 1e 21 24 23   (type list)
  --> 21 00 00 00 0a 01 00 "RSA1" 00 00 00 00                 (RSA1 init)
  <-- u32 len, 00 01 00 00 n DER-RSA2048-pubkey
  --> C1 (654 B: RSA-encrypted identity)                      SRP path
  <-- S1 (~1165 B challenge)    [short reply => legacy path on a new TCP connection]
  --> C2 (1080 B: A, M1, options echo)
  <-- S2 (M2, server random), u32 result = 0
  --> 0xC1 (ClientInit)
  <-- ServerInit
  [if peek shows 00 4a 00 01: SessionSelect (cmd 0 share / cmd 2 alt on a fresh authenticated connection)]
  --> ViewerInfo + 12-byte 0x12 follow-up
  (100 ms)
  --> 0x1d SetDisplayConfiguration (virtual display, dynamic flag)
  --> 0x02 SetEncodings (13 encodings)
  <-- [0x14 ...] FBU{ 1103 re-key (36 B) [, 1010 / 1011 blobs] }   -> unwrap content key + IV
  --> 12 00 00 02 00 01 00 00   (toggle; cleartext)  ... everything after is record-layer
  (200 ms)
  --> [rec] 0x02 SetEncodings
  --> [rec] 0x1c offer (keys, SSRCs, plists)
  --> [rec] 0x03 FBU request, full, non-incremental
  <-- [rec] FBU{ 1010 answer (canvas WxH, tiles, ltrp) , 1104 cursor, 1105 layout ... }
        [degenerate canvas: re-send 0x1c every 200 ms up to 16 times]
  <== UDP 5901: SRTP video (4 SSRCs, VPS/SPS/PPS + IDR burst) ; UDP 5900: SRTP audio + RTCP
  --> [rec] 0x15 (mode 1), 0x0b (request)
every 500 ms:   audio PT-101 keepalive RTP + RTCP RR (+SR every 5 s) to host:5900; 1x1 incremental 0x03 on TCP
on loss:        compound RTCP (RR + FIR + PLI + legacy FIR) to host:5900; LTR ack (APP) to host:5901
on resize:      --> 0x1d  <-- 0x451  --> 0x1c (same keys)  <== new SSRC group + new parameter sets + IDR
teardown:       abortive TCP close (RST); no goodbye message
```
