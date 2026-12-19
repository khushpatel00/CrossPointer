//
//  AppDelegate.swift
//  CrossPointer iPad
//
//  Main application delegate for the companion configuration & diagnostics app.
//

import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?
    var usbManager: IPadUSBManager?
    var inputManager: IPadInputManager?
    var ownershipManager: IPadOwnershipManager?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        setupManagers()

        window = UIWindow(frame: UIScreen.main.bounds)
        window?.rootViewController = MainViewController()
        window?.makeKeyAndVisible()

        usbManager?.start()
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        // Stop UI polling only — crosspointerd stays active independently
        usbManager?.stop()
    }

    private func setupManagers() {
        inputManager = IPadInputManager()
        usbManager = IPadUSBManager()
        ownershipManager = IPadOwnershipManager()

        inputManager?.ownershipManager = ownershipManager
        inputManager?.usbManager = usbManager
        usbManager?.ownershipManager = ownershipManager
        ownershipManager?.inputManager = inputManager
        ownershipManager?.usbManager = usbManager

        usbManager?.onSnapshotUpdated = { [weak self] snapshot in
            self?.inputManager?.updateFromSnapshot(snapshot)
        }
    }
}
