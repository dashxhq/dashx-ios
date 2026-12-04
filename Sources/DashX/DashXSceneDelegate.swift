//
//  DashXSceneDelegate.swift
//  DashX
//
//  Created by Amandeep on 17/05/23.
//

import AppTrackingTransparency
import Foundation
import UIKit

/// Records the links iOS opens a running app with as `Deep Link Opened` events, setting the campaign
/// from their utm_* parameters. It does not route them or pass them to ``DashXClient/linkHandler``:
/// override these methods, call `super`, and route the link in your app. A link that launches the app
/// arrives in `scene(_:willConnectTo:options:)` instead: pass its options to
/// ``DashXClient/processConnectionOptions(_:)``.
@objc(DashXSceneDelegate)
open class DashXSceneDelegate: UIResponder, UIWindowSceneDelegate {
    private var advertisingMonitor = AdvertisingMonitor.shared

    open func sceneDidBecomeActive(_ scene: UIScene) {
        advertisingMonitor.requestAdTrackingPermission()
    }

    /// Records a link iOS opened the app with, such as one with the app's custom URL scheme.
    open func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts {
            DashXClient.instance.processURL(context.url, source: "scene_url", forwardToLinkHandler: false)
        }
    }

    /// Records a universal link (`NSUserActivityTypeBrowsingWeb`) iOS opened the app with.
    open func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        DashXClient.instance.handleUserActivity(userActivity: userActivity)
    }
}
