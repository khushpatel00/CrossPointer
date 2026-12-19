//
//  IPadInputManager.swift
//  CrossPointer iPad
//
//  Read-only diagnostics mirror for the system HID backend running inside
//  crosspointerd. Does NOT render any cursor or inject input from the IPA.
//

import Foundation

class IPadInputManager: ObservableObject {
    @Published var isInputEnabled = false
    @Published var hidBackend = "Waiting for daemon..."
    @Published var virtualMouseReady = false
    @Published var virtualKeyboardReady = false
    @Published var diagnosticMessage = ""
    @Published var lastEventDescription = "Waiting for connection..."
    @Published var eventCount: UInt64 = 0

    weak var ownershipManager: IPadOwnershipManager?
    weak var usbManager: IPadUSBManager?

    func updateFromSnapshot(_ snapshot: DaemonStatusSnapshot?) {
        guard let s = snapshot else {
            isInputEnabled = false
            hidBackend = "Daemon unavailable"
            virtualMouseReady = false
            virtualKeyboardReady = false
            diagnosticMessage = "Install crosspointer-input.deb via Sileo so crosspointerd runs in background."
            lastEventDescription = "Daemon not running on 127.0.0.1:27016"
            return
        }

        isInputEnabled = s.ownedByMac
        hidBackend = s.hidBackend
        virtualMouseReady = s.virtualMouseReady
        virtualKeyboardReady = s.virtualKeyboardReady
        diagnosticMessage = s.diagnosticMessage
        lastEventDescription = s.lastEvent
        eventCount = s.eventsInjected
    }
}
