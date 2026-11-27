import Foundation
import XCTest
@testable import LauncherCore

final class DeviceNetworkRetentionTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value
    }
    private var start: Date { calendar.date(from: DateComponents(year: 2020, month: 1, day: 1))! }
    private func counter(_ received: UInt64) -> [String: DeviceNetworkCounter] { ["en0": .init(received: received, sent: 0)] }
    private func recorded(_ count: Int) -> DeviceNetworkLedger {
        var accumulator = DeviceNetworkAccumulator(ledger: .init(now: start))
        for day in 0..<count {
            let date = calendar.date(byAdding: .day, value: day, to: start)!
            _ = accumulator.ingest(counter(UInt64(day) * 100), at: date, maximumGap: 6, calendar: calendar)
            _ = accumulator.ingest(counter(UInt64(day) * 100 + 10), at: date.addingTimeInterval(2), maximumGap: 6, calendar: calendar)
        }
        return accumulator.ledger
    }

    func testTwoYearsCompactWithoutDoubleCountingAndSurviveRestart() throws {
        let network = recorded(760)
        XCTAssertEqual(network.days.count, 400)
        XCTAssertFalse(network.archivedMonths.isEmpty)
        XCTAssertLessThanOrEqual(network.archivedMonths.count, 120)
        XCTAssertEqual(network.days.values.reduce(0) { $0 + $1.received } + network.archivedMonths.values.reduce(0) { $0 + $1.totals.received }, 7_600)
        XCTAssertEqual(network.recordingReceived, 7_600)
        let restored = try JSONDecoder().decode(DeviceNetworkLedger.self, from: JSONEncoder().encode(network)).validated()
        XCTAssertEqual(restored, network)
        var resumed = DeviceNetworkAccumulator(ledger: restored)
        let last = calendar.date(byAdding: .day, value: 759, to: start)!
        XCTAssertNil(resumed.ingest(counter(90_000), at: last.addingTimeInterval(4), maximumGap: 6, calendar: calendar))
        XCTAssertEqual(resumed.ingest(counter(90_010), at: last.addingTimeInterval(6), maximumGap: 6, calendar: calendar)?.received, 10)
        XCTAssertEqual(resumed.ledger.recordingReceived, 7_610)
        XCTAssertEqual(resumed.ledger.archivedMonths, restored.archivedMonths)
    }

    func testLegacyJSONKeepsExistingDaysWithoutInventingOlderHistory() throws {
        let value = recorded(3)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        for key in ["archivedMonths", "compactedThroughDay", "olderHistoryExpired"] { json.removeValue(forKey: key) }
        let decoded = try JSONDecoder().decode(DeviceNetworkLedger.self, from: JSONSerialization.data(withJSONObject: json)).validated()
        XCTAssertEqual(decoded.days, value.days)
        XCTAssertEqual(decoded.recordingReceived, 30)
        XCTAssertTrue(decoded.archivedMonths.isEmpty)
        XCTAssertNil(decoded.compactedThroughDay)
    }

    func testArchivedMonthlyQueryDoesNotInventPartialMonthDistribution() throws {
        var traffic = DeviceTrafficLedger(now: start, timeZone: calendar.timeZone)
        traffic.scopes[.all] = recorded(760)
        let now = calendar.date(byAdding: .day, value: 760, to: start)!
        var budget = DeviceTrafficBudget(); budget.period = .custom
        budget.customStart = .init(year: 2020, month: 1, day: 1); budget.customEndInclusive = .init(year: 2020, month: 1, day: 31)
        let whole = traffic.summary(budget: budget, at: now)
        XCTAssertEqual(whole.received, 310)
        XCTAssertTrue(whole.includesMonthlyHistory)
        XCTAssertTrue(whole.isPartialPeriod) // 2 measured seconds per day are not complete coverage.
        budget.customStart = .init(year: 2020, month: 1, day: 15)
        budget.customEndInclusive = .init(year: 2020, month: 1, day: 20)
        let partial = traffic.summary(budget: budget, at: now)
        XCTAssertEqual(partial.totalBytes, 0)
        XCTAssertTrue(partial.omitsPartialArchivedMonth)
        XCTAssertTrue(partial.isPartialPeriod)
        budget.customStart = .init(year: 2020, month: 1, day: 1)
        budget.customEndInclusive = DeviceBudgetDate(now, calendar: calendar)
        XCTAssertEqual(traffic.summary(budget: budget, at: now).received, 7_600)
        XCTAssertEqual(traffic.history(scope: .all, yearly: false, at: now).reduce(0) { $0 + $1.received }, 7_600)
        XCTAssertEqual(traffic.history(scope: .all, yearly: true, at: now).reduce(0) { $0 + $1.received }, 7_600)
        XCTAssertTrue(traffic.history(scope: .all, yearly: true, at: now).allSatisfy(\.isPartial))
    }

    func testCompactedMonthAndRemainingDaysMergeExactlyOnce() {
        var traffic = DeviceTrafficLedger(now: start, timeZone: calendar.timeZone)
        traffic.scopes[.all] = recorded(415) // Jan 1–15 compacted, Jan 16–31 still daily.
        let now = calendar.date(byAdding: .day, value: 415, to: start)!
        let daily = traffic.history(scope: .all, granularity: .day, at: now)
        XCTAssertEqual(daily.count, 400)
        XCTAssertEqual(daily.last?.id, "2020-01-16")
        XCTAssertFalse(daily.contains(where: \.containsArchivedDays))
        let january = traffic.history(scope: .all, granularity: .month, at: now).first { $0.id == "2020-01" }
        XCTAssertEqual(january?.received, 310)
        XCTAssertEqual(january?.containsArchivedDays, true)
        XCTAssertEqual(traffic.retainedTotal(scope: .all).received, 4_150)
        let network = traffic.scopes[.all]!
        XCTAssertEqual(network.archivedMonths["2020-01"]?.totals.received, 150)
        var backwards = DeviceNetworkAccumulator(ledger: network)
        XCTAssertNil(backwards.ingest(counter(100), at: start, maximumGap: 6, calendar: calendar))
        XCTAssertNil(backwards.ingest(counter(110), at: start.addingTimeInterval(2), maximumGap: 6, calendar: calendar))
        XCTAssertEqual(backwards.ledger, network)
    }

    func testDailyHistoryDistinguishesMeasuredZeroAndGapsInTheLedgerTimeZone() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        var traffic = DeviceTrafficLedger(now: start, timeZone: zone)
        var idle = DeviceNetworkDay()
        idle.coveredSeconds = 30
        var gap = DeviceNetworkDay()
        gap.excludedIntervals = 1
        traffic.scopes[.wifi]?.days = ["2020-01-01": idle, "2020-01-03": gap]

        let rows = traffic.history(scope: .wifi, granularity: .day, at: start.addingTimeInterval(3 * 86400))
        XCTAssertEqual(rows.map(\.id), ["2020-01-03", "2020-01-01"])
        XCTAssertEqual(rows.map(\.totalBytes), [0, 0])
        XCTAssertEqual(rows.map(\.coveredSeconds), [0, 30])
        XCTAssertEqual(rows.last?.start, start.addingTimeInterval(-8 * 3600))
        XCTAssertTrue(traffic.history(scope: .ethernet, granularity: .day, at: start).isEmpty)
        XCTAssertEqual(traffic.retainedTotal(scope: .wifi).coveredSeconds, 30)
        XCTAssertEqual(traffic.retainedTotal(scope: .ethernet).coveredSeconds, 0)
    }

    func testActivityWindowClipsWeeksAndPreservesMissingAndMeasuredZero() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var traffic = DeviceTrafficLedger(now: start, timeZone: zone)
        let calendar = traffic.calendar
        func day(_ key: String) throws -> Date { try XCTUnwrap(DeviceNetworkLedger.date(forDay: key, calendar: calendar)) }
        func sample(_ download: UInt64, _ seconds: Double) -> DeviceNetworkDay {
            var value = DeviceNetworkDay(); value.received = download; value.coveredSeconds = seconds; return value
        }
        let cutoff = try day("2026-03-10")
        traffic.scopes[.wifi]?.days = ["2026-03-07": sample(20, 5), "2026-03-08": sample(0, 8),
                                       "2026-03-10": sample(4, 2), "2026-03-11": sample(77, 3)]
        let window = traffic.historyWindow(scope: .wifi, period: .recent, at: cutoff.addingTimeInterval(10))
        XCTAssertEqual(window.range.start, try day("2025-04-01"))
        XCTAssertEqual(window.total.received, 24)
        XCTAssertEqual(window.recordedDays, 3)
        XCTAssertEqual(window.days.last?.id, cutoff)
        XCTAssertEqual(window.days.last?.cumulative?.received, 24)
        let zero = try XCTUnwrap(window.days.first { $0.id == (try? day("2026-03-08")) })
        XCTAssertEqual(zero.value?.totalBytes, 0)
        XCTAssertEqual(zero.value?.coveredSeconds, 8)
        XCTAssertEqual(zero.cumulative?.received, 20)
        XCTAssertNil(window.days.first { $0.id == (try? day("2026-03-09")) }?.cumulative)
        XCTAssertEqual(window.clippedRange(.day, at: zero.id).duration, 23 * 3600)
        let week = try XCTUnwrap(window.rows[.week]?.first)
        XCTAssertEqual(week.span.start, try day("2026-03-09"))
        XCTAssertEqual(week.span.end, try day("2026-03-11"))
        XCTAssertEqual(week.value.received, 4)
        let drilled = traffic.historyWindow(scope: .wifi, period: .recent, within: week.span, at: cutoff)
        XCTAssertEqual(drilled.total, week.value)
        XCTAssertEqual(drilled.rows[.day]?.count, 1)
        XCTAssertEqual(traffic.historyWindow(scope: .ethernet, period: .recent, at: cutoff).total.coveredSeconds, 0)
        traffic.scopes[.wifi]?.days["2026-02-28"] = sample(100, 4)
        traffic.scopes[.wifi]?.days["2026-03-01"] = sample(7, 2)
        let march = traffic.historyWindow(scope: .wifi, period: .month(try day("2026-03-01")), at: cutoff)
        let firstWeek = try XCTUnwrap(march.rows[.week]?.last)
        XCTAssertEqual(firstWeek.span.start, try day("2026-03-01"))
        XCTAssertEqual(firstWeek.span.end, try day("2026-03-02"))
        XCTAssertEqual(firstWeek.value.received, 7)
    }

    func testActivityLeavesCompactedMonthOutOfDailyAndWeeklyCells() throws {
        var traffic = DeviceTrafficLedger(now: start, timeZone: calendar.timeZone)
        traffic.scopes[.all] = recorded(415)
        let cutoff = calendar.date(byAdding: .day, value: 415, to: start)!
        let window = traffic.historyWindow(scope: .all, period: .month(start), at: cutoff)
        XCTAssertTrue(window.containsArchive)
        let detailed = traffic.historyWindow(scope: .all, period: .month(start), within: window.range,
                                             includesMonthlyArchives: false, at: cutoff)
        XCTAssertTrue(detailed.hasArchivedDates)
        XCTAssertFalse(detailed.containsArchive)
        XCTAssertEqual(detailed.total.received, 160)
        XCTAssertEqual(window.total.received, 310)
        XCTAssertEqual(window.recordedDays, 31)
        XCTAssertEqual(window.rows[.month]?.first?.value, window.total)
        XCTAssertEqual(window.days.first?.isArchived, true)
        XCTAssertNil(window.days.first?.value)
        XCTAssertEqual(window.days.last?.cumulative, window.total)
        XCTAssertEqual(window.rows[.week]?.map { $0.value.received }.reduce(0,+), 160)
        let clipped = DateInterval(start: calendar.date(byAdding: .day, value: 12, to: start)!,
                                   end: calendar.date(byAdding: .day, value: 17, to: start)!)
        let part = traffic.historyWindow(scope: .all, period: .month(start), within: clipped, at: cutoff)
        XCTAssertTrue(part.omitsPartialArchive)
        XCTAssertFalse(part.containsArchive)
        XCTAssertEqual(part.total.received, 20)
        XCTAssertEqual(part.days.last?.cumulative, part.total)
    }

    func testCompletedArchiveCarriesIntoNextMeasuredDayWithoutFillingGaps() throws {
        var traffic = DeviceTrafficLedger(now: start, timeZone: calendar.timeZone)
        var network = recorded(415) // Jan 1–15 are archived as one balance.
        network.days.removeValue(forKey: "2020-01-16")
        network.days.removeValue(forKey: "2020-01-17")
        traffic.scopes[.all] = network
        let january = traffic.historyWindow(scope: .all, period: .month(start),
                                            at: calendar.date(byAdding: .month, value: 2, to: start)!)
        let archive = try XCTUnwrap(network.archivedMonths["2020-01"])
        var expected = archive.totals
        let retained = try XCTUnwrap(network.days["2020-01-18"])
        expected.merge(retained)
        XCTAssertTrue(january.days.prefix(17).allSatisfy { $0.cumulative == nil })
        XCTAssertEqual(january.days[17].value, retained)
        XCTAssertEqual(january.days[17].cumulative, expected)
        XCTAssertEqual(january.days.last?.cumulative, january.total)
        XCTAssertEqual(january.rows[.week]?.reduce(0) { $0 + $1.value.received }, 140)
        let earlierCutoff = try XCTUnwrap(DeviceNetworkLedger.date(forDay: "2020-01-15", calendar: calendar))
        let unfinished = traffic.historyWindow(scope: .all, period: .month(start), at: earlierCutoff.addingTimeInterval(3600))
        XCTAssertTrue(unfinished.omitsPartialArchive)
        XCTAssertFalse(unfinished.containsArchive)
        XCTAssertEqual(unfinished.total.received, 0)
    }

    func testFifteenYearsStayBoundedAndMarkExpiredOlderMonths() throws {
        var ledger = DeviceNetworkLedger(now: start)
        for day in 0..<5_500 {
            let date = calendar.date(byAdding: .day, value: day, to: start)!
            var value = DeviceNetworkDay(); value.received = 10; value.coveredSeconds = 2
            value.firstSample = date; value.lastSample = date.addingTimeInterval(2)
            ledger.days[DeviceNetworkLedger.dayKey(date, calendar: calendar)] = value
        }
        ledger.compactHistory()
        XCTAssertEqual(ledger.days.count, 400)
        XCTAssertEqual(ledger.archivedMonths.count, 120)
        XCTAssertTrue(ledger.olderHistoryExpired)
        _ = try ledger.validated()
        let encoded = try JSONEncoder().encode(ledger)
        XCTAssertLessThan(encoded.count, 200_000)
        var corrupt = ledger
        corrupt.days[try XCTUnwrap(ledger.compactedThroughDay)] = .init()
        XCTAssertThrowsError(try corrupt.validated())
    }

    func testPersistenceCoalescesRetriesAndFlushesDirtyState() {
        var schedule = DevicePersistenceSchedule(), writes = 0
        XCTAssertFalse(schedule.beginWrite(at: 0, force: true))
        for second in 0..<60 {
            schedule.markChanged()
            if schedule.beginWrite(at: Double(second)) { writes += 1; schedule.didWrite() }
        }
        XCTAssertEqual(writes, 2)
        XCTAssertTrue(schedule.dirty)
        XCTAssertTrue(schedule.beginWrite(at: 59, force: true))
        schedule.didWrite()
        XCTAssertFalse(schedule.beginWrite(at: 60, force: true))
        schedule.markChanged()
        XCTAssertFalse(schedule.beginWrite(at: 60))
        XCTAssertTrue(schedule.beginWrite(at: 89))
        // Failed writes stay dirty, but do not spin at the sampling frequency.
        XCTAssertTrue(schedule.dirty)
        XCTAssertFalse(schedule.beginWrite(at: 90))
        XCTAssertTrue(schedule.beginWrite(at: 119))
        XCTAssertTrue(schedule.beginWrite(at: 1)) // new monotonic clock epoch
    }
}
