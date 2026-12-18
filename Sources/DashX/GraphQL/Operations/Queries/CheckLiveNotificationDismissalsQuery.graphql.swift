// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  class CheckLiveNotificationDismissalsQuery: GraphQLQuery {
    static let operationName: String = "CheckLiveNotificationDismissals"
    static let operationDocument: ApolloAPI.OperationDocument = .init(
      definition: .init(
        #"query CheckLiveNotificationDismissals($input: CheckLiveNotificationDismissalsInput!) { checkLiveNotificationDismissals(input: $input) { __typename dismissals { __typename notificationKey heldUntil } } }"#
      ))

    public var input: CheckLiveNotificationDismissalsInput

    public init(input: CheckLiveNotificationDismissalsInput) {
      self.input = input
    }

    public var __variables: Variables? { ["input": input] }

    struct Data: DashXGql.SelectionSet {
      let __data: DataDict
      init(_dataDict: DataDict) { __data = _dataDict }

      static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.Query }
      static var __selections: [ApolloAPI.Selection] { [
        .field("checkLiveNotificationDismissals", CheckLiveNotificationDismissals.self, arguments: ["input": .variable("input")]),
      ] }
      static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
        CheckLiveNotificationDismissalsQuery.Data.self
      ] }

      var checkLiveNotificationDismissals: CheckLiveNotificationDismissals { __data["checkLiveNotificationDismissals"] }

      init(
        checkLiveNotificationDismissals: CheckLiveNotificationDismissals
      ) {
        self.init(unsafelyWithData: [
          "__typename": DashXGql.Objects.Query.typename,
          "checkLiveNotificationDismissals": checkLiveNotificationDismissals._fieldData,
        ])
      }

      /// CheckLiveNotificationDismissals
      ///
      /// Parent Type: `CheckLiveNotificationDismissalsResponse`
      struct CheckLiveNotificationDismissals: DashXGql.SelectionSet {
        let __data: DataDict
        init(_dataDict: DataDict) { __data = _dataDict }

        static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.CheckLiveNotificationDismissalsResponse }
        static var __selections: [ApolloAPI.Selection] { [
          .field("__typename", String.self),
          .field("dismissals", [Dismissal].self),
        ] }
        static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
          CheckLiveNotificationDismissalsQuery.Data.CheckLiveNotificationDismissals.self
        ] }

        var dismissals: [Dismissal] { __data["dismissals"] }

        init(
          dismissals: [Dismissal]
        ) {
          self.init(unsafelyWithData: [
            "__typename": DashXGql.Objects.CheckLiveNotificationDismissalsResponse.typename,
            "dismissals": dismissals._fieldData,
          ])
        }

        /// CheckLiveNotificationDismissals.Dismissal
        ///
        /// Parent Type: `LiveNotificationDismissalHold`
        struct Dismissal: DashXGql.SelectionSet {
          let __data: DataDict
          init(_dataDict: DataDict) { __data = _dataDict }

          static var __parentType: any ApolloAPI.ParentType { DashXGql.Objects.LiveNotificationDismissalHold }
          static var __selections: [ApolloAPI.Selection] { [
            .field("__typename", String.self),
            .field("notificationKey", String.self),
            .field("heldUntil", DashXGql.Timestamp.self),
          ] }
          static var __fulfilledFragments: [any ApolloAPI.SelectionSet.Type] { [
            CheckLiveNotificationDismissalsQuery.Data.CheckLiveNotificationDismissals.Dismissal.self
          ] }

          var notificationKey: String { __data["notificationKey"] }
          var heldUntil: DashXGql.Timestamp { __data["heldUntil"] }

          init(
            notificationKey: String,
            heldUntil: DashXGql.Timestamp
          ) {
            self.init(unsafelyWithData: [
              "__typename": DashXGql.Objects.LiveNotificationDismissalHold.typename,
              "notificationKey": notificationKey,
              "heldUntil": heldUntil,
            ])
          }
        }
      }
    }
  }

}