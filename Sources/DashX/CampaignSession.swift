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
/// it; a smaller step back during inactivity cannot be told apart from elapsed time. Saved to `UserDefaults`, as the web SDK saves it to localStorage, so relaunching the app inside
/// the session keeps it.
final class CampaignSession {
    static let idleTimeout: TimeInterval = 30 * 60
    static let maxLength: TimeInterval = 24 * 60 * 60
    /// How far `now` may fall behind the session's timestamps, as with an NTP correction or events
    /// stamped concurrently, before a backward clock jump ends the session.
    static let clockSkewTolerance: TimeInterval = 60

    private static let startedAtKey = "\(Constants.PACKAGE_NAME).session_started_at"
    private static let lastActivityAtKey = "\(Constants.PACKAGE_NAME).session_last_activity_at"
    private static let campaignKey = "\(Constants.PACKAGE_NAME).session_campaign"

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var startedAt: Date?
    private var lastActivityAt: Date?
    private var campaign: DashXCampaign?
    private var isDirty = false
    private var isPersisting = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        startedAt = defaults.object(forKey: Self.startedAtKey) as? Date
        lastActivityAt = defaults.object(forKey: Self.lastActivityAtKey) as? Date
        campaign = defaults.data(forKey: Self.campaignKey).flatMap { try? JSONDecoder().decode(DashXCampaign.self, from: $0) }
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
            self.campaign = campaign
        }
    }

    func clear() {
        mutate(persist: true) { campaign = nil }
    }

    /// Ends the session, as the web SDK does on reset().
    func end(persist: Bool = true) {
        mutate(persist: persist) {
            startedAt = nil
            lastActivityAt = nil
            campaign = nil
        }
    }

    /// Writes the latest state to `UserDefaults` with no lock held: a write posts
    /// `UserDefaults.didChangeNotification` synchronously, and an observer may call back into the SDK.
    /// One caller writes at a time and writes again when a mutation landed during its write, so the
    /// disk ends at the latest state. A caller that finds a write under way leaves its state to it.
    func persistPending() {
        while true {
            lock.lock()
            guard isDirty, !isPersisting else {
                lock.unlock()
                return
            }
            isDirty = false
            isPersisting = true
            let startedAt = startedAt
            let lastActivityAt = lastActivityAt
            let campaign = campaign
            lock.unlock()

            defaults.set(startedAt, forKey: Self.startedAtKey)
            defaults.set(lastActivityAt, forKey: Self.lastActivityAtKey)
            defaults.set(campaign.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.campaignKey)

            lock.lock()
            isPersisting = false
            lock.unlock()
        }
    }

    private func mutate<T>(persist: Bool, _ body: () -> T) -> T {
        lock.lock()
        let result = body()
        isDirty = true
        lock.unlock()
        if persist {
            persistPending()
        }
        return result
    }

    @discardableResult
    private func touchLocked(_ now: Date) -> DashXCampaign? {
        let isActive = startedAt.map { Self.isWithin(Self.maxLength, from: $0, to: now) } == true
            && lastActivityAt.map { Self.isWithin(Self.idleTimeout, from: $0, to: now) } == true
        if !isActive {
            startedAt = now
            campaign = nil
        }
        // An event timestamped before the latest activity keeps it.
        if let last = lastActivityAt, isActive {
            lastActivityAt = max(last, now)
        } else {
            lastActivityAt = now
        }
        return campaign
    }

    /// Whether `now` is less than `limit` after `start`, and no more than ``clockSkewTolerance`` before it.
    private static func isWithin(_ limit: TimeInterval, from start: Date, to now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(start)
        return elapsed >= -clockSkewTolerance && elapsed < limit
    }
}
