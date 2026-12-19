//
//  InputTransport.swift
//  CrossPointer Mac
//
//  Unified transport abstraction shared by Wired USB and Wireless Wi-Fi.
//

import Foundation

protocol InputTransportDelegate: AnyObject {
    func inputTransport(_ transport: InputTransport, didChangeState state: USBConnectionState, info: USBDeviceInfo?)
    func inputTransport(_ transport: InputTransport, didReceiveControlData data: Data)
    func inputTransport(_ transport: InputTransport, didFailWithError error: Error)
}

protocol InputTransport: AnyObject {
    var kind: TransportKind { get }
    var isConnected: Bool { get }
    var supportsFastDatagram: Bool { get }
    var movementPathDescription: String { get }
    var delegate: InputTransportDelegate? { get set }

    func start()
    func stop()
    func sendControl(_ data: Data, completion: ((Result<Int, Error>) -> Void)?)
    func configureFastDatagram(udpPort: UInt16, sessionID: UInt32, sessionKey: Data)
    func confirmFastDatagram(payload: Data)
    func sendFastMovement(deltaX: Int16, deltaY: Int16, buttonMask: UInt8, completion: ((Result<Int, Error>) -> Void)?)
}

extension InputTransport {
    var supportsFastDatagram: Bool { false }
    var movementPathDescription: String { kind == .usb ? "USB TCP :27015" : "Wi-Fi TCP :27018" }
    func configureFastDatagram(udpPort: UInt16, sessionID: UInt32, sessionKey: Data) {}
    func confirmFastDatagram(payload: Data) {}
    func sendFastMovement(deltaX: Int16, deltaY: Int16, buttonMask: UInt8, completion: ((Result<Int, Error>) -> Void)?) {
        completion?(.failure(NSError(domain: "CrossPointer", code: -1, userInfo: [NSLocalizedDescriptionKey: "Fast datagram unsupported"])))
    }
}
