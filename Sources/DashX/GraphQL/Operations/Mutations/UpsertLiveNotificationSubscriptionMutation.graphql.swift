// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  class UpsertLiveNotificationSubscriptionMutation: GraphQLMutation {
    static let operationName: String = "UpsertLiveNotificationSubscription"
    static let operationDocument: ApolloAPI.OperationDocument = .init(
      definition: .init(
        #"mutation UpsertLiveNotificationSubscription($input: UpsertLiveNotificationSubscriptionInput!) { upsertLiveNotificationSubscription(input: $input) { __typename success liveNotificationId } }"#
      ))

    public var input: UpsertLiveNotificationSubscriptionInput

    public init(input: UpsertLiveNotificationSubscriptionInput) {
      self.input = input
    }

    public var __variables: Variables? { ["input": input] }

    struct Data: DashXGql.SelectionSet {
      let __data: DataDict
      init(_dataDict: DataDict) { __data = _dataDict }

      static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.Mutation }
      static var __selections: [ApolloAPI.Selection] { [
        .field("upsertLiveNotificationSubscription", UpsertLiveNotificationSubscription.self, arguments: ["input": .variable("input")]),
      ] }
      static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
        UpsertLiveNotificationSubscriptionMutation.Data.self
      ] }

      var upsertLiveNotificationSubscription: UpsertLiveNotificationSubscription { __data["upsertLiveNotificationSubscription"] }

      init(
        upsertLiveNotificationSubscription: UpsertLiveNotificationSubscription
      ) {
        self.init(unsafelyWithData: [
          "__typename": DashXGql.Objects.Mutation.typename,
          "upsertLiveNotificationSubscription": upsertLiveNotificationSubscription._fieldData,
        ])
      }

      /// UpsertLiveNotificationSubscription
      ///
      /// Parent Type: `UpsertLiveNotificationSubscriptionResponse`
      struct UpsertLiveNotificationSubscription: DashXGql.SelectionSet {
        let __data: DataDict
        init(_dataDict: DataDict) { __data = _dataDict }

        static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.UpsertLiveNotificationSubscriptionResponse }
        static var __selections: [ApolloAPI.Selection] { [
          .field("__typename", String.self),
          .field("success", Bool.self),
          .field("liveNotificationId", DashXGql.UUID.self),
        ] }
        static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
          UpsertLiveNotificationSubscriptionMutation.Data.UpsertLiveNotificationSubscription.self
        ] }

        var success: Bool { __data["success"] }
        var liveNotificationId: DashXGql.UUID { __data["liveNotificationId"] }

        init(
          success: Bool,
          liveNotificationId: DashXGql.UUID
        ) {
          self.init(unsafelyWithData: [
            "__typename": DashXGql.Objects.UpsertLiveNotificationSubscriptionResponse.typename,
            "success": success,
            "liveNotificationId": liveNotificationId,
          ])
        }
      }
    }
  }

}