import Foundation
import LogoLightCore

@MainActor
func lidScheduleTests(_ t: TestHarness) {
    print("\nLid light schedule")

    let morning = LidLightSchedule.Range(isEnabled: true, start: 6 * 60, end: 9 * 60)
    let evening = LidLightSchedule.Range(isEnabled: true, start: 18 * 60, end: 24 * 60)

    t.test("off, it applies all day") {
        let schedule = LidLightSchedule(isEnabled: false, ranges: [morning, evening])
        t.expectEqual(schedule.isActive(minute: 0), true)
        t.expectEqual(schedule.isActive(minute: 12 * 60), true)
    }

    t.test("on, only inside its two ranges") {
        let schedule = LidLightSchedule(isEnabled: true, ranges: [morning, evening])
        t.expectEqual(schedule.isActive(minute: 5 * 60 + 59), false)
        t.expectEqual(schedule.isActive(minute: 6 * 60), true)
        t.expectEqual(schedule.isActive(minute: 8 * 60 + 59), true)
        t.expectEqual(schedule.isActive(minute: 9 * 60), false)
        t.expectEqual(schedule.isActive(minute: 12 * 60), false)
        t.expectEqual(schedule.isActive(minute: 18 * 60), true)
        t.expectEqual(schedule.isActive(minute: 23 * 60 + 59), true)
        t.expectEqual(schedule.isActive(minute: 0), false)
    }

    t.test("a range switched off or empty lights nothing") {
        var off = morning
        off.isEnabled = false
        let empty = LidLightSchedule.Range(isEnabled: true, start: 600, end: 600)
        let schedule = LidLightSchedule(isEnabled: true, ranges: [off, empty])
        t.expectEqual(schedule.isActive(minute: 7 * 60), false)
        t.expectEqual(schedule.isActive(minute: 600), false)
    }

    t.test("ranges keep start before end, within the day") {
        let r = LidLightSchedule.Range(isEnabled: true, start: 2000, end: -5)
        t.expectEqual(r.start, 0)
        t.expectEqual(r.end, 1440)
    }

    t.test("formats the end of the day as 00:00") {
        t.expectEqual(LidLightSchedule.format(minute: 1440), "00:00")
        t.expectEqual(LidLightSchedule.format(minute: 18 * 60 + 15), "18:15")
    }

    t.test("saves and loads") {
        let defaults = UserDefaults(suiteName: "LidScheduleTests-\(UUID())")!
        t.expectEqual(LidLightSchedule.load(from: defaults), .default)
        let schedule = LidLightSchedule(isEnabled: true, ranges: [
            .init(isEnabled: false, start: 300, end: 480), .init(isEnabled: true, start: 1200, end: 1440),
        ])
        schedule.save(to: defaults)
        t.expectEqual(LidLightSchedule.load(from: defaults), schedule)
    }
}
