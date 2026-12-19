//
//  TransportManager.swift
//  CrossPointer Mac
//
//  Coordinates Wired USB (usbmuxd) and Wireless Wi-Fi (Bonjour + TLS-PSK + UDP)
//  transports, applies independent 30/60/120 Hz settings live, and feeds
//  ConnectionMonitor telemetry.
//

import Foundation
import Combine
import AppKit
import os

// MARK: - USB Adapter conforming to InputTransport
class USBTransportAdapter: InputTransport, USBTransportWrapperDelegate {
    let kind: TransportKind = .usb
    weak var delegate: InputTransportDelegate?

    var isConnected: Bool { wrapper.isConnectedState }

    private let wrapper = USBTransportWrapper()

    init() {
        wrapper.delegate = self
    }

    func start() {
        do {
            try wrapper.start()
        } catch {
            delegate?.inputTransport(self, didFailWithError: error)
        }
    }

    func stop() {
        wrapper.stop()
    }

    func sendControl(_ data: Data, completion: ((Result<Int, Error>) -> Void)?) {
        wrapper.send(data, completion: completion)
    }

    func usbTransportWrapper(_ wrapper: AnyObject, didReceiveData data: Data) {
        delegate?.inputTransport(self, didReceiveControlData: data)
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
        delegate?.inputTransport(self, didChangeState: .connected, info: info)
    }

    func usbTransportWrapper(_ wrapper: AnyObject, didDisconnect deviceInfo: USBTransportDeviceInfo, error: Error?) {
        delegate?.inputTransport(self, didChangeState: .disconnected, info: nil)
        if let err = error {
            delegate?.inputTransport(self, didFailWithError: err)
        }
    }

    func usbTransportWrapper(_ wrapper: AnyObject, didFailWithError error: Error) {
        delegate?.inputTransport(self, didFailWithError: error)
    }

    func usbTransportWrapper(_ wrapper: AnyObject, connectionStateChanged state: USBTransportConnectionState) {
        let mapped: USBConnectionState
        switch state {
        case .disconnected: mapped = .disconnected
        case .discovering: mapped = .discovering
        case .connecting: mapped = .connecting
        case .connected: mapped = .connected
        case .reconnecting: mapped = .reconnecting
        case .failed(let error): mapped = .failed(error)
        }
        delegate?.inputTransport(self, didChangeState: mapped, info: nil)
    }
}

// MARK: - Unified Transport Manager
class TransportManager: ObservableObject, InputTransportDelegate {
    private static let wiredRateKey = "wiredInputRateHz"
    private static let wirelessRateKey = "wirelessInputRateHz"
    private static let transportPrefKey = "transportPreference"

    @Published var activeTransportKind: TransportKind = .usb
    @Published var connectionState: USBConnectionState = .disconnected
    @Published var deviceInfo: USBDeviceInfo?
    @Published var statistics = USBStatistics()
    @Published var movementPathDescription: String = "Disconnected"

    @Published var wiredFrequency: InputFrequencyMode {
        didSet {
            UserDefaults.standard.set(wiredFrequency.rawValue, forKey: Self.wiredRateKey)
            applyLiveFrequency()
        }
    }

    @Published var wirelessFrequency: InputFrequencyMode {
        didSet {
            UserDefaults.standard.set(wirelessFrequency.rawValue, forKey: Self.wirelessRateKey)
            applyLiveFrequency()
        }
    }

    @Published var transportPreference: TransportPreference {
        didSet {
            UserDefaults.standard.set(transportPreference.rawValue, forKey: Self.transportPrefKey)
            applyTransportPreference()
        }
    }

    var onDeviceConnected: ((USBDeviceInfo) -> Void)?
    var onDeviceDisconnected: ((USBDeviceInfo, Error?) -> Void)?
    var onError: ((Error) -> Void)?

    weak var ownershipManager: OwnershipManager?

    let pairingManager = PairingManager()
    let discovery = DeviceDiscovery()
    let monitor = ConnectionMonitor()
    let rateScheduler = InputRateScheduler()

    private let usbTransport = USBTransportAdapter()
    private lazy var wirelessTransport = WirelessTransport(pairingManager: pairingManager)

    private var activeTransport: InputTransport?
    private var usbState: USBConnectionState = .disconnected
    private var wifiState: USBConnectionState = .disconnected
    private var usbInfo: USBDeviceInfo?
    private var wifiInfo: USBDeviceInfo?

    private let messageBuilder = MessageBuilder()
    private let messageParser = MessageParser()
    private var statsLock = os_unfair_lock_s()
    private var rawBytesSent: UInt64 = 0
    private var rawBytesReceived: UInt64 = 0
    private var rawPacketsSent: UInt64 = 0
    private var rawPacketsReceived: UInt64 = 0
    private var rawErrors: UInt64 = 0
    private var lastActivity = Date()

    private var pingTimer: Timer?
    private var statsPublishTimer: Timer?
    private var isRunning = false
    private var handshakeCompleted = false

    init() {
        let savedWired = UserDefaults.standard.integer(forKey: Self.wiredRateKey)
        self.wiredFrequency = InputFrequencyMode(rawValue: savedWired) ?? .hz120

        let savedWifi = UserDefaults.standard.integer(forKey: Self.wirelessRateKey)
        self.wirelessFrequency = InputFrequencyMode(rawValue: savedWifi) ?? .hz120

        let savedPref = UserDefaults.standard.string(forKey: Self.transportPrefKey) ?? ""
        self.transportPreference = TransportPreference(rawValue: savedPref) ?? .auto

        usbTransport.delegate = self
        wirelessTransport.delegate = self

        discovery.onDevicesUpdated = { [weak self] devices in
            guard let self = self, let first = devices.first else { return }
            self.wirelessTransport.setTarget(endpoint: first.endpoint, udpPort: first.udpPort)
        }

        pairingManager.onPairingChanged = { [weak self] in
            self?.wirelessTransport.reconnect()
        }

        setupScheduler()
    }

    deinit {
        stop()
    }

    var currentTargetFrequency: InputFrequencyMode {
        activeTransportKind == .usb ? wiredFrequency : wirelessFrequency
    }

    var connectionStateDescription: String {
        switch connectionState {
        case .disconnected: return "Disconnected"
        case .discovering: return "Discovering..."
        case .connecting: return "Connecting..."
        case .connected: return "Connected (\(activeTransportKind.rawValue))"
        case .reconnecting: return "Reconnecting..."
        case .failed(let error): return "Failed: \(error.localizedDescription)"
        }
    }

    var connectionStateColor: NSColor {
        switch connectionState {
        case .connected: return .systemGreen
        case .connecting, .discovering, .reconnecting: return .systemYellow
        case .disconnected, .failed: return .systemRed
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        monitor.start()
        applyLiveFrequency()
        rateScheduler.start()

        statsPublishTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.publishStatisticsSnapshot()
        }

        applyTransportPreference()
    }

    func stop() {
        isRunning = false
        handshakeCompleted = false

        pingTimer?.invalidate()
        pingTimer = nil
        statsPublishTimer?.invalidate()
        statsPublishTimer = nil

        rateScheduler.stop()
        monitor.stop()
        discovery.stop()
        usbTransport.stop()
        wirelessTransport.stop()

        activeTransport = nil
        DispatchQueue.main.async {
            self.connectionState = .disconnected
        }
    }

    func reconnect() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.start()
        }
    }

    func connectToDiscoveredDevice(_ device: DiscoveredWirelessDevice) {
        wirelessTransport.setTarget(endpoint: device.endpoint, udpPort: device.udpPort)
        wirelessTransport.reconnect()
    }

    // MARK: - Protocol Control Messages

    func sendHandshake() {
        let (width, height, scale) = getScreenInfo()
        let caps: Capabilities = [.mouseInput, .keyboardInput, .scrollInput, .cursorControl, .highPrecision, .lowLatency]
        let data = messageBuilder.buildHandshake(clientType: 0, screenWidth: width, screenHeight: height, scaleFactor: scale, capabilities: caps)
        sendControlPacket(data)
    }

    func sendOwnershipRequest() {
        let clientId = UInt64(ProcessInfo.processInfo.processIdentifier)
        sendControlPacket(messageBuilder.buildOwnershipRequest(clientId: clientId))
    }

    func sendOwnershipRelease() {
        let clientId = UInt64(ProcessInfo.processInfo.processIdentifier)
        sendControlPacket(messageBuilder.buildOwnershipRelease(clientId: clientId))
    }

    func sendPing() {
        sendControlPacket(messageBuilder.buildPing())
    }

    func sendConfigUpdate() {
        let modeByte: UInt8 = (activeTransportKind == .usb) ? 0 : 1
        let data = messageBuilder.buildConfigUpdate(targetHz: UInt16(currentTargetFrequency.rawValue), transportMode: modeByte)
        sendControlPacket(data)
    }

    private func sendControlPacket(_ data: Data) {
        guard let transport = activeTransport, transport.isConnected else { return }
        transport.sendControl(data) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let count):
                os_unfair_lock_lock(&self.statsLock)
                self.rawBytesSent += UInt64(count)
                self.rawPacketsSent += 1
                self.lastActivity = Date()
                os_unfair_lock_unlock(&self.statsLock)
                self.monitor.recordSentPacket(isMovement: false)
            case .failure(let error):
                os_unfair_lock_lock(&self.statsLock)
                self.rawErrors += 1
                os_unfair_lock_unlock(&self.statsLock)
                DispatchQueue.main.async {
                    self.onError?(error)
                }
            }
        }
    }

    // MARK: - Input Scheduler Wiring

    private func setupScheduler() {
        rateScheduler.onEventCaptured = { [weak self] in
            self?.monitor.recordCapturedEvent()
        }

        rateScheduler.onFlushMovement = { [weak self] dx, dy, buttonMask in
            guard let self = self, let transport = self.activeTransport, transport.isConnected else { return }

            if transport.supportsFastDatagram {
                transport.sendFastMovement(deltaX: dx, deltaY: dy, buttonMask: buttonMask) { [weak self] result in
                    guard let self = self else { return }
                    if case .success(let count) = result {
                        os_unfair_lock_lock(&self.statsLock)
                        self.rawBytesSent += UInt64(count)
                        self.rawPacketsSent += 1
                        self.lastActivity = Date()
                        os_unfair_lock_unlock(&self.statsLock)
                        self.monitor.recordSentPacket(isMovement: true)
                    } else {
                        os_unfair_lock_lock(&self.statsLock)
                        self.rawErrors += 1
                        os_unfair_lock_unlock(&self.statsLock)
                        self.sendControlMovementFallback(dx: dx, dy: dy, transport: transport)
                    }
                }
            } else {
                self.sendControlMovementFallback(dx: dx, dy: dy, transport: transport)
            }
        }

        rateScheduler.onFlushCriticalEvent = { [weak self] event in
            guard let self = self else { return }
            self.sendControlPacket(self.messageBuilder.buildInputEvent(event))
        }

        rateScheduler.onStateSync = { [weak self] buttonMask, modifiers in
            guard let self = self, self.ownershipManager?.isOwnedByIPad == true else { return }
            self.sendControlPacket(self.messageBuilder.buildInputStateSync(buttonMask: buttonMask, modifiers: modifiers))
        }
    }

    private func sendControlMovementFallback(dx: Int16, dy: Int16, transport: InputTransport) {
        let payload = InputEventPayload(
            eventType: .mouseMove,
            button: .left,
            x: 0,
            y: 0,
            deltaX: dx,
            deltaY: dy,
            modifiers: 0,
            keyCode: 0,
            reserved: 0
        )
        let data = messageBuilder.buildInputEvent(payload)
        transport.sendControl(data) { [weak self] result in
            guard let self = self else { return }
            if case .success(let count) = result {
                os_unfair_lock_lock(&self.statsLock)
                self.rawBytesSent += UInt64(count)
                self.rawPacketsSent += 1
                self.lastActivity = Date()
                os_unfair_lock_unlock(&self.statsLock)
                self.monitor.recordSentPacket(isMovement: true)
            }
        }
    }

    private func applyLiveFrequency() {
        let target = currentTargetFrequency
        rateScheduler.setFrequency(target)
        if handshakeCompleted {
            sendConfigUpdate()
        }
    }

    private func applyTransportPreference() {
        guard isRunning else { return }

        switch transportPreference {
        case .auto:
            usbTransport.start()
            discovery.start()
            wirelessTransport.start()
        case .usbOnly:
            discovery.stop()
            wirelessTransport.stop()
            wifiState = .disconnected
            usbTransport.start()
        case .wirelessOnly:
            usbTransport.stop()
            usbState = .disconnected
            discovery.start()
            wirelessTransport.start()
        }

        selectBestActiveTransport()
    }

    private func selectBestActiveTransport() {
        let chosen: InputTransport?
        let chosenKind: TransportKind
        let chosenState: USBConnectionState
        let chosenInfo: USBDeviceInfo?

        switch transportPreference {
        case .usbOnly:
            chosen = usbTransport.isConnected ? usbTransport : nil
            chosenKind = .usb
            chosenState = usbState
            chosenInfo = usbInfo
        case .wirelessOnly:
            chosen = wirelessTransport.isConnected ? wirelessTransport : nil
            chosenKind = .wireless
            chosenState = wifiState
            chosenInfo = wifiInfo
        case .auto:
            if usbTransport.isConnected {
                chosen = usbTransport
                chosenKind = .usb
                chosenState = .connected
                chosenInfo = usbInfo
            } else if wirelessTransport.isConnected {
                chosen = wirelessTransport
                chosenKind = .wireless
                chosenState = .connected
                chosenInfo = wifiInfo
            } else {
                chosen = nil
                chosenKind = (wifiState == .connecting) ? .wireless : .usb
                chosenState = (usbState == .connecting || wifiState == .connecting) ? .connecting : .discovering
                chosenInfo = nil
            }
        }

        let transportSwitched = (chosen !== activeTransport)
        activeTransport = chosen

        DispatchQueue.main.async {
            self.activeTransportKind = chosenKind
            self.connectionState = chosenState
            self.deviceInfo = chosenInfo
            self.rateScheduler.setFrequency(self.currentTargetFrequency)
        }

        if transportSwitched {
            handshakeCompleted = false
            pingTimer?.invalidate()
            pingTimer = nil

            if let _ = chosen, let info = chosenInfo {
                DispatchQueue.main.async {
                    self.onDeviceConnected?(info)
                }
                sendHandshake()
            }
        }
    }

    // MARK: - InputTransportDelegate

    func inputTransport(_ transport: InputTransport, didChangeState state: USBConnectionState, info: USBDeviceInfo?) {
        if transport.kind == .usb {
            usbState = state
            if let info = info { usbInfo = info }
            if case .disconnected = state {
                usbInfo = nil
                if activeTransport === usbTransport {
                    monitor.recordInterruption()
                    ownershipManager?.handleDeviceDisconnected(nil)
                }
            }
        } else {
            wifiState = state
            if let info = info { wifiInfo = info }
            if case .disconnected = state {
                wifiInfo = nil
                if activeTransport === wirelessTransport {
                    monitor.recordInterruption()
                    ownershipManager?.handleDeviceDisconnected(nil)
                }
            }
        }

        selectBestActiveTransport()
    }

    func inputTransport(_ transport: InputTransport, didReceiveControlData data: Data) {
        guard transport === activeTransport else { return }

        os_unfair_lock_lock(&statsLock)
        rawBytesReceived += UInt64(data.count)
        rawPacketsReceived += 1
        lastActivity = Date()
        os_unfair_lock_unlock(&statsLock)

        messageParser.append(data)
        while true {
            switch messageParser.parseNext() {
            case .complete(let payload, let header):
                handleMessage(type: header.messageType, payload: payload, sequence: header.sequenceNumber, transport: transport)
            case .incomplete:
                return
            case .error(let err):
                print("Parse error: \(err)")
                messageParser.clear()
                return
            }
        }
    }

    func inputTransport(_ transport: InputTransport, didFailWithError error: Error) {
        os_unfair_lock_lock(&statsLock)
        rawErrors += 1
        os_unfair_lock_unlock(&statsLock)
        DispatchQueue.main.async {
            self.onError?(error)
        }
    }

    // MARK: - Control Message Handling

    private func handleMessage(type: MessageType, payload: Data, sequence: UInt32, transport: InputTransport) {
        switch type {
        case .handshakeAck:
            handshakeCompleted = true
            if let ack = HandshakeAckPayload.fromData(payload), transport.kind == .wireless {
                transport.configureFastDatagram(udpPort: ack.udpPort, sessionID: ack.sessionID, sessionKey: ack.sessionKey)
            }
            DispatchQueue.main.async {
                self.ownershipManager?.canToggleOwnership = true
            }
            sendConfigUpdate()
            startPingTimer()

        case .udpProbeAck:
            transport.confirmFastDatagram(payload: payload)

        case .ownershipGrant:
            DispatchQueue.main.async {
                self.ownershipManager?.handleOwnershipGranted()
            }

        case .ownershipRelease:
            DispatchQueue.main.async {
                self.ownershipManager?.handleOwnershipReleased()
            }

        case .pong:
            if let pong = PongPayload.fromData(payload) {
                monitor.recordPong(t1Ns: pong.clientTimestampNs, daemonRxUs: pong.daemonRxTimestampUs, daemonTxUs: pong.daemonTxTimestampUs)
            }

        case .telemetryReport:
            if let report = TelemetryReportPayload.fromData(payload) {
                monitor.recordDaemonTelemetry(report)
            }

        case .ping:
            sendControlPacket(messageBuilder.buildPong(sequenceNumber: sequence))

        case .disconnect:
            handshakeCompleted = false

        default:
            break
        }
    }

    private func startPingTimer() {
        DispatchQueue.main.async {
            self.pingTimer?.invalidate()
            self.pingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.sendPing()
            }
        }
    }

    private func publishStatisticsSnapshot() {
        os_unfair_lock_lock(&statsLock)
        var snap = USBStatistics()
        snap.bytesSent = rawBytesSent
        snap.bytesReceived = rawBytesReceived
        snap.packetsSent = rawPacketsSent
        snap.packetsReceived = rawPacketsReceived
        snap.errors = rawErrors
        snap.lastActivity = lastActivity
        os_unfair_lock_unlock(&statsLock)

        let pathDesc = activeTransport?.movementPathDescription ?? "Disconnected"
        DispatchQueue.main.async {
            self.statistics = snap
            if self.movementPathDescription != pathDesc {
                self.movementPathDescription = pathDesc
            }
        }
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
}
