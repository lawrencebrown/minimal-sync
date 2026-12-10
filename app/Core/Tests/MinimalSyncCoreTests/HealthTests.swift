#if canImport(HealthKit)
import Foundation
import HealthKit
import Testing
@testable import MinimalSyncCore

@Suite("HealthKit mapping")
struct HealthMappingTests {
    let start = Date(timeIntervalSince1970: 1796932800.123)

    func quantitySample(_ id: HKQuantityTypeIdentifier, _ value: Double, _ unit: HKUnit) -> HKQuantitySample {
        HKQuantitySample(type: HKQuantityType(id), quantity: HKQuantity(unit: unit, doubleValue: value), start: start, end: start)
    }

    @Test func bodyMassInKilograms() throws {
        let hk = quantitySample(.bodyMass, 147.0, .pound())
        let s = try #require(HealthMapping.sample(hk, as: .bodyMass))
        #expect(s.id == hk.uuid.uuidString)
        #expect(s.type == "bodyMass" && s.unit == "kg")
        #expect(abs(s.value - 66.67798) < 0.0001)
        #expect(s.start == start && s.end == start)
        #expect(s.meta.isEmpty)
        #expect(s.sourceId == hk.sourceRevision.source.bundleIdentifier)
    }

    @Test func bodyFatIsZeroToHundred() throws {
        let hk = quantitySample(.bodyFatPercentage, 0.185, .percent())
        #expect(HealthMapping.value(of: hk, as: .bodyFatPercentage) == 18.5)
    }

    @Test func wrongTypeDoesNotMap() {
        let hk = quantitySample(.stepCount, 10, .count())
        #expect(HealthMapping.sample(hk, as: .bodyMass) == nil)
        #expect(HealthMapping.sample(hk, as: .sleep) == nil)
    }

    @Test func everyTypeHasAHealthKitType() {
        #expect(Set(DataType.allCases.map(\.healthKitType)).count == 8)
        #expect(DataType.readable == [.bodyMass, .bodyFatPercentage, .leanBodyMass, .steps,
                                      .restingHeartRate, .heartRateVariability, .sleep])
    }

    /// Each quantity type in its contract unit (spec Data types table), whatever unit HealthKit stored it in.
    @Test(arguments: [
        (DataType.leanBodyMass, HKQuantityTypeIdentifier.leanBodyMass, 110.0, HKUnit.pound(), 49.89516, "kg"),
        (.bodyFatPercentage, .bodyFatPercentage, 0.215, .percent(), 21.5, "%"),
        (.steps, .stepCount, 1234, .count(), 1234, "count"),
        (.restingHeartRate, .restingHeartRate, 1.0, HKUnit.count().unitDivided(by: .second()), 60, "bpm"),
        (.heartRateVariability, .heartRateVariabilitySDNN, 0.042, .second(), 42, "ms"),
    ])
    func quantityTypesInContractUnits(type: DataType, id: HKQuantityTypeIdentifier, stored: Double, unit: HKUnit,
                                      expected: Double, contractUnit: String) throws {
        let hk = quantitySample(id, stored, unit)
        let s = try #require(HealthMapping.sample(hk, as: type))
        #expect(s.type == type.rawValue && s.unit == contractUnit)
        #expect(abs(s.value - expected) < 0.0001)
        #expect(s.id == hk.uuid.uuidString && s.meta.isEmpty)
    }

    /// Each HealthKit sleep stage becomes one interval: duration in seconds, its contract stage name in meta.
    @Test(arguments: [
        (HKCategoryValueSleepAnalysis.inBed, "inBed"),
        (.awake, "awake"),
        (.asleepCore, "asleepCore"),
        (.asleepDeep, "asleepDeep"),
        (.asleepREM, "asleepREM"),
        (.asleepUnspecified, "asleepUnspecified"),
    ])
    func sleepStageIntervals(stage: HKCategoryValueSleepAnalysis, name: String) throws {
        let start = Date(timeIntervalSince1970: 1_765_000_000)
        let hk = HKCategorySample(type: HKCategoryType(.sleepAnalysis), value: stage.rawValue,
                                  start: start, end: start.addingTimeInterval(1_530))
        let s = try #require(HealthMapping.sleepSample(hk))
        #expect(s.id == hk.uuid.uuidString)
        #expect(s.type == "sleep" && s.unit == "s" && s.value == 1_530)
        #expect(s.start == start && s.end == start.addingTimeInterval(1_530))
        #expect(s.meta == ["stage": .string(name)])
    }

    /// I3: a stage HealthKit adds later is skipped, not sent under a made-up name.
    @Test func unknownSleepStageIsSkipped() {
        #expect(HealthMapping.sleepStage(99) == nil)
    }

    /// The payload carries the stage as meta.stage, as spec/schema.json requires.
    @Test func sleepStageEncodesInMeta() throws {
        let start = Date(timeIntervalSince1970: 1_765_000_000)
        let hk = HKCategorySample(type: HKCategoryType(.sleepAnalysis),
                                  value: HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                                  start: start, end: start.addingTimeInterval(600))
        let sample = try #require(HealthMapping.sleepSample(hk))
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any]
        #expect((json?["meta"] as? [String: String]) == ["stage": "asleepDeep"])
        #expect(json?["unit"] as? String == "s")
    }
}

@Suite("Anchors")
struct AnchorStoreTests {
    @Test func savesPerTypeAndResets() throws {
        let suite = "minimalsync.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AnchorStore(defaults: defaults)

        #expect(store.anchor(for: .bodyMass) == nil)
        try store.save(HKQueryAnchor(fromValue: 42), for: .bodyMass)
        #expect(store.anchor(for: .bodyMass) == HKQueryAnchor(fromValue: 42))
        #expect(store.anchor(for: .steps) == nil)
        #expect(AnchorStore(defaults: defaults).anchor(for: .bodyMass) == HKQueryAnchor(fromValue: 42)) // survives relaunch
        store.reset()
        #expect(store.anchor(for: .bodyMass) == nil)
    }
}
#endif
