// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  class UpsertLiveActivitySubscriptionMutation: GraphQLMutation {
    static let operationName: String = "UpsertLiveActivitySubscription"
    static let operationDocument: ApolloAPI.OperationDocument = .init(
      definition: .init(
        #"mutation UpsertLiveActivitySubscription($input: UpsertLiveActivitySubscriptionInput!) { upsertLiveActivitySubscription(input: $input) { __typename success liveActivityId } }"#
      ))

    public var input: UpsertLiveActivitySubscriptionInput

    public init(input: UpsertLiveActivitySubscriptionInput) {
      self.input = input
    }

    public var __variables: Variables? { ["input": input] }

    struct Data: DashXGql.SelectionSet {
      let __data: DataDict
      init(_dataDict: DataDict) { __data = _dataDict }

      static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.Mutation }
      static var __selections: [ApolloAPI.Selection] { [
        .field("upsertLiveActivitySubscription", UpsertLiveActivitySubscription.self, arguments: ["input": .variable("input")]),
      ] }
      static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
        UpsertLiveActivitySubscriptionMutation.Data.self
      ] }

      var upsertLiveActivitySubscription: UpsertLiveActivitySubscription { __data["upsertLiveActivitySubscription"] }

      init(
        upsertLiveActivitySubscription: UpsertLiveActivitySubscription
      ) {
        self.init(unsafelyWithData: [
          "__typename": DashXGql.Objects.Mutation.typename,
          "upsertLiveActivitySubscription": upsertLiveActivitySubscription._fieldData,
        ])
      }

      /// UpsertLiveActivitySubscription
      ///
      /// Parent Type: `UpsertLiveActivitySubscriptionResponse`
      struct UpsertLiveActivitySubscription: DashXGql.SelectionSet {
        let __data: DataDict
        init(_dataDict: DataDict) { __data = _dataDict }

        static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.UpsertLiveActivitySubscriptionResponse }
        static var __selections: [ApolloAPI.Selection] { [
          .field("__typename", String.self),
          .field("success", Bool.self),
          .field("liveActivityId", DashXGql.UUID.self),
        ] }
        static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
          UpsertLiveActivitySubscriptionMutation.Data.UpsertLiveActivitySubscription.self
        ] }

        var success: Bool { __data["success"] }
        var liveActivityId: DashXGql.UUID { __data["liveActivityId"] }

        init(
          success: Bool,
          liveActivityId: DashXGql.UUID
        ) {
          self.init(unsafelyWithData: [
            "__typename": DashXGql.Objects.UpsertLiveActivitySubscriptionResponse.typename,
            "success": success,
            "liveActivityId": liveActivityId,
          ])
        }
      }
    }
  }

}