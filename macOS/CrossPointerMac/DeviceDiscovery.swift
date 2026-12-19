//
//  DeviceDiscovery.swift
//  CrossPointer Mac
//
//  Discovers CrossPointer iPad daemons over Bonjour (_crosspointer._tcp.).
//

import Foundation
import Network

struct DiscoveredWirelessDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
    let udpPort: UInt16

    static func == (lhs: DiscoveredWirelessDevice, rhs: DiscoveredWirelessDevice) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.udpPort == rhs.udpPort
    }
}

class DeviceDiscovery: ObservableObject {
    @Published var discoveredDevices: [DiscoveredWirelessDevice] = []
    @Published var isSearching = false

    var onDevicesUpdated: (([DiscoveredWirelessDevice]) -> Void)?

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.crosspointer.discovery", qos: .utility)

    func start() {
        guard browser == nil else { return }

        let params = NWParameters()
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: "_crosspointer._tcp", domain: "local.")
        let b = NWBrowser(for: descriptor, using: params)

        b.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .ready:
                    self?.isSearching = true
                case .failed, .cancelled:
                    self?.isSearching = false
                default:
                    break
                }
            }
        }

        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self = self else { return }
            var found: [DiscoveredWirelessDevice] = []
            for result in results {
                guard case let .service(name, type, domain, _) = result.endpoint else { continue }
                var udpPort: UInt16 = 27017
                if case let .bonjour(txt) = result.metadata,
                   let portStr = txt.dictionary["udpPort"],
                   let p = UInt16(portStr) {
                    udpPort = p
                }
                let id = "\(name).\(type).\(domain)"
                found.append(DiscoveredWirelessDevice(id: id, name: name, endpoint: result.endpoint, udpPort: udpPort))
            }

            DispatchQueue.main.async {
                self.discoveredDevices = found
                self.onDevicesUpdated?(found)
            }
        }

        browser = b
        b.start(queue: queue)
    }

    func stop() {
        browser?.cancel()
        browser = nil
        DispatchQueue.main.async {
            self.isSearching = false
            self.discoveredDevices = []
        }
    }
}
