/// The data types a user can turn on, in the order of the types table in spec/RECEIVER.md.
public enum DataType: String, CaseIterable, Codable, Sendable {
    case bodyMass, bodyFatPercentage, leanBodyMass, steps
    case restingHeartRate, heartRateVariability, sleep, workout

    /// The fixed `unit` the contract sends for this type.
    public var unit: String {
        switch self {
        case .bodyMass, .leanBodyMass: "kg"
        case .bodyFatPercentage: "%"
        case .steps: "count"
        case .restingHeartRate: "bpm"
        case .heartRateVariability: "ms"
        case .sleep, .workout: "s"
        }
    }

    /// The name the app shows.
    public var displayName: String {
        switch self {
        case .bodyMass: "Weight"
        case .bodyFatPercentage: "Body fat"
        case .leanBodyMass: "Lean body mass"
        case .steps: "Steps"
        case .restingHeartRate: "Resting heart rate"
        case .heartRateVariability: "Heart rate variability"
        case .sleep: "Sleep"
        case .workout: "Workouts"
        }
    }
}
