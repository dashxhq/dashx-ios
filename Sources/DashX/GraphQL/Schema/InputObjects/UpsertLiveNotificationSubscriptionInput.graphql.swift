// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  struct UpsertLiveNotificationSubscriptionInput: InputObject {
    private(set) var __data: InputDict

    init(_ data: InputDict) {
      __data = data
    }

    init(
      accountUid: GraphQLNullable<String> = nil,
      notificationKey: String,
      liveNotificationId: GraphQLNullable<UUID> = nil,
      notificationType: String,
      platform: GraphQLEnum<LiveNotificationSubscriptionPlatform>,
      deviceUid: String,
      appIdentifier: String,
      updateToken: GraphQLNullable<String> = nil,
      attributes: GraphQLNullable<JSON> = nil,
      state: GraphQLNullable<JSON> = nil,
      dismissalScope: GraphQLNullable<GraphQLEnum<LiveNotificationDismissalScope>> = nil,
      dismissalHoldSeconds: GraphQLNullable<Int> = nil
    ) {
      __data = InputDict([
        "accountUid": accountUid,
        "notificationKey": notificationKey,
        "liveNotificationId": liveNotificationId,
        "notificationType": notificationType,
        "platform": platform,
        "deviceUid": deviceUid,
        "appIdentifier": appIdentifier,
        "updateToken": updateToken,
        "attributes": attributes,
        "state": state,
        "dismissalScope": dismissalScope,
        "dismissalHoldSeconds": dismissalHoldSeconds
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

    var notificationType: String {
      get { __data["notificationType"] }
      set { __data["notificationType"] = newValue }
    }

    var platform: GraphQLEnum<LiveNotificationSubscriptionPlatform> {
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

    var dismissalScope: GraphQLNullable<GraphQLEnum<LiveNotificationDismissalScope>> {
      get { __data["dismissalScope"] }
      set { __data["dismissalScope"] = newValue }
    }

    var dismissalHoldSeconds: GraphQLNullable<Int> {
      get { __data["dismissalHoldSeconds"] }
      set { __data["dismissalHoldSeconds"] = newValue }
    }
  }

}