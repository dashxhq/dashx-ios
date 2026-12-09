// @generated
// This file was automatically generated and should not be edited.

@_implementationOnly import ApolloAPI

extension DashXGql {
  struct SystemContextPageInput: InputObject {
    private(set) var __data: InputDict

    init(_ data: InputDict) {
      __data = data
    }

    init(
      url: String,
      path: String,
      referrer: GraphQLNullable<String> = nil,
      title: GraphQLNullable<String> = nil
    ) {
      __data = InputDict([
        "url": url,
        "path": path,
        "referrer": referrer,
        "title": title
      ])
    }

    var url: String {
      get { __data["url"] }
      set { __data["url"] = newValue }
    }

    var path: String {
      get { __data["path"] }
      set { __data["path"] = newValue }
    }

    var referrer: GraphQLNullable<String> {
      get { __data["referrer"] }
      set { __data["referrer"] = newValue }
    }

    var title: GraphQLNullable<String> {
      get { __data["title"] }
      set { __data["title"] = newValue }
    }
  }

}