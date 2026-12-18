//
//  IPadInputManager.swift
//  CrossPointer iPad
//
//  Handles system-wide input injection on jailbroken iPadOS
//  Delegates to the CrossPointerTweak (SpringBoard) for actual IOHIDEventSystem injection
//

import Foundation
import UIKit
import ObjectiveC.runtime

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

    init() {
        screenWidth = UIScreen.main.bounds.width * UIScreen.main.scale
        screenHeight = UIScreen.main.bounds.height * UIScreen.main.scale
        currentCursorPosition = CGPoint(x: screenWidth / 2, y: screenHeight / 2)
        targetCursorPosition = currentCursorPosition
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

    private func notifyTweakInputStateChanged(enabled: Bool) {
        // Communicate with the CrossPointerTweak running in SpringBoard
        // This could be done via:
        // 1. Local Unix domain socket
        // 2. XPC connection
        // 3. CFNotificationCenter (Darwin notifications)
        // 4. Writing to a shared file

        // For v0.1, we'll use a simple approach - the tweak listens on a local port
        // or we use CFNotificationCenterDarwinNotify
        let notificationName = "com.crosspointer.inputstate" as CFString
        let userInfo = ["enabled": enabled] as CFDictionary
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(notificationName), nil, userInfo, true)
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
        // Post to tweak via notification or socket
        // For now, we'll use the same notification mechanism
        let notificationName = "com.crosspointer.mousemove" as CFString
        let userInfo = [
            "x": position.x,
            "y": position.y
        ] as CFDictionary
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(notificationName), nil, userInfo, true)
    }

    private func moveCursorImmediately(to position: CGPoint) {
        currentCursorPosition = position
        injectMouseMove(to: position)
    }

    private func injectMouseButton(button: MouseButton, pressed: Bool, at position: CGPoint) {
        let notificationName = "com.crosspointer.mousebutton" as CFString
        let userInfo = [
            "button": button.rawValue,
            "pressed": pressed,
            "x": position.x,
            "y": position.y
        ] as CFDictionary
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(notificationName), nil, userInfo, true)
    }

    private func injectScroll(deltaX: Int16, deltaY: Int16, at position: CGPoint) {
        let notificationName = "com.crosspointer.scroll" as CFString
        let userInfo = [
            "deltaX": deltaX,
            "deltaY": deltaY,
            "x": position.x,
            "y": position.y
        ] as CFDictionary
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(notificationName), nil, userInfo, true)
    }

    private func injectKeyEvent(keyCode: UInt16, pressed: Bool, modifiers: UInt32) {
        let notificationName = "com.crosspointer.keyevent" as CFString
        let userInfo = [
            "keyCode": keyCode,
            "pressed": pressed,
            "modifiers": modifiers
        ] as CFDictionary
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(notificationName), nil, userInfo, true)
    }

    private func injectModifiersChanged(_ modifiers: UInt32) {
        let notificationName = "com.crosspointer.modifiers" as CFString
        let userInfo = [
            "modifiers": modifiers
        ] as CFDictionary
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(notificationName), nil, userInfo, true)
    }

    // MARK: - Coordinate Mapping

    private func mapX(_ x: UInt16) -> UInt16 {
        if macScreenWidth == 0 { return x }
        let ratio = Double(x) / Double(macScreenWidth)
        let mapped = ratio * Double(screenWidth)
        return UInt16(min(max(mapped, 0), Double(screenWidth - 1)))
    }

    private func mapY(_ y: UInt16) -> UInt16 {
        if macScreenHeight == 0 { return y }
        // Flip Y: macOS origin is bottom-left, iOS is top-left
        let flippedY = Double(macScreenHeight - 1 - y)
        let ratio = flippedY / Double(macScreenHeight)
        let mapped = ratio * Double(screenHeight)
        return UInt16(min(max(mapped, 0), Double(screenHeight - 1)))
    }

    // MARK: - Cleanup

    func cleanup() {
        deactivateInputInjection()
    }
}