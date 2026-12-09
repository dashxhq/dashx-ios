import Foundation

/// Who Live Activity tokens are registered for. DashX accepts them only once the SDK is configured,
/// and only for an identified user: a uid, or an identity token that names one.
struct LiveActivityIdentity: Equatable, Sendable {
    let accountUid: String?
    let hasIdentityToken: Bool
    let sessionGeneration: Int
    var isConfigured = true

    var canRegister: Bool { isConfigured && (accountUid != nil || hasIdentityToken) }
}

struct LiveActivityDevice: Equatable, Sendable {
    let deviceUid: String
    let appIdentifier: String
    let osVersion: String
    let sdkVersion: String
}

enum LiveActivityPhase: Sendable {
    case active
    case stale
    case ended
    case dismissed
}

enum LiveActivityDeviceEventKind: Sendable {
    case dismissed
    case stale
}

struct PushToStartRegistration: Equatable, Sendable {
    let accountUid: String?
    let device: LiveActivityDevice
    let activityType: String
    let token: String
}

struct LiveActivitySubscriptionUpsert: Equatable, Sendable {
    let accountUid: String?
    let device: LiveActivityDevice
    let activityKey: String
    let activityType: String
    let updateToken: String?
    /// JSON objects, for a run this device starts: DashX records it with them.
    let attributes: Data?
    let state: Data?
}

struct LiveActivityDeviceEvent: Equatable, Sendable {
    let accountUid: String?
    let device: LiveActivityDevice
    let activityKey: String
    let kind: LiveActivityDeviceEventKind
}

enum LiveActivitySendError: Error {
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

protocol LiveActivityTransport: Sendable {
    func registerPushToStartToken(_ registration: PushToStartRegistration) async throws
    func upsertSubscription(_ upsert: LiveActivitySubscriptionUpsert) async throws
    func trackEvent(_ event: LiveActivityDeviceEvent) async throws
}

struct LiveActivityStart: Sendable {
    let id: String
    let activityKey: String
    let activityType: String
    let phase: LiveActivityPhase
    let updateToken: String?
    let attributes: Data?
    let state: Data?
}

/// Reports this device's Live Activity tokens and card events to DashX for the current identity.
/// Everything waits for `configure` and an identified user; switching users or `reset()` drops what the previous
/// one tracked, and push-to-start tokens are registered again for the next.
actor LiveActivityRegistry {
    private struct TrackedActivity {
        let activityKey: String
        let activityType: String
        let sessionGeneration: Int
        let attributes: Data?
        let state: Data?
        let stopObserving: @Sendable () -> Void
        var phase: LiveActivityPhase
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
        let activityKey: String
        let kind: LiveActivityDeviceEventKind
        let sessionGeneration: Int
    }

    private let transport: LiveActivityTransport
    private let currentIdentity: @Sendable () -> LiveActivityIdentity
    private let resolveDevice: @Sendable () -> LiveActivityDevice?
    private let retryDelay: TimeInterval
    private static let maxRetryDoublings = 5

    private var device: LiveActivityDevice?
    private var retryAttempt = 0

    private var pushToStartTokens: [String: String] = [:]
    private var registered: [String: Registered] = [:]
    private var activities: [String: TrackedActivity] = [:]
    private var pendingEvents: [PendingEvent] = []
    private var sessionGeneration: Int?
    private var isSending = false
    private var sendAgain = false
    private var retry: Task<Void, Never>?

    /// - Parameter resolveDevice: Asked until it answers: the device identifier is unavailable
    ///   after a restart until the first unlock.
    init(
        transport: LiveActivityTransport,
        resolveDevice: @escaping @Sendable () -> LiveActivityDevice?,
        retryDelay: TimeInterval = 30,
        currentIdentity: @escaping @Sendable () -> LiveActivityIdentity
    ) {
        self.transport = transport
        self.resolveDevice = resolveDevice
        self.retryDelay = retryDelay
        self.currentIdentity = currentIdentity
    }

    func pushToStartTokenChanged(activityType: String, token: String) async {
        pushToStartTokens[activityType] = token
        await send()
    }

    /// False when the activity is already tracked or no longer running, so the caller does not
    /// observe it.
    func activityStarted(_ start: LiveActivityStart, stopObserving: @escaping @Sendable () -> Void) async -> Bool {
        guard activities[start.id] == nil, start.phase == .active || start.phase == .stale else {
            return false
        }
        let identity = identityChecked()
        activities[start.id] = TrackedActivity(
            activityKey: start.activityKey,
            activityType: start.activityType,
            sessionGeneration: identity.sessionGeneration,
            attributes: start.attributes,
            state: start.state,
            stopObserving: stopObserving,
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

    func phaseChanged(activityId: String, to phase: LiveActivityPhase) async {
        guard let activity = activities[activityId], activity.phase != phase else { return }
        switch phase {
        case .active:
            activities[activityId]?.phase = phase
        case .stale:
            activities[activityId]?.phase = phase
            queueEvent(.stale, for: activity)
        case .dismissed:
            queueEvent(.dismissed, for: activity)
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
    private func identityChecked() -> LiveActivityIdentity {
        let identity = currentIdentity()
        if let sessionGeneration, sessionGeneration != identity.sessionGeneration {
            for (id, activity) in activities where activity.sessionGeneration != identity.sessionGeneration {
                forget(id)
            }
            pendingEvents.removeAll { $0.sessionGeneration != identity.sessionGeneration }
        }
        sessionGeneration = identity.sessionGeneration
        return identity
    }

    private func queueEvent(_ kind: LiveActivityDeviceEventKind, for activity: TrackedActivity) {
        pendingEvents.append(PendingEvent(
            activityKey: activity.activityKey,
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
        guard identity.canRegister else { return }
        if device == nil { device = resolveDevice() }
        guard let device else {
            DashXLog.d(tag: "LiveActivities", "No device identifier yet; Live Activity registration will retry")
            scheduleRetry()
            return
        }
        var needsRetry = false

        for (activityType, token) in pushToStartTokens.sorted(by: { $0.key < $1.key }) {
            let wanted = Registered(token: token, accountUid: identity.accountUid, sessionGeneration: identity.sessionGeneration)
            guard registered[activityType] != wanted else { continue }
            let registration = PushToStartRegistration(
                accountUid: identity.accountUid,
                device: device,
                activityType: activityType,
                token: token
            )
            switch await outcome(of: { try await self.transport.registerPushToStartToken(registration) }) {
            case .sent, .rejected: registered[activityType] = wanted
            case .unavailable: needsRetry = true
            }
        }

        for (id, activity) in activities.sorted(by: { $0.key < $1.key }) {
            guard activity.sessionGeneration == identity.sessionGeneration,
                  activity.updateToken != nil || activity.joinsWithoutToken else { continue }
            let wanted = Joined(updateToken: activity.updateToken, accountUid: identity.accountUid)
            guard activity.joined != wanted else { continue }
            let upsert = LiveActivitySubscriptionUpsert(
                accountUid: identity.accountUid,
                device: device,
                activityKey: activity.activityKey,
                activityType: activity.activityType,
                updateToken: activity.updateToken,
                attributes: activity.attributes,
                state: activity.state
            )
            switch await outcome(of: { try await self.transport.upsertSubscription(upsert) }) {
            case .sent, .rejected: activities[id]?.joined = wanted
            case .unavailable: needsRetry = true
            }
        }

        let events = pendingEvents
        pendingEvents.removeAll()
        for event in events where event.sessionGeneration == identity.sessionGeneration {
            let deviceEvent = LiveActivityDeviceEvent(
                accountUid: identity.accountUid,
                device: device,
                activityKey: event.activityKey,
                kind: event.kind
            )
            if case .unavailable = await outcome(of: { try await self.transport.trackEvent(deviceEvent) }) {
                pendingEvents.append(event)
                needsRetry = true
            }
        }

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
        } catch LiveActivitySendError.rejected(let error) {
            DashXLog.e(tag: "LiveActivities", "DashX refused a Live Activity registration: \(error)")
            return .rejected
        } catch {
            DashXLog.d(tag: "LiveActivities", "Live Activity registration not sent, will retry: \(error)")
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
