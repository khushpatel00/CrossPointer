# CrossPointer v0.1 Technical Documentation

## System Architecture Overview

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                           CROSSPOINTER v0.1 ARCHITECTURE                     │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                              │
│  ┌──────────────┐     USB (Lightning)      ┌──────────────┐                │
│  │   Mac Host   │ ◄──────────────────────► │  iPad Target │                │
│  │  (Controller)│     usbmuxd / libusb     │  (Controlled)│                │
│  └──────┬───────┘                          └──────┬───────┘                │
│         │                                         │                        │
│  ┌──────▼───────┐                          ┌──────▼───────┐                │
│  │ Mac Components                      │  iPad Components                 │
│  ├─────────────────────────────────────┤  ├────────────────────────────────┤
│  │ • AppDelegate (UI, menu bar)       │  │ • AppDelegate (UI)             │
│  │ • MacInputManager (capture)        │  │ • IPadUSBManager (TCP server)  │
│  │ • USBManager (libusb transport)    │  │ • IPadInputManager (IOHID)     │
│  │ • OwnershipManager (state machine) │  │ • IPadOwnershipManager (state) │
│  │ • SettingsWindow                   │  │ • MainViewController           │
│  └─────────────────────────────────────┘  └────────────────────────────────┘
│         │                                         │                        │
│         │              JAILBREAK TWEAK            │                        │
│         │  ┌─────────────────────────────────┐    │                        │
│         │  │ CrossPointerTweak (SpringBoard) │    │                        │
│         │  │ • CrossPointerServer (NWListener)│   │                        │
│         │  │ • IOHIDEventInjection (virtual │   │                        │
│         │  │   HID services)                 │    │                        │
│         │  └─────────────────────────────────┘    │                        │
│         │                                         │                        │
└─────────┴─────────────────────────────────────────┴────────────────────────┘
```

---

## Protocol Specification

### Binary Message Format

All messages use a fixed 24-byte header followed by variable-length payload:

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                              MESSAGE HEADER (24 bytes)                       │
├──────┬──────┬──────────┬────────┬──────────────┬──────────────┬────────────┤
│Magic │ Ver │ Msg Type │ Padding│ Payload Len  │ Sequence #   │ Timestamp  │
│(4B)  │(1B) │   (1B)   │ (2B)   │    (4B)      │    (4B)      │   (8B)     │
└──────┴──────┴──────────┴────────┴──────────────┴──────────────┴────────────┘
  0x43505850   0x01    0x01-0xFF   0x0000     Little-endian  Little-endian  μs since boot
  ("CPXP")      (v1)    (enum)                    (bytes)       (incrementing)
```

### Message Types

| Type | Value | Direction | Description |
|------|-------|-----------|-------------|
| Handshake | 0x01 | Mac → iPad | Initial connection, screen info, capabilities |
| HandshakeAck | 0x02 | iPad → Mac | Acknowledge handshake |
| InputEvent | 0x10 | Mac → iPad | Mouse/keyboard/scroll event |
| CursorPosition | 0x11 | iPad → Mac | Current cursor position (for sync) |
| KeyboardEvent | 0x12 | Mac → iPad | Keyboard event (alias for InputEvent) |
| ScrollEvent | 0x13 | Mac → iPad | Scroll event (alias for InputEvent) |
| OwnershipRequest | 0x20 | Mac → iPad | Request input ownership |
| OwnershipGrant | 0x21 | iPad → Mac | Grant ownership |
| OwnershipRelease | 0x22 | Both | Release ownership |
| Ping | 0xF0 | Both | Keep-alive |
| Pong | 0xF1 | Both | Ping response |
| Disconnect | 0xFF | Both | Graceful disconnect |
| Error | 0xFE | Both | Error notification |

### Input Event Payload (20 bytes)

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                            INPUT EVENT PAYLOAD                               │
├─────────┬─────────┬──────────┬──────────┬─────────┬─────────┬────────────┬──────────┬──────────┤
│Event Type│ Button │    X     │    Y     │ Delta X │ Delta Y │ Modifiers  │ Key Code │ Reserved │
│  (1B)   │  (1B)   │  (2B)    │  (2B)    │  (2B)   │  (2B)   │   (4B)     │  (2B)    │  (2B)    │
└─────────┴─────────┴──────────┴──────────┴─────────┴─────────┴────────────┴──────────┴──────────┘
```

**Event Types:**
- MouseMove (0x01), MouseDown (0x02), MouseUp (0x03), MouseDrag (0x04)
- Scroll (0x05)
- KeyDown (0x10), KeyUp (0x11), ModifiersChanged (0x12)

**Mouse Buttons:** Left (0x01), Right (0x02), Middle (0x03), Button4 (0x04), Button5 (0x05)

**Modifiers Bitmask:**
- Bit 0: CapsLock, Bit 1: Shift, Bit 2: Control, Bit 3: Option/Alt
- Bit 4: Command/GUI, Bit 5: NumericPad, Bit 6: Help, Bit 7: Function

---

## USB Communication Layer

### macOS Side (libusb)

Direct USB bulk endpoint communication:
- **Vendor ID:** 0x05AC (Apple)
- **Product ID:** 0x1234 (CrossPointer custom)
- **Interface:** 0, Vendor-specific class (0xFF)
- **Endpoints:** 
  - OUT: 0x01 (Host → Device)
  - IN: 0x81 (Device → Host)
  - Interrupt IN: 0x82 (Low-latency events)

### iPad Side (usbmuxd + Network.framework)

TCP server on port 27015 (standard usbmuxd multiplexing port):
- Mac connects via usbmuxd tunnel: `iproxy 27015 27015`
- Or direct USB gadget mode (future)
- Uses Network.framework NWListener/NWConnection

### Connection Flow

```
Mac                                    iPad
  │                                      │
  ├─ libusb_open() ───────────────────► │ (device exposed via usbmuxd)
  ├─ libusb_claim_interface(0) ───────► │
  ├─ Handshake(screen, caps) ────────► │
  │                                ┌───┴───┐
  │                                │ Parse │
  │                                │ hand- │
  │                                │ shake │
  │                                └───┬───┘
  ◄──────────────── HandshakeAck ─────┤
  │                                      │
  ├─ OwnershipRequest ──────────────► │
  │                                ┌───┴───┐
  │                                │ Grant │
  │                                │ own-  │
  │                                │ ership│
  │                                └───┬───┘
  ◄──────────────── OwnershipGrant ────┤
  │                                      │
  ├─ InputEvent(mouse/key) ─────────► │ (continuous)
  │                                ┌───┴───┐
  │                                │ IOHID │
  │                                │ Inject│
  │                                └───┬───┘
  ◄──────────────── CursorPosition ────┤ (periodic)
  │                                      │
  ├─ OwnershipRelease ──────────────► │ (on ⌘⌘)
  ◄──────────────── OwnershipRelease ──┤
  │                                      │
```

---

## Input Capture (macOS)

### Global Event Monitoring

Uses `NSEvent.addGlobalMonitorForEvents` and `NSEvent.addLocalMonitorForEvents`:

**Mouse Events Captured:**
- `.mouseMoved`, `.leftMouseDragged`, `.rightMouseDragged`, `.otherMouseDragged`
- `.leftMouseDown/Up`, `.rightMouseDown/Up`, `.otherMouseDown/Up`
- `.scrollWheel` (with momentum phase)

**Keyboard Events Captured:**
- `.keyDown`, `.keyUp`, `.flagsChanged`

### Dual-Command Detection

```
Left Command (keyCode 55) ──┐
                            ├──► Both pressed within 100ms ──► Toggle Ownership
Right Command (keyCode 54) ─┘
```

- Tracks press timestamps
- Cleans old presses (>500ms)
- Requires both keys down simultaneously (±100ms)
- Debounces rapid toggles (1s cooldown)

### Coordinate System

- Captures global screen coordinates (origin: bottom-left of main display)
- Maps to iPad coordinates (origin: top-left)
- Y-axis flipped during mapping

---

## Input Injection (iPad - Jailbreak)

### IOHIDEventSystemClient

Creates virtual HID services that appear as real input devices to the system:

**Virtual Mouse Service:**
- Type: `kIOHIDEventServiceTypePointer`
- Capabilities: Absolute positioning, 5 buttons, scroll wheel
- Report descriptor: Standard HID mouse with absolute coordinates

**Virtual Keyboard Service:**
- Type: `kIOHIDEventServiceTypeKeyboard`
- Capabilities: Full keyboard + modifier keys (Left/Right Control, Shift, Option, Command)
- Report descriptor: Standard HID keyboard (8 modifier bits + 6 key codes)

### Event Injection Pipeline

```
Received InputEvent Payload
         │
         ▼
Coordinate Mapping (Mac → iPad screen)
         │
         ▼
┌────────────────────────────────────┐
│  Event Type Dispatch               │
├──────────────┬─────────────────────┤
│ Mouse Move   │ Mouse Button        │
│    │         │      │              │
│    ▼         ▼      ▼              │
│ Absolute    Button Down/Up        │
│ Position    (1=Left, 2=Right,     │
│ Event       3=Middle)             │
├──────────────┼─────────────────────┤
│ Scroll       │ Keyboard            │
│    │         │      │              │
│    ▼         ▼      ▼              │
│ Scroll X/Y   Key Down/Up          │
│ Event        (HID Usage mapping)  │
│              Modifier Events      │
└──────────────┴─────────────────────┘
         │
         ▼
IOHIDEventServiceClientPostEvent()
         │
         ▼
SpringBoard / iOS Input System
         │
         ▼
System Cursor / Text Input / App Events
```

### Cursor Smoothing

Spring-damper interpolation at 120Hz:
- Stiffness: 150 N/m
- Damping: 15 N·s/m
- Mass: 1 kg
- Target: Smooth cursor without lag

```swift
// Spring physics per frame
springForce = stiffness * displacement
dampingForce = damping * velocity
acceleration = (springForce - dampingForce) / mass
position += acceleration * dt²
```

---

## Ownership State Machine

```
                    ┌─────────────────────┐
                    │   DISCONNECTED      │
                    │ (No USB connection) │
                    └──────────┬──────────┘
                               │
                    USB Connected + Handshake
                               │
                               ▼
                    ┌─────────────────────┐
              ┌───│   CONNECTED         │───┐
              │   │ (Mac has input)     │   │
              │   └──────────┬──────────┘   │
              │              │              │
              │  ⌘⌘ Pressed  │  ⌘⌘ Pressed  │
              │  (Request)   │  (Release)   │
              │              │              │
              ▼              │              ▼
┌─────────────────────┐      │      ┌─────────────────────┐
│  OWNERSHIP_REQUESTED│      │      │  OWNERSHIP_RELEASED │
│  (Waiting for grant)│      │      │  (Back to Mac)      │
└──────────┬──────────┘      │      └──────────┬──────────┘
           │                 │                 │
    OwnershipGrant          │          Input Released
           │                 │                 │
           ▼                 │                 ▼
┌─────────────────────┐      │      ┌─────────────────────┐
│   IPAD_OWNED        │◄─────┘      │   MAC_OWNED         │
│ (iPad has input)    │             │ (Mac has input)     │
│                     │             │                     │
│ • Capture Mac input │             │ • Normal Mac input  │
│ • Inject to iPad    │             │ • iPad cursor hidden│
│ • Show iPad cursor  │             │                     │
└─────────────────────┘             └─────────────────────┘
```

---

## Security Considerations

### Current (v0.1)

- **No encryption** - Plaintext protocol over USB
- **No authentication** - Any device with correct VID/PID can connect
- **Physical access required** - USB cable must be connected
- **Jailbreak required** - Tweak runs with SpringBoard privileges

### Planned (v0.2+)

- TLS 1.3 over wireless
- Device pairing with certificates
- User confirmation on ownership switch
- Encrypted input payloads

---

## Performance Characteristics

### Latency Targets (v0.1)

| Component | Target | Measurement Method |
|-----------|--------|-------------------|
| USB Transfer | < 1ms | libusb bulk endpoint |
| Protocol Encoding | < 0.1ms | In-memory serialization |
| iPad Event Injection | < 2ms | IOHIDEventSystemClientPostEvent |
| Cursor Update | 120Hz (8.3ms) | Spring-damper interpolation |
| **Total Round-trip** | **< 5ms** | End-to-end measurement |

### Bandwidth

- Mouse move: ~20 bytes @ 1000Hz = 20 KB/s
- Keyboard: ~20 bytes @ 100Hz = 2 KB/s
- Scroll: ~20 bytes @ 200Hz = 4 KB/s
- **Total typical**: < 30 KB/s
- **Peak**: ~100 KB/s (rapid mouse + scroll)

### Memory Usage

- Mac app: ~15 MB
- iPad app: ~10 MB
- Tweak (in SpringBoard): ~2 MB

---

## Build System

### macOS App
- Xcode project with Swift 6
- Targets: macOS 14.0+
- Dependencies: libusb (via Homebrew)
- Entitlements: USB access, Accessibility, Input Monitoring

### iPad App
- Xcode project with Swift 6
- Targets: iOS 15.0+ (iPadOS 15.8.6 tested)
- Dependencies: Network.framework (system)

### Jailbreak Tweak
- Theos build system
- Target: iPhoneOS 15.8 SDK, arm64
- Substrate/MSHook for SpringBoard hooks
- Links: IOKit, Foundation, UIKit
- Installs to: `/Library/MobileSubstrate/DynamicLibraries/`

---

## Testing Checklist

### Automated Tests (CI)

- [ ] Protocol serialization/deserialization round-trip
- [ ] Coordinate mapping (edge cases, rotation)
- [ ] Modifier flag encoding/decoding
- [ ] Key code mapping (macOS → HID)
- [ ] Message parser (fragmented, partial, oversized)
- [ ] USB transport mock (connect, disconnect, reconnect)

### Manual Tests (Hardware Required)

- [ ] Mac app launches, requests permissions
- [ ] iPad app launches, starts listener
- [ ] USB connection established
- [ ] Handshake completes
- [ ] Ownership request/grant works
- [ ] Mouse movement tracked on iPad
- [ ] Left/right/middle clicks work
- [ ] Scroll wheel works (including momentum)
- [ ] Keyboard input works (letters, numbers, modifiers)
- [ ] Dual-Command toggles ownership
- [ ] Release returns control to Mac
- [ ] Disconnect/reconnect recovers
- [ ] Multiple toggle cycles without crash
- [ ] Works on Home Screen, Settings, Safari, 3rd party apps

---

## Known Issues & Limitations

1. **IOHIDEventConstruction Complexity** - Building proper IOHIDEventRefs requires exact field matching; current implementation uses simplified approach
2. **Cursor Visibility** - System cursor may not appear without proper SpringBoard hooks
3. **Keyboard Modifiers** - Right vs Left modifier distinction needs verification
4. **Screen Rotation** - iPad rotation not handled in coordinate mapping
5. **Multi-Monitor** - Mac multi-monitor support not implemented
6. **Power Management** - USB suspend/resume not handled
7. **Error Recovery** - Some error paths need better recovery

---

## Future Extensibility (v0.2 Wireless)

Transport abstraction allows wireless replacement:
```
Transport Interface
├── USBTransport (current)
├── WiFiTransport (v0.2)
└── BluetoothTransport (future)

All higher layers (Protocol, Ownership, Input) remain unchanged
```

