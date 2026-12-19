//
//  IPadOwnershipManager.swift
//  CrossPointer iPad
//
//  Mirrors input ownership state from crosspointerd and forwards manual
//  request/release actions from the companion UI.
//

import Foundation

class IPadOwnershipManager: ObservableObject {
    @Published var isOwnedByMac = false
    @Published var connectionState: IPadConnectionState = .daemonUnavailable

    var onOwnershipChanged: ((Bool) -> Void)?

    weak var inputManager: IPadInputManager?
    weak var usbManager: IPadUSBManager?

    func updateFromDaemon(_ snapshot: DaemonStatusSnapshot) {
        let newState: IPadConnectionState = (snapshot.usbConnected || snapshot.wifiConnected) ? .connected(snapshot.activeTransport) : .listening
        if connectionState != newState {
            connectionState = newState
        }

        if isOwnedByMac != snapshot.ownedByMac {
            isOwnedByMac = snapshot.ownedByMac
            onOwnershipChanged?(snapshot.ownedByMac)
        }
    }

    func regeneratePairingCode() {
        usbManager?.sendCommand("REGEN_PAIRING")
    }

    func requestControl() {
        usbManager?.sendCommand("REQUEST")
    }

    func releaseControl() {
        usbManager?.sendCommand("RELEASE")
    }

    func resetStats() {
        usbManager?.sendCommand("RESET_STATS")
    }
}
