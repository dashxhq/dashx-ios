import Foundation
import UIKit
#if canImport(ActivityKit)
import ActivityKit

/// Connects the app's Live Notifications to DashX, which starts, updates and ends them by push.
///
/// Register each `ActivityAttributes` type once at launch. Tokens are reported once the SDK is
/// configured, for the identified user (`setIdentity`), and held until then.
@available(iOS 16.1, *)
public enum DashXLiveNotifications {
    /// Observes every activity of `type`, whether the app or a DashX push started it, and on
    /// iOS 17.2+ lets DashX start one remotely.
    ///
    /// - Parameters:
    ///   - notificationType: The name DashX starts activities of this type with; push-to-start
    ///     requires the Swift type name, the default.
    ///   - notificationKey: Where the attributes hold the key the activity is addressed by. DashX
    ///     sends it as `notificationKey` in the attributes of every activity it starts, beside
    ///     `liveNotificationId`, its run: declare `liveNotificationId: String?` in the attributes so a
    ///     token or dismissal reported after a later run of the key started reaches the right one.
    ///   - dismissalScope: For a run DashX creates when an activity the app started joins:
    ///     `.key` keeps every run of the key off this device once the user dismisses one.
    ///   - dismissalHoldSeconds: How long a `.key` dismissal lasts, from 1 second to 30 days;
    ///     30 days when nil.
    public static func register<Attributes: ActivityAttributes>(
        _ type: Attributes.Type,
        notificationType: String = String(describing: Attributes.self),
        notificationKey: KeyPath<Attributes, String>,
        dismissalScope: DashXLiveNotificationDismissalScope = .run,
        dismissalHoldSeconds: Int? = nil
    ) {
        guard LiveNotificationRuntime.claim(notificationType: notificationType) else {
            DashXLog.d(tag: "LiveNotifications", "\(notificationType) is already registered")
            return
        }
        let registry = LiveNotificationRuntime.registry
        let dismissal = LiveNotificationDismissalSettings(scope: dismissalScope, holdSeconds: dismissalHoldSeconds)

        Task {
            // Noted before the sign-out record is read, so a sign-out on either side of the scan's
            // start ends the cards it finds: one before, through the record; one after, through
            // the session they carry.
            let scanSession = LiveNotificationRuntime.currentScanSession()
            let endsExisting = await LiveNotificationRuntime.beginStartupScan(notificationType: notificationType)
            for activity in Activity<Attributes>.activities {
                // Still on screen from before a sign-out the registry was not running to see.
                if endsExisting {
                    await endImmediately(activity)
                    continue
                }
                track(
                    notificationKey: activity.attributes[keyPath: notificationKey],
                    activity: activity,
                    notificationType: notificationType,
                    dismissal: dismissal,
                    choosesDismissal: false,
                    scanSession: scanSession
                )
            }
            for await activity in Activity<Attributes>.activityUpdates {
                track(
                    notificationKey: activity.attributes[keyPath: notificationKey],
                    activity: activity,
                    notificationType: notificationType,
                    dismissal: dismissal,
                    choosesDismissal: false,
                    scanSession: nil
                )
            }
        }

        if #available(iOS 17.2, *) {
            Task {
                for await token in Activity<Attributes>.pushToStartTokenUpdates {
                    await registry.pushToStartTokenChanged(notificationType: notificationType, token: token.hexEncoded)
                }
            }
        }
    }

    /// Reports one activity to DashX, for apps whose attributes do not hold its key. An activity
    /// this device started is recorded in DashX with its attributes and state, so the server can
    /// update and end it. The dismissal settings apply to it over those of its type's
    /// `register(_:notificationType:notificationKey:dismissalScope:dismissalHoldSeconds:)`.
    ///
    /// An activity of a key the user dismissed with `.key` scope is ended at once: check
    /// `isHeld(notificationKey:)` before requesting one.
    public static func track<Attributes: ActivityAttributes>(
        notificationKey: String,
        activity: Activity<Attributes>,
        notificationType: String = String(describing: Attributes.self),
        dismissalScope: DashXLiveNotificationDismissalScope = .run,
        dismissalHoldSeconds: Int? = nil
    ) {
        track(
            notificationKey: notificationKey,
            activity: activity,
            notificationType: notificationType,
            dismissal: LiveNotificationDismissalSettings(scope: dismissalScope, holdSeconds: dismissalHoldSeconds),
            choosesDismissal: true,
            scanSession: nil
        )
    }

    /// Whether a `.key` dismissal holds the key on this device, so the app should not start an
    /// activity for it: the SDK ends one that starts anyway.
    public static func isHeld(notificationKey: String) -> Bool {
        LiveNotificationRuntime.dismissalStore.activeHold(for: notificationKey) != nil
    }

    /// Whether the user dismissed the key's Live Notification on this device: while a `.key`
    /// dismissal holds, or when the key's latest activity was dismissed and none has started since.
    public static func isDismissed(notificationKey: String) -> Bool {
        LiveNotificationRuntime.dismissalStore.isDismissed(notificationKey)
    }

    /// Ends an activity from the app. End activities here rather than with `Activity.end`:
    /// ActivityKit reports a card ended with `.immediate` exactly as one the user swiped away, and
    /// only an end through DashX is not reported, and held, as the user's dismissal.
    public static func end<Attributes: ActivityAttributes>(
        _ activity: Activity<Attributes>,
        state: Attributes.ContentState? = nil,
        dismissalPolicy: ActivityUIDismissalPolicy = .default
    ) async {
        await LiveNotificationRuntime.registry.appWillEnd(activityId: activity.id)
        if #available(iOS 16.2, *) {
            await activity.end(state.map { ActivityContent(state: $0, staleDate: nil) }, dismissalPolicy: dismissalPolicy)
        } else {
            await activity.end(using: state, dismissalPolicy: dismissalPolicy)
        }
    }

    /// Yields each card the user dismisses on this device, to every subscriber.
    public static func dismissals() -> AsyncStream<DashXLiveNotificationDismissal> {
        LiveNotificationRuntime.dismissalStore.dismissals()
    }

    static func track<Attributes: ActivityAttributes>(
        notificationKey: String,
        activity: Activity<Attributes>,
        notificationType: String,
        dismissal: LiveNotificationDismissalSettings,
        choosesDismissal: Bool,
        scanSession: LiveNotificationScanSession?
    ) {
        let registry = LiveNotificationRuntime.registry
        let encoder = JSONEncoder()
        let start = LiveNotificationStart(
            id: activity.id,
            notificationKey: notificationKey,
            notificationType: notificationType,
            phase: LiveNotificationPhase(activity.activityState),
            updateToken: activity.pushToken?.hexEncoded,
            attributes: try? encoder.encode(activity.attributes),
            state: try? encoder.encode(currentState(of: activity)),
            scanSession: scanSession,
            dismissal: dismissal,
            choosesDismissal: choosesDismissal
        )

        Task {
            let observers = LiveNotificationObservers()
            let end: @Sendable () -> Void = { Task { await endImmediately(activity) } }
            guard await registry.activityStarted(start, stopObserving: observers.cancelAll, end: end) else { return }
            observers.add(Task {
                for await token in activity.pushTokenUpdates {
                    await registry.updateTokenChanged(activityId: start.id, token: token.hexEncoded)
                }
            })
            observers.add(Task {
                for await state in activity.activityStateUpdates {
                    await registry.phaseChanged(activityId: start.id, to: LiveNotificationPhase(state))
                }
            })
            // An activity on a broadcast channel never gets a token; one that has none by now joins
            // without it.
            observers.add(Task {
                try? await Task.sleep(nanoseconds: LiveNotificationRuntime.tokenGraceNanoseconds)
                guard !Task.isCancelled, activity.pushToken == nil else { return }
                await registry.noUpdateTokenArrived(activityId: start.id)
            })
        }
    }

    private static func endImmediately<Attributes>(_ activity: Activity<Attributes>) async {
        await end(activity, dismissalPolicy: .immediate)
    }

    private static func currentState<Attributes>(of activity: Activity<Attributes>) -> Attributes.ContentState {
        if #available(iOS 16.2, *) {
            return activity.content.state
        }
        return activity.contentState
    }
}

@available(iOS 16.1, *)
extension LiveNotificationPhase {
    init(_ state: ActivityState) {
        if #available(iOS 16.2, *), state == .stale {
            self = .stale
            return
        }
        switch state {
        case .active: self = .active
        case .ended: self = .ended
        case .dismissed: self = .dismissed
        default: self = .active
        }
    }
}
#endif

/// Cancels observers added after `cancelAll` too, since the registry may drop an activity before
/// its observers start.
final class LiveNotificationObservers: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Task<Void, Never>] = []
    private var isCancelled = false

    func add(_ task: Task<Void, Never>) {
        lock.lock()
        if isCancelled {
            lock.unlock()
            task.cancel()
            return
        }
        tasks.append(task)
        lock.unlock()
    }

    @Sendable func cancelAll() {
        lock.lock()
        isCancelled = true
        let cancelled = tasks
        tasks.removeAll()
        lock.unlock()
        cancelled.forEach { $0.cancel() }
    }
}

enum LiveNotificationRuntime {
    static let tokenGraceNanoseconds: UInt64 = 10_000_000_000

    private static let lock = NSLock()
    private static var _registry: LiveNotificationRegistry?
    private static var claimedTypes: Set<String> = []
    /// Orders the sign-out record against the scans that read it, with no lock held while writing:
    /// a write posts UserDefaults' change notification synchronously, and an observer that updates
    /// the identity reaches `stateDidChange`, which takes `lock`, or `reset()`, which queues here.
    private static let signOutRecordQueue = DispatchQueue(label: "com.dashx.liveNotifications.signOutRecord")
    /// On `signOutRecordQueue`: types whose scan of the cards on screen has begun this launch,
    /// which then handles a sign-out itself.
    private static var scanStartedTypes: Set<String> = []

    /// Set once the app connects Live Notifications, so a sign-out in a later launch knows to retire them.
    private static let usedKey = "dashx.liveNotifications.used"

    static let dismissalStore = LiveNotificationDismissalStore()

    static var registry: LiveNotificationRegistry {
        lock.lock()
        if let existing = _registry {
            lock.unlock()
            return existing
        }
        let registry = LiveNotificationRegistry(
            transport: ApolloLiveNotificationTransport(),
            resolveDevice: currentDevice,
            dismissalStore: dismissalStore,
            currentIdentity: {
                let account = DashXClient.instance.account
                return LiveNotificationIdentity(
                    accountUid: account.uid,
                    hasIdentityToken: account.identityToken != nil,
                    sessionGeneration: account.sessionGeneration,
                    isConfigured: ConfigInterceptor.shared.publicKey != nil
                )
            }
        )
        _registry = registry
        lock.unlock()
        // Outside `lock`: the write posts UserDefaults' change notification synchronously, and an
        // observer that updates the identity reaches `stateDidChange`, which takes it.
        UserDefaults.standard.set(true, forKey: usedKey)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { _ in
            lock.lock()
            let current = _registry
            lock.unlock()
            guard let current else { return }
            Task { await current.appBecameActive() }
        }
        return registry
    }

    static func claim(notificationType: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimedTypes.insert(notificationType).inserted
    }

    /// From `reset()`, with the identity signing out, before the registry may exist: an app with no
    /// push contact tells DashX of the sign-out only through this retirement, which the identity
    /// change that follows sends.
    static func identitySigningOut(
        accountUid: String?,
        hasIdentityToken: Bool,
        store: LiveNotificationRetirementStore = UserDefaultsLiveNotificationRetirements(),
        liveNotificationsUsed: Bool = UserDefaults.standard.bool(forKey: usedKey),
        registeredTypes: Set<String>? = nil,
        defaults: UserDefaults = .standard,
        dismissals: LiveNotificationDismissalStore = dismissalStore
    ) {
        guard liveNotificationsUsed, accountUid != nil || hasIdentityToken else { return }
        dismissals.clear()
        // A type whose scan has begun ends the cards it finds itself; another type's cards, left on
        // screen by an earlier launch, are ended when its scan begins.
        signOutRecordQueue.async {
            defaults.set(Array(registeredTypes ?? scanStartedTypes), forKey: typesEndedSinceSignOutKey)
        }
        guard let accountUid = accountUid ?? (hasIdentityToken ? store.loadOwner() : nil) else { return }
        var pending = store.load()
        guard !pending.contains(accountUid) else { return }
        pending.append(accountUid)
        store.save(pending)
    }

    /// Starts a type's scan of the cards on screen, returning whether they belong to a user who
    /// signed out since they were last scanned, to be ended rather than tracked. Each type's are
    /// ended once after a sign-out, which sees the scan in the order the two were queued.
    static func beginStartupScan(notificationType: String, defaults: UserDefaults = .standard) async -> Bool {
        await withCheckedContinuation { continuation in
            signOutRecordQueue.async {
                scanStartedTypes.insert(notificationType)
                guard var ended = defaults.stringArray(forKey: typesEndedSinceSignOutKey),
                      !ended.contains(notificationType) else {
                    continuation.resume(returning: false)
                    return
                }
                ended.append(notificationType)
                defaults.set(ended, forKey: typesEndedSinceSignOutKey)
                continuation.resume(returning: true)
            }
        }
    }

    /// Returns once every sign-out record queued before it is written.
    static func signOutRecordWritten() {
        signOutRecordQueue.sync {}
    }

    /// Read outside `lock`: `stateDidChange` takes it with the identity's lock held.
    static func currentScanSession() -> LiveNotificationScanSession {
        let account = DashXClient.instance.account
        return LiveNotificationScanSession(
            sessionGeneration: account.sessionGeneration,
            identified: account.uid != nil || account.identityToken != nil
        )
    }

    private static let typesEndedSinceSignOutKey = "dashx.liveNotifications.typesEndedSinceSignOut"

    /// After `configure` or an identity change. Safe with `stateLock` held: it only schedules the
    /// work, which reads the identity later.
    static func stateDidChange() {
        lock.lock()
        let existing = _registry
        lock.unlock()
        // A retirement left by an earlier launch must reach DashX although nothing else starts the
        // registry, as when the user stays signed out.
        guard let registry = existing ?? (UserDefaultsLiveNotificationRetirements().load().isEmpty ? nil : Self.registry) else {
            return
        }
        Task { await registry.identityChanged() }
    }

    /// Test seam: replaces the registry identity changes reach, returning the one it replaced.
    @discardableResult
    static func _install(_ registry: LiveNotificationRegistry?) -> LiveNotificationRegistry? {
        lock.lock()
        defer { lock.unlock() }
        let previous = _registry
        _registry = registry
        return previous
    }

    @Sendable private static func currentDevice() -> LiveNotificationDevice? {
        guard let deviceUid = UIDevice.current.identifierForVendor?.uuidString,
              let appIdentifier = Bundle.main.bundleIdentifier else { return nil }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return LiveNotificationDevice(
            deviceUid: deviceUid,
            appIdentifier: appIdentifier,
            osVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            sdkVersion: Constants.PACKAGE_VERSION
        )
    }
}

extension Data {
    var hexEncoded: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
