import XCTest
@testable import DashXWidgetAttributes

@available(iOS 16.1, *)
final class DashXWidgetAttributesTests: XCTestCase {
    func testAttributesDecodeFromTheFlatShapeDashXSends() throws {
        let json = Data(##"{"orderNumber":"#98765","itemCount":3,"notificationKey":"order_98765"}"##.utf8)

        let attributes = try JSONDecoder().decode(DashXDefaultActivityAttributes.self, from: json)

        XCTAssertEqual(attributes.notificationKey, "order_98765")
        XCTAssertEqual(attributes.attributes, ["orderNumber": .string("#98765"), "itemCount": .int(3)])
        XCTAssertEqual(attributes["orderNumber"]?.stringValue, "#98765")
    }

    func testAttributesWithoutANotificationKeyAreRejected() {
        let json = Data(##"{"orderNumber":"#98765"}"##.utf8)

        XCTAssertThrowsError(try JSONDecoder().decode(DashXDefaultActivityAttributes.self, from: json))
    }

    func testAttributesEncodeBackToTheFlatShape() throws {
        let attributes = DashXDefaultActivityAttributes(
            notificationKey: "order_98765",
            attributes: ["orderNumber": .string("#98765")]
        )

        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(attributes)) as? [String: String]

        XCTAssertEqual(object, ["orderNumber": "#98765", "notificationKey": "order_98765"])
    }

    func testStateReadsTheStandardFieldsAndKeepsTheRest() throws {
        let json = Data("""
        {
          "title": "Preparing your order",
          "body": "Kitchen started 1 min ago",
          "shortCriticalText": "14 min",
          "etaTimestamp": 1796365200,
          "progress": { "current": 25, "total": 100.0, "color": "#10B981" },
          "custom": { "driverName": "Alex" },
          "courier": null
        }
        """.utf8)

        let state = try JSONDecoder().decode(DashXLiveNotificationState.self, from: json)

        XCTAssertEqual(state.title, "Preparing your order")
        XCTAssertEqual(state.body, "Kitchen started 1 min ago")
        XCTAssertEqual(state.shortCriticalText, "14 min")
        XCTAssertEqual(state.eta, Date(timeIntervalSince1970: 1_796_365_200))
        XCTAssertEqual(state.progress?.fraction, 0.25)
        XCTAssertEqual(state.progress?.color, "#10B981")
        XCTAssertEqual(state.custom?["driverName"]?.stringValue, "Alex")
        XCTAssertEqual(state["courier"], .null)
    }

    func testProgressHasNoFractionWhenIndeterminateOrIncomplete() throws {
        let decode = { (json: String) in
            try JSONDecoder().decode(DashXLiveNotificationState.self, from: Data(json.utf8)).progress
        }

        XCTAssertNil(try decode(#"{"progress":{"current":1,"total":4,"indeterminate":true}}"#)?.fraction)
        XCTAssertNil(try decode(#"{"progress":{"current":1}}"#)?.fraction)
        XCTAssertNil(try decode(#"{"progress":{"current":1,"total":0}}"#)?.fraction)
        XCTAssertEqual(try decode(#"{"progress":{"current":150,"total":100}}"#)?.fraction, 1)
        XCTAssertNil(try decode(#"{"title":"No progress"}"#))
    }

    func testAnyJSONValueRoundTrips() throws {
        let json = #"{"a":[1,2.5,"x",true,null,{"b":false}]}"#

        let decoded = try JSONDecoder().decode(DashXAnyCodable.self, from: Data(json.utf8))
        let reencoded = try JSONDecoder().decode(DashXAnyCodable.self, from: JSONEncoder().encode(decoded))

        XCTAssertEqual(
            decoded,
            .object(["a": .array([.int(1), .double(2.5), .string("x"), .bool(true), .null, .object(["b": .bool(false)])])])
        )
        XCTAssertEqual(reencoded, decoded)
        XCTAssertEqual(decoded["a"]?.arrayValue?[0].doubleValue, 1)
        XCTAssertEqual(decoded["a"]?.arrayValue?[1].intValue, nil)
    }
}
