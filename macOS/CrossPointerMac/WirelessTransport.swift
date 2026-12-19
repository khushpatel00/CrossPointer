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
import os

class WirelessTransport: InputTransport {
    let kind: TransportKind = .wireless
    weak var delegate: InputTransportDelegate?

    private(set) var isConnected = false
    var supportsFastDatagram: Bool {
        os_unfair_lock_lock(&stateLock)
        let ok = _udpVerified && _udpReady && _udpHasKey
        os_unfair_lock_unlock(&stateLock)
        return ok
    }

    var movementPathDescription: String {
        os_unfair_lock_lock(&stateLock)
        let verified = _udpVerified && _udpReady && _udpHasKey
        let port = udpPort
        os_unfair_lock_unlock(&stateLock)
        return verified ? "Wi-Fi UDP :\(port)" : "Wi-Fi TCP :27018 (Fallback)"
    }

    private let pairingManager: PairingManager
    private let queue = DispatchQueue(label: "com.crosspointer.wireless", qos: .userInteractive)
    private var stateLock = os_unfair_lock_s()
    private var _udpVerified = false
    private var _udpReady = false
    private var _udpHasKey = false

    private var targetEndpoint: NWEndpoint?
    private var controlConnection: NWConnection?
    private var udpConnection: NWConnection?
    private var isStarted = false
    private var reconnectWorkItem: DispatchWorkItem?

    private var udpPort: UInt16 = 27017
    private var udpSessionID: UInt32 = 0
    private var udpSessionKey = Data()
    private var udpSequence: UInt32 = 0
    private var udpMoveSentCount: UInt64 = 0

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
            self.udpMoveSentCount = 0
            os_unfair_lock_lock(&self.stateLock)
            self._udpVerified = false
            self._udpReady = false
            self._udpHasKey = sessionKey.count >= 32
            os_unfair_lock_unlock(&self.stateLock)
            self.setupUDPConnection()
        }
    }

    func confirmFastDatagram(payload: Data) {
        guard payload.count >= 4 else { return }
        let sid = payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        queue.async { [weak self] in
            guard let self = self, sid == self.udpSessionID, self.udpConnection != nil else { return }
            os_unfair_lock_lock(&self.stateLock)
            let wasVerified = self._udpVerified
            self._udpVerified = true
            os_unfair_lock_unlock(&self.stateLock)
            if !wasVerified {
                print("[WirelessTransport] UDP fast-path verified (sid=0x\(String(sid, radix: 16)) port=\(self.udpPort))")
            }
        }
    }

    func sendFastMovement(deltaX: Int16, deltaY: Int16, buttonMask: UInt8, completion: ((Result<Int, Error>) -> Void)?) {
        queue.async { [weak self] in
            guard let self = self, let udp = self.udpConnection, self.udpSessionKey.count >= 32 else {
                completion?(.failure(USBTransportError.notConnected))
                return
            }
            os_unfair_lock_lock(&self.stateLock)
            let ok = self._udpVerified && self._udpReady
            os_unfair_lock_unlock(&self.stateLock)
            guard ok else {
                completion?(.failure(USBTransportError.notConnected))
                return
            }

            self.udpSequence &+= 1
            let seq = self.udpSequence
            let pkt = UDPMovementPacket(
                sessionID: self.udpSessionID,
                sequence: seq,
                timestampNs: DispatchTime.now().uptimeNanoseconds,
                deltaX: deltaX,
                deltaY: deltaY,
                buttonMask: buttonMask
            )
            guard let sealed = pkt.seal(sessionKey: self.udpSessionKey) else {
                completion?(.failure(USBTransportError.invalidResponse))
                return
            }
            self.udpMoveSentCount += 1
            let sentIdx = self.udpMoveSentCount
            if sentIdx == 1 || (sentIdx % 500) == 0 {
                print("[WirelessTransport] UDP move #\(sentIdx) seq=\(seq) dx=\(deltaX) dy=\(deltaY)")
            }
            udp.send(content: sealed, completion: .contentProcessed { [weak self] error in
                if let error = error {
                    if let self = self {
                        os_unfair_lock_lock(&self.stateLock)
                        self._udpVerified = false
                        os_unfair_lock_unlock(&self.stateLock)
                        print("[WirelessTransport] UDP send error (\(error)); falling back to TCP")
                    }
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
        os_unfair_lock_lock(&stateLock)
        _udpVerified = false
        _udpReady = false
        os_unfair_lock_unlock(&stateLock)

        guard let port = NWEndpoint.Port(rawValue: udpPort) else { return }

        let targetHost: NWEndpoint.Host?
        if let remoteEndpoint = controlConnection?.currentPath?.remoteEndpoint,
           case let .hostPort(host, _) = remoteEndpoint {
            targetHost = host
        } else {
            let manual = pairingManager.manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
            targetHost = manual.isEmpty ? nil : NWEndpoint.Host(manual)
        }

        guard let host = targetHost else {
            print("[WirelessTransport] UDP skipped: no resolved host endpoint; using TCP control channel")
            return
        }

        print("[WirelessTransport] Setting up UDP :\(udpPort) to host=\(host)")

        let udpOpts = NWProtocolUDP.Options()
        let params = NWParameters(dtls: nil, udp: udpOpts)
        params.serviceClass = .interactiveVoice

        let udp = NWConnection(host: host, port: port, using: params)
        udp.stateUpdateHandler = { [weak self] state in
            guard let self = self, self.udpConnection === udp else { return }
            switch state {
            case .ready:
                os_unfair_lock_lock(&self.stateLock)
                self._udpReady = true
                os_unfair_lock_unlock(&self.stateLock)
                self.sendUDPProbe(on: udp)
                self.queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self = self, self.udpConnection === udp, !self.supportsFastDatagram else { return }
                    self.sendUDPProbe(on: udp)
                }
                self.observeUDPReceiveErrors(on: udp)
            case .failed(let error):
                os_unfair_lock_lock(&self.stateLock)
                self._udpReady = false
                self._udpVerified = false
                os_unfair_lock_unlock(&self.stateLock)
                print("[WirelessTransport] UDP connection failed (\(error)); using TCP fallback")
            case .cancelled:
                os_unfair_lock_lock(&self.stateLock)
                self._udpReady = false
                self._udpVerified = false
                os_unfair_lock_unlock(&self.stateLock)
            default:
                break
            }
        }
        udpConnection = udp
        udp.start(queue: queue)
    }

    private func sendUDPProbe(on udp: NWConnection) {
        guard udpConnection === udp, udpSessionKey.count >= 32 else { return }
        udpSequence &+= 1
        let pkt = UDPMovementPacket(
            sessionID: udpSessionID,
            sequence: udpSequence,
            timestampNs: DispatchTime.now().uptimeNanoseconds,
            deltaX: 0,
            deltaY: 0,
            buttonMask: 0,
            flags: 0x01
        )
        guard let sealed = pkt.seal(sessionKey: udpSessionKey) else { return }
        udp.send(content: sealed, completion: .contentProcessed { [weak self] error in
            if let error = error {
                print("[WirelessTransport] UDP probe send error: \(error)")
                if let self = self {
                    os_unfair_lock_lock(&self.stateLock)
                    self._udpVerified = false
                    os_unfair_lock_unlock(&self.stateLock)
                }
            }
        })
    }

    private func observeUDPReceiveErrors(on udp: NWConnection) {
        udp.receiveMessage { [weak self] _, _, _, error in
            guard let self = self, self.udpConnection === udp else { return }
            if let error = error {
                os_unfair_lock_lock(&self.stateLock)
                self._udpVerified = false
                os_unfair_lock_unlock(&self.stateLock)
                print("[WirelessTransport] UDP ICMP/receive error (\(error)); using TCP fallback")
                return
            }
            self.observeUDPReceiveErrors(on: udp)
        }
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
        os_unfair_lock_lock(&stateLock)
        _udpVerified = false
        _udpReady = false
        _udpHasKey = false
        os_unfair_lock_unlock(&stateLock)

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
