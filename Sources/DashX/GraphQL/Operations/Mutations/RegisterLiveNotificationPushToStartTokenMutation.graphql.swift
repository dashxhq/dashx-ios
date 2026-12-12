// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  class RegisterLiveNotificationPushToStartTokenMutation: GraphQLMutation {
    static let operationName: String = "RegisterLiveNotificationPushToStartToken"
    static let operationDocument: ApolloAPI.OperationDocument = .init(
      definition: .init(
        #"mutation RegisterLiveNotificationPushToStartToken($input: RegisterLiveNotificationPushToStartTokenInput!) { registerLiveNotificationPushToStartToken(input: $input) { __typename success accountUid } }"#
      ))

    public var input: RegisterLiveNotificationPushToStartTokenInput

    public init(input: RegisterLiveNotificationPushToStartTokenInput) {
      self.input = input
    }

    public var __variables: Variables? { ["input": input] }

    struct Data: DashXGql.SelectionSet {
      let __data: DataDict
      init(_dataDict: DataDict) { __data = _dataDict }

      static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.Mutation }
      static var __selections: [ApolloAPI.Selection] { [
        .field("registerLiveNotificationPushToStartToken", RegisterLiveNotificationPushToStartToken.self, arguments: ["input": .variable("input")]),
      ] }
      static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
        RegisterLiveNotificationPushToStartTokenMutation.Data.self
      ] }

      var registerLiveNotificationPushToStartToken: RegisterLiveNotificationPushToStartToken { __data["registerLiveNotificationPushToStartToken"] }

      init(
        registerLiveNotificationPushToStartToken: RegisterLiveNotificationPushToStartToken
      ) {
        self.init(unsafelyWithData: [
          "__typename": DashXGql.Objects.Mutation.typename,
          "registerLiveNotificationPushToStartToken": registerLiveNotificationPushToStartToken._fieldData,
        ])
      }

      /// RegisterLiveNotificationPushToStartToken
      ///
      /// Parent Type: `RegisterLiveNotificationPushToStartTokenResponse`
      struct RegisterLiveNotificationPushToStartToken: DashXGql.SelectionSet {
        let __data: DataDict
        init(_dataDict: DataDict) { __data = _dataDict }

        static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.RegisterLiveNotificationPushToStartTokenResponse }
        static var __selections: [ApolloAPI.Selection] { [
          .field("__typename", String.self),
          .field("success", Bool.self),
          .field("accountUid", String?.self),
        ] }
        static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
          RegisterLiveNotificationPushToStartTokenMutation.Data.RegisterLiveNotificationPushToStartToken.self
        ] }

        var success: Bool { __data["success"] }
        var accountUid: String? { __data["accountUid"] }

        init(
          success: Bool,
          accountUid: String? = nil
        ) {
          self.init(unsafelyWithData: [
            "__typename": DashXGql.Objects.RegisterLiveNotificationPushToStartTokenResponse.typename,
            "success": success,
            "accountUid": accountUid,
          ])
        }
      }
    }
  }

}