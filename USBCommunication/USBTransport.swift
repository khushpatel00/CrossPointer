//
//  USBTransport.swift
//  CrossPointer USB Communication Layer
//
//  Connects from macOS to the iPad companion app (TCP port 27015)
//  over Lightning/USB using macOS's built-in /var/run/usbmuxd daemon.
//

import Foundation
import Darwin

// MARK: - Constants
let CROSSPOINTER_PORT: UInt16 = 27015
let USBMUXD_SOCKET_PATH = "/var/run/usbmuxd"
let RECONNECT_DELAY_SECONDS: TimeInterval = 1.5
let READ_BUFFER_SIZE = 4096

// MARK: - Connection State
enum USBTransportConnectionState: Equatable {
    case disconnected
    case discovering
    case connecting
    case connected
    case reconnecting
    case failed(Error)

    static func == (lhs: USBTransportConnectionState, rhs: USBTransportConnectionState) -> Bool {
        switch (lhs, rhs) {
        case (.disconnected, .disconnected),
             (.discovering, .discovering),
             (.connecting, .connecting),
             (.connected, .connected),
             (.reconnecting, .reconnecting):
            return true
        case (.failed, .failed):
            return true
        default:
            return false
        }
    }
}

// MARK: - USB Transport Device Info
struct USBTransportDeviceInfo {
    let deviceID: Int
    let vendorID: UInt16
    let productID: UInt16
    let busNumber: UInt8
    let deviceAddress: UInt8
    let speed: UInt8
    let serialNumber: String?

    var description: String {
        return "iPad USB (usbmuxd #\(deviceID)): \(String(format: "%04x:%04x", vendorID, productID))"
    }
}

// MARK: - USB Transport Errors
enum USBTransportError: Error, LocalizedError {
    case socketCreateFailed(Int32)
    case socketConnectFailed(Int32)
    case deviceNotFound
    case connectRejected(Int)
    case invalidResponse
    case sendFailed(Int32)
    case notConnected
    case deviceDisconnected

    var errorDescription: String? {
        switch self {
        case .socketCreateFailed(let err):
            return "Failed to create usbmuxd socket: \(String(cString: strerror(err)))"
        case .socketConnectFailed(let err):
            return "Failed to connect to usbmuxd: \(String(cString: strerror(err)))"
        case .deviceNotFound:
            return "No USB iOS/iPadOS device found"
        case .connectRejected(let code):
            return "usbmuxd connect failed (code \(code) — make sure CrossPointerPad is open on iPad)"
        case .invalidResponse:
            return "Invalid response from usbmuxd"
        case .sendFailed(let err):
            return "Send failed: \(String(cString: strerror(err)))"
        case .notConnected:
            return "Not connected"
        case .deviceDisconnected:
            return "Device disconnected"
        }
    }
}

// MARK: - Delegates
protocol USBTransportDelegate: AnyObject {
    func usbTransport(_ transport: USBTransport, didReceiveData data: Data)
    func usbTransport(_ transport: USBTransport, didConnect deviceInfo: USBTransportDeviceInfo)
    func usbTransport(_ transport: USBTransport, didDisconnect deviceInfo: USBTransportDeviceInfo, error: Error?)
    func usbTransport(_ transport: USBTransport, didFailWithError error: Error)
    func usbTransport(_ transport: USBTransport, connectionStateChanged state: USBTransportConnectionState)
}

protocol USBTransportWrapperDelegate: AnyObject {
    func usbTransportWrapper(_ wrapper: AnyObject, didReceiveData data: Data)
    func usbTransportWrapper(_ wrapper: AnyObject, didConnect deviceInfo: USBTransportDeviceInfo)
    func usbTransportWrapper(_ wrapper: AnyObject, didDisconnect deviceInfo: USBTransportDeviceInfo, error: Error?)
    func usbTransportWrapper(_ wrapper: AnyObject, didFailWithError error: Error)
    func usbTransportWrapper(_ wrapper: AnyObject, connectionStateChanged state: USBTransportConnectionState)
}

// MARK: - usbmuxd Transport
class USBTransport {
    private var tunnelFD: Int32 = -1
    private var deviceInfo: USBTransportDeviceInfo?
    private var isRunning = false
    private var tagCounter: UInt32 = 1

    private let ioQueue = DispatchQueue(label: "com.crosspointer.usbmuxd.io", qos: .userInitiated)
    private let writeQueue = DispatchQueue(label: "com.crosspointer.usbmuxd.write", qos: .userInitiated)

    weak var delegate: USBTransportDelegate?

    private var connectionState: USBTransportConnectionState = .disconnected {
        didSet {
            guard oldValue != connectionState else { return }
            let newState = connectionState
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.delegate?.usbTransport(self, connectionStateChanged: newState)
            }
        }
    }

    init() {}

    deinit {
        stop()
    }

    func start() throws {
        guard !isRunning else { return }
        isRunning = true
        ioQueue.async { [weak self] in
            self?.connectionLoop()
        }
    }

    func stop() {
        isRunning = false
        closeTunnel()
        connectionState = .disconnected
    }

    func send(_ data: Data, completion: @escaping (Result<Int, Error>) -> Void) {
        writeQueue.async { [weak self] in
            guard let self = self, self.tunnelFD >= 0, self.connectionState == .connected else {
                DispatchQueue.main.async {
                    completion(.failure(USBTransportError.notConnected))
                }
                return
            }

            let fd = self.tunnelFD
            let result = self.writeAll(fd: fd, data: data)
            DispatchQueue.main.async {
                switch result {
                case .success(let count):
                    completion(.success(count))
                case .failure(let err):
                    completion(.failure(err))
                }
            }
        }
    }

    private func closeTunnel() {
        let fd = tunnelFD
        tunnelFD = -1
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    private func connectionLoop() {
        var didLogWaiting = false

        while isRunning {
            connectionState = .discovering

            do {
                let device = try findUSBDevice()
                didLogWaiting = false
                connectionState = .connecting

                let fd = try openTunnel(deviceID: device.deviceID, port: CROSSPOINTER_PORT)
                guard isRunning else {
                    close(fd)
                    return
                }

                tunnelFD = fd
                deviceInfo = device
                connectionState = .connected
                print("CrossPointer usbmuxd tunnel connected to \(device.description) on port \(CROSSPOINTER_PORT)")

                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.delegate?.usbTransport(self, didConnect: device)
                }

                readLoop(fd: fd, device: device)
            } catch {
                if case USBTransportError.connectRejected(let code) = error {
                    if !didLogWaiting {
                        print("usbmuxd: waiting for CrossPointerPad on port \(CROSSPOINTER_PORT) (code \(code))")
                        didLogWaiting = true
                    }
                } else if !didLogWaiting {
                    print("usbmuxd: \(error.localizedDescription)")
                    didLogWaiting = true
                }

                if isRunning {
                    connectionState = .reconnecting
                    Thread.sleep(forTimeInterval: RECONNECT_DELAY_SECONDS)
                }
            }
        }
    }

    private func readLoop(fd: Int32, device: USBTransportDeviceInfo) {
        var buffer = [UInt8](repeating: 0, count: READ_BUFFER_SIZE)
        var disconnectError: Error? = nil

        while isRunning && tunnelFD == fd {
            let bytesRead = recv(fd, &buffer, buffer.count, 0)
            if bytesRead > 0 {
                let data = Data(bytes: buffer, count: bytesRead)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.delegate?.usbTransport(self, didReceiveData: data)
                }
            } else if bytesRead == 0 {
                disconnectError = USBTransportError.deviceDisconnected
                break
            } else {
                if errno == EINTR { continue }
                disconnectError = USBTransportError.deviceDisconnected
                break
            }
        }

        if tunnelFD == fd {
            closeTunnel()
        }
        deviceInfo = nil

        if isRunning {
            connectionState = .disconnected
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.delegate?.usbTransport(self, didDisconnect: device, error: disconnectError)
            }
            Thread.sleep(forTimeInterval: RECONNECT_DELAY_SECONDS)
        }
    }

    // MARK: - usbmuxd Protocol Helpers

    private func connectUsbmuxdSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw USBTransportError.socketCreateFailed(errno)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = USBMUXD_SOCKET_PATH.utf8CString
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.baseAddress!.copyMemory(from: pathBytes.withUnsafeBytes { $0.baseAddress! }, byteCount: min(pathBytes.count, raw.count))
        }

        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, len)
            }
        }

        guard result == 0 else {
            let err = errno
            close(fd)
            throw USBTransportError.socketConnectFailed(err)
        }

        return fd
    }

    private func nextTag() -> UInt32 {
        tagCounter &+= 1
        return tagCounter
    }

    private func sendPlist(fd: Int32, dict: [String: Any]) throws {
        let plistData = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        let totalLength = UInt32(16 + plistData.count)
        let version: UInt32 = 1
        let message: UInt32 = 8 // plist message
        let tag = nextTag()

        var packet = Data(capacity: Int(totalLength))
        withUnsafeBytes(of: totalLength.littleEndian) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: version.littleEndian) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: message.littleEndian) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: tag.littleEndian) { packet.append(contentsOf: $0) }
        packet.append(plistData)

        if case .failure(let error) = writeAll(fd: fd, data: packet) {
            throw error
        }
    }

    private func readPlist(fd: Int32) throws -> [String: Any] {
        let header = try readExact(fd: fd, count: 16)
        let totalLength = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        guard totalLength >= 16, totalLength <= 1024 * 1024 else {
            throw USBTransportError.invalidResponse
        }

        let bodyLength = Int(totalLength - 16)
        let body = try readExact(fd: fd, count: bodyLength)
        let obj = try PropertyListSerialization.propertyList(from: body, options: [], format: nil)
        guard let dict = obj as? [String: Any] else {
            throw USBTransportError.invalidResponse
        }
        return dict
    }

    private func findUSBDevice() throws -> USBTransportDeviceInfo {
        let fd = try connectUsbmuxdSocket()
        defer { close(fd) }

        try sendPlist(fd: fd, dict: [
            "MessageType": "ListDevices",
            "ClientVersionString": "CrossPointer",
            "ProgName": "CrossPointer"
        ])

        let response = try readPlist(fd: fd)
        guard let list = response["DeviceList"] as? [[String: Any]] else {
            throw USBTransportError.deviceNotFound
        }

        for entry in list {
            guard let deviceID = entry["DeviceID"] as? Int,
                  let props = entry["Properties"] as? [String: Any] else {
                continue
            }

            let connType = props["ConnectionType"] as? String
            if connType != "USB" {
                continue
            }

            let productID = UInt16(clamping: (props["ProductID"] as? Int) ?? 0)
            let serial = props["SerialNumber"] as? String
            return USBTransportDeviceInfo(
                deviceID: deviceID,
                vendorID: 0x05AC,
                productID: productID,
                busNumber: 0,
                deviceAddress: UInt8(clamping: deviceID),
                speed: 3, // High speed USB default
                serialNumber: serial
            )
        }

        throw USBTransportError.deviceNotFound
    }

    private func openTunnel(deviceID: Int, port: UInt16) throws -> Int32 {
        let fd = try connectUsbmuxdSocket()
        do {
            try sendPlist(fd: fd, dict: [
                "MessageType": "Connect",
                "ClientVersionString": "CrossPointer",
                "ProgName": "CrossPointer",
                "DeviceID": deviceID,
                "PortNumber": Int(port.bigEndian)
            ])

            let response = try readPlist(fd: fd)
            let number = (response["Number"] as? Int) ?? -1
            guard number == 0 else {
                close(fd)
                throw USBTransportError.connectRejected(number)
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private func writeAll(fd: Int32, data: Data) -> Result<Int, Error> {
        var totalSent = 0
        let count = data.count

        return data.withUnsafeBytes { rawBuffer -> Result<Int, Error> in
            guard let base = rawBuffer.baseAddress else { return .success(0) }
            while totalSent < count {
                let sent = Darwin.send(fd, base.advanced(by: totalSent), count - totalSent, 0)
                if sent > 0 {
                    totalSent += sent
                } else if sent < 0 && errno == EINTR {
                    continue
                } else {
                    return .failure(USBTransportError.sendFailed(errno))
                }
            }
            return .success(totalSent)
        }
    }

    private func readExact(fd: Int32, count: Int) throws -> Data {
        var buffer = Data(count: count)
        var received = 0

        try buffer.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { throw USBTransportError.invalidResponse }
            while received < count {
                let n = recv(fd, base.advanced(by: received), count - received, 0)
                if n > 0 {
                    received += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw USBTransportError.deviceDisconnected
                }
            }
        }

        return buffer
    }
}

// MARK: - USB Transport Wrapper
class USBTransportWrapper: USBTransportDelegate {
    private var transport: USBTransport?
    weak var delegate: USBTransportWrapperDelegate?

    init() {
        transport = USBTransport()
        transport?.delegate = self
    }

    func start() throws {
        try transport?.start()
    }

    func stop() {
        transport?.stop()
    }

    func send(_ data: Data, completion: @escaping (Result<Int, Error>) -> Void) {
        transport?.send(data, completion: completion)
    }

    func usbTransport(_ transport: USBTransport, didReceiveData data: Data) {
        delegate?.usbTransportWrapper(self, didReceiveData: data)
    }

    func usbTransport(_ transport: USBTransport, didConnect deviceInfo: USBTransportDeviceInfo) {
        delegate?.usbTransportWrapper(self, didConnect: deviceInfo)
    }

    func usbTransport(_ transport: USBTransport, didDisconnect deviceInfo: USBTransportDeviceInfo, error: Error?) {
        delegate?.usbTransportWrapper(self, didDisconnect: deviceInfo, error: error)
    }

    func usbTransport(_ transport: USBTransport, didFailWithError error: Error) {
        delegate?.usbTransportWrapper(self, didFailWithError: error)
    }

    func usbTransport(_ transport: USBTransport, connectionStateChanged state: USBTransportConnectionState) {
        delegate?.usbTransportWrapper(self, connectionStateChanged: state)
    }
}
