//
//  DashXSceneDelegate.swift
//  DashX
//
//  Created by Amandeep on 17/05/23.
//

import AppTrackingTransparency
import Foundation
import UIKit

/// Forwards links opened while the app runs. A link that launches the app arrives in
/// `scene(_:willConnectTo:options:)` instead: pass its options to ``DashXClient/processConnectionOptions(_:)``.
@objc(DashXSceneDelegate)
open class DashXSceneDelegate: UIResponder, UIWindowSceneDelegate {
    private var advertisingMonitor = AdvertisingMonitor.shared

    open func sceneDidBecomeActive(_ scene: UIScene) {
        advertisingMonitor.requestAdTrackingPermission()
    }

    /// Forwards custom URL schemes and app-specific URLs opened via the scene through ``DashXClient/processURL(_:source:forwardToLinkHandler:)``.
    open func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts {
            DashXClient.instance.processURL(context.url, source: "scene_url")
        }
    }

    /// Forwards universal links (`NSUserActivityTypeBrowsingWeb`) to `DashXClient.handleUserActivity`.
    open func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        DashXClient.instance.handleUserActivity(userActivity: userActivity)
    }
}
