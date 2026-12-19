//
//  SettingsWindow.swift
//  CrossPointer Mac
//
//  Settings window for the Mac app (v0.2)
//

import SwiftUI

class SettingsWindow: NSWindow {
    init(
        transportManager: TransportManager,
        monitor: ConnectionMonitor,
        discovery: DeviceDiscovery,
        pairingManager: PairingManager
    ) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        title = "CrossPointer Settings"
        let view = SettingsView()
            .environmentObject(transportManager)
            .environmentObject(monitor)
            .environmentObject(discovery)
            .environmentObject(pairingManager)
        contentView = NSHostingView(rootView: view)
        center()
        isReleasedWhenClosed = false
    }
}

struct SettingsView: View {
    @EnvironmentObject var transportManager: TransportManager
    @EnvironmentObject var monitor: ConnectionMonitor
    @EnvironmentObject var discovery: DeviceDiscovery
    @EnvironmentObject var pairingManager: PairingManager

    @AppStorage("autoConnect") private var autoConnect = true
    @AppStorage("startAtLogin") private var startAtLogin = false
    @AppStorage("showNotifications") private var showNotifications = true

    var body: some View {
        Form {
            Section("Input Performance") {
                Picker("Wired Input Rate", selection: $transportManager.wiredFrequency) {
                    ForEach(InputFrequencyMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Wireless Input Rate", selection: $transportManager.wirelessFrequency) {
                    ForEach(InputFrequencyMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Transport Mode", selection: $transportManager.transportPreference) {
                    ForEach(TransportPreference.allCases) { pref in
                        Text(pref.rawValue).tag(pref)
                    }
                }

                LabeledContent("Active Transport", value: transportManager.activeTransportKind.rawValue)
                LabeledContent("Connection Status", value: transportManager.connectionStateDescription)
                LabeledContent("Selected Input Rate", value: transportManager.currentTargetFrequency.displayName)
                LabeledContent("Measured TX Rate", value: "\(monitor.snapshot.txMovementPacketsPerSec) packets/s")
                LabeledContent("Average Latency", value: String(format: "%.2f ms", monitor.snapshot.avgLatencyMs))
                LabeledContent("Packet Loss (Dropped)", value: "\(monitor.snapshot.droppedPackets)")
            }

            Section("Wireless Pairing (Wi-Fi TLS-PSK + UDP)") {
                TextField("6-Digit Pairing Code (from CrossPointerPad)", text: $pairingManager.pairingCode)
                    .textFieldStyle(.roundedBorder)

                TextField("Manual iPad IP (optional if Bonjour blocked)", text: $pairingManager.manualHost)
                    .textFieldStyle(.roundedBorder)

                if discovery.discoveredDevices.isEmpty {
                    Text(discovery.isSearching ? "Searching for _crosspointer._tcp on local Wi-Fi..." : "Bonjour idle")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(discovery.discoveredDevices) { dev in
                        HStack {
                            Image(systemName: "ipad")
                            Text(dev.name)
                            Spacer()
                            Button("Connect") {
                                transportManager.connectToDiscoveredDevice(dev)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }

            Section("General") {
                Toggle("Auto-connect on launch", isOn: $autoConnect)
                Toggle("Start at login", isOn: $startAtLogin)
                Toggle("Show notifications", isOn: $showNotifications)
            }

            Section("About") {
                LabeledContent("Version", value: "0.2.0")
                LabeledContent("Protocol", value: "v2 (USB + TLS-PSK / AES-CTR UDP)")
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(minWidth: 500, minHeight: 520)
    }
}
