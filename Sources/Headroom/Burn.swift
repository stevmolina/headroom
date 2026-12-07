import Foundation

/// Recent quota readings, kept on disk so the burn rate survives a relaunch.
struct QuotaHistory: Codable {
    struct Sample: Codable, Equatable {
        var at: Date
        var used: Double
        var resetsAt: Date?
    }

    struct WindowPeak: Codable, Equatable {
        var resetsAt: Date
        var maxUsed: Double
    }

    /// Samples per metric id, oldest first, about five minutes apart.
    var samples: [String: [Sample]] = [:]

    var windowPeaks: [String: [WindowPeak]] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        samples = try container.decodeIfPresent([String: [Sample]].self, forKey: .samples) ?? [:]
        windowPeaks = try container.decodeIfPresent([String: [WindowPeak]].self, forKey: .windowPeaks) ?? [:]
    }

    mutating func record(_ usage: [ProviderUsage], at: Date) {
        for card in usage {
            let id = card.provider + (card.account?.label.map { "/" + $0 } ?? "")
            for m in card.metrics {
                let metricID = id + "#" + m.label
                record(id: metricID, sample: Sample(at: at, used: m.usedPercent, resetsAt: m.resetsAt))
                guard let resetsAt = m.resetsAt, (Burn.windowLength(label: m.label) ?? 0) >= 86400 else { continue }
                var peaks = windowPeaks[metricID] ?? []
                if let index = peaks.lastIndex(where: { abs($0.resetsAt.timeIntervalSince(resetsAt)) < 600 }) {
                    // A sharp drop within the same reset window indicates a free reset.
                    if m.usedPercent < peaks[index].maxUsed - 25 {
                        peaks.append(WindowPeak(resetsAt: resetsAt, maxUsed: m.usedPercent))
                    } else {
                        peaks[index].maxUsed = max(peaks[index].maxUsed, m.usedPercent)
                    }
                } else {
                    peaks.append(WindowPeak(resetsAt: resetsAt, maxUsed: m.usedPercent))
                    peaks.sort { $0.resetsAt < $1.resetsAt }
                }
                windowPeaks[metricID] = Array(peaks.suffix(8))
            }
        }
    }

    mutating func record(id: String, sample: Sample) {
        var list = samples[id] ?? []
        // Keep readings at least five minutes apart, plus the newest one: the
        // newest replaces the last entry until five minutes have passed since
        // the entry before it. Replacing on every 60 s poll would keep a
        // single reading and never build a trend.
        if list.count >= 2, sample.at.timeIntervalSince(list[list.count - 2].at) < 300 {
            list[list.count - 1] = sample
        } else {
            list.append(sample)
        }
        list.removeAll { sample.at.timeIntervalSince($0.at) > 6 * 3600 }
        samples[id] = list
    }

    static func load(from support: URL) -> QuotaHistory {
        let url = support.appendingPathComponent("history.json")
        guard let data = try? Data(contentsOf: url),
              let h = try? JSONDecoder().decode(QuotaHistory.self, from: data) else { return QuotaHistory() }
        return h
    }

    func save(to support: URL) {
        let url = support.appendingPathComponent("history.json")
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: url, options: .atomic) }
    }
}

enum Burn {
    /// The length of a quota window, guessed from its label. `nil` when unknown.
    static func windowLength(label: String) -> TimeInterval? {
        let l = label.lowercased()
        if l == "5h" || l == "session" || l.contains("5 hour") { return 5 * 3600 }
        if l.contains("week") || l == "fable" || l == "opus" || l == "sonnet" { return 7 * 86400 }
        if l.contains("day") || l == "24h" { return 86400 }
        if l.contains("month") { return 30 * 86400 }
        return nil
    }

    /// Percent of quota used per second, from what we have seen.
    ///
    /// Prefers the recent trend (a reading 15 to 90 minutes old in the same
    /// window). Falls back to the average pace since the window opened.
    static func rate(metricId: String, label: String, used: Double, resetsAt: Date?,
                     history: QuotaHistory, now: Date) -> Double? {
        // A long window (weekly) reads only the average pace since it opened:
        // half an hour of busy agents says nothing about the rest of the week,
        // and extrapolating it showed "runs out in 5h" with 89% left.
        let window = windowLength(label: label)
        let shortWindow = (window ?? 0) <= 86400
        if shortWindow, let past = history.samples[metricId]?.last(where: { s in
            let age = now.timeIntervalSince(s.at)
            return age >= 15 * 60 && age <= 90 * 60 && sameWindow(s.resetsAt, resetsAt)
        }) {
            let dt = now.timeIntervalSince(past.at)
            let du = used - past.used
            // Flat or falling in the same window: you are idle, so no forecast.
            return du > 0 ? du / dt : nil
        }

        guard let resetsAt, let window else { return nil }
        let elapsed = window - resetsAt.timeIntervalSince(now)
        // Early in a window one busy hour looks like a runaway pace; wait
        // until a tenth of the window (at least 30 minutes) has passed.
        guard elapsed > max(30 * 60, window * 0.1), used > 0 else { return nil }
        return used / elapsed
    }

    /// Time until the limit is used up, when that comes before the reset.
    static func runsOutIn(metricId: String, label: String, used: Double, resetsAt: Date?,
                          history: QuotaHistory, now: Date) -> TimeInterval? {
        let remaining = 100 - used
        guard remaining > 0.05, let resetsAt else { return nil }
        guard let r = rate(metricId: metricId, label: label, used: used, resetsAt: resetsAt,
                           history: history, now: now), r > 0 else { return nil }
        let toEmpty = remaining / r
        let toReset = resetsAt.timeIntervalSince(now)
        return toEmpty < toReset ? toEmpty : nil
    }

    /// The share of the window's time still to come, 0 to 100. At an even pace
    /// you would have this much of the quota left; less left means you are
    /// spending faster than the window allows. Nil when the window is unknown.
    static func pace(label: String, resetsAt: Date?, now: Date) -> Double? {
        guard let resetsAt, let window = windowLength(label: label) else { return nil }
        let left = resetsAt.timeIntervalSince(now)
        guard left > 0, left <= window * 1.05 else { return nil }
        return min(100, left / window * 100)
    }

    static func elapsedPercent(label: String, resetsAt: Date?, now: Date) -> Double? {
        pace(label: label, resetsAt: resetsAt, now: now).map { min(100, max(0, 100 - $0)) }
    }

    private static func sameWindow(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a.timeIntervalSince(b)) < 600
    }
}
