//
//  AppDelegate.swift
//  CrossPointer Mac
//
//  Main application delegate for the Mac host app
//

import Cocoa
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?
    var mainWindow: NSWindow?
    var inputManager: MacInputManager?
    var usbManager: USBManager?
    var ownershipManager: OwnershipManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Request permissions early
        requestPermissions()

        // Initialize managers
        setupManagers()

        // Build standard macOS menu bar shortcuts (⌘Q, ⌘W, ⌘,, ⌘T, ⌘R)
        setupMainMenu()

        // Create status bar item
        setupStatusBar()

        // Create and show main window
        createMainWindow()
        showWindow()

        // Start input monitoring (needed for dual-Command detection & forwarding)
        inputManager?.start()

        // Start USB discovery (usbmuxd tunnel to iPad port 27015)
        usbManager?.start()

        // Set up global hotkey for dual-Command switching
        setupGlobalHotkey()
    }

    func applicationWillTerminate(_ notification: Notification) {
        usbManager?.stop()
        inputManager?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false  // Keep running in menu bar
    }

    private func requestPermissions() {
        // Check and request accessibility permission
        let accessibilityEnabled = AXIsProcessTrustedWithOptions([
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ] as CFDictionary)

        if !accessibilityEnabled {
            print("Accessibility permission not granted. Please grant in System Settings > Privacy & Security > Accessibility")
        }

        // Check input monitoring permission (macOS 14+)
        if #available(macOS 14.0, *) {
            // Input monitoring is requested automatically when we create the event monitor
        }
    }

    private func setupManagers() {
        inputManager = MacInputManager()
        usbManager = USBManager()
        ownershipManager = OwnershipManager()

        // Connect managers
        inputManager?.ownershipManager = ownershipManager
        usbManager?.ownershipManager = ownershipManager
        ownershipManager?.inputManager = inputManager
        ownershipManager?.usbManager = usbManager

        // Set up callbacks
        usbManager?.onDeviceConnected = { [weak self] deviceInfo in
            self?.updateStatusBar(connected: true, deviceName: deviceInfo.description)
            self?.ownershipManager?.handleDeviceConnected(deviceInfo)
        }

        usbManager?.onDeviceDisconnected = { [weak self] deviceInfo, error in
            self?.updateStatusBar(connected: false, deviceName: nil)
            self?.ownershipManager?.handleDeviceDisconnected(error)
        }

        usbManager?.onDataReceived = { [weak self] data in
            self?.ownershipManager?.handleReceivedData(data)
        }

        usbManager?.onError = { [weak self] error in
            self?.handleError(error)
        }

        ownershipManager?.onOwnershipChanged = { [weak self] isOwnedByIPad in
            self?.updateStatusBarOwnership(isOwnedByIPad: isOwnedByIPad)
            self?.inputManager?.setInputOwnership(isOwnedByIPad)
        }

        ownershipManager?.onConnectionStateChanged = { [weak self] state in
            self?.updateStatusBarConnectionState(state)
        }
    }

    private func updateStatusBarConnectionState(_ state: USBConnectionState) {
        // Update menu items based on connection state
        rebuildMenu()
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "cursorarrow.click", accessibilityDescription: "CrossPointer")
            button.image?.isTemplate = true
        }

        updateStatusBar(connected: false, deviceName: nil)
        rebuildMenu()
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "CrossPointer")
        appMenu.addItem(NSMenuItem(title: "Settings...", action: #selector(showSettings), keyEquivalent: ","))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(NSMenuItem(title: "Hide CrossPointer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(NSMenuItem(title: "Quit CrossPointer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu

        // Control Menu
        let controlMenuItem = NSMenuItem()
        mainMenu.addItem(controlMenuItem)
        let controlMenu = NSMenu(title: "Control")
        let toggleItem = NSMenuItem(title: "Toggle iPad Control", action: #selector(toggleOwnership), keyEquivalent: "t")
        toggleItem.target = self
        controlMenu.addItem(toggleItem)
        let reconnectItem = NSMenuItem(title: "Reconnect USB", action: #selector(reconnectUSB), keyEquivalent: "r")
        reconnectItem.target = self
        controlMenu.addItem(reconnectItem)
        controlMenuItem.submenu = controlMenu

        // Window Menu
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        let showItem = NSMenuItem(title: "Show Main Window", action: #selector(showWindow), keyEquivalent: "1")
        showItem.target = self
        windowMenu.addItem(showItem)
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenuItem.submenu = windowMenu

        NSApplication.shared.mainMenu = mainMenu
        NSApplication.shared.windowsMenu = windowMenu
    }

    private func updateStatusBar(connected: Bool, deviceName: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let button = self.statusItem?.button else { return }

            let imageName = connected ? "cursorarrow.click.2" : "cursorarrow.click"
            button.image = NSImage(systemSymbolName: imageName, accessibilityDescription: "CrossPointer")
            button.image?.isTemplate = true

            let tooltip = connected ? "CrossPointer - Connected to \(deviceName ?? "iPad")" : "CrossPointer - Disconnected"
            button.toolTip = tooltip
        }
    }

    private func updateStatusBarOwnership(isOwnedByIPad: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let button = self.statusItem?.button else { return }

            let imageName = isOwnedByIPad ? "ipad" : "cursorarrow.click.2"
            button.image = NSImage(systemSymbolName: imageName, accessibilityDescription: "CrossPointer")
            button.image?.isTemplate = true

            button.toolTip = isOwnedByIPad ? "CrossPointer - Controlling iPad" : "CrossPointer - Connected to iPad"
        }
    }

    private func createMainWindow() {
        let contentView = MainWindowView()
            .environmentObject(inputManager!)
            .environmentObject(usbManager!)
            .environmentObject(ownershipManager!)

        mainWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        mainWindow?.title = "CrossPointer"
        mainWindow?.contentView = NSHostingView(rootView: contentView)
        mainWindow?.center()
        mainWindow?.isReleasedWhenClosed = false
    }

    private func setupGlobalHotkey() {
        // Dual-Command key detection will be handled by the input manager
        inputManager?.setupDualCommandDetection { [weak self] in
            self?.ownershipManager?.toggleOwnership()
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        // Connection status
        let connectionItem = NSMenuItem(title: "Status: \(usbManager?.connectionStateDescription ?? "Disconnected")", action: nil, keyEquivalent: "")
        connectionItem.isEnabled = false
        menu.addItem(connectionItem)

        // Ownership status
        let ownershipItem = NSMenuItem(title: "Input: \(ownershipManager?.isOwnedByIPad == true ? "iPad" : "Mac")", action: nil, keyEquivalent: "")
        ownershipItem.isEnabled = false
        menu.addItem(ownershipItem)

        menu.addItem(NSMenuItem.separator())

        // Toggle ownership
        let toggleItem = NSMenuItem(title: "Toggle Ownership (⌘⌘)", action: #selector(toggleOwnership), keyEquivalent: "")
        toggleItem.target = self
        toggleItem.isEnabled = ownershipManager?.canToggleOwnership ?? false
        menu.addItem(toggleItem)

        menu.addItem(NSMenuItem.separator())

        // Show window
        let windowItem = NSMenuItem(title: "Show Window", action: #selector(showWindow), keyEquivalent: "w")
        windowItem.target = self
        menu.addItem(windowItem)

        // Settings
        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        // Quit
        let quitItem = NSMenuItem(title: "Quit CrossPointer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApplication.shared
        menu.addItem(quitItem)

        self.statusItem?.menu = menu
    }

    @objc private func toggleOwnership() {
        ownershipManager?.toggleOwnership()
    }

    @objc private func reconnectUSB() {
        usbManager?.reconnect()
    }

    @objc private func showWindow() {
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    @objc private func showSettings() {
        // Open settings window
        let settingsWindow = SettingsWindow()
        settingsWindow.makeKeyAndOrderFront(nil)
    }

    private func handleError(_ error: Error) {
        print("CrossPointer Error: \(error)")
        // Could show notification here
    }
}