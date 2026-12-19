//
//  PairingManager.swift
//  CrossPointer Mac
//
//  Manages the 6-digit pairing code and TLS-PSK derivation for authenticated
//  and encrypted Wi-Fi connections.
//

import Foundation

class PairingManager: ObservableObject {
    private static let pairingCodeKey = "wirelessPairingCode"
    private static let manualHostKey = "wirelessManualHost"

    @Published var pairingCode: String {
        didSet {
            UserDefaults.standard.set(pairingCode, forKey: Self.pairingCodeKey)
            onPairingChanged?()
        }
    }

    @Published var manualHost: String {
        didSet {
            UserDefaults.standard.set(manualHost, forKey: Self.manualHostKey)
        }
    }

    var onPairingChanged: (() -> Void)?

    init() {
        self.pairingCode = UserDefaults.standard.string(forKey: Self.pairingCodeKey) ?? ""
        self.manualHost = UserDefaults.standard.string(forKey: Self.manualHostKey) ?? ""
    }

    var isConfigured: Bool {
        pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).count == 6
    }

    var pskData: Data {
        PairingCrypto.derivePSK(pairingCode: pairingCode.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
