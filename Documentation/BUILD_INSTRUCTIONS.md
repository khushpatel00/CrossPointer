# CrossPointer v0.2 Build & Installation Instructions

## Prerequisites

### macOS Host
- Xcode (macOS 14.0+ SDK)
- **No Homebrew `libusb` required** (USB uses macOS `/var/run/usbmuxd`; Wi-Fi uses `Network.framework`)

### iPad Target (iPad Air 2, iPadOS 15.8.6)
- Dopamine rootless jailbreak
- Sileo or Zebra package manager

### Building the Jailbreak Daemon (Optional — prebuilt `.deb` included)
- Theos installed at `~/theos` with `iPhoneOS16.5.sdk`
- `ldid` (`brew install ldid`)

---

## 1. Install the Jailbreak Input Daemon (`crosspointer-input.deb`)

The prebuilt rootless `.deb` is located at:
`JailbreakTweak/CrossPointerInput/packages/crosspointer-input.deb`

Install directly on your iPad without SSH/Terminal:
1. If an older `com.crosspointer.tweak` package is installed, remove it first in Sileo/Zebra.
2. AirDrop `crosspointer-input.deb` to your iPad → **Save to Files**.
3. Open **Files**, tap **Share** on `crosspointer-input.deb` → select **Sileo** or **Zebra** → **Get / Install** → **Confirm**.
4. The `crosspointerd` LaunchDaemon starts automatically under `/var/jb/Library/LaunchDaemons/com.crosspointer.input.plist`.

---

## 2. Build & Install the Companion App (`CrossPointerPad`)

1. Open `iPadOS/CrossPointerPad/CrossPointerPad.xcodeproj` in Xcode (or build via CLI):
   ```bash
   xcodebuild -project iPadOS/CrossPointerPad/CrossPointerPad.xcodeproj \
     -scheme CrossPointerPad -configuration Debug -sdk iphoneos \
     CODE_SIGNING_ALLOWED=NO build
   ```
2. Install onto your iPad (via Xcode with your Signing Team, or package into `.ipa` for TrollStore).
3. Open **CrossPointer** on iPad to view the **6-digit Wi-Fi Pairing Code**, active HID backend (`IOHIDUserDevice` or fallback), and daemon diagnostics. You may close or minimize the app afterward — `crosspointerd` runs independently in the background.

---

## 3. Build & Run the Mac Host App (`CrossPointerMac`)

1. Open `macOS/CrossPointerMac/CrossPointerMac.xcodeproj` in Xcode and press **⌘R** (or build via CLI):
   ```bash
   xcodebuild -project macOS/CrossPointerMac/CrossPointerMac.xcodeproj \
     -scheme CrossPointerMac -configuration Debug build
   ```
2. Grant **Accessibility** permission when prompted (`System Settings → Privacy & Security → Accessibility`).
3. For **Wi-Fi**: open **CrossPointer → Settings (`⌘,`)**, enter the **6-digit Pairing Code** shown in `CrossPointerPad`, and select your preferred **Wired Input Rate** and **Wireless Input Rate** (`30 Hz` / `60 Hz` / `120 Hz`).
4. Press both Command keys (**⌘⌘**) or **⌘T** to toggle iPad control. Press **⌘Q** (or **⌃⌥⌘Q** globally) to quit.
