# CrossPointer v0.1

**Complete Wired Mac ↔ iPad Input Sharing System**

CrossPointer allows you to control your iPad using your Mac's physical mouse, trackpad, and keyboard over a wired USB connection.

## Features

- 🖱️ **Mouse & Trackpad Control** - Move cursor, click (left/right/middle), scroll
- ⌨️ **Keyboard Input** - Full keyboard with modifier keys (Shift, Control, Option, Command)
- 🔄 **Instant Switching** - Press both Command (⌘) keys simultaneously to toggle control
- 🎯 **Native iPad Cursor** - Uses genuine iPadOS system cursor, not an overlay
- 📱 **System-Wide** - Works on Home Screen, Settings, Safari, and all third-party apps
- ⚡ **Low Latency** - Optimized binary protocol over USB (< 5ms target)
- 🔌 **Wired Only** - No Wi-Fi, no pairing, just plug and play

## Requirements

### Mac (Host)
- MacBook Air M1 (or any Apple Silicon Mac)
- macOS 14.0+ (Sonoma)
- Xcode 27.3+ for building
- libusb: `brew install libusb`

### iPad (Target)
- iPad Air 2 (or compatible)
- iPadOS 15.8.6
- **Dopamine jailbreak** (required for system-wide input injection)
- Sileo package manager
- Lightning USB cable

## Quick Start

### 1. Build macOS App
```bash
cd macOS/CrossPointerMac
open CrossPointerMac.xcodeproj
# Build and run in Xcode (⌘R)
```

### 2. Build iPad App
```bash
cd iPadOS/CrossPointerPad
open CrossPointerPad.xcodeproj
# Build and run on device (⌘R with iPad selected)
```

### 3. Build & Install Jailbreak Tweak
```bash
cd JailbreakTweak/CrossPointerTweak
export THEOS=/opt/theos
export SDKVERSION=15.8
make package
scp -P 2222 packages/*.deb root@localhost:/var/root/
ssh -p 2222 root@localhost "dpkg -i /var/root/*.deb && killall -9 SpringBoard"
```

### 4. Connect & Use
1. Connect iPad to Mac via Lightning USB
2. Launch CrossPointer on both devices
3. Mac menu bar icon turns green when connected
4. Press **both Command (⌘) keys together** to control iPad
5. Press **both Command keys again** to return to Mac

## Project Structure

```
CrossPointer/
├── Shared/                    # Shared protocol definitions
│   └── Protocol.swift         # Binary protocol, message types, payloads
├── macOS/                     # Mac host application
│   └── CrossPointerMac/       # Xcode project
│       ├── AppDelegate.swift  # Main app delegate, menu bar
│       ├── MacInputManager.swift  # Global input capture
│       ├── USBManager.swift   # libusb communication
│       ├── OwnershipManager.swift  # Ownership state machine
│       ├── SettingsWindow.swift    # Settings UI
│       └── MainWindowView.swift    # Main window UI
├── iPadOS/                    # iPad companion app
│   └── CrossPointerPad/       # Xcode project
│       ├── AppDelegate.swift
│       ├── IPadUSBManager.swift    # usbmuxd/TCP server
│       ├── IPadInputManager.swift  # IOHIDEventSystem injection
│       ├── IPadOwnershipManager.swift
│       └── MainViewController.swift
├── JailbreakTweak/            # SpringBoard tweak (Theos)
│   └── CrossPointerTweak/
│       ├── Tweak.xm           # SpringBoard hooks
│       ├── CrossPointerServer.h/m  # NWListener server
│       ├── IOHIDEventInjection.h/m  # Virtual HID services
│       └── Makefile
├── USBCommunication/          # C USB library
│   ├── CrossPointerUSB.h      # C API
│   └── CrossPointerUSB.c      # libusb implementation
├── Documentation/             # Technical docs
│   ├── BUILD_INSTRUCTIONS.md
│   └── TECHNICAL_DOCUMENTATION.md
└── Tests/                     # Unit tests
    ├── ProtocolTests.swift
    └── CoordinateMappingTests.swift
```

## How It Works

### Transport Layer
- **Mac**: Direct libusb bulk endpoints (VID: 0x05AC, PID: 0x1234)
- **iPad**: NWListener on port 27015 (standard usbmuxd multiplexing port)
- **Protocol**: Binary with 24-byte header + payload, little-endian

### Input Capture (Mac)
- `NSEvent.addGlobalMonitorForEvents` for system-wide capture
- Tracks mouse position, clicks, scroll, keyboard, modifiers
- Dual-Command detection with 100ms simultaneity window

### Input Injection (iPad - Jailbreak)
- `IOHIDEventSystemClient` creates virtual HID services
- Virtual mouse: absolute pointer + 5 buttons + scroll
- Virtual keyboard: full keyboard with L/R modifiers
- Events posted to SpringBoard via `IOHIDEventServiceClientPostEvent`

### Ownership Switching
```
Mac (input) ──⌘⌘──► Request ──► iPad grants ──► Mac captures & forwards
                    │                              │
                    ◄──── Release ◄──── ⌘⌘ ◄──────┘
```

## Documentation

- [Build Instructions](Documentation/BUILD_INSTRUCTIONS.md)
- [Technical Documentation](Documentation/TECHNICAL_DOCUMENTATION.md)

## Testing

Run unit tests:
```bash
swift test --package-path Tests/
```

Manual testing checklist in [Technical Documentation](Documentation/TECHNICAL_DOCUMENTATION.md#testing-checklist).

## Known Limitations (v0.1)

- Wired USB only (wireless in v0.2)
- Requires jailbreak for system-wide input
- iPadOS 15.8.6 only (tested)
- Single iPad support
- No clipboard sync
- Basic cursor smoothing

## Version Boundary

- **v0.1**: Wired USB (this release)
- **v0.2**: Wireless LAN (planned)

Transport architecture designed for seamless wireless addition without rewriting input capture, event serialization, ownership management, or iPad input injection.

## License

Copyright © 2026 CrossPointer. All rights reserved.

## Acknowledgments

- libusb for USB communication
- Theos for jailbreak tweak development
- IOHIDEventSystem for system input injection
