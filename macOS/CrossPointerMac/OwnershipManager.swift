//
//  OwnershipManager.swift
//  CrossPointer Mac
//
//  Manages input ownership switching between Mac and iPad
//

import Foundation
import Combine
import CoreGraphics
import AppKit

class OwnershipManager: ObservableObject {
    // Published properties
    @Published var isOwnedByIPad = false
    @Published var canToggleOwnership = false
    @Published var connectionState: USBConnectionState = .disconnected
    @Published var lastCursorPosition: CGPoint = .zero
    
    // Callbacks
    var onOwnershipChanged: ((Bool) -> Void)?
    var onConnectionStateChanged: ((USBConnectionState) -> Void)?
    
    // Dependencies
    weak var inputManager: MacInputManager?
    weak var usbManager: USBManager?
    
    // State
    private var clientId: UInt64 = 0
    private var ownershipRequested = false
    private var iPadScreenWidth: UInt16 = 0
    private var iPadScreenHeight: UInt16 = 0
    private var macScreenWidth: UInt16 = 0
    private var macScreenHeight: UInt16 = 0
    
    // Coordinate mapping
    private var scaleX: Double = 1.0
    private var scaleY: Double = 1.0
    
    init() {
        clientId = UInt64(ProcessInfo.processInfo.processIdentifier)
    }
    
    // MARK: - Public API
    
    func toggleOwnership() {
        if isOwnedByIPad {
            releaseOwnership()
        } else {
            requestOwnership()
        }
    }
    
    func requestOwnership() {
        guard canToggleOwnership else {
            print("Cannot request ownership: not connected or handshake incomplete")
            return
        }
        
        guard !ownershipRequested else { return }
        
        ownershipRequested = true
        print("Requesting ownership...")
        
        usbManager?.sendOwnershipRequest()
    }
    
    func releaseOwnership() {
        guard isOwnedByIPad else { return }
        
        print("Releasing ownership...")
        usbManager?.sendOwnershipRelease()
        handleOwnershipReleased()
    }
    
    func handleDeviceConnected(_ deviceInfo: USBDeviceInfo) {
        print("Device connected: \(deviceInfo.description)")
        connectionState = .connected
        onConnectionStateChanged?(.connected)
        
        // Update screen dimensions
        updateScreenDimensions()
        
        // Handshake will be sent by USBManager
    }
    
    func handleDeviceDisconnected(_ error: Error?) {
        print("Device disconnected: \(error?.localizedDescription ?? "Unknown")")
        connectionState = .disconnected
        onConnectionStateChanged?(.disconnected)
        
        // Force release ownership
        if isOwnedByIPad {
            handleOwnershipReleased()
        }
        
        ownershipRequested = false
        canToggleOwnership = false
    }
    
    func handleReceivedData(_ data: Data) {
        // Handled by USBManager's protocol parsing
    }
    
    func handleOwnershipGranted() {
        print("Ownership GRANTED - now controlling iPad")
        ownershipRequested = false
        isOwnedByIPad = true
        canToggleOwnership = true
        
        DispatchQueue.main.async { [weak self] in
            self?.onOwnershipChanged?(true)
        }
    }
    
    func handleOwnershipReleased() {
        print("Ownership RELEASED - back to Mac")
        ownershipRequested = false
        isOwnedByIPad = false
        
        DispatchQueue.main.async { [weak self] in
            self?.onOwnershipChanged?(false)
        }
    }
    
    func handleCursorPosition(x: UInt16, y: UInt16) {
        lastCursorPosition = CGPoint(x: Double(x), y: Double(y))
        // Could display a local cursor indicator
    }
    
    // MARK: - Input Event Forwarding
    
    func sendMouseMove(x: UInt16, y: UInt16, deltaX: Int16, deltaY: Int16) {
        guard isOwnedByIPad else { return }
        
        // Map coordinates from Mac screen to iPad screen
        let mappedX = mapX(x)
        let mappedY = mapY(y)
        
        let event = InputEventPayload(
            eventType: .mouseMove,
            button: .left,
            x: mappedX,
            y: mappedY,
            deltaX: deltaX,
            deltaY: deltaY,
            modifiers: inputManager?.modifierFlags ?? 0,
            keyCode: 0,
            reserved: 0
        )
        
        usbManager?.sendInputEvent(event)
    }
    
    func sendMouseButton(button: CGMouseButton, pressed: Bool, x: UInt16, y: UInt16) {
        guard isOwnedByIPad else { return }
        
        let mappedX = mapX(x)
        let mappedY = mapY(y)
        
        let mouseButton: MouseButton
        switch button {
        case .left: mouseButton = .left
        case .right: mouseButton = .right
        case .center: mouseButton = .middle
        @unknown default: mouseButton = .left
        }
        
        let event = InputEventPayload(
            eventType: pressed ? .mouseDown : .mouseUp,
            button: mouseButton,
            x: mappedX,
            y: mappedY,
            deltaX: 0,
            deltaY: 0,
            modifiers: inputManager?.modifierFlags ?? 0,
            keyCode: 0,
            reserved: 0
        )
        
        usbManager?.sendInputEvent(event)
    }
    
    func sendScroll(deltaX: Int16, deltaY: Int16, x: UInt16, y: UInt16, isMomentum: Bool) {
        guard isOwnedByIPad else { return }
        
        let mappedX = mapX(x)
        let mappedY = mapY(y)
        
        let event = InputEventPayload(
            eventType: .scroll,
            button: .left,
            x: mappedX,
            y: mappedY,
            deltaX: deltaX,
            deltaY: deltaY,
            modifiers: inputManager?.modifierFlags ?? 0,
            keyCode: 0,
            reserved: isMomentum ? 1 : 0
        )
        
        usbManager?.sendInputEvent(event)
    }
    
    func sendKeyEvent(keyCode: UInt16, pressed: Bool, modifiers: UInt32) {
        guard isOwnedByIPad else { return }
        
        let event = InputEventPayload(
            eventType: pressed ? .keyDown : .keyUp,
            button: .left,
            x: 0,
            y: 0,
            deltaX: 0,
            deltaY: 0,
            modifiers: modifiers,
            keyCode: keyCode,
            reserved: 0
        )
        
        usbManager?.sendInputEvent(event)
    }
    
    // MARK: - Coordinate Mapping
    
    private func updateScreenDimensions() {
        if let macScreen = NSScreen.main {
            macScreenWidth = UInt16(macScreen.frame.width)
            macScreenHeight = UInt16(macScreen.frame.height)
        }
        
        // iPad dimensions will be received in handshake
        // For now, assume iPad Air 2: 2048x1536 (retina) or 1024x768 (non-retina)
        // We'll use the handshake values when received
        
        updateScaleFactors()
    }
    
    func setIPadScreenDimensions(width: UInt16, height: UInt16) {
        iPadScreenWidth = width
        iPadScreenHeight = height
        updateScaleFactors()
    }
    
    private func updateScaleFactors() {
        if macScreenWidth > 0 && iPadScreenWidth > 0 {
            scaleX = Double(iPadScreenWidth) / Double(macScreenWidth)
        }
        if macScreenHeight > 0 && iPadScreenHeight > 0 {
            scaleY = Double(iPadScreenHeight) / Double(macScreenHeight)
        }
    }
    
    private func mapX(_ x: UInt16) -> UInt16 {
        if iPadScreenWidth == 0 || macScreenWidth == 0 { return x }
        let mapped = Double(x) * scaleX
        return UInt16(min(max(mapped, 0), Double(iPadScreenWidth - 1)))
    }
    
    private func mapY(_ y: UInt16) -> UInt16 {
        if iPadScreenHeight == 0 || macScreenHeight == 0 { return y }
        // Note: macOS origin is bottom-left, iOS origin is top-left
        // We need to flip Y coordinate
        let flippedY = Double(macScreenHeight - 1 - y)
        let mapped = flippedY * scaleY
        let result = Double(iPadScreenHeight - 1) - mapped
        return UInt16(min(max(result, 0), Double(iPadScreenHeight - 1)))
    }
    
    // MARK: - Settings
    
    func setInputManager(_ manager: MacInputManager) {
        self.inputManager = manager
    }
    
    func setUSBManager(_ manager: USBManager) {
        self.usbManager = manager
    }
}
