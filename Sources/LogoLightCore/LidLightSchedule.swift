import Foundation

/// When Lit with Lid Closed applies each day: up to two time ranges (say, morning and evening).
/// Outside them the logo goes dark behind a closed lid, as if the option were off.
///
/// Times are minutes since midnight, 0...1440 (1440 is midnight at the end of the day). A range
/// is lit from its start, included, to its end, excluded.
public struct LidLightSchedule: Equatable, Sendable {
    public struct Range: Equatable, Sendable {
        public var isEnabled: Bool
        public var start: Int
        public var end: Int

        public init(isEnabled: Bool, start: Int, end: Int) {
            self.isEnabled = isEnabled
            self.start = LidLightSchedule.clamp(min(start, end))
            self.end = LidLightSchedule.clamp(max(start, end))
        }

        public func contains(minute: Int) -> Bool {
            isEnabled && start < end && minute >= start && minute < end
        }
    }

    public static let minutesPerDay = 1440

    /// Whether the schedule is used at all. Off, Lit with Lid Closed applies all day.
    public var isEnabled: Bool
    public var ranges: [Range]

    public init(isEnabled: Bool, ranges: [Range]) {
        self.isEnabled = isEnabled
        self.ranges = ranges
    }

    /// Morning 06:00–09:00 and evening 18:00–00:00, both on, the schedule itself off.
    public static let `default` = LidLightSchedule(isEnabled: false, ranges: [
        Range(isEnabled: true, start: 6 * 60, end: 9 * 60),
        Range(isEnabled: true, start: 18 * 60, end: 24 * 60),
    ])

    /// Whether the logo is to be lit behind a closed lid at this minute of the day.
    public func isActive(minute: Int) -> Bool {
        guard isEnabled else { return true }
        return ranges.contains { $0.contains(minute: minute) }
    }

    public func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return isActive(minute: (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }

    /// "18:00", and "00:00" for the end of the day.
    public static func format(minute: Int) -> String {
        let m = clamp(minute) % minutesPerDay
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    static func clamp(_ minute: Int) -> Int { Swift.min(Swift.max(minute, 0), minutesPerDay) }

    // MARK: - Saving

    private enum Key {
        static let enabled = "LidScheduleEnabled"
        static func rangeEnabled(_ i: Int) -> String { "LidScheduleRange\(i)Enabled" }
        static func start(_ i: Int) -> String { "LidScheduleRange\(i)Start" }
        static func end(_ i: Int) -> String { "LidScheduleRange\(i)End" }
    }

    public static func load(from defaults: UserDefaults) -> LidLightSchedule {
        var schedule = LidLightSchedule.default
        schedule.isEnabled = defaults.bool(forKey: Key.enabled)
        for i in schedule.ranges.indices {
            let fallback = schedule.ranges[i]
            func int(_ key: String, _ value: Int) -> Int {
                defaults.object(forKey: key) != nil ? defaults.integer(forKey: key) : value
            }
            schedule.ranges[i] = Range(
                isEnabled: defaults.object(forKey: Key.rangeEnabled(i)) != nil
                    ? defaults.bool(forKey: Key.rangeEnabled(i)) : fallback.isEnabled,
                start: int(Key.start(i), fallback.start),
                end: int(Key.end(i), fallback.end))
        }
        return schedule
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(isEnabled, forKey: Key.enabled)
        for (i, range) in ranges.enumerated() {
            defaults.set(range.isEnabled, forKey: Key.rangeEnabled(i))
            defaults.set(range.start, forKey: Key.start(i))
            defaults.set(range.end, forKey: Key.end(i))
        }
    }
}
