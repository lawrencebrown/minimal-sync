import Foundation

/// The plaintext payload. See spec/RECEIVER.md section 4 and spec/schema.json.
public struct Payload: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case samples, ping }

    public var schema: Int = 1
    public var kind: Kind
    public var sentAt: Date
    public var device: String
    public var tz: String
    public var samples: [Sample]
    public var deleted: [String]
    public var challenge: String?

    public init(kind: Kind, sentAt: Date, device: String, tz: String,
                samples: [Sample] = [], deleted: [String] = [], challenge: String? = nil) {
        self.kind = kind
        self.sentAt = sentAt
        self.device = device
        self.tz = tz
        self.samples = samples
        self.deleted = deleted
        self.challenge = challenge
    }

    /// A pairing ping with a fresh random challenge.
    public static func ping(device: String, tz: String = TimeZone.current.identifier, now: Date = Date()) -> Payload {
        Payload(kind: .ping, sentAt: now, device: device, tz: tz,
                challenge: "chal_" + Data.random(count: 16).base64URLEncodedString())
    }

    /// A random per-install device id, `d_` + base64url of 16 bytes.
    public static func newDeviceID() -> String { "d_" + Data.random(count: 16).base64URLEncodedString() }
}

public struct Sample: Codable, Equatable, Sendable {
    public var id: String
    public var type: String
    public var value: Double
    public var unit: String
    public var start: Date
    public var end: Date
    public var source: String
    public var sourceId: String
    public var meta: [String: MetaValue]

    public init(id: String, type: String, value: Double, unit: String, start: Date, end: Date,
                source: String, sourceId: String, meta: [String: MetaValue] = [:]) {
        self.id = id
        self.type = type
        self.value = value
        self.unit = unit
        self.start = start
        self.end = end
        self.source = source
        self.sourceId = sourceId
        self.meta = meta
    }
}

/// A `meta` value: a string, number or boolean. Unknown keys are left out, never null.
public enum MetaValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else { self = .string(try c.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        }
    }
}

/// JSON encoding for payloads: UTC timestamps with exactly three decimals, unescaped slashes.
public enum PayloadCoder {
    public enum Failure: Error { case badTimestamp(String) }

    public static func encode(_ payload: Payload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(timestamp(date))
        }
        return try encoder.encode(payload)
    }

    public static func decode(_ data: Data) throws -> Payload {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            guard let date = date(s) else { throw Failure.badTimestamp(s) }
            return date
        }
        return try decoder.decode(Payload.self, from: data)
    }

    /// `YYYY-MM-DDTHH:MM:SS.sssZ` in UTC, rounded to the nearest millisecond.
    public static func timestamp(_ date: Date) -> String {
        let ms = (date.timeIntervalSince1970 * 1000).rounded()
        let whole = Date(timeIntervalSince1970: (ms / 1000).rounded(.down))
        let millis = Int(ms.truncatingRemainder(dividingBy: 1000) + 1000) % 1000
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: whole)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                      c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!, millis)
    }

    /// Parses `YYYY-MM-DDTHH:MM:SS.sssZ`. Returns nil for any other form.
    public static func date(_ string: String) -> Date? {
        let parts = string.split(separator: ".")
        guard parts.count == 2, parts[1].count == 4, parts[1].hasSuffix("Z"),
              let millis = Int(parts[1].dropLast()),
              let whole = try? Date(String(parts[0]) + "Z", strategy: .iso8601) else { return nil }
        return whole.addingTimeInterval(Double(millis) / 1000)
    }
}
