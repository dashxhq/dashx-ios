// `@_implementationOnly` keeps Apollo out of DashX's public `.swiftinterface`,
// which is critical for the CocoaPods binary distribution: Apollo is baked
// into `DashX.xcframework` statically, so consumers must never see Apollo
// names in the interface (they wouldn't have Apollo available as a module).
// Safe because no public DashX API exposes Apollo types (DashXGql is
// `internal`).
@_implementationOnly import Apollo
#if canImport(ApolloAPI)
@_implementationOnly import ApolloAPI
#endif
import AppTrackingTransparency
// Under SPM, DashXCore is a separate target we re-export so integrators see
// its models via `import DashX`. Under the xcodegen build path that drives
// the CocoaPods binary release, DashXCore's sources are compiled into this
// same DashX module, so the import doesn't apply (and would fail — no such
// module). See project.yml for why Core is baked into each target.
#if canImport(DashXCore)
@_exported import DashXCore
#endif
#if canImport(FirebaseMessaging)
import FirebaseMessaging
#endif
import Foundation
import UIKit

@available(*, deprecated, message: "Use Result-based or async/await overloads instead")
public typealias SuccessCallback = (Any?) -> ()

@available(*, deprecated, message: "Use Result-based or async/await overloads instead")
public typealias FailureCallback = (Error) -> ()

/// The GraphQL errors of one response. Iterates as the error messages and compares by them alone,
/// so 1.6.x call sites such as `case .graphQLErrors(let messages)`, `messages == ["…"]` and
/// `case .graphQLErrors(["…"])` keep their meaning. Check `code` explicitly when it matters.
public struct DashXGraphQLErrors: Equatable, ExpressibleByArrayLiteral, RandomAccessCollection, CustomStringConvertible {
    public static let unauthorized = "UNAUTHORIZED"
    public static let forbidden = "FORBIDDEN"
    public static let notFound = "NOT_FOUND"
    public static let unprocessableEntity = "UNPROCESSABLE_ENTITY"
    public static let internalServerError = "INTERNAL_SERVER_ERROR"

    public let messages: [String]
    /// The response's `extensions.code`; nil when the codes were mixed or absent.
    public let code: String?

    public init(messages: [String], code: String? = nil) {
        self.messages = messages
        self.code = code
    }

    public init(arrayLiteral elements: String...) {
        self.init(messages: elements)
    }

    public static func == (lhs: DashXGraphQLErrors, rhs: DashXGraphQLErrors) -> Bool {
        lhs.messages == rhs.messages
    }

    public var startIndex: Int { messages.startIndex }
    public var endIndex: Int { messages.endIndex }
    public subscript(position: Int) -> String { messages[position] }
    public func index(after i: Int) -> Int { messages.index(after: i) }
    public func index(before i: Int) -> Int { messages.index(before: i) }

    public var description: String {
        let joined = messages.joined(separator: "; ")
        return code.map { "[\($0)] \(joined)" } ?? joined
    }
}

public enum DashXClientError: Error, LocalizedError {
    case noArgsInIdentify
    case assetIsNotReady
    case assetIsNotUploaded
    /// The SDK operation requires an identified user but none is set.
    case notIdentified
    /// One or more GraphQL errors were returned by the server.
    case graphQLErrors(DashXGraphQLErrors)
    /// A network-level failure (DNS, TLS, timeout, etc.).
    case networkError(underlying: Error)
    /// The identity session ended (identity switch or reset) while this operation ran.
    case sessionEnded
    /// A realtime channel subscription was never acknowledged — invalid or unauthorized.
    case subscriptionFailed(String)
    case customError(message: String)

    public var errorDescription: String? {
        switch self {
        case .noArgsInIdentify:
            return "identify() was called without any options."
        case .assetIsNotReady:
            return "The asset is not ready for use yet."
        case .assetIsNotUploaded:
            return "The asset could not be uploaded."
        case .notIdentified:
            return "No identified user. Call setIdentity() or setIdentityTokenProvider() before this operation."
        case .graphQLErrors(let messages):
            return "GraphQL errors: \(messages.joined(separator: "; "))"
        case .networkError(let underlying):
            return "Network error: \(underlying.localizedDescription)"
        case .sessionEnded:
            return "The identity session ended before the operation completed."
        case .subscriptionFailed(let message):
            return message
        case .customError(let message):
            return message
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .noArgsInIdentify:
            return "Pass a dictionary with at least one user attribute (e.g. email, uid)."
        case .assetIsNotReady:
            return "Wait and retry fetching the asset, or increase the polling timeout."
        case .assetIsNotUploaded:
            return "Check that the file exists, is readable, and that your network connection is stable."
        case .notIdentified:
            return "Call DashXClient.instance.setIdentity(uid:token:) or setIdentityTokenProvider(uid:provider:) before performing this operation."
        case .graphQLErrors:
            return "Check the error messages for details. This may indicate invalid input or a server-side issue."
        case .networkError:
            return "Check your network connection and try again."
        case .sessionEnded:
            return "Reopen the conversation under the current identity."
        case .subscriptionFailed:
            return "Check the conversation id and identity token; the subscription retries on reconnect."
        case .customError:
            return nil
        }
    }

    /// Whether this error is transient and the operation may succeed on retry.
    public var isRetryable: Bool {
        switch self {
        case .networkError: return true
        case .assetIsNotReady: return true
        case .subscriptionFailed: return true
        default: return false
        }
    }
}

public enum LocationPermissionType {
    case always
    case whenInUse
    case current
}

// Shared instance to be used by the SDK users
public let DashX = DashXClient.instance

public class DashXClient {
    public static let instance = DashXClient()

    /// Background queue for asset readiness polling (avoids tying retries to the main run loop).
    private static let assetPollQueue = DispatchQueue(label: "com.dashx.ios.assetPoll")
    private let trackQueue = DispatchQueue(label: "com.dashx.ios.track", qos: .utility)
    let campaignSession = CampaignSession()
    private static let trackTimestampFormatter = ISO8601DateFormatter()

    // Single lock protecting all mutable identity / token / realtime state below.
    // Using NSLock (non-recursive) is safe here because no getter or setter
    // calls another guarded property while the lock is held.
    let stateLock = NSLock()
    /// Held across one identity transition; see `identityTransition(_:)`. Taken before `stateLock`.
    let identityTransitionLock = NSLock()

    /// The one source of account state. Read it once per operation so a new uid is never paired
    /// with an old token.
    struct AccountSnapshot {
        var uid: String?
        var anonymousUid: String?
        var identityToken: String?
        var sessionGeneration: Int = 0
        /// Bumped by every explicit token write; a provider load from an older epoch is stale.
        var tokenEpoch: Int = 0

        var credentialVersion: CredentialVersion {
            CredentialVersion(sessionGeneration: sessionGeneration, tokenEpoch: tokenEpoch)
        }
    }

    var _account = AccountSnapshot()
    /// Set in the `stateLock` hold that changes the uid, anonymous uid or token;
    /// `persistIdentityPending()` saves it.
    var _isIdentityUnsaved = false
    var _isPersistingIdentity = false

    var account: AccountSnapshot {
        stateLock.lock(); defer { stateLock.unlock() }
        return _account
    }

    @discardableResult
    func updateAccount(_ transform: (inout AccountSnapshot) -> Void) -> AccountSnapshot {
        stateLock.lock(); defer { stateLock.unlock() }
        transform(&_account)
        return _account
    }

    private var accountAnonymousUid: String? { account.anonymousUid }
    private var accountUid: String? { account.uid }

    // Guarded by `stateLock` unless noted.
    var _boundProvider: BoundTokenProvider?
    var _tokenLoadInFlight: TokenLoad?
    /// Credentials whose token the realtime server rejected with a 4401. While they are still the
    /// current ones the held token is known bad, whatever the published connection state says.
    var _realtimeRejectedCredentials: CredentialVersion?
    var _realtimeBaseURI: String?
    var _realtimeRuntime: RealtimeRuntime?
    /// Test seam; nil uses the URLSession socket.
    var _realtimeSocketFactory: RealtimeSocketFactory?
    /// Test seam; nil sends new events with `sendTrack`.
    var _liveEventSender: ((LiveEvent) -> Void)?
    var _connectionState: DashXConnectionState = .idle
    var _connectionStateListeners: [DashXConnectionStateListener] = []
    var _lifecycleForeground = false
    let pushRuntime = PushRuntimeState()
    let tokenQueue = DispatchQueue(label: "com.dashx.ios.tokenProvider", qos: .utility)
    let tokenTimeoutQueue = DispatchQueue(label: "com.dashx.ios.tokenProvider.timeout", qos: .utility)
    /// How long a provider load may go unanswered before it is reported unavailable.
    var _tokenLoadTimeout: TimeInterval = DashXClient.defaultTokenLoadTimeout

    private var _apnsToken: String?
    private var apnsToken: String? {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _apnsToken }
        set { stateLock.lock(); defer { stateLock.unlock() }; _apnsToken = newValue }
    }

    var _fcmToken: String?
    private var fcmToken: String? {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _fcmToken }
        set { stateLock.lock(); defer { stateLock.unlock() }; _fcmToken = newValue }
    }

    var _mustSubscribe: Bool = false
    /// Completions of `subscribe` calls made before `configure()` or the FCM token; the subscribe
    /// that `configure()` or `setFCMToken(to:)` then runs completes them.
    var _deferredSubscribeCompletions: [(Result<Void, Error>) -> Void] = []
    /// Test seam; nil sends the subscribe mutation.
    var _subscribeSender: ((_ accountUid: String?, _ anonymousUid: String, _ fcmToken: String) -> Void)?

    private var _isAdTrackingRequested: Bool = false
    /// `true` after `enableAdTracking()` has been called. Read-only for external consumers.
    public private(set) var isAdTrackingRequested: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _isAdTrackingRequested }
        set { stateLock.lock(); defer { stateLock.unlock() }; _isAdTrackingRequested = newValue }
    }

    // Bumped by `unsubscribe()` / `reset()`. Each subscribe mutation captures
    // the value at start and the response handler skips the local-cache write
    // on mismatch — a late-arriving subscribe response can't resurrect markers
    // a concurrent unsubscribe just cleared.
    private var _subscribeGeneration: Int = 0
    private var subscribeGeneration: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return _subscribeGeneration
    }
    @discardableResult
    private func bumpSubscribeGeneration() -> Int {
        stateLock.lock(); defer { stateLock.unlock() }
        _subscribeGeneration += 1
        return _subscribeGeneration
    }

    // Set at unsubscribe entry; checked by `refreshSubscriptionDeviceInfo` so
    // an ATT-prompt completion landing mid-`reset()` doesn't re-subscribe a
    // contact under the rotated identity.
    private var _isUnsubscribeInFlight: Bool = false
    private var isUnsubscribeInFlight: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _isUnsubscribeInFlight }
        set { stateLock.lock(); defer { stateLock.unlock() }; _isUnsubscribeInFlight = newValue }
    }

    // Single-slot guard for ad-info backfill. ATT-state changes can fire
    // multiple `refreshSubscriptionDeviceInfo` calls per session; the
    // claim/release pair collapses them down to one in-flight mutation.
    // Triggers arriving while the slot is occupied set the pending latch
    // below so the in-flight backfill re-fires on release.
    private var _isSubscriptionDeviceInfoRefreshInFlight: Bool = false
    // Latched when `claimSubscriptionDeviceInfoRefreshSlot` fails. Without
    // it, an ATT-state change landing mid-backfill is lost: the in-flight
    // mutation writes `SUBSCRIBED_AD_INFO_VERSION = current` with the OLD
    // state, and the next refresh short-circuits on the version match.
    private var _subscriptionDeviceInfoRefreshPending: Bool = false
    private func claimSubscriptionDeviceInfoRefreshSlot() -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        if _isSubscriptionDeviceInfoRefreshInFlight { return false }
        _isSubscriptionDeviceInfoRefreshInFlight = true
        return true
    }
    private func releaseSubscriptionDeviceInfoRefreshSlot() {
        stateLock.lock(); defer { stateLock.unlock() }
        _isSubscriptionDeviceInfoRefreshInFlight = false
    }
    private func setSubscriptionDeviceInfoRefreshPending() {
        stateLock.lock(); defer { stateLock.unlock() }
        _subscriptionDeviceInfoRefreshPending = true
    }
    /// Atomic read-and-clear. Multiple coalesced pending requests collapse
    /// into one re-fire.
    private func consumeSubscriptionDeviceInfoRefreshPending() -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        if _subscriptionDeviceInfoRefreshPending {
            _subscriptionDeviceInfoRefreshPending = false
            return true
        }
        return false
    }
    private func clearSubscriptionDeviceInfoRefreshPending() {
        stateLock.lock(); defer { stateLock.unlock() }
        _subscriptionDeviceInfoRefreshPending = false
    }

    /// `trackMessage` calls that arrived before `configure(withPublicKey:)` set
    /// up the Apollo interceptor. Without the public-key header the backend
    /// returns "Permission denied" and the event is lost — a real problem for
    /// killed-state push-clicked tracking, where iOS delivers the response to
    /// `didReceive:` immediately on cold launch, often before the integrator's
    /// `configure()` has run. Flushed from `configure()`.
    private struct PendingTrackMessage {
        let id: String
        let status: DashXGql.TrackMessageStatus
        let timestamp: String
    }
    private var _pendingMessageTracking: [PendingTrackMessage] = []

    private init() {
        self.loadIdentity()
    }

    public func setAPNSToken(to: Data) {
        DashXLog.d(tag: #function, "APNS Token is \(to.string)")

        self.apnsToken = to.string
    }

    // https://stackoverflow.com/a/11197770
    private func getDeviceModel() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        return machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
    }

    public func configure(
        withPublicKey publicKey: String,
        baseURI: String? = nil,
        targetEnvironment: String? = nil,
        libraryInfo: LibraryInfo? = nil
    ) {
        if let baseURI = baseURI {
            Network.shared.setBaseURI(to: baseURI)
        }

        if let targetEnvironment = targetEnvironment {
            ConfigInterceptor.shared.targetEnvironment = targetEnvironment
        }

        if let libraryInfo = libraryInfo {
            SystemContext.shared.setLibraryInfo(libraryInfo: libraryInfo)
        }

        // Last: a public key is what marks the SDK configured, so whatever sees it, such as a
        // deferred subscribe or the lifecycle launch check, also sees the rest of the configuration.
        ConfigInterceptor.shared.publicKey = publicKey

        flushPendingMessageTracking()
        EventQueue.shared.flush()
        subscribeIfDeferred()
        LiveNotificationRuntime.stateDidChange()

        // Durable wakeup for the ad-info backfill: `AdvertisingMonitor.init()`
        // skips notifying the client (dispatch_once deadlock), and when ATT
        // was resolved in a prior session the prompt-completion path doesn't
        // fire either — without this call, a stale `SUBSCRIBED_AD_INFO_VERSION`
        // would linger until the FCM token rotates.
        refreshSubscriptionDeviceInfo()

        DashXApplicationLifecycleCallbacks.instance.observeForeground()
    }

    /// Drains the pre-configure trackMessage buffer. Called from `configure()`
    /// once `ConfigInterceptor.shared.publicKey` is set. Each buffered event
    /// goes through the normal `trackMessage` path — which now sees the
    /// public key and fires the Apollo request for real.
    private func flushPendingMessageTracking() {
        stateLock.lock()
        let pending = _pendingMessageTracking
        _pendingMessageTracking = []
        stateLock.unlock()
        guard !pending.isEmpty else { return }
        DashXLog.d(tag: #function, "Flushing \(pending.count) buffered trackMessage event(s) after configure()")
        for item in pending {
            trackMessage(item.id, item.status, item.timestamp, completion: nil)
        }
    }

    public func setFCMToken(to: String) {
        DashXLog.d(tag: #function, "FCM Token is \(to)")
        // A subscribe deferring for want of this token either sees it, or is still pending when
        // `subscribeIfDeferred` checks.
        self.fcmToken = to
        subscribeIfDeferred()
    }

    /// Sends `Application Installed` / `Application Updated` / `Application Opened` now, then
    /// `Application Opened` and `Application Backgrounded` on every foreground / background
    /// transition. Idempotent.
    public func enableLifecycleTracking() {
        DashXApplicationLifecycleCallbacks.instance.enable()
    }

    /// Sends `$screen` each time a view controller appears. Idempotent.
    public func enableScreenTracking() {
        DashXScreenTracking.enable()
    }

    // MARK: - Ad Tracking

    // Ad-tracking affects two keys under the systemContext object of every event:
    //
    // device.adTrackingEnabled
    // device.advertisingId
    // DashX will attempt to request IDFA permissions
    public func enableAdTracking() {
        self.isAdTrackingRequested = true
    }

    // MARK: - User Management

    private func loadIdentity() {
        let preferences = UserDefaults.standard
        let uid = preferences.string(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_UID)
        let token = preferences.string(forKey: Constants.USER_PREFERENCES_KEY_IDENTITY_TOKEN)
        let storedAnonymousUid = preferences.string(forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_ANONYMOUS_UID)
        stateLock.lock()
        _account.uid = uid
        _account.anonymousUid = storedAnonymousUid ?? UUID().uuidString
        _account.identityToken = token
        if storedAnonymousUid == nil {
            markIdentityUnsavedLocked()
        }
        stateLock.unlock()
        if storedAnonymousUid == nil {
            // Saved once `init` returns: a write here posts `didChangeNotification` inside the
            // initializer of `instance`, and an observer that touches it would re-enter it and trap.
            DispatchQueue.global(qos: .utility).async { self.persistIdentityPending() }
        }
    }

    /// - no identity yet: waiting conversations connect, whether a uid, a token or both arrive
    /// - same uid and token: no-op
    /// - same uid, nil token while one is held: no-op (`reset()` clears it)
    /// - same uid, new token: chat sessions survive, the socket is recycled
    /// - different uid, including nil: the previous identity's chat work ends. Without a uid nothing
    ///   ties two tokens to one user, so any later change of a token-only identity ends it too.
    public func setIdentity(uid: String?, token: String?) {
        identityTransition { afterwards in
            let current = account
            if current.uid == uid && current.identityToken == token { return }
            if let currentUid = current.uid, currentUid == uid, token == nil, current.identityToken != nil {
                DashXLog.d(tag: #function, "Keeping the held identity token for the current uid")
                return
            }

            let isActivation = current.uid == nil && current.identityToken == nil && (uid != nil || token != nil)
            let isRefresh = current.uid != nil && current.uid == uid

            if isActivation || isRefresh {
                // Same identity: the session generation is unchanged so in-flight work survives.
                stateLock.lock()
                _account.uid = uid
                _account.identityToken = token
                _account.tokenEpoch += 1
                // Awaiting retries get this token; the in-flight load is stale under the new epoch.
                let superseded = _tokenLoadInFlight
                _tokenLoadInFlight = nil
                markIdentityUnsavedLocked()
                notifyIdentityChangedLocked()
                stateLock.unlock()
                if let superseded { afterwards.append { superseded.complete(token) } }
            } else {
                endIdentitySession(afterwards: &afterwards) {
                    commitAccountLocked {
                        $0.uid = uid
                        $0.identityToken = token
                        $0.sessionGeneration += 1
                        $0.tokenEpoch += 1
                    }
                    notifyIdentityChangedLocked()
                }
            }
        }
    }

    /// Mutates the identity and marks it unsaved. Call with `stateLock` held; `identityTransition`
    /// saves it once its locks are released.
    @discardableResult
    func commitAccountLocked(_ transform: (inout AccountSnapshot) -> Void) -> AccountSnapshot {
        transform(&_account)
        markIdentityUnsavedLocked()
        return _account
    }

    /// Call with `stateLock` held, in the hold that changes the uid, anonymous uid or token, then
    /// call `persistIdentityPending()` once every lock is released.
    func markIdentityUnsavedLocked() {
        _isIdentityUnsaved = true
        LiveNotificationRuntime.stateDidChange()
    }

    /// Writes the latest uid, anonymous uid and token to `UserDefaults` with no lock held: a write posts
    /// `UserDefaults.didChangeNotification` synchronously, and an observer may call back into the
    /// SDK. One caller writes at a time and writes again when the identity changed during its write,
    /// so the disk ends at the latest identity and a provider install cannot land behind `reset()`.
    /// A caller that finds a write under way leaves its identity to it.
    func persistIdentityPending() {
        while true {
            stateLock.lock()
            guard _isIdentityUnsaved, !_isPersistingIdentity else {
                stateLock.unlock()
                return
            }
            _isIdentityUnsaved = false
            _isPersistingIdentity = true
            let identity = _account
            stateLock.unlock()

            // A nil value removes the key.
            let preferences = UserDefaults.standard
            preferences.set(identity.uid, forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_UID)
            preferences.set(identity.anonymousUid, forKey: Constants.USER_PREFERENCES_KEY_ACCOUNT_ANONYMOUS_UID)
            preferences.set(identity.identityToken, forKey: Constants.USER_PREFERENCES_KEY_IDENTITY_TOKEN)

            stateLock.lock()
            _isPersistingIdentity = false
            stateLock.unlock()
        }
    }

    @available(*, deprecated, message: "Use identify(options:) instead")
    public func identify(withOptions: NSDictionary?) throws {
        guard let dict = withOptions as? [String: String] else {
            throw DashXClientError.noArgsInIdentify
        }
        identify(options: dict)
    }

    public func identify(options: [String: String], completion: ((Result<Void, Error>) -> Void)? = nil) {
        let uid = options[UserAttributes.UID] ?? self.accountUid
        let anonymousUid = options[UserAttributes.ANONYMOUS_UID] ?? self.accountAnonymousUid

        let identifyAccountInput = DashXGql.IdentifyAccountInput(
            uid: uid ?? .null,
            anonymousUid: anonymousUid ?? .null,
            email: options[UserAttributes.EMAIL] ?? .null,
            phone: options[UserAttributes.PHONE] ?? .null,
            name: options[UserAttributes.NAME] ?? .null,
            firstName: options[UserAttributes.FIRST_NAME] ?? .null,
            lastName: options[UserAttributes.LAST_NAME] ?? .null
        )

        let identifyAccountMutation = DashXGql.IdentifyAccountMutation(input: identifyAccountInput)

        Network.shared.apollo.perform(mutation: identifyAccountMutation) { result in
            switch result {
            case .success(let graphQLResult):
                if let errors = graphQLResult.errors, !errors.isEmpty {
                    DashXLog.e(tag: #function, "GraphQL errors during identify(): \(errors)")
                    if let completion {
                        DispatchQueue.main.async { completion(.failure(DashXClientError.fromGraphQL(errors))) }
                    }
                    return
                }
                DashXLog.d(tag: #function, "Sent identify with \(String(describing: graphQLResult))")
                if let completion {
                    DispatchQueue.main.async { completion(.success(())) }
                }
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during identify(): \(error)")
                if let completion {
                    DispatchQueue.main.async { completion(.failure(DashXClientError.networkError(underlying: error))) }
                }
            }
        }
    }

    public func reset() {
        unsubscribe()

        // Guard against an in-flight subscribe mutation landing after the
        // identity rotation below — `unsubscribe()` may have early-returned
        // when there was no saved FCM token, so its own bump may not have run.
        self.bumpSubscribeGeneration()
        self.clearSubscriptionDeviceInfoRefreshPending()

        let preferences = UserDefaults.standard

        preferences.removeObject(forKey: Constants.USER_PREFERENCES_KEY_FCM_TOKEN)
        preferences.removeObject(forKey: Constants.USER_PREFERENCES_KEY_SUBSCRIBED_AD_INFO_VERSION)

        let anonymousUid = UUID().uuidString
        // The unsubscribe above captured the outgoing account identifiers and FCM token.
        identityTransition { afterwards in
            endIdentitySession(afterwards: &afterwards) {
                commitAccountLocked {
                    $0.uid = nil
                    $0.identityToken = nil
                    $0.anonymousUid = anonymousUid
                    $0.sessionGeneration += 1
                }
                // In the identity's `stateLock` hold, so a new event gets both or neither.
                campaignSession.end(persist: false)
                notifyIdentityChangedLocked()
                setConnectionStateLocked(.idle)
            }
            // Writing UserDefaults posts its change notification synchronously; an observer must not find a lock held.
            afterwards.append { self.campaignSession.persistPending() }
        }
        self.isAdTrackingRequested = false
    }

    // MARK: - Analytics

    /// Tracks an analytics event. When offline or on transport/GraphQL failure, the event may be persisted for retry.
    public func track(_ event: String, withData: [String: Any]? = nil) {
        trackLive(event, withData: withData)
    }

    /// A new event with the identity, time and campaign it is tracked with.
    struct LiveEvent {
        let name: String
        let data: [String: Any]?
        let accountUid: String?
        let accountAnonymousUid: String?
        let occurredAt: Date
        let campaign: DashXCampaign?
    }

    /// Tracks a new event. The identity, time and campaign are read in one `stateLock` hold, the one
    /// `reset()` ends the campaign in, so an event never pairs one identity with another's campaign.
    /// A non-nil `newCampaign` replaces the session's first, so the event carries the campaign it sets.
    private func trackLive(_ event: String, withData: [String: Any]?, settingCampaign newCampaign: DashXCampaign? = nil) {
        stateLock.lock()
        let occurredAt = Date()
        let campaign: DashXCampaign?
        if let newCampaign {
            campaignSession.set(newCampaign, at: occurredAt, persist: false)
            campaign = newCampaign
        } else {
            campaign = campaignSession.touch(occurredAt, persist: false)
        }
        let live = LiveEvent(
            name: event,
            data: withData,
            accountUid: _account.uid,
            accountAnonymousUid: _account.anonymousUid,
            occurredAt: occurredAt,
            campaign: campaign
        )
        let sendLive = _liveEventSender
        stateLock.unlock()
        campaignSession.persistPending()

        if let sendLive {
            sendLive(live)
            return
        }
        // Building the payload reads device state, so it runs off the caller's (often the main) thread.
        trackQueue.async {
            self.sendTrack(
                live.name,
                withData: live.data,
                accountUid: live.accountUid,
                accountAnonymousUid: live.accountAnonymousUid,
                occurredAt: live.occurredAt,
                campaign: live.campaign,
                completion: nil
            )
        }
    }

    /// The identity an event was queued with.
    struct QueuedIdentity: Equatable {
        let accountUid: String?
        let accountAnonymousUid: String?
    }

    /// A replayed event keeps the identity it was queued with, a nil account uid included: an event
    /// tracked signed out must not be credited to whoever signs in before it is sent. Only an event
    /// queued before identities were stored, with neither id, takes the current identity.
    static func trackIdentity(queued: QueuedIdentity?, current: QueuedIdentity) -> QueuedIdentity {
        guard let queued, queued.accountUid != nil || queued.accountAnonymousUid != nil else { return current }
        return queued
    }

    /// Replays an event from ``EventQueue``; a new event goes through `trackLive`.
    /// - Parameters:
    ///   - queuedIdentity: The identity the event was queued with; see `trackIdentity(queued:current:)`.
    ///   - queuedTimestamp: Wall-clock time when the event was originally enqueued. Preserves the historical timestamp when the queue flushes later.
    ///   - campaign: The session's campaign when the event was tracked; a replayed event keeps the one it was queued with.
    ///   - completion: Called on the main queue with `true` when the server accepted the mutation (no GraphQL errors, non-nil data).
    internal func track(
        _ event: String,
        withData: [String: Any]?,
        queuedIdentity: QueuedIdentity?,
        queuedTimestamp: Date?,
        campaign: DashXCampaign?,
        completion: ((Bool) -> Void)?
    ) {
        // One snapshot read, so the uid and anonymous uid come from the same identity.
        let snapshot = account
        let identity = Self.trackIdentity(
            queued: queuedIdentity,
            current: QueuedIdentity(accountUid: snapshot.uid, accountAnonymousUid: snapshot.anonymousUid)
        )
        let effectiveAccountUid = identity.accountUid
        let effectiveAnonymousUid = identity.accountAnonymousUid
        // Replayed events keep the time they were queued, not the flush time.
        let occurredAt = queuedTimestamp ?? Date()

        // Building the payload reads device state, so it runs off the caller's (often the main) thread.
        trackQueue.async {
            self.sendTrack(
                event,
                withData: withData,
                accountUid: effectiveAccountUid,
                accountAnonymousUid: effectiveAnonymousUid,
                occurredAt: occurredAt,
                campaign: campaign,
                completion: completion
            )
        }
    }

    private func sendTrack(
        _ event: String,
        withData: [String: Any]?,
        accountUid effectiveAccountUid: String?,
        accountAnonymousUid effectiveAnonymousUid: String?,
        occurredAt: Date,
        campaign: DashXCampaign?,
        completion: ((Bool) -> Void)?
    ) {
        guard case .online = NetworkMonitor.shared.connection else {
            DashXLog.d(tag: #function, "Offline — queueing event '\(event)'")
            // When replaying from the disk queue (`completion != nil`), do not enqueue again.
            if completion == nil {
                EventQueue.shared.enqueue(
                    event: event,
                    data: withData,
                    accountUid: effectiveAccountUid,
                    accountAnonymousUid: effectiveAnonymousUid,
                    occurredAt: occurredAt,
                    campaign: campaign
                )
            }
            if let completion {
                DispatchQueue.main.async { completion(false) }
            }
            return
        }

        let systemContext = SystemContext.shared.getSystemContextInput(campaign: campaign)
        let dataJSON: GraphQLNullable<DashXGql.JSON>
        if let dict = withData {
            dataJSON = .some(Self.toJSONScalar(dict))
        } else {
            dataJSON = .null
        }

        let timestamp = Self.trackTimestampFormatter.string(from: occurredAt)

        let trackEventInput = DashXGql.TrackEventInput(
            event: event,
            accountUid: effectiveAccountUid.map { .some($0) } ?? .null,
            accountAnonymousUid: effectiveAnonymousUid.map { .some($0) } ?? .null,
            data: dataJSON,
            timestamp: .some(timestamp),
            systemContext: .some(systemContext)
        )

        DashXLog.d(tag: #function, "Calling track with \(trackEventInput)")

        let trackEventMutation = DashXGql.TrackEventMutation(input: trackEventInput)

        Network.shared.apollo.perform(mutation: trackEventMutation) { result in
            switch result {
            case .success(let graphQLResult):
                if let errors = graphQLResult.errors, !errors.isEmpty {
                    DashXLog.e(tag: #function, "GraphQL errors during track(): \(errors)")
                    self.handleTrackFailure(
                        event: event,
                        withData: withData,
                        accountUid: effectiveAccountUid,
                        accountAnonymousUid: effectiveAnonymousUid,
                        occurredAt: occurredAt,
                        campaign: campaign,
                        completion: completion
                    )
                    return
                }
                guard graphQLResult.data != nil else {
                    DashXLog.e(tag: #function, "track() succeeded but response data is nil")
                    self.handleTrackFailure(
                        event: event,
                        withData: withData,
                        accountUid: effectiveAccountUid,
                        accountAnonymousUid: effectiveAnonymousUid,
                        occurredAt: occurredAt,
                        campaign: campaign,
                        completion: completion
                    )
                    return
                }
                DashXLog.d(tag: #function, "Sent track with \(String(describing: graphQLResult.data))")
                if let completion {
                    DispatchQueue.main.async { completion(true) }
                }
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during track(): \(error)")
                self.handleTrackFailure(
                    event: event,
                    withData: withData,
                    accountUid: effectiveAccountUid,
                    accountAnonymousUid: effectiveAnonymousUid,
                    occurredAt: occurredAt,
                    campaign: campaign,
                    completion: completion
                )
            }
        }
    }

    private func handleTrackFailure(
        event: String,
        withData: [String: Any]?,
        accountUid: String?,
        accountAnonymousUid: String?,
        occurredAt: Date,
        campaign: DashXCampaign?,
        completion: ((Bool) -> Void)?
    ) {
        if let completion {
            DispatchQueue.main.async { completion(false) }
        } else {
            EventQueue.shared.enqueue(
                event: event,
                data: withData,
                accountUid: accountUid,
                accountAnonymousUid: accountAnonymousUid,
                occurredAt: occurredAt,
                campaign: campaign
            )
        }
    }

    public func flushEventQueue() {
        EventQueue.shared.flush()
    }

    private func trackMessage(_ id: String, _ messageStatus: DashXGql.TrackMessageStatus, _ timeStamp: String, completion: ((Result<Void, Error>) -> Void)? = nil) {
        // If `configure(withPublicKey:)` hasn't run yet, the Apollo request
        // would go out with no `X-PUBLIC-KEY` header and the backend would
        // reject it with "Permission denied". That's the common case for
        // killed-state push `.clicked` / `.dismissed` tracking — iOS fires
        // `didReceive:` as part of the cold-launch before the integrator's
        // `configure()` runs. Buffer in memory and flush in `configure()`.
        if ConfigInterceptor.shared.publicKey == nil {
            stateLock.lock()
            _pendingMessageTracking.append(PendingTrackMessage(id: id, status: messageStatus, timestamp: timeStamp))
            stateLock.unlock()
            DashXLog.d(tag: #function, "Queued trackMessage(\(messageStatus.rawValue)) until configure()")
            // The only existing caller (DashXAppDelegate hooks + the RN
            // bridge's notification handler) passes `completion: nil`, so
            // there's no one waiting on the result. Silently defer.
            return
        }

        let trackMessageInput = DashXGql.TrackMessageInput(id: id,
                                                           status: GraphQLEnum<DashXGql.TrackMessageStatus>(messageStatus),
                                                           timestamp: timeStamp)

        DashXLog.d(tag: #function, "Calling trackMessage with \(trackMessageInput)")

        let trackMessageMutation = DashXGql.TrackMessageMutation(input: trackMessageInput)

        Network.shared.apollo.perform(mutation: trackMessageMutation) { result in
            switch result {
            case .success(let graphQLResult):
                if let errors = graphQLResult.errors, !errors.isEmpty {
                    DashXLog.e(tag: #function, "GraphQL errors during trackMessage(): \(errors)")
                    if let completion {
                        DispatchQueue.main.async { completion(.failure(DashXClientError.fromGraphQL(errors))) }
                    }
                } else {
                    DashXLog.d(tag: #function, "Sent track Message with \(String(describing: graphQLResult.data))")
                    if let completion {
                        DispatchQueue.main.async { completion(.success(())) }
                    }
                }
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during trackMessage(): \(error)")
                if let completion {
                    DispatchQueue.main.async { completion(.failure(DashXClientError.networkError(underlying: error))) }
                }
            }
        }
    }

    /// Attributes this session's events to a campaign, as the web SDK does with a landing page's utm_*
    /// parameters. The campaign replaces any earlier one and is sent as the event context's `campaign`
    /// until the session ends: 30 minutes without an event, 24 hours after it started, or ``reset()``.
    /// Does nothing when every value is empty.
    public func setCampaign(source: String? = nil, medium: String? = nil, name: String? = nil, term: String? = nil, content: String? = nil) {
        let campaign = DashXCampaign(name: name, source: source, medium: medium, term: term, content: content)
        if !campaign.isEmpty {
            campaignSession.set(campaign, at: Date())
        }
    }

    /// Sets the campaign from `url`'s utm_source, utm_medium, utm_campaign, utm_term and utm_content query
    /// parameters, as ``setCampaign(source:medium:name:term:content:)`` does. Returns `false`, keeping the
    /// current campaign, when the URL has none of them. ``processURL(_:source:forwardToLinkHandler:)`` and
    /// ``trackNotificationNavigation(_:notificationId:)`` set it from their link themselves.
    @discardableResult
    public func setCampaign(from url: URL) -> Bool {
        guard let campaign = DashXCampaign(url: url) else { return false }
        campaignSession.set(campaign, at: Date())
        return true
    }

    /// Stops attributing events to the campaign set by ``setCampaign(source:medium:name:term:content:)`` or ``setCampaign(from:)``.
    public func clearCampaign() {
        campaignSession.clear()
    }

    public func screen(_ screenName: String, withData: [String: Any]? = nil) {
        var properties = withData ?? [:]
        properties["$screen_name"] = screenName
        self.track(Constants.INTERNAL_EVENT_APP_SCREEN_VIEWED, withData: properties)
    }

    // MARK: - Contact Management

    /// Registers this device's FCM token for the current identity. Before `configure()` or the FCM
    /// token, it waits: the subscribe that `configure()` or `setFCMToken(to:)` then runs completes it.
    public func subscribe(completion: ((Result<Void, Error>) -> Void)? = nil) {
        subscribe(onlyIfDeferred: false, completion: completion)
    }

    /// Runs the subscribe that `subscribe` deferred, if it is still pending: `configure()` and
    /// `setFCMToken(to:)` call it. The pending check and its claim share one hold with the deferral
    /// and with `unsubscribe()`'s cancellation, so a cancelled subscribe never runs and two triggers
    /// run it once.
    func subscribeIfDeferred() {
        subscribe(onlyIfDeferred: true, completion: nil)
    }

    private func subscribe(onlyIfDeferred: Bool, completion: ((Result<Void, Error>) -> Void)?) {
        // Defer until configure() runs and the FCM token arrives. Without this, an early subscribe
        // (e.g. setFCMToken arriving before JS has called configure() in a React Native app) fires
        // the Apollo mutation with no public key header and the contact is silently never
        // registered. Checked in one hold with the deferral, so `configure()` and `setFCMToken(to:)`
        // either see it or are seen.
        stateLock.lock()
        if onlyIfDeferred && !_mustSubscribe {
            stateLock.unlock()
            return
        }
        let isConfigured = ConfigInterceptor.shared.publicKey != nil
        guard isConfigured, let fcmToken = _fcmToken else {
            _mustSubscribe = true
            if let completion {
                _deferredSubscribeCompletions.append(completion)
            }
            stateLock.unlock()
            DashXLog.d(tag: #function, isConfigured
                ? "'subscribe' called without fcmToken; deferring"
                : "'subscribe' called before configure(); deferring")
            return
        }
        _mustSubscribe = false
        let completions = _deferredSubscribeCompletions + (completion.map { [$0] } ?? [])
        _deferredSubscribeCompletions = []
        // One snapshot, so the uid and anonymous uid come from the same identity.
        let identity = _account
        let sender = _subscribeSender
        stateLock.unlock()
        let completion: ((Result<Void, Error>) -> Void)? = completions.isEmpty
            ? nil
            : { result in completions.forEach { $0(result) } }

        guard let anonymousUid = identity.anonymousUid else {
            DashXLog.d(tag: #function, "'subscribe' called without accountAnonymousUid; returning...")
            if let completion {
                DispatchQueue.main.async {
                    completion(.failure(DashXClientError.customError(message: "No anonymous uid; call configure() before subscribe()")))
                }
            }
            return
        }

        let preferences = UserDefaults.standard
        let fcmTokenKey = Constants.USER_PREFERENCES_KEY_FCM_TOKEN
        let libraryVersionKey = Constants.USER_PREFERENCES_KEY_SUBSCRIBED_LIBRARY_VERSION

        // Cache-hit gate. Skip only when both token AND library version match —
        // otherwise an SDK upgrade never refreshes `metadata.library` and
        // long-lived users stay on the legacy delivery path. Ad-info version
        // is gated separately by `refreshSubscriptionDeviceInfo` so a pending
        // ATT prompt can't block normal subscribe flow.
        if preferences.string(forKey: fcmTokenKey) == fcmToken,
           preferences.string(forKey: libraryVersionKey) == Constants.PACKAGE_VERSION
        {
            DashXLog.d(tag: #function, "Already subscribed: \(fcmToken)")
            if let completion {
                DispatchQueue.main.async { completion(.success(())) }
            }
            return
        }

        if let sender {
            sender(identity.uid, anonymousUid, fcmToken)
            if let completion {
                DispatchQueue.main.async { completion(.success(())) }
            }
            return
        }
        runSubscribeMutation(
            token: fcmToken,
            accountUid: identity.uid,
            anonymousUid: anonymousUid,
            isAdInfoRefresh: false,
            completion: completion
        )
    }

    /// Drops a subscribe still waiting for `configure()` or the FCM token: `unsubscribe()`, and
    /// `reset()` through it, sign this device out, so neither may subscribe it later. Its callers
    /// get `.sessionEnded`.
    private func cancelDeferredSubscribe() {
        stateLock.lock()
        _mustSubscribe = false
        let completions = _deferredSubscribeCompletions
        _deferredSubscribeCompletions = []
        stateLock.unlock()
        guard !completions.isEmpty else { return }
        DispatchQueue.main.async {
            completions.forEach { $0(.failure(DashXClientError.sessionEnded)) }
        }
    }

    /// Backfills `device_advertising_uid` + `is_device_ad_tracking_enabled`
    /// onto the existing contact row once the ATT decision settles. No-op
    /// when the SDK isn't configured, unsubscribe is in flight, there's no
    /// saved FCM token, ATT is unresolved, the version marker is current,
    /// or another refresh is already running (in which case the pending
    /// latch re-fires it on release).
    internal func refreshSubscriptionDeviceInfo() {
        if isUnsubscribeInFlight { return }
        guard ConfigInterceptor.shared.publicKey != nil else { return }
        if !AdvertisingMonitor.shared.hasAdInfoBeenResolved { return }
        let preferences = UserDefaults.standard
        guard let savedToken = preferences.string(
            forKey: Constants.USER_PREFERENCES_KEY_FCM_TOKEN
        ) else { return }
        // Skip when the in-memory token has rotated past the persisted one —
        // a normal `subscribe()` is in flight to re-register, and backfilling
        // the OLD contact would undo the stale-token cleanup this work
        // enforces. Nil `fcmToken` (configure-time) is fine to proceed.
        if let currentToken = self.fcmToken, currentToken != savedToken { return }
        // One snapshot, so the uid and anonymous uid come from the same identity.
        let identity = account
        guard let anonymousUid = identity.anonymousUid else { return }
        let syncedAdInfoVersion = preferences.string(
            forKey: Constants.USER_PREFERENCES_KEY_SUBSCRIBED_AD_INFO_VERSION
        )
        if syncedAdInfoVersion == Constants.PACKAGE_VERSION { return }
        if !claimSubscriptionDeviceInfoRefreshSlot() {
            setSubscriptionDeviceInfoRefreshPending()
            return
        }

        DashXLog.d(tag: #function, "Backfilling advertising info for existing subscription.")
        runSubscribeMutation(
            token: savedToken,
            accountUid: identity.uid,
            anonymousUid: anonymousUid,
            isAdInfoRefresh: true,
            completion: nil
        )
    }

    /// Shared mutation runner for `subscribe()` and `refreshSubscriptionDeviceInfo()`.
    /// Callers handle their own preflight gates; this always issues the mutation
    /// and commits cache markers only when `subscribeGeneration` still matches.
    private func runSubscribeMutation(
        token: String,
        accountUid: String?,
        anonymousUid: String,
        isAdInfoRefresh: Bool,
        completion: ((Result<Void, Error>) -> Void)?
    ) {
        let gen = self.subscribeGeneration

        let preferences = UserDefaults.standard
        let fcmTokenKey = Constants.USER_PREFERENCES_KEY_FCM_TOKEN
        let libraryVersionKey = Constants.USER_PREFERENCES_KEY_SUBSCRIBED_LIBRARY_VERSION
        let adInfoVersionKey = Constants.USER_PREFERENCES_KEY_SUBSCRIBED_AD_INFO_VERSION

        var appDict: [String: AnyHashable] = [:]
        if let identifier = Bundle.main.bundleIdentifier {
            appDict["identifier"] = identifier
        }
        if let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String {
            appDict["name"] = appName
        }
        if let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            appDict["version"] = appVersion
        }
        let metadata: [String: AnyHashable] = [
            "app": appDict,
            "library": [
                "name": Constants.LIBRARY_NAME,
                "version": Constants.PACKAGE_VERSION,
            ] as [String: AnyHashable],
        ]

        let userAgent = userAgentString()
        let advertisingId = AdvertisingMonitor.shared.advertisingId
        let subscribeContactInput = DashXGql.SubscribeContactInput(
            accountUid: accountUid.map { .some($0) } ?? .null,
            accountAnonymousUid: .some(anonymousUid),
            name: .some(UIDevice.current.model),
            kind: GraphQLEnum<DashXGql.ContactKind>(.ios),
            value: token,
            userAgent: userAgent.isEmpty ? .null : .some(userAgent),
            osName: .some(UIDevice.current.systemName),
            osVersion: .some(UIDevice.current.systemVersion),
            deviceModel: .some(self.getDeviceModel()),
            deviceManufacturer: .some("Apple"),
            deviceUid: (UIDevice.current.identifierForVendor?.uuidString).map { .some($0) } ?? .null,
            deviceAdvertisingUid: advertisingId.isEmpty ? .null : .some(advertisingId),
            isDeviceAdTrackingEnabled: .some(AdvertisingMonitor.shared.adTrackingEnabled),
            metadata: .some(DashXGql.JSON(metadata))
        )

        DashXLog.d(tag: #function, "Calling subscribe with \(subscribeContactInput)")

        let subscribeContactMutation = DashXGql.SubscribeContactMutation(input: subscribeContactInput)

        Network.shared.apollo.perform(mutation: subscribeContactMutation) { result in
            defer {
                if isAdInfoRefresh {
                    self.releaseSubscriptionDeviceInfoRefreshSlot()
                    // Re-fire if an ATT-state change latched a pending request
                    // during this round-trip. Invalidate the version marker
                    // first so the re-run doesn't short-circuit on the
                    // (now-stale) version the success branch just wrote.
                    if self.consumeSubscriptionDeviceInfoRefreshPending() {
                        UserDefaults.standard.removeObject(
                            forKey: Constants.USER_PREFERENCES_KEY_SUBSCRIBED_AD_INFO_VERSION
                        )
                        self.refreshSubscriptionDeviceInfo()
                    }
                }
            }
            switch result {
            case .success(let graphQLResult):
                if let errors = graphQLResult.errors, !errors.isEmpty {
                    DashXLog.e(tag: #function, "Encountered GraphQL errors during subscribe(): \(errors)")
                    if let completion {
                        DispatchQueue.main.async { completion(.failure(DashXClientError.fromGraphQL(errors))) }
                    }
                    return
                }
                if graphQLResult.data != nil {
                    // Generation guard: only commit the local cache if no
                    // unsubscribe/reset has bumped the generation while this
                    // mutation was in flight. Without this, a late-arriving
                    // subscribe response would resurrect the FCM token /
                    // library-version markers that unsubscribe just cleared
                    // — leaving the SDK locally convinced it's subscribed
                    // while the backend has revoked the contact.
                    if self.subscribeGeneration == gen {
                        preferences.set(graphQLResult.data?.subscribeContact.value, forKey: fcmTokenKey)
                        preferences.set(Constants.PACKAGE_VERSION, forKey: libraryVersionKey)
                        // Hold off committing the ad-info marker until ATT has
                        // resolved; otherwise a future post-ATT refresh would
                        // short-circuit on a version match for empty/placeholder IDFA.
                        if AdvertisingMonitor.shared.hasAdInfoBeenResolved {
                            preferences.set(Constants.PACKAGE_VERSION, forKey: adInfoVersionKey)
                        }
                        DashXLog.d(tag: #function, "Sent subscribe with \(String(describing: graphQLResult))")
                    } else {
                        DashXLog.d(tag: #function, "Subscribe response stale; skipping local cache write.")
                    }
                    if let completion {
                        DispatchQueue.main.async { completion(.success(())) }
                    }
                } else {
                    DashXLog.e(tag: #function, "subscribe() returned no data")
                    if let completion {
                        DispatchQueue.main.async { completion(.failure(DashXClientError.customError(message: "subscribe() returned no data"))) }
                    }
                }
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during subscribe(): \(error)")
                if let completion {
                    DispatchQueue.main.async { completion(.failure(DashXClientError.networkError(underlying: error))) }
                }
            }
        }
    }

    public func unsubscribe(completion: ((Result<Bool, Error>) -> Void)? = nil) {
        cancelDeferredSubscribe()
        let preferences = UserDefaults.standard
        let fcmTokenKey = Constants.USER_PREFERENCES_KEY_FCM_TOKEN
        let savedToken = preferences.string(forKey: fcmTokenKey)

        guard let token = savedToken else {
            // No FCM token stored locally — nothing to tell the backend about.
            // Surface this as `success: false` (same semantics as the
            // backend's "no matching contact" path) so callers waiting on the
            // completion don't hang. Before this change, completion was
            // silently dropped here.
            DashXLog.d(tag: #function, "unsubscribe() called without subscribing first")
            if let completion {
                DispatchQueue.main.async { completion(.success(false)) }
            }
            return
        }

        guard let anonymousUid = self.accountAnonymousUid else {
            // Distinct from the no-saved-token guard above. Missing
            // `accountAnonymousUid` is a "shouldn't happen after configure()"
            // SDK-state problem — `loadIdentity()` always sets one when the
            // client is created and the property is never written to
            // nil from anywhere else. If we hit this, the SDK was used
            // before `configure()` ran, so surface that as a real error
            // rather than squashing it into `success: false` (which is
            // reserved for the "no matching contact" non-error outcome).
            DashXLog.d(tag: #function, "'unsubscribe' called without accountAnonymousUid; returning...")
            if let completion {
                DispatchQueue.main.async {
                    completion(.failure(DashXClientError.customError(
                        message: "unsubscribe() called before configure() — no anonymous UID available"
                    )))
                }
            }
            return
        }

        // Snapshot the current accountUid alongside `token` and `anonymousUid`
        // so the closure below uses the identity at unsubscribe-call time.
        // Without this snapshot, the mutation reads `self.accountUid` lazily
        // inside the deleteToken callback — and if `reset()` (which calls
        // unsubscribe and then immediately wipes `self.accountUid`) is in
        // flight, the mutation would send `accountUid: null` and the backend
        // would fail to match a contact created during an identified session.
        let uidSnapshot = self.accountUid

        // Bump generation + claim the in-flight flag BEFORE clearing local
        // state. An in-flight subscribe response now sees the mismatch and
        // skips its cache write; a `refreshSubscriptionDeviceInfo` triggered
        // by an ATT completion landing in this window short-circuits on the
        // flag instead of re-subscribing a contact we're tearing down.
        self.bumpSubscribeGeneration()
        self.isUnsubscribeInFlight = true
        self.clearSubscriptionDeviceInfoRefreshPending()

        // Clear local cache eagerly so subscribe() on re-login isn't blocked
        // by a stale match if the server call fails.
        preferences.removeObject(forKey: fcmTokenKey)
        preferences.removeObject(forKey: Constants.USER_PREFERENCES_KEY_SUBSCRIBED_LIBRARY_VERSION)
        preferences.removeObject(forKey: Constants.USER_PREFERENCES_KEY_SUBSCRIBED_AD_INFO_VERSION)

        let performUnsubscribe = {
            let unsubscribeContactInput = DashXGql.UnsubscribeContactInput(
                accountUid: uidSnapshot.map { .some($0) } ?? .null,
                accountAnonymousUid: .some(anonymousUid),
                value: token
            )

            DashXLog.d(tag: #function, "Calling unsubscribe with \(unsubscribeContactInput)")

            let unsubscribeContactMutation = DashXGql.UnsubscribeContactMutation(input: unsubscribeContactInput)

            Network.shared.apollo.perform(mutation: unsubscribeContactMutation) { result in
                defer { self.isUnsubscribeInFlight = false }
                switch result {
                case .success(let graphQLResult):
                    if let errors = graphQLResult.errors, !errors.isEmpty {
                        DashXLog.e(tag: #function, "Encountered GraphQL errors during unsubscribe(): \(errors)")
                        if let completion {
                            DispatchQueue.main.async { completion(.failure(DashXClientError.fromGraphQL(errors))) }
                        }
                        return
                    }
                    // `success: false` is a valid non-error outcome meaning
                    // "no matching contact found to unsubscribe" — surface it
                    // to callers verbatim. Default to `false` if the response
                    // unexpectedly omits the field (shouldn't happen per
                    // schema, defensive).
                    let success = graphQLResult.data?.unsubscribeContact.success ?? false
                    DashXLog.d(tag: #function, "Sent unsubscribe (success=\(success))")
                    if let completion {
                        DispatchQueue.main.async { completion(.success(success)) }
                    }
                case .failure(let error):
                    DashXLog.e(tag: #function, "Encountered an error during unsubscribe(): \(error)")
                    if let completion {
                        DispatchQueue.main.async { completion(.failure(DashXClientError.networkError(underlying: error))) }
                    }
                }
            }
        }

        #if canImport(FirebaseMessaging)
        Messaging.messaging().deleteToken { _ in performUnsubscribe() }
        #else
        performUnsubscribe()
        #endif
    }

    // MARK: - Preferences

    public func fetchStoredPreferences(
        completion: @escaping (Result<[String: Any?], Error>) -> Void
    ) {
        guard let uid = self.accountUid else {
            completion(.failure(DashXClientError.notIdentified))
            return
        }

        let fetchStoredPreferencesInput = DashXGql.FetchStoredPreferencesInput(
            accountUid: uid
        )

        DashXLog.d(tag: #function, "Calling fetchStoredPreferences with \(fetchStoredPreferencesInput)")

        let fetchStoredPreferencesQuery = DashXGql.FetchStoredPreferencesQuery(input: fetchStoredPreferencesInput)

        Network.shared.apollo.fetch(query: fetchStoredPreferencesQuery, cachePolicy: .fetchIgnoringCacheData) { result in
            switch result {
            case .success(let graphQLResult):
                if let errors = graphQLResult.errors, !errors.isEmpty {
                    DashXLog.e(tag: #function, "Encountered GraphQL errors during fetchStoredPreferences(): \(errors)")
                    completion(.failure(DashXClientError.fromGraphQL(errors)))
                    return
                }

                if let data = graphQLResult.data {
                    let jsonDict = data.fetchStoredPreferences.preferenceData
                    DashXLog.d(tag: #function, "Sent fetchStoredPreferences with \(jsonDict)")
                    completion(.success(Self.fromJSONScalar(jsonDict)))
                }
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during fetchStoredPreferences(): \(error)")
                completion(.failure(error))
            }
        }
    }

    @available(*, deprecated, message: "Use fetchStoredPreferences(completion:) or async overload instead")
    public func fetchStoredPreferences(
        successCallback: @escaping (Any?) -> Void,
        failureCallback: @escaping (Error) -> Void
    ) {
        fetchStoredPreferences { result in
            switch result {
            case .success(let value): successCallback(value)
            case .failure(let error): failureCallback(error)
            }
        }
    }

    public func saveStoredPreferences(
        preferenceData: [String: Any],
        completion: @escaping (Result<Bool, Error>) -> Void
    ) {
        guard let uid = self.accountUid else {
            completion(.failure(DashXClientError.notIdentified))
            return
        }

        let saveStoredPreferencesInput = DashXGql.SaveStoredPreferencesInput(
            accountUid: uid,
            preferenceData: Self.toJSONScalar(preferenceData)
        )

        DashXLog.d(tag: #function, "Calling saveStoredPreferences with \(saveStoredPreferencesInput)")

        let saveStoredPreferencesMutation = DashXGql.SaveStoredPreferencesMutation(input: saveStoredPreferencesInput)

        Network.shared.apollo.perform(mutation: saveStoredPreferencesMutation) { result in
            switch result {
            case .success(let graphQLResult):
                let success = graphQLResult.data?.saveStoredPreferences.success ?? false
                DashXLog.d(tag: #function, "Sent saveStoredPreferences with success=\(success)")
                completion(.success(success))
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during saveStoredPreferences(): \(error)")
                completion(.failure(error))
            }
        }
    }

    @available(*, deprecated, message: "Use saveStoredPreferences(preferenceData:completion:) or async overload instead")
    public func saveStoredPreferences(
        preferenceData: NSDictionary?,
        successCallback: @escaping (Any?) -> Void,
        failureCallback: @escaping (Error) -> Void
    ) {
        guard let dict = preferenceData as? [String: Any] else {
            failureCallback(DashXClientError.customError(message: "Invalid preference data"))
            return
        }
        saveStoredPreferences(preferenceData: dict) { result in
            switch result {
            case .success(let value): successCallback(value)
            case .failure(let error): failureCallback(error)
            }
        }
    }

    // MARK: - Records

    public func fetchRecord(
        urn: String,
        preview: Bool? = nil,
        language: String? = nil,
        fields: [[String: Any]]? = nil,
        include: [[String: Any]]? = nil,
        exclude: [[String: Any]]? = nil,
        completion: @escaping (Result<[String: Any?], Error>) -> Void
    ) {
        let parts = urn.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, UUID(uuidString: parts[1]) != nil else {
            completion(.failure(DashXClientError.customError(message: "URN must be of form: {resource}/{uuid}")))
            return
        }
        let recordId: DashXGql.UUID = parts[1]
        let input = DashXGql.FetchRecordInput(
            recordId: recordId,
            resource: parts[0].isEmpty ? .null : .some(parts[0]),
            preview: preview.map { .some($0) } ?? .null,
            language: language.map { .some($0) } ?? .null,
            fields: fields.map { .some($0.map(Self.toJSONScalar)) } ?? .null,
            include: include.map { .some($0.map(Self.toJSONScalar)) } ?? .null,
            exclude: exclude.map { .some($0.map(Self.toJSONScalar)) } ?? .null
        )
        Network.shared.apollo.fetch(query: DashXGql.FetchRecordQuery(input: input), cachePolicy: .fetchIgnoringCacheData) { result in
            switch result {
            case .success(let graphQLResult):
                if let errors = graphQLResult.errors, !errors.isEmpty {
                    DashXLog.e(tag: #function, "Encountered GraphQL errors during fetchRecord(): \(errors)")
                    completion(.failure(DashXClientError.fromGraphQL(errors)))
                    return
                }
                if let data = graphQLResult.data {
                    DashXLog.d(tag: #function, "Sent fetchRecord with \(String(describing: data))")
                    completion(.success(Self.fromJSONScalar(data.fetchRecord)))
                }
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during fetchRecord(): \(error)")
                completion(.failure(error))
            }
        }
    }

    public func searchRecords(
        resource: String,
        filter: [String: Any]? = nil,
        order: [[String: Any]]? = nil,
        limit: Int? = nil,
        page: Int? = nil,
        preview: Bool? = nil,
        language: String? = nil,
        fields: [[String: Any]]? = nil,
        include: [[String: Any]]? = nil,
        exclude: [[String: Any]]? = nil,
        completion: @escaping (Result<[[String: Any?]], Error>) -> Void
    ) {
        let input = DashXGql.SearchRecordsInput(
            resource: resource,
            filter: filter.map { .some(Self.toJSONScalar($0)) } ?? .null,
            order: order.map { .some($0.map(Self.toJSONScalar)) } ?? .null,
            limit: limit.map { .some($0) } ?? .null,
            page: page.map { .some($0) } ?? .null,
            preview: preview.map { .some($0) } ?? .null,
            language: language.map { .some($0) } ?? .null,
            fields: fields.map { .some($0.map(Self.toJSONScalar)) } ?? .null,
            include: include.map { .some($0.map(Self.toJSONScalar)) } ?? .null,
            exclude: exclude.map { .some($0.map(Self.toJSONScalar)) } ?? .null
        )
        Network.shared.apollo.fetch(query: DashXGql.SearchRecordsQuery(input: input), cachePolicy: .fetchIgnoringCacheData) { result in
            switch result {
            case .success(let graphQLResult):
                if let errors = graphQLResult.errors, !errors.isEmpty {
                    DashXLog.e(tag: #function, "Encountered GraphQL errors during searchRecords(): \(errors)")
                    completion(.failure(DashXClientError.fromGraphQL(errors)))
                    return
                }
                if let data = graphQLResult.data {
                    DashXLog.d(tag: #function, "Sent searchRecords with \(String(describing: data))")
                    completion(.success(data.searchRecords.map(Self.fromJSONScalar)))
                }
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during searchRecords(): \(error)")
                completion(.failure(error))
            }
        }
    }

    // MARK: - File Uploads

    public func uploadAsset(
        fileURL: URL,
        resource: String,
        attribute: String,
        completion: @escaping (Result<AssetResponse, Error>) -> Void
    ) {
        self.prepareAsset(fileURL: fileURL, resource: resource, attribute: attribute) { prepareResult in
            switch prepareResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let prepareAssetResponse):
                guard let urlString = prepareAssetResponse.data?.upload?.url,
                      let assetId = prepareAssetResponse.id,
                      let url = URL(string: urlString)
                else {
                    completion(.failure(DashXClientError.assetIsNotUploaded))
                    return
                }

                var uploadAssetRequest = URLRequest(url: url)
                uploadAssetRequest.httpMethod = HttpMethod.put.rawValue
                uploadAssetRequest.setValue(fileURL.mimeType(), forHTTPHeaderField: Constants.CONTENT_TYPE)
                uploadAssetRequest.setValue(prepareAssetResponse.data?.upload?.headers?[Constants.GCS_ASSET_UPLOAD_HEADER_KEY], forHTTPHeaderField: Constants.GCS_ASSET_UPLOAD_HEADER_KEY)

                do {
                    let fileData = try Data(contentsOf: fileURL)
                    URLSession.shared.uploadTask(with: uploadAssetRequest, from: fileData) { _, response, error in
                        if let error = error {
                            completion(.failure(error))
                            return
                        }
                        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                            completion(.failure(DashXClientError.assetIsNotUploaded))
                            return
                        }
                        self.pollTillAssetIsReady(triesLeft: Self.maxAssetPollRetries, assetId: assetId, completion: completion)
                    }.resume()
                } catch {
                    completion(.failure(error))
                }
            }
        }
    }

    @available(*, deprecated, message: "Use uploadAsset(fileURL:resource:attribute:completion:) or async overload instead")
    public func uploadAsset(
        fileURL: URL,
        resource: String,
        attribute: String,
        successCallback: @escaping (Any?) -> Void,
        failureCallback: @escaping (Error) -> Void
    ) {
        uploadAsset(fileURL: fileURL, resource: resource, attribute: attribute) { result in
            switch result {
            case .success(let value): successCallback(value)
            case .failure(let error): failureCallback(error)
            }
        }
    }

    private func prepareAsset(
        fileURL: URL,
        resource: String,
        attribute: String,
        completion: @escaping (Result<PrepareAssetResponse, Error>) -> Void
    ) {
        let name = fileURL.lastPathComponent
        let mimeType = fileURL.mimeType()
        var size = 0

        do {
            let resources = try fileURL.resourceValues(forKeys: [.fileSizeKey])
            size = resources.fileSize ?? 0
        } catch {
            DashXLog.e(tag: #function, "Unable to get file size \(error)")
        }

        let prepareAssetInput = DashXGql.PrepareAssetInput(
            resource: .some(resource),
            attribute: .some(attribute),
            name: name,
            size: size,
            mimeType: mimeType
        )

        DashXLog.d(tag: #function, "Calling prepareAsset with \(prepareAssetInput)")

        let prepareAssetMutation = DashXGql.PrepareAssetMutation(input: prepareAssetInput)

        Network.shared.apollo.perform(mutation: prepareAssetMutation) { result in
            switch result {
            case .success(let graphQLResult):
                let gqlResult = graphQLResult.data?.prepareAsset
                DashXLog.d(tag: #function, "Sent prepareAsset with \(String(describing: gqlResult))")
                guard let gqlResult else {
                    completion(.failure(DashXClientError.assetIsNotUploaded))
                    return
                }
                // The `data` field comes back as a JSON object (see JSON.swift); bridge
                // it through JSONSerialization → JSONDecoder to populate ResponseAssetData.
                let responseAssetData: ResponseAssetData? = {
                    let anyDict: [String: Any] = (gqlResult.data.asDictionary ?? [:]).mapValues { $0.base }
                    guard let bytes = try? JSONSerialization.data(withJSONObject: anyDict) else { return nil }
                    return try? JSONDecoder().decode(ResponseAssetData.self, from: bytes)
                }()
                let response = PrepareAssetResponse(data: responseAssetData, id: gqlResult.id)
                completion(.success(response))
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during prepareAsset(): \(error)")
                completion(.failure(error))
            }
        }
    }

    /// Maximum number of asset poll attempts and base interval (seconds) for exponential backoff.
    public static var maxAssetPollRetries: Int = 5
    public static var assetPollBaseInterval: TimeInterval = 2.0

    private func pollTillAssetIsReady(
        triesLeft: Int,
        assetId: String,
        completion: @escaping (Result<AssetResponse, Error>) -> Void
    ) {
        self.fetchAsset(assetId: assetId) { result in
            switch result {
            case .success(let response):
                if response.status == "ready" || triesLeft <= 0 {
                    completion(.success(response))
                } else {
                    let attempt = Self.maxAssetPollRetries - triesLeft
                    let delay = Self.assetPollBaseInterval * pow(2.0, Double(attempt))
                    let jitter = Double.random(in: 0...1)
                    let totalDelay = min(delay + jitter, 60)
                    DashXLog.d(tag: "pollTillAssetIsReady", "Retrying in \(String(format: "%.1f", totalDelay))s (attempt \(attempt + 1))")
                    Self.assetPollQueue.asyncAfter(deadline: .now() + totalDelay) {
                        self.pollTillAssetIsReady(triesLeft: triesLeft - 1, assetId: assetId, completion: completion)
                    }
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    public func fetchAsset(
        assetId: String,
        completion: @escaping (Result<AssetResponse, Error>) -> Void
    ) {
        DashXLog.d(tag: #function, "Calling asset with \(assetId)")

        let assetQuery = DashXGql.AssetQuery(id: assetId)

        Network.shared.apollo.fetch(query: assetQuery) { result in
            switch result {
            case .success(let graphQLResult):
                let gqlResult = graphQLResult.data?.asset
                DashXLog.d(tag: #function, "Sent asset with \(String(describing: gqlResult))")
                guard let gqlResult else {
                    completion(.failure(DashXClientError.assetIsNotUploaded))
                    return
                }
                // `data` arrives as a JSON object with the full AssetResponse payload
                // (status + nested asset object). Decode it, then backfill the mux
                // playback URL when only a `playbackIds` array is present.
                let anyDict: [String: Any] = (gqlResult.data.asDictionary ?? [:]).mapValues { $0.base }
                guard let bytes = try? JSONSerialization.data(withJSONObject: anyDict),
                      var response = try? JSONDecoder().decode(AssetResponse.self, from: bytes)
                else {
                    completion(.failure(DashXClientError.assetIsNotUploaded))
                    return
                }
                if var assetData = response.data?.assetData,
                   assetData.url == nil,
                   let id = assetData.playbackIds?.first?.id {
                    assetData.url = generateMuxVideoUrl(playbackId: id)
                    response.data?.assetData = assetData
                }
                completion(.success(response))
            case .failure(let error):
                DashXLog.e(tag: #function, "Encountered an error during asset(): \(error)")
                completion(.failure(error))
            }
        }
    }

    @available(*, deprecated, renamed: "fetchAsset(assetId:completion:)")
    public func asset(
        assetId: String,
        successCallback: @escaping (Any?) -> Void,
        failureCallback: @escaping (Error) -> Void
    ) {
        fetchAsset(assetId: assetId) { result in
            switch result {
            case .success(let value): successCallback(value)
            case .failure(let error): failureCallback(error)
            }
        }
    }

    // MARK: - Request pemissions for Notifications

    /// Request authorization to display notifications.
    ///
    /// - Parameter fallbackToSettings: When `true`, if the user has previously
    ///   determined the permission (granted or denied), opens the system
    ///   notification settings page instead of calling `requestAuthorization`
    ///   (which would be a no-op). Use this to recover users who previously
    ///   granted permission before the SDK started requesting `.timeSensitive`
    ///   — they need to flip the toggle in Settings, since iOS won't add new
    ///   options to an existing grant. Default `false` preserves the original
    ///   ask-once behavior for fresh installs.
    public func requestNotificationPermission(
        fallbackToSettings: Bool = false,
        completion: @escaping (UNAuthorizationStatus) -> ()
    ) {
        // `.timeSensitive` is required for `interruption-level: time-sensitive`
        // payloads to actually bypass Focus / Reduce Interruptions / Scheduled
        // Summary on iOS 15+. Without it, iOS silently downgrades them to
        // standard alerts and the Focus filter still applies — which on iOS
        // 18+ defaults aggressive enough to look like "notification not
        // received" to end users.
        var options: UNAuthorizationOptions = [.alert, .badge, .sound]
        if #available(iOS 15.0, *) {
            options.insert(.timeSensitive)
        }

        guard fallbackToSettings else {
            performAuthorizationRequest(options: options, completion: completion)
            return
        }

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                self.performAuthorizationRequest(options: options, completion: completion)
            } else {
                self.openSystemNotificationSettings()
                self.getNotificationPermissionStatus(completion: completion)
            }
        }
    }

    private func performAuthorizationRequest(
        options: UNAuthorizationOptions,
        completion: @escaping (UNAuthorizationStatus) -> ()
    ) {
        UNUserNotificationCenter.current().requestAuthorization(
            options: options,
            completionHandler: { _, _ in
                self.getNotificationPermissionStatus(completion: completion)
            }
        )
    }

    private func openSystemNotificationSettings() {
        DispatchQueue.main.async {
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(url)
        }
    }

    public func getNotificationPermissionStatus(completion: @escaping (UNAuthorizationStatus) -> ()) {
        UNUserNotificationCenter.current().getNotificationSettings(completionHandler: { settings in
            DispatchQueue.main.async {
                completion(settings.authorizationStatus)
            }
        })
    }

    // MARK: - Track Message

    /// Records a lifecycle event for a DashX-generated push notification.
    /// Takes the public `MessageTrackingEvent` enum rather than the internal
    /// `DashXGql.TrackMessageStatus` so that no Apollo-generated types leak
    /// into the consumer-facing `.swiftinterface`. Called by
    /// `DashXAppDelegate` (delivered / clicked / dismissed) and by the
    /// `@dashx/react-native` bridge for the same purpose.
    public func trackMessage(message: DashXNotificationMessage, event: MessageTrackingEvent, completion: ((Result<Void, Error>) -> Void)? = nil) {
        if let id = message.dashxNotificationId() {
            self.trackMessage(id, event.gqlStatus, ISO8601DateFormatter.timeStamp, completion: completion)
        } else if let completion {
            DispatchQueue.main.async { completion(.failure(DashXClientError.customError(message: "Message does not contain a DashX notification ID"))) }
        }
    }

    // MARK: - Link Handling

    /// Called with the links DashX itself opens: a notification's deep link, and a
    /// ``processURL(_:source:forwardToLinkHandler:)`` call that forwards. A link iOS delivers to the app,
    /// which ``DashXSceneDelegate``, ``handleUserActivity(userActivity:)`` and
    /// ``processConnectionOptions(_:)`` record, never reaches it: the app routes that link itself.
    public var linkHandler: ((URL) -> Void)?

    private var _universalLinkDomains: Set<String> = []
    /// The domains of the app's universal links, as in its Associated Domains entitlement without the
    /// `applinks:` prefix; `*.example.com` matches the subdomains of `example.com`. iOS opens an app's own
    /// universal link in Safari when the app opens it, so ``openLink(_:)`` hands a link on one of these
    /// domains to the app's `scene(_:continue:)` instead. Empty by default.
    public var universalLinkDomains: Set<String> {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _universalLinkDomains }
        set { stateLock.lock(); defer { stateLock.unlock() }; _universalLinkDomains = newValue }
    }

    /// How long a link ``openLink(_:)`` hands back to the app waits to come back through the app's link
    /// handling, where it is not recorded again.
    static let returningLinkTimeout: TimeInterval = 10
    private var _returningLink: (url: URL, expiresAt: Date)?
    /// The link ``processURL(_:source:forwardToLinkHandler:)`` has recorded and is passing to ``linkHandler``.
    private var _forwardingLink: URL?

    /// Records a `Deep Link Opened` analytics event and optionally forwards the URL to ``linkHandler``.
    /// A link with utm_* parameters also sets the campaign, as ``setCampaign(from:)`` does.
    ///
    /// The link ``openLink(_:)`` just handed back to the app was already recorded, so it is neither
    /// recorded nor forwarded again: a handler that forwards it cannot open it without end.
    /// - Parameters:
    ///   - url: The opened deep link.
    ///   - source: Optional attribution (e.g. `universal_link`, `scene_url`, `notification`).
    ///   - forwardToLinkHandler: When `true`, the link is also passed to ``linkHandler``, as for a link the
    ///     app asks DashX to open. Leave it `false` for a link iOS delivered to the app, which the app routes
    ///     itself.
    public func processURL(_ url: URL, source: String? = nil, forwardToLinkHandler: Bool = false) {
        if consumeReturningLink(url) {
            return
        }
        var data: [String: Any] = [
            "url": url.absoluteString,
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ]
        if let source {
            data["source"] = source
        }
        trackLive(Constants.EVENT_DEEP_LINK_OPENED, withData: data, settingCampaign: DashXCampaign(url: url))
        if forwardToLinkHandler {
            let outerLink = swapForwardingLink(url)
            linkHandler?(url)
            swapForwardingLink(outerLink)
        }
    }

    @discardableResult
    private func swapForwardingLink(_ url: URL?) -> URL? {
        stateLock.lock(); defer { stateLock.unlock() }
        let previous = _forwardingLink
        _forwardingLink = url
        return previous
    }

    /// Whether ``processURL(_:source:forwardToLinkHandler:)`` recorded `url` and is passing it to ``linkHandler``.
    func isForwardingLink(_ url: URL) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return _forwardingLink == url
    }

    /// Opens a link DashX opens itself, such as a notification's deep link, on the main queue:
    /// - A universal link on one of ``universalLinkDomains`` goes to the app's `scene(_:continue:)`, or to
    ///   `application(_:continue:restorationHandler:)` in an app without scenes. iOS would open it in Safari.
    /// - A link with one of the app's URL schemes, from its Info.plist `CFBundleURLTypes`, is opened through
    ///   iOS, which delivers it to the app's `scene(_:openURLContexts:)`.
    /// - Any other link opens in the app iOS picks: Safari for a web page.
    ///
    /// `openLink` does not record the link. Called from ``linkHandler`` while
    /// ``processURL(_:source:forwardToLinkHandler:)`` passes it a link it recorded, as
    /// `DashXAppDelegate.handleLink(url:)` is, it keeps the app's link handling from recording the app's own
    /// link again: ``DashXSceneDelegate`` and ``processURL(_:source:forwardToLinkHandler:)`` skip it once,
    /// whether the app records it at once or later, within 10 seconds. Called on its own, it leaves the app's
    /// own link to be recorded when it comes back.
    public func openLink(_ url: URL) {
        let isRecorded = isForwardingLink(url)
        DispatchQueue.main.async {
            let urlSchemes = Self.urlSchemes(in: Bundle.main.infoDictionary)
            let kind = Self.ownLinkKind(of: url, universalLinkDomains: self.universalLinkDomains, urlSchemes: urlSchemes)
            if isRecorded, kind != nil {
                self.expectReturningLink(url)
            }
            if kind == .universalLink {
                if self.continueUserActivity(with: url) { return }
                self.endReturningLink(url)
            }
            UIApplication.shared.open(url, options: [:]) { opened in
                if !opened {
                    self.endReturningLink(url)
                }
            }
        }
    }

    enum OwnLinkKind: Equatable {
        case universalLink
        case customScheme
    }

    /// Whether `url` is one of the app's own links: a web link on one of `universalLinkDomains`, or a link
    /// with one of `urlSchemes`.
    static func ownLinkKind(of url: URL, universalLinkDomains: Set<String>, urlSchemes: Set<String>) -> OwnLinkKind? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        guard scheme == "https" || scheme == "http" else {
            return urlSchemes.contains(scheme) ? .customScheme : nil
        }
        guard let host = url.host?.lowercased() else { return nil }
        let isOwnDomain = universalLinkDomains.contains { domain in
            let domain = domain.lowercased()
            if domain.hasPrefix("*.") {
                return host.hasSuffix(String(domain.dropFirst()))
            }
            return host == domain
        }
        return isOwnDomain ? .universalLink : nil
    }

    /// The URL schemes an Info.plist registers in `CFBundleURLTypes`, lowercased.
    static func urlSchemes(in infoDictionary: [String: Any]?) -> Set<String> {
        let urlTypes = infoDictionary?["CFBundleURLTypes"] as? [[String: Any]] ?? []
        return Set(urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
    }

    /// Hands `url` to the app as a universal link, as iOS does when another app opens one. False when
    /// neither the window scene's delegate nor the app delegate takes universal links.
    private func continueUserActivity(with url: URL) -> Bool {
        let userActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        userActivity.webpageURL = url
        let application = UIApplication.shared
        let windowScenes = application.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let scene = Self.linkScene(among: windowScenes, activationState: \.activationState),
           scene.delegate?.scene?(scene, continue: userActivity) != nil
        {
            return true
        }
        return application.delegate?.application?(application, continue: userActivity, restorationHandler: { _ in }) ?? false
    }

    /// The scene a link belongs in: the active one, else one coming to the foreground, as after a
    /// notification tap, else any.
    static func linkScene<Scene>(among scenes: [Scene], activationState: (Scene) -> UIScene.ActivationState) -> Scene? {
        scenes.first { activationState($0) == .foregroundActive }
            ?? scenes.first { activationState($0) == .foregroundInactive }
            ?? scenes.first
    }

    func expectReturningLink(_ url: URL, until expiresAt: Date = Date().addingTimeInterval(DashXClient.returningLinkTimeout)) {
        stateLock.lock(); defer { stateLock.unlock() }
        _returningLink = (url, expiresAt)
    }

    private func endReturningLink(_ url: URL? = nil) {
        stateLock.lock(); defer { stateLock.unlock() }
        if url == nil || _returningLink?.url == url {
            _returningLink = nil
        }
    }

    /// Whether `url` is the link ``openLink(_:)`` handed back to the app, coming back once before it expires.
    private func consumeReturningLink(_ url: URL) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        guard let returning = _returningLink else { return false }
        guard Date() < returning.expiresAt else {
            _returningLink = nil
            return false
        }
        guard returning.url == url else { return false }
        _returningLink = nil
        return true
    }

    /// Records a `Push Notification Tapped` event for every notification tap, regardless of navigation type.
    /// A deep link or rich landing URL with utm_* parameters sets the campaign first, as ``setCampaign(from:)``
    /// does, so the event carries it even when the app handles the tap itself.
    public func trackNotificationNavigation(_ action: NavigationAction?, notificationId: String?) {
        // A new tap's link must not be taken for the previous tap's link coming back.
        endReturningLink()
        var data: [String: Any] = [
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ]
        var campaignURL: URL?
        if let notificationId {
            data["notification_id"] = notificationId
        }
        switch action {
        case let .deepLink(url):
            data["type"] = "deep_link"
            data["url"] = url.absoluteString
            campaignURL = url
        case let .screen(name, screenData):
            data["type"] = "screen"
            data["screen_name"] = name
            if let screenData {
                data["screen_data"] = screenData
            }
        case let .richLanding(url):
            data["type"] = "rich_landing"
            data["url"] = url.absoluteString
            campaignURL = url
        case let .clickAction(action):
            data["type"] = "click_action"
            data["click_action"] = action
        case nil:
            data["type"] = "default"
        }
        trackLive(
            Constants.EVENT_NOTIFICATION_NAVIGATED,
            withData: data,
            settingCampaign: campaignURL.flatMap(DashXCampaign.init(url:))
        )
    }

    /// Records a universal link (`NSUserActivityTypeBrowsingWeb`) iOS delivered to the app as a
    /// `Deep Link Opened` event, setting the campaign from its utm_* parameters. The app routes the link
    /// itself: it is not passed to ``linkHandler``.
    public func handleUserActivity(userActivity: NSUserActivity?) {
        guard userActivity?.activityType == NSUserActivityTypeBrowsingWeb,
              let url = userActivity?.webpageURL else {
            return
        }
        processURL(url, source: "universal_link", forwardToLinkHandler: false)
    }

    /// Records the links a scene was launched with, as ``DashXSceneDelegate`` records the links a running
    /// app is opened with. Call it from `scene(_:willConnectTo:options:)`, where iOS delivers a link that
    /// launches the app, and route the link yourself: it is not passed to ``linkHandler``.
    public func processConnectionOptions(_ connectionOptions: UIScene.ConnectionOptions) {
        for context in connectionOptions.urlContexts {
            processURL(context.url, source: "scene_url", forwardToLinkHandler: false)
        }
        for userActivity in connectionOptions.userActivities {
            handleUserActivity(userActivity: userActivity)
        }
    }
}

// MARK: - async/await Overloads

extension DashXClient {
    public func fetchStoredPreferences() async throws -> [String: Any?] {
        try await withCheckedThrowingContinuation { continuation in
            fetchStoredPreferences { result in
                continuation.resume(with: result)
            }
        }
    }

    public func saveStoredPreferences(preferenceData: [String: Any]) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            saveStoredPreferences(preferenceData: preferenceData) { result in
                continuation.resume(with: result)
            }
        }
    }

    public func uploadAsset(fileURL: URL, resource: String, attribute: String) async throws -> AssetResponse {
        try await withCheckedThrowingContinuation { continuation in
            uploadAsset(fileURL: fileURL, resource: resource, attribute: attribute) { result in
                continuation.resume(with: result)
            }
        }
    }

    public func fetchAsset(assetId: String) async throws -> AssetResponse {
        try await withCheckedThrowingContinuation { continuation in
            fetchAsset(assetId: assetId) { result in
                continuation.resume(with: result)
            }
        }
    }

    public func requestNotificationPermission(fallbackToSettings: Bool = false) async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            requestNotificationPermission(fallbackToSettings: fallbackToSettings) { status in
                continuation.resume(returning: status)
            }
        }
    }

    public func getNotificationPermissionStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            getNotificationPermissionStatus { status in
                continuation.resume(returning: status)
            }
        }
    }

    public func fetchRecord(
        urn: String,
        preview: Bool? = nil,
        language: String? = nil,
        fields: [[String: Any]]? = nil,
        include: [[String: Any]]? = nil,
        exclude: [[String: Any]]? = nil
    ) async throws -> [String: Any?] {
        try await withCheckedThrowingContinuation { continuation in
            fetchRecord(urn: urn, preview: preview, language: language,
                        fields: fields, include: include, exclude: exclude) {
                continuation.resume(with: $0)
            }
        }
    }

    public func searchRecords(
        resource: String,
        filter: [String: Any]? = nil,
        order: [[String: Any]]? = nil,
        limit: Int? = nil,
        page: Int? = nil,
        preview: Bool? = nil,
        language: String? = nil,
        fields: [[String: Any]]? = nil,
        include: [[String: Any]]? = nil,
        exclude: [[String: Any]]? = nil
    ) async throws -> [[String: Any?]] {
        try await withCheckedThrowingContinuation { continuation in
            searchRecords(resource: resource, filter: filter, order: order, limit: limit, page: page,
                          preview: preview, language: language, fields: fields,
                          include: include, exclude: exclude) {
                continuation.resume(with: $0)
            }
        }
    }

    public func identify(options: [String: String]) async throws {
        try await withCheckedThrowingContinuation { continuation in
            identify(options: options) { result in
                continuation.resume(with: result)
            }
        }
    }

    public func subscribe() async throws {
        try await withCheckedThrowingContinuation { continuation in
            subscribe { result in
                continuation.resume(with: result)
            }
        }
    }

    @discardableResult
    public func unsubscribe() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            unsubscribe { result in
                continuation.resume(with: result)
            }
        }
    }

    // MARK: - JSON / Dict helpers
    //
    // `DashXGql.JSON` is typealiased to `[String: AnyHashable]` (see
    // Sources/DashX/GraphQL/Schema/CustomScalars/JSON.swift) so the scalar lands
    // on the wire as an actual JSON object — the backend resolver for
    // `track_event` (and other inputs) validates `data.is_object()` and rejects
    // stringified JSON. The helpers below coerce between the caller's looser
    // `[String: Any]` / `[String: Any?]` shapes and the scalar's `AnyHashable`
    // shape, silently dropping values that can't be hashed.

    static func toJSONScalar(_ dict: [String: Any]) -> DashXGql.JSON {
        let hashableDict: [String: AnyHashable] = dict.reduce(into: [:]) { acc, pair in
            if let hashable = pair.value as? AnyHashable {
                acc[pair.key] = hashable
            }
        }
        return DashXGql.JSON(hashableDict)
    }

    static func fromJSONScalar(_ json: DashXGql.JSON) -> [String: Any?] {
        (json.asDictionary ?? [:]).mapValues { $0.base }
    }
}
