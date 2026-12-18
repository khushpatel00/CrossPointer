//
//  MainWindowView.swift
//  CrossPointer Mac
//
//  Main window SwiftUI view
//

import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject var inputManager: MacInputManager
    @EnvironmentObject var usbManager: USBManager
    @EnvironmentObject var ownershipManager: OwnershipManager
    
    var body: some View {
        VStack(spacing: 20) {
            // Header
            VStack(spacing: 8) {
                Image(systemName: "cursorarrow.click.2")
                    .font(.system(size: 48))
                    .foregroundColor(.accentColor)
                
                Text("CrossPointer")
                    .font(.largeTitle)
                    .fontWeight(.bold)
                
                Text("v0.1 - Wired USB Input Sharing")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .padding(.top, 20)
            
            Divider()
            
            // Connection Status
            VStack(alignment: .leading, spacing: 12) {
                Label("Connection Status", systemImage: "link")
                    .font(.headline)
                
                HStack {
                    Circle()
                        .fill(Color(nsColor: usbManager.connectionStateColor))
                        .frame(width: 12, height: 12)
                    
                    Text(usbManager.connectionStateDescription)
                        .font(.body)
                    
                    Spacer()
                }
                
                if let deviceInfo = usbManager.deviceInfo {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Device: \(deviceInfo.description)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if let serial = deviceInfo.serialNumber {
                            Text("Serial: \(serial)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(8)
            
            // Ownership Status
            VStack(alignment: .leading, spacing: 12) {
                Label("Input Ownership", systemImage: ownershipManager.isOwnedByIPad ? "ipad" : "laptopcomputer")
                    .font(.headline)
                
                HStack {
                    Image(systemName: ownershipManager.isOwnedByIPad ? "ipad" : "laptopcomputer")
                        .foregroundColor(ownershipManager.isOwnedByIPad ? .blue : .green)
                    
                    Text(ownershipManager.isOwnedByIPad ? "Controlling iPad" : "Controlling Mac")
                        .font(.body)
                    
                    Spacer()
                }
                
                Text("Press both Command (⌘) keys simultaneously to switch")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(8)
            
            // Statistics
            VStack(alignment: .leading, spacing: 12) {
                Label("Statistics", systemImage: "chart.bar")
                    .font(.headline)
                
                let stats = usbManager.statistics
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    StatView(label: "Bytes Sent", value: formatBytes(stats.bytesSent))
                    StatView(label: "Bytes Received", value: formatBytes(stats.bytesReceived))
                    StatView(label: "Packets Sent", value: "\(stats.packetsSent)")
                    StatView(label: "Packets Received", value: "\(stats.packetsReceived)")
                    StatView(label: "Errors", value: "\(stats.errors)")
                    StatView(label: "Last Activity", value: formatRelativeTime(stats.lastActivity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(8)
            
            // Input Monitoring Status
            VStack(alignment: .leading, spacing: 12) {
                Label("Input Monitoring", systemImage: "hand.tap")
                    .font(.headline)
                
                HStack {
                    Circle()
                        .fill(inputManager.isMonitoring ? .green : .red)
                        .frame(width: 12, height: 12)
                    
                    Text(inputManager.isMonitoring ? "Active" : "Inactive")
                        .font(.body)
                    
                    Spacer()
                }
                
                if !inputManager.hasAccessibilityPermission {
                    Text("⚠️ Accessibility permission required")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
                
                if !inputManager.hasInputMonitoringPermission {
                    Text("⚠️ Input Monitoring permission required (macOS 14+)")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(8)
            
            Spacer()
            
            // Action Buttons
            HStack(spacing: 12) {
                Button(action: { ownershipManager.toggleOwnership() }) {
                    Label(ownershipManager.isOwnedByIPad ? "Release to Mac" : "Control iPad", systemImage: ownershipManager.isOwnedByIPad ? "laptopcomputer" : "ipad")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ownershipManager.canToggleOwnership)
                .keyboardShortcut("t", modifiers: [.command])
                
                Button(action: { usbManager.reconnect() }) {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.bottom, 20)
        }
        .padding(20)
        .frame(minWidth: 440, minHeight: 550)
    }
    
    private func formatBytes(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: Int64(bytes))
    }
    
    private func formatRelativeTime(_ date: Date) -> String {
        let interval = Date().timeIntervalSince(date)
        if interval < 60 {
            return "\(Int(interval))s ago"
        } else if interval < 3600 {
            return "\(Int(interval/60))m ago"
        } else {
            return "\(Int(interval/3600))h ago"
        }
    }
}

struct StatView: View {
    let label: String
    let value: String
    
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(.body.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
