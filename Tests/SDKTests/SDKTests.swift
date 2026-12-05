import ApolloAPI
import SwiftUI
import UIKit
import XCTest
@testable import DashX

final class DashXClientTests: XCTestCase {
    override func setUp() {
        super.setUp()
        clearUserPreferences()
        DashXClient.instance.reset()
    }

    override func tearDown() {
        DashXClient.instance.reset()
        clearUserPreferences()
        super.tearDown()
    }

    func testDeprecatedIdentifyThrowsWhenOptionsAreNil() {
        XCTAssertThrowsError(try DashXClient.instance.identify(withOptions: nil)) { error in
            guard case DashXClientError.noArgsInIdentify = error else {
                XCTFail("Unexpected error thrown: \(error)")
                return
            }
        }
    }

    func testIdentifyAcceptsSwiftDictionary() {
        DashXClient.instance.identify(options: [
            UserAttributes.EMAIL: "test@example.com",
            UserAttributes.FIRST_NAME: "Test"
        ])
    }

    func testSetIdentityPersistsUidAndResetClearsIt() {
        DashXClient.instance.setIdentity(uid: "user-123", token: nil)
        XCTAssertEqual(
            UserDefaults.standard.string(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_UID),
            "user-123"
        )

        DashXClient.instance.reset()
        XCTAssertNil(UserDefaults.standard.string(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_UID))
    }

    func testResetSavesANewAnonymousUid() {
        let client = DashXClient.instance
        let previous = client.account.anonymousUid

        client.reset()

        let current = client.account.anonymousUid
        XCTAssertNotNil(current)
        XCTAssertNotEqual(current, previous)
        XCTAssertEqual(UserDefaults.standard.string(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_ANONYMOUS_UID), current)
    }

    func testSetIdentityNilClearsStoredUidAndToken() {
        DashXClient.instance.setIdentity(uid: "user-1", token: "token-1")
        XCTAssertEqual(UserDefaults.standard.string(forKey: Constants.USER_PREFERENCES_KEY_IDENTITY_TOKEN), "token-1")

        DashXClient.instance.setIdentity(uid: nil, token: nil)
        XCTAssertNil(UserDefaults.standard.string(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_UID))
        XCTAssertNil(UserDefaults.standard.string(forKey: Constants.USER_PREFERENCES_KEY_IDENTITY_TOKEN))
        XCTAssertFalse(DashXClient.instance.hasIdentityToken)
    }

    func testAUserDefaultsObserverCanReadTheClientWhileTheIdentityIsSaved() {
        let defaults = UserDefaults.standard
        assertUserDefaultsObserverCanReadClient(DashXClient.instance) { client in
            func installProvidedToken(uid: String, token: String) {
                let installed = DispatchSemaphore(value: 0)
                client.setIdentityTokenProvider(uid: uid, provider: DashXClosureTokenProvider { _, callback in
                    callback.onToken(token)
                    installed.signal()
                })
                XCTAssertEqual(installed.wait(timeout: .now() + 10), .success, "\(uid)'s token was installed")
                XCTAssertEqual(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_IDENTITY_TOKEN), token)
            }

            client.setIdentity(uid: "user-1", token: "token-1")
            client.setIdentity(uid: "user-1", token: "token-2")
            client.setIdentity(uid: "user-2", token: nil)
            XCTAssertEqual(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_UID), "user-2")
            installProvidedToken(uid: "user-3", token: "token-3")
            client.reset()
            installProvidedToken(uid: "user-4", token: "token-4")
            client.reset()

            client.setIdentity(uid: nil, token: "token-only")
            client.dropUnrefreshableIdentityToken(rejected: "token-only", identityGeneration: client.currentSessionGeneration)
            XCTAssertNil(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_IDENTITY_TOKEN))
            XCTAssertNil(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_UID))
        }
    }

    func testASubscribeMadeBeforeTheFCMTokenCompletesOnceTheTokenArrives() {
        let client = DashXClient.instance
        let defaults = UserDefaults.standard
        let tokenKey = Constants.USER_PREFERENCES_KEY_FCM_TOKEN
        let versionKey = Constants.USER_PREFERENCES_KEY_SUBSCRIBED_LIBRARY_VERSION
        let previousPublicKey = ConfigInterceptor.shared.publicKey
        let previousSavedToken = defaults.string(forKey: tokenKey)
        let previousSavedVersion = defaults.string(forKey: versionKey)
        client.stateLock.lock()
        let previousToken = client._fcmToken
        client._fcmToken = nil
        client.stateLock.unlock()
        ConfigInterceptor.shared.publicKey = "public-key-test"
        // Already subscribed with this token, so the deferred subscribe completes without a request.
        defaults.set("fcm-token-test", forKey: tokenKey)
        defaults.set(Constants.PACKAGE_VERSION, forKey: versionKey)
        defer {
            ConfigInterceptor.shared.publicKey = previousPublicKey
            client.stateLock.lock()
            client._fcmToken = previousToken
            client._mustSubscribe = false
            client._deferredSubscribeCompletions = []
            client.stateLock.unlock()
            defaults.set(previousSavedToken, forKey: tokenKey)
            defaults.set(previousSavedVersion, forKey: versionKey)
        }

        let completed = Atomic(0)
        client.subscribe { result in
            if case .success = result { _ = completed.increment() }
        }
        let awaited = Atomic(false)
        Task {
            do {
                try await client.subscribe()
                awaited.value = true
            } catch {
                XCTFail("subscribe failed: \(error)")
            }
        }
        awaitUntil(what: "both subscribes deferred") {
            client.stateLock.lock()
            defer { client.stateLock.unlock() }
            return client._deferredSubscribeCompletions.count == 2
        }
        XCTAssertEqual(completed.value, 0)
        XCTAssertFalse(awaited.value)

        client.setFCMToken(to: "fcm-token-test")

        awaitUntil(what: "the deferred subscribes complete") { completed.value == 1 && awaited.value }
    }

    func testResetCancelsASubscribeStillWaitingForTheFCMToken() {
        let client = DashXClient.instance
        let defaults = UserDefaults.standard
        let tokenKey = Constants.USER_PREFERENCES_KEY_FCM_TOKEN
        let previousPublicKey = ConfigInterceptor.shared.publicKey
        let previousSavedToken = defaults.string(forKey: tokenKey)
        client.stateLock.lock()
        let previousToken = client._fcmToken
        client._fcmToken = nil
        client.stateLock.unlock()
        ConfigInterceptor.shared.publicKey = "public-key-test"
        defaults.removeObject(forKey: tokenKey)
        defer {
            ConfigInterceptor.shared.publicKey = previousPublicKey
            client.stateLock.lock()
            client._fcmToken = previousToken
            client._mustSubscribe = false
            client._deferredSubscribeCompletions = []
            client.stateLock.unlock()
            defaults.set(previousSavedToken, forKey: tokenKey)
        }
        func isSessionEnded(_ error: Error) -> Bool {
            guard let error = error as? DashXClientError, case .sessionEnded = error else { return false }
            return true
        }

        let ended = Atomic(0)
        client.subscribe { result in
            if case let .failure(error) = result, isSessionEnded(error) { _ = ended.increment() }
        }
        Task {
            do {
                try await client.subscribe()
                XCTFail("a subscribe cancelled by reset() must not succeed")
            } catch {
                if isSessionEnded(error) { _ = ended.increment() }
            }
        }
        awaitUntil(what: "both subscribes deferred") {
            client.stateLock.lock()
            defer { client.stateLock.unlock() }
            return client._deferredSubscribeCompletions.count == 2
        }

        client.reset()

        awaitUntil(what: "both subscribes ended") { ended.value == 2 }
        client.stateLock.lock()
        let mustSubscribe = client._mustSubscribe
        client.stateLock.unlock()
        XCTAssertFalse(mustSubscribe, "a token arriving after sign-out must not subscribe the device")
    }

    /// Configured, without an FCM token or a saved subscription, recording each subscription sent.
    private func withSubscribeRecorder(
        _ body: (_ client: DashXClient, _ sent: Atomic<[(uid: String?, anonymousUid: String)]>) -> Void
    ) {
        let client = DashXClient.instance
        let defaults = UserDefaults.standard
        let tokenKey = Constants.USER_PREFERENCES_KEY_FCM_TOKEN
        let previousPublicKey = ConfigInterceptor.shared.publicKey
        let previousSavedToken = defaults.string(forKey: tokenKey)
        let sent = Atomic<[(uid: String?, anonymousUid: String)]>([])
        client.stateLock.lock()
        let previousToken = client._fcmToken
        client._fcmToken = nil
        client._subscribeSender = { uid, anonymousUid, _ in sent.mutate { $0.append((uid, anonymousUid)) } }
        client.stateLock.unlock()
        ConfigInterceptor.shared.publicKey = "public-key-test"
        defaults.removeObject(forKey: tokenKey)
        defer {
            ConfigInterceptor.shared.publicKey = previousPublicKey
            client.stateLock.lock()
            client._fcmToken = previousToken
            client._subscribeSender = nil
            client._mustSubscribe = false
            client._deferredSubscribeCompletions = []
            client.stateLock.unlock()
            defaults.set(previousSavedToken, forKey: tokenKey)
        }
        body(client, sent)
    }

    func testATokenArrivingAfterUnsubscribeDoesNotSubscribe() {
        withSubscribeRecorder { client, sent in
            client.subscribe()
            client.unsubscribe()

            // The token is already held when the trigger runs, as when unsubscribe() lands between
            // a trigger seeing the deferral and acting on it.
            client.stateLock.lock()
            client._fcmToken = "fcm-token-test"
            client.stateLock.unlock()
            client.subscribeIfDeferred()
            client.setFCMToken(to: "fcm-token-test")
            XCTAssertEqual(sent.value.count, 0, "a cancelled subscribe must not run")

            client.subscribe()
            XCTAssertEqual(sent.value.count, 1, "an explicit subscribe still runs")
        }
    }

    func testTwoTriggersRunADeferredSubscribeOnceWithOneIdentity() {
        withSubscribeRecorder { client, sent in
            client.setIdentity(uid: "subscriber-1", token: nil)
            let completed = Atomic(0)
            client.subscribe { _ in _ = completed.increment() }

            client.stateLock.lock()
            client._fcmToken = "fcm-token-test"
            client.stateLock.unlock()
            client.subscribeIfDeferred()
            client.subscribeIfDeferred()

            awaitUntil(what: "the deferred subscribe completes") { completed.value == 1 }
            XCTAssertEqual(sent.value.count, 1)
            XCTAssertEqual(sent.value.first?.uid, "subscriber-1")
            XCTAssertEqual(sent.value.first?.anonymousUid, client.account.anonymousUid)
            XCTAssertEqual(completed.value, 1)
            client.setIdentity(uid: nil, token: nil)
        }
    }

    func testOwnLinksAreToldApartFromOtherLinks() {
        let domains: Set<String> = ["example.com", "*.example.org"]
        func kind(_ link: String) -> DashXClient.OwnLinkKind? {
            DashXClient.ownLinkKind(of: URL(string: link)!, universalLinkDomains: domains, urlSchemes: ["cnh"])
        }

        XCTAssertEqual(kind("https://Example.com/doctors"), .universalLink)
        XCTAssertEqual(kind("https://app.example.org/doctors"), .universalLink)
        XCTAssertNil(kind("https://example.org/doctors"), "a wildcard matches subdomains only")
        XCTAssertNil(kind("https://www.example.com/doctors"))
        XCTAssertNil(kind("https://example.net/doctors"))
        XCTAssertEqual(kind("CNH://doctors"), .customScheme)
        XCTAssertNil(kind("other://doctors"))
    }

    func testALinkGoesToTheForegroundScene() {
        func scene(among states: [UIScene.ActivationState]) -> UIScene.ActivationState? {
            DashXClient.linkScene(among: states, activationState: { $0 })
        }

        XCTAssertEqual(scene(among: [.background, .foregroundInactive, .foregroundActive]), .foregroundActive)
        XCTAssertEqual(scene(among: [.background, .unattached, .foregroundInactive]), .foregroundInactive)
        XCTAssertEqual(scene(among: [.background]), .background)
        XCTAssertNil(scene(among: []))
    }

    func testURLSchemesAreReadFromTheURLTypes() {
        let info: [String: Any] = ["CFBundleURLTypes": [
            ["CFBundleURLName": "com.example", "CFBundleURLSchemes": ["CNH", "cnh-dev"]],
            ["CFBundleURLName": "com.example.none"],
        ]]

        XCTAssertEqual(DashXClient.urlSchemes(in: info), ["cnh", "cnh-dev"])
        XCTAssertEqual(DashXClient.urlSchemes(in: nil), [])
    }

    func testEnableAdTrackingSetsRequestFlag() {
        DashXClient.instance.enableAdTracking()
        XCTAssertTrue(DashXClient.instance.isAdTrackingRequested)
    }

    private func clearUserPreferences() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_UID)
        defaults.removeObject(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_ANONYMOUS_UID)
        defaults.removeObject(forKey: Constants.USER_PREFERENCES_KEY_IDENTITY_TOKEN)
        defaults.removeObject(forKey: Constants.USER_PREFERENCES_KEY_FCM_TOKEN)
    }
}

final class DashXDataTests: XCTestCase {
    func testDashxNotificationDataDecodesActionButtons() {
        let message: DashXNotificationMessage = [
            Constants.DASHX_NOTIFICATION_DATA_KEY: """
            {"id":"notif-1","title":"Hi","body":"Body","url":"https://example.com","action_buttons":"[{\\"identifier\\":\\"open\\",\\"label\\":\\"Open\\",\\"icon\\":\\"icon-link\\"}]"}
            """
        ]

        let data = message.dashxNotificationData()
        XCTAssertEqual(data?.id, "notif-1")
        XCTAssertEqual(data?.actionButtons?.first?.identifier, "open")
        XCTAssertEqual(data?.actionButtons?.first?.label, "Open")
    }

    func testDashxNotificationIdAndUrlHelpers() {
        let message: DashXNotificationMessage = [
            Constants.DASHX_NOTIFICATION_DATA_KEY: """
            {"id":"notif-42","title":"Hi","body":"Body","url":"https://dashx.com"}
            """
        ]

        XCTAssertEqual(message.dashxNotificationId(), "notif-42")
        XCTAssertEqual(message.dashxNotificationUrl(), URL(string: "https://dashx.com"))
    }

    func testDashxNotificationDataReturnsNilForInvalidPayload() {
        let message: DashXNotificationMessage = [
            Constants.DASHX_NOTIFICATION_DATA_KEY: "{not-json"
        ]
        XCTAssertNil(message.dashxNotificationData())
        XCTAssertNil(message.dashxNotificationId())
        XCTAssertNil(message.dashxNotificationUrl())
    }
}

final class SystemContextTests: XCTestCase {
    func testGetSystemContextLibraryInputUsesDefaultAndCustomValues() {
        let context = SystemContext()

        let defaultLibrary = context.getSystemContextLibraryInput()
        XCTAssertEqual(defaultLibrary.name, Constants.LIBRARY_NAME)
        XCTAssertEqual(defaultLibrary.name, "dashx-ios")
        XCTAssertEqual(defaultLibrary.version, Constants.PACKAGE_VERSION)

        context.setLibraryInfo(libraryInfo: .init(name: "com.example.custom", version: "9.9.9"))
        let customLibrary = context.getSystemContextLibraryInput()
        XCTAssertEqual(customLibrary.name, "com.example.custom")
        XCTAssertEqual(customLibrary.version, "9.9.9")
    }

    func testGetSystemContextOsInputMatchesCurrentDevice() {
        let context = SystemContext()
        let os = context.getSystemContextOsInput()
        XCTAssertEqual(os.name, UIDevice.current.systemName)
        XCTAssertEqual(os.version, UIDevice.current.systemVersion)
    }

    func testGetSystemContextScreenInputHasPositiveValues() {
        let context = SystemContext()
        let screen = context.getSystemContextScreenInput()
        XCTAssertGreaterThan(screen.width, 0)
        XCTAssertGreaterThan(screen.height, 0)
        XCTAssertGreaterThan(screen.density, 0)
    }

    func testGetSystemContextCampaignInputCarriesEveryField() throws {
        let context = SystemContext()
        let campaign = DashXCampaign(name: "spring", source: "newsletter", medium: "email", term: "shoes", content: "hero")

        let input = try XCTUnwrap(context.getSystemContextCampaignInput(campaign))

        XCTAssertEqual(input.name, "spring")
        XCTAssertEqual(input.source, "newsletter")
        XCTAssertEqual(input.medium, "email")
        XCTAssertEqual(input.term, "shoes")
        XCTAssertEqual(input.content, "hero")
        XCTAssertNil(context.getSystemContextCampaignInput(nil))
    }

    func testGetSystemContextInputSendsTheCampaignOrNull() throws {
        let context = SystemContext()
        let campaign = DashXCampaign(source: "newsletter")

        let withCampaign = context.getSystemContextInput(campaign: campaign)
        let withoutCampaign = context.getSystemContextInput(campaign: nil)

        let expected = try XCTUnwrap(context.getSystemContextCampaignInput(campaign))
        XCTAssertEqual(withCampaign.campaign, GraphQLNullable.some(expected))
        XCTAssertEqual(withoutCampaign.campaign, GraphQLNullable.null)
    }

    func testGetSystemContextInputLeavesTheIPToTheAPI() {
        let input = SystemContext().getSystemContextInput()

        XCTAssertEqual(input.ipV4, SystemContext.unknownIPv4)
        XCTAssertEqual(input.ipV6, GraphQLNullable<String>.none)
    }

    func testALocaleWithoutARegionStillBuildsTheSystemContext() {
        let live = SystemContextEnvironment.live
        let context = SystemContext(environment: SystemContextEnvironment(
            locale: Locale(identifier: "en"),
            timeZone: live.timeZone,
            bundle: live.bundle,
            device: live.device,
            advertisingMonitor: live.advertisingMonitor,
            networkMonitor: live.networkMonitor,
            screen: live.screen
        ))

        XCTAssertEqual(context.getSystemContextInput().locale, "")
    }
}

final class LifecycleTrackingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var center: NotificationCenter!
    private var events: [(name: String, data: [String: Any])] = []
    private var clock: TimeInterval = 100
    private let suiteName = "com.dashx.ios.tests.lifecycle"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        center = NotificationCenter()
        events = []
        clock = 100
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeCallbacks(
        build: String = "42",
        configured: Bool = true,
        active: Bool = true,
        foregroundSink: @escaping (Bool) -> Void = { _ in }
    ) -> DashXApplicationLifecycleCallbacks {
        DashXApplicationLifecycleCallbacks(
            track: { [unowned self] name, data in self.events.append((name, data)) },
            defaults: defaults,
            notificationCenter: center,
            installsCrashHandler: false,
            isConfigured: { configured },
            isActive: { active },
            isForeground: { active },
            foregroundSink: foregroundSink,
            buildInfo: { ("1.2.0", build) },
            now: { [unowned self] in self.clock }
        )
    }

    func testForegroundObservationFeedsTheSinkWithoutTracking() {
        let seen = Atomic<[Bool]>([])
        let callbacks = makeCallbacks(active: false, foregroundSink: { seen.append($0) })
        callbacks.observeForeground()
        XCTAssertEqual(seen.value, [false], "the current state is reported on registration")

        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(seen.value, [false], "activation without leaving the background is not a foreground transition")
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertEqual(seen.value, [false, false, true])
        XCTAssertTrue(events.isEmpty, "observation alone sends no lifecycle events")

        callbacks.enable()
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(seen.value, [false, false, true, false], "one registration serves both consumers")
    }

    func testLaunchKindDecision() {
        XCTAssertEqual(DashXApplicationLifecycleCallbacks.launchKind(previousBuild: nil, currentBuild: "2"), .installed)
        XCTAssertEqual(DashXApplicationLifecycleCallbacks.launchKind(previousBuild: "2", currentBuild: "2"), .opened)
        XCTAssertEqual(DashXApplicationLifecycleCallbacks.launchKind(previousBuild: "9", currentBuild: "10"), .updated(previousBuild: "9"))
        XCTAssertEqual(DashXApplicationLifecycleCallbacks.launchKind(previousBuild: "1.9", currentBuild: "1.10"), .updated(previousBuild: "1.9"))
        XCTAssertEqual(DashXApplicationLifecycleCallbacks.launchKind(previousBuild: "10", currentBuild: "9"), .downgraded)
    }

    func testFirstLaunchSendsInstalledAndStoresBuild() {
        makeCallbacks().enable()

        XCTAssertEqual(events.map(\.name), ["Application Installed"])
        XCTAssertEqual(events[0].data["version"] as? String, "1.2.0")
        XCTAssertEqual(events[0].data["build"] as? String, "42")
        XCTAssertNil(events[0].data["from_background"])
        XCTAssertEqual(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_BUILD), "42")
    }

    func testNewBuildSendsUpdatedWithPreviousBuildAndVersion() {
        defaults.set("41", forKey: Constants.USER_PREFERENCES_KEY_BUILD)
        defaults.set("1.1.0", forKey: Constants.USER_PREFERENCES_KEY_VERSION)

        makeCallbacks().enable()

        XCTAssertEqual(events.map(\.name), ["Application Updated"])
        XCTAssertEqual(events[0].data["previous_build"] as? String, "41")
        XCTAssertEqual(events[0].data["previous_version"] as? String, "1.1.0")
        XCTAssertEqual(events[0].data["build"] as? String, "42")
        XCTAssertEqual(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_BUILD), "42")
        XCTAssertEqual(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_VERSION), "1.2.0")
    }

    func testUpdateFromABuildWithoutAStoredVersionOmitsPreviousVersion() {
        defaults.set("41", forKey: Constants.USER_PREFERENCES_KEY_BUILD)

        makeCallbacks().enable()

        XCTAssertEqual(events[0].data["previous_build"] as? String, "41")
        XCTAssertFalse(events[0].data.keys.contains("previous_version"))
    }

    func testColdOpenStoresTheVersionForTheNextUpdate() {
        defaults.set("42", forKey: Constants.USER_PREFERENCES_KEY_BUILD)

        makeCallbacks().enable()

        XCTAssertEqual(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_VERSION), "1.2.0")
    }

    func testDowngradeSendsOpenedAndStoresCurrentBuild() {
        defaults.set("43", forKey: Constants.USER_PREFERENCES_KEY_BUILD)

        makeCallbacks().enable()

        XCTAssertEqual(events.map(\.name), ["Application Opened"])
        XCTAssertNil(events[0].data["from_background"])
        XCTAssertEqual(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_BUILD), "42")
    }

    func testInstallBeforeConfigureIsDeferredToNextLaunch() {
        makeCallbacks(configured: false).enable()

        XCTAssertEqual(events.map(\.name), [])
        XCTAssertNil(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_BUILD))

        events = []
        makeCallbacks(configured: true).enable()
        XCTAssertEqual(events.map(\.name), ["Application Installed"])
    }

    func testUpdateBeforeConfigureIsDeferredToNextLaunch() {
        defaults.set("41", forKey: Constants.USER_PREFERENCES_KEY_BUILD)

        makeCallbacks(configured: false).enable()

        XCTAssertEqual(events.map(\.name), [])
        XCTAssertEqual(defaults.string(forKey: Constants.USER_PREFERENCES_KEY_BUILD), "41")
    }

    func testSameBuildSendsColdOpen() {
        defaults.set("42", forKey: Constants.USER_PREFERENCES_KEY_BUILD)

        makeCallbacks().enable()

        XCTAssertEqual(events.map(\.name), ["Application Opened"])
        XCTAssertEqual(events[0].data["build"] as? String, "42")
        XCTAssertNil(events[0].data["from_background"])
    }

    func testEnableIsIdempotent() {
        let callbacks = makeCallbacks()
        callbacks.enable()
        callbacks.enable()
        XCTAssertEqual(events.count, 1)

        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(events.map(\.name), ["Application Installed", "Application Backgrounded"])
    }

    func testForegroundAtLaunchIsNotAReturnFromBackground() {
        let callbacks = makeCallbacks()
        callbacks.enable()

        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)

        XCTAssertEqual(events.map(\.name), ["Application Installed"])
        withExtendedLifetime(callbacks) {}
    }

    func testLaunchIsSentOnFirstActivation() {
        let callbacks = makeCallbacks(active: false)
        callbacks.enable()
        XCTAssertEqual(events.map(\.name), [])

        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)

        XCTAssertEqual(events.map(\.name), ["Application Installed"])
        withExtendedLifetime(callbacks) {}
    }

    func testBackgroundLaunchIsNotAnOpen() {
        defaults.set("42", forKey: Constants.USER_PREFERENCES_KEY_BUILD)
        let callbacks = makeCallbacks(active: false)
        callbacks.enable()

        clock += 600
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(events.map(\.name), [])

        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertEqual(events.map(\.name), ["Application Opened"])
        XCTAssertNil(events[0].data["from_background"])

        clock += 2
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(events.last?.name, "Application Backgrounded")
        XCTAssertEqual(events.last?.data["session_length"] as? Double, 2)
        withExtendedLifetime(callbacks) {}
    }

    func testBackgroundAndForegroundTransitions() {
        let callbacks = makeCallbacks()
        callbacks.enable()

        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertEqual(events.count, 1, "resigning active (Control Center, calls) is not backgrounding")

        clock += 1.5
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(events.last?.name, "Application Backgrounded")
        XCTAssertEqual(events.last?.data["session_length"] as? Double, 1.5)

        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(events.count, 2, "no second backgrounded event without a matching open")

        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertEqual(events.last?.name, "Application Opened")
        XCTAssertEqual(events.last?.data["from_background"] as? Bool, true)
        XCTAssertEqual(events.last?.data["build"] as? String, "42")

        clock += 0.25
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(events.last?.data["session_length"] as? Double, 0.25)
        withExtendedLifetime(callbacks) {}
    }
}

final class ScreenTrackingTests: XCTestCase {
    private final class CheckoutViewController: UIViewController {}
    private final class AppNavigationController: UINavigationController {}

    private func name(
        _ className: String,
        title: String? = nil,
        navigationTitle: String? = nil,
        hosting: Bool = false,
        system: Bool = false
    ) -> String? {
        DashXScreenTracking.screenName(
            className: className,
            title: title,
            navigationTitle: navigationTitle,
            isHostingController: hosting,
            isSystemClass: system
        )
    }

    func testNameResolutionOrder() {
        XCTAssertEqual(name("HomeViewController", title: "Home", navigationTitle: "Nav"), "Home")
        XCTAssertEqual(name("HomeViewController", navigationTitle: "Nav"), "Nav")
        XCTAssertEqual(name("HomeViewController", title: "  ", navigationTitle: "Nav"), "Nav")
        XCTAssertEqual(name("HomeViewController"), "HomeViewController")
        XCTAssertEqual(name("MyApp.HomeViewController"), "HomeViewController")
    }

    func testSkipsContainersAndPrivateControllers() {
        for container in ["UINavigationController", "UITabBarController", "UISplitViewController", "UIPageViewController", "UIAlertController"] {
            XCTAssertNil(name(container, title: "Titled"), container)
        }
        XCTAssertNil(name("UIInputWindowController"))
        XCTAssertNil(name("_UIPrivateViewController", title: "Titled"))
    }

    func testHostingAndSystemControllersNeedTitle() {
        XCTAssertNil(name("UIHostingController<AnyView>", hosting: true))
        XCTAssertNil(name("UIHostingController<ModifiedContent<MyApp.Root, _EnvironmentKeyWritingModifier<Bool>>>", hosting: true))
        XCTAssertEqual(name("UIHostingController<AnyView>", title: "Settings", hosting: true), "Settings")
        XCTAssertNil(name("UIViewController", system: true))
        XCTAssertEqual(name("UIViewController", title: "Profile", system: true), "Profile")
    }

    func testResolvesRealControllers() {
        XCTAssertEqual(DashXScreenTracking.screenName(for: CheckoutViewController()), "CheckoutViewController")

        let titled = CheckoutViewController()
        titled.title = "Checkout"
        XCTAssertEqual(DashXScreenTracking.screenName(for: titled), "Checkout")

        XCTAssertNil(DashXScreenTracking.screenName(for: UIViewController()))
        XCTAssertNil(DashXScreenTracking.screenName(for: UINavigationController()))
        XCTAssertNil(DashXScreenTracking.screenName(for: AppNavigationController()))
        XCTAssertNil(DashXScreenTracking.screenName(for: UIAlertController(title: "Oops", message: nil, preferredStyle: .alert)))

        XCTAssertTrue(DashXScreenTracking.isSystemClass(UIViewController.self))
        XCTAssertFalse(DashXScreenTracking.isSystemClass(CheckoutViewController.self))
    }

    func testHostingControllers() {
        let untitled = UIHostingController(rootView: Text("Hi"))
        XCTAssertNil(DashXScreenTracking.screenName(for: untitled))

        let titled = UIHostingController(rootView: Text("Hi"))
        titled.title = "Greeting"
        XCTAssertEqual(DashXScreenTracking.screenName(for: titled), "Greeting")
    }

    func testEnableSwizzlesOnlyOnce() {
        func implementationImage(_ cls: AnyClass, _ selector: Selector) -> String {
            guard let method = class_getInstanceMethod(cls, selector) else { return "" }
            var info = Dl_info()
            dladdr(unsafeBitCast(method_getImplementation(method), to: UnsafeRawPointer.self), &info)
            return info.dli_fname.map { String(cString: $0) } ?? ""
        }
        // Which binary holds DashX's code depends on how the test build links it, so compare
        // against unswizzled methods rather than a path.
        let dashxImage = implementationImage(DashXApplicationLifecycleCallbacks.self, #selector(DashXApplicationLifecycleCallbacks.appForegrounded))
        let uikitImage = implementationImage(UIViewController.self, #selector(UIViewController.viewWillAppear(_:)))
        XCTAssertNotEqual(dashxImage, uikitImage)

        // A second exchange would swap the implementations back.
        DashXScreenTracking.enable()
        DashXScreenTracking.enable()

        XCTAssertEqual(implementationImage(UIViewController.self, #selector(UIViewController.viewDidAppear(_:))), dashxImage)
        XCTAssertEqual(implementationImage(UIViewController.self, #selector(UIViewController.dashx_viewDidAppear(_:))), uikitImage)
    }
}
