# CrossPointer v0.1 Build Instructions

## Prerequisites

### macOS Host (MacBook Air M1, macOS 27.x)
- Xcode 27.3+
- macOS 14.0+ SDK
- Homebrew with libusb: `brew install libusb`
- Apple Developer account (for code signing, or disable signing for development)

### iPad Target (iPad Air 2, iPadOS 15.8.6)
- Dopamine jailbreak installed
- Sileo package manager
- Theos development environment (for building tweak)
- iPad connected via Lightning USB

### Development Tools
- Theos: `git clone --recursive https://github.com/theos/theos.git $THEOS`
- iOS 15.8 SDK (for iPadOS 15.8.6 compatibility)
- ldid for signing: `brew install ldid`

---

## Building the macOS Application

### 1. Open Project
```bash
cd /Users/khushcodes/Documents/CrossPointer/macOS/CrossPointerMac
open CrossPointerMac.xcodeproj
```

### 2. Configure Signing
- Select the CrossPointerMac target
- Go to "Signing & Capabilities"
- Disable "Automatically manage signing" for development
- Set Team to "None" or your developer team
- Ensure entitlements are loaded: `CrossPointerMac.entitlements`

### 3. Build
- Product → Build (⌘B)
- Or command line: `xcodebuild -project CrossPointerMac.xcodeproj -scheme CrossPointerMac -configuration Release build`

### 4. Run
- Product → Run (⌘R)
- The app will appear in the menu bar

---

## Building the iPad Companion App

### 1. Open Project
```bash
cd /Users/khushcodes/Documents/CrossPointer/iPadOS/CrossPointerPad
open CrossPointerPad.xcodeproj
```

### 2. Configure for Device
- Select iPad as destination
- Configure signing (disable automatic for development)
- Set deployment target to iOS 15.0

### 3. Build
- Product → Build (⌘B)
- Or: `xcodebuild -project CrossPointerPad.xcodeproj -scheme CrossPointerPad -configuration Release -sdk iphoneos build`

### 4. Install on iPad
```bash
# Using Sileo/SSH
scp -P 2222 -r build/Release-iphoneos/CrossPointerPad.app root@localhost:/var/mobile/

# Or use Xcode to install directly
```

---

## Building the Jailbreak Tweak

### 1. Setup Theos
```bash
export THEOS=/opt/theos
export PATH=$THEOS/bin:$PATH

# Verify Theos works
$THEOS/bin/nic.pl
```

### 2. Build Tweak
```bash
cd /Users/khushcodes/Documents/CrossPointer/JailbreakTweak/CrossPointerTweak

# Set SDK for iOS 15.8
export SDKVERSION=15.8
export TARGET=iphone:clang:15.0:15.0

make package
```

This creates a `.deb` package in `packages/`.

### 3. Install on iPad
```bash
# Copy to iPad
scp -P 2222 packages/com.crosspointer.tweak_0.1.0_iphoneos-arm64.deb root@localhost:/var/root/

# Install via SSH
ssh -p 2222 root@localhost "dpkg -i /var/root/com.crosspointer.tweak_0.1.0_iphoneos-arm64.deb"

# Respring
ssh -p 2222 root@localhost "killall -9 SpringBoard"
```

---

## USB Communication Setup

### macOS: libusb Permissions
The macOS app uses libusb directly. For development without code signing:

1. Disable SIP (System Integrity Protection) for USB access:
   - Recovery Mode → Terminal → `csrutil disable`
   - Reboot

2. Or create a udev-like rule (macOS doesn't use udev, but you can create a launch daemon):
   ```xml
   <!-- /Library/LaunchDaemons/com.crosspointer.usb.plist -->
   <?xml version="1.0" encoding="UTF-8"?>
   <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
   <plist version="1.0">
   <dict>
       <key>Label</key>
       <string>com.crosspointer.usb</string>
       <key>ProgramArguments</key>
       <array>
           <string>/usr/local/bin/usbmuxd</string>
           <string>-f</string>
       </array>
       <key>RunAtLoad</key>
       <true/>
       <key>KeepAlive</key>
       <true/>
   </dict>
   </plist>
   ```

### iPad: usbmuxd
The iPad side listens on port 27015 (standard usbmuxd port). The Mac connects via usbmuxd proxy.

On jailbroken iPad, usbmuxd is typically running. Verify:
```bash
ssh -p 2222 root@localhost "ps aux | grep usbmuxd"
```

If not running, install via Sileo: `usbmuxd` package.

---

## Testing the Complete System

### 1. Connect Hardware
- Connect iPad to Mac via Lightning USB cable
- Trust the computer on iPad if prompted

### 2. Start iPad App
- Launch CrossPointer on iPad
- Should show "Listening for Mac..."

### 3. Start Mac App
- Launch CrossPointer on Mac
- Menu bar icon should appear
- Click to open window

### 4. Verify Connection
- Mac app should show "Connected" with device info
- iPad app should show "Connected"
- Statistics should show bytes/packets flowing

### 5. Test Ownership Switch
- Press both Command (⌘) keys simultaneously on Mac
- Mac app should show "Controlling iPad"
- iPad app should show "Input: iPad (controlling)"
- Move mouse on Mac → cursor moves on iPad
- Click on Mac → clicks register on iPad
- Type on Mac → keys register on iPad

### 6. Test Release
- Press both Command keys again
- Control returns to Mac
- iPad cursor disappears

---

## Troubleshooting

### Mac App: "Accessibility permission not granted"
- System Settings → Privacy & Security → Accessibility
- Add CrossPointer and enable

### Mac App: "Input Monitoring permission required"
- System Settings → Privacy & Security → Input Monitoring
- Add CrossPointer and enable

### USB Connection Failed
- Check `system_profiler SPUSBDataType` on Mac to see iPad
- Verify usbmuxd running on iPad: `ps aux | grep usbmuxd`
- Check console logs: `log stream --predicate 'subsystem == "com.crosspointer"'`

### iPad Tweak Not Loading
- Check SpringBoard logs: `ssh -p 2222 root@localhost "log stream --predicate 'process == \"SpringBoard\"'"`
- Verify tweak installed: `dpkg -l | grep crosspointer`
- Check MobileSubstrate: `ls /Library/MobileSubstrate/DynamicLibraries/`

### Cursor Not Appearing on iPad
- Ensure tweak is installed and SpringBoard resprung
- Check IOHIDEventSystemClient entitlements
- Verify virtual HID services created

---

## Development Workflow

### Iterating on macOS App
1. Edit Swift files
2. ⌘B to build
3. ⌘R to run

### Iterating on iPad App
1. Edit Swift files
2. Build in Xcode
3. Install on device (Cmd+R with device selected)

### Iterating on Jailbreak Tweak
1. Edit .m/.mm files in Tweak directory
2. `make package` 
3. `scp` and `dpkg -i` on iPad
4. `killall -9 SpringBoard`

---

## Architecture Notes

### Transport Layer
- macOS: Direct libusb bulk endpoints
- iPad: NWListener on port 27015 (usbmuxd TCP tunnel)
- Protocol: Binary with 24-byte header + payload

### Input Injection (iPad)
- IOHIDEventSystemClient creates virtual HID services
- Virtual mouse: absolute pointer + buttons + scroll
- Virtual keyboard: full keyboard with modifiers
- Events posted to SpringBoard via IOKit

### Ownership Switching
- Dual-Command (⌘⌘) detected globally on Mac
- Mac sends OwnershipRequest → iPad grants → Mac captures input
- Second ⌘⌘ sends OwnershipRelease → iPad releases → Mac restores input

### Coordinate Mapping
- Mac screen coordinates → iPad screen coordinates
- Y-axis flipped (macOS bottom-left, iOS top-left)
- Aspect ratio preserved with scaling

---

## Known Limitations (v0.1)

1. **Wired only** - No wireless support
2. **iPadOS 15.8.6 only** - Tested on this version
3. **Requires jailbreak** - For system-wide input injection
4. **Single iPad** - No multi-device support
5. **No clipboard sync** - Planned for v0.2
6. **No touch injection** - Mouse/keyboard only
7. **Cursor smoothing basic** - Spring-damper only

---

## Next Steps (v0.2)

- Wireless LAN discovery and transport
- Multi-device support
- Clipboard synchronization
- Touch injection support
- Improved cursor smoothing
- Lower latency optimization
