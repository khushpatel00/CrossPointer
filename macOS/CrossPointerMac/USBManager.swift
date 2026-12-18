//
//  USBManager.swift
//  CrossPointer Mac
//
//  Manages USB communication with the iPad
//

import Foundation
import Combine
import AppKit

// MARK: - USB Manager
class USBManager: ObservableObject, USBTransportWrapperDelegate {
    // Published properties for UI
    @Published var connectionState: USBConnectionState = .disconnected
    @Published var deviceInfo: USBDeviceInfo?
    @Published var statistics = USBStatistics()
    @Published var lastReceivedData: Data?
    
    // Callbacks for AppDelegate
    var onDeviceConnected: ((USBDeviceInfo) -> Void)?
    var onDeviceDisconnected: ((USBDeviceInfo, Error?) -> Void)?
    var onDataReceived: ((Data) -> Void)?
    var onError: ((Error) -> Void)?
    
    // Protocol handling
    private var messageBuilder: MessageBuilder?
    private var messageParser: MessageParser?
    private var sequenceNumber: UInt32 = 0
    
    // Connection
    private var usbTransport: USBTransportWrapper?
    private var isRunning = false
    private var reconnectTimer: Timer?
    private var pingTimer: Timer?
    
    // Handshake state
    private var handshakeCompleted = false
    private var iPadScreenWidth: UInt16 = 0
    private var iPadScreenHeight: UInt16 = 0
    private var iPadScaleFactor: UInt16 = 0
    
    // Ownership manager reference
    weak var ownershipManager: OwnershipManager?
    
    init() {
        setupProtocol()
    }
    
    deinit {
        stop()
    }
    
    // MARK: - Public API
    
    var connectionStateDescription: String {
        switch connectionState {
        case .disconnected: return "Disconnected"
        case .discovering: return "Discovering..."
        case .connecting: return "Connecting..."
        case .connected: return "Connected"
        case .reconnecting: return "Reconnecting..."
        case .failed(let error): return "Failed: \(error.localizedDescription)"
        }
    }
    
    var connectionStateColor: NSColor {
        switch connectionState {
        case .connected: return .systemGreen
        case .connecting, .discovering, .reconnecting: return .systemYellow
        case .disconnected: return .systemRed
        case .failed: return .systemRed
        }
    }
    
    func start() {
        guard !isRunning else { return }
        isRunning = true
        
        // Initialize USB transport
        usbTransport = USBTransportWrapper()
        usbTransport?.delegate = self
        
        do {
            try usbTransport?.start()
        } catch {
            connectionState = .failed(error)
            onError?(error)
        }
    }
    
    func stop() {
        isRunning = false
        handshakeCompleted = false
        
        pingTimer?.invalidate()
        pingTimer = nil
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        
        usbTransport?.stop()
        usbTransport = nil
        
        if case .disconnected = connectionState {
            // already disconnected
        } else {
            connectionState = .disconnected
        }
    }
    
    func reconnect() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.start()
        }
    }
    
    func sendData(_ data: Data) {
        usbTransport?.send(data) { [weak self] result in
            switch result {
            case .success(let count):
                self?.statistics.bytesSent += UInt64(count)
                self?.statistics.packetsSent += 1
                self?.statistics.lastActivity = Date()
            case .failure(let error):
                self?.handleSendError(error)
            }
        }
    }
    
    func sendHandshake() {
        guard let builder = messageBuilder else { return }
        
        let (width, height, scale) = getScreenInfo()
        let capabilities: Capabilities = [.mouseInput, .keyboardInput, .scrollInput, .cursorControl, .highPrecision, .lowLatency]
        
        let data = builder.buildHandshake(clientType: 0, screenWidth: width, screenHeight: height, scaleFactor: scale, capabilities: capabilities)
        sendData(data)
    }
    
    func sendOwnershipRequest() {
        guard let builder = messageBuilder else { return }
        let clientId = UInt64(ProcessInfo.processInfo.processIdentifier)
        let data = builder.buildOwnershipRequest(clientId: clientId)
        sendData(data)
    }
    
    func sendOwnershipRelease() {
        guard let builder = messageBuilder else { return }
        let clientId = UInt64(ProcessInfo.processInfo.processIdentifier)
        let data = builder.buildOwnershipRelease(clientId: clientId)
        sendData(data)
    }
    
    func sendInputEvent(_ event: InputEventPayload) {
        guard let builder = messageBuilder else { return }
        let data = builder.buildInputEvent(event)
        sendData(data)
    }
    
    func sendPing() {
        guard let builder = messageBuilder else { return }
        let data = builder.buildPing()
        sendData(data)
    }
    
    // MARK: - Protocol Setup
    
    private func setupProtocol() {
        messageBuilder = MessageBuilder()
        messageParser = MessageParser()
    }
    
    private func getScreenInfo() -> (UInt16, UInt16, UInt16) {
        if let screen = NSScreen.main {
            let width = UInt16(screen.frame.width)
            let height = UInt16(screen.frame.height)
            let scale = UInt16(clamping: Int(screen.backingScaleFactor * 65535))
            return (width, height, scale)
        }
        return (1920, 1080, 65535)
    }
    
    // MARK: - Message Handling
    
    private func handleReceivedData(_ data: Data) {
        lastReceivedData = data
        statistics.bytesReceived += UInt64(data.count)
        statistics.packetsReceived += 1
        statistics.lastActivity = Date()
        
        // Parse messages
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
        case .handshakeAck:
            handleHandshakeAck(payload)
        case .ownershipGrant:
            handleOwnershipGrant(payload)
        case .ownershipRelease:
            handleOwnershipRelease(payload)
        case .cursorPosition:
            handleCursorPosition(payload)
        case .inputEvent:
            // Echo from iPad (shouldn't happen in normal operation)
            break
        case .ping:
            handlePing(sequence)
        case .pong:
            handlePong()
        case .disconnect:
            handleDisconnect()
        case .error:
            handleErrorPayload(payload)
        default:
            print("Unknown message type: \(type)")
        }
    }
    
    private func handleHandshakeAck(_ payload: Data) {
        handshakeCompleted = true
        print("Handshake completed with iPad")

        DispatchQueue.main.async { [weak self] in
            self?.ownershipManager?.canToggleOwnership = true
        }
        
        // Start ping timer
        startPingTimer()
    }
    
    private func handleOwnershipGrant(_ payload: Data) {
        print("Ownership granted by iPad")
        DispatchQueue.main.async { [weak self] in
            self?.ownershipManager?.handleOwnershipGranted()
        }
    }
    
    private func handleOwnershipRelease(_ payload: Data) {
        print("Ownership released by iPad")
        DispatchQueue.main.async { [weak self] in
            self?.ownershipManager?.handleOwnershipReleased()
        }
    }
    
    private func handleCursorPosition(_ payload: Data) {
        guard payload.count >= 4 else { return }
        let x = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt16.self).littleEndian }
        let y = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 2, as: UInt16.self).littleEndian }
        
        DispatchQueue.main.async { [weak self] in
            self?.ownershipManager?.handleCursorPosition(x: x, y: y)
        }
    }
    
    private func handlePing(_ sequence: UInt32) {
        guard let builder = messageBuilder else { return }
        let data = builder.buildPong(sequenceNumber: sequence)
        sendData(data)
    }
    
    private func handlePong() {
        // Ping/pong successful
    }
    
    private func handleDisconnect() {
        print("Received disconnect from iPad")
        stop()
    }
    
    private func handleErrorPayload(_ payload: Data) {
        guard payload.count >= 4 else { return }
        let code = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        let message = String(data: payload.dropFirst(4), encoding: .utf8) ?? "Unknown error"
        print("iPad error [\(code)]: \(message)")
    }
    
    private func handleSendError(_ error: Error) {
        statistics.errors += 1
        onError?(error)
    }
    
    // MARK: - Ping Timer
    
    private func startPingTimer() {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.sendPing()
        }
    }
    
    // MARK: - USBTransportWrapperDelegate
    
    func usbTransportWrapper(_ wrapper: AnyObject, didReceiveData data: Data) {
        handleReceivedData(data)
    }
    
    func usbTransportWrapper(_ wrapper: AnyObject, didConnect deviceInfo: USBTransportDeviceInfo) {
        let info = USBDeviceInfo(
            vendorID: deviceInfo.vendorID,
            productID: deviceInfo.productID,
            busNumber: deviceInfo.busNumber,
            deviceAddress: deviceInfo.deviceAddress,
            speed: deviceInfo.speed,
            serialNumber: deviceInfo.serialNumber
        )
        self.deviceInfo = info
        connectionState = .connected
        onDeviceConnected?(info)
        sendHandshake()
    }
    
    func usbTransportWrapper(_ wrapper: AnyObject, didDisconnect deviceInfo: USBTransportDeviceInfo, error: Error?) {
        let info = USBDeviceInfo(
            vendorID: deviceInfo.vendorID,
            productID: deviceInfo.productID,
            busNumber: deviceInfo.busNumber,
            deviceAddress: deviceInfo.deviceAddress,
            speed: deviceInfo.speed,
            serialNumber: deviceInfo.serialNumber
        )
        handshakeCompleted = false
        pingTimer?.invalidate()
        pingTimer = nil
        self.deviceInfo = nil
        onDeviceDisconnected?(info, error)
    }
    
    func usbTransportWrapper(_ wrapper: AnyObject, didFailWithError error: Error) {
        onError?(error)
    }
    
    func usbTransportWrapper(_ wrapper: AnyObject, connectionStateChanged state: USBTransportConnectionState) {
        let mappedState: USBConnectionState
        switch state {
        case .disconnected: mappedState = .disconnected
        case .discovering: mappedState = .discovering
        case .connecting: mappedState = .connecting
        case .connected: mappedState = .connected
        case .reconnecting: mappedState = .reconnecting
        case .failed(let error): mappedState = .failed(error)
        }
        self.connectionState = mappedState
    }
}
