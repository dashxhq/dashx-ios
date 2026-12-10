// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  class RegisterLiveActivityPushToStartTokenMutation: GraphQLMutation {
    static let operationName: String = "RegisterLiveActivityPushToStartToken"
    static let operationDocument: ApolloAPI.OperationDocument = .init(
      definition: .init(
        #"mutation RegisterLiveActivityPushToStartToken($input: RegisterLiveActivityPushToStartTokenInput!) { registerLiveActivityPushToStartToken(input: $input) { __typename success accountUid } }"#
      ))

    public var input: RegisterLiveActivityPushToStartTokenInput

    public init(input: RegisterLiveActivityPushToStartTokenInput) {
      self.input = input
    }

    public var __variables: Variables? { ["input": input] }

    struct Data: DashXGql.SelectionSet {
      let __data: DataDict
      init(_dataDict: DataDict) { __data = _dataDict }

      static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.Mutation }
      static var __selections: [ApolloAPI.Selection] { [
        .field("registerLiveActivityPushToStartToken", RegisterLiveActivityPushToStartToken.self, arguments: ["input": .variable("input")]),
      ] }
      static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
        RegisterLiveActivityPushToStartTokenMutation.Data.self
      ] }

      var registerLiveActivityPushToStartToken: RegisterLiveActivityPushToStartToken { __data["registerLiveActivityPushToStartToken"] }

      init(
        registerLiveActivityPushToStartToken: RegisterLiveActivityPushToStartToken
      ) {
        self.init(unsafelyWithData: [
          "__typename": DashXGql.Objects.Mutation.typename,
          "registerLiveActivityPushToStartToken": registerLiveActivityPushToStartToken._fieldData,
        ])
      }

      /// RegisterLiveActivityPushToStartToken
      ///
      /// Parent Type: `RegisterLiveActivityPushToStartTokenResponse`
      struct RegisterLiveActivityPushToStartToken: DashXGql.SelectionSet {
        let __data: DataDict
        init(_dataDict: DataDict) { __data = _dataDict }

        static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.RegisterLiveActivityPushToStartTokenResponse }
        static var __selections: [ApolloAPI.Selection] { [
          .field("__typename", String.self),
          .field("success", Bool.self),
          .field("accountUid", String?.self),
        ] }
        static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
          RegisterLiveActivityPushToStartTokenMutation.Data.RegisterLiveActivityPushToStartToken.self
        ] }

        var success: Bool { __data["success"] }
        var accountUid: String? { __data["accountUid"] }

        init(
          success: Bool,
          accountUid: String? = nil
        ) {
          self.init(unsafelyWithData: [
            "__typename": DashXGql.Objects.RegisterLiveActivityPushToStartTokenResponse.typename,
            "success": success,
            "accountUid": accountUid,
          ])
        }
      }
    }
  }

}