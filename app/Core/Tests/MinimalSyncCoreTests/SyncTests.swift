#if canImport(HealthKit)
import CryptoKit
import Foundation
import HealthKit
import Testing
@testable import MinimalSyncCore

/// An in-memory Health store: a list of changes, read in order. The anchor is the position in the list.
final class FakeHealth: HealthChangeSource, @unchecked Sendable {
    enum Change { case add(Sample), delete(String) }
    private let lock = NSLock()
    private var log: [Change] = []
    private var _locked = false
    /// While true, reads fail the way HealthKit does on a locked phone.
    var locked: Bool {
        get { lock.withLock { _locked } }
        set { lock.withLock { _locked = newValue } }
    }

    func add(_ count: Int, sourceName: String = "eufy Life") {
        lock.withLock {
            let start = log.count
            for i in start..<(start + count) {
                let date = Date(timeIntervalSince1970: 1796932800 + Double(i))
                log.append(.add(Sample(id: "S\(i)", type: "bodyMass", value: 60 + Double(i % 10) / 10, unit: "kg",
                                       start: date, end: date, source: sourceName, sourceId: "com.example.scale")))
            }
        }
    }

    func delete(_ id: String) { lock.withLock { log.append(.delete(id)) } }

    func changes(of type: DataType, since anchor: HKQueryAnchor?, limit: Int) async throws -> HealthChanges {
        if locked { throw HKError(.errorDatabaseInaccessible) }
        return lock.withLock {
            let from = anchor.map { a in (0...log.count).first { HKQueryAnchor(fromValue: $0) == a }! } ?? 0
            let slice = log[from..<min(log.count, from + limit)]
            var samples: [Sample] = [], deleted: [String] = []
            for change in slice {
                switch change {
                case .add(let s): samples.append(s)
                case .delete(let id): deleted.append(id)
                }
            }
            return HealthChanges(type: type, samples: samples, deleted: deleted,
                                 anchor: HKQueryAnchor(fromValue: from + slice.count))
        }
    }
}

/// Records every request and answers with `respond`.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    struct Sent { let request: URLRequest; let payload: Payload }
    private let lock = NSLock()
    private(set) var sent: [Sent] = []
    var keys: Keys
    var respond: @Sendable (Payload, URLRequest) throws -> Int

    init(keys: Keys, respond: @escaping @Sendable (Payload, URLRequest) throws -> Int = { _, _ in 204 }) {
        self.keys = keys
        self.respond = respond
    }

    func send(_ request: URLRequest) async throws -> HTTPResult {
        // Check every request the way a receiver would: signature, then decryption.
        let body = request.httpBody!
        let id = request.value(forHTTPHeaderField: "webhook-id")!
        let ts = Int(request.value(forHTTPHeaderField: "webhook-timestamp")!)!
        #expect(request.value(forHTTPHeaderField: "webhook-signature") ==
                Webhook.signature(key: keys.sign, id: id, timestamp: ts, body: body))
        #expect(body.count <= SyncEngine.maxBodyBytes)
        let plaintext = try Envelope.open(body, key: keys.encrypt, webhookID: id)   // every sync request is encrypted
        let payload = try PayloadCoder.decode(plaintext)
        lock.withLock { sent.append(Sent(request: request, payload: payload)) }
        return HTTPResult(status: try respond(payload, request))
    }
}

/// A clock tests can move forward.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ start: Date) { value = start }
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

struct SyncHarness {
    let health = FakeHealth()
    let keys = Keys(secret: Secret.generate())
    let defaults: UserDefaults
    let anchors: AnchorStore
    let transport: FakeTransport
    let engine: SyncEngine
    let settings: SyncSettings

    init(types: Set<DataType> = [.bodyMass], now: @escaping @Sendable () -> Date = { Date() }) {
        defaults = UserDefaults(suiteName: "minimalsync.sync.\(UUID().uuidString)")!
        anchors = AnchorStore(defaults: defaults)
        transport = FakeTransport(keys: keys)
        engine = SyncEngine(source: health, transport: transport, anchors: anchors, keys: keys, appVersion: "0.1",
                            timeZone: { "Europe/London" }, now: now)
        settings = SyncSettings(url: URL(string: "https://example.com/hook")!, types: types, device: "d_test")
    }

    var sentIDs: [String] { transport.sent.flatMap { $0.payload.samples.map(\.id) } }
}

@Suite("Sync engine")
struct SyncEngineTests {
    @Test func sendsEverythingInBatchesOfAtMost1000() async throws {
        let h = SyncHarness()
        h.health.add(2500)
        let report = try #require(await h.engine.sync(h.settings))
        #expect(report.succeeded)
        #expect(report.sent[.bodyMass] == 2500)
        #expect(h.transport.sent.map(\.payload.samples.count) == [1000, 1000, 500])
        #expect(h.sentIDs == (0..<2500).map { "S\($0)" })
        #expect(h.transport.sent.allSatisfy { $0.payload.device == "d_test" && $0.payload.tz == "Europe/London" })

        // Nothing new: nothing sent.
        let again = try #require(await h.engine.sync(h.settings))
        #expect(again.succeeded && again.requests == 0 && h.transport.sent.count == 3)
    }

    @Test func sendsOnlyNewChangesAndDeletions() async throws {
        let h = SyncHarness()
        h.health.add(3)
        _ = await h.engine.sync(h.settings)
        h.health.add(1)
        h.health.delete("S0")
        let report = try #require(await h.engine.sync(h.settings))
        #expect(report.sent[.bodyMass] == 1 && report.deleted[.bodyMass] == 1)
        let last = try #require(h.transport.sent.last?.payload)
        #expect(last.samples.map(\.id) == ["S3"] && last.deleted == ["S0"])
    }

    @Test func failedSendIsRetriedWithTheSameDataAndAFreshID() async throws {
        let h = SyncHarness()
        h.health.add(5)
        h.transport.respond = { _, _ in 500 }
        let failed = try #require(await h.engine.sync(h.settings))
        #expect(failed.failure == .rejected(status: 500))
        #expect(h.anchors.anchor(for: .bodyMass) == nil)

        h.transport.respond = { _, _ in 200 }
        let ok = try #require(await h.engine.sync(h.settings))
        #expect(ok.succeeded && ok.sent[.bodyMass] == 5)
        #expect(h.transport.sent.map { $0.payload.samples.map(\.id) } == [["S0", "S1", "S2", "S3", "S4"], ["S0", "S1", "S2", "S3", "S4"]])
        let ids = h.transport.sent.map { $0.request.value(forHTTPHeaderField: "webhook-id")! }
        #expect(Set(ids).count == 2)
    }

    @Test func networkErrorsKeepTheData() async throws {
        let h = SyncHarness()
        h.health.add(2)
        h.transport.respond = { _, _ in throw URLError(.timedOut) }
        let report = try #require(await h.engine.sync(h.settings))
        guard case .network = report.failure else { Issue.record("expected a network failure"); return }
        #expect(h.anchors.anchor(for: .bodyMass) == nil)
    }

    @Test func status413HalvesTheBatch() async throws {
        let h = SyncHarness()
        h.health.add(1000)
        h.transport.respond = { payload, _ in payload.samples.count > 250 ? 413 : 204 }
        let report = try #require(await h.engine.sync(h.settings))
        #expect(report.succeeded && report.sent[.bodyMass] == 1000)
        #expect(h.transport.sent.map(\.payload.samples.count) == [1000, 500, 250, 250, 250, 250])
        #expect(h.sentIDs.suffix(1000) == (0..<1000).map { "S\($0)" }[...])
    }

    @Test func status413OnASingleSampleStops() async throws {
        let h = SyncHarness()
        h.health.add(1)
        h.transport.respond = { _, _ in 413 }
        let report = try #require(await h.engine.sync(h.settings))
        #expect(report.failure == .tooLarge)
    }

    @Test(arguments: [401, 403])
    func signatureRejectionAsksForRePairing(status: Int) async throws {
        let h = SyncHarness()
        h.health.add(1)
        h.transport.respond = { _, _ in status }
        let report = try #require(await h.engine.sync(h.settings))
        #expect(report.failure == .rePairNeeded(status: status))
        #expect(h.anchors.anchor(for: .bodyMass) == nil)
    }

    @Test(arguments: [301, 302, 307, 308])
    func redirectsAreFailures(status: Int) async throws {
        let h = SyncHarness()
        h.health.add(1)
        h.transport.respond = { _, _ in status }
        let report = try #require(await h.engine.sync(h.settings))
        #expect(report.failure == .redirected(status: status))
    }

    @Test func bodiesStayUnderOneMegabyte() async throws {
        let h = SyncHarness()
        h.health.add(1000, sourceName: String(repeating: "x", count: 2000))   // about 2.2 MB as one batch
        let report = try #require(await h.engine.sync(h.settings))
        #expect(report.succeeded && report.sent[.bodyMass] == 1000)
        #expect(h.transport.sent.count > 2)
        #expect(h.transport.sent.allSatisfy { $0.request.httpBody!.count <= 1_000_000 })
    }

    @Test func deadlineStopsBeforeTheNextBatchAndTheNextSyncCarriesOn() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1796932800))
        let h = SyncHarness(now: { clock.now })
        h.health.add(2500)
        h.transport.respond = { _, _ in clock.advance(10); return 204 }   // each request takes 10 s
        let first = try #require(await h.engine.sync(h.settings, deadline: clock.now.addingTimeInterval(15)))
        #expect(first.succeeded && first.stoppedAtDeadline)
        #expect(first.sent[.bodyMass] == 2000 && first.requests == 2)

        let rest = try #require(await h.engine.sync(h.settings, deadline: clock.now.addingTimeInterval(15)))
        #expect(rest.succeeded && !rest.stoppedAtDeadline && rest.sent[.bodyMass] == 500)
        #expect(h.sentIDs == (0..<2500).map { "S\($0)" })
    }

    @Test func pastDeadlineSendsNothing() async throws {
        let h = SyncHarness()
        h.health.add(3)
        let report = try #require(await h.engine.sync(h.settings, deadline: .distantPast))
        #expect(report.stoppedAtDeadline && report.requests == 0 && h.anchors.anchor(for: .bodyMass) == nil)
    }

    @Test func lockedPhoneIsNotAFailureAndTheNextSyncCatchesUp() async throws {
        let h = SyncHarness()
        h.health.add(3)
        h.health.locked = true
        let locked = try #require(await h.engine.sync(h.settings))
        #expect(locked.phoneLocked && locked.failure == nil && locked.requests == 0)
        #expect(h.anchors.anchor(for: .bodyMass) == nil)

        h.health.locked = false
        let unlocked = try #require(await h.engine.sync(h.settings))
        #expect(!unlocked.phoneLocked && unlocked.succeeded && unlocked.sent[.bodyMass] == 3)
    }

    @Test func otherHealthErrorsAreStillFailures() async throws {
        #expect(!SyncEngine.isPhoneLocked(HKError(.errorAuthorizationDenied)))
        #expect(!SyncEngine.isPhoneLocked(URLError(.timedOut)))
        #expect(SyncEngine.isPhoneLocked(HKError(.errorDatabaseInaccessible)))
    }

    @Test func onlyChosenReadableTypesAreRead() async throws {
        // Steps are readable since milestone 5; workouts not yet (cy6.3), so they are skipped.
        let h = SyncHarness(types: [.steps, .workout])
        h.health.add(3)
        let report = try #require(await h.engine.sync(h.settings))
        #expect(report.succeeded && report.requests == 1)
        #expect(report.sent[.steps] == 3 && report.sent[.workout] == nil)
    }

    @Test func settingsRoundTrip() throws {
        let defaults = UserDefaults(suiteName: "minimalsync.settings.\(UUID().uuidString)")!
        #expect(SyncSettings.load(from: defaults) == nil)
        let s = SyncSettings(url: URL(string: "http://192.168.1.20:7333/")!, types: [.bodyMass, .steps])
        try s.save(to: defaults)
        #expect(SyncSettings.load(from: defaults) == s)
        // Settings saved before encrypted-only still load; their mode is ignored.
        let old = #"{"url":"http:\/\/192.168.1.20:7333\/","mode":"signedOnly","types":["bodyMass"],"device":"d_old"}"#
        defaults.set(Data(old.utf8), forKey: "sync.settings")
        #expect(SyncSettings.load(from: defaults) == SyncSettings(url: URL(string: "http://192.168.1.20:7333/")!, types: [.bodyMass], device: "d_old"))
        #expect(s.device.hasPrefix("d_"))
        SyncSettings.clear(from: defaults)
        #expect(SyncSettings.load(from: defaults) == nil)
    }

    @Test func transportRefusesRedirects() async {
        let transport = URLSessionTransport()
        let task = URLSession.shared.dataTask(with: URL(string: "https://example.com/")!)
        let response = HTTPURLResponse(url: URL(string: "https://example.com/")!, statusCode: 301, httpVersion: nil,
                                       headerFields: ["Location": "https://example.com/hook/"])!
        let next = await transport.urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response,
                                              newRequest: URLRequest(url: URL(string: "https://example.com/hook/")!))
        #expect(next == nil)
    }
}
#endif

#if canImport(HealthKit)
@Suite("Sync status")
struct SyncStatusTests {
    @Test func recordsSuccessFailureAndCounts() throws {
        var status = SyncStatus()
        let t1 = Date(timeIntervalSince1970: 1796932800), t2 = t1.addingTimeInterval(60), t3 = t2.addingTimeInterval(60)
        status.record(SyncReport(sent: [.bodyMass: 704], requests: 1), at: t1)
        #expect(status.lastSuccess == t1 && status.lastFailure == nil && status.sent[.bodyMass] == 704)

        var failed = SyncReport(sent: [.bodyMass: 2], requests: 2)
        failed.failure = .rePairNeeded(status: 401)
        status.record(failed, at: t2)
        #expect(status.lastSuccess == t1 && status.lastAttempt == t2 && status.needsRePairing)
        #expect(status.sent[.bodyMass] == 706)
        #expect(status.lastFailure?.message == "Receiver rejected the signature (401).")

        status.record(SyncReport(), at: t3)
        #expect(status.lastSuccess == t3 && status.lastFailure == nil && !status.needsRePairing)
    }

    @Test func recordsWhatStartedTheSync() throws {
        var status = SyncStatus()
        status.record(SyncReport(sent: [.bodyMass: 1], requests: 1), trigger: .healthChange)
        #expect(status.lastTrigger == .healthChange)
        status.record(SyncReport(), trigger: .open)
        #expect(status.lastTrigger == .open)
        #expect(SyncTrigger.healthChange.debugName == "health change")

        let defaults = UserDefaults(suiteName: "minimalsync.trigger.\(UUID().uuidString)")!
        status.save(to: defaults)
        #expect(SyncStatus.load(from: defaults).lastTrigger == .open)
    }

    @Test func lockedRunLeavesTheStatusAsItWas() throws {
        var status = SyncStatus()
        let t1 = Date(timeIntervalSince1970: 1796932800), t2 = t1.addingTimeInterval(60)
        var failed = SyncReport()
        failed.failure = .network("offline.")
        status.record(SyncReport(sent: [.bodyMass: 1], requests: 1), at: t1)
        status.record(failed, at: t1)
        let before = status

        var locked = SyncReport()
        locked.phoneLocked = true
        status.record(locked, at: t2)
        #expect(status == before)
    }

    @Test func survivesSaving() throws {
        let defaults = UserDefaults(suiteName: "minimalsync.status.\(UUID().uuidString)")!
        var status = SyncStatus()
        var report = SyncReport(sent: [.bodyMass: 3, .steps: 1], requests: 2)
        report.failure = .network("offline.")
        status.record(report)
        status.save(to: defaults)
        #expect(SyncStatus.load(from: defaults) == status)
        SyncStatus.clear(from: defaults)
        #expect(SyncStatus.load(from: defaults) == SyncStatus())
    }
}
#endif
