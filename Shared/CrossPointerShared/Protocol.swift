//
//  Protocol.swift
//  CrossPointer Shared Protocol (v0.1 & v0.2)
//
//  Defines the binary protocol for wired USB and wireless Wi-Fi communication
//  between macOS host and iPadOS crosspointerd daemon.
//

import Foundation
import CommonCrypto

// MARK: - Protocol Constants
public let PROTOCOL_VERSION: UInt8 = 1
public let PROTOCOL_MAGIC: UInt32 = 0x43505850 // "CPXP"

// MARK: - Frequency & Transport Modes
public enum InputFrequencyMode: Int, CaseIterable, Codable, Identifiable {
    case hz30 = 30
    case hz60 = 60
    case hz120 = 120

    public var id: Int { rawValue }

    public var displayName: String { "\(rawValue) Hz" }

    public var intervalSeconds: TimeInterval {
        1.0 / Double(rawValue)
    }

    public var intervalNanoseconds: UInt64 {
        UInt64(1_000_000_000 / rawValue)
    }
}

public enum TransportKind: String, Codable, CaseIterable, Identifiable {
    case usb = "USB"
    case wireless = "Wi-Fi"

    public var id: String { rawValue }
}

public enum TransportPreference: String, Codable, CaseIterable, Identifiable {
    case auto = "Auto (Prefer USB)"
    case usbOnly = "Wired USB Only"
    case wirelessOnly = "Wireless Wi-Fi Only"

    public var id: String { rawValue }
}

// MARK: - Message Types
public enum MessageType: UInt8 {
    case handshake = 0x01
    case handshakeAck = 0x02
    case inputEvent = 0x10
    case cursorPosition = 0x11
    case keyboardEvent = 0x12
    case scrollEvent = 0x13
    case inputStateSync = 0x14
    case ownershipRequest = 0x20
    case ownershipGrant = 0x21
    case ownershipRelease = 0x22
    case configUpdate = 0x30
    case udpProbeAck = 0x31
    case ping = 0xF0
    case pong = 0xF1
    case telemetryReport = 0xF2
    case disconnect = 0xFF
    case error = 0xFE
}

// MARK: - Input Event Types
public enum InputEventType: UInt8 {
    case mouseMove = 0x01
    case mouseDown = 0x02
    case mouseUp = 0x03
    case mouseDrag = 0x04
    case scroll = 0x05
    case keyDown = 0x10
    case keyUp = 0x11
    case modifiersChanged = 0x12
}

// MARK: - Mouse Buttons
public enum MouseButton: UInt8 {
    case left = 0x01
    case right = 0x02
    case middle = 0x03
    case button4 = 0x04
    case button5 = 0x05
}

// MARK: - Keyboard Modifiers
public struct KeyModifiers: OptionSet {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let capsLock     = KeyModifiers(rawValue: 1 << 0)
    public static let shift        = KeyModifiers(rawValue: 1 << 1)
    public static let control      = KeyModifiers(rawValue: 1 << 2)
    public static let option       = KeyModifiers(rawValue: 1 << 3)
    public static let command      = KeyModifiers(rawValue: 1 << 4)
    public static let numericPad   = KeyModifiers(rawValue: 1 << 5)
    public static let help         = KeyModifiers(rawValue: 1 << 6)
    public static let function     = KeyModifiers(rawValue: 1 << 7)
}

// MARK: - Binary Message Header (24 bytes)
public struct MessageHeader {
    public let magic: UInt32
    public let version: UInt8
    public let messageType: MessageType
    public let reserved: UInt16
    public let payloadLength: UInt32
    public let sequenceNumber: UInt32
    public let timestamp: UInt64  // microseconds or nanoseconds depending on sender

    public static let size = 24

    public init(messageType: MessageType, payloadLength: UInt32, sequenceNumber: UInt32, timestamp: UInt64) {
        self.magic = PROTOCOL_MAGIC
        self.version = PROTOCOL_VERSION
        self.messageType = messageType
        self.reserved = 0
        self.payloadLength = payloadLength
        self.sequenceNumber = sequenceNumber
        self.timestamp = timestamp
    }

    public func toData() -> Data {
        var data = Data(capacity: Self.size)
        data.append(withUnsafeBytes(of: magic.littleEndian) { Data($0) })
        data.append(version)
        data.append(messageType.rawValue)
        data.append(withUnsafeBytes(of: reserved.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: payloadLength.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: sequenceNumber.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: timestamp.littleEndian) { Data($0) })
        return data
    }
}

// MARK: - Payloads

public struct HandshakePayload {
    public let clientType: UInt8  // 0 = Mac, 1 = iPad
    public let screenWidth: UInt16
    public let screenHeight: UInt16
    public let scaleFactor: UInt16
    public let capabilities: UInt32

    public static let size = 14

    public func toData() -> Data {
        var data = Data(capacity: Self.size)
        data.append(clientType)
        data.append(contentsOf: [0, 0, 0])
        data.append(withUnsafeBytes(of: screenWidth.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: screenHeight.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: scaleFactor.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: capabilities.littleEndian) { Data($0) })
        return data
    }
}

public struct HandshakeAckPayload {
    public let udpPort: UInt16
    public let hidBackendCode: UInt8
    public let sessionID: UInt32
    public let sessionKey: Data // 32 bytes (16B AES-CTR encKey + 16B HMAC-SHA256 key)

    public static let size = 40

    public static func fromData(_ data: Data) -> HandshakeAckPayload? {
        guard data.count >= size else { return nil }
        let base = data.startIndex
        let udpPort = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt16.self).littleEndian }
        let hidBackend = data[base + 2]
        let sessionID = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian }
        let keyData = Data(data[(base + 8)..<(base + 40)])
        return HandshakeAckPayload(udpPort: udpPort, hidBackendCode: hidBackend, sessionID: sessionID, sessionKey: keyData)
    }
}

public struct InputEventPayload {
    public let eventType: InputEventType
    public let button: MouseButton
    public let x: UInt16
    public let y: UInt16
    public let deltaX: Int16
    public let deltaY: Int16
    public let modifiers: UInt32
    public let keyCode: UInt16
    public let reserved: UInt16

    public static let size = 18

    public init(
        eventType: InputEventType,
        button: MouseButton,
        x: UInt16,
        y: UInt16,
        deltaX: Int16,
        deltaY: Int16,
        modifiers: UInt32,
        keyCode: UInt16,
        reserved: UInt16
    ) {
        self.eventType = eventType
        self.button = button
        self.x = x
        self.y = y
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.modifiers = modifiers
        self.keyCode = keyCode
        self.reserved = reserved
    }

    public func toData() -> Data {
        var data = Data(capacity: Self.size)
        data.append(eventType.rawValue)
        data.append(button.rawValue)
        data.append(withUnsafeBytes(of: x.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: y.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: deltaX.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: deltaY.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: modifiers.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: keyCode.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: reserved.littleEndian) { Data($0) })
        return data
    }

    public static func fromData(_ data: Data) -> InputEventPayload? {
        guard data.count >= size else { return nil }
        let base = data.startIndex
        let eventType = InputEventType(rawValue: data[base]) ?? .mouseMove
        let button = MouseButton(rawValue: data[base + 1]) ?? .left
        let x = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 2, as: UInt16.self).littleEndian }
        let y = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt16.self).littleEndian }
        let deltaX = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 6, as: Int16.self).littleEndian }
        let deltaY = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: Int16.self).littleEndian }
        let modifiers = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 10, as: UInt32.self).littleEndian }
        let keyCode = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 14, as: UInt16.self).littleEndian }
        let reserved = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt16.self).littleEndian }
        return InputEventPayload(eventType: eventType, button: button, x: x, y: y, deltaX: deltaX, deltaY: deltaY, modifiers: modifiers, keyCode: keyCode, reserved: reserved)
    }
}

public struct InputStateSyncPayload {
    public let buttonMask: UInt8
    public let modifiers: UInt32

    public static let size = 8

    public func toData() -> Data {
        var data = Data(capacity: Self.size)
        data.append(buttonMask)
        data.append(contentsOf: [0, 0, 0])
        data.append(withUnsafeBytes(of: modifiers.littleEndian) { Data($0) })
        return data
    }
}

public struct ConfigUpdatePayload {
    public let targetHz: UInt16
    public let transportMode: UInt8

    public static let size = 4

    public func toData() -> Data {
        var data = Data(capacity: Self.size)
        data.append(withUnsafeBytes(of: targetHz.littleEndian) { Data($0) })
        data.append(transportMode)
        data.append(0)
        return data
    }
}

public struct PongPayload {
    public let clientTimestampNs: UInt64
    public let daemonRxTimestampUs: UInt64
    public let daemonTxTimestampUs: UInt64

    public static let size = 24

    public static func fromData(_ data: Data) -> PongPayload? {
        guard data.count >= size else { return nil }
        let t1 = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian }
        let t2 = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self).littleEndian }
        let t3 = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self).littleEndian }
        return PongPayload(clientTimestampNs: t1, daemonRxTimestampUs: t2, daemonTxTimestampUs: t3)
    }
}

public struct TelemetryReportPayload {
    public let rxPacketsPerSec: UInt32
    public let eventsInjectedPerSec: UInt32
    public let droppedPackets: UInt32
    public let outOfOrderPackets: UInt32
    public let avgProcessUs: UInt32
    public let cpuTenthsPercent: UInt16
    public let hidBackendCode: UInt8

    public static let size = 24

    public static func fromData(_ data: Data) -> TelemetryReportPayload? {
        guard data.count >= size else { return nil }
        let base = data.startIndex
        let rx = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        let inj = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian }
        let drop = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian }
        let ooo = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian }
        let procUs = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian }
        let cpu = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt16.self).littleEndian }
        let backend = data[base + 22]
        return TelemetryReportPayload(
            rxPacketsPerSec: rx,
            eventsInjectedPerSec: inj,
            droppedPackets: drop,
            outOfOrderPackets: ooo,
            avgProcessUs: procUs,
            cpuTenthsPercent: cpu,
            hidBackendCode: backend
        )
    }
}

public struct OwnershipPayload {
    public let requestType: UInt8
    public let clientId: UInt64
    public let reserved: UInt32

    public static let size = 16

    public func toData() -> Data {
        var data = Data(capacity: Self.size)
        data.append(requestType)
        data.append(contentsOf: [0, 0, 0])
        data.append(withUnsafeBytes(of: clientId.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: reserved.littleEndian) { Data($0) })
        return data
    }
}

// MARK: - Compact Encrypted UDP Movement Packet (36 bytes)
// Format: [4B sessionID][4B sequence][8B timestampNs][8B AES-128-CTR ciphertext][12B HMAC-SHA256 tag]
// Plaintext (8 bytes): [2B dx][2B dy][1B buttonMask][1B flags][2B reserved]
public struct UDPMovementPacket {
    public static let wireSize = 36

    public let sessionID: UInt32
    public let sequence: UInt32
    public let timestampNs: UInt64
    public let deltaX: Int16
    public let deltaY: Int16
    public let buttonMask: UInt8
    public let flags: UInt8

    public init(sessionID: UInt32, sequence: UInt32, timestampNs: UInt64, deltaX: Int16, deltaY: Int16, buttonMask: UInt8, flags: UInt8 = 0) {
        self.sessionID = sessionID
        self.sequence = sequence
        self.timestampNs = timestampNs
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.buttonMask = buttonMask
        self.flags = flags
    }

    public func seal(sessionKey: Data) -> Data? {
        guard sessionKey.count >= 32 else { return nil }
        let encKey = sessionKey.prefix(16)
        let macKey = sessionKey.dropFirst(16).prefix(16)

        var plain = [UInt8](repeating: 0, count: 8)
        let dxLE = deltaX.littleEndian
        let dyLE = deltaY.littleEndian
        plain.withUnsafeMutableBytes { ptr in
            ptr.storeBytes(of: dxLE, toByteOffset: 0, as: Int16.self)
            ptr.storeBytes(of: dyLE, toByteOffset: 2, as: Int16.self)
            ptr.storeBytes(of: buttonMask, toByteOffset: 4, as: UInt8.self)
            ptr.storeBytes(of: flags, toByteOffset: 5, as: UInt8.self)
        }

        var iv = [UInt8](repeating: 0, count: 16)
        let sidLE = sessionID.littleEndian
        let seqLE = sequence.littleEndian
        let tsLE = timestampNs.littleEndian
        iv.withUnsafeMutableBytes { ptr in
            ptr.storeBytes(of: sidLE, toByteOffset: 0, as: UInt32.self)
            ptr.storeBytes(of: seqLE, toByteOffset: 4, as: UInt32.self)
            ptr.storeBytes(of: tsLE, toByteOffset: 8, as: UInt64.self)
        }

        var cipher = [UInt8](repeating: 0, count: 8)
        guard Self.aes128CTR(key: encKey, iv: iv, input: plain, output: &cipher) else {
            return nil
        }

        var packet = Data(capacity: Self.wireSize)
        withUnsafeBytes(of: sidLE) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: seqLE) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: tsLE) { packet.append(contentsOf: $0) }
        packet.append(contentsOf: cipher)

        var hmacOut = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        packet.withUnsafeBytes { msgBytes in
            macKey.withUnsafeBytes { keyBytes in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA256),
                    keyBytes.baseAddress,
                    16,
                    msgBytes.baseAddress,
                    24,
                    &hmacOut
                )
            }
        }
        packet.append(contentsOf: hmacOut.prefix(12))
        return packet
    }

    public static func open(_ data: Data, sessionKey: Data) -> UDPMovementPacket? {
        guard data.count == wireSize, sessionKey.count >= 32 else { return nil }
        let encKey = sessionKey.prefix(16)
        let macKey = sessionKey.dropFirst(16).prefix(16)

        var expectedHmac = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { raw in
            macKey.withUnsafeBytes { keyBytes in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA256),
                    keyBytes.baseAddress,
                    16,
                    raw.baseAddress,
                    24,
                    &expectedHmac
                )
            }
        }

        let base = data.startIndex
        var diff: UInt8 = 0
        for i in 0..<12 {
            diff |= (data[base + 24 + i] ^ expectedHmac[i])
        }
        guard diff == 0 else { return nil }

        let sessionID = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        let sequence = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian }
        let timestampNs = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self).littleEndian }

        var iv = [UInt8](repeating: 0, count: 16)
        data.withUnsafeBytes { raw in
            iv.withUnsafeMutableBytes { ivPtr in
                if let src = raw.baseAddress, let dst = ivPtr.baseAddress {
                    memcpy(dst, src, 16)
                }
            }
        }

        let cipherSlice = [UInt8](data[(base + 16)..<(base + 24)])
        var plain = [UInt8](repeating: 0, count: 8)
        guard aes128CTR(key: encKey, iv: iv, input: cipherSlice, output: &plain) else {
            return nil
        }

        let (dx, dy, bMask, f) = plain.withUnsafeBytes { ptr -> (Int16, Int16, UInt8, UInt8) in
            let dxVal = Int16(littleEndian: ptr.loadUnaligned(fromByteOffset: 0, as: Int16.self))
            let dyVal = Int16(littleEndian: ptr.loadUnaligned(fromByteOffset: 2, as: Int16.self))
            return (dxVal, dyVal, ptr.load(fromByteOffset: 4, as: UInt8.self), ptr.load(fromByteOffset: 5, as: UInt8.self))
        }
        return UDPMovementPacket(
            sessionID: sessionID,
            sequence: sequence,
            timestampNs: timestampNs,
            deltaX: dx,
            deltaY: dy,
            buttonMask: bMask,
            flags: f
        )
    }

    private static func aes128CTR(key: Data.SubSequence, iv: [UInt8], input: [UInt8], output: inout [UInt8]) -> Bool {
        var cryptor: CCCryptorRef?
        let createStatus = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt),
                    CCMode(kCCModeCTR),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding),
                    ivPtr.baseAddress,
                    keyPtr.baseAddress,
                    16,
                    nil,
                    0,
                    0,
                    CCModeOptions(kCCModeOptionCTR_BE),
                    &cryptor
                )
            }
        }
        guard createStatus == kCCSuccess, let ref = cryptor else { return false }
        defer { CCCryptorRelease(ref) }

        let inCount = input.count
        let outCount = output.count
        var moved = 0
        let updateStatus = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                CCCryptorUpdate(ref, inPtr.baseAddress, inCount, outPtr.baseAddress, outCount, &moved)
            }
        }
        return updateStatus == kCCSuccess && moved == inCount
    }
}

// MARK: - Pairing Key Derivation
public enum PairingCrypto {
    public static let pskIdentity = Data("crosspointer-v0.2".utf8)

    public static func derivePSK(pairingCode: String) -> Data {
        let material = Data("CrossPointer-v0.2-PSK:\(pairingCode)".utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        material.withUnsafeBytes { ptr in
            _ = CC_SHA256(ptr.baseAddress, CC_LONG(material.count), &digest)
        }
        return Data(digest)
    }
}

// MARK: - Capabilities Bitmask
public struct Capabilities: OptionSet {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let mouseInput      = Capabilities(rawValue: 1 << 0)
    public static let keyboardInput   = Capabilities(rawValue: 1 << 1)
    public static let scrollInput     = Capabilities(rawValue: 1 << 2)
    public static let touchInput      = Capabilities(rawValue: 1 << 3)
    public static let cursorControl   = Capabilities(rawValue: 1 << 4)
    public static let clipboardSync   = Capabilities(rawValue: 1 << 5)
    public static let highPrecision   = Capabilities(rawValue: 1 << 6)
    public static let lowLatency      = Capabilities(rawValue: 1 << 7)
}

// MARK: - Connection State
public enum USBConnectionState: Equatable {
    case disconnected
    case discovering
    case connecting
    case connected
    case reconnecting
    case failed(Error)

    public static func == (lhs: USBConnectionState, rhs: USBConnectionState) -> Bool {
        switch (lhs, rhs) {
        case (.disconnected, .disconnected),
             (.discovering, .discovering),
             (.connecting, .connecting),
             (.connected, .connected),
             (.reconnecting, .reconnecting),
             (.failed, .failed):
            return true
        default:
            return false
        }
    }
}

// MARK: - USB Device Info
public struct USBDeviceInfo {
    public let vendorID: UInt16
    public let productID: UInt16
    public let busNumber: UInt8
    public let deviceAddress: UInt8
    public let speed: UInt8
    public let serialNumber: String?

    public var description: String {
        return "\(String(format: "%04x:%04x", vendorID, productID)) Bus:\(busNumber) Addr:\(deviceAddress)"
    }
}

// MARK: - USB Statistics
public struct USBStatistics {
    public var bytesSent: UInt64 = 0
    public var bytesReceived: UInt64 = 0
    public var packetsSent: UInt64 = 0
    public var packetsReceived: UInt64 = 0
    public var errors: UInt64 = 0
    public var lastActivity: Date = Date()
}

// MARK: - Message Builder
public class MessageBuilder {
    private var sequenceNumber: UInt32 = 0
    private let timestampProvider: () -> UInt64

    public init(timestampProvider: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.timestampProvider = timestampProvider
    }

    public func nextSequence() -> UInt32 {
        sequenceNumber &+= 1
        return sequenceNumber
    }

    public func buildHandshake(clientType: UInt8, screenWidth: UInt16, screenHeight: UInt16, scaleFactor: UInt16, capabilities: Capabilities) -> Data {
        let payload = HandshakePayload(clientType: clientType, screenWidth: screenWidth, screenHeight: screenHeight, scaleFactor: scaleFactor, capabilities: capabilities.rawValue)
        return buildMessage(type: .handshake, payload: payload.toData())
    }

    public func buildHandshakeAck(sequenceNumber: UInt32) -> Data {
        return buildMessage(type: .handshakeAck, payload: Data(), sequence: sequenceNumber)
    }

    public func buildInputEvent(_ event: InputEventPayload) -> Data {
        return buildMessage(type: .inputEvent, payload: event.toData())
    }

    public func buildInputStateSync(buttonMask: UInt8, modifiers: UInt32) -> Data {
        let payload = InputStateSyncPayload(buttonMask: buttonMask, modifiers: modifiers)
        return buildMessage(type: .inputStateSync, payload: payload.toData())
    }

    public func buildConfigUpdate(targetHz: UInt16, transportMode: UInt8) -> Data {
        let payload = ConfigUpdatePayload(targetHz: targetHz, transportMode: transportMode)
        return buildMessage(type: .configUpdate, payload: payload.toData())
    }

    public func buildCursorPosition(x: UInt16, y: UInt16) -> Data {
        var payload = Data()
        payload.append(withUnsafeBytes(of: x.littleEndian) { Data($0) })
        payload.append(withUnsafeBytes(of: y.littleEndian) { Data($0) })
        return buildMessage(type: .cursorPosition, payload: payload)
    }

    public func buildOwnershipRequest(clientId: UInt64) -> Data {
        let payload = OwnershipPayload(requestType: 0, clientId: clientId, reserved: 0)
        return buildMessage(type: .ownershipRequest, payload: payload.toData())
    }

    public func buildOwnershipGrant(clientId: UInt64) -> Data {
        let payload = OwnershipPayload(requestType: 1, clientId: clientId, reserved: 0)
        return buildMessage(type: .ownershipGrant, payload: payload.toData())
    }

    public func buildOwnershipRelease(clientId: UInt64) -> Data {
        let payload = OwnershipPayload(requestType: 2, clientId: clientId, reserved: 0)
        return buildMessage(type: .ownershipRelease, payload: payload.toData())
    }

    public func buildPing(clientTimestampNs: UInt64? = nil) -> Data {
        let ts = clientTimestampNs ?? DispatchTime.now().uptimeNanoseconds
        var payload = Data(capacity: 8)
        payload.append(withUnsafeBytes(of: ts.littleEndian) { Data($0) })
        return buildMessage(type: .ping, payload: payload)
    }

    public func buildPong(sequenceNumber: UInt32) -> Data {
        return buildMessage(type: .pong, payload: Data(), sequence: sequenceNumber)
    }

    public func buildDisconnect() -> Data {
        return buildMessage(type: .disconnect, payload: Data())
    }

    public func buildError(code: UInt32, message: String) -> Data {
        var payload = Data()
        payload.append(withUnsafeBytes(of: code.littleEndian) { Data($0) })
        if let msgData = message.data(using: .utf8) {
            payload.append(msgData)
        }
        return buildMessage(type: .error, payload: payload)
    }

    public func buildMessage(type: MessageType, payload: Data, sequence: UInt32? = nil) -> Data {
        let seq = sequence ?? nextSequence()
        let header = MessageHeader(
            messageType: type,
            payloadLength: UInt32(payload.count),
            sequenceNumber: seq,
            timestamp: timestampProvider()
        )
        var data = header.toData()
        data.append(payload)
        return data
    }
}

// MARK: - Message Parser
public class MessageParser {
    private var buffer = Data()
    private let headerSize = MessageHeader.size

    public init() {}

    public enum ParseResult {
        case complete(Data, MessageHeader)
        case incomplete
        case error(String)
    }

    public func append(_ data: Data) {
        buffer.append(data)
    }

    public func parseNext() -> ParseResult {
        guard buffer.count >= headerSize else { return .incomplete }

        let magic = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        guard magic == PROTOCOL_MAGIC else {
            if let magicIndex = findMagicByte() {
                buffer = Data(buffer.dropFirst(magicIndex))
                return parseNext()
            }
            buffer.removeAll()
            return .error("Invalid header magic")
        }

        let version = buffer[buffer.startIndex + 4]
        guard version == PROTOCOL_VERSION else { return .error("Version mismatch") }

        let messageType = MessageType(rawValue: buffer[buffer.startIndex + 5]) ?? .error
        let payloadLength = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian }
        let sequenceNumber = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian }
        let timestamp = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self).littleEndian }

        let totalSize = headerSize + Int(payloadLength)
        guard buffer.count >= totalSize else { return .incomplete }

        let payloadStart = buffer.startIndex + headerSize
        let payloadEnd = buffer.startIndex + totalSize
        let payload = Data(buffer[payloadStart..<payloadEnd])
        buffer = Data(buffer.dropFirst(totalSize))

        let header = MessageHeader(messageType: messageType, payloadLength: payloadLength, sequenceNumber: sequenceNumber, timestamp: timestamp)
        return .complete(payload, header)
    }

    private func findMagicByte() -> Int? {
        let magicBytes: [UInt8] = [0x50, 0x58, 0x50, 0x43]
        guard buffer.count >= 4 else { return nil }
        let base = buffer.startIndex
        for i in 0...(buffer.count - 4) {
            if buffer[base + i] == magicBytes[0] &&
               buffer[base + i + 1] == magicBytes[1] &&
               buffer[base + i + 2] == magicBytes[2] &&
               buffer[base + i + 3] == magicBytes[3] {
                return i
            }
        }
        return nil
    }

    public func clear() {
        buffer.removeAll()
    }

    public var remainingBytes: Int {
        return buffer.count
    }
}
