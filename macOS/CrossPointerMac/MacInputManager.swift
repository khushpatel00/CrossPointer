//
//  MacInputManager.swift
//  CrossPointer Mac
//
//  Captures global mouse, trackpad scroll, and keyboard events using CGEventTap,
//  dissociates the Mac cursor while controlling iPad so relative HID deltas never
//  clamp at Mac screen edges, and suppresses local Mac input during iPad control.
//

import Cocoa
import Carbon
import CoreGraphics

class MacInputManager: ObservableObject {
    @Published var isMonitoring = false
    @Published var hasAccessibilityPermission = false
    @Published var hasInputMonitoringPermission = false
    @Published var lastMousePosition: CGPoint = .zero
    @Published var lastKeyEvent: String = ""
    @Published var eventCount: UInt64 = 0

    weak var ownershipManager: OwnershipManager?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var fallbackMonitor: Any?

    private var leftCommandPressed = false
    private var rightCommandPressed = false
    private var dualCommandCallback: (() -> Void)?
    private var lastDualCommandTime: Date = .distantPast

    private var isOwnedByIPad = false
    private var cursorHidden = false

    private var nsModifierFlags: NSEvent.ModifierFlags = []
    var modifierFlags: UInt32 { convertModifiers(nsModifierFlags) }

    init() {
        checkPermissions()
    }

    deinit {
        stop()
    }

    func setupDualCommandDetection(callback: @escaping () -> Void) {
        self.dualCommandCallback = callback
    }

    func start() {
        guard !isMonitoring else { return }
        checkPermissions()

        let eventMask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            let manager = Unmanaged<MacInputManager>.fromOpaque(refcon).takeUnretainedValue()
            return manager.handleTapEvent(type: type, event: event)
        }

        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: refcon
        ) {
            eventTap = tap
            runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            if let source = runLoopSource {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            isMonitoring = true
            hasAccessibilityPermission = true
            print("MacInputManager: CGEventTap started")
        } else {
            print("MacInputManager: Failed to create CGEventTap (grant Accessibility permission in System Settings)")
            hasAccessibilityPermission = false
            // Install read-only fallback monitor for dual-Command detection until Accessibility is granted
            fallbackMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
                if let cg = event.cgEvent {
                    self?.checkDualCommand(flags: cg.flags)
                }
            }
        }
    }

    func stop() {
        setInputOwnership(false)

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        eventTap = nil

        if let monitor = fallbackMonitor {
            NSEvent.removeMonitor(monitor)
            fallbackMonitor = nil
        }

        isMonitoring = false
        leftCommandPressed = false
        rightCommandPressed = false
    }

    func setInputOwnership(_ ownedByIPad: Bool) {
        isOwnedByIPad = ownedByIPad

        if ownedByIPad {
            // Lock Mac cursor at center of main display so it never hits screen edges
            let bounds = CGDisplayBounds(CGMainDisplayID())
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            CGWarpMouseCursorPosition(center)
            CGAssociateMouseAndMouseCursorPosition(boolean_t(0))
            if !cursorHidden {
                CGDisplayHideCursor(CGMainDisplayID())
                cursorHidden = true
            }
        } else {
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
            if cursorHidden {
                CGDisplayShowCursor(CGMainDisplayID())
                cursorHidden = false
            }
        }
    }

    private func checkPermissions() {
        hasAccessibilityPermission = AXIsProcessTrusted()
        hasInputMonitoringPermission = true
    }

    func requestPermissions() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        AXIsProcessTrustedWithOptions(options as CFDictionary)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.checkPermissions()
        }
    }

    // MARK: - CGEventTap Handler

    private func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            checkDualCommand(flags: event.flags)
        }

        guard isOwnedByIPad else {
            return Unmanaged.passUnretained(event)
        }

        eventCount += 1

        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let dx = Int16(clamping: event.getIntegerValueField(.mouseEventDeltaX))
            let dy = Int16(clamping: event.getIntegerValueField(.mouseEventDeltaY))
            if dx != 0 || dy != 0 {
                ownershipManager?.sendMouseMove(x: 0, y: 0, deltaX: dx, deltaY: dy)
            }
            return nil

        case .leftMouseDown:
            ownershipManager?.sendMouseButton(button: .left, pressed: true, x: 0, y: 0)
            return nil
        case .leftMouseUp:
            ownershipManager?.sendMouseButton(button: .left, pressed: false, x: 0, y: 0)
            return nil
        case .rightMouseDown:
            ownershipManager?.sendMouseButton(button: .right, pressed: true, x: 0, y: 0)
            return nil
        case .rightMouseUp:
            ownershipManager?.sendMouseButton(button: .right, pressed: false, x: 0, y: 0)
            return nil
        case .otherMouseDown:
            let btnNum = event.getIntegerValueField(.mouseEventButtonNumber)
            let button: CGMouseButton = (btnNum == 2) ? .center : (CGMouseButton(rawValue: UInt32(btnNum)) ?? .center)
            ownershipManager?.sendMouseButton(button: button, pressed: true, x: 0, y: 0)
            return nil
        case .otherMouseUp:
            let btnNum = event.getIntegerValueField(.mouseEventButtonNumber)
            let button: CGMouseButton = (btnNum == 2) ? .center : (CGMouseButton(rawValue: UInt32(btnNum)) ?? .center)
            ownershipManager?.sendMouseButton(button: button, pressed: false, x: 0, y: 0)
            return nil

        case .scrollWheel:
            var dy = Int16(clamping: event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
            var dx = Int16(clamping: event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
            if dy == 0 {
                let pointY = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
                if pointY != 0 {
                    dy = Int16(clamping: pointY > 0 ? max(1, pointY / 8) : min(-1, pointY / 8))
                }
            }
            if dx == 0 {
                let pointX = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
                if pointX != 0 {
                    dx = Int16(clamping: pointX > 0 ? max(1, pointX / 8) : min(-1, pointX / 8))
                }
            }
            if dx != 0 || dy != 0 {
                ownershipManager?.sendScroll(deltaX: dx, deltaY: dy, x: 0, y: 0, isMomentum: false)
            }
            return nil

        case .keyDown:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let mods = convertCGFlags(event.flags)
            // Emergency / frontmost quit: ⌘Q when CrossPointerMac is active, or ⌃⌥⌘Q anywhere
            let isCmdQ = (keyCode == 12) && event.flags.contains(.maskCommand)
            let isEmergencyQuit = isCmdQ && event.flags.contains(.maskControl) && event.flags.contains(.maskAlternate)
            let isFrontmostCmdQ = isCmdQ && NSApplication.shared.isActive && !event.flags.contains(.maskShift) && !event.flags.contains(.maskControl) && !event.flags.contains(.maskAlternate)
            if isEmergencyQuit || isFrontmostCmdQ {
                DispatchQueue.main.async {
                    NSApplication.shared.terminate(nil)
                }
                return nil
            }
            ownershipManager?.sendKeyEvent(keyCode: keyCode, pressed: true, modifiers: mods)
            DispatchQueue.main.async { [weak self] in
                self?.lastKeyEvent = "↓ Key: \(keyCode) Mods: \(mods)"
            }
            return nil

        case .keyUp:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let mods = convertCGFlags(event.flags)
            ownershipManager?.sendKeyEvent(keyCode: keyCode, pressed: false, modifiers: mods)
            DispatchQueue.main.async { [weak self] in
                self?.lastKeyEvent = "↑ Key: \(keyCode) Mods: \(mods)"
            }
            return nil

        case .flagsChanged:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let mods = convertCGFlags(event.flags)
            // Forward modifier key down/up & modifier bitmask to virtual HID keyboard
            let isDown = isModifierKeyPressed(keyCode: keyCode, flags: event.flags)
            ownershipManager?.sendKeyEvent(keyCode: keyCode, pressed: isDown, modifiers: mods)
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func isModifierKeyPressed(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        let raw = flags.rawValue
        switch keyCode {
        case 56: return (raw & 0x0000_0002) != 0 || flags.contains(.maskShift)    // Left Shift
        case 60: return (raw & 0x0000_0004) != 0 || flags.contains(.maskShift)    // Right Shift
        case 59: return (raw & 0x0000_0001) != 0 || flags.contains(.maskControl)  // Left Ctrl
        case 62: return (raw & 0x0000_2000) != 0 || flags.contains(.maskControl)  // Right Ctrl
        case 58: return (raw & 0x0000_0020) != 0 || flags.contains(.maskAlternate)// Left Option
        case 61: return (raw & 0x0000_0040) != 0 || flags.contains(.maskAlternate)// Right Option
        case 55: return (raw & 0x0000_0008) != 0                                  // Left Command
        case 54: return (raw & 0x0000_0010) != 0                                  // Right Command
        case 57: return flags.contains(.maskAlphaShift)
        default: return false
        }
    }

    private func checkDualCommand(flags: CGEventFlags) {
        let rawFlags = flags.rawValue
        let newLeftDown = (rawFlags & 0x0000_0008) != 0
        let newRightDown = (rawFlags & 0x0000_0010) != 0
        let wasBothDown = leftCommandPressed && rightCommandPressed

        leftCommandPressed = newLeftDown
        rightCommandPressed = newRightDown

        if newLeftDown && newRightDown && !wasBothDown {
            let now = Date()
            if now.timeIntervalSince(lastDualCommandTime) < 0.3 { return }
            lastDualCommandTime = now

            DispatchQueue.main.async { [weak self] in
                self?.dualCommandCallback?()
            }
        }
    }

    private func convertCGFlags(_ flags: CGEventFlags) -> UInt32 {
        var modifiers: UInt32 = 0
        if flags.contains(.maskAlphaShift) { modifiers |= 1 << 0 }
        if flags.contains(.maskShift)      { modifiers |= 1 << 1 }
        if flags.contains(.maskControl)    { modifiers |= 1 << 2 }
        if flags.contains(.maskAlternate)  { modifiers |= 1 << 3 }
        if flags.contains(.maskCommand)    { modifiers |= 1 << 4 }
        return modifiers
    }

    private func convertModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var modifiers: UInt32 = 0
        if flags.contains(.capsLock) { modifiers |= 1 << 0 }
        if flags.contains(.shift)    { modifiers |= 1 << 1 }
        if flags.contains(.control)  { modifiers |= 1 << 2 }
        if flags.contains(.option)   { modifiers |= 1 << 3 }
        if flags.contains(.command)  { modifiers |= 1 << 4 }
        return modifiers
    }
}
