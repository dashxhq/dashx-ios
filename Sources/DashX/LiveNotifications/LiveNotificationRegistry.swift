import Foundation

/// Who Live Notification tokens are registered for. DashX accepts them only once the SDK is configured,
/// and only for an identified user: a uid, or an identity token that names one.
struct LiveNotificationIdentity: Equatable, Sendable {
    let accountUid: String?
    let hasIdentityToken: Bool
    let sessionGeneration: Int
    var isConfigured = true

    var canRegister: Bool { isConfigured && (accountUid != nil || hasIdentityToken) }
}

struct LiveNotificationDevice: Equatable, Sendable {
    let deviceUid: String
    let appIdentifier: String
    let osVersion: String
    let sdkVersion: String
}

enum LiveNotificationPhase: Sendable {
    case active
    case stale
    case ended
    case dismissed
}

enum LiveNotificationDeviceEventKind: Sendable {
    case dismissed
    case stale
}

struct PushToStartRegistration: Equatable, Sendable {
    let accountUid: String?
    let device: LiveNotificationDevice
    /// Nil with no token retires every type.
    let notificationType: String?
    /// Nil retires the account's tokens: the device no longer starts or shows its activities.
    let token: String?
}

/// What signing out needs across launches, as the app may exit or relaunch offline first: the
/// accounts DashX has yet to retire, and the account a session identified by an identity token
/// alone registered for, which only DashX could name.
protocol LiveNotificationRetirementStore: Sendable {
    func load() -> [String]
    func save(_ accountUids: [String])
    func loadOwner() -> String?
    func saveOwner(_ accountUid: String?)
}

struct UserDefaultsLiveNotificationRetirements: LiveNotificationRetirementStore {
    private static let key = "dashx.liveNotifications.pendingRetirements"
    private static let ownerKey = "dashx.liveNotifications.registrationOwner"

    func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: Self.key) ?? []
    }

    func save(_ accountUids: [String]) {
        if accountUids.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.key)
        } else {
            UserDefaults.standard.set(accountUids, forKey: Self.key)
        }
    }

    func loadOwner() -> String? {
        UserDefaults.standard.string(forKey: Self.ownerKey)
    }

    func saveOwner(_ accountUid: String?) {
        UserDefaults.standard.set(accountUid, forKey: Self.ownerKey)
    }
}

struct LiveNotificationSubscriptionUpsert: Equatable, Sendable {
    let accountUid: String?
    let device: LiveNotificationDevice
    let notificationKey: String
    let liveNotificationId: String?
    let notificationType: String
    let updateToken: String?
    /// JSON objects, for a run this device starts: DashX records it with them.
    let attributes: Data?
    let state: Data?
}

struct LiveNotificationDeviceEvent: Equatable, Sendable {
    let accountUid: String?
    let device: LiveNotificationDevice
    let notificationKey: String
    let liveNotificationId: String?
    let kind: LiveNotificationDeviceEventKind
}

enum LiveNotificationSendError: Error {
    /// DashX refused it; sending it again would be refused again.
    case rejected(Error)
    /// It may not have arrived, or DashX could not handle it then; worth sending again.
    case unavailable(Error)

    /// Only a refusal of the request itself is final. A server failure, a lost race DashX asks to
    /// retry, and an identity token a later refresh may replace are worth another attempt.
    init(_ errors: DashXGraphQLErrors) {
        let error = DashXClientError.graphQLErrors(errors)
        switch errors.code {
        case DashXGraphQLErrors.unprocessableEntity, DashXGraphQLErrors.forbidden, DashXGraphQLErrors.notFound:
            self = .rejected(error)
        default:
            self = .unavailable(error)
        }
    }
}

protocol LiveNotificationTransport: Sendable {
    /// Returns the uid of the account DashX registered it for.
    func registerPushToStartToken(_ registration: PushToStartRegistration) async throws -> String?
    /// Returns the run DashX joined the activity to.
    func upsertSubscription(_ upsert: LiveNotificationSubscriptionUpsert) async throws -> String?
    func trackEvent(_ event: LiveNotificationDeviceEvent) async throws
}

/// The identity session a launch's scan of the cards on screen began in, whose user they belong to.
struct LiveNotificationScanSession: Equatable, Sendable {
    let sessionGeneration: Int
    let identified: Bool
}

struct LiveNotificationStart: Sendable {
    let id: String
    let notificationKey: String
    let notificationType: String
    let phase: LiveNotificationPhase
    let updateToken: String?
    let attributes: Data?
    let state: Data?
    /// Set for a card found on screen at launch, rather than one started while the app ran.
    var scanSession: LiveNotificationScanSession? = nil

    /// The DashX run that started the activity, which DashX names in the attributes of every
    /// activity it starts. The app's attributes type carries it only if it declares the key.
    var liveNotificationId: String? {
        guard let attributes,
              let object = try? JSONSerialization.jsonObject(with: attributes) as? [String: Any] else { return nil }
        return object["liveNotificationId"] as? String
    }
}

/// Reports this device's Live Notification tokens and card events to DashX for the current identity.
/// Everything waits for `configure` and an identified user; switching users or `reset()` drops what the previous
/// one tracked, and push-to-start tokens are registered again for the next.
actor LiveNotificationRegistry {
    private struct TrackedActivity {
        let notificationKey: String
        /// Reported with the card, which may arrive after a later run of the key started. For an
        /// activity the app started, the run DashX recorded it as once it joins.
        var liveNotificationId: String?
        let notificationType: String
        let sessionGeneration: Int
        let attributes: Data?
        let state: Data?
        let stopObserving: @Sendable () -> Void
        /// Ends the activity on the device, for a user who signed out of it.
        let end: @Sendable () -> Void
        var phase: LiveNotificationPhase
        var updateToken: String?
        /// Set once no token came: the activity may be on a broadcast channel, which has none.
        var joinsWithoutToken = false
        /// The token and account of the last join DashX answered.
        var joined: Joined?
    }

    private struct Joined: Equatable {
        let updateToken: String?
        let accountUid: String?
    }

    private struct Registered: Equatable {
        let token: String
        let accountUid: String?
        let sessionGeneration: Int
    }

    private struct PendingEvent {
        let activityId: String
        let notificationKey: String
        var liveNotificationId: String?
        let kind: LiveNotificationDeviceEventKind
        let sessionGeneration: Int
    }

    private let transport: LiveNotificationTransport
    private let retirementStore: LiveNotificationRetirementStore
    private let currentIdentity: @Sendable () -> LiveNotificationIdentity
    private let resolveDevice: @Sendable () -> LiveNotificationDevice?
    private let retryDelay: TimeInterval
    private static let maxRetryDoublings = 5

    private var device: LiveNotificationDevice?
    private var retryAttempt = 0

    private var pushToStartTokens: [String: String] = [:]
    private var registered: [String: Registered] = [:]
    private var activities: [String: TrackedActivity] = [:]
    private var pendingEvents: [PendingEvent] = []
    /// Uids of accounts the device signed out of, whose tokens DashX is still to retire.
    private var retirements: [String]
    /// Whether the current session has a user, whose cards the device ends when they sign out.
    private var sessionIdentified = false
    /// The session's account, which an identity token alone names only once DashX answers.
    private var sessionAccountUid: String?
    private var sessionGeneration: Int?
    private var isSending = false
    private var sendAgain = false
    private var retry: Task<Void, Never>?

    /// - Parameter resolveDevice: Asked until it answers: the device identifier is unavailable
    ///   after a restart until the first unlock.
    init(
        transport: LiveNotificationTransport,
        resolveDevice: @escaping @Sendable () -> LiveNotificationDevice?,
        retryDelay: TimeInterval = 30,
        retirementStore: LiveNotificationRetirementStore = UserDefaultsLiveNotificationRetirements(),
        currentIdentity: @escaping @Sendable () -> LiveNotificationIdentity
    ) {
        self.transport = transport
        self.retirementStore = retirementStore
        self.retirements = retirementStore.load()
        self.resolveDevice = resolveDevice
        self.retryDelay = retryDelay
        self.currentIdentity = currentIdentity
    }

    func pushToStartTokenChanged(notificationType: String, token: String) async {
        pushToStartTokens[notificationType] = token
        await send()
    }

    /// False when the activity is already tracked or no longer running, so the caller does not
    /// observe it.
    func activityStarted(
        _ start: LiveNotificationStart,
        stopObserving: @escaping @Sendable () -> Void,
        end: @escaping @Sendable () -> Void = {}
    ) async -> Bool {
        guard activities[start.id] == nil, start.phase == .active || start.phase == .stale else {
            return false
        }
        let identity = identityChecked()
        // Found on screen at launch, its user has signed out or switched since the scan began.
        if let scan = start.scanSession, scan.identified, scan.sessionGeneration != identity.sessionGeneration {
            end()
            return false
        }
        activities[start.id] = TrackedActivity(
            notificationKey: start.notificationKey,
            liveNotificationId: start.liveNotificationId,
            notificationType: start.notificationType,
            sessionGeneration: identity.sessionGeneration,
            attributes: start.attributes,
            state: start.state,
            stopObserving: stopObserving,
            end: end,
            phase: start.phase,
            updateToken: start.updateToken
        )
        await send()
        return true
    }

    func updateTokenChanged(activityId: String, token: String) async {
        guard activities[activityId]?.updateToken != token else { return }
        activities[activityId]?.updateToken = token
        await send()
    }

    func noUpdateTokenArrived(activityId: String) async {
        guard let activity = activities[activityId], activity.updateToken == nil else { return }
        activities[activityId]?.joinsWithoutToken = true
        await send()
    }

    func phaseChanged(activityId: String, to phase: LiveNotificationPhase) async {
        guard let activity = activities[activityId], activity.phase != phase else { return }
        switch phase {
        case .active:
            activities[activityId]?.phase = phase
        case .stale:
            activities[activityId]?.phase = phase
            queueEvent(.stale, for: activity, activityId: activityId)
        case .dismissed:
            queueEvent(.dismissed, for: activity, activityId: activityId)
            forget(activityId)
        case .ended:
            // Forgotten here, so removing the ended card later reports no dismissal.
            forget(activityId)
        }
        await send()
    }

    func identityChanged() async {
        _ = identityChecked()
        await send()
    }

    /// The current identity, after dropping what an earlier session tracked.
    private func identityChecked() -> LiveNotificationIdentity {
        let identity = currentIdentity()
        if let sessionGeneration, sessionGeneration != identity.sessionGeneration {
            // The previous user's cards would otherwise keep showing, a channel's updates included.
            let endCards = sessionIdentified
            for (id, activity) in activities where activity.sessionGeneration != identity.sessionGeneration {
                if endCards { activity.end() }
                forget(id)
            }
            pendingEvents.removeAll { $0.sessionGeneration != identity.sessionGeneration }
            for (notificationType, previous) in registered where previous.sessionGeneration != identity.sessionGeneration {
                registered.removeValue(forKey: notificationType)
            }
            // Signing out reaches DashX through no push contact when the app has none, so the
            // previous account is retired here: over direct APNs its tokens start activities alone.
            // A user signing in instead registers the token, which retires other accounts' on the device.
            let signedOut = identity.accountUid == nil && !identity.hasIdentityToken
            // `reset()` may have queued one in the store since this registry loaded it.
            for accountUid in retirementStore.load() where !retirements.contains(accountUid) {
                retirements.append(accountUid)
            }
            if signedOut, endCards, let accountUid = sessionAccountUid, !retirements.contains(accountUid) {
                retirements.append(accountUid)
            }
            if let accountUid = identity.accountUid { retirements.removeAll { $0 == accountUid } }
            retirementStore.save(retirements)
            retirementStore.saveOwner(nil)
        }
        let sameSession = sessionGeneration == identity.sessionGeneration
        // A launch continuing a session identified by an identity token alone takes the account
        // DashX named for it before.
        let carriedOver = sessionGeneration == nil && identity.hasIdentityToken ? retirementStore.loadOwner() : nil
        sessionAccountUid = identity.accountUid ?? (sameSession ? sessionAccountUid : carriedOver)
        sessionGeneration = identity.sessionGeneration
        sessionIdentified = identity.accountUid != nil || identity.hasIdentityToken
        return identity
    }

    private func queueEvent(_ kind: LiveNotificationDeviceEventKind, for activity: TrackedActivity, activityId: String) {
        pendingEvents.append(PendingEvent(
            activityId: activityId,
            notificationKey: activity.notificationKey,
            liveNotificationId: activity.liveNotificationId,
            kind: kind,
            sessionGeneration: activity.sessionGeneration
        ))
    }

    private func forget(_ activityId: String) {
        activities.removeValue(forKey: activityId)?.stopObserving()
    }

    /// Single-flight: a change that lands while a pass awaits DashX runs another pass after it.
    private func send() async {
        guard !isSending else {
            sendAgain = true
            return
        }
        isSending = true
        repeat {
            sendAgain = false
            await sendPending()
        } while sendAgain
        isSending = false
    }

    private func sendPending() async {
        let identity = identityChecked()
        guard identity.isConfigured, identity.canRegister || !retirements.isEmpty else { return }
        if device == nil { device = resolveDevice() }
        guard let device else {
            DashXLog.d(tag: "LiveNotifications", "No device identifier yet; Live Notification registration will retry")
            scheduleRetry()
            return
        }
        var needsRetry = false

        for accountUid in retirements {
            let registration = PushToStartRegistration(
                accountUid: accountUid,
                device: device,
                notificationType: nil,
                token: nil
            )
            switch await outcome(of: { try await self.transport.registerPushToStartToken(registration) }) {
            case .sent, .rejected:
                retirements.removeAll { $0 == accountUid }
                retirementStore.save(retirements)
            case .unavailable:
                needsRetry = true
            }
        }
        guard identity.canRegister else {
            finishPass(needsRetry: needsRetry)
            return
        }

        for (notificationType, token) in pushToStartTokens.sorted(by: { $0.key < $1.key }) {
            let wanted = Registered(token: token, accountUid: identity.accountUid, sessionGeneration: identity.sessionGeneration)
            guard registered[notificationType] != wanted else { continue }
            let registration = PushToStartRegistration(
                accountUid: identity.accountUid,
                device: device,
                notificationType: notificationType,
                token: token
            )
            var registeredFor: String?
            switch await outcome(of: { registeredFor = try await self.transport.registerPushToStartToken(registration) }) {
            case .sent:
                registered[notificationType] = wanted
                // An identity token alone names no uid, which signing out needs to retire the account.
                if identity.accountUid == nil, let registeredFor, sessionAccountUid != registeredFor {
                    sessionAccountUid = registeredFor
                    retirementStore.saveOwner(registeredFor)
                }
            case .rejected: registered[notificationType] = wanted
            case .unavailable: needsRetry = true
            }
        }

        for (id, activity) in activities.sorted(by: { $0.key < $1.key }) {
            guard activity.sessionGeneration == identity.sessionGeneration,
                  activity.updateToken != nil || activity.joinsWithoutToken else { continue }
            let wanted = Joined(updateToken: activity.updateToken, accountUid: identity.accountUid)
            guard activity.joined != wanted else { continue }
            let upsert = LiveNotificationSubscriptionUpsert(
                accountUid: identity.accountUid,
                device: device,
                notificationKey: activity.notificationKey,
                liveNotificationId: activity.liveNotificationId,
                notificationType: activity.notificationType,
                updateToken: activity.updateToken,
                attributes: activity.attributes,
                state: activity.state
            )
            var joinedRun: String?
            switch await outcome(of: { joinedRun = try await self.transport.upsertSubscription(upsert) }) {
            case .sent:
                activities[id]?.joined = wanted
                if activities[id]?.liveNotificationId == nil { activities[id]?.liveNotificationId = joinedRun }
                // A card dismissed while its join was in flight is reported with the run the join names.
                for index in pendingEvents.indices
                where pendingEvents[index].activityId == id && pendingEvents[index].liveNotificationId == nil {
                    pendingEvents[index].liveNotificationId = joinedRun
                }
            case .rejected: activities[id]?.joined = wanted
            case .unavailable: needsRetry = true
            }
        }

        let events = pendingEvents
        pendingEvents.removeAll()
        for event in events where event.sessionGeneration == identity.sessionGeneration {
            // A card DashX never named a run for has no subscription to reach, and a report by key
            // alone would reach whatever run the key has now.
            guard event.liveNotificationId != nil else { continue }
            let deviceEvent = LiveNotificationDeviceEvent(
                accountUid: identity.accountUid,
                device: device,
                notificationKey: event.notificationKey,
                liveNotificationId: event.liveNotificationId,
                kind: event.kind
            )
            if case .unavailable = await outcome(of: { try await self.transport.trackEvent(deviceEvent) }) {
                pendingEvents.append(event)
                needsRetry = true
            }
        }

        finishPass(needsRetry: needsRetry)
    }

    private func finishPass(needsRetry: Bool) {
        if needsRetry {
            scheduleRetry()
        } else {
            retryAttempt = 0
        }
    }

    private enum Outcome {
        case sent
        case rejected
        case unavailable
    }

    private func outcome(of operation: () async throws -> Void) async -> Outcome {
        do {
            try await operation()
            return .sent
        } catch LiveNotificationSendError.rejected(let error) {
            DashXLog.e(tag: "LiveNotifications", "DashX refused a Live Notification registration: \(error)")
            return .rejected
        } catch {
            DashXLog.d(tag: "LiveNotifications", "Live Notification registration not sent, will retry: \(error)")
            return .unavailable
        }
    }

    /// Backs off, doubling up to 32 times `retryDelay`, until a pass sends everything.
    private func scheduleRetry() {
        guard retry == nil else { return }
        let factor = Double(1 << min(retryAttempt, Self.maxRetryDoublings))
        retryAttempt += 1
        let delay = UInt64(retryDelay * factor * 1_000_000_000)
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            await self?.retryFired()
        }
    }

    private func retryFired() async {
        retry = nil
        await send()
    }
}
