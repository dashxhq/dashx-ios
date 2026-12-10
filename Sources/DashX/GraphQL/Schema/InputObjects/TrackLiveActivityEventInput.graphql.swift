// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  struct TrackLiveActivityEventInput: InputObject {
    private(set) var __data: InputDict

    init(_ data: InputDict) {
      __data = data
    }

    init(
      accountUid: GraphQLNullable<String> = nil,
      activityKey: String,
      liveActivityId: GraphQLNullable<UUID> = nil,
      platform: GraphQLEnum<LiveActivitySubscriptionPlatform>,
      deviceUid: String,
      kind: GraphQLEnum<LiveActivityEventKind>
    ) {
      __data = InputDict([
        "accountUid": accountUid,
        "activityKey": activityKey,
        "liveActivityId": liveActivityId,
        "platform": platform,
        "deviceUid": deviceUid,
        "kind": kind
      ])
    }

    var accountUid: GraphQLNullable<String> {
      get { __data["accountUid"] }
      set { __data["accountUid"] = newValue }
    }

    var activityKey: String {
      get { __data["activityKey"] }
      set { __data["activityKey"] = newValue }
    }

    var liveActivityId: GraphQLNullable<UUID> {
      get { __data["liveActivityId"] }
      set { __data["liveActivityId"] = newValue }
    }

    var platform: GraphQLEnum<LiveActivitySubscriptionPlatform> {
      get { __data["platform"] }
      set { __data["platform"] = newValue }
    }

    var deviceUid: String {
      get { __data["deviceUid"] }
      set { __data["deviceUid"] = newValue }
    }

    var kind: GraphQLEnum<LiveActivityEventKind> {
      get { __data["kind"] }
      set { __data["kind"] = newValue }
    }
  }

}