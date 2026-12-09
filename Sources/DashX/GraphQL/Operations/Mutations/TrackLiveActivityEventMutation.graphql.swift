// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  class TrackLiveActivityEventMutation: GraphQLMutation {
    static let operationName: String = "TrackLiveActivityEvent"
    static let operationDocument: ApolloAPI.OperationDocument = .init(
      definition: .init(
        #"mutation TrackLiveActivityEvent($input: TrackLiveActivityEventInput!) { trackLiveActivityEvent(input: $input) { __typename success } }"#
      ))

    public var input: TrackLiveActivityEventInput

    public init(input: TrackLiveActivityEventInput) {
      self.input = input
    }

    public var __variables: Variables? { ["input": input] }

    struct Data: DashXGql.SelectionSet {
      let __data: DataDict
      init(_dataDict: DataDict) { __data = _dataDict }

      static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.Mutation }
      static var __selections: [ApolloAPI.Selection] { [
        .field("trackLiveActivityEvent", TrackLiveActivityEvent.self, arguments: ["input": .variable("input")]),
      ] }
      static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
        TrackLiveActivityEventMutation.Data.self
      ] }

      var trackLiveActivityEvent: TrackLiveActivityEvent { __data["trackLiveActivityEvent"] }

      init(
        trackLiveActivityEvent: TrackLiveActivityEvent
      ) {
        self.init(unsafelyWithData: [
          "__typename": DashXGql.Objects.Mutation.typename,
          "trackLiveActivityEvent": trackLiveActivityEvent._fieldData,
        ])
      }

      /// TrackLiveActivityEvent
      ///
      /// Parent Type: `TrackLiveActivityEventResponse`
      struct TrackLiveActivityEvent: DashXGql.SelectionSet {
        let __data: DataDict
        init(_dataDict: DataDict) { __data = _dataDict }

        static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.TrackLiveActivityEventResponse }
        static var __selections: [ApolloAPI.Selection] { [
          .field("__typename", String.self),
          .field("success", Bool.self),
        ] }
        static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
          TrackLiveActivityEventMutation.Data.TrackLiveActivityEvent.self
        ] }

        var success: Bool { __data["success"] }

        init(
          success: Bool
        ) {
          self.init(unsafelyWithData: [
            "__typename": DashXGql.Objects.TrackLiveActivityEventResponse.typename,
            "success": success,
          ])
        }
      }
    }
  }

}