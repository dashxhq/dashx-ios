// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  struct TrackLiveNotificationEventInput: InputObject {
    private(set) var __data: InputDict

    init(_ data: InputDict) {
      __data = data
    }

    init(
      accountUid: GraphQLNullable<String> = nil,
      notificationKey: String,
      liveNotificationId: GraphQLNullable<UUID> = nil,
      platform: GraphQLEnum<LiveNotificationSubscriptionPlatform>,
      deviceUid: String,
      kind: GraphQLEnum<LiveNotificationEventKind>
    ) {
      __data = InputDict([
        "accountUid": accountUid,
        "notificationKey": notificationKey,
        "liveNotificationId": liveNotificationId,
        "platform": platform,
        "deviceUid": deviceUid,
        "kind": kind
      ])
    }

    var accountUid: GraphQLNullable<String> {
      get { __data["accountUid"] }
      set { __data["accountUid"] = newValue }
    }

    var notificationKey: String {
      get { __data["notificationKey"] }
      set { __data["notificationKey"] = newValue }
    }

    var liveNotificationId: GraphQLNullable<UUID> {
      get { __data["liveNotificationId"] }
      set { __data["liveNotificationId"] = newValue }
    }

    var platform: GraphQLEnum<LiveNotificationSubscriptionPlatform> {
      get { __data["platform"] }
      set { __data["platform"] = newValue }
    }

    var deviceUid: String {
      get { __data["deviceUid"] }
      set { __data["deviceUid"] = newValue }
    }

    var kind: GraphQLEnum<LiveNotificationEventKind> {
      get { __data["kind"] }
      set { __data["kind"] = newValue }
    }
  }

}