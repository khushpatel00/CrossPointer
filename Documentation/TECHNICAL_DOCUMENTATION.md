# CrossPointer v0.2 Technical Documentation

## System Architecture

CrossPointer v0.2 separates system-level input ownership from the companion UI and supports both **Wired USB (`usbmuxd`)** and **Wireless Wi-Fi (Bonjour + TLS-PSK + encrypted UDP)** over a unified transport abstraction.

```
Mac Host (CrossPointerMac)
 ├── MacInputManager (CGEventTap + cursor center-lock via CGAssociateMouseAndMouseCursorPosition)
 ├── InputRateScheduler (lock-protected delta coalescing at 30 / 60 / 120 Hz; zero idle traffic)
 ├── OwnershipManager + ConnectionMonitor (Avg / P50 / P95 / P99 RTT/2 latency & throughput)
 └── TransportManager
      ├── USBTransportAdapter ──► /var/run/usbmuxd ──► iPad :27015 (TCP)
      └── WirelessTransport   ──► Bonjour (_crosspointer._tcp.)
                                   ├── TLS-PSK TCP :27018 (handshake, clicks, keys, scroll, sync, ping)
                                   └── AES-128-CTR + HMAC-SHA256 UDP :27017 (relative dx/dy movement)

iPad Daemon (com.crosspointer.input — /var/jb/usr/libexec/crosspointerd)
 ├── Listeners: USB :27015, Wi-Fi TLS-PSK :27018, Wi-Fi UDP :27017, Loopback Diagnostics :27016
 ├── Watchdog (2.5s inactivity auto-release + 500ms InputStateSync recovery)
 └── VirtualHIDDevice
      ├── Primary: IOHIDUserDevice (Kernel Virtual HID Mouse + Boot Keyboard -> native backboardd pointer)
      └── Fallback: IOHIDEventSystemClient relative pointer + keyboard dispatch (if kernel restricts IOHIDResource)

iPad Companion IPA (CrossPointerPad)
 └── Configuration, 6-digit Wi-Fi pairing display, and live diagnostics client on 127.0.0.1:27016
     (never renders a cursor and is not required to stay open or foregrounded)
```

---

## Transport & Protocol Design

### 1. Control & Reliable Channel (USB `:27015` / Wi-Fi TLS-PSK `:27018`)
- **Authentication & Encryption (Wi-Fi)**: `TLSv1.2` with `TLS_PSK_WITH_AES_128_GCM_SHA256 (0x00A8)` using a 256-bit key derived via `SHA-256("CrossPointer-v0.2-PSK:" + 6-digit pairingCode)`. Unauthorized peers fail the TLS handshake before any application bytes are accepted.
- **Framing**: 24-byte little-endian `CPXP` header + payload (`Handshake`, `HandshakeAck` with 32-byte UDP session key + sessionID, `InputEvent`, `InputStateSync`, `OwnershipRequest/Grant/Release`, `ConfigUpdate`, `Ping`/`Pong`, `TelemetryReport`).
- **Critical Events**: Mouse button down/up, scroll wheel, keyboard down/up, and modifiers bypass movement pacing and flush immediately over the reliable channel.

### 2. High-Frequency Movement UDP Channel (`:27017`)
- **36-byte datagram**:
  `[4B sessionID][4B sequence][8B timestampNs][8B AES-128-CTR ciphertext (dx, dy, buttonMask, flags, reserved)][12B HMAC-SHA256 tag]`
- **Ordering & Replay Protection**: Sequence numbers must strictly increase (`seq > lastUDPSeq`); stale or duplicate packets increment `outOfOrderPackets`/`droppedPackets` and are rejected. Sequence gaps are counted as dropped packets.
- **State Self-Healing**: Every UDP movement packet carries the authoritative `buttonMask`, supplemented by a 500 ms `InputStateSync` over the reliable channel and a 2.5 s daemon watchdog that releases all held inputs on disconnect or stall.

---

## Input Frequency Modes & Bottleneck Fixes

### Modes
- Independent **Wired Input Rate** and **Wireless Input Rate**: `30 Hz` (33.33 ms), `60 Hz` (16.67 ms), `120 Hz` (8.33 ms), persisted in `UserDefaults` and applied live without reconnecting.
- Physical `CGEventTap` capture runs unthrottled at native hardware rate (125–240+ Hz), accumulating `(dx, dy)` deltas into `InputRateScheduler` and emitting zero packets when idle.

### v0.1 Wired Bottleneck Resolved
- Eliminated per-packet `DispatchQueue.main.async` completion callbacks in `USBTransport.swift`, removed per-event `@Published` SwiftUI invalidations in `MacInputManager`, and removed per-event `NSString` allocations on the daemon hot path (`CrossPointerDaemon.m`).

### Latency Measurement & Display Hardware Note
- Transport latency is derived from `Ping`/`Pong` monotonic round-trip time minus daemon processing time (`(t4 - t1 - (t3 - t2)) / 2`), avoiding unsynchronized wall-clock subtraction.
- The iPad Air 2 display hardware refreshes at 60 Hz; 120 Hz input transmission reduces input-to-packet scheduling delay without claiming 120 Hz visual display refresh.
