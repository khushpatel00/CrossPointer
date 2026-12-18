//
//  AppDelegate.swift
//  CrossPointer iPad
//
//  Main application delegate for the iPad companion app
//

import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    
    var window: UIWindow?
    var usbManager: IPadUSBManager?
    var inputManager: IPadInputManager?
    var ownershipManager: IPadOwnershipManager?
    
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        
        // Initialize managers
        setupManagers()
        
        // Create window
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.rootViewController = MainViewController()
        window?.makeKeyAndVisible()
        
        // Start USB service
        usbManager?.start()
        
        return true
    }
    
    func applicationWillTerminate(_ application: UIApplication) {
        usbManager?.stop()
        inputManager?.cleanup()
    }
    
    private func setupManagers() {
        inputManager = IPadInputManager()
        usbManager = IPadUSBManager()
        ownershipManager = IPadOwnershipManager()
        
        // Connect managers
        inputManager?.ownershipManager = ownershipManager
        usbManager?.ownershipManager = ownershipManager
        ownershipManager?.inputManager = inputManager
        ownershipManager?.usbManager = usbManager
        
        // Set up callbacks
        usbManager?.onDeviceConnected = { [weak self] in
            self?.ownershipManager?.handleDeviceConnected()
        }
        
        usbManager?.onDeviceDisconnected = { [weak self] error in
            self?.ownershipManager?.handleDeviceDisconnected(error)
        }
        
        usbManager?.onDataReceived = { [weak self] data in
            self?.ownershipManager?.handleReceivedData(data)
        }
        
        usbManager?.onError = { [weak self] error in
            self?.handleError(error)
        }
        
        ownershipManager?.onOwnershipChanged = { [weak self] granted in
            self?.inputManager?.setInputEnabled(granted)
            self?.updateUIForOwnership(granted)
        }
    }
    
    private func updateUIForOwnership(_ granted: Bool) {
        DispatchQueue.main.async {
            if let vc = self.window?.rootViewController as? MainViewController {
                vc.updateOwnershipStatus(granted)
            }
        }
    }
    
    private func handleError(_ error: Error) {
        print("CrossPointer iPad Error: \(error)")
        // Could show alert
    }
}
