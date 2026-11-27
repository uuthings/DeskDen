import Foundation

/// Every range is half open and expressed in the ledger's fixed civil calendar.
public enum NetworkTrafficGrain: String, Hashable, CaseIterable, Sendable {
    case day, week, month, year
    public var component: Calendar.Component {
        switch self { case .day: .day; case .week: .weekOfYear; case .month: .month; case .year: .year }
    }
}

public enum NetworkTrafficPeriod: Hashable, Sendable {
    case recent, year(Date), month(Date)
}

public struct NetworkTrafficBucket: Identifiable, Equatable, Sendable {
    public var id: Date
    public var span: DateInterval
    public var value = DeviceNetworkDay()
    public var recordedDays = 0
    public var containsArchive = false
}

public struct NetworkTrafficActivityDay: Identifiable, Equatable, Sendable {
    public var id: Date
    public var value: DeviceNetworkDay?
    /// Whole archives enter the running balance after their last day. Only measured daily buckets expose it.
    public var cumulative: DeviceNetworkDay?
    public var isArchived: Bool
}

public struct NetworkTrafficHistoryWindow: Sendable {
    public let range: DateInterval
    public let calendar: Calendar
    public let total: DeviceNetworkDay
    public let recordedDays: Int
    public let containsArchive: Bool
    public let hasArchivedDates: Bool
    public let omitsPartialArchive: Bool
    public let olderHistoryExpired: Bool
    public let periods: [NetworkTrafficPeriod]
    public let days: [NetworkTrafficActivityDay]
    public let rows: [NetworkTrafficGrain: [NetworkTrafficBucket]]

    public func clippedRange(_ grain: NetworkTrafficGrain, at date: Date) -> DateInterval {
        let full = calendar.dateInterval(of: grain.component, for: date) ?? range
        let start = max(range.start, full.start)
        return DateInterval(start: start, end: max(start, min(range.end, full.end)))
    }
}

extension DeviceTrafficLedger {
    public func historyWindow(scope: DeviceTrafficScope, period: NetworkTrafficPeriod, within parent: DateInterval? = nil,
                              includesMonthlyArchives: Bool = true, at now: Date) -> NetworkTrafficHistoryWindow {
        let calendar = self.calendar
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let monthStart = calendar.dateInterval(of: .month, for: today)!.start
        let requested: DateInterval
        switch period {
        case .recent: requested = DateInterval(start: calendar.date(byAdding: .month, value: -11, to: monthStart)!, end: tomorrow)
        case .month(let date): requested = calendar.dateInterval(of: .month, for: date)!
        case .year(let date): requested = calendar.dateInterval(of: .year, for: date)!
        }
        let from = max(requested.start, parent?.start ?? requested.start)
        let end = max(from, min(requested.end, tomorrow, parent?.end ?? requested.end))
        let range = DateInterval(start: from, end: end)
        let ledger = scopes[scope] ?? DeviceNetworkLedger(now: startedAt)
        var buckets: [NetworkTrafficGrain: [Date: NetworkTrafficBucket]] = [:]
        var total = DeviceNetworkDay(), recordedDays = 0
        var retained: [Date: DeviceNetworkDay] = [:]
        var months = Set<Date>(), years = Set<Date>()
        var archives: [DateInterval] = [], containsArchive = false, partialArchive = false
        var completedArchives: [Date: DeviceNetworkDay] = [:]

        func indexPeriod(_ day: Date) {
            months.insert(calendar.dateInterval(of: .month, for: day)!.start)
            years.insert(calendar.dateInterval(of: .year, for: day)!.start)
        }
        func include(_ value: DeviceNetworkDay, on day: Date, count: Int, archived: Bool) {
            total.merge(value)
            recordedDays += count
            for grain in NetworkTrafficGrain.allCases where !archived || grain == .month || grain == .year {
                let bucket = calendar.dateInterval(of: grain.component, for: day)!
                let span = DateInterval(start: max(from, bucket.start), end: min(end, bucket.end))
                var record = buckets[grain]?[bucket.start] ?? NetworkTrafficBucket(id: bucket.start, span: span)
                record.value.merge(value)
                record.recordedDays += count
                record.containsArchive = record.containsArchive || archived
                buckets[grain, default: [:]][bucket.start] = record
            }
        }
        for (key, value) in ledger.days where value.coveredSeconds > 0 {
            guard let day = DeviceNetworkLedger.date(forDay: key, calendar: calendar), day <= today else { continue }
            indexPeriod(day)
            if day >= from && day < end {
                retained[day] = value
                include(value, on: day, count: 1, archived: false)
            }
        }
        for archive in ledger.archivedMonths.values where archive.recordedDays > 0 {
            guard let first = DeviceNetworkLedger.date(forDay: archive.firstDay, calendar: calendar),
                  let last = DeviceNetworkLedger.date(forDay: archive.lastDay, calendar: calendar), first <= today else { continue }
            indexPeriod(first)
            let until = calendar.date(byAdding: .day, value: 1, to: last)!
            if first < end && until > from {
                archives.append(DateInterval(start: first, end: until))
                guard includesMonthlyArchives else { continue }
                if first >= from && until <= min(end, now) {
                    completedArchives[until, default: DeviceNetworkDay()].merge(archive.totals)
                    include(archive.totals, on: first, count: archive.recordedDays, archived: true)
                    containsArchive = true
                } else { partialArchive = true }
            }
        }
        var daily: [NetworkTrafficActivityDay] = [], running = DeviceNetworkDay()
        var cursor = from
        while cursor < end {
            if let archive = completedArchives[cursor] { running.merge(archive) }
            let reading = retained[cursor]
            if let reading { running.merge(reading) }
            let isArchived = archives.contains { $0.start <= cursor && cursor < $0.end }
            daily.append(.init(id: cursor, value: reading, cumulative: reading == nil ? nil : running, isArchived: isArchived))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        return .init(range: range, calendar: calendar, total: total, recordedDays: recordedDays,
                     containsArchive: containsArchive, hasArchivedDates: !archives.isEmpty, omitsPartialArchive: partialArchive, olderHistoryExpired: ledger.olderHistoryExpired,
                     periods: [.recent] + years.sorted(by: >).map(NetworkTrafficPeriod.year) + months.sorted(by: >).map(NetworkTrafficPeriod.month),
                     days: daily, rows: buckets.mapValues { $0.values.sorted { $0.id > $1.id } })
    }
}
