//
//  MainWindowView.swift
//  CrossPointer Mac
//
//  Main window SwiftUI view (v0.2)
//

import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject var inputManager: MacInputManager
    @EnvironmentObject var transportManager: TransportManager
    @EnvironmentObject var monitor: ConnectionMonitor
    @EnvironmentObject var ownershipManager: OwnershipManager

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Header
                VStack(spacing: 6) {
                    Image(systemName: "cursorarrow.click.2")
                        .font(.system(size: 40))
                        .foregroundColor(.accentColor)

                    Text("CrossPointer")
                        .font(.largeTitle)
                        .fontWeight(.bold)

                    Text("v0.2 - Wired USB & Wireless Wi-Fi HID Sharing")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.top, 10)

                Divider()

                // Connection Status & Transport Selector
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Connection", systemImage: transportManager.activeTransportKind == .usb ? "cable.connector" : "wifi")
                            .font(.headline)
                        Spacer()
                        Picker("", selection: $transportManager.transportPreference) {
                            ForEach(TransportPreference.allCases) { pref in
                                Text(pref.rawValue).tag(pref)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                    }

                    HStack {
                        Circle()
                            .fill(Color(nsColor: transportManager.connectionStateColor))
                            .frame(width: 12, height: 12)

                        Text(transportManager.connectionStateDescription)
                            .font(.body)

                        Spacer()

                        Text("Target: \(transportManager.currentTargetFrequency.displayName)")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.15))
                            .cornerRadius(6)
                    }

                    if let deviceInfo = transportManager.deviceInfo {
                        Text("Endpoint: \(deviceInfo.description) • Path: \(transportManager.movementPathDescription)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)

                // Ownership Status
                VStack(alignment: .leading, spacing: 10) {
                    Label("Input Ownership", systemImage: ownershipManager.isOwnedByIPad ? "ipad" : "laptopcomputer")
                        .font(.headline)

                    HStack {
                        Image(systemName: ownershipManager.isOwnedByIPad ? "ipad" : "laptopcomputer")
                            .foregroundColor(ownershipManager.isOwnedByIPad ? .blue : .green)

                        Text(ownershipManager.isOwnedByIPad ? "Controlling iPad (Mac cursor locked)" : "Controlling Mac")
                            .font(.body)

                        Spacer()
                    }

                    Text("Press both Command (⌘) keys simultaneously to switch • ⌘Q to quit")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)

                // Performance Diagnostics
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Performance & Latency Diagnostics", systemImage: "speedometer")
                            .font(.headline)
                        Spacer()
                        Button("Reset") {
                            monitor.reset()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }

                    let snap = monitor.snapshot
                    let stats = transportManager.statistics
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        StatView(label: "Captured Rate", value: "\(snap.capturedEventsPerSec) ev/s")
                        StatView(label: "Measured TX", value: "\(snap.txMovementPacketsPerSec) pkt/s")
                        StatView(label: "Daemon RX / Inj", value: "\(snap.rxPacketsPerSec) / \(snap.injectedEventsPerSec)")

                        StatView(label: "Avg / P50 Lat", value: String(format: "%.2f / %.2f ms", snap.avgLatencyMs, snap.p50LatencyMs))
                        StatView(label: "P95 / P99 Lat", value: String(format: "%.2f / %.2f ms", snap.p95LatencyMs, snap.p99LatencyMs))
                        StatView(label: "Daemon Proc", value: "\(snap.daemonAvgProcessUs) µs")

                        StatView(label: "Dropped / OOO", value: "\(snap.droppedPackets) / \(snap.outOfOrderPackets)")
                        StatView(label: "Daemon CPU", value: String(format: "%.1f%%", snap.daemonCpuPercent))
                        StatView(label: "Interruptions", value: "\(snap.connectionInterruptions)")

                        StatView(label: "Bytes Sent", value: formatBytes(stats.bytesSent))
                        StatView(label: "Bytes Recv", value: formatBytes(stats.bytesReceived))
                        StatView(label: "Errors", value: "\(stats.errors)")
                    }

                    Text("iPad Air 2 display refresh is 60 Hz; 120 Hz reduces input-to-packet scheduling delay.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)

                // Input Monitoring Status
                VStack(alignment: .leading, spacing: 8) {
                    Label("Input Monitoring", systemImage: "hand.tap")
                        .font(.headline)

                    HStack {
                        Circle()
                            .fill(inputManager.isMonitoring ? .green : .red)
                            .frame(width: 10, height: 10)
                        Text(inputManager.isMonitoring ? "CGEventTap Active" : "Inactive (Grant Accessibility)")
                            .font(.subheadline)
                        Spacer()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)

                // Action Buttons
                HStack(spacing: 12) {
                    Button(action: { ownershipManager.toggleOwnership() }) {
                        Label(ownershipManager.isOwnedByIPad ? "Release to Mac" : "Control iPad", systemImage: ownershipManager.isOwnedByIPad ? "laptopcomputer" : "ipad")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ownershipManager.canToggleOwnership)
                    .keyboardShortcut("t", modifiers: [.command])

                    Button(action: { transportManager.reconnect() }) {
                        Label("Reconnect", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.bottom, 10)
            }
            .padding(20)
        }
        .frame(minWidth: 500, minHeight: 680)
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

struct StatView: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.caption.monospacedDigit())
                .fontWeight(.medium)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
