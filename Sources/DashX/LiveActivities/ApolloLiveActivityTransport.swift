// @_implementationOnly — see `DashXClient.swift` for rationale (keeps Apollo
// off DashX's public swiftinterface for the CocoaPods binary distribution).
@_implementationOnly import Apollo
#if canImport(ApolloAPI)
@_implementationOnly import ApolloAPI
#endif
import Foundation

struct ApolloLiveActivityTransport: LiveActivityTransport {
    func registerPushToStartToken(_ registration: PushToStartRegistration) async throws -> String? {
        let device = registration.device
        // A retirement acts for an account signed out of, which the current token would not name.
        let context: (any RequestContext)? = registration.token == nil ? DashXPublicKeyRequestContext() : nil
        return try await perform(DashXGql.RegisterLiveActivityPushToStartTokenMutation(
            input: DashXGql.RegisterLiveActivityPushToStartTokenInput(
                accountUid: registration.accountUid.map { .some($0) } ?? .null,
                deviceUid: device.deviceUid,
                appIdentifier: device.appIdentifier,
                activityType: registration.activityType.map { .some($0) } ?? .null,
                token: registration.token.map { .some($0) } ?? .null,
                osVersion: .some(device.osVersion),
                sdkVersion: .some(device.sdkVersion)
            )
        ), context: context)?.registerLiveActivityPushToStartToken.accountUid
    }

    func upsertSubscription(_ upsert: LiveActivitySubscriptionUpsert) async throws -> String? {
        try await perform(DashXGql.UpsertLiveActivitySubscriptionMutation(
            input: DashXGql.UpsertLiveActivitySubscriptionInput(
                accountUid: upsert.accountUid.map { .some($0) } ?? .null,
                activityKey: upsert.activityKey,
                liveActivityId: upsert.liveActivityId.map { .some($0) } ?? .null,
                activityType: upsert.activityType,
                platform: GraphQLEnum(DashXGql.LiveActivitySubscriptionPlatform.ios),
                deviceUid: upsert.device.deviceUid,
                appIdentifier: upsert.device.appIdentifier,
                updateToken: upsert.updateToken.map { .some($0) } ?? .null,
                attributes: Self.jsonObject(upsert.attributes),
                state: Self.jsonObject(upsert.state)
            )
        ))?.upsertLiveActivitySubscription.liveActivityId
    }

    func trackEvent(_ event: LiveActivityDeviceEvent) async throws {
        let kind: DashXGql.LiveActivityEventKind
        switch event.kind {
        case .dismissed: kind = .dismissed
        case .stale: kind = .stale
        }
        _ = try await perform(DashXGql.TrackLiveActivityEventMutation(
            input: DashXGql.TrackLiveActivityEventInput(
                accountUid: event.accountUid.map { .some($0) } ?? .null,
                activityKey: event.activityKey,
                liveActivityId: event.liveActivityId.map { .some($0) } ?? .null,
                platform: GraphQLEnum(DashXGql.LiveActivitySubscriptionPlatform.ios),
                deviceUid: event.device.deviceUid,
                kind: GraphQLEnum(kind)
            )
        ))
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
                switch result {
                case .success(let graphQLResult):
                    if let errors = graphQLResult.errors, !errors.isEmpty {
                        continuation.resume(throwing: LiveActivitySendError(DashXGraphQLErrors(graphQLErrors: errors)))
                    } else {
                        continuation.resume(returning: graphQLResult.data)
                    }
                case .failure(let error):
                    continuation.resume(throwing: LiveActivitySendError.unavailable(error))
                }
            }
        }
    }
}
