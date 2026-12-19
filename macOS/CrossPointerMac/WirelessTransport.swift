//
//  WirelessTransport.swift
//  CrossPointer Mac
//
//  Hybrid Wi-Fi transport:
//   - Reliable TLS-PSK TCP channel (port 27018) for handshake, ownership,
//     clicks, keyboard, scroll, state sync, ping/pong, and telemetry.
//   - Fast AES-128-CTR + HMAC-SHA256 UDP datagram channel (port 27017) for
//     high-frequency (30/60/120 Hz) relative mouse movement.
//

import Foundation
import Network
import Security

class WirelessTransport: InputTransport {
    let kind: TransportKind = .wireless
    weak var delegate: InputTransportDelegate?

    private(set) var isConnected = false
    var supportsFastDatagram: Bool { udpConnection != nil && udpSessionKey.count >= 32 }

    private let pairingManager: PairingManager
    private let queue = DispatchQueue(label: "com.crosspointer.wireless", qos: .userInteractive)

    private var targetEndpoint: NWEndpoint?
    private var controlConnection: NWConnection?
    private var udpConnection: NWConnection?
    private var isStarted = false
    private var reconnectWorkItem: DispatchWorkItem?

    private var udpPort: UInt16 = 27017
    private var udpSessionID: UInt32 = 0
    private var udpSessionKey = Data()
    private var udpSequence: UInt32 = 0

    init(pairingManager: PairingManager) {
        self.pairingManager = pairingManager
    }

    func setTarget(endpoint: NWEndpoint?, udpPort: UInt16 = 27017) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.targetEndpoint = endpoint
            self.udpPort = udpPort
            if self.isStarted && !self.isConnected && endpoint != nil {
                self.connectControl()
            }
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self = self, !self.isStarted else { return }
            self.isStarted = true
            self.connectControl()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.isStarted = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.tearDownConnections(notify: false, error: nil)
        }
    }

    func reconnect() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.tearDownConnections(notify: false, error: nil)
            if self.isStarted {
                self.connectControl()
            }
        }
    }

    func sendControl(_ data: Data, completion: ((Result<Int, Error>) -> Void)?) {
        queue.async { [weak self] in
            guard let self = self, let conn = self.controlConnection, self.isConnected else {
                completion?(.failure(USBTransportError.notConnected))
                return
            }
            conn.send(content: data, completion: .contentProcessed { error in
                if let error = error {
                    completion?(.failure(error))
                } else {
                    completion?(.success(data.count))
                }
            })
        }
    }

    func configureFastDatagram(udpPort: UInt16, sessionID: UInt32, sessionKey: Data) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.udpPort = udpPort
            self.udpSessionID = sessionID
            self.udpSessionKey = sessionKey
            self.udpSequence = 0
            self.setupUDPConnection()
        }
    }

    func sendFastMovement(deltaX: Int16, deltaY: Int16, buttonMask: UInt8, completion: ((Result<Int, Error>) -> Void)?) {
        queue.async { [weak self] in
            guard let self = self, let udp = self.udpConnection, self.udpSessionKey.count >= 32 else {
                completion?(.failure(USBTransportError.notConnected))
                return
            }
            self.udpSequence &+= 1
            let pkt = UDPMovementPacket(
                sessionID: self.udpSessionID,
                sequence: self.udpSequence,
                timestampNs: DispatchTime.now().uptimeNanoseconds,
                deltaX: deltaX,
                deltaY: deltaY,
                buttonMask: buttonMask
            )
            guard let sealed = pkt.seal(sessionKey: self.udpSessionKey) else {
                completion?(.failure(USBTransportError.invalidResponse))
                return
            }
            udp.send(content: sealed, completion: .contentProcessed { error in
                if let error = error {
                    completion?(.failure(error))
                } else {
                    completion?(.success(sealed.count))
                }
            })
        }
    }

    // MARK: - Private Connection Management

    private func resolvedEndpoint() -> NWEndpoint? {
        if let ep = targetEndpoint { return ep }
        let manual = pairingManager.manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty {
            return NWEndpoint.hostPort(host: NWEndpoint.Host(manual), port: 27018)
        }
        return nil
    }

    private func connectControl() {
        guard isStarted, controlConnection == nil else { return }
        guard pairingManager.isConfigured else {
            delegate?.inputTransport(self, didChangeState: .disconnected, info: nil)
            return
        }
        guard let endpoint = resolvedEndpoint() else {
            delegate?.inputTransport(self, didChangeState: .discovering, info: nil)
            scheduleReconnect()
            return
        }

        delegate?.inputTransport(self, didChangeState: .connecting, info: nil)

        let tlsOpts = NWProtocolTLS.Options()
        let sec = tlsOpts.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv12)
        if let cipher = tls_ciphersuite_t(rawValue: 0x00A8) {
            sec_protocol_options_append_tls_ciphersuite(sec, cipher)
        }
        let psk = pairingManager.pskData
        let id = PairingCrypto.pskIdentity
        let dPsk = psk.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
        let dId = id.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
        sec_protocol_options_add_pre_shared_key(sec, dPsk, dId)

        let tcpOpts = NWProtocolTCP.Options()
        tcpOpts.noDelay = true
        tcpOpts.enableKeepalive = true
        tcpOpts.keepaliveIdle = 2
        tcpOpts.keepaliveInterval = 1
        tcpOpts.keepaliveCount = 3

        let params = NWParameters(tls: tlsOpts, tcp: tcpOpts)
        params.serviceClass = .interactiveVoice

        let conn = NWConnection(to: endpoint, using: params)
        controlConnection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self, self.controlConnection === conn else { return }
            switch state {
            case .ready:
                self.isConnected = true
                let info = USBDeviceInfo(
                    vendorID: 0x05AC,
                    productID: 0x0002,
                    busNumber: 0,
                    deviceAddress: 0,
                    speed: 5,
                    serialNumber: "Wi-Fi TLS-PSK"
                )
                self.delegate?.inputTransport(self, didChangeState: .connected, info: info)
                self.receiveLoop(on: conn)
            case .failed(let error):
                self.tearDownConnections(notify: true, error: error)
                self.scheduleReconnect()
            case .cancelled:
                self.tearDownConnections(notify: false, error: nil)
            default:
                break
            }
        }

        conn.start(queue: queue)
    }

    private func setupUDPConnection() {
        udpConnection?.cancel()
        udpConnection = nil

        guard let remoteEndpoint = controlConnection?.currentPath?.remoteEndpoint,
              case let .hostPort(host, _) = remoteEndpoint,
              let port = NWEndpoint.Port(rawValue: udpPort) else {
            return
        }

        let udpOpts = NWProtocolUDP.Options()
        let params = NWParameters(dtls: nil, udp: udpOpts)
        params.serviceClass = .interactiveVoice

        let udp = NWConnection(host: host, port: port, using: params)
        udp.start(queue: queue)
        udpConnection = udp
    }

    private func receiveLoop(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self, self.controlConnection === conn else { return }

            if let data = data, !data.isEmpty {
                self.delegate?.inputTransport(self, didReceiveControlData: data)
            }

            if let error = error {
                self.tearDownConnections(notify: true, error: error)
                self.scheduleReconnect()
                return
            }

            if isComplete {
                self.tearDownConnections(notify: true, error: USBTransportError.deviceDisconnected)
                self.scheduleReconnect()
                return
            }

            self.receiveLoop(on: conn)
        }
    }

    private func tearDownConnections(notify: Bool, error: Error?) {
        let wasConnected = isConnected
        isConnected = false

        controlConnection?.cancel()
        controlConnection = nil
        udpConnection?.cancel()
        udpConnection = nil
        udpSessionKey.removeAll(keepingCapacity: false)

        if notify && wasConnected {
            delegate?.inputTransport(self, didChangeState: .disconnected, info: nil)
            if let err = error {
                delegate?.inputTransport(self, didFailWithError: err)
            }
        }
    }

    private func scheduleReconnect() {
        guard isStarted else { return }
        reconnectWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.connectControl()
        }
        reconnectWorkItem = item
        queue.asyncAfter(deadline: .now() + 1.5, execute: item)
    }
}
