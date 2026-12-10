import Foundation
import UIKit
#if canImport(ActivityKit)
import ActivityKit

/// Connects the app's Live Activities to DashX, which starts, updates and ends them by push.
///
/// Register each `ActivityAttributes` type once at launch. Tokens are reported once the SDK is
/// configured, for the identified user (`setIdentity`), and held until then.
@available(iOS 16.1, *)
public enum DashXLiveActivities {
    /// Observes every activity of `type`, whether the app or a DashX push started it, and on
    /// iOS 17.2+ lets DashX start one remotely.
    ///
    /// - Parameters:
    ///   - activityType: The name DashX starts activities of this type with; push-to-start
    ///     requires the Swift type name, the default.
    ///   - activityKey: Where the attributes hold the key the activity is addressed by. DashX
    ///     sends it as `activityKey` in the attributes of every activity it starts, beside
    ///     `liveActivityId`, its run: declare `liveActivityId: String?` in the attributes so a
    ///     token or dismissal reported after a later run of the key started reaches the right one.
    public static func register<Attributes: ActivityAttributes>(
        _ type: Attributes.Type,
        activityType: String = String(describing: Attributes.self),
        activityKey: KeyPath<Attributes, String>
    ) {
        guard LiveActivityRuntime.claim(activityType: activityType) else {
            DashXLog.d(tag: "LiveActivities", "\(activityType) is already registered")
            return
        }
        let registry = LiveActivityRuntime.registry

        Task {
            // Noted before the sign-out record is read, so a sign-out on either side of the scan's
            // start ends the cards it finds: one before, through the record; one after, through
            // the session they carry.
            let scanSession = LiveActivityRuntime.currentScanSession()
            let endsExisting = await LiveActivityRuntime.beginStartupScan(activityType: activityType)
            for activity in Activity<Attributes>.activities {
                // Still on screen from before a sign-out the registry was not running to see.
                if endsExisting {
                    await endImmediately(activity)
                    continue
                }
                track(
                    activityKey: activity.attributes[keyPath: activityKey],
                    activity: activity,
                    activityType: activityType,
                    scanSession: scanSession
                )
            }
            for await activity in Activity<Attributes>.activityUpdates {
                track(activityKey: activity.attributes[keyPath: activityKey], activity: activity, activityType: activityType)
            }
        }

        if #available(iOS 17.2, *) {
            Task {
                for await token in Activity<Attributes>.pushToStartTokenUpdates {
                    await registry.pushToStartTokenChanged(activityType: activityType, token: token.hexEncoded)
                }
            }
        }
    }

    /// Reports one activity to DashX, for apps whose attributes do not hold its key. An activity
    /// this device started is recorded in DashX with its attributes and state, so the server can
    /// update and end it.
    public static func track<Attributes: ActivityAttributes>(
        activityKey: String,
        activity: Activity<Attributes>,
        activityType: String = String(describing: Attributes.self)
    ) {
        track(activityKey: activityKey, activity: activity, activityType: activityType, scanSession: nil)
    }

    static func track<Attributes: ActivityAttributes>(
        activityKey: String,
        activity: Activity<Attributes>,
        activityType: String,
        scanSession: LiveActivityScanSession?
    ) {
        let registry = LiveActivityRuntime.registry
        let encoder = JSONEncoder()
        let start = LiveActivityStart(
            id: activity.id,
            activityKey: activityKey,
            activityType: activityType,
            phase: LiveActivityPhase(activity.activityState),
            updateToken: activity.pushToken?.hexEncoded,
            attributes: try? encoder.encode(activity.attributes),
            state: try? encoder.encode(currentState(of: activity)),
            scanSession: scanSession
        )

        Task {
            let observers = LiveActivityObservers()
            let end: @Sendable () -> Void = { Task { await endImmediately(activity) } }
            guard await registry.activityStarted(start, stopObserving: observers.cancelAll, end: end) else { return }
            observers.add(Task {
                for await token in activity.pushTokenUpdates {
                    await registry.updateTokenChanged(activityId: start.id, token: token.hexEncoded)
                }
            })
            observers.add(Task {
                for await state in activity.activityStateUpdates {
                    await registry.phaseChanged(activityId: start.id, to: LiveActivityPhase(state))
                }
            })
            // An activity on a broadcast channel never gets a token; one that has none by now joins
            // without it.
            observers.add(Task {
                try? await Task.sleep(nanoseconds: LiveActivityRuntime.tokenGraceNanoseconds)
                guard !Task.isCancelled, activity.pushToken == nil else { return }
                await registry.noUpdateTokenArrived(activityId: start.id)
            })
        }
    }

    private static func endImmediately<Attributes>(_ activity: Activity<Attributes>) async {
        if #available(iOS 16.2, *) {
            await activity.end(nil, dismissalPolicy: .immediate)
        } else {
            await activity.end(using: nil, dismissalPolicy: .immediate)
        }
    }

    private static func currentState<Attributes>(of activity: Activity<Attributes>) -> Attributes.ContentState {
        if #available(iOS 16.2, *) {
            return activity.content.state
        }
        return activity.contentState
    }
}

@available(iOS 16.1, *)
extension LiveActivityPhase {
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
final class LiveActivityObservers: @unchecked Sendable {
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

enum LiveActivityRuntime {
    static let tokenGraceNanoseconds: UInt64 = 10_000_000_000

    private static let lock = NSLock()
    private static var _registry: LiveActivityRegistry?
    private static var claimedTypes: Set<String> = []
    /// Orders the sign-out record against the scans that read it, with no lock held while writing:
    /// a write posts UserDefaults' change notification synchronously, and an observer that updates
    /// the identity reaches `stateDidChange`, which takes `lock`, or `reset()`, which queues here.
    private static let signOutRecordQueue = DispatchQueue(label: "com.dashx.liveActivities.signOutRecord")
    /// On `signOutRecordQueue`: types whose scan of the cards on screen has begun this launch,
    /// which then handles a sign-out itself.
    private static var scanStartedTypes: Set<String> = []

    /// Set once the app connects Live Activities, so a sign-out in a later launch knows to retire them.
    private static let usedKey = "dashx.liveActivities.used"

    static var registry: LiveActivityRegistry {
        lock.lock()
        if let existing = _registry {
            lock.unlock()
            return existing
        }
        let registry = LiveActivityRegistry(
            transport: ApolloLiveActivityTransport(),
            resolveDevice: currentDevice,
            currentIdentity: {
                let account = DashXClient.instance.account
                return LiveActivityIdentity(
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
        return registry
    }

    static func claim(activityType: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimedTypes.insert(activityType).inserted
    }

    /// From `reset()`, with the identity signing out, before the registry may exist: an app with no
    /// push contact tells DashX of the sign-out only through this retirement, which the identity
    /// change that follows sends.
    static func identitySigningOut(
        accountUid: String?,
        hasIdentityToken: Bool,
        store: LiveActivityRetirementStore = UserDefaultsLiveActivityRetirements(),
        liveActivitiesUsed: Bool = UserDefaults.standard.bool(forKey: usedKey),
        registeredTypes: Set<String>? = nil,
        defaults: UserDefaults = .standard
    ) {
        guard liveActivitiesUsed, accountUid != nil || hasIdentityToken else { return }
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
    static func beginStartupScan(activityType: String, defaults: UserDefaults = .standard) async -> Bool {
        await withCheckedContinuation { continuation in
            signOutRecordQueue.async {
                scanStartedTypes.insert(activityType)
                guard var ended = defaults.stringArray(forKey: typesEndedSinceSignOutKey),
                      !ended.contains(activityType) else {
                    continuation.resume(returning: false)
                    return
                }
                ended.append(activityType)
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
    static func currentScanSession() -> LiveActivityScanSession {
        let account = DashXClient.instance.account
        return LiveActivityScanSession(
            sessionGeneration: account.sessionGeneration,
            identified: account.uid != nil || account.identityToken != nil
        )
    }

    private static let typesEndedSinceSignOutKey = "dashx.liveActivities.typesEndedSinceSignOut"

    /// After `configure` or an identity change. Safe with `stateLock` held: it only schedules the
    /// work, which reads the identity later.
    static func stateDidChange() {
        lock.lock()
        let existing = _registry
        lock.unlock()
        // A retirement left by an earlier launch must reach DashX although nothing else starts the
        // registry, as when the user stays signed out.
        guard let registry = existing ?? (UserDefaultsLiveActivityRetirements().load().isEmpty ? nil : Self.registry) else {
            return
        }
        Task { await registry.identityChanged() }
    }

    /// Test seam: replaces the registry identity changes reach, returning the one it replaced.
    @discardableResult
    static func _install(_ registry: LiveActivityRegistry?) -> LiveActivityRegistry? {
        lock.lock()
        defer { lock.unlock() }
        let previous = _registry
        _registry = registry
        return previous
    }

    @Sendable private static func currentDevice() -> LiveActivityDevice? {
        guard let deviceUid = UIDevice.current.identifierForVendor?.uuidString,
              let appIdentifier = Bundle.main.bundleIdentifier else { return nil }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return LiveActivityDevice(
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
