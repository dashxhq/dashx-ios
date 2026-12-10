// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  struct UpsertLiveActivitySubscriptionInput: InputObject {
    private(set) var __data: InputDict

    init(_ data: InputDict) {
      __data = data
    }

    init(
      accountUid: GraphQLNullable<String> = nil,
      activityKey: String,
      liveActivityId: GraphQLNullable<UUID> = nil,
      activityType: String,
      platform: GraphQLEnum<LiveActivitySubscriptionPlatform>,
      deviceUid: String,
      appIdentifier: String,
      updateToken: GraphQLNullable<String> = nil,
      attributes: GraphQLNullable<JSON> = nil,
      state: GraphQLNullable<JSON> = nil
    ) {
      __data = InputDict([
        "accountUid": accountUid,
        "activityKey": activityKey,
        "liveActivityId": liveActivityId,
        "activityType": activityType,
        "platform": platform,
        "deviceUid": deviceUid,
        "appIdentifier": appIdentifier,
        "updateToken": updateToken,
        "attributes": attributes,
        "state": state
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

    var activityType: String {
      get { __data["activityType"] }
      set { __data["activityType"] = newValue }
    }

    var platform: GraphQLEnum<LiveActivitySubscriptionPlatform> {
      get { __data["platform"] }
      set { __data["platform"] = newValue }
    }

    var deviceUid: String {
      get { __data["deviceUid"] }
      set { __data["deviceUid"] = newValue }
    }

    var appIdentifier: String {
      get { __data["appIdentifier"] }
      set { __data["appIdentifier"] = newValue }
    }

    var updateToken: GraphQLNullable<String> {
      get { __data["updateToken"] }
      set { __data["updateToken"] = newValue }
    }

    var attributes: GraphQLNullable<JSON> {
      get { __data["attributes"] }
      set { __data["attributes"] = newValue }
    }

    var state: GraphQLNullable<JSON> {
      get { __data["state"] }
      set { __data["state"] = newValue }
    }
  }

}