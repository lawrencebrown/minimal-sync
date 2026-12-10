#if canImport(HealthKit)
import Foundation
import HealthKit

/// HealthKit side of the app: which HealthKit types back each DataType, mapping samples to the
/// payload (spec/RECEIVER.md section 5), and anchored reads. Workouts are not read yet.
public extension DataType {
    /// What the app asks permission to read for this type.
    var healthKitType: HKObjectType {
        switch self {
        case .bodyMass: HKQuantityType(.bodyMass)
        case .bodyFatPercentage: HKQuantityType(.bodyFatPercentage)
        case .leanBodyMass: HKQuantityType(.leanBodyMass)
        case .steps: HKQuantityType(.stepCount)
        case .restingHeartRate: HKQuantityType(.restingHeartRate)
        case .heartRateVariability: HKQuantityType(.heartRateVariabilitySDNN)
        case .sleep: HKCategoryType(.sleepAnalysis)
        case .workout: HKObjectType.workoutType()
        }
    }

    /// The HealthKit unit that gives this type's contract unit, for quantity types.
    var healthKitUnit: HKUnit? {
        switch self {
        case .bodyMass, .leanBodyMass: .gramUnit(with: .kilo)
        case .bodyFatPercentage: .percent()          // 0–1 in HealthKit; ×100 in `value(of:)`
        case .steps: .count()
        case .restingHeartRate: .count().unitDivided(by: .minute())
        case .heartRateVariability: .secondUnit(with: .milli)
        case .sleep, .workout: nil
        }
    }

    /// Types whose reading is built. The rest can be chosen and authorised but are not read yet.
    static let readable: Set<DataType> = [.bodyMass, .bodyFatPercentage, .leanBodyMass, .steps,
                                          .restingHeartRate, .heartRateVariability, .sleep]
}

public enum HealthMapping {
    /// The contract value for a quantity sample of `type`.
    public static func value(of sample: HKQuantitySample, as type: DataType) -> Double? {
        guard let unit = type.healthKitUnit, sample.quantity.is(compatibleWith: unit) else { return nil }
        let v = sample.quantity.doubleValue(for: unit)
        return type == .bodyFatPercentage ? v * 100 : v
    }

    /// Maps a HealthKit quantity sample to a payload sample. Nil if the type has no quantity mapping.
    public static func sample(_ s: HKQuantitySample, as type: DataType) -> Sample? {
        guard let value = value(of: s, as: type) else { return nil }
        let source = s.sourceRevision.source
        return Sample(id: s.uuid.uuidString, type: type.rawValue, value: value, unit: type.unit,
                      start: s.startDate, end: s.endDate, source: source.name, sourceId: source.bundleIdentifier)
    }

    /// The contract name of a HealthKit sleep stage. Nil for a stage added after this app (I3: skipped).
    public static func sleepStage(_ raw: Int) -> String? {
        switch HKCategoryValueSleepAnalysis(rawValue: raw) {
        case .inBed: "inBed"
        case .awake: "awake"
        case .asleepCore: "asleepCore"
        case .asleepDeep: "asleepDeep"
        case .asleepREM: "asleepREM"
        case .asleepUnspecified: "asleepUnspecified"
        default: nil
        }
    }

    /// Maps a sleep analysis sample to one stage interval: value is its duration in seconds.
    /// Nil if it isn't a sleep sample or its stage is unknown.
    public static func sleepSample(_ s: HKCategorySample) -> Sample? {
        guard s.categoryType == HKCategoryType(.sleepAnalysis) else { return nil }
        guard let stage = sleepStage(s.value) else {
            #if DEBUG
            print("sleep: skipped unknown stage \(s.value)")
            #endif
            return nil
        }
        let source = s.sourceRevision.source
        return Sample(id: s.uuid.uuidString, type: DataType.sleep.rawValue,
                      value: s.endDate.timeIntervalSince(s.startDate), unit: DataType.sleep.unit,
                      start: s.startDate, end: s.endDate, source: source.name, sourceId: source.bundleIdentifier,
                      meta: ["stage": .string(stage)])
    }
}

/// The result of one anchored read. Save `anchor` only after the receiver answered 2xx.
public struct HealthChanges: @unchecked Sendable {
    public let type: DataType
    public let samples: [Sample]
    public let deleted: [String]
    public let anchor: HKQueryAnchor?
    public var isEmpty: Bool { samples.isEmpty && deleted.isEmpty }
}

public struct HealthReader: @unchecked Sendable {
    public let store: HKHealthStore

    public init(store: HKHealthStore = HKHealthStore()) { self.store = store }

    public static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    /// Asks to read `types`. HealthKit never says which were allowed; reads of denied types come back empty.
    public func requestAuthorization(for types: Set<DataType>) async throws {
        try await store.requestAuthorization(toShare: [], read: Set(types.map(\.healthKitType)))
    }

    /// New and deleted samples of `type` since `anchor` (nil = everything), at most `limit` samples.
    public func changes(of type: DataType, since anchor: HKQueryAnchor?, limit: Int = 1000) async throws -> HealthChanges {
        guard DataType.readable.contains(type) else {
            return HealthChanges(type: type, samples: [], deleted: [], anchor: anchor)
        }
        if type == .sleep {
            let descriptor = HKAnchoredObjectQueryDescriptor(
                predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis))], anchor: anchor, limit: limit)
            let result = try await descriptor.result(for: store)
            return HealthChanges(type: type,
                                 samples: result.addedSamples.compactMap(HealthMapping.sleepSample),
                                 deleted: result.deletedObjects.map(\.uuid.uuidString),
                                 anchor: result.newAnchor)
        }
        guard let quantityType = type.healthKitType as? HKQuantityType else {
            return HealthChanges(type: type, samples: [], deleted: [], anchor: anchor)
        }
        let descriptor = HKAnchoredObjectQueryDescriptor(
            predicates: [.quantitySample(type: quantityType)], anchor: anchor, limit: limit)
        let result = try await descriptor.result(for: store)
        return HealthChanges(type: type,
                             samples: result.addedSamples.compactMap { HealthMapping.sample($0, as: type) },
                             deleted: result.deletedObjects.map(\.uuid.uuidString),
                             anchor: result.newAnchor)
    }
}

/// One saved anchor per type. Kept in UserDefaults; an anchor is not a secret.
public struct AnchorStore: @unchecked Sendable {
    public let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ type: DataType) -> String { "anchor.\(type.rawValue)" }

    public func anchor(for type: DataType) -> HKQueryAnchor? {
        guard let data = defaults.data(forKey: key(type)) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
    }

    /// Call only after the receiver accepted the batch read with this anchor.
    public func save(_ anchor: HKQueryAnchor, for type: DataType) throws {
        defaults.set(try NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true), forKey: key(type))
    }

    /// Forgets every anchor, so the next sync sends everything again (reset, new receiver).
    public func reset() {
        for type in DataType.allCases { defaults.removeObject(forKey: key(type)) }
    }
}
#endif
