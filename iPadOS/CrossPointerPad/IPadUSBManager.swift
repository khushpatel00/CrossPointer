//
//  IPadUSBManager.swift
//  CrossPointer iPad
//
//  Manages USB communication on the iPad side
//  Uses usbmuxd-style communication over the USB connection
//

import Foundation
import Network
import UIKit

// MARK: - iPad Connection State
enum IPadConnectionState: Equatable {
    case disconnected
    case listening
    case connected
    case failed(String)  // Store error as string for Equatable conformance

    var description: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .listening: return "Listening for Mac..."
        case .connected: return "Connected"
        case .failed(let error): return "Failed: \(error)"
        }
    }
}

// USBStatistics is imported from CrossPointerShared via Protocol.swift

// MARK: - iPad USB Manager
class IPadUSBManager: ObservableObject {
    @Published var connectionState: IPadConnectionState = .disconnected
    @Published var statistics = USBStatistics()

    // Callbacks
    var onDeviceConnected: (() -> Void)?
    var onDeviceDisconnected: ((Error?) -> Void)?
    var onDataReceived: ((Data) -> Void)?
    var onError: ((Error) -> Void)?

    // Protocol
    private var messageBuilder: MessageBuilder?
    private var messageParser: MessageParser?

    // Network listener (for usbmuxd-style TCP over USB)
    private var listener: NWListener?
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.crosspointer.ipad.usb", qos: .userInitiated)

    // Handshake state
    private var handshakeCompleted = false
    private var macScreenWidth: UInt16 = 0
    private var macScreenHeight: UInt16 = 0
    private var macScaleFactor: UInt16 = 0

    // Ownership manager reference
    weak var ownershipManager: IPadOwnershipManager?

    // iPad screen info (lazy to avoid UIScreen at init time)
    private var iPadScreenWidth: UInt16 { UInt16(UIScreen.main.bounds.width * UIScreen.main.scale) }
    private var iPadScreenHeight: UInt16 { UInt16(UIScreen.main.bounds.height * UIScreen.main.scale) }
    private var iPadScaleFactor: UInt16 { UInt16(clamping: Int(UIScreen.main.scale * 65535)) }

    init() {
        setupProtocol()
    }

    deinit {
        stop()
    }

    // MARK: - Public API

    func start() {
        guard listener == nil else { return }

        setupProtocol()
        connectionState = .listening

        // On jailbroken iPad with usbmuxd, we can listen on localhost:27015
        // The Mac connects via usbmuxd proxy
        // For direct USB, we'd need a kernel extension or USB gadget mode
        // Since this is a companion app, we'll use the network approach via usbmuxd

        do {
            // Try to listen on the standard usbmuxd port
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.includePeerToPeer = true

            listener = try NWListener(using: parameters, on: NWEndpoint.Port(27015))

            listener?.newConnectionHandler = { [weak self] newConnection in
                self?.handleNewConnection(newConnection)
            }

            listener?.stateUpdateHandler = { [weak self] state in
                self?.handleListenerStateChange(state)
            }

            listener?.start(queue: queue)
            print("iPad USB listener started on port 27015")

        } catch {
            connectionState = .failed(error.localizedDescription)
            onError?(error)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil

        connection?.cancel()
        connection = nil

        handshakeCompleted = false

        if connectionState != .disconnected {
            connectionState = .disconnected
        }
    }

    func sendData(_ data: Data) {
        guard let connection = connection, connection.state == .ready else { return }

        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error = error {
                self?.handleSendError(error)
            } else {
                self?.statistics.bytesSent += UInt64(data.count)
                self?.statistics.packetsSent += 1
                self?.statistics.lastActivity = Date()
            }
        })
    }

    func sendHandshakeAck() {
        guard let builder = messageBuilder else { return }
        let data = builder.buildHandshakeAck(sequenceNumber: 0)
        sendData(data)
    }

    func sendOwnershipGrant() {
        guard let builder = messageBuilder else { return }
        let clientId = UInt64(ProcessInfo.processInfo.processIdentifier)
        let data = builder.buildOwnershipGrant(clientId: clientId)
        sendData(data)
    }

    func sendOwnershipRelease() {
        guard let builder = messageBuilder else { return }
        let clientId = UInt64(ProcessInfo.processInfo.processIdentifier)
        let data = builder.buildOwnershipRelease(clientId: clientId)
        sendData(data)
    }

    func sendCursorPosition(x: UInt16, y: UInt16) {
        guard let builder = messageBuilder else { return }
        let data = builder.buildCursorPosition(x: x, y: y)
        sendData(data)
    }

    func sendPong(sequence: UInt32) {
        guard let builder = messageBuilder else { return }
        let data = builder.buildPong(sequenceNumber: sequence)
        sendData(data)
    }

    // MARK: - Protocol Setup

    private func setupProtocol() {
        messageBuilder = MessageBuilder()
        messageParser = MessageParser()
    }

    // MARK: - Connection Handling

    private func handleNewConnection(_ newConnection: NWConnection) {
        // Close existing connection
        connection?.cancel()

        connection = newConnection

        connection?.stateUpdateHandler = { [weak self] state in
            self?.handleConnectionStateChange(state)
        }

        connection?.start(queue: queue)
        receiveLoop()
    }

    private func handleListenerStateChange(_ state: NWListener.State) {
        switch state {
        case .ready:
            print("Listener ready")
        case .failed(let error):
            print("Listener failed: \(error)")
            connectionState = .failed(error.localizedDescription)
            onError?(error)
        case .cancelled:
            print("Listener cancelled")
            connectionState = .disconnected
        default:
            break
        }
    }

    private func handleConnectionStateChange(_ state: NWConnection.State) {
        switch state {
        case .ready:
            print("Connection ready")
            connectionState = .connected
            handshakeCompleted = false
            onDeviceConnected?()

        case .failed(let error):
            print("Connection failed: \(error)")
            connectionState = .failed(error.localizedDescription)
            onDeviceDisconnected?(error)

        case .cancelled:
            print("Connection cancelled")
            connectionState = .disconnected
            onDeviceDisconnected?(nil)

        default:
            break
        }
    }

    // MARK: - Receive Loop

    private func receiveLoop() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }

            if let data = data, !data.isEmpty {
                self.handleReceivedData(data)
            }

            if let error = error {
                print("Receive error: \(error)")
                self.handleSendError(error)
                return
            }

            if isComplete {
                print("Connection closed by peer")
                self.connection?.cancel()
                return
            }

            // Continue receiving
            self.receiveLoop()
        }
    }

    private func handleReceivedData(_ data: Data) {
        statistics.bytesReceived += UInt64(data.count)
        statistics.packetsReceived += 1
        statistics.lastActivity = Date()

        messageParser?.append(data)

        while true {
            let result = messageParser?.parseNext()
            switch result {
            case .complete(let payload, let header):
                handleMessage(type: header.messageType, payload: payload, sequence: header.sequenceNumber)
            case .incomplete:
                return
            case .error(let error):
                print("Parse error: \(error)")
                messageParser?.clear()
                return
            case .none:
                return
            }
        }
    }

    private func handleMessage(type: MessageType, payload: Data, sequence: UInt32) {
        switch type {
        case .handshake:
            handleHandshake(payload)
        case .ownershipRequest:
            handleOwnershipRequest(payload)
        case .ownershipRelease:
            handleOwnershipRelease(payload)
        case .inputEvent:
            handleInputEvent(payload)
        case .ping:
            handlePing(sequence)
        case .disconnect:
            handleDisconnect()
        default:
            print("Unknown message type: \(type)")
        }
    }

    private func handleHandshake(_ payload: Data) {
        guard payload.count >= 14 else { return }

        let clientType = payload[0]
        macScreenWidth = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt16.self).littleEndian }
        macScreenHeight = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 6, as: UInt16.self).littleEndian }
        macScaleFactor = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt16.self).littleEndian }
        let capabilities = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 10, as: UInt32.self).littleEndian }

        print("Handshake from Mac: \(macScreenWidth)x\(macScreenHeight) scale: \(macScaleFactor) caps: \(capabilities)")

        handshakeCompleted = true

        // Send handshake ACK
        sendHandshakeAck()

        // Notify ownership manager of Mac screen dimensions
        ownershipManager?.setMacScreenDimensions(width: macScreenWidth, height: macScreenHeight)
    }

    private func handleOwnershipRequest(_ payload: Data) {
        print("Ownership request received")
        ownershipManager?.handleOwnershipRequest()
    }

    private func handleOwnershipRelease(_ payload: Data) {
        print("Ownership release received")
        ownershipManager?.handleOwnershipRelease()
    }

    private func handleInputEvent(_ payload: Data) {
        guard payload.count >= InputEventPayload.size else { return }

        let event = InputEventPayload.fromData(payload)
        ownershipManager?.handleInputEvent(event)
    }

    private func handlePing(_ sequence: UInt32) {
        sendPong(sequence: sequence)
    }

    private func handleDisconnect() {
        print("Disconnect received from Mac")
        stop()
    }

    private func handleSendError(_ error: Error) {
        statistics.errors += 1
        onError?(error)
    }
}