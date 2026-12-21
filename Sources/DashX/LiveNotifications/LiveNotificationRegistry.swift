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
    /// DashX applies it only when this join creates the run.
    var dismissal = LiveNotificationDismissalSettings()
}

/// DashX's answer to a join.
struct LiveNotificationJoin: Equatable, Sendable {
    let liveNotificationId: String?
    /// This device's subscription to the run is dismissed, by its own dismissal or a hold.
    var dismissed = false
    /// The run's settings.
    var dismissal = LiveNotificationDismissalSettings()
    /// The device's active hold of the key.
    var heldUntil: Date? = nil
}

struct LiveNotificationDismissalCheck: Equatable, Sendable {
    let accountUid: String?
    let device: LiveNotificationDevice
    let notificationKeys: [String]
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
    func upsertSubscription(_ upsert: LiveNotificationSubscriptionUpsert) async throws -> LiveNotificationJoin?
    func trackEvent(_ event: LiveNotificationDeviceEvent) async throws
    /// Returns the device's active holds, by key, among the keys asked for.
    func checkDismissals(_ check: LiveNotificationDismissalCheck) async throws -> [String: Date]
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
    var dismissal = LiveNotificationDismissalSettings()
    /// Set when the app chose `dismissal` for this activity, over its type's.
    var choosesDismissal = false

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
        /// Sent with the join, for a run the join creates.
        var dismissalRequest: LiveNotificationDismissalSettings
        /// The run's, once DashX answers a join.
        var runDismissal: LiveNotificationDismissalSettings?
        /// ActivityKit reports a card the app ends at once as dismissed, just as one the user swipes away.
        var endedByApp = false
    }

    /// A dismissal of a card whose run's scope DashX had yet to answer.
    private struct UndecidedDismissal {
        let notificationKey: String
        var liveNotificationId: String?
        let sessionGeneration: Int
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
    private let dismissalStore: LiveNotificationDismissalStore
    private let currentIdentity: @Sendable () -> LiveNotificationIdentity
    private let resolveDevice: @Sendable () -> LiveNotificationDevice?
    private let retryDelay: TimeInterval
    private static let maxRetryDoublings = 5
    private static let maxCheckedKeys = 100

    private var device: LiveNotificationDevice?
    private var retryAttempt = 0

    private var pushToStartTokens: [String: String] = [:]
    private var registered: [String: Registered] = [:]
    private var activities: [String: TrackedActivity] = [:]
    private var pendingEvents: [PendingEvent] = []
    /// Events a pass is sending, still unreported until it ends.
    private var eventsInFlight: [PendingEvent] = []
    /// By activity id.
    private var undecidedDismissals: [String: UndecidedDismissal] = [:]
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
    private var isSyncing = false
    private var syncAgain = false

    /// - Parameter resolveDevice: Asked until it answers: the device identifier is unavailable
    ///   after a restart until the first unlock.
    init(
        transport: LiveNotificationTransport,
        resolveDevice: @escaping @Sendable () -> LiveNotificationDevice?,
        retryDelay: TimeInterval = 30,
        retirementStore: LiveNotificationRetirementStore = UserDefaultsLiveNotificationRetirements(),
        dismissalStore: LiveNotificationDismissalStore = LiveNotificationRuntime.dismissalStore,
        currentIdentity: @escaping @Sendable () -> LiveNotificationIdentity
    ) {
        self.transport = transport
        self.retirementStore = retirementStore
        self.dismissalStore = dismissalStore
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
        if activities[start.id] != nil {
            // The type's observer and the app's own `track` both report an activity the app starts.
            if start.choosesDismissal, activities[start.id]?.joined == nil {
                activities[start.id]?.dismissalRequest = start.dismissal
            }
            return false
        }
        guard start.phase == .active || start.phase == .stale else { return false }
        let identity = identityChecked()
        // Found on screen at launch, its user has signed out or switched since the scan began.
        if let scan = start.scanSession, scan.identified, scan.sessionGeneration != identity.sessionGeneration {
            end()
            return false
        }
        if let hold = dismissalStore.activeHold(for: start.notificationKey) {
            let run = start.liveNotificationId
            // Another run DashX started means it released the hold, unless it has yet to hear of the dismissal.
            guard let run, run != hold.liveNotificationId, !hasUnreportedDismissal(of: start.notificationKey) else {
                DashXLog.d(tag: "LiveNotifications", "\(start.notificationKey) is dismissed on this device; ending its activity")
                end()
                return false
            }
            dismissalStore.releaseHold(for: start.notificationKey)
        }
        dismissalStore.activityStarted(notificationKey: start.notificationKey)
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
            updateToken: start.updateToken,
            dismissalRequest: start.dismissal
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
        case .dismissed where activity.endedByApp:
            forget(activityId)
        case .dismissed:
            queueEvent(.dismissed, for: activity, activityId: activityId)
            userDismissed(activity, activityId: activityId)
            forget(activityId)
        case .ended:
            // Forgotten here, so removing the ended card later reports no dismissal.
            forget(activityId)
        }
        await send()
    }

    func appWillEnd(activityId: String) {
        activities[activityId]?.endedByApp = true
    }

    func identityChanged() async {
        _ = identityChecked()
        await send()
        await syncDismissals()
    }

    func appBecameActive() async {
        await send()
        await syncDismissals()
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
            undecidedDismissals = undecidedDismissals.filter { $0.value.sessionGeneration == identity.sessionGeneration }
            // Holds are the account's on this device.
            if endCards { dismissalStore.clear() }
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

    private func userDismissed(_ activity: TrackedActivity, activityId: String) {
        dismissalStore.recordDismissal(
            DashXLiveNotificationDismissal(notificationKey: activity.notificationKey, liveNotificationId: activity.liveNotificationId),
            byUser: true
        )
        guard let run = activity.runDismissal else {
            // With no run named and no join that may name one, DashX has no subscription to hold.
            guard activity.liveNotificationId != nil || activity.updateToken != nil || activity.joinsWithoutToken else { return }
            undecidedDismissals[activityId] = UndecidedDismissal(
                notificationKey: activity.notificationKey,
                liveNotificationId: activity.liveNotificationId,
                sessionGeneration: activity.sessionGeneration
            )
            return
        }
        if run.scope == .key {
            hold(activity.notificationKey, run: activity.liveNotificationId, holdSeconds: run.holdSeconds)
        }
    }

    private func hold(_ notificationKey: String, run: String?, holdSeconds: Int? = nil, until heldUntil: Date? = nil) {
        let seconds = holdSeconds ?? LiveNotificationDismissalSettings.maxHoldSeconds
        dismissalStore.setHold(
            LiveNotificationHold(
                liveNotificationId: run,
                heldUntil: heldUntil ?? dismissalStore.now().addingTimeInterval(TimeInterval(seconds))
            ),
            for: notificationKey
        )
    }

    private func hasUnreportedDismissal(of notificationKey: String) -> Bool {
        (pendingEvents + eventsInFlight).contains { $0.kind == .dismissed && $0.notificationKey == notificationKey }
    }

    private func joinAnswered(_ join: LiveNotificationJoin, activityId: String) {
        if let undecided = undecidedDismissals.removeValue(forKey: activityId) {
            if join.dismissal.scope == .key {
                hold(
                    undecided.notificationKey,
                    run: undecided.liveNotificationId ?? join.liveNotificationId,
                    holdSeconds: join.dismissal.holdSeconds
                )
            }
            return
        }
        guard let activity = activities[activityId] else { return }
        activities[activityId]?.runDismissal = join.dismissal
        guard join.dismissed else { return }
        DashXLog.d(tag: "LiveNotifications", "\(activity.notificationKey) is dismissed on this device; ending its activity")
        if let heldUntil = join.heldUntil {
            hold(activity.notificationKey, run: activity.liveNotificationId, until: heldUntil)
        } else {
            dismissalStore.recordDismissal(
                DashXLiveNotificationDismissal(notificationKey: activity.notificationKey, liveNotificationId: activity.liveNotificationId),
                byUser: false
            )
        }
        forget(activityId)
        activity.end()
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
                state: activity.state,
                dismissal: activity.dismissalRequest
            )
            var join: LiveNotificationJoin?
            switch await outcome(of: { join = try await self.transport.upsertSubscription(upsert) }) {
            case .sent:
                let joinedRun = join?.liveNotificationId
                activities[id]?.joined = wanted
                if activities[id]?.liveNotificationId == nil { activities[id]?.liveNotificationId = joinedRun }
                if undecidedDismissals[id]?.liveNotificationId == nil { undecidedDismissals[id]?.liveNotificationId = joinedRun }
                // A card dismissed while its join was in flight is reported with the run the join names.
                for index in pendingEvents.indices
                where pendingEvents[index].activityId == id && pendingEvents[index].liveNotificationId == nil {
                    pendingEvents[index].liveNotificationId = joinedRun
                }
                if let join { joinAnswered(join, activityId: id) }
            case .rejected: activities[id]?.joined = wanted
            case .unavailable: needsRetry = true
            }
        }

        let events = pendingEvents
        pendingEvents.removeAll()
        eventsInFlight = events
        defer { eventsInFlight.removeAll() }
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

    /// Single-flight, like `send`. A failure is silent: the next activation or identity change checks again.
    private func syncDismissals() async {
        guard !isSyncing else {
            syncAgain = true
            return
        }
        isSyncing = true
        repeat {
            syncAgain = false
            await syncDismissalsPass()
        } while syncAgain
        isSyncing = false
    }

    /// Drops the holds DashX has released, and learns the scope of dismissals reported before a join answered.
    private func syncDismissalsPass() async {
        let identity = identityChecked()
        guard identity.canRegister else { return }
        let holds = dismissalStore.activeHolds()
        let undecided = undecidedDismissals.filter {
            $0.value.sessionGeneration == identity.sessionGeneration && $0.value.liveNotificationId != nil
        }
        let keys = Set(holds.keys).union(undecided.values.map(\.notificationKey)).sorted()
        guard !keys.isEmpty else { return }
        if device == nil { device = resolveDevice() }
        guard let device else { return }

        var answered: [String: Date] = [:]
        for start in stride(from: 0, to: keys.count, by: Self.maxCheckedKeys) {
            let check = LiveNotificationDismissalCheck(
                accountUid: identity.accountUid,
                device: device,
                notificationKeys: Array(keys[start..<min(start + Self.maxCheckedKeys, keys.count)])
            )
            do {
                answered.merge(try await transport.checkDismissals(check)) { $1 }
            } catch {
                DashXLog.d(tag: "LiveNotifications", "Live Notification dismissals not checked, will check again: \(error)")
                return
            }
        }
        guard identityChecked().sessionGeneration == identity.sessionGeneration else { return }

        let current = dismissalStore.activeHolds()
        for (key, hold) in holds where current[key] == hold {
            if let heldUntil = answered[key] {
                self.hold(key, run: hold.liveNotificationId, until: heldUntil)
            } else if !hasUnreportedDismissal(of: key) {
                dismissalStore.releaseHold(for: key)
            }
        }
        for (activityId, dismissal) in undecided where undecidedDismissals[activityId] != nil {
            if let heldUntil = answered[dismissal.notificationKey] {
                undecidedDismissals.removeValue(forKey: activityId)
                hold(dismissal.notificationKey, run: dismissal.liveNotificationId, until: heldUntil)
            } else if !hasUnreportedDismissal(of: dismissal.notificationKey) {
                undecidedDismissals.removeValue(forKey: activityId)
            }
        }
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
