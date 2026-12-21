import Foundation

/// Whether a user's dismissal of a Live Notification hides only that run, or every run of its key.
public enum DashXLiveNotificationDismissalScope: Sendable, Equatable {
    /// The dismissal hides the run the user dismissed; a later run of the key shows.
    case run
    /// The dismissal hides every run of the key on this device until DashX ends the key, the
    /// hold's time passes or the user signs out.
    case key
}

/// A user's dismissal of a Live Notification card on this device.
public struct DashXLiveNotificationDismissal: Sendable, Equatable {
    public let notificationKey: String
    /// The DashX run the card showed, when DashX had named it.
    public let liveNotificationId: String?

    public init(notificationKey: String, liveNotificationId: String?) {
        self.notificationKey = notificationKey
        self.liveNotificationId = liveNotificationId
    }
}

struct LiveNotificationDismissalSettings: Equatable, Sendable {
    static let maxHoldSeconds = 2_592_000

    let scope: DashXLiveNotificationDismissalScope
    let holdSeconds: Int?

    /// A hold length applies only to `.key`, and DashX accepts one from a second to 30 days.
    init(scope: DashXLiveNotificationDismissalScope = .run, holdSeconds: Int? = nil) {
        self.scope = scope
        guard scope == .key, let holdSeconds else {
            if holdSeconds != nil {
                DashXLog.e(tag: "LiveNotifications", "dismissalHoldSeconds applies only to the key dismissal scope; ignored")
            }
            self.holdSeconds = nil
            return
        }
        let bounded = min(max(holdSeconds, 1), Self.maxHoldSeconds)
        if bounded != holdSeconds {
            DashXLog.e(tag: "LiveNotifications", "dismissalHoldSeconds \(holdSeconds) is outside 1...\(Self.maxHoldSeconds); using \(bounded)")
        }
        self.holdSeconds = bounded
    }
}

/// This device's dismissal of every run of a key, until `heldUntil`.
struct LiveNotificationHold: Codable, Equatable, Sendable {
    /// The run the user dismissed.
    let liveNotificationId: String?
    let heldUntil: Date
}

/// The dismissals `isDismissed` answers from on any thread, kept across launches, and the stream
/// of the user's dismissals.
final class LiveNotificationDismissalStore: @unchecked Sendable {
    /// How long a dismissed card keeps its key dismissed when no newer card of the key starts.
    static let dismissedRetention: TimeInterval = 7 * 24 * 60 * 60

    private struct DismissedRun: Codable, Equatable {
        let liveNotificationId: String?
        let dismissedAt: Date
    }

    private struct Contents: Codable, Equatable {
        var holds: [String: LiveNotificationHold] = [:]
        var dismissed: [String: DismissedRun] = [:]
    }

    let now: @Sendable () -> Date
    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()
    /// Writes in the order the changes were made, without `lock` held: a write posts UserDefaults'
    /// change notification synchronously, and an observer may ask `isDismissed`.
    private let writeQueue = DispatchQueue(label: "com.dashx.liveNotifications.dismissals")
    private var cached: Contents?
    private var subscribers: [UUID: AsyncStream<DashXLiveNotificationDismissal>.Continuation] = [:]

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "dashx.liveNotifications.dismissals",
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.now = now
    }

    func activeHold(for notificationKey: String) -> LiveNotificationHold? {
        activeHolds()[notificationKey]
    }

    func activeHolds() -> [String: LiveNotificationHold] {
        let current = now()
        return read { $0.holds.filter { $0.value.heldUntil > current } }
    }

    /// The hold then decides whether the key is dismissed, over its latest card.
    func setHold(_ hold: LiveNotificationHold, for notificationKey: String) {
        mutate {
            $0.holds[notificationKey] = hold
            $0.dismissed.removeValue(forKey: notificationKey)
        }
    }

    func releaseHold(for notificationKey: String) {
        mutate { $0.holds.removeValue(forKey: notificationKey) }
    }

    func isDismissed(_ notificationKey: String) -> Bool {
        let current = now()
        return read { contents in
            if let hold = contents.holds[notificationKey], hold.heldUntil > current { return true }
            guard let dismissed = contents.dismissed[notificationKey] else { return false }
            return current.timeIntervalSince(dismissed.dismissedAt) < Self.dismissedRetention
        }
    }

    /// Records the key's latest card as dismissed; a dismissal by the user is also streamed.
    func recordDismissal(_ dismissal: DashXLiveNotificationDismissal, byUser: Bool) {
        let dismissedAt = now()
        mutate {
            $0.dismissed[dismissal.notificationKey] = DismissedRun(
                liveNotificationId: dismissal.liveNotificationId,
                dismissedAt: dismissedAt
            )
        }
        guard byUser else { return }
        lock.lock()
        let continuations = Array(subscribers.values)
        lock.unlock()
        continuations.forEach { $0.yield(dismissal) }
    }

    func activityStarted(notificationKey: String) {
        mutate { $0.dismissed.removeValue(forKey: notificationKey) }
    }

    func clear() {
        mutate { $0 = Contents() }
    }

    func dismissals() -> AsyncStream<DashXLiveNotificationDismissal> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock()
            subscribers[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.subscribers.removeValue(forKey: id)
                self.lock.unlock()
            }
        }
    }

    private func read<T>(_ body: (Contents) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(loaded())
    }

    private func mutate(_ body: (inout Contents) -> Void) {
        let current = now()
        lock.lock()
        defer { lock.unlock() }
        let before = loaded()
        var contents = before
        body(&contents)
        contents.holds = contents.holds.filter { $0.value.heldUntil > current }
        contents.dismissed = contents.dismissed.filter {
            current.timeIntervalSince($0.value.dismissedAt) < Self.dismissedRetention
        }
        cached = contents
        guard contents != before else { return }
        let data = contents.holds.isEmpty && contents.dismissed.isEmpty ? nil : try? JSONEncoder().encode(contents)
        let defaults = defaults
        let storageKey = storageKey
        writeQueue.async {
            if let data {
                defaults.set(data, forKey: storageKey)
            } else {
                defaults.removeObject(forKey: storageKey)
            }
        }
    }

    /// Returns once every change made before it is written.
    func flush() {
        writeQueue.sync {}
    }

    /// With `lock` held.
    private func loaded() -> Contents {
        if let cached { return cached }
        let contents = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) } ?? Contents()
        cached = contents
        return contents
    }
}
