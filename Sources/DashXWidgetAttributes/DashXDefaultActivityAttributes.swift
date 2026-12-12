#if canImport(ActivityKit)
import ActivityKit
import Foundation

/// The attributes DashX starts activities with by default. Push-to-start finds this type by its
/// name, so it must be linked into both the app and its widget extension from this one module.
@available(iOS 16.1, *)
public struct DashXDefaultActivityAttributes: ActivityAttributes, Hashable {
    public typealias ContentState = DashXLiveNotificationState

    public var notificationKey: String
    public var attributes: [String: DashXAnyCodable]

    public init(notificationKey: String, attributes: [String: DashXAnyCodable] = [:]) {
        self.notificationKey = notificationKey
        self.attributes = attributes
    }

    public subscript(key: String) -> DashXAnyCodable? {
        attributes[key]
    }

    private struct Key: CodingKey {
        static let notificationKey = Key(stringValue: "notificationKey")

        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            nil
        }
    }

    /// DashX sends the attributes flat, with `notificationKey` beside them.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        notificationKey = try container.decode(String.self, forKey: .notificationKey)
        var attributes: [String: DashXAnyCodable] = [:]
        for key in container.allKeys where key.stringValue != Key.notificationKey.stringValue {
            attributes[key.stringValue] = try container.decode(DashXAnyCodable.self, forKey: key)
        }
        self.attributes = attributes
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        for (key, value) in attributes where key != Key.notificationKey.stringValue {
            try container.encode(value, forKey: Key(stringValue: key))
        }
        try container.encode(notificationKey, forKey: .notificationKey)
    }
}
#endif
