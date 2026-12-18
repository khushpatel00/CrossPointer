//
//  SettingsWindow.swift
//  CrossPointer Mac
//
//  Settings window for the Mac app
//

import SwiftUI

class SettingsWindow: NSWindow {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        
        title = "CrossPointer Settings"
        contentView = NSHostingView(rootView: SettingsView())
        center()
        isReleasedWhenClosed = false
    }
}

struct SettingsView: View {
    @AppStorage("autoConnect") private var autoConnect = true
    @AppStorage("startAtLogin") private var startAtLogin = false
    @AppStorage("showNotifications") private var showNotifications = true
    @AppStorage("cursorSmoothing") private var cursorSmoothing = true
    @AppStorage("scrollSensitivity") private var scrollSensitivity = 1.0
    @AppStorage("mouseAcceleration") private var mouseAcceleration = 1.0
    
    var body: some View {
        Form {
            Section("General") {
                Toggle("Auto-connect on launch", isOn: $autoConnect)
                Toggle("Start at login", isOn: $startAtLogin)
                Toggle("Show notifications", isOn: $showNotifications)
            }
            
            Section("Input") {
                Toggle("Cursor smoothing", isOn: $cursorSmoothing)
                
                VStack(alignment: .leading) {
                    Text("Scroll sensitivity: \(scrollSensitivity, specifier: "%.1f")")
                    Slider(value: $scrollSensitivity, in: 0.5...3.0, step: 0.1)
                }
                
                VStack(alignment: .leading) {
                    Text("Mouse acceleration: \(mouseAcceleration, specifier: "%.1f")")
                    Slider(value: $mouseAcceleration, in: 0.5...2.0, step: 0.1)
                }
            }
            
            Section("Advanced") {
                Button("Reset all settings") {
                    autoConnect = true
                    startAtLogin = false
                    showNotifications = true
                    cursorSmoothing = true
                    scrollSensitivity = 1.0
                    mouseAcceleration = 1.0
                }
                .foregroundColor(.red)
            }
            
            Section("About") {
                HStack {
                    Text("Version")
                    Spacer()
                    Text("0.1.0")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Protocol")
                    Spacer()
                    Text("v1 (Wired USB)")
                        .foregroundColor(.secondary)
                }
                Link("GitHub Repository", destination: URL(string: "https://github.com/crosspointer/crosspointer")!)
                Link("Report an Issue", destination: URL(string: "https://github.com/crosspointer/crosspointer/issues")!)
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(minWidth: 450, minHeight: 350)
    }
}
