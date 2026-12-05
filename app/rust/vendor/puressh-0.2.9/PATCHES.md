# Local patches to `puressh` 0.2.9

All patches below are applied to the vendored copy in this directory. They are
**not compiled, not tested, not formatted** in this workspace — see
[`VENDORED.md`](VENDORED.md#status). Line numbers are post-patch positions in
the vendored files; the original upstream line numbers are given as
`upstream:N` where they help identify the hunk.

The patch set is limited to five files:

| File | Purpose |
| --- | --- |
| `src/hazmat/transport/packet.rs` | persistent authentication state for delayed compression; per-direction rekey epoch reset |
| `src/hazmat/transport/runner.rs` | split NEWKEYS installation into independent transmit / receive halves; expose deferred transmit install |
| `src/driver/client.rs` | new incremental `handle_input_one`; apply transmit switch after NEWKEYS is encoded |
| `src/driver/server.rs` | same transmit-switch ordering as the client |
| `src/client.rs` | adapt tests that drive `KexRunner` directly |

---

## 1. `src/hazmat/transport/packet.rs`

### 1a. `compress_authenticated` field — line 124

```
compress_authenticated: bool,
```

Added to `PacketCodec`; initialised to `false` in `PacketCodec::new()`
(line 176) and set to `true` only by `activate_compress()` (line 319).

Rationale: whether a freshly installed compressor should start compressing is
a property of the *transport session's authentication state*, not of the
algorithm that happens to be installed. The previous code inferred it from the
outgoing compressor (`self.outbound_compress.name() != "none" &&
self.outbound_compress.active()`), which is wrong in a specific, reachable
sequence:

- Initial KEX negotiates `none`.
- Authentication succeeds, so `activate_compress()` runs on a `"none"`
  compressor that therefore carries no activation state.
- A re-KEX negotiates `zlib@openssh.com` (RFC 4253 §6.2: the compressor object
  is replaced and its dictionary reset on every KEX). The old inference sees
  `name() == "none"` and installs the new compressor **inactive**, so the peer
  starts sending compressed payloads that this side reads as raw payloads.
  The same happens in the other direction for `install_inbound_decompress`.

`compress_authenticated` fixes both directions and additionally preserves the
RFC 4253 §6.2 / OpenSSH `zlib@openssh.com` rule that a delayed compressor
negotiated *before* authentication stays a pass-through.

### 1b. `install_outbound_compress` / `install_inbound_decompress` — lines 294, 305

```rust
pub fn install_outbound_compress(&mut self, mut c: Box<dyn Compress>) {
    if self.compress_authenticated {
        c.activate();
    }
    self.outbound_compress = c;
}
```

(and the symmetric body at 305 using `inbound_decompress`). Doc comments were
rewritten to state the RFC 4253 §6.2 dictionary-reset rule and the reason the
activation state comes from the persistent flag.

### 1c. `activate_compress` — line 318

```rust
pub fn activate_compress(&mut self) {
    self.compress_authenticated = true;
    self.outbound_compress.activate();
    self.inbound_decompress.activate();
}
```

This is the single point that records "the transport is authenticated"; it is
called from `ClientDriver::notify_auth_success` and
`ServerDriver::notify_auth_success`.

### 1d. Per-direction epoch reset — lines 238, 247

```rust
pub fn reset_outbound_epoch(&mut self) {
    self.bytes_out = 0;
    self.seq_out_base = self.seq_out;
}

pub fn reset_inbound_epoch(&mut self) {
    self.bytes_in = 0;
    self.seq_in_base = self.seq_in;
}
```

RFC 4253 §9: the traffic counters that feed rekey policy are per-direction and
restart when that direction's keys change. `reset_rekey_epoch` (both
directions at once) is kept unchanged for callers that still want it, but the
two directions now switch at different moments (see patch 2), so a combined
reset would open the *receive* epoch before the receive keys are installed.
`traffic` (lifetime totals) is deliberately still not reset.

### 1e. Regression test `authenticated_rekey_from_none_activates_delayed_compression` (lines 1337–1378)

Pins the `"none"` → `"zlib@openssh.com"` post-authentication re-KEX activation
and a real encode/decode round-trip through the fresh compressor.

The intermediate pre-auth step installs plain `"zlib"` and asserts the
compressor is **active**: `ZlibCompress::active` returns `true`
unconditionally (`src/hazmat/compress/zlib.rs:214-218`), so `"zlib"` compresses
from the first packet. Only `"zlib@openssh.com"` is the delayed variant. The
post-auth activation assertions, the `none` epoch in between, and the
round-trip frame-size assertion are unchanged.

---

## 2. `src/hazmat/transport/runner.rs`

### 2a. `KexAdvance` gains two fields — lines 65, 71

```rust
pub outbound_after_newkeys: Vec<Vec<u8>>,
pub install_outbound: bool,
```

- `outbound_after_newkeys`: frames that must be encoded with the **new**
  transmit keys (first-KEX `SSH_MSG_EXT_INFO`), because they logically follow
  NEWKEYS.
- `install_outbound`: this call queued our own NEWKEYS; the caller must encode
  everything in `outbound` with the old keys, then call
  `install_pending_outbound`, then encode `outbound_after_newkeys`.

The order matters because the runner cannot encode: it returns payloads and
the caller's codec frames them. Installing the transmit cipher inside
`on_packet` would make the caller encode its own NEWKEYS with the new keys,
which the peer cannot read (RFC 4253 §7.3: NEWKEYS is the last packet under
the old keys).

### 2b. `pending_out_install` field — line 313, init 392, cleared 463, set at 1049 / 1188 / 1289 / 1337

Private flag recording "NEWKEYS queued, transmit install still owed". Reset by
`KexRunner::restart` so an aborted re-KEX cannot leave a stale install
pending.

### 2c. The four NEWKEYS sites no longer install anything

`handle_kex_init_message` (server ECDH), `handle_kex_reply_message` (client
ECDH_REPLY), `handle_gex_init`, `handle_gex_reply` previously ended with

```rust
self.sent_newkeys = true;
self.maybe_install(codec)?;
self.advance_after_send_newkeys();
```

and now end with

```rust
self.sent_newkeys = true;
self.pending_out_install = true;
self.advance_after_send_newkeys();
Ok(KexAdvance { outbound, install_outbound: true, ..KexAdvance::default() })
```

Their unused `codec: &mut PacketCodec` parameter was removed, along with the
corresponding arguments in `on_packet`'s dispatch (lines 590, 595, 615, 619).
Both the client and the server flow through these four functions, so the
initial handshake and a server-side re-KEX get the same treatment.

### 2d. `handle_peer_newkeys` installs only the receive direction — line 1356

```rust
self.peer_newkeys = true;
self.install_inbound_dir(codec)?;
self.phase = Phase::Completed;
...
adv.outbound_after_newkeys.push(ext.encode());
```

The peer's NEWKEYS packet has already been decrypted with the old receive
keys before this function runs, so the receive switch can and must happen
immediately: the next packet on the wire is protected by the peer's new keys.
The transmit direction is *not* touched here — our own NEWKEYS may still be in
`outbound`, unencoded.

First-KEX `EXT_INFO` moved from `adv.outbound` to `adv.outbound_after_newkeys`
because RFC 8308 §2.3 places it after NEWKEYS; with the deferred transmit
install it must be framed with the new keys.

### 2e. `maybe_install` replaced by three functions — lines 1393, 1429, 1468

```rust
fn install_outbound_dir(&mut self, codec: &mut PacketCodec) -> Result<()>
fn install_inbound_dir(&mut self, codec: &mut PacketCodec) -> Result<()>
pub fn install_pending_outbound(&mut self, codec: &mut PacketCodec) -> Result<()>
```

`install_outbound_dir`: derive keys → role-mapped `DirKeys` (`Client` uses
`c2s`, `Server` uses `s2c`) → `build_cipher_mac` → `codec.install_outbound` →
negotiated compression name → `compress_by_name` → `install_outbound_compress`
→ strict-KEX `reset_outbound_sequence()` → `reset_outbound_epoch()`.

`install_inbound_dir`: symmetric (`Client` uses `s2c`, `Server` uses `c2s`,
`decompress_by_name`, `install_inbound_decompress`, `reset_inbound_sequence`,
`reset_inbound_epoch`).

`install_pending_outbound` is the public, idempotent entry point:

```rust
pub fn install_pending_outbound(&mut self, codec: &mut PacketCodec) -> Result<()> {
    if !(self.sent_newkeys && self.pending_out_install) {
        return Ok(());
    }
    self.pending_out_install = false;
    self.install_outbound_dir(codec)
}
```

Callers may invoke it unconditionally after encoding `outbound`; it is a no-op
when no switch is owed.

### Why the split is required, not cosmetic

Before the split, both directions were installed only when *both* sides had
sent NEWKEYS (`if !(sent_newkeys && peer_newkeys) { return Ok(()) }`). A
conforming peer may send traffic — including a legitimate `SSH_MSG_DISCONNECT`
(message 1) — immediately after *its* NEWKEYS, without waiting for ours. With
the old code the receive keys were not yet installed at that point, so that
packet was decoded with stale keys and the session failed. `route_kex`'s
`may_send_during_kex` allow-list includes messages 1–49, so the client driver
itself can emit DISCONNECT during a KEX; that is not hypothetical. The fact
that the current app actor happens not to do so at that instant is not a
reason to keep the wrong protocol behaviour in the shared driver.

Strict-KEX equivalence: previously `reset_sequence_numbers()` zeroed both
counters once, after both NEWKEYS had been encoded/decoded. Now the outbound
counter is zeroed when our NEWKEYS has been encoded, and the inbound counter
when the peer's NEWKEYS has been decoded. Since NEWKEYS itself is
encoded/decoded before either reset, the sequence numbers observed by both
peers are identical to the old behaviour (OpenSSH CVE-2023-48795 mitigation,
commit 1edb00c58).

---

## 3. `src/driver/client.rs`

### 3a. `route_kex` — transmit switch after NEWKEYS is enqueued (lines 567–580)

```rust
for p in adv.outbound { self.enqueue_payload(&p)?; }
if adv.install_outbound {
    self.runner.install_pending_outbound(&mut self.codec)?;
}
for p in adv.outbound_after_newkeys { self.enqueue_payload(&p)?; }
```

`enqueue_payload` → `encode_and_queue` frames with the codec's current
transmit state, so this order is what makes the NEWKEYS frame use the old keys
and everything after it use the new ones.

### 3b. `handle_input_one` — new public API (line 349)

```rust
pub fn handle_input_one(&mut self, bytes: &[u8], now: Instant) -> Result<bool>
```

Semantics: append `bytes`, then decode and route **at most one** complete wire
packet. Returns `Ok(true)` when the call consumed something the caller should
act on — a decoded packet routed into the driver, or a consumed
version/banner line — and `Ok(false)` when there was no progress.

This exists so a frontend can interleave protocol events with its own state
machine instead of receiving every event only after a whole read buffer is
processed. Concretely, `SSH_MSG_USERAUTH_SUCCESS` and the first
`zlib@openssh.com`-compressed packet can arrive in the same `read`; the
frontend must be able to call `notify_auth_success()` (which activates
decompression) *between* those two packets. The old `handle_input` decoded the
entire buffer before draining any event, so the compressed packet was decoded
as raw payload. `handle_input_one` also lets a caller drive the driver without
feeding it one byte at a time.

Implementation notes:

- Buffer growth is still bounded by `MAX_INBOX_BYTES`.
- If a version/banner line is consumed but no complete binary packet is
  buffered yet, the function returns `Ok(true)` (progress was made) rather than
  `Ok(false)`; otherwise a "call again while true" loop would strand the
  remaining bytes.
- Every `Ok(true)` return has consumed at least one byte, so that loop
  terminates.

`handle_input` (line 382) is now a thin wrapper and keeps its exact previous
signature and observable behaviour:

```rust
pub fn handle_input(&mut self, bytes: &[u8], now: Instant) -> Result<()> {
    if self.handle_input_one(bytes, now)? {
        while self.handle_input_one(&[], now)? {}
    }
    Ok(())
}
```

### 3c. New tests — `mod incremental_input_regression` (line 1099)

Gated `#[cfg(all(test, feature = "client", feature = "compress"))]` because the
existing test module in this file requires the `server` feature, which the app
does not enable. The peer side is an independent `PacketCodec`, never the
driver's own codec, so a wrong implementation cannot agree with itself.

| Test | What it pins |
| --- | --- |
| `same_read_auth_success_and_first_compressed_packet` (1177) | AUTH_SUCCESS + first delayed-compressed packet in one read produce identical events whether fed whole, byte-by-byte, or split exactly on the packet boundary; also exercises the actor order "route → `notify_auth_success` → feed empty slice". |
| `handle_input_one_reports_only_consumed_progress` (1209) | A partial frame returns `false` and emits nothing; the completing byte returns `true` and emits one `AppData`; an empty follow-up returns `false`. |
| `handle_input_one_reports_version_line_progress` (1240) | A consumed version line counts as progress (`true`) even when no binary packet is buffered; `Phase` advances to `Kex`. |
| `delayed_compression_follows_authentication` (1261) | Before `notify_auth_success` the delayed compressor is a pass-through (frame larger than payload) and decodes correctly; afterwards frames are compressed and still decode. |

---

## 4. `src/driver/server.rs`

`route_kex` (lines 458–468) received the same three-step ordering as the
client. No other server change was made; the server keeps its batch
`handle_input`, because the incremental API is only needed by the app's client
actor.

---

## 5. `src/client.rs` (tests only)

Four hunks adapt tests that drive `KexRunner::on_packet` by hand, since
`on_packet` no longer installs the transmit direction itself:

- `build_verifier_pins_host_key_across_rekey` (hunks `+5368,4` and `+5387,4`):
  after each `on_packet`, call `install_pending_outbound` when
  `adv.install_outbound`, and enqueue `adv.outbound_after_newkeys`.
- Two fake-server loops in the loopback-socket tests (hunks `+5696,9` and
  `+5820,9`): same treatment so the in-process peer switches keys at the same
  moment a real peer would.

These are test-only edits; no production code in `src/client.rs` changed. The
rekey host-key pin logic itself is untouched.

---

## Behaviour deliberately left unchanged

- Cipher/MAC selection, KDF, IV/nonce derivation, `derive_keys`,
  `build_cipher_mac`, and the rekey host-key pin comparison. No algorithm was
  added, removed or reordered.
- `deferred_out` still stores unencoded payloads and is flushed after the key
  switch, which is already correct given the new ordering.
- Keepalive, rekey policy thresholds and `traffic` lifetime totals.

## Not verified

- No compiler or test run backs any statement above. Everything is a
  source-level argument.
- The `server`-gated test modules were not compiled (feature set excludes
  `server`); `src/driver/server.rs` changes were reviewed by reading, not by
  building.
- Real-peer interop (OpenSSH client/server, delayed-compression re-KEX) was
  not exercised; the Dart-side compression regression tests were used only as
  a description of the boundary cases, not as evidence for this crate.
