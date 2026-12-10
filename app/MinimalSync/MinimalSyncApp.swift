import SwiftUI
import HealthKit
import MinimalSyncCore

@main
struct MinimalSyncApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(app: app)
                .onOpenURL { app.open($0) }   // minimalsync://connect?url=…
                .task {
                    #if DEBUG
                    await DebugTools.runLaunchArguments()
                    app.reload()
                    BackgroundSync.shared.update()
                    #endif
                }
        }
        .onChange(of: scenePhase) { _, phase in
            // Sync whenever the app comes to the front (gwn.8); plan the next background sweep on leaving.
            if phase == .active { Task { await app.sync(.open) } }
            if phase == .background { BackgroundSync.scheduleRefresh() }
        }
    }
}

/// The app's one sync engine, so an open-triggered sync and Sync now never overlap.
actor AppSync {
    static let shared = AppSync()

    private var engine: SyncEngine?
    private(set) var lastReport: SyncReport?

    /// Posted after every recorded sync, so an open status screen shows background runs too.
    static let statusChanged = Notification.Name("com.example.minimalsync.statusChanged")

    /// Syncs when pairing has saved settings. Returns nil when not paired or a sync is already running.
    /// Background runs pass a `deadline` and don't ask for Health access.
    @discardableResult
    func syncIfPaired(_ trigger: SyncTrigger, deadline: Date? = nil) async -> SyncReport? {
        guard let settings = SyncSettings.load(), HealthReader.isAvailable else { return nil }
        let reader = HealthReader()
        do {
            if deadline == nil { try await reader.requestAuthorization(for: settings.types) }   // no prompt once decided
        } catch {
            let report = SyncReport.failed(.health(error.localizedDescription))
            record(report, trigger)
            return report
        }
        do {
            let engine = try self.engine ?? SyncEngine(
                source: reader, transport: URLSessionTransport(), anchors: AnchorStore(),
                keys: Keys(secret: SecretStore().loadOrCreate()),
                appVersion: AppInfo.version)
            self.engine = engine
            guard let report = await engine.sync(settings, deadline: deadline) else { return nil }
            lastReport = report
            record(report, trigger)
            #if DEBUG
            print("sync (\(trigger.debugName)): \(report.requests) requests, sent \(report.sent.values.reduce(0, +)), deleted \(report.deleted.values.reduce(0, +)), " +
                  (report.failure.map { "failed: \($0)" } ?? (report.phoneLocked ? "phone locked, later" : report.stoppedAtDeadline ? "stopped at deadline" : "ok")))
            #endif
            return report
        } catch {
            #if DEBUG
            print("sync: could not start: \(error)")
            #endif
            return nil
        }
    }

    private func record(_ report: SyncReport, _ trigger: SyncTrigger) {
        var status = SyncStatus.load()
        status.record(report, trigger: trigger)
        status.save()
        NotificationCenter.default.post(name: Self.statusChanged, object: nil)
    }

    /// Drops the cached engine, after the secret changes.
    func reset() { engine = nil }
}

#if DEBUG
/// Debug-only launch arguments for checks before the real screens exist.
/// - `-debugReadBodyMass`: print bodyMass changes since the saved anchor as a payload (gwn.6).
///   Add `-debugSaveAnchor` to save the anchor afterwards. Never prints the secret.
/// - `-debugConfigure <receiver URL> <ms_ secret>`: skip pairing. Stores the secret and
///   settings for all types and forgets the anchors; the sync on open then sends everything.
/// - `-debugSetSecret <ms_ secret>`: use a known secret, so a test receiver can share it before the
///   setup prompt hand-off exists (gwn.9). Then pair through the connect link as usual.
enum DebugTools {
    static func runLaunchArguments() async {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "-debugConfigure"), args.count > i + 2 {
            configure(url: args[i + 1], secret: args[i + 2])
            await AppSync.shared.reset()
            await AppSync.shared.syncIfPaired(.open)
        }
        if let i = args.firstIndex(of: "-debugSetSecret"), args.count > i + 1 {
            if let secret = Secret(string: args[i + 1]), (try? SecretStore().save(secret)) != nil {
                await AppSync.shared.reset()
                print("debug: secret set")
            } else {
                print("debug: set secret failed")
            }
        }
        if args.contains("-debugReadBodyMass") { await readBodyMass() }
        if args.contains("-debugWriteSamples") { await writeSamples() }
    }

    /// Simulator only: writes one known sample of each quantity type and one interval of each sleep stage,
    /// so a sync has every readable type to send.
    /// Debug builds only; the Release app never writes to Health. Never run this on a real phone.
    static func writeSamples() async {
        #if targetEnvironment(simulator)
        let store = HKHealthStore()
        let now = Date()
        let quantities: [(HKQuantityTypeIdentifier, Double, HKUnit)] = [
            (.bodyMass, 70.5, .gramUnit(with: .kilo)),
            (.bodyFatPercentage, 0.2, .percent()),
            (.leanBodyMass, 56.4, .gramUnit(with: .kilo)),
            (.stepCount, 1200, .count()),
            (.restingHeartRate, 58, HKUnit.count().unitDivided(by: .minute())),
            (.heartRateVariabilitySDNN, 45, .secondUnit(with: .milli)),
        ]
        var samples: [HKSample] = quantities.map { id, value, unit in
            HKQuantitySample(type: HKQuantityType(id), quantity: HKQuantity(unit: unit, doubleValue: value),
                             start: now.addingTimeInterval(-60), end: now)
        }
        // One interval of each sleep stage, in the last two hours (minutes before now).
        let stages: [(HKCategoryValueSleepAnalysis, Double, Double)] = [
            (.inBed, 120, 0), (.asleepCore, 120, 90), (.asleepDeep, 90, 60),
            (.asleepREM, 60, 40), (.awake, 40, 35), (.asleepUnspecified, 35, 5),
        ]
        samples += stages.map { stage, from, to in
            HKCategorySample(type: HKCategoryType(.sleepAnalysis), value: stage.rawValue,
                             start: now.addingTimeInterval(-from * 60), end: now.addingTimeInterval(-to * 60))
        }
        let types = Set(samples.map(\.sampleType))
        do {
            // In the simulator this can return before the sheet is answered, so wait up to a minute for it.
            try? await store.requestAuthorization(toShare: types, read: [])
            for _ in 0..<60 where types.contains(where: { store.authorizationStatus(for: $0) != .sharingAuthorized }) {
                try await Task.sleep(for: .seconds(1))
            }
            try await store.save(samples)
            print("debug: wrote \(samples.count) samples")
        } catch {
            print("debug: write failed: \(error)")
        }
        #else
        print("debug: -debugWriteSamples only runs in the simulator")
        #endif
    }

    static func configure(url: String, secret: String) {
        guard let url = URL(string: url), let secret = Secret(string: secret) else {
            print("debug: configure: bad URL or secret")
            return
        }
        do {
            try SecretStore().save(secret)
            let device = SyncSettings.load()?.device ?? Payload.newDeviceID()
            try SyncSettings(url: url, types: Set(DataType.allCases), device: device).save()
            AnchorStore().reset()
            print("debug: configured \(url.absoluteString), anchors reset")
        } catch {
            print("debug: configure failed: \(error)")
        }
    }

    static func readBodyMass() async {
        do {
            let store = SecretStore()
            let secret = try store.loadOrCreate()
            print("debug: keychain ok, same secret on reload: \(try store.load() == secret)")

            let reader = HealthReader()
            print("debug: health data available: \(HealthReader.isAvailable)")
            try await reader.requestAuthorization(for: [.bodyMass])
            let anchors = AnchorStore()
            let changes = try await reader.changes(of: .bodyMass, since: anchors.anchor(for: .bodyMass))
            let payload = Payload(kind: .samples, sentAt: Date(), device: "d_debug", tz: TimeZone.current.identifier,
                                  samples: changes.samples, deleted: changes.deleted)
            print("debug: \(changes.samples.count) new, \(changes.deleted.count) deleted")
            print("debug payload: " + String(decoding: try PayloadCoder.encode(payload), as: UTF8.self))
            if CommandLine.arguments.contains("-debugSaveAnchor"), let anchor = changes.anchor {
                try anchors.save(anchor, for: .bodyMass)
                print("debug: anchor saved")
            }
        } catch {
            print("debug: failed: \(error)")
        }
    }
}
#endif
