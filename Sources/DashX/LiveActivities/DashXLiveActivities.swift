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
    ///     sends it as `activityKey` in the attributes of every activity it starts.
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
            for activity in Activity<Attributes>.activities {
                track(activityKey: activity.attributes[keyPath: activityKey], activity: activity, activityType: activityType)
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
        let registry = LiveActivityRuntime.registry
        let encoder = JSONEncoder()
        let start = LiveActivityStart(
            id: activity.id,
            activityKey: activityKey,
            activityType: activityType,
            phase: LiveActivityPhase(activity.activityState),
            updateToken: activity.pushToken?.hexEncoded,
            attributes: try? encoder.encode(activity.attributes),
            state: try? encoder.encode(currentState(of: activity))
        )

        Task {
            let observers = LiveActivityObservers()
            guard await registry.activityStarted(start, stopObserving: observers.cancelAll) else { return }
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

    static var registry: LiveActivityRegistry {
        lock.lock()
        defer { lock.unlock() }
        if let existing = _registry { return existing }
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
        return registry
    }

    static func claim(activityType: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimedTypes.insert(activityType).inserted
    }

    /// After `configure` or an identity change. Safe with `stateLock` held: it only schedules the
    /// work, which reads the identity later.
    static func stateDidChange() {
        lock.lock()
        let registry = _registry
        lock.unlock()
        guard let registry else { return }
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
