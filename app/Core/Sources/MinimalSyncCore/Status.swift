#if canImport(HealthKit)
import Foundation

/// What started a sync. Kept with the status; shown in debug logs only for now.
public enum SyncTrigger: String, Codable, Sendable, CaseIterable {
    case open, syncNow, pairing, healthChange, backgroundRefresh

    /// The words debug builds print, e.g. "sync (health change): …".
    public var debugName: String {
        switch self {
        case .open: "open"
        case .syncNow: "sync now"
        case .pairing: "pairing"
        case .healthChange: "health change"
        case .backgroundRefresh: "background refresh"
        }
    }
}

/// What the status screen shows: last good sync, the last failure, and samples sent per type since pairing.
/// Kept in UserDefaults; it holds counts and times, never health values.
public struct SyncStatus: Codable, Equatable, Sendable {
    public var lastSuccess: Date?
    public var lastAttempt: Date?
    public var lastFailure: SyncFailure?
    public var sent: [DataType: Int] = [:]
    /// What started the last recorded sync.
    public var lastTrigger: SyncTrigger?

    public init() {}

    public var needsRePairing: Bool {
        if case .rePairNeeded = lastFailure { return true }
        return false
    }

    /// Adds a sync's result. Samples the receiver accepted count even if a later batch failed.
    /// A run stopped by a locked phone leaves the times and any failure as they were.
    public mutating func record(_ report: SyncReport, trigger: SyncTrigger? = nil, at date: Date = Date()) {
        for (type, count) in report.sent { sent[type, default: 0] += count }
        if report.phoneLocked { return }
        lastAttempt = date
        lastTrigger = trigger
        if let failure = report.failure {
            lastFailure = failure
        } else {
            lastFailure = nil
            lastSuccess = date
        }
    }

    private static let key = "sync.status"

    public static func load(from defaults: UserDefaults = .standard) -> SyncStatus {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SyncStatus.self, from: $0) } ?? SyncStatus()
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    public static func clear(from defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }
}

extension DataType: CodingKeyRepresentable {}

public extension SyncReport {
    /// A sync that failed before sending anything.
    static func failed(_ failure: SyncFailure) -> SyncReport {
        var report = SyncReport()
        report.failure = failure
        return report
    }
}

extension SyncFailure {
    /// One plain sentence for the status screen.
    public var message: String {
        switch self {
        case .rePairNeeded(let status):
            "Receiver rejected the signature (\(status))."
        case .redirected(let status):
            "The receiver answered with a redirect (\(status)). Use the exact address it answers on."
        case .rejected(let status):
            "The receiver answered \(status). The data will be sent again on the next sync."
        case .network(let detail):
            "Couldn't reach the receiver: \(detail) The data will be sent again on the next sync."
        case .tooLarge:
            "One sample is larger than the receiver accepts."
        case .health(let detail):
            "Couldn't read Apple Health: \(detail)"
        }
    }
}
#endif
