import Foundation

struct Milestone: Identifiable {
    let hours: Int
    let name: String
    var id: Int { hours }

    static let all = [
        Milestone(hours: 1, name: "The Curious"),
        Milestone(hours: 5, name: "The Explorer"),
        Milestone(hours: 10, name: "The Seeker"),
        Milestone(hours: 25, name: "The Scholar"),
        Milestone(hours: 50, name: "The Thinker"),
        Milestone(hours: 100, name: "The Philosopher"),
        Milestone(hours: 250, name: "The Intellectual"),
        Milestone(hours: 500, name: "The Polymath"),
        Milestone(hours: 1_000, name: "The Renaissance Mind"),
        Milestone(hours: 2_500, name: "The Master"),
        Milestone(hours: 5_000, name: "The Infinite Learner"),
        Milestone(hours: 10_000, name: "Beyond Limits")
    ]
}

struct Statistics {
    let calendar: Calendar
    let now: Date
    let ranges: [DateInterval]
    let days: [Date: TimeInterval]
    let lifetime: TimeInterval
    let articleTimes: [String: TimeInterval]
    let categoryTimes: [String: TimeInterval]
    let streak: Int
    let longestStreak: Int
    let average: TimeInterval

    init(_ intervals: [ReadingInterval], categories: [String: String] = [:],
         now: Date = .now, calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
        self.now = now
        let valid = intervals.filter { $0.duration > 0 }
        ranges = Self.union(valid)
        lifetime = ranges.reduce(0) { $0 + $1.duration }
        articleTimes = Dictionary(grouping: valid, by: \.articleID).mapValues {
            Self.union($0).reduce(0) { $0 + $1.duration }
        }

        // Assign ambiguous simultaneous minutes once, to the earliest-starting span.
        var assigned: [String: TimeInterval] = [:]
        var coveredUntil = Date.distantPast
        for interval in valid.sorted(by: {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.articleID != $1.articleID { return $0.articleID < $1.articleID }
            return $0.end < $1.end
        }) {
            let start = max(coveredUntil, interval.start)
            guard interval.end > start else { continue }
            let category = categories[interval.articleID] ?? ""
            assigned[category.isEmpty ? "Uncategorized" : category, default: 0] += interval.end.timeIntervalSince(start)
            coveredUntil = interval.end
        }
        categoryTimes = assigned

        var daily: [Date: TimeInterval] = [:]
        for range in ranges {
            var instant = range.start
            while instant < range.end, let day = calendar.dateInterval(of: .day, for: instant) {
                let end = min(range.end, day.end)
                guard end > instant else { break }
                daily[day.start, default: 0] += end.timeIntervalSince(instant)
                instant = end
            }
        }
        days = daily
        let today = calendar.startOfDay(for: now)
        let active = daily.keys.filter { $0 <= today && daily[$0, default: 0] >= 60 }.sorted()
        var run = 0
        var longest = 0
        var last: Date?
        for day in active {
            run = last.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } == day ? run + 1 : 1
            longest = max(longest, run)
            last = day
        }
        streak = (last == today || last == calendar.date(byAdding: .day, value: -1, to: today)) ? run : 0
        longestStreak = longest
        if let first = daily.keys.filter({ $0 <= today }).min() {
            let count = (calendar.dateComponents([.day], from: first, to: today).day ?? 0) + 1
            average = lifetime / Double(max(1, count))
        } else {
            average = 0
        }
    }

    static func union(_ intervals: [ReadingInterval]) -> [DateInterval] {
        var result: [DateInterval] = []
        for span in intervals.sorted(by: { $0.start < $1.start }) where span.duration > 0 {
            if let last = result.last, span.start <= last.end {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, span.end))
            } else {
                result.append(DateInterval(start: span.start, end: span.end))
            }
        }
        return result
    }

    var xp: Int { Int(lifetime / 60) }
    var level: Int {
        // Each successive level requires 30 XP more than the previous one.
        1 + Int((sqrt(1 + 8 * Double(xp) / 30) - 1) / 2)
    }
    var next: Milestone? { Milestone.all.first { lifetime < Double($0.hours) * 3600 } }
    var today: TimeInterval { days[calendar.startOfDay(for: now), default: 0] }
    var bestDay: TimeInterval { days.values.max() ?? 0 }

    func total(_ component: Calendar.Component) -> TimeInterval {
        guard let period = calendar.dateInterval(of: component, for: now) else { return 0 }
        return ranges.reduce(0) {
            $0 + max(0, min(period.end, $1.end).timeIntervalSince(max(period.start, $1.start)))
        }
    }
}
