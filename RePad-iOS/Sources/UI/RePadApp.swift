import SwiftUI
import UIKit

final class RePadAppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationLock
    }

    @MainActor
    static func setOrientation(
        _ allowedMask: UIInterfaceOrientationMask,
        preferred: UIInterfaceOrientationMask? = nil
    ) {
        orientationLock = allowedMask
        let requestMask = preferred ?? allowedMask

        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                var vc = window.rootViewController
                while let current = vc {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    for child in current.children {
                        child.setNeedsUpdateOfSupportedInterfaceOrientations()
                    }
                    vc = current.presentedViewController
                }
            }
            let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: requestMask)
            windowScene.requestGeometryUpdate(prefs) { error in
                print("[RePad] requestGeometryUpdate error: \(error.localizedDescription)")
            }
        }
    }
}

@main
struct RePadApp: App {
    @UIApplicationDelegateAdaptor(RePadAppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            HostConnectView()
        }
    }
}
