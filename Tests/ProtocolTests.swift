//
//  ProtocolTests.swift
//  CrossPointer Tests
//
//  Unit tests for the binary protocol
//

import Foundation
import Testing

// Include protocol types for testing
// These would normally be imported from the Shared module

enum MessageType: UInt8 {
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

enum InputEventType: UInt8 {
    case mouseMove = 0x01
    case mouseDown = 0x02
    case mouseUp = 0x03
    case mouseDrag = 0x04
    case scroll = 0x05
    case keyDown = 0x10
    case keyUp = 0x11
    case modifiersChanged = 0x12
}

enum MouseButton: UInt8 {
    case left = 0x01
    case right = 0x02
    case middle = 0x03
    case button4 = 0x04
    case button5 = 0x05
}

struct InputEventPayload {
    let eventType: InputEventType
    let button: MouseButton
    let x: UInt16
    let y: UInt16
    let deltaX: Int16
    let deltaY: Int16
    let modifiers: UInt32
    let keyCode: UInt16
    let reserved: UInt16
    
    static let size = 18
    
    func toData() -> Data {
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
    
    static func fromData(_ data: Data) -> InputEventPayload? {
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

// Message Header
struct MessageHeader: Equatable {
    let magic: UInt32 = 0x43505850
    let version: UInt8 = 1
    let messageType: MessageType
    let payloadLength: UInt32
    let sequenceNumber: UInt32
    let timestamp: UInt64
    
    static let size = 24
    
    func toData() -> Data {
        var data = Data()
        data.append(withUnsafeBytes(of: magic.littleEndian) { Data($0) })
        data.append(version)
        data.append(messageType.rawValue)
        data.append(contentsOf: [0, 0])
        data.append(withUnsafeBytes(of: payloadLength.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: sequenceNumber.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: timestamp.littleEndian) { Data($0) })
        return data
    }
    
    static func fromData(_ data: Data) -> MessageHeader? {
        guard data.count >= size else { return nil }
        let magic = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        guard magic == 0x43505850 else { return nil }
        let version = data[4]
        guard version == 1 else { return nil }
        let messageType = MessageType(rawValue: data[5]) ?? .error
        let payloadLength = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian }
        let sequenceNumber = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian }
        let timestamp = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self).littleEndian }
        return MessageHeader(messageType: messageType, payloadLength: payloadLength, sequenceNumber: sequenceNumber, timestamp: timestamp)
    }
    
    init(messageType: MessageType, payloadLength: UInt32, sequenceNumber: UInt32, timestamp: UInt64) {
        self.messageType = messageType
        self.payloadLength = payloadLength
        self.sequenceNumber = sequenceNumber
        self.timestamp = timestamp
    }
}

// Message Parser
class MessageParser {
    private var buffer = Data()
    private let headerSize = MessageHeader.size
    
    enum ParseResult: Equatable {
        case complete(Data, MessageHeader)
        case incomplete
        case error(String)
    }
    
    func append(_ data: Data) {
        buffer.append(data)
    }
    
    func parseNext() -> ParseResult {
        guard buffer.count >= headerSize else { return .incomplete }
        
        let magic = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        guard magic == 0x43505850 else {
            if let idx = findMagic() {
                buffer = Data(buffer.dropFirst(idx))
                return parseNext()
            }
            buffer.removeAll()
            return .error("Invalid magic")
        }
        
        let version = buffer[buffer.startIndex + 4]
        guard version == 1 else { return .error("Version mismatch") }
        
        let messageType = MessageType(rawValue: buffer[buffer.startIndex + 5]) ?? .error
        let payloadLength = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian }
        let sequenceNumber = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian }
        
        let totalSize = headerSize + Int(payloadLength)
        guard buffer.count >= totalSize else { return .incomplete }
        
        let payload = Data(buffer[(buffer.startIndex + headerSize)..<(buffer.startIndex + totalSize)])
        buffer = Data(buffer.dropFirst(totalSize))
        
        let header = MessageHeader(messageType: messageType, payloadLength: payloadLength, sequenceNumber: sequenceNumber, timestamp: 0)
        return .complete(payload, header)
    }
    
    private func findMagic() -> Int? {
        let magicBytes: [UInt8] = [0x50, 0x58, 0x50, 0x43]
        guard buffer.count >= 4 else { return nil }
        let base = buffer.startIndex
        for i in 0...(buffer.count - 4) {
            if buffer[base + i] == magicBytes[0] && buffer[base + i + 1] == magicBytes[1] && buffer[base + i + 2] == magicBytes[2] && buffer[base + i + 3] == magicBytes[3] {
                return i
            }
        }
        return nil
    }
    
    func clear() {
        buffer.removeAll()
    }
}

// MARK: - Tests

@Suite("Protocol Tests")
struct ProtocolTests {
    
    @Test("InputEventPayload round-trip serialization")
    func testInputEventRoundTrip() {
        let original = InputEventPayload(
            eventType: .mouseMove,
            button: .left,
            x: 100,
            y: 200,
            deltaX: 10,
            deltaY: -5,
            modifiers: 0x00000002, // Shift
            keyCode: 0,
            reserved: 0
        )
        
        let data = original.toData()
        #expect(data.count == InputEventPayload.size)
        
        let parsed = InputEventPayload.fromData(data)
        #expect(parsed != nil)
        #expect(parsed!.eventType == .mouseMove)
        #expect(parsed!.button == .left)
        #expect(parsed!.x == 100)
        #expect(parsed!.y == 200)
        #expect(parsed!.deltaX == 10)
        #expect(parsed!.deltaY == -5)
        #expect(parsed!.modifiers == 0x00000002)
        #expect(parsed!.keyCode == 0)
        #expect(parsed!.reserved == 0)
    }
    
    @Test("InputEventPayload all event types")
    func testAllEventTypes() {
        let eventTypes: [InputEventType] = [.mouseMove, .mouseDown, .mouseUp, .mouseDrag, .scroll, .keyDown, .keyUp, .modifiersChanged]
        
        for eventType in eventTypes {
            let payload = InputEventPayload(
                eventType: eventType,
                button: .left,
                x: 0,
                y: 0,
                deltaX: 0,
                deltaY: 0,
                modifiers: 0,
                keyCode: eventType == .keyDown || eventType == .keyUp ? 0x04 : 0,
                reserved: 0
            )
            
            let data = payload.toData()
            let parsed = InputEventPayload.fromData(data)
            #expect(parsed != nil, "Failed to parse \(eventType)")
            #expect(parsed!.eventType == eventType, "Event type mismatch for \(eventType)")
        }
    }
    
    @Test("InputEventPayload all mouse buttons")
    func testAllMouseButtons() {
        let buttons: [MouseButton] = [.left, .right, .middle, .button4, .button5]
        
        for button in buttons {
            let payload = InputEventPayload(
                eventType: .mouseDown,
                button: button,
                x: 100,
                y: 100,
                deltaX: 0,
                deltaY: 0,
                modifiers: 0,
                keyCode: 0,
                reserved: 0
            )
            
            let data = payload.toData()
            let parsed = InputEventPayload.fromData(data)
            #expect(parsed != nil, "Failed to parse button \(button)")
            #expect(parsed!.button == button, "Button mismatch for \(button)")
        }
    }
    
    @Test("MessageHeader serialization")
    func testMessageHeaderSerialization() {
        let header = MessageHeader(
            messageType: .handshake,
            payloadLength: 12,
            sequenceNumber: 42,
            timestamp: 1234567890
        )
        
        let data = header.toData()
        #expect(data.count == MessageHeader.size)
        
        // Check magic
        let magic = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        #expect(magic == 0x43505850)
        
        // Check version
        #expect(data[4] == 1)
        
        // Check message type
        #expect(data[5] == MessageType.handshake.rawValue)
        
        // Check payload length
        let payloadLen = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian }
        #expect(payloadLen == 12)
        
        // Check sequence
        let seq = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian }
        #expect(seq == 42)
        
        // Check timestamp
        let ts = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self).littleEndian }
        #expect(ts == 1234567890)
    }
    
    @Test("MessageHeader parsing")
    func testMessageHeaderParsing() {
        let header = MessageHeader(
            messageType: .inputEvent,
            payloadLength: 20,
            sequenceNumber: 100,
            timestamp: 9876543210
        )
        
        let data = header.toData()
        let parsed = MessageHeader.fromData(data)
        
        #expect(parsed != nil)
        #expect(parsed!.messageType == .inputEvent)
        #expect(parsed!.payloadLength == 20)
        #expect(parsed!.sequenceNumber == 100)
        #expect(parsed!.timestamp == 9876543210)
    }
    
    @Test("MessageParser complete message")
    func testMessageParserComplete() {
        let parser = MessageParser()
        
        // Build a complete message: header + payload
        let header = MessageHeader(
            messageType: .handshake,
            payloadLength: 12,
            sequenceNumber: 1,
            timestamp: 1000
        )
        var messageData = header.toData()
        
        // Add handshake payload (12 bytes)
        var payload = Data()
        payload.append(0) // client type
        payload.append(contentsOf: [0, 0, 0]) // padding
        payload.append(withUnsafeBytes(of: UInt16(1920).littleEndian) { Data($0) }) // width
        payload.append(withUnsafeBytes(of: UInt16(1080).littleEndian) { Data($0) }) // height
        payload.append(withUnsafeBytes(of: UInt16(65536).littleEndian) { Data($0) }) // scale
        payload.append(withUnsafeBytes(of: UInt32(0xFF).littleEndian) { Data($0) }) // capabilities
        
        messageData.append(payload)
        
        parser.append(messageData)
        
        let result = parser.parseNext()
        switch result {
        case .complete(let payloadData, let parsedHeader):
            #expect(parsedHeader.messageType == .handshake)
            #expect(parsedHeader.payloadLength == 12)
            #expect(payloadData.count == 12)
            #expect(payloadData[0] == 0) // client type
        case .incomplete:
            Issue.record("Expected complete message")
        case .error(let err):
            Issue.record("Parse error: \(err)")
        }
    }
    
    @Test("MessageParser fragmented messages")
    func testMessageParserFragmented() {
        let parser = MessageParser()
        
        // Build a complete message
        let header = MessageHeader(
            messageType: .ping,
            payloadLength: 0,
            sequenceNumber: 1,
            timestamp: 1000
        )
        let messageData = header.toData()
        
        // Send in fragments
        let fragment1 = messageData.prefix(10)
        let fragment2 = messageData.suffix(messageData.count - 10)
        
        parser.append(Data(fragment1))
        var result = parser.parseNext()
        #expect(result == .incomplete, "First fragment should be incomplete")
        
        parser.append(Data(fragment2))
        result = parser.parseNext()
        switch result {
        case .complete(_, let parsedHeader):
            #expect(parsedHeader.messageType == .ping)
        case .incomplete:
            Issue.record("Second fragment should complete the message")
        case .error(let err):
            Issue.record("Parse error: \(err)")
        }
    }
    
    @Test("MessageParser multiple messages")
    func testMessageParserMultipleMessages() {
        let parser = MessageParser()
        
        // Build two messages
        let header1 = MessageHeader(messageType: .ping, payloadLength: 0, sequenceNumber: 1, timestamp: 1000)
        let header2 = MessageHeader(messageType: .pong, payloadLength: 0, sequenceNumber: 1, timestamp: 1001)
        
        var combined = Data()
        combined.append(header1.toData())
        combined.append(header2.toData())
        
        parser.append(combined)
        
        // Parse first
        var result = parser.parseNext()
        switch result {
        case .complete(_, let h):
            #expect(h.messageType == .ping)
        default:
            Issue.record("First message should parse")
        }
        
        // Parse second
        result = parser.parseNext()
        switch result {
        case .complete(_, let h):
            #expect(h.messageType == .pong)
        default:
            Issue.record("Second message should parse")
        }
        
        // Should be incomplete now
        result = parser.parseNext()
        #expect(result == .incomplete)
    }
    
    @Test("MessageParser magic recovery")
    func testMessageParserMagicRecovery() {
        let parser = MessageParser()
        
        // Corrupted data with magic in the middle
        var badData = Data([0x00, 0x00, 0x00, 0x00]) // garbage
        
        let header = MessageHeader(messageType: .ping, payloadLength: 0, sequenceNumber: 1, timestamp: 1000)
        badData.append(header.toData())
        
        parser.append(badData)
        
        let result = parser.parseNext()
        switch result {
        case .complete(_, let h):
            #expect(h.messageType == .ping)
        case .error(let err):
            Issue.record("Should recover from garbage: \(err)")
        case .incomplete:
            Issue.record("Should parse after recovery")
        }
    }
    
    @Test("Coordinate extremes")
    func testCoordinateExtremes() {
        // Test max UInt16 coordinates
        let payload = InputEventPayload(
            eventType: .mouseMove,
            button: .left,
            x: UInt16.max,
            y: UInt16.max,
            deltaX: Int16.max,
            deltaY: Int16.min,
            modifiers: UInt32.max,
            keyCode: UInt16.max,
            reserved: UInt16.max
        )
        
        let data = payload.toData()
        let parsed = InputEventPayload.fromData(data)
        
        #expect(parsed != nil)
        #expect(parsed!.x == UInt16.max)
        #expect(parsed!.y == UInt16.max)
        #expect(parsed!.deltaX == Int16.max)
        #expect(parsed!.deltaY == Int16.min)
        #expect(parsed!.modifiers == UInt32.max)
        #expect(parsed!.keyCode == UInt16.max)
        #expect(parsed!.reserved == UInt16.max)
    }
    
    @Test("Modifier flags bitmask")
    func testModifierFlags() {
        // Test individual modifier bits
        let modifiers: [(UInt32, String)] = [
            (1 << 0, "CapsLock"),
            (1 << 1, "Shift"),
            (1 << 2, "Control"),
            (1 << 3, "Option"),
            (1 << 4, "Command"),
            (1 << 5, "NumericPad"),
            (1 << 6, "Help"),
            (1 << 7, "Function"),
        ]
        
        for (flag, name) in modifiers {
            let payload = InputEventPayload(
                eventType: .modifiersChanged,
                button: .left,
                x: 0, y: 0,
                deltaX: 0, deltaY: 0,
                modifiers: flag,
                keyCode: 0,
                reserved: 0
            )
            
            let data = payload.toData()
            let parsed = InputEventPayload.fromData(data)
            #expect(parsed != nil, "Failed for \(name)")
            #expect(parsed!.modifiers == flag, "Modifier mismatch for \(name)")
        }
        
        // Test combined modifiers
        let combined: UInt32 = (1 << 1) | (1 << 2) | (1 << 4) // Shift + Control + Command
        let payload = InputEventPayload(
            eventType: .modifiersChanged,
            button: .left,
            x: 0, y: 0,
            deltaX: 0, deltaY: 0,
            modifiers: combined,
            keyCode: 0,
            reserved: 0
        )
        
        let parsed = InputEventPayload.fromData(payload.toData())
        #expect(parsed != nil)
        #expect(parsed!.modifiers == combined)
    }
}
