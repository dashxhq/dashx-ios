// @_implementationOnly — see `DashXClient.swift` for rationale (keeps Apollo
// off DashX's public swiftinterface for the CocoaPods binary distribution).
@_implementationOnly import Apollo
#if canImport(ApolloAPI)
@_implementationOnly import ApolloAPI
#endif
import Foundation

struct ApolloLiveNotificationTransport: LiveNotificationTransport {
    func registerPushToStartToken(_ registration: PushToStartRegistration) async throws -> String? {
        let device = registration.device
        // A retirement acts for an account signed out of, which the current token would not name.
        let context: (any RequestContext)? = registration.token == nil ? DashXPublicKeyRequestContext() : nil
        return try await perform(DashXGql.RegisterLiveNotificationPushToStartTokenMutation(
            input: DashXGql.RegisterLiveNotificationPushToStartTokenInput(
                accountUid: registration.accountUid.map { .some($0) } ?? .null,
                deviceUid: device.deviceUid,
                appIdentifier: device.appIdentifier,
                notificationType: registration.notificationType.map { .some($0) } ?? .null,
                token: registration.token.map { .some($0) } ?? .null,
                osVersion: .some(device.osVersion),
                sdkVersion: .some(device.sdkVersion)
            )
        ), context: context)?.registerLiveNotificationPushToStartToken.accountUid
    }

    func upsertSubscription(_ upsert: LiveNotificationSubscriptionUpsert) async throws -> LiveNotificationJoin? {
        let requestsKeyScope = upsert.dismissal.scope == .key
        let answer = try await perform(DashXGql.UpsertLiveNotificationSubscriptionMutation(
            input: DashXGql.UpsertLiveNotificationSubscriptionInput(
                accountUid: upsert.accountUid.map { .some($0) } ?? .null,
                notificationKey: upsert.notificationKey,
                liveNotificationId: upsert.liveNotificationId.map { .some($0) } ?? .null,
                notificationType: upsert.notificationType,
                platform: GraphQLEnum(DashXGql.LiveNotificationSubscriptionPlatform.ios),
                deviceUid: upsert.device.deviceUid,
                appIdentifier: upsert.device.appIdentifier,
                updateToken: upsert.updateToken.map { .some($0) } ?? .null,
                attributes: Self.jsonObject(upsert.attributes),
                state: Self.jsonObject(upsert.state),
                dismissalScope: requestsKeyScope ? .some(GraphQLEnum(DashXGql.LiveNotificationDismissalScope.key)) : .none,
                dismissalHoldSeconds: upsert.dismissal.holdSeconds.map { .some($0) } ?? .none
            )
        ))?.upsertLiveNotificationSubscription
        guard let answer else { return nil }
        return LiveNotificationJoin(
            liveNotificationId: answer.liveNotificationId,
            dismissed: answer.dismissed,
            dismissal: answer.dismissalScope == .key
                ? LiveNotificationDismissalSettings(scope: .key, holdSeconds: answer.dismissalHoldSeconds)
                : LiveNotificationDismissalSettings(),
            heldUntil: answer.heldUntil.flatMap(Self.date(fromTimestamp:))
        )
    }

    func trackEvent(_ event: LiveNotificationDeviceEvent) async throws {
        let kind: DashXGql.LiveNotificationEventKind
        switch event.kind {
        case .dismissed: kind = .dismissed
        case .stale: kind = .stale
        }
        _ = try await perform(DashXGql.TrackLiveNotificationEventMutation(
            input: DashXGql.TrackLiveNotificationEventInput(
                accountUid: event.accountUid.map { .some($0) } ?? .null,
                notificationKey: event.notificationKey,
                liveNotificationId: event.liveNotificationId.map { .some($0) } ?? .null,
                platform: GraphQLEnum(DashXGql.LiveNotificationSubscriptionPlatform.ios),
                deviceUid: event.device.deviceUid,
                kind: GraphQLEnum(kind)
            )
        ))
    }

    func checkDismissals(_ check: LiveNotificationDismissalCheck) async throws -> [String: Date] {
        let answer = try await fetch(DashXGql.CheckLiveNotificationDismissalsQuery(
            input: DashXGql.CheckLiveNotificationDismissalsInput(
                accountUid: check.accountUid.map { .some($0) } ?? .null,
                platform: GraphQLEnum(DashXGql.LiveNotificationSubscriptionPlatform.ios),
                deviceUid: check.device.deviceUid,
                notificationKeys: check.notificationKeys
            )
        ))
        var holds: [String: Date] = [:]
        for dismissal in answer?.checkLiveNotificationDismissals.dismissals ?? [] {
            guard let heldUntil = Self.date(fromTimestamp: dismissal.heldUntil) else { continue }
            holds[dismissal.notificationKey] = heldUntil
        }
        return holds
    }

    static func date(fromTimestamp timestamp: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: timestamp) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: timestamp)
    }

    private static func jsonObject(_ data: Data?) -> GraphQLNullable<DashXGql.JSON> {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hashable = hashableJSON(object) as? [String: AnyHashable] else { return .null }
        return .some(DashXGql.JSON(hashable))
    }

    private static func hashableJSON(_ value: Any) -> AnyHashable {
        switch value {
        case let object as [String: Any]: return object.mapValues(hashableJSON)
        case let array as [Any]: return array.map(hashableJSON)
        case let hashable as AnyHashable: return hashable
        default: return NSNull()
        }
    }

    private func perform<Mutation: GraphQLMutation>(
        _ mutation: Mutation,
        context: (any RequestContext)? = nil
    ) async throws -> Mutation.Data? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Mutation.Data?, Error>) in
            Network.shared.apollo.perform(mutation: mutation, context: context) { result in
                continuation.resume(with: Self.data(from: result))
            }
        }
    }

    private func fetch<Query: GraphQLQuery>(_ query: Query) async throws -> Query.Data? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Query.Data?, Error>) in
            Network.shared.apollo.fetch(query: query, cachePolicy: .fetchIgnoringCacheCompletely) { result in
                continuation.resume(with: Self.data(from: result))
            }
        }
    }

    private static func data<Data>(from result: Result<GraphQLResult<Data>, Error>) -> Result<Data?, Error> {
        switch result {
        case .success(let graphQLResult):
            if let errors = graphQLResult.errors, !errors.isEmpty {
                return .failure(LiveNotificationSendError(DashXGraphQLErrors(graphQLErrors: errors)))
            }
            return .success(graphQLResult.data)
        case .failure(let error):
            return .failure(LiveNotificationSendError.unavailable(error))
        }
    }
}
