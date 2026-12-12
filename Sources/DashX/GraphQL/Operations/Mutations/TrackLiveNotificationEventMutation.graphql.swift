// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  class TrackLiveNotificationEventMutation: GraphQLMutation {
    static let operationName: String = "TrackLiveNotificationEvent"
    static let operationDocument: ApolloAPI.OperationDocument = .init(
      definition: .init(
        #"mutation TrackLiveNotificationEvent($input: TrackLiveNotificationEventInput!) { trackLiveNotificationEvent(input: $input) { __typename success } }"#
      ))

    public var input: TrackLiveNotificationEventInput

    public init(input: TrackLiveNotificationEventInput) {
      self.input = input
    }

    public var __variables: Variables? { ["input": input] }

    struct Data: DashXGql.SelectionSet {
      let __data: DataDict
      init(_dataDict: DataDict) { __data = _dataDict }

      static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.Mutation }
      static var __selections: [ApolloAPI.Selection] { [
        .field("trackLiveNotificationEvent", TrackLiveNotificationEvent.self, arguments: ["input": .variable("input")]),
      ] }
      static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
        TrackLiveNotificationEventMutation.Data.self
      ] }

      var trackLiveNotificationEvent: TrackLiveNotificationEvent { __data["trackLiveNotificationEvent"] }

      init(
        trackLiveNotificationEvent: TrackLiveNotificationEvent
      ) {
        self.init(unsafelyWithData: [
          "__typename": DashXGql.Objects.Mutation.typename,
          "trackLiveNotificationEvent": trackLiveNotificationEvent._fieldData,
        ])
      }

      /// TrackLiveNotificationEvent
      ///
      /// Parent Type: `TrackLiveNotificationEventResponse`
      struct TrackLiveNotificationEvent: DashXGql.SelectionSet {
        let __data: DataDict
        init(_dataDict: DataDict) { __data = _dataDict }

        static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.TrackLiveNotificationEventResponse }
        static var __selections: [ApolloAPI.Selection] { [
          .field("__typename", String.self),
          .field("success", Bool.self),
        ] }
        static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
          TrackLiveNotificationEventMutation.Data.TrackLiveNotificationEvent.self
        ] }

        var success: Bool { __data["success"] }

        init(
          success: Bool
        ) {
          self.init(unsafelyWithData: [
            "__typename": DashXGql.Objects.TrackLiveNotificationEventResponse.typename,
            "success": success,
          ])
        }
      }
    }
  }

}