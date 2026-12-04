import Foundation

/// The campaign a session is attributed to, sent as the event context's `campaign`. The API requires
/// every field, so an absent value is empty.
public struct DashXCampaign: Codable, Equatable {
    public let name: String
    public let source: String
    public let medium: String
    public let term: String
    public let content: String

    public init(name: String? = nil, source: String? = nil, medium: String? = nil, term: String? = nil, content: String? = nil) {
        self.name = name ?? ""
        self.source = source ?? ""
        self.medium = medium ?? ""
        self.term = term ?? ""
        self.content = content ?? ""
    }

    var isEmpty: Bool {
        name.isEmpty && source.isEmpty && medium.isEmpty && term.isEmpty && content.isEmpty
    }

    /// The campaign in `url`'s utm_* query parameters, or nil when it has none.
    public init?(url: URL) {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems else {
            return nil
        }
        // The first occurrence of a parameter wins and `+` is a space, as with URLSearchParams.get().
        var params: [String: String] = [:]
        for item in items {
            let key = Self.decode(item.name)
            if params[key] == nil {
                params[key] = Self.decode(item.value ?? "")
            }
        }
        self.init(
            name: params["utm_campaign"],
            source: params["utm_source"],
            medium: params["utm_medium"],
            term: params["utm_term"],
            content: params["utm_content"]
        )
        if isEmpty { return nil }
    }

    private static func decode(_ value: String) -> String {
        let spaced = value.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }
}

/// Keeps a campaign for the rest of the session it was set in, with the web SDK's rules: a session ends
/// after 30 minutes without an event or 24 hours after it started, and a new campaign replaces the old
/// one. A clock that falls more than ``clockSkewTolerance`` behind the session's timestamps also ends
/// it; a smaller step back during inactivity cannot be told apart from elapsed time. Saved to
/// `UserDefaults`, as the web SDK saves it to localStorage, so relaunching the app inside the session
/// keeps it.
final class CampaignSession {
    static let idleTimeout: TimeInterval = 30 * 60
    static let maxLength: TimeInterval = 24 * 60 * 60
    /// How far `now` may fall behind the session's timestamps, as with an NTP correction or events
    /// stamped concurrently, before a backward clock jump ends the session.
    static let clockSkewTolerance: TimeInterval = 60
    /// An event that only moves the activity time is saved once it is this far ahead of the saved one,
    /// as on Android: every write posts `UserDefaults.didChangeNotification` on the event's thread,
    /// usually the main one. An app killed in between relaunches with the session this much older.
    static let activitySaveInterval: TimeInterval = 10

    private struct State: Equatable {
        var startedAt: Date?
        var lastActivityAt: Date?
        var campaign: DashXCampaign?
    }

    private static let startedAtKey = "\(Constants.PACKAGE_NAME).session_started_at"
    private static let lastActivityAtKey = "\(Constants.PACKAGE_NAME).session_last_activity_at"
    private static let campaignKey = "\(Constants.PACKAGE_NAME).session_campaign"

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var state: State
    /// What `UserDefaults` holds, or will once the write under way ends.
    private var saved: State
    private var isPersisting = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        state = State(
            startedAt: defaults.object(forKey: Self.startedAtKey) as? Date,
            lastActivityAt: defaults.object(forKey: Self.lastActivityAtKey) as? Date,
            campaign: defaults.data(forKey: Self.campaignKey).flatMap { try? JSONDecoder().decode(DashXCampaign.self, from: $0) }
        )
        saved = state
    }

    /// Records activity at `now` and returns the campaign of the session that is active afterwards.
    /// Pass `persist: false` while holding another lock, then call ``persistPending()`` once it is released.
    @discardableResult
    func touch(_ now: Date, persist: Bool = true) -> DashXCampaign? {
        mutate(persist: persist) { touchLocked(now) }
    }

    func set(_ campaign: DashXCampaign, at now: Date, persist: Bool = true) {
        mutate(persist: persist) {
            touchLocked(now)
            state.campaign = campaign
        }
    }

    func clear() {
        mutate(persist: true) { state.campaign = nil }
    }

    /// Ends the session, as the web SDK does on reset().
    func end(persist: Bool = true) {
        mutate(persist: persist) { state = State() }
    }

    /// Writes the keys that changed since the last write to `UserDefaults` with no lock held: a write
    /// posts `UserDefaults.didChangeNotification` synchronously, and an observer may call back into the
    /// SDK. An event it tracks only moves the activity time, which is not yet due, so the writes end.
    /// One caller writes at a time and writes again when a due change landed during its write, so the
    /// disk ends at the latest state. A caller that finds a write under way leaves its state to it.
    func persistPending() {
        while true {
            lock.lock()
            guard !isPersisting, isSaveDueLocked else {
                lock.unlock()
                return
            }
            let previous = saved
            let next = state
            saved = next
            isPersisting = true
            lock.unlock()

            if next.startedAt != previous.startedAt {
                defaults.set(next.startedAt, forKey: Self.startedAtKey)
            }
            if next.lastActivityAt != previous.lastActivityAt {
                defaults.set(next.lastActivityAt, forKey: Self.lastActivityAtKey)
            }
            if next.campaign != previous.campaign {
                defaults.set(next.campaign.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.campaignKey)
            }

            lock.lock()
            isPersisting = false
            lock.unlock()
        }
    }

    /// A new session, campaign or end is due at once; a later activity time only once it is
    /// ``activitySaveInterval`` ahead of the saved one.
    private var isSaveDueLocked: Bool {
        guard state.startedAt == saved.startedAt, state.campaign == saved.campaign else { return true }
        switch (state.lastActivityAt, saved.lastActivityAt) {
        case let (current?, savedAt?):
            return current.timeIntervalSince(savedAt) >= Self.activitySaveInterval
        case (nil, nil):
            return false
        default:
            return true
        }
    }

    private func mutate<T>(persist: Bool, _ body: () -> T) -> T {
        lock.lock()
        let result = body()
        lock.unlock()
        if persist {
            persistPending()
        }
        return result
    }

    @discardableResult
    private func touchLocked(_ now: Date) -> DashXCampaign? {
        let isActive = state.startedAt.map { Self.isWithin(Self.maxLength, from: $0, to: now) } == true
            && state.lastActivityAt.map { Self.isWithin(Self.idleTimeout, from: $0, to: now) } == true
        if !isActive {
            state.startedAt = now
            state.campaign = nil
        }
        // An event timestamped before the latest activity keeps it.
        if let last = state.lastActivityAt, isActive {
            state.lastActivityAt = max(last, now)
        } else {
            state.lastActivityAt = now
        }
        return state.campaign
    }

    /// Whether `now` is less than `limit` after `start`, and no more than ``clockSkewTolerance`` before it.
    private static func isWithin(_ limit: TimeInterval, from start: Date, to now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(start)
        return elapsed >= -clockSkewTolerance && elapsed < limit
    }
}
