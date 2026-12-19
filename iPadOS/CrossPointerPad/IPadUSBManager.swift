//
//  IPadUSBManager.swift
//  CrossPointer iPad
//
//  Configuration, Wi-Fi Pairing & Diagnostics client for the crosspointerd
//  LaunchDaemon (127.0.0.1:27016). Does NOT bind USB/Wi-Fi data ports.
//

import Foundation
import Network
import UIKit

enum IPadConnectionState: Equatable {
    case daemonUnavailable
    case listening
    case connected(String)
    case failed(String)

    var description: String {
        switch self {
        case .daemonUnavailable: return "Daemon Not Running (install crosspointer-input.deb)"
        case .listening: return "Listening on USB (:27015) & Wi-Fi (:27018)"
        case .connected(let via): return "Connected via \(via) (Daemon)"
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
    let wifiConnected: Bool
    let activeTransport: String
    let handshakeCompleted: Bool
    let ownedByMac: Bool
    let pairingCode: String
    let targetHz: UInt16
    let macScreenWidth: UInt16
    let macScreenHeight: UInt16
    let bytesSent: UInt64
    let bytesReceived: UInt64
    let packetsSent: UInt64
    let packetsReceived: UInt64
    let eventsInjected: UInt64
    let rxPacketsPerSec: UInt32
    let eventsInjectedPerSec: UInt32
    let droppedPackets: UInt64
    let outOfOrderPackets: UInt64
    let udpMovementPacketsReceived: UInt64?
    let udpMovementPacketsDropped: UInt64?
    let tcpMovementPacketsReceived: UInt64?
    let lastDecodedDeltaX: Int16?
    let lastDecodedDeltaY: Int16?
    let avgProcessUs: UInt32
    let cpuTenthsPercent: UInt16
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

        if s.usbConnected || s.wifiConnected {
            connectionState = .connected(s.activeTransport)
        } else {
            connectionState = .listening
        }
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
