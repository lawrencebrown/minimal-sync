import BackgroundTasks
import HealthKit
import MinimalSyncCore
import UIKit

/// Registers the background work before launch finishes, as iOS requires.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundSync.registerRefreshTask()
        BackgroundSync.shared.update()
        return true
    }
}

/// Syncing without opening the app (spec: Triggers).
/// - An HKObserverQuery per chosen readable type, with background delivery `.immediate`:
///   HealthKit wakes the app after new or deleted samples, and the app syncs.
/// - A BGAppRefreshTask as a fallback sweep, scheduled each time the app goes to the background.
/// Both go through AppSync.shared, so syncs never overlap.
@MainActor
final class BackgroundSync {
    static let shared = BackgroundSync()
    nonisolated static let refreshTaskID = "com.example.minimalsync.refresh"
    /// Background runs have about 30 s; leave room for the request in flight.
    nonisolated static let budget: TimeInterval = 20

    private let store = HKHealthStore()
    private var observers: [DataType: HKObserverQuery] = [:]

    /// Matches the observers and background delivery to the saved settings: on launch, after pairing,
    /// after the types change, and on re-pair or reset (no settings: everything stops).
    func update() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let wanted = SyncSettings.load().map { $0.types.intersection(DataType.readable) } ?? []

        for (type, query) in observers where !wanted.contains(type) {
            store.stop(query)
            observers[type] = nil
            store.disableBackgroundDelivery(for: type.healthKitType) { _, _ in }
        }
        for type in wanted where observers[type] == nil {
            guard let sampleType = type.healthKitType as? HKSampleType else { continue }
            let query = HKObserverQuery(sampleType: sampleType, predicate: nil) { _, completionHandler, error in
                let done = Unchecked(completionHandler)
                guard error == nil else { done.value(); return }
                Task {
                    await AppSync.shared.syncIfPaired(.healthChange,
                                                      deadline: Date().addingTimeInterval(BackgroundSync.budget))
                    done.value()   // tells HealthKit the update is handled
                }
            }
            store.execute(query)
            observers[type] = query
            store.enableBackgroundDelivery(for: type.healthKitType, frequency: .immediate) { ok, error in
                #if DEBUG
                print("background delivery for \(type.rawValue): \(ok ? "on" : "failed: \(error.map(String.init(describing:)) ?? "?")")")
                #endif
            }
        }
    }

    // MARK: Fallback sweep

    nonisolated static func registerRefreshTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTaskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            let refresh = Unchecked(task)
            scheduleRefresh()   // keep the chain going
            let work = Task {
                let report = await AppSync.shared.syncIfPaired(.backgroundRefresh,
                                                               deadline: Date().addingTimeInterval(budget))
                refresh.value.setTaskCompleted(success: report?.succeeded ?? true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    /// Asks iOS for a refresh in 15 minutes or later. iOS decides when, based on how the phone is used.
    nonisolated static func scheduleRefresh() {
        guard SyncSettings.load() != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do { try BGTaskScheduler.shared.submit(request) } catch {
            #if DEBUG
            print("background refresh not scheduled: \(error)")   // always fails in the simulator
            #endif
        }
    }
}

/// Hands a HealthKit completion handler or a BGTask (not Sendable) to the Task that finishes it.
/// Each is used once, after the sync, so there is no concurrent access.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
