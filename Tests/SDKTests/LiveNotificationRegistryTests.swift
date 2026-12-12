import XCTest
@testable import DashX

private final class RecordingTransport: LiveNotificationTransport, @unchecked Sendable {
    enum Call: Equatable {
        case register(PushToStartRegistration)
        case upsert(LiveNotificationSubscriptionUpsert)
        case event(LiveNotificationDeviceEvent)
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var failures: [Error] = []

    var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    func failNext(with error: Error) {
        lock.lock(); defer { lock.unlock() }
        failures.append(error)
    }

    private func record(_ call: Call) throws {
        lock.lock(); defer { lock.unlock() }
        _calls.append(call)
        if !failures.isEmpty { throw failures.removeFirst() }
    }

    /// The account DashX answers a registration with.
    var registeredFor: String?

    func registerPushToStartToken(_ registration: PushToStartRegistration) async throws -> String? {
        try record(.register(registration))
        return registeredFor
    }

    /// The run DashX answers a join with.
    var joinedRun: String?
    /// Runs while a join is in flight.
    var duringJoin: (@Sendable () async -> Void)?

    func upsertSubscription(_ upsert: LiveNotificationSubscriptionUpsert) async throws -> String? {
        try record(.upsert(upsert))
        await duringJoin?()
        return joinedRun
    }

    func trackEvent(_ event: LiveNotificationDeviceEvent) async throws {
        try record(.event(event))
    }
}

private final class InMemoryRetirements: LiveNotificationRetirementStore, @unchecked Sendable {
    private let lock = NSLock()
    private var accountUids: [String] = []
    private var owner: String?

    func loadOwner() -> String? {
        lock.lock(); defer { lock.unlock() }
        return owner
    }

    func saveOwner(_ accountUid: String?) {
        lock.lock(); defer { lock.unlock() }
        owner = accountUid
    }

    func load() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return accountUids
    }

    func save(_ accountUids: [String]) {
        lock.lock(); defer { lock.unlock() }
        self.accountUids = accountUids
    }
}

private final class IdentityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var identity = LiveNotificationIdentity(accountUid: nil, hasIdentityToken: false, sessionGeneration: 0)

    var current: LiveNotificationIdentity {
        lock.lock(); defer { lock.unlock() }
        return identity
    }

    func set(uid: String?, token: Bool = false, generation: Int, configured: Bool = true) {
        lock.lock(); defer { lock.unlock() }
        identity = LiveNotificationIdentity(
            accountUid: uid,
            hasIdentityToken: token,
            sessionGeneration: generation,
            isConfigured: configured
        )
    }
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value

    init(_ value: Value) {
        _value = value
    }

    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); defer { lock.unlock() }; _value = newValue }
    }
}

private final class StopCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return _count
    }
    @Sendable func stop() {
        lock.lock(); defer { lock.unlock() }
        _count += 1
    }
}

final class LiveNotificationRegistryTests: XCTestCase {
    private let device = LiveNotificationDevice(
        deviceUid: "device-1",
        appIdentifier: "com.example.app",
        osVersion: "18.2.0",
        sdkVersion: "1.8.2"
    )
    private var transport: RecordingTransport!
    private var identity: IdentityBox!
    private var registry: LiveNotificationRegistry!
    private var retirements: InMemoryRetirements!

    override func setUp() {
        super.setUp()
        transport = RecordingTransport()
        identity = IdentityBox()
        retirements = InMemoryRetirements()
        registry = makeRegistry()
    }

    private func makeRegistry() -> LiveNotificationRegistry {
        let identity = identity!
        let device = device
        return LiveNotificationRegistry(
            transport: transport,
            resolveDevice: { device },
            retryDelay: 0.05,
            retirementStore: retirements,
            currentIdentity: { identity.current }
        )
    }

    private func start(
        id: String = "activity-1",
        key: String = "order_1",
        phase: LiveNotificationPhase = .active,
        token: String? = nil,
        run: String? = nil
    ) -> LiveNotificationStart {
        LiveNotificationStart(
            id: id,
            notificationKey: key,
            notificationType: "DashXDefaultActivityAttributes",
            phase: phase,
            updateToken: token,
            attributes: attributes(run: run),
            state: Data(#"{"title":"Preparing"}"#.utf8)
        )
    }

    private func attributes(run: String?) -> Data {
        Data((run.map { #"{"notificationKey":"order_1","liveNotificationId":"\#($0)"}"# } ?? #"{"notificationKey":"order_1"}"#).utf8)
    }

    private func upsert(uid: String?, key: String = "order_1", token: String?, run: String? = nil) -> RecordingTransport.Call {
        .upsert(LiveNotificationSubscriptionUpsert(
            accountUid: uid,
            device: device,
            notificationKey: key,
            liveNotificationId: run,
            notificationType: "DashXDefaultActivityAttributes",
            updateToken: token,
            attributes: attributes(run: run),
            state: Data(#"{"title":"Preparing"}"#.utf8)
        ))
    }

    private func register(uid: String?, token: String? = "abc123") -> RecordingTransport.Call {
        .register(PushToStartRegistration(
            accountUid: uid,
            device: device,
            notificationType: token == nil ? nil : "DashXDefaultActivityAttributes",
            token: token
        ))
    }

    private func event(uid: String?, kind: LiveNotificationDeviceEventKind, run: String? = nil) -> RecordingTransport.Call {
        .event(LiveNotificationDeviceEvent(
            accountUid: uid, device: device, notificationKey: "order_1", liveNotificationId: run, kind: kind
        ))
    }

    func testPushToStartTokensWaitForAnIdentifiedUserThenRegisterOnce() async {
        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")
        XCTAssertEqual(transport.calls, [])

        identity.set(uid: "user_42", generation: 0)
        await registry.identityChanged()
        await registry.identityChanged()
        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")

        XCTAssertEqual(transport.calls, [register(uid: "user_42")])
    }

    func testNothingIsSentBeforeConfigure() async {
        identity.set(uid: "user_42", generation: 0, configured: false)
        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")
        XCTAssertEqual(transport.calls, [])

        identity.set(uid: "user_42", generation: 0)
        await registry.identityChanged()

        XCTAssertEqual(transport.calls, [register(uid: "user_42")])
    }

    func testAnIdentityTokenWithoutAUidIsEnough() async {
        identity.set(uid: nil, token: true, generation: 0)

        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")

        XCTAssertEqual(transport.calls, [register(uid: nil)])
    }

    func testANewUserGetsThePushToStartTokenAndThePreviousUsersActivitiesAreDropped() async {
        identity.set(uid: "user_42", generation: 0)
        let stops = StopCounter()
        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")
        _ = await registry.activityStarted(start(token: "aa"), stopObserving: stops.stop)

        identity.set(uid: "user_7", generation: 1)
        await registry.identityChanged()
        await registry.updateTokenChanged(activityId: "activity-1", token: "bb")

        XCTAssertEqual(transport.calls, [
            register(uid: "user_42"),
            upsert(uid: "user_42", token: "aa"),
            register(uid: "user_7"),
        ])
        XCTAssertEqual(stops.count, 1)
    }

    func testAnActivityJoinsWithEachNewUpdateToken() async {
        identity.set(uid: "user_42", generation: 0)

        let observed = await registry.activityStarted(start(), stopObserving: {})
        await registry.updateTokenChanged(activityId: "activity-1", token: "aa")
        await registry.updateTokenChanged(activityId: "activity-1", token: "aa")
        await registry.updateTokenChanged(activityId: "activity-1", token: "bb")

        XCTAssertTrue(observed)
        XCTAssertEqual(transport.calls, [upsert(uid: "user_42", token: "aa"), upsert(uid: "user_42", token: "bb")])
    }

    func testAnActivityStartedBeforeSignInJoinsOnceTheUserIsIdentified() async {
        _ = await registry.activityStarted(start(token: "aa"), stopObserving: {})
        XCTAssertEqual(transport.calls, [])

        identity.set(uid: "user_42", generation: 0)
        await registry.identityChanged()

        XCTAssertEqual(transport.calls, [upsert(uid: "user_42", token: "aa")])
    }

    func testAnActivityWithNoTokenJoinsWithoutOneOnlyOnceNoneArrived() async {
        identity.set(uid: "user_42", generation: 0)

        _ = await registry.activityStarted(start(), stopObserving: {})
        XCTAssertEqual(transport.calls, [])
        await registry.noUpdateTokenArrived(activityId: "activity-1")

        XCTAssertEqual(transport.calls, [upsert(uid: "user_42", token: nil)])
    }

    func testAnActivityThatIsNoLongerRunningOrAlreadyTrackedIsNotObserved() async {
        identity.set(uid: "user_42", generation: 0)

        let ended = await registry.activityStarted(start(phase: .ended, token: "aa"), stopObserving: {})
        let first = await registry.activityStarted(start(token: "aa"), stopObserving: {})
        let again = await registry.activityStarted(start(token: "aa"), stopObserving: {})

        XCTAssertFalse(ended)
        XCTAssertTrue(first)
        XCTAssertFalse(again)
        XCTAssertEqual(transport.calls, [upsert(uid: "user_42", token: "aa")])
    }

    func testDismissingARunningCardIsReportedButRemovingAnEndedOneIsNot() async {
        identity.set(uid: "user_42", generation: 0)
        transport.joinedRun = "run-1"
        let stops = StopCounter()
        _ = await registry.activityStarted(start(token: "aa"), stopObserving: stops.stop)
        _ = await registry.activityStarted(start(id: "activity-2", key: "order_2", token: "cc"), stopObserving: stops.stop)

        await registry.phaseChanged(activityId: "activity-1", to: .stale)
        await registry.phaseChanged(activityId: "activity-1", to: .dismissed)
        await registry.phaseChanged(activityId: "activity-2", to: .ended)
        await registry.phaseChanged(activityId: "activity-2", to: .dismissed)

        XCTAssertEqual(transport.calls, [
            upsert(uid: "user_42", token: "aa"),
            upsert(uid: "user_42", key: "order_2", token: "cc"),
            event(uid: "user_42", kind: .stale, run: "run-1"),
            event(uid: "user_42", kind: .dismissed, run: "run-1"),
        ])
        XCTAssertEqual(stops.count, 2)
    }

    func testACardDashXStartedReportsItsRunSoALateReportReachesThatRun() async {
        identity.set(uid: "user_42", generation: 0)
        _ = await registry.activityStarted(start(token: "aa", run: "run-1"), stopObserving: {})

        await registry.phaseChanged(activityId: "activity-1", to: .dismissed)

        XCTAssertEqual(transport.calls, [
            upsert(uid: "user_42", token: "aa", run: "run-1"),
            event(uid: "user_42", kind: .dismissed, run: "run-1"),
        ])
    }

    func testACardTheAppStartedReportsTheRunDashXRecordedItAs() async {
        identity.set(uid: "user_42", generation: 0)
        transport.joinedRun = "run-9"
        _ = await registry.activityStarted(start(token: "aa"), stopObserving: {})

        await registry.updateTokenChanged(activityId: "activity-1", token: "bb")
        await registry.phaseChanged(activityId: "activity-1", to: .dismissed)

        let joinWithItsRun = LiveNotificationSubscriptionUpsert(
            accountUid: "user_42",
            device: device,
            notificationKey: "order_1",
            liveNotificationId: "run-9",
            notificationType: "DashXDefaultActivityAttributes",
            updateToken: "bb",
            attributes: attributes(run: nil),
            state: Data(#"{"title":"Preparing"}"#.utf8)
        )
        XCTAssertEqual(transport.calls, [
            upsert(uid: "user_42", token: "aa"),
            .upsert(joinWithItsRun),
            event(uid: "user_42", kind: .dismissed, run: "run-9"),
        ])
    }

    func testSigningOutRetiresThePreviousUsersPushToStartToken() async {
        identity.set(uid: "user_42", generation: 0)
        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")

        identity.set(uid: nil, generation: 1)
        await registry.identityChanged()

        XCTAssertEqual(transport.calls, [register(uid: "user_42"), register(uid: "user_42", token: nil)])
    }

    func testACardDismissedWhileItsJoinIsInFlightIsReportedWithTheRunTheJoinNames() async {
        identity.set(uid: "user_42", generation: 0)
        transport.joinedRun = "run-9"
        let registry = self.registry!
        transport.duringJoin = { await registry.phaseChanged(activityId: "activity-1", to: .dismissed) }

        _ = await registry.activityStarted(start(token: "aa"), stopObserving: {})

        XCTAssertEqual(transport.calls, [
            upsert(uid: "user_42", token: "aa"),
            event(uid: "user_42", kind: .dismissed, run: "run-9"),
        ])
    }

    func testSigningOutRetiresATokenRegisteredByIdentityTokenAlone() async {
        identity.set(uid: nil, token: true, generation: 0)
        transport.registeredFor = "user_42"
        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")
        await registry.identityChanged()

        identity.set(uid: nil, generation: 1)
        await registry.identityChanged()

        XCTAssertEqual(transport.calls, [register(uid: nil), register(uid: "user_42", token: nil)])
    }

    func testSigningOutEndsThePreviousUsersCardsButSigningInKeepsAnAnonymousOne() async {
        let ended = StopCounter()
        _ = await registry.activityStarted(start(id: "anonymous"), stopObserving: {}, end: ended.stop)
        identity.set(uid: "user_42", generation: 1)
        await registry.identityChanged()
        XCTAssertEqual(ended.count, 0, "signing in keeps what the user started before")

        _ = await registry.activityStarted(start(id: "signed-in"), stopObserving: {}, end: ended.stop)
        identity.set(uid: nil, generation: 2)
        await registry.identityChanged()

        XCTAssertEqual(ended.count, 1, "a channel would otherwise keep updating the previous user's card")
    }

    func testASignOutRetirementSurvivesTheAppExitingBeforeItReachesDashX() async {
        identity.set(uid: "user_42", generation: 0)
        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")
        transport.failNext(with: LiveNotificationSendError.unavailable(URLError(.notConnectedToInternet)))
        identity.set(uid: nil, generation: 1)
        await registry.identityChanged()
        XCTAssertEqual(retirements.load(), ["user_42"])

        registry = makeRegistry()
        await registry.identityChanged()

        XCTAssertEqual(
            transport.calls,
            [register(uid: "user_42"), register(uid: "user_42", token: nil), register(uid: "user_42", token: nil)]
        )
        XCTAssertEqual(retirements.load(), [], "cleared once DashX retired it")
    }

    func testATokenOnlySessionRelaunchedOfflineRetiresTheAccountDashXNamedBefore() async {
        identity.set(uid: nil, token: true, generation: 0)
        transport.registeredFor = "user_42"
        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")
        XCTAssertEqual(retirements.loadOwner(), "user_42")

        registry = makeRegistry()
        identity.set(uid: nil, token: true, generation: 0, configured: false)
        await registry.identityChanged()
        identity.set(uid: nil, generation: 1)
        await registry.identityChanged()

        XCTAssertEqual(transport.calls.last, register(uid: "user_42", token: nil))
        XCTAssertNil(retirements.loadOwner(), "used once the session ends")
    }

    func testResetQueuesTheRetirementBeforeLiveNotificationsStartThisLaunch() {
        let store = InMemoryRetirements()
        store.saveOwner("user_42")

        let defaults = UserDefaults(suiteName: "LiveNotificationRegistryTests.reset")!
        LiveNotificationRuntime.identitySigningOut(
            accountUid: nil, hasIdentityToken: true, store: store, liveNotificationsUsed: true, defaults: defaults
        )
        LiveNotificationRuntime.identitySigningOut(
            accountUid: "user_7", hasIdentityToken: false, store: store, liveNotificationsUsed: false, defaults: defaults
        )

        XCTAssertEqual(store.load(), ["user_42"], "an app that never used Live Notifications has none to retire")
    }

    func testCardsOnScreenAtLaunchAfterASignOutAreEndedOncePerType() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LiveNotificationRegistryTests.signOut"))
        defaults.removePersistentDomain(forName: "LiveNotificationRegistryTests.signOut")
        let before = await LiveNotificationRuntime.beginStartupScan(notificationType: "Order", defaults: defaults)
        XCTAssertFalse(before)

        LiveNotificationRuntime.identitySigningOut(
            accountUid: "user_42",
            hasIdentityToken: false,
            store: InMemoryRetirements(),
            liveNotificationsUsed: true,
            registeredTypes: ["Ride"],
            defaults: defaults
        )

        let ride = await LiveNotificationRuntime.beginStartupScan(notificationType: "Ride", defaults: defaults)
        XCTAssertFalse(ride, "its scan had begun, so it ends the cards it finds itself")
        let order = await LiveNotificationRuntime.beginStartupScan(notificationType: "Order", defaults: defaults)
        XCTAssertTrue(order)
        let orderAgain = await LiveNotificationRuntime.beginStartupScan(notificationType: "Order", defaults: defaults)
        XCTAssertFalse(orderAgain, "a later launch's cards are the next user's")
    }

    func testAPreferencesObserverThatUpdatesTheIdentityDoesNotHangTheSignOutRecord() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LiveNotificationRegistryTests.observer"))
        defaults.removePersistentDomain(forName: "LiveNotificationRegistryTests.observer")
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { _ in LiveNotificationRuntime.stateDidChange() }
        defer { NotificationCenter.default.removeObserver(observer) }

        LiveNotificationRuntime.identitySigningOut(
            accountUid: "user_42",
            hasIdentityToken: false,
            store: InMemoryRetirements(),
            liveNotificationsUsed: true,
            registeredTypes: [],
            defaults: defaults
        )
        let ends = await LiveNotificationRuntime.beginStartupScan(notificationType: "Order", defaults: defaults)
        LiveNotificationRuntime.signOutRecordWritten()

        XCTAssertTrue(ends)
    }

    func testACardFoundAtLaunchIsEndedIfItsUserSignedOutWhileTheScanRan() async {
        identity.set(uid: "user_42", generation: 1)
        let ended = StopCounter()
        var found = start(id: "kept", token: "aa")
        found.scanSession = LiveNotificationScanSession(sessionGeneration: 1, identified: true)
        let keptTracked = await registry.activityStarted(found, stopObserving: {}, end: ended.stop)
        XCTAssertTrue(keptTracked)

        identity.set(uid: nil, generation: 2)
        var late = start(id: "late", token: "bb")
        late.scanSession = LiveNotificationScanSession(sessionGeneration: 1, identified: true)
        let tracked = await registry.activityStarted(late, stopObserving: {}, end: ended.stop)

        XCTAssertFalse(tracked, "claimed at registration, scanned after the sign-out")
        XCTAssertEqual(ended.count, 2, "both cards were the signed-out user's")

        identity.set(uid: "user_7", generation: 3)
        var anonymous = start(id: "anonymous", token: "cc")
        anonymous.scanSession = LiveNotificationScanSession(sessionGeneration: 2, identified: false)
        let anonymousTracked = await registry.activityStarted(anonymous, stopObserving: {}, end: ended.stop)
        XCTAssertTrue(anonymousTracked, "signing in keeps what was on screen before")
    }

    func testSigningBackInDropsTheAccountsPendingRetirement() async {
        identity.set(uid: "user_42", generation: 0)
        await registry.identityChanged()
        identity.set(uid: nil, generation: 1, configured: false)
        await registry.identityChanged()
        XCTAssertEqual(retirements.load(), ["user_42"])

        identity.set(uid: "user_42", generation: 2)
        await registry.identityChanged()

        XCTAssertEqual(retirements.load(), [])
        XCTAssertEqual(transport.calls, [])
    }

    func testACardWithoutARunIsNotReported() async {
        identity.set(uid: "user_42", generation: 0)
        _ = await registry.activityStarted(start(), stopObserving: {})
        await registry.phaseChanged(activityId: "activity-1", to: .dismissed)
        _ = await registry.activityStarted(start(id: "activity-2", token: "aa"), stopObserving: {})
        await registry.phaseChanged(activityId: "activity-2", to: .dismissed)

        XCTAssertEqual(
            transport.calls,
            [upsert(uid: "user_42", token: "aa")],
            "never recorded, or recorded with no run named, a report by key would reach the key's current run"
        )
    }

    func testAnUnreachableDashXIsRetriedWhileARefusalIsNot() async throws {
        identity.set(uid: "user_42", generation: 0)
        transport.failNext(with: LiveNotificationSendError.rejected(DashXClientError.customError(message: "refused")))
        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")

        transport.failNext(with: LiveNotificationSendError.unavailable(URLError(.notConnectedToInternet)))
        _ = await registry.activityStarted(start(token: "aa"), stopObserving: {})
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(transport.calls, [
            register(uid: "user_42"),
            upsert(uid: "user_42", token: "aa"),
            upsert(uid: "user_42", token: "aa"),
        ])
    }

    func testADeviceIdentifierUnavailableAtFirstIsAskedForAgain() async throws {
        let identity = identity!
        identity.set(uid: "user_42", generation: 0)
        let available = Locked<LiveNotificationDevice?>(nil)
        let registry = LiveNotificationRegistry(
            transport: transport,
            resolveDevice: { available.value },
            retryDelay: 0.05,
            currentIdentity: { identity.current }
        )

        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")
        XCTAssertEqual(transport.calls, [])
        available.value = device
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(transport.calls, [register(uid: "user_42")])
    }

    func testOnlyARefusalOfTheRequestIsFinal() {
        func isFinal(_ code: String?) -> Bool {
            if case .rejected = LiveNotificationSendError(DashXGraphQLErrors(messages: ["x"], code: code)) { return true }
            return false
        }

        XCTAssertTrue(isFinal("UNPROCESSABLE_ENTITY"))
        XCTAssertTrue(isFinal("FORBIDDEN"))
        XCTAssertTrue(isFinal("NOT_FOUND"))
        XCTAssertFalse(isFinal("INTERNAL_SERVER_ERROR"), "a server failure or a race DashX asks to retry")
        XCTAssertFalse(isFinal("UNAUTHORIZED"), "an identity token a refresh may replace")
        XCTAssertFalse(isFinal(nil), "mixed or missing codes")
    }

    func testTokensAreSentAsLowercaseHex() {
        XCTAssertEqual(Data([0x00, 0xab, 0x0f, 0xff]).hexEncoded, "00ab0fff")
    }

    func testObserversAddedAfterCancellationAreCancelled() async {
        let observers = LiveNotificationObservers()
        observers.cancelAll()
        let task = Task<Void, Never> {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }

        observers.add(task)

        XCTAssertTrue(task.isCancelled)
    }

    func testATokenProviderSignInAndSwitchReachTheRegistry() async throws {
        let client = DashXClient.instance
        client.setIdentity(uid: nil, token: nil)
        let device = device
        let registry = LiveNotificationRegistry(
            transport: transport,
            resolveDevice: { device },
            currentIdentity: {
                let account = DashXClient.instance.account
                return LiveNotificationIdentity(
                    accountUid: account.uid,
                    hasIdentityToken: account.identityToken != nil,
                    sessionGeneration: account.sessionGeneration
                )
            }
        )
        let previous = LiveNotificationRuntime._install(registry)
        defer {
            client.setIdentity(uid: nil, token: nil)
            LiveNotificationRuntime._install(previous)
        }
        let first = "user-" + UUID().uuidString
        let second = "user-" + UUID().uuidString
        let provider = DashXClosureTokenProvider { _, callback in callback.onToken("provider-token") }

        await registry.pushToStartTokenChanged(notificationType: "DashXDefaultActivityAttributes", token: "abc123")
        XCTAssertEqual(transport.calls, [])
        client.setIdentityTokenProvider(uid: first, provider: provider)
        try await waitForCalls(1)
        client.setIdentityTokenProvider(uid: second, provider: provider)
        try await waitForCalls(2)

        XCTAssertEqual(transport.calls, [register(uid: first), register(uid: second)])
    }

    private func waitForCalls(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 where transport.calls.count < count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(transport.calls.count, count, file: file, line: line)
    }
}
