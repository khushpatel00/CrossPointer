//
//  IPadOwnershipManager.swift
//  CrossPointer iPad
//
//  Manages input ownership on the iPad side
//

import Foundation

class IPadOwnershipManager: ObservableObject {
    @Published var isOwnedByMac = false
    @Published var connectionState: IPadConnectionState = .disconnected

    // Callbacks
    var onOwnershipChanged: ((Bool) -> Void)?

    // Dependencies
    weak var inputManager: IPadInputManager?
    weak var usbManager: IPadUSBManager?

    // State
    private var ownershipRequested = false
    private var macScreenWidth: UInt16 = 0
    private var macScreenHeight: UInt16 = 0

    init() {}

    // MARK: - Public API

    func handleDeviceConnected() {
        print("iPad: Mac connected")
        connectionState = .connected
        ownershipRequested = false
    }

    func handleDeviceDisconnected(_ error: Error?) {
        print("iPad: Mac disconnected: \(error?.localizedDescription ?? "Unknown")")
        connectionState = .disconnected

        if isOwnedByMac {
            handleOwnershipRelease()
        }

        ownershipRequested = false
    }

    func handleReceivedData(_ data: Data) {
        // Handled by USBManager's protocol parsing
    }

    func handleOwnershipRequest() {
        print("iPad: Ownership request received from Mac")
        ownershipRequested = true

        // Grant ownership immediately (or could prompt user)
        grantOwnership()
    }

    func handleOwnershipRelease() {
        print("iPad: Ownership release received from Mac")
        releaseOwnership()
    }

    func handleInputEvent(_ event: InputEventPayload?) {
        guard let event = event, isOwnedByMac else { return }

        switch event.eventType {
        case .mouseMove, .mouseDrag:
            inputManager?.handleMouseMove(x: event.x, y: event.y, deltaX: event.deltaX, deltaY: event.deltaY)
        case .mouseDown:
            inputManager?.handleMouseButton(button: event.button, pressed: true, x: event.x, y: event.y)
        case .mouseUp:
            inputManager?.handleMouseButton(button: event.button, pressed: false, x: event.x, y: event.y)
        case .scroll:
            let isMomentum = event.reserved != 0
            inputManager?.handleScroll(deltaX: event.deltaX, deltaY: event.deltaY, x: event.x, y: event.y, isMomentum: isMomentum)
        case .keyDown:
            inputManager?.handleKeyEvent(keyCode: event.keyCode, pressed: true, modifiers: event.modifiers)
        case .keyUp:
            inputManager?.handleKeyEvent(keyCode: event.keyCode, pressed: false, modifiers: event.modifiers)
        case .modifiersChanged:
            inputManager?.handleModifiersChanged(event.modifiers)
        }
    }

    func setMacScreenDimensions(width: UInt16, height: UInt16) {
        macScreenWidth = width
        macScreenHeight = height
        inputManager?.setMacScreenDimensions(width: width, height: height)
    }

    // MARK: - Ownership Control

    private func grantOwnership() {
        guard !isOwnedByMac else { return }

        isOwnedByMac = true
        ownershipRequested = false

        // Notify USB manager to send grant
        usbManager?.sendOwnershipGrant()

        // Enable input injection
        inputManager?.setInputEnabled(true)

        DispatchQueue.main.async { [weak self] in
            self?.onOwnershipChanged?(true)
        }
    }

    private func releaseOwnership() {
        guard isOwnedByMac else { return }

        isOwnedByMac = false

        // Notify USB manager
        usbManager?.sendOwnershipRelease()

        // Disable input injection
        inputManager?.setInputEnabled(false)

        DispatchQueue.main.async { [weak self] in
            self?.onOwnershipChanged?(false)
        }
    }
}