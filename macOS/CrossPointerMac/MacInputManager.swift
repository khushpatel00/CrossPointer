//
//  MacInputManager.swift
//  CrossPointer Mac
//
//  Handles global mouse, trackpad, and keyboard event capture on macOS
//

import Cocoa
import Carbon
import CoreGraphics
import IOKit.hid

class MacInputManager: ObservableObject {
    // Published properties for UI
    @Published var isMonitoring = false
    @Published var hasAccessibilityPermission = false
    @Published var hasInputMonitoringPermission = false
    @Published var lastMousePosition: CGPoint = .zero
    @Published var lastKeyEvent: String = ""
    @Published var eventCount: UInt64 = 0
    
    // Dependencies
    weak var ownershipManager: OwnershipManager?
    
    // Event monitors
    private var globalMouseMonitor: Any?
    private var globalKeyboardMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyboardMonitor: Any?
    
    // Dual-Command detection
    private var leftCommandPressed = false
    private var rightCommandPressed = false
    private var dualCommandCallback: (() -> Void)?
    private var commandPressTimes: [Date] = []
    
    // Input ownership state
    private var isOwnedByIPad = false
    private var capturedEvents: [CGEvent] = []
    private let eventQueue = DispatchQueue(label: "com.crosspointer.input.queue", qos: .userInteractive)
    
    // Mouse state tracking
    private var lastMouseLocation: CGPoint = .zero
    private var mouseButtonsPressed: Set<CGMouseButton> = []
    
    // Keyboard state
    private var pressedKeys: Set<CGKeyCode> = []
    private var nsModifierFlags: NSEvent.ModifierFlags = []
    var modifierFlags: UInt32 { convertModifiers(nsModifierFlags) }
    
    // Screen dimensions
    private var screenRect: CGRect = .zero
    
    init() {
        updateScreenDimensions()
        checkPermissions()
    }
    
    deinit {
        stop()
    }
    
    // MARK: - Public API
    
    func setupDualCommandDetection(callback: @escaping () -> Void) {
        self.dualCommandCallback = callback
    }
    
    func start() {
        guard !isMonitoring else { return }
        guard hasAccessibilityPermission else {
            print("Cannot start: Accessibility permission not granted")
            return
        }
        
        // Global event monitors (for capturing events when app is not frontmost)
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            self?.handleGlobalEvent(event)
        }
        
        globalKeyboardMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            self?.handleGlobalKeyboardEvent(event)
        }
        
        // Local event monitors (for when app is frontmost)
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]) { [weak self] event in
            return self?.handleLocalMouseEvent(event) ?? event
        }
        
        localKeyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            return self?.handleLocalKeyboardEvent(event) ?? event
        }
        
        isMonitoring = true
        print("Input monitoring started")
    }
    
    func stop() {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let monitor = globalKeyboardMonitor {
            NSEvent.removeMonitor(monitor)
            globalKeyboardMonitor = nil
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
        if let monitor = localKeyboardMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyboardMonitor = nil
        }
        
        isMonitoring = false
        leftCommandPressed = false
        rightCommandPressed = false
        commandPressTimes.removeAll()
        mouseButtonsPressed.removeAll()
        pressedKeys.removeAll()
        
        print("Input monitoring stopped")
    }
    
    func setInputOwnership(_ ownedByIPad: Bool) {
        isOwnedByIPad = ownedByIPad
        
        if ownedByIPad {
            // Capture the current mouse position to avoid jumps
            lastMouseLocation = NSEvent.mouseLocation
            // Hide cursor on Mac (optional, but helps avoid confusion)
            NSCursor.hide()
        } else {
            NSCursor.unhide()
        }
    }
    
    func sendTestEvent() {
        // For testing - send a synthetic mouse move
        let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: 100, y: 100), mouseButton: .left)
        event?.post(tap: .cghidEventTap)
    }
    
    // MARK: - Permission Checking
    
    private func checkPermissions() {
        // Check accessibility
        hasAccessibilityPermission = AXIsProcessTrusted()
        
        // Check input monitoring (macOS 14+)
        if #available(macOS 14.0, *) {
            // There's no direct API to check, but we can try to create a monitor
            // The system will prompt if needed
            hasInputMonitoringPermission = true // Assume granted if we get here
        } else {
            hasInputMonitoringPermission = true // Not required on older macOS
        }
    }
    
    func requestPermissions() {
        // Request accessibility
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        AXIsProcessTrustedWithOptions(options as CFDictionary)
        
        // Re-check after a delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.checkPermissions()
        }
    }
    
    // MARK: - Screen Dimensions
    
    private func updateScreenDimensions() {
        if let mainScreen = NSScreen.main {
            screenRect = mainScreen.frame
        } else {
            screenRect = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        }
    }
    
    // MARK: - Global Event Handling (when app is not frontmost)
    
    private func handleGlobalEvent(_ event: NSEvent) {
        guard isOwnedByIPad else { return }
        
        eventCount += 1
        
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            handleMouseMove(event)
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            handleMouseButton(event)
        case .scrollWheel:
            handleScrollWheel(event)
        case .keyDown, .keyUp, .flagsChanged:
            handleKeyboardEvent(event)
        default:
            break
        }
    }
    
    private func handleGlobalKeyboardEvent(_ event: NSEvent) {
        // Always check for dual-Command, even when not owning iPad
        checkDualCommand(event)
        
        if isOwnedByIPad {
            handleKeyboardEvent(event)
        }
    }
    
    // MARK: - Local Event Handling (when app is frontmost)
    
    private func handleLocalMouseEvent(_ event: NSEvent) -> NSEvent? {
        if isOwnedByIPad {
            // Consume the event (don't let it propagate)
            handleGlobalEvent(event)
            return nil
        }
        return event
    }
    
    private func handleLocalKeyboardEvent(_ event: NSEvent) -> NSEvent? {
        checkDualCommand(event)
        
        if isOwnedByIPad {
            handleKeyboardEvent(event)
            return nil
        }
        return event
    }
    
    // MARK: - Dual-Command Detection
    
    private func checkDualCommand(_ event: NSEvent) {
        guard event.type == .flagsChanged else { return }

        // NX_DEVICELCMDKEYMASK = 0x08, NX_DEVICERCMDKEYMASK = 0x10
        let rawFlags = event.cgEvent?.flags.rawValue ?? 0
        let newLeftDown = (rawFlags & 0x0000_0008) != 0
        let newRightDown = (rawFlags & 0x0000_0010) != 0
        let wasBothDown = leftCommandPressed && rightCommandPressed

        leftCommandPressed = newLeftDown
        rightCommandPressed = newRightDown

        if newLeftDown && newRightDown && !wasBothDown {
            triggerDualCommand()
        }
    }
    
    private func triggerDualCommand() {
        let now = Date()
        if let last = commandPressTimes.last, now.timeIntervalSince(last) < 0.3 {
            return
        }
        commandPressTimes = [now]

        DispatchQueue.main.async { [weak self] in
            self?.dualCommandCallback?()
        }
    }
    
    // MARK: - Mouse Event Processing
    
    private func handleMouseMove(_ event: NSEvent) {
        let screenLocation = NSEvent.mouseLocation
        let deltaX = Int16(clamping: Int(screenLocation.x - lastMouseLocation.x))
        let deltaY = Int16(clamping: Int(screenLocation.y - lastMouseLocation.y))
        lastMousePosition = screenLocation
        lastMouseLocation = screenLocation

        let x = UInt16(clamping: Int(max(0, screenLocation.x)))
        let y = UInt16(clamping: Int(max(0, screenLocation.y)))

        ownershipManager?.sendMouseMove(x: x, y: y, deltaX: deltaX, deltaY: deltaY)
    }
    
    private func handleMouseButton(_ event: NSEvent) {
        let location = NSEvent.mouseLocation
        lastMousePosition = location
        
        let button: CGMouseButton
        let isDown: Bool
        
        switch event.type {
        case .leftMouseDown:
            button = .left
            isDown = true
        case .leftMouseUp:
            button = .left
            isDown = false
        case .rightMouseDown:
            button = .right
            isDown = true
        case .rightMouseUp:
            button = .right
            isDown = false
        case .otherMouseDown:
            button = .center
            isDown = true
        case .otherMouseUp:
            button = .center
            isDown = false
        default:
            return
        }
        
        if isDown {
            mouseButtonsPressed.insert(button)
        } else {
            mouseButtonsPressed.remove(button)
        }
        
        let x = UInt16(clamping: Int(max(0, location.x)))
        let y = UInt16(clamping: Int(max(0, location.y)))
        ownershipManager?.sendMouseButton(button: button, pressed: isDown, x: x, y: y)
    }
    
    private func handleScrollWheel(_ event: NSEvent) {
        let location = NSEvent.mouseLocation
        lastMousePosition = location
        
        // Scroll deltas
        let deltaX = Int16(clamping: Int(event.scrollingDeltaX * 100))
        let deltaY = Int16(clamping: Int(event.scrollingDeltaY * 100))
        
        // Check for momentum scrolling
        let isMomentum = !event.momentumPhase.isEmpty
        
        let x = UInt16(clamping: Int(max(0, location.x)))
        let y = UInt16(clamping: Int(max(0, location.y)))
        ownershipManager?.sendScroll(deltaX: deltaX, deltaY: deltaY, x: x, y: y, isMomentum: isMomentum)
    }
    
    // MARK: - Keyboard Event Processing
    
    private func handleKeyboardEvent(_ event: NSEvent) {
        let keyCode = CGKeyCode(event.keyCode)
        let isDown = event.type == .keyDown
        
        if isDown {
            pressedKeys.insert(keyCode)
        } else {
            pressedKeys.remove(keyCode)
        }
        
        // Update modifier flags
        nsModifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Convert to our protocol format
        let modifiers = convertModifiers(nsModifierFlags)
        
        ownershipManager?.sendKeyEvent(keyCode: UInt16(keyCode), pressed: isDown, modifiers: modifiers)
        
        // Update UI
        DispatchQueue.main.async { [weak self] in
            self?.lastKeyEvent = "\(isDown ? "↓" : "↑") Key: \(keyCode) Mods: \(modifiers)"
        }
    }
    
    // MARK: - Coordinate Conversion
    
    private func convertToScreenCoordinates(_ windowLocation: CGPoint) -> CGPoint {
        // NSEvent.locationInWindow is in window coordinates (origin at bottom-left of window)
        // We need screen coordinates (origin at bottom-left of main screen)
        // For global events, locationInWindow is already in screen coordinates
        return windowLocation
    }
    
    private func convertModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var modifiers: UInt32 = 0

        if flags.contains(.shift) { modifiers |= 1 << 1 }
        if flags.contains(.control) { modifiers |= 1 << 2 }
        if flags.contains(.option) { modifiers |= 1 << 3 }
        if flags.contains(.command) { modifiers |= 1 << 4 }
        if flags.contains(.numericPad) { modifiers |= 1 << 5 }
        if flags.contains(.help) { modifiers |= 1 << 6 }
        if flags.contains(.function) { modifiers |= 1 << 7 }
        if flags.contains(.capsLock) { modifiers |= 1 << 0 }  // Caps Lock

        return modifiers
    }
    
    // MARK: - Screen Info for Protocol
    
    func getScreenInfo() -> (width: UInt16, height: UInt16, scale: UInt16) {
        let width = UInt16(screenRect.width)
        let height = UInt16(screenRect.height)
        let scale = UInt16(65535)  // 1.0 in 16.16 fixed point (max UInt16)
        return (width, height, scale)
    }
}
