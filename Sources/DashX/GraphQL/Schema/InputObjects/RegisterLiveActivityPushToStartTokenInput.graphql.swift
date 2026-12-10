// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  struct RegisterLiveActivityPushToStartTokenInput: InputObject {
    private(set) var __data: InputDict

    init(_ data: InputDict) {
      __data = data
    }

    init(
      accountUid: GraphQLNullable<String> = nil,
      deviceUid: String,
      appIdentifier: String,
      activityType: GraphQLNullable<String> = nil,
      token: GraphQLNullable<String> = nil,
      osVersion: GraphQLNullable<String> = nil,
      sdkVersion: GraphQLNullable<String> = nil
    ) {
      __data = InputDict([
        "accountUid": accountUid,
        "deviceUid": deviceUid,
        "appIdentifier": appIdentifier,
        "activityType": activityType,
        "token": token,
        "osVersion": osVersion,
        "sdkVersion": sdkVersion
      ])
    }

    var accountUid: GraphQLNullable<String> {
      get { __data["accountUid"] }
      set { __data["accountUid"] = newValue }
    }

    var deviceUid: String {
      get { __data["deviceUid"] }
      set { __data["deviceUid"] = newValue }
    }

    var appIdentifier: String {
      get { __data["appIdentifier"] }
      set { __data["appIdentifier"] = newValue }
    }

    var activityType: GraphQLNullable<String> {
      get { __data["activityType"] }
      set { __data["activityType"] = newValue }
    }

    var token: GraphQLNullable<String> {
      get { __data["token"] }
      set { __data["token"] = newValue }
    }

    var osVersion: GraphQLNullable<String> {
      get { __data["osVersion"] }
      set { __data["osVersion"] = newValue }
    }

    var sdkVersion: GraphQLNullable<String> {
      get { __data["sdkVersion"] }
      set { __data["sdkVersion"] = newValue }
    }
  }

}