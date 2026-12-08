import DashX
import FirebaseCore
import FirebaseMessaging
import Foundation
import UIKit
import UserNotifications

@objc(DashXAppDelegate)
open class DashXAppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    // MARK: Getters

    private var app: UIApplication = .shared

    private var dashXClient: DashXClient { DashXClient.instance }

    // MARK: Init

    override init() {
        super.init()

        UNUserNotificationCenter.current().delegate = self

        dashXClient.linkHandler = { [weak self] url in
            self?.handleLink(url: url)
        }

        app.registerForRemoteNotifications()

        registerDefaultDashXCategory()
    }

    /// Registers a no-actions fallback category at launch so alert pushes that reference
    /// `DASHX_NOTIFICATION_CATEGORY_IDENTIFIER` resolve even when the app was killed
    /// and no previous push has dynamically registered action buttons.
    private func registerDefaultDashXCategory() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationCategories { existing in
            if existing.contains(where: { $0.identifier == Constants.DASHX_NOTIFICATION_CATEGORY_IDENTIFIER }) {
                return
            }
            let category = UNNotificationCategory(
                identifier: Constants.DASHX_NOTIFICATION_CATEGORY_IDENTIFIER,
                actions: [],
                intentIdentifiers: [],
                options: .customDismissAction
            )
            var merged = existing
            merged.insert(category)
            center.setNotificationCategories(merged)
        }
    }

    // MARK: - APNS Token Management

    public func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        DashXLog.e(tag: #function, "Unable to register for remote notifications: \(error.localizedDescription)")
    }

    public func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        dashXClient.setAPNSToken(to: deviceToken)
        // Force the APNs environment instead of `.unknown` — auto-detection
        // occasionally mis-tags dev-signed builds as production, producing
        // an FCM token whose pushes silently 410 at APNs.
        #if DEBUG
        Messaging.messaging().setAPNSToken(deviceToken, type: .sandbox)
        #else
        Messaging.messaging().setAPNSToken(deviceToken, type: .prod)
        #endif
    }

    // MARK: - Push Notifications

    public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let message = notification.request.content.userInfo

        // Pass notification reciept information to Firebase
        Messaging.messaging().appDidReceiveMessage(message)

        // Already tracked: when its silent push arrived, for a notification this delegate
        // scheduled, or by the Notification Service Extension.
        if (message[DashXNotificationKeys.deliveryTracked] as? Bool) != true {
            dashXClient.trackMessage(message: message, event: .delivered)
        }

        registerDashXNotificationCategoryIfNeeded(from: message)

        let presentationOptions = DashXPush.shouldDisplay(message)
            ? notificationDeliveredInForeground(message: message)
            : []

        completionHandler(presentationOptions)
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let message = response.notification.request.content.userInfo

        // Pass notification reciept information to Firebase
        Messaging.messaging().appDidReceiveMessage(message)

        if response.actionIdentifier == UNNotificationDismissActionIdentifier {
            dashXClient.trackMessage(message: message, event: .dismissed)
        } else {
            dashXClient.trackMessage(message: message, event: .clicked)

            let dashxData = message.dashxNotificationData()
            let navigationAction = dashxData?.navigationAction(forActionIdentifier: response.actionIdentifier)

            dashXClient.trackNotificationNavigation(navigationAction, notificationId: dashxData?.id)

            if onNotificationClicked(message: message, action: navigationAction, actionIdentifier: response.actionIdentifier) {
                completionHandler()
                return
            }

            applyDefaultNotificationClickHandling(
                message: message,
                navigationAction: navigationAction,
                actionIdentifier: response.actionIdentifier
            )
        }

        completionHandler()
    }

    public func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        // Pass notification reciept information to Firebase
        Messaging.messaging().appDidReceiveMessage(userInfo)

        // Alert pushes (aps.alert present) are displayed by iOS directly; a Notification
        // Service Extension handles image attachment and delivered tracking. Skipping the
        // legacy silent-push reconstruction here prevents a duplicate banner.
        if let aps = userInfo["aps"] as? [AnyHashable: Any], aps["alert"] != nil {
            completionHandler(.newData)
            return
        }

        guard let dashxData = userInfo.dashxNotificationData() else {
            DashXLog.e(tag: #function, "Unable to parse DashX notification data")
            completionHandler(.failed)
            return
        }

        // Delivered as soon as the payload is recognised: the push reached the device whether
        // or not a notification is shown for it. iOS may suspend the app once it has the fetch
        // result, so that result waits for the request.
        let reportResult = trackDelivered(userInfo, before: completionHandler)

        guard dashxData.hasDisplayableContent else {
            reportResult(.noData)
            return
        }

        let notificationContent = UNMutableNotificationContent()
        notificationContent.sound = UNNotificationSound.default
        notificationContent.title = dashxData.title
        notificationContent.body = dashxData.body
        notificationContent.userInfo = userInfo.merging([DashXNotificationKeys.deliveryTracked: true]) { _, marked in marked }
        notificationContent.categoryIdentifier = Constants.DASHX_NOTIFICATION_CATEGORY_IDENTIFIER

        if #available(iOS 15.0, *), let level = dashxData.interruptionLevel {
            switch level {
            case "passive":
                notificationContent.interruptionLevel = .passive
            case "active":
                notificationContent.interruptionLevel = .active
            case "timeSensitive":
                notificationContent.interruptionLevel = .timeSensitive
            case "critical":
                notificationContent.interruptionLevel = .critical
            default:
                break
            }
        }

        registerDashXNotificationCategoryIfNeeded(from: userInfo)

        guard let imageURL = dashxData.imageURL else {
            createNotification(id: dashxData.id, content: notificationContent, completionHandler: reportResult)
            return
        }

        attachImage(from: imageURL, id: dashxData.id, to: notificationContent) {
            if notificationContent.attachments.isEmpty, dashxData.title.isEmpty, dashxData.body.isEmpty {
                DashXLog.e(tag: #function, "Skipping notification \(dashxData.id): its image could not be attached and it has no title or body")
                reportResult(.failed)
                return
            }
            self.createNotification(id: dashxData.id, content: notificationContent, completionHandler: reportResult)
        }
    }

    // MARK: - Push Notifications handlers

    open func notificationDeliveredInForeground(message: [AnyHashable: Any]) -> UNNotificationPresentationOptions { return [] }

    /// Return `true` to handle navigation yourself and skip the SDK default behavior (``handleLink(url:)`` and the deprecated ``notificationClicked(message:actionIdentifier:)`` hook).
    open func onNotificationClicked(message: [AnyHashable: Any], action: NavigationAction?, actionIdentifier: String) -> Bool {
        false
    }

    @available(*, deprecated, message: "Use onNotificationClicked(message:action:actionIdentifier:) instead.")
    open func notificationClicked(message: [AnyHashable: Any], actionIdentifier: String) {}

    /// Opens the deep link of a DashX notification tap that ``onNotificationClicked(message:action:actionIdentifier:)``
    /// left to the SDK. Links iOS delivers to the app never reach it: `DashXSceneDelegate`,
    /// `DashXClient.handleUserActivity(userActivity:)` and `DashXClient.processConnectionOptions(_:)` only
    /// record those, and the app routes them itself.
    ///
    /// Default behaviour: `DashXClient.openLink(_:)`.
    /// - The app's own universal links, on `DashX.universalLinkDomains`, go to the scene delegate's
    ///   `scene(_:continue:)`, where the app routes them.
    /// - The app's own custom-scheme links come back through the scene delegate's `openURLContexts:`,
    ///   where the app routes them.
    /// - Other links open in the app iOS picks: Safari for a web page.
    ///
    /// Override to route URLs inside the app (push a screen, open a tab, etc.) —
    /// don't call `super` if you want to fully intercept. To keep the default
    /// OS-level open behaviour and also do your own work, call `super.handleLink(url:)`
    /// after your handling.
    open func handleLink(url: URL) {
        dashXClient.openLink(url)
    }

    private func applyDefaultNotificationClickHandling(
        message: [AnyHashable: Any],
        navigationAction: NavigationAction?,
        actionIdentifier: String
    ) {
        if let navigationAction {
            switch navigationAction {
            case let .deepLink(url):
                dashXClient.processURL(url, source: "notification", forwardToLinkHandler: true)
            case let .richLanding(url):
                dashXClient.processURL(url, source: "notification", forwardToLinkHandler: false)
                DashXBrowser.presentRichLanding(url: url)
            case .screen, .clickAction:
                notificationClicked(message: message, actionIdentifier: actionIdentifier)
            }
            return
        }

        if actionIdentifier != UNNotificationDefaultActionIdentifier {
            notificationClicked(message: message, actionIdentifier: actionIdentifier)
            return
        }

        if let url = message.dashxNotificationUrl() {
            dashXClient.processURL(url, source: "notification", forwardToLinkHandler: true)
        } else {
            notificationClicked(message: message, actionIdentifier: actionIdentifier)
        }
    }

    /// Registers a ``UNNotificationCategory`` with ``ActionButton`` actions so taps resolve per-button URLs / screen data.
    private func registerDashXNotificationCategoryIfNeeded(from message: [AnyHashable: Any]) {
        guard let dashxData = message.dashxNotificationData() else {
            return
        }

        var notificationActions: [UNNotificationAction] = []

        if let actionButtons = dashxData.actionButtons {
            for button in actionButtons {
                notificationActions.append(
                    UNNotificationAction(
                        identifier: button.identifier,
                        title: button.label,
                        options: [.foreground]
                    )
                )
            }
        }

        let notificationCategory = UNNotificationCategory(
            identifier: Constants.DASHX_NOTIFICATION_CATEGORY_IDENTIFIER,
            actions: notificationActions,
            intentIdentifiers: [],
            options: .customDismissAction
        )

        UNUserNotificationCenter.current().setNotificationCategories([notificationCategory])
    }
}

extension DashXAppDelegate {
    /// How long a fetch result waits for the delivered request. Matches the Notification
    /// Service Extension, and covers a request that is only queued until `configure`.
    private static let deliveredTrackingTimeout: DispatchTimeInterval = .seconds(3)

    /// Tracks `userInfo` as delivered and returns a completion handler that reports its fetch
    /// result once that request has finished or ``deliveredTrackingTimeout`` has passed.
    private func trackDelivered(
        _ userInfo: [AnyHashable: Any],
        before completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) -> (UIBackgroundFetchResult) -> Void {
        let tracking = DispatchGroup()
        tracking.enter()

        // Both callers run on the main queue.
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            tracking.leave()
        }

        dashXClient.trackMessage(message: userInfo, event: .delivered) { _ in finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.deliveredTrackingTimeout, execute: finish)

        return { result in
            tracking.notify(queue: .main) { completionHandler(result) }
        }
    }

    /// iOS allows `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)` 30 seconds
    /// to call its completion handler, so the image download gives up well before that.
    private static let imageDownloadSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    private func createNotification(id: String,
                                    content: UNMutableNotificationContent,
                                    completionHandler: @escaping (UIBackgroundFetchResult) -> Void)
    {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)

        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                DashXLog.e(tag: #function, "Failed to schedule notification request: \(error.localizedDescription)")
                completionHandler(.failed)
            } else {
                DashXLog.d(tag: #function, "Notification request added successfully.")
                completionHandler(.newData)
            }
        }
    }

    /// Attaches the image at `imageURL` to `content` when it can, then calls `completion` either way,
    /// so a failed download leaves the notification to be shown without its image.
    private func attachImage(from imageURL: URL,
                             id: String,
                             to content: UNMutableNotificationContent,
                             completion: @escaping () -> Void)
    {
        let task = Self.imageDownloadSession.downloadTask(with: imageURL) { location, response, error in
            defer { completion() }

            guard let location, error == nil else {
                DashXLog.e(tag: #function, "Failed to download notification image: \(error?.localizedDescription ?? "no file")")
                return
            }
            if let statusCode = (response as? HTTPURLResponse)?.statusCode, !(200 ..< 300).contains(statusCode) {
                DashXLog.e(tag: #function, "Failed to download notification image: HTTP \(statusCode)")
                return
            }

            let tmpFileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")

            do {
                try FileManager.default.moveItem(at: location, to: tmpFileURL)
                let attachment = try UNNotificationAttachment(identifier: "\(id)-attachment", url: tmpFileURL, options: nil)
                content.attachments = [attachment]
            } catch {
                DashXLog.e(tag: #function, "Failed to attach notification image: \(error.localizedDescription)")
            }
        }
        task.resume()
    }
}
