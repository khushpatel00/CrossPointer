//
//  IPadUSBManager.swift
//  CrossPointer iPad
//
//  Configuration & Diagnostics client for the crosspointerd LaunchDaemon
//  (127.0.0.1:27016). Does NOT bind port 27015 — crosspointerd owns the
//  USB connection independently so the companion app can close or suspend
//  without interrupting system-wide pointer/keyboard control.
//

import Foundation
import Network
import UIKit

enum IPadConnectionState: Equatable {
    case daemonUnavailable
    case listening
    case connected
    case failed(String)

    var description: String {
        switch self {
        case .daemonUnavailable: return "Daemon Not Running (install crosspointer-input.deb)"
        case .listening: return "Listening for Mac on :27015 (Daemon)"
        case .connected: return "Connected to Mac (Daemon)"
        case .failed(let error): return "Failed: \(error)"
        }
    }
}

struct DaemonStatusSnapshot: Decodable {
    let daemonRunning: Bool
    let hidBackend: String
    let virtualMouseReady: Bool
    let virtualKeyboardReady: Bool
    let diagnosticMessage: String
    let usbConnected: Bool
    let handshakeCompleted: Bool
    let ownedByMac: Bool
    let macScreenWidth: UInt16
    let macScreenHeight: UInt16
    let bytesSent: UInt64
    let bytesReceived: UInt64
    let packetsSent: UInt64
    let packetsReceived: UInt64
    let eventsInjected: UInt64
    let errors: UInt64
    let lastEvent: String
}

class IPadUSBManager: ObservableObject {
    @Published var connectionState: IPadConnectionState = .daemonUnavailable
    @Published var statistics = USBStatistics()
    @Published var latestSnapshot: DaemonStatusSnapshot?

    var onSnapshotUpdated: ((DaemonStatusSnapshot?) -> Void)?

    weak var ownershipManager: IPadOwnershipManager?

    private var pollTimer: Timer?
    private let queue = DispatchQueue(label: "com.crosspointer.ipad.diagclient", qos: .utility)
    private var isPolling = false

    func start() {
        guard pollTimer == nil else { return }
        pollDaemon(command: "GET_STATUS")
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.pollDaemon(command: "GET_STATUS")
        }
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func sendCommand(_ command: String) {
        pollDaemon(command: command)
    }

    private func pollDaemon(command: String) {
        if command == "GET_STATUS" && isPolling { return }
        if command == "GET_STATUS" { isPolling = true }

        guard let port = NWEndpoint.Port(rawValue: 27016) else { return }
        let conn = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: port, using: .tcp)

        var finished = false
        let finish: (DaemonStatusSnapshot?) -> Void = { [weak self] snapshot in
            guard !finished else { return }
            finished = true
            conn.cancel()

            DispatchQueue.main.async {
                guard let self = self else { return }
                if command == "GET_STATUS" { self.isPolling = false }
                self.applySnapshot(snapshot)
            }
        }

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let payload = Data((command + "\n").utf8)
                conn.send(content: payload, completion: .contentProcessed { error in
                    if error != nil {
                        finish(nil)
                        return
                    }
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                        guard let data = data,
                              let snapshot = try? JSONDecoder().decode(DaemonStatusSnapshot.self, from: data) else {
                            finish(nil)
                            return
                        }
                        finish(snapshot)
                    }
                })
            case .failed, .cancelled:
                finish(nil)
            default:
                break
            }
        }

        conn.start(queue: queue)

        queue.asyncAfter(deadline: .now() + 0.4) {
            finish(nil)
        }
    }

    private func applySnapshot(_ snapshot: DaemonStatusSnapshot?) {
        latestSnapshot = snapshot
        guard let s = snapshot else {
            connectionState = .daemonUnavailable
            onSnapshotUpdated?(nil)
            return
        }

        connectionState = s.usbConnected ? .connected : .listening
        statistics.bytesSent = s.bytesSent
        statistics.bytesReceived = s.bytesReceived
        statistics.packetsSent = s.packetsSent
        statistics.packetsReceived = s.packetsReceived
        statistics.errors = s.errors
        statistics.lastActivity = Date()

        ownershipManager?.updateFromDaemon(s)
        onSnapshotUpdated?(s)
    }
}
