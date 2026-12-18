//
//  IPadInputManager.swift
//  CrossPointer iPad
//
//  Handles system-wide input injection on jailbroken iPadOS
//  Delegates to the CrossPointerTweak (SpringBoard) for actual IOHIDEventSystem injection
//

import Foundation
import UIKit
import Network

// MARK: - Input Enabled State
class IPadInputManager: ObservableObject {
    @Published var isInputEnabled = false
    @Published var lastEventDescription = "Waiting for connection..."
    @Published var eventCount: UInt64 = 0

    // Dependencies
    weak var ownershipManager: IPadOwnershipManager?
    weak var usbManager: IPadUSBManager?

    // Cursor position tracking
    private var currentCursorPosition: CGPoint = .zero
    private var targetCursorPosition: CGPoint = .zero
    private var cursorUpdateTimer: Timer?

    // Screen dimensions
    private var screenWidth: CGFloat = 0
    private var screenHeight: CGFloat = 0
    private var macScreenWidth: UInt16 = 0
    private var macScreenHeight: UInt16 = 0

    // Keyboard state
    private var pressedKeys: Set<UInt16> = []
    private var modifierFlags: UInt32 = 0

    // Mouse state
    private var mouseButtonsPressed: Set<MouseButton> = []

    // Smoothing
    private var smoothingEnabled = true
    private var lastCursorUpdateTime: CFTimeInterval = 0

    // Local loopback IPC connection to CrossPointerTweak (SpringBoard)
    private var tweakConnection: NWConnection?
    private let ipcQueue = DispatchQueue(label: "com.crosspointer.ipad.tweakipc", qos: .userInteractive)
    private let ipcMagic: UInt8 = 0xC9
    private let ipcPort: UInt16 = 27016

    init() {
        screenWidth = UIScreen.main.bounds.width * UIScreen.main.scale
        screenHeight = UIScreen.main.bounds.height * UIScreen.main.scale
        currentCursorPosition = CGPoint(x: screenWidth / 2, y: screenHeight / 2)
        targetCursorPosition = currentCursorPosition
        connectToTweak()
    }

    deinit {
        cleanup()
    }

    // MARK: - Public API

    func setInputEnabled(_ enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.isInputEnabled = enabled
            if enabled {
                self?.lastEventDescription = "Input active - controlling iPad"
                self?.activateInputInjection()
            } else {
                self?.lastEventDescription = "Input released - back to Mac"
                self?.deactivateInputInjection()
            }
        }
    }

    func setMacScreenDimensions(width: UInt16, height: UInt16) {
        macScreenWidth = width
        macScreenHeight = height
    }

    func handleMouseMove(x: UInt16, y: UInt16, deltaX: Int16, deltaY: Int16) {
        guard isInputEnabled else { return }

        eventCount += 1

        // Map coordinates from Mac screen to iPad screen
        let mappedX = mapX(x)
        let mappedY = mapY(y)

        targetCursorPosition = CGPoint(x: CGFloat(mappedX), y: CGFloat(mappedY))

        if smoothingEnabled {
            // Smooth movement will be handled by timer
        } else {
            moveCursorImmediately(to: targetCursorPosition)
        }

        DispatchQueue.main.async { [weak self] in
            self?.lastEventDescription = "Mouse: (\(mappedX), \(mappedY)) Δ(\(deltaX), \(deltaY))"
        }
    }

    func handleMouseButton(button: MouseButton, pressed: Bool, x: UInt16, y: UInt16) {
        guard isInputEnabled else { return }

        let mappedX = mapX(x)
        let mappedY = mapY(y)
        targetCursorPosition = CGPoint(x: CGFloat(mappedX), y: CGFloat(mappedY))

        if pressed {
            mouseButtonsPressed.insert(button)
            injectMouseButton(button: button, pressed: true, at: targetCursorPosition)
        } else {
            mouseButtonsPressed.remove(button)
            injectMouseButton(button: button, pressed: false, at: targetCursorPosition)
        }

        DispatchQueue.main.async { [weak self] in
            self?.lastEventDescription = "\(pressed ? "↓" : "↑") \(button) at (\(mappedX), \(mappedY))"
        }
    }

    func handleScroll(deltaX: Int16, deltaY: Int16, x: UInt16, y: UInt16, isMomentum: Bool) {
        guard isInputEnabled else { return }

        let mappedX = mapX(x)
        let mappedY = mapY(y)
        targetCursorPosition = CGPoint(x: CGFloat(mappedX), y: CGFloat(mappedY))

        injectScroll(deltaX: deltaX, deltaY: deltaY, at: targetCursorPosition)

        DispatchQueue.main.async { [weak self] in
            self?.lastEventDescription = "Scroll Δ(\(deltaX), \(deltaY)) at (\(mappedX), \(mappedY))"
        }
    }

    func handleKeyEvent(keyCode: UInt16, pressed: Bool, modifiers: UInt32) {
        guard isInputEnabled else { return }

        modifierFlags = modifiers

        if pressed {
            pressedKeys.insert(keyCode)
            injectKeyEvent(keyCode: keyCode, pressed: true, modifiers: modifiers)
        } else {
            pressedKeys.remove(keyCode)
            injectKeyEvent(keyCode: keyCode, pressed: false, modifiers: modifiers)
        }

        DispatchQueue.main.async { [weak self] in
            self?.lastEventDescription = "\(pressed ? "↓" : "↑") Key: \(keyCode) Mods: \(modifiers)"
        }
    }

    func handleModifiersChanged(_ modifiers: UInt32) {
        modifierFlags = modifiers
        injectModifiersChanged(modifiers)
    }

    // MARK: - Input Injection via Jailbreak Tweak

    private func activateInputInjection() {
        // On jailbroken iPad, the CrossPointerTweak (SpringBoard) handles actual IOHIDEventSystem injection
        // This companion app communicates with the tweak via a local socket or XPC
        // For now, we'll use a simplified approach that posts to the tweak

        // Start cursor update timer for smooth movement
        startCursorUpdateTimer()

        // Notify the tweak that input is active
        notifyTweakInputStateChanged(enabled: true)
    }

    private func deactivateInputInjection() {
        stopCursorUpdateTimer()

        // Release all pressed keys/buttons
        for keyCode in pressedKeys {
            injectKeyEvent(keyCode: keyCode, pressed: false, modifiers: modifierFlags)
        }
        pressedKeys.removeAll()

        for button in mouseButtonsPressed {
            injectMouseButton(button: button, pressed: false, at: currentCursorPosition)
        }
        mouseButtonsPressed.removeAll()

        // Notify the tweak that input is inactive
        notifyTweakInputStateChanged(enabled: false)
    }

    // MARK: - Tweak IPC (127.0.0.1:27016)

    private func connectToTweak() {
        tweakConnection?.cancel()
        let host = NWEndpoint.Host("127.0.0.1")
        guard let port = NWEndpoint.Port(rawValue: ipcPort) else { return }
        let conn = NWConnection(host: host, port: port, using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.tweakConnection = nil
            } else if case .cancelled = state {
                self?.tweakConnection = nil
            }
        }
        conn.start(queue: ipcQueue)
        tweakConnection = conn
    }

    private func sendIPCFrame(command: UInt8, payload: Data) {
        if tweakConnection == nil {
            connectToTweak()
        }
        guard let conn = tweakConnection else { return }

        let length = UInt16(payload.count)
        var frame = Data(capacity: 4 + payload.count)
        frame.append(ipcMagic)
        frame.append(command)
        frame.append(UInt8(length & 0xFF))
        frame.append(UInt8((length >> 8) & 0xFF))
        frame.append(payload)

        conn.send(content: frame, completion: .contentProcessed { [weak self] error in
            if error != nil {
                conn.cancel()
                self?.tweakConnection = nil
            }
        })
    }

    private func sendInputEvent(
        eventType: InputEventType,
        button: MouseButton = .left,
        x: CGFloat = 0,
        y: CGFloat = 0,
        deltaX: Int16 = 0,
        deltaY: Int16 = 0,
        modifiers: UInt32 = 0,
        keyCode: UInt16 = 0
    ) {
        var payload = Data(capacity: 18)
        payload.append(eventType.rawValue)
        payload.append(button.rawValue)
        let ux = UInt16(clamping: Int(x))
        let uy = UInt16(clamping: Int(y))
        withUnsafeBytes(of: ux.littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: uy.littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: deltaX.littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: deltaY.littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: modifiers.littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: keyCode.littleEndian) { payload.append(contentsOf: $0) }
        let reserved: UInt16 = 0
        withUnsafeBytes(of: reserved.littleEndian) { payload.append(contentsOf: $0) }
        sendIPCFrame(command: 0x02, payload: payload)
    }

    private func notifyTweakInputStateChanged(enabled: Bool) {
        let payload = Data([enabled ? 1 : 0])
        sendIPCFrame(command: 0x01, payload: payload)
    }

    private func startCursorUpdateTimer() {
        cursorUpdateTimer = Timer.scheduledTimer(withTimeInterval: 1.0/120.0, repeats: true) { [weak self] _ in
            self?.updateCursorPosition()
        }
        RunLoop.main.add(cursorUpdateTimer!, forMode: .common)
    }

    private func stopCursorUpdateTimer() {
        cursorUpdateTimer?.invalidate()
        cursorUpdateTimer = nil
    }

    private func updateCursorPosition() {
        guard isInputEnabled else { return }

        // Smooth interpolation
        let now = CACurrentMediaTime()
        let dt = now - lastCursorUpdateTime
        lastCursorUpdateTime = now

        // Spring-damper interpolation for smooth cursor
        let stiffness: CGFloat = 150.0
        let damping: CGFloat = 15.0
        let mass: CGFloat = 1.0

        let dx = targetCursorPosition.x - currentCursorPosition.x
        let dy = targetCursorPosition.y - currentCursorPosition.y

        let distance = sqrt(dx*dx + dy*dy)
        if distance < 0.5 {
            currentCursorPosition = targetCursorPosition
        } else {
            // Simple lerp for now (can be replaced with spring physics)
            let factor = min(1.0, CGFloat(dt) * 60.0)
            currentCursorPosition.x += dx * factor
            currentCursorPosition.y += dy * factor
        }

        injectMouseMove(to: currentCursorPosition)
    }

    private func injectMouseMove(to position: CGPoint) {
        sendInputEvent(eventType: .mouseMove, x: position.x, y: position.y)
    }

    private func moveCursorImmediately(to position: CGPoint) {
        currentCursorPosition = position
        injectMouseMove(to: position)
    }

    private func injectMouseButton(button: MouseButton, pressed: Bool, at position: CGPoint) {
        sendInputEvent(eventType: pressed ? .mouseDown : .mouseUp, button: button, x: position.x, y: position.y)
    }

    private func injectScroll(deltaX: Int16, deltaY: Int16, at position: CGPoint) {
        sendInputEvent(eventType: .scroll, x: position.x, y: position.y, deltaX: deltaX, deltaY: deltaY)
    }

    private func injectKeyEvent(keyCode: UInt16, pressed: Bool, modifiers: UInt32) {
        sendInputEvent(eventType: pressed ? .keyDown : .keyUp, modifiers: modifiers, keyCode: keyCode)
    }

    private func injectModifiersChanged(_ modifiers: UInt32) {
        sendInputEvent(eventType: .modifiersChanged, modifiers: modifiers)
    }

    // MARK: - Coordinate Mapping

    private func mapX(_ x: UInt16) -> UInt16 {
        guard screenWidth > 0 else { return x }
        if macScreenWidth == 0 { return UInt16(min(max(Double(x), 0), Double(screenWidth - 1))) }
        let ratio = Double(x) / Double(macScreenWidth)
        let mapped = ratio * Double(screenWidth)
        return UInt16(min(max(mapped, 0), Double(screenWidth - 1)))
    }

    private func mapY(_ y: UInt16) -> UInt16 {
        guard screenHeight > 0 else { return y }
        if macScreenHeight == 0 { return UInt16(min(max(Double(y), 0), Double(screenHeight - 1))) }
        // Flip Y: macOS origin is bottom-left, iOS is top-left
        let flippedY = max(0.0, Double(macScreenHeight) - 1.0 - Double(y))
        let ratio = flippedY / Double(macScreenHeight)
        let mapped = ratio * Double(screenHeight)
        return UInt16(min(max(mapped, 0), Double(screenHeight - 1)))
    }

    // MARK: - Cleanup

    func cleanup() {
        deactivateInputInjection()
    }
}