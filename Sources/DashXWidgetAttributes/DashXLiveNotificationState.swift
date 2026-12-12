import Foundation

/// The `state` DashX sends, readable through its standard fields while any other key stays in
/// `values`.
public struct DashXLiveNotificationState: Codable, Hashable, Sendable {
    public var values: [String: DashXAnyCodable]

    public init(values: [String: DashXAnyCodable] = [:]) {
        self.values = values
    }

    public init(from decoder: Decoder) throws {
        values = try decoder.singleValueContainer().decode([String: DashXAnyCodable].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(values)
    }

    public subscript(key: String) -> DashXAnyCodable? {
        values[key]
    }

    public var title: String? { values["title"]?.stringValue }
    public var body: String? { values["body"]?.stringValue }
    public var shortCriticalText: String? { values["shortCriticalText"]?.stringValue }

    /// `etaTimestamp`, sent in epoch seconds.
    public var eta: Date? {
        values["etaTimestamp"]?.doubleValue.map(Date.init(timeIntervalSince1970:))
    }

    public var progress: Progress? {
        values["progress"]?.objectValue.map(Progress.init(values:))
    }

    public var custom: [String: DashXAnyCodable]? { values["custom"]?.objectValue }

    public struct Progress: Hashable, Sendable {
        public var values: [String: DashXAnyCodable]

        public var current: Double? { values["current"]?.doubleValue }
        public var total: Double? { values["total"]?.doubleValue }
        public var isIndeterminate: Bool { values["indeterminate"]?.boolValue ?? false }
        public var color: String? { values["color"]?.stringValue }

        /// `current / total` within 0...1, or nil when indeterminate or either is missing.
        public var fraction: Double? {
            guard !isIndeterminate, let current, let total, total > 0 else { return nil }
            return min(max(current / total, 0), 1)
        }
    }
}
