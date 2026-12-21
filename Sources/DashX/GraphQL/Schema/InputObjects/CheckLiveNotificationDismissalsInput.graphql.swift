// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  struct CheckLiveNotificationDismissalsInput: InputObject {
    private(set) var __data: InputDict

    init(_ data: InputDict) {
      __data = data
    }

    init(
      accountUid: GraphQLNullable<String> = nil,
      platform: GraphQLEnum<LiveNotificationSubscriptionPlatform>,
      deviceUid: String,
      notificationKeys: [String]
    ) {
      __data = InputDict([
        "accountUid": accountUid,
        "platform": platform,
        "deviceUid": deviceUid,
        "notificationKeys": notificationKeys
      ])
    }

    var accountUid: GraphQLNullable<String> {
      get { __data["accountUid"] }
      set { __data["accountUid"] = newValue }
    }

    var platform: GraphQLEnum<LiveNotificationSubscriptionPlatform> {
      get { __data["platform"] }
      set { __data["platform"] = newValue }
    }

    var deviceUid: String {
      get { __data["deviceUid"] }
      set { __data["deviceUid"] = newValue }
    }

    var notificationKeys: [String] {
      get { __data["notificationKeys"] }
      set { __data["notificationKeys"] = newValue }
    }
  }

}