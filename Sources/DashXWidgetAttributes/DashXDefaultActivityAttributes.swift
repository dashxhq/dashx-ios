#if canImport(ActivityKit)
import ActivityKit
import Foundation

/// The attributes DashX starts activities with by default. Push-to-start finds this type by its
/// name, so it must be linked into both the app and its widget extension from this one module.
@available(iOS 16.1, *)
public struct DashXDefaultActivityAttributes: ActivityAttributes, Hashable {
    public typealias ContentState = DashXLiveActivityState

    public var activityKey: String
    public var attributes: [String: DashXAnyCodable]

    public init(activityKey: String, attributes: [String: DashXAnyCodable] = [:]) {
        self.activityKey = activityKey
        self.attributes = attributes
    }

    public subscript(key: String) -> DashXAnyCodable? {
        attributes[key]
    }

    private struct Key: CodingKey {
        static let activityKey = Key(stringValue: "activityKey")

        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            nil
        }
    }

    /// DashX sends the attributes flat, with `activityKey` beside them.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        activityKey = try container.decode(String.self, forKey: .activityKey)
        var attributes: [String: DashXAnyCodable] = [:]
        for key in container.allKeys where key.stringValue != Key.activityKey.stringValue {
            attributes[key.stringValue] = try container.decode(DashXAnyCodable.self, forKey: key)
        }
        self.attributes = attributes
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        for (key, value) in attributes where key != Key.activityKey.stringValue {
            try container.encode(value, forKey: Key(stringValue: key))
        }
        try container.encode(activityKey, forKey: .activityKey)
    }
}
#endif
