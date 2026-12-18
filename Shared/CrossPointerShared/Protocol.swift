//
//  Protocol.swift
//  CrossPointer Shared Protocol
//
//  Defines the binary protocol for USB communication between Mac and iPad
//

import Foundation

// MARK: - Protocol Version
public let PROTOCOL_VERSION: UInt8 = 1

// MARK: - Message Types
public enum MessageType: UInt8, CaseIterable {
    case handshake = 0x01
    case handshakeAck = 0x02
    case inputEvent = 0x10
    case cursorPosition = 0x11
    case keyboardEvent = 0x12
    case scrollEvent = 0x13
    case ownershipRequest = 0x20
    case ownershipGrant = 0x21
    case ownershipRelease = 0x22
    case ping = 0xF0
    case pong = 0xF1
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

// MARK: - Modifier Keys (bitmask)
public struct ModifierFlags: OptionSet {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let capsLock     = ModifierFlags(rawValue: 1 << 0)
    public static let shift        = ModifierFlags(rawValue: 1 << 1)
    public static let control      = ModifierFlags(rawValue: 1 << 2)
    public static let option       = ModifierFlags(rawValue: 1 << 3)
    public static let command      = ModifierFlags(rawValue: 1 << 4)
    public static let numericPad   = ModifierFlags(rawValue: 1 << 5)
    public static let help         = ModifierFlags(rawValue: 1 << 6)
    public static let function     = ModifierFlags(rawValue: 1 << 7)
}

// MARK: - Binary Protocol Structures

// Fixed header for all messages (24 bytes)
public struct MessageHeader {
    public let magic: UInt32 = 0x43505850  // "CPXP" in ASCII
    public let version: UInt8 = PROTOCOL_VERSION
    public let messageType: MessageType
    public let payloadLength: UInt32
    public let sequenceNumber: UInt32
    public let timestamp: UInt64  // microseconds since boot

    public static let size = 24

    public func toData() -> Data {
        var data = Data()
        data.append(withUnsafeBytes(of: magic.littleEndian) { Data($0) })
        data.append(version)
        data.append(messageType.rawValue)
        data.append(contentsOf: [0, 0])  // padding for alignment
        data.append(withUnsafeBytes(of: payloadLength.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: sequenceNumber.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: timestamp.littleEndian) { Data($0) })
        return data
    }

    public static func fromData(_ data: Data) -> MessageHeader? {
        guard data.count >= size else { return nil }
        let magic = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        guard magic == 0x43505850 else { return nil }
        let version = data[4]
        guard version == PROTOCOL_VERSION else { return nil }
        let messageType = MessageType(rawValue: data[5]) ?? .error
        let payloadLength = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian }
        let sequenceNumber = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian }
        let timestamp = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self).littleEndian }
        return MessageHeader(messageType: messageType, payloadLength: payloadLength, sequenceNumber: sequenceNumber, timestamp: timestamp)
    }

    public init(messageType: MessageType, payloadLength: UInt32, sequenceNumber: UInt32, timestamp: UInt64) {
        self.messageType = messageType
        self.payloadLength = payloadLength
        self.sequenceNumber = sequenceNumber
        self.timestamp = timestamp
    }
}

// Handshake payload (sent by Mac to initiate connection)
public struct HandshakePayload {
    public let clientType: UInt8  // 0 = Mac, 1 = iPad
    public let screenWidth: UInt16
    public let screenHeight: UInt16
    public let scaleFactor: UInt16  // fixed point 16.16
    public let capabilities: UInt32  // bitmask of supported features

    public static let size = 12

    public func toData() -> Data {
        var data = Data()
        data.append(clientType)
        data.append(contentsOf: [0, 0, 0])  // padding
        data.append(withUnsafeBytes(of: screenWidth.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: screenHeight.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: scaleFactor.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: capabilities.littleEndian) { Data($0) })
        return data
    }
}

// Input Event Payload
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

    public func toData() -> Data {
        var data = Data()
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

// Ownership payload
public struct OwnershipPayload {
    public let requestType: UInt8  // 0 = request, 1 = grant, 2 = release
    public let clientId: UInt64
    public let reserved: UInt32

    public static let size = 16

    public func toData() -> Data {
        var data = Data()
        data.append(requestType)
        data.append(contentsOf: [0, 0, 0, 0, 0, 0, 0])  // padding
        data.append(withUnsafeBytes(of: clientId.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: reserved.littleEndian) { Data($0) })
        return data
    }
}

// Error payload
public struct ErrorPayload {
    public let errorCode: UInt32
    public let errorMessage: String

    public func toData() -> Data {
        var data = Data()
        data.append(withUnsafeBytes(of: errorCode.littleEndian) { Data($0) })
        let msgData = errorMessage.data(using: .utf8) ?? Data()
        data.append(msgData)
        return data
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
public enum USBConnectionState {
    case disconnected
    case discovering
    case connecting
    case connected
    case reconnecting
    case failed(Error)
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

    public init(timestampProvider: @escaping () -> UInt64 = { UInt64(DispatchTime.now().uptimeNanoseconds / 1000) }) {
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

    public func buildPing() -> Data {
        return buildMessage(type: .ping, payload: Data())
    }

    public func buildPong(sequenceNumber: UInt32) -> Data {
        return buildMessage(type: .pong, payload: Data(), sequence: sequenceNumber)
    }

    public func buildDisconnect() -> Data {
        return buildMessage(type: .disconnect, payload: Data())
    }

    public func buildError(code: UInt32, message: String) -> Data {
        let payload = ErrorPayload(errorCode: code, errorMessage: message)
        return buildMessage(type: .error, payload: payload.toData())
    }

    private func buildMessage(type: MessageType, payload: Data, sequence: UInt32? = nil) -> Data {
        let seq = sequence ?? nextSequence()
        let timestamp = timestampProvider()
        let header = MessageHeader(messageType: type, payloadLength: UInt32(payload.count), sequenceNumber: seq, timestamp: timestamp)
        var data = header.toData()
        data.append(payload)
        return data
    }
}

// MARK: - Message Parser
public class MessageParser {
    private var buffer = Data()
    private let headerSize = MessageHeader.size

    public enum ParseResult {
        case complete(Data, MessageHeader)
        case incomplete
        case error(String)
    }

    public func append(_ data: Data) {
        buffer.append(data)
    }

    public func parseNext() -> ParseResult {
        // Need at least header
        guard buffer.count >= headerSize else { return .incomplete }

        // Parse header (always index from startIndex in case buffer was sliced)
        let magic = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        guard magic == 0x43505850 else {
            // Try to find next magic byte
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

        let totalSize = headerSize + Int(payloadLength)
        guard buffer.count >= totalSize else { return .incomplete }

        // Extract payload and reset buffer startIndex to 0
        let payloadStart = buffer.startIndex + headerSize
        let payloadEnd = buffer.startIndex + totalSize
        let payload = Data(buffer[payloadStart..<payloadEnd])
        buffer = Data(buffer.dropFirst(totalSize))

        let header = MessageHeader(messageType: messageType, payloadLength: payloadLength, sequenceNumber: sequenceNumber, timestamp: 0)
        return .complete(payload, header)
    }

    private func findMagicByte() -> Int? {
        let magicBytes: [UInt8] = [0x50, 0x58, 0x50, 0x43]  // Little-endian "CPXP"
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