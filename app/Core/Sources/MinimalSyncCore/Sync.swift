#if canImport(HealthKit)
import Foundation
import HealthKit

/// Sending Health changes to the receiver. Rules: spec/RECEIVER.md section 7.
/// - At most 1,000 samples and 1,000,000 bytes of body per request.
/// - A fresh webhook-id for every attempt (RequestBuilder's default).
/// - Only 2xx counts. Then, and only then, the anchor for that type moves on.
/// - 413 halves the batch and tries again; 401/403 asks for re-pairing; anything else stops this sync.
///   Nothing is dropped: the next sync reads the same changes again from the unchanged anchor.

/// Where changes come from. HealthReader in the app, a fake in tests.
public protocol HealthChangeSource: Sendable {
    func changes(of type: DataType, since anchor: HKQueryAnchor?, limit: Int) async throws -> HealthChanges
}

extension HealthReader: HealthChangeSource {}

/// An HTTP answer: the status and the body (the pairing check reads the echoed challenge).
public struct HTTPResult: Sendable, Equatable {
    public let status: Int
    public let body: Data
    public init(status: Int, body: Data = Data()) {
        self.status = status
        self.body = body
    }
}

/// Sends one request. Must not follow redirects.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResult
}

/// URLSession without cookies, cache or redirects.
public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    public override init() {}

    public func send(_ request: URLRequest) async throws -> HTTPResult {
        let (body, response) = try await session.data(for: request)
        return HTTPResult(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: body)
    }

    /// A redirect counts as a failure (RECEIVER.md section 3), so it is never followed.
    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? { nil }
}

public enum SyncFailure: Error, Equatable, Sendable, Codable {
    /// 401 or 403: "Receiver rejected the signature", offer re-pairing.
    case rePairNeeded(status: Int)
    /// A 3xx answer. The receiver URL must answer directly.
    case redirected(status: Int)
    /// Any other non-2xx status.
    case rejected(status: Int)
    /// No answer: offline, timeout, TLS, DNS.
    case network(String)
    /// One sample alone is over the size limit, or still gets 413.
    case tooLarge
    /// HealthKit failed to read.
    case health(String)
}

/// What the app needs to sync. Written by pairing (gwn.7), read on every sync.
/// Settings saved before encrypted-only carry a `mode` key, which decoding ignores.
public struct SyncSettings: Codable, Equatable, Sendable {
    public var url: URL
    public var types: Set<DataType>
    public var device: String

    public init(url: URL, types: Set<DataType>, device: String = Payload.newDeviceID()) {
        self.url = url
        self.types = types
        self.device = device
    }

    private static let key = "sync.settings"

    public static func load(from defaults: UserDefaults = .standard) -> SyncSettings? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SyncSettings.self, from: $0) }
    }

    public func save(to defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }

    public static func clear(from defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }
}

public struct SyncReport: Equatable, Sendable {
    /// Samples and deletions the receiver accepted, per type.
    public var sent: [DataType: Int] = [:]
    public var deleted: [DataType: Int] = [:]
    public var requests = 0
    public var failure: SyncFailure?
    /// Stopped at the deadline with changes left; the next sync carries on from the saved anchors.
    public var stoppedAtDeadline = false
    /// Health couldn't be read because the phone is locked. Not a failure:
    /// nothing more is read, anchors stay put, and the next run after unlocking catches up.
    public var phoneLocked = false
    public var succeeded: Bool { failure == nil }
}

public actor SyncEngine {
    public static let maxSamples = 1000
    public static let maxBodyBytes = 1_000_000

    let source: HealthChangeSource
    let transport: HTTPTransport
    let anchors: AnchorStore
    let keys: Keys
    let appVersion: String
    let timeZone: @Sendable () -> String
    let now: @Sendable () -> Date
    private var running = false

    public init(source: HealthChangeSource, transport: HTTPTransport, anchors: AnchorStore, keys: Keys,
                appVersion: String,
                timeZone: @escaping @Sendable () -> String = { TimeZone.current.identifier },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.source = source
        self.transport = transport
        self.anchors = anchors
        self.keys = keys
        self.appVersion = appVersion
        self.timeZone = timeZone
        self.now = now
    }

    /// Sends every change since the saved anchors. Returns nil when a sync is already running.
    /// With a `deadline` (background runs) no new batch starts after it.
    public func sync(_ settings: SyncSettings, deadline: Date? = nil) async -> SyncReport? {
        guard !running else { return nil }
        running = true
        defer { running = false }

        var report = SyncReport()
        for type in DataType.allCases where settings.types.contains(type) && DataType.readable.contains(type) {
            if let failure = await syncType(type, settings, deadline, &report) {
                report.failure = failure
                return report
            }
            if report.stoppedAtDeadline || report.phoneLocked { return report }
        }
        return report
    }

    /// HealthKit's answer while the phone is locked: its database is encrypted until the first unlock.
    static func isPhoneLocked(_ error: Error) -> Bool {
        (error as? HKError)?.code == .errorDatabaseInaccessible
    }

    private func syncType(_ type: DataType, _ settings: SyncSettings, _ deadline: Date?,
                          _ report: inout SyncReport) async -> SyncFailure? {
        var limit = Self.maxSamples
        while true {
            if let deadline, now() >= deadline {
                report.stoppedAtDeadline = true
                return nil
            }
            let changes: HealthChanges
            do { changes = try await source.changes(of: type, since: anchors.anchor(for: type), limit: limit) }
            catch where Self.isPhoneLocked(error) {
                report.phoneLocked = true
                return nil
            }
            catch { return .health(String(describing: error)) }
            if changes.isEmpty { return nil }

            let payload = Payload(kind: .samples, sentAt: now(), device: settings.device, tz: timeZone(),
                                  samples: changes.samples, deleted: changes.deleted)
            let request: SignedRequest
            do { request = try RequestBuilder.build(payload, keys: keys, appVersion: appVersion, now: now()) }
            catch { return .health("encoding: \(error)") }

            if request.body.count > Self.maxBodyBytes {
                guard limit > 1 else { return .tooLarge }
                limit = max(1, limit / 2)
                continue
            }

            let status: Int
            do { status = try await transport.send(request.urlRequest(to: settings.url)).status }
            catch { return .network(error.localizedDescription) }
            report.requests += 1

            switch status {
            case 200..<300:
                if let anchor = changes.anchor {
                    do { try anchors.save(anchor, for: type) } catch { return .health("saving anchor: \(error)") }
                }
                report.sent[type, default: 0] += changes.samples.count
                report.deleted[type, default: 0] += changes.deleted.count
            case 413:
                guard limit > 1 else { return .tooLarge }
                limit = max(1, limit / 2)
            case 401, 403:
                return .rePairNeeded(status: status)
            case 300..<400:
                return .redirected(status: status)
            default:
                return .rejected(status: status)
            }
        }
    }
}
#endif
