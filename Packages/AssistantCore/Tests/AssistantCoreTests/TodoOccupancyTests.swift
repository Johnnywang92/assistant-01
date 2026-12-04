import XCTest
@testable import AssistantCore

/// 待办占用缓冲：默认前后各 30 分钟、可拉长缩短、可设 0、且不占时间的三种形态。
final class TodoOccupancyTests: XCTestCase {

    private let calendar = Calendar(identifier: .gregorian)

    private func date(_ h: Int, _ m: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: h, minute: m))!
    }

    // MARK: - 缓冲收敛

    func testNilBufferFallsBackToDefaultThirty() {
        XCTAssertEqual(TodoOccupancy.bufferMinutes(nil), 30)
        XCTAssertEqual(TodoOccupancy.defaultBufferMinutes, 30)
    }

    func testZeroBufferIsKeptNotReplacedByDefault() {
        // 0 是用户显式选的「不占用」，绝不能被默认值顶掉
        XCTAssertEqual(TodoOccupancy.bufferMinutes(0), 0)
    }

    func testBufferIsClampedToLegalDomain() {
        XCTAssertEqual(TodoOccupancy.bufferMinutes(-15), 0)
        XCTAssertEqual(TodoOccupancy.bufferMinutes(9999), TodoOccupancy.maxBufferMinutes)
    }

    // MARK: - 时间点

    func testPointOccupiesThirtyMinutesEachSide() {
        let interval = TodoOccupancy.pointInterval(at: date(14, 0))
        XCTAssertEqual(interval?.start, date(13, 30))
        XCTAssertEqual(interval?.end, date(14, 30))
    }

    func testPointCanBeLengthenedAndShortened() {
        XCTAssertEqual(TodoOccupancy.pointInterval(at: date(14, 0), bufferMinutes: 90)?.start, date(12, 30))
        XCTAssertEqual(TodoOccupancy.pointInterval(at: date(14, 0), bufferMinutes: 90)?.end, date(15, 30))
        XCTAssertEqual(TodoOccupancy.pointInterval(at: date(14, 0), bufferMinutes: 15)?.start, date(13, 45))
    }

    func testPointWithZeroBufferOccupiesNothing() {
        XCTAssertNil(TodoOccupancy.pointInterval(at: date(14, 0), bufferMinutes: 0))
    }

    // MARK: - 时间段 / 全天 / 无时间

    func testRangeOccupiesItselfPlusBuffer() {
        let schedule = TodoSchedule(
            mode: .range,
            startAt: date(14, 0),
            endAt: date(15, 0),
            occupancyBufferMinutes: 30
        )
        let interval = TodoOccupancy.interval(for: schedule)
        XCTAssertEqual(interval?.start, date(13, 30))
        XCTAssertEqual(interval?.end, date(15, 30))
    }

    func testRangeWithZeroBufferStillOccupiesItself() {
        let schedule = TodoSchedule(
            mode: .range,
            startAt: date(14, 0),
            endAt: date(15, 0),
            occupancyBufferMinutes: 0
        )
        let interval = TodoOccupancy.interval(for: schedule)
        XCTAssertEqual(interval?.start, date(14, 0))
        XCTAssertEqual(interval?.end, date(15, 0))
    }

    func testAllDayAndUntimedOccupyNothing() {
        let allDay = TodoSchedule(mode: .point, startAt: date(14, 0), endAt: date(14, 0), isAllDay: true)
        XCTAssertNil(TodoOccupancy.interval(for: allDay))
        let untimed = TodoSchedule(mode: .none, startAt: date(14, 0), endAt: date(14, 0))
        XCTAssertNil(TodoOccupancy.interval(for: untimed))
    }

    func testLegacyScheduleStillGetsDefaultOccupancy() {
        // 存量数据 scheduleRaw == nil → legacy 解释，同样享受默认 30 分钟
        let legacy = TodoSchedule.legacy(dueAt: date(14, 0), ruleRaw: nil, customDays: 0)
        let interval = TodoOccupancy.interval(for: legacy)
        XCTAssertEqual(interval?.start, date(13, 30))
        XCTAssertEqual(interval?.end, date(14, 30))
    }

    // MARK: - 落库收敛与往返

    func testNormalizedClampsBufferButKeepsNil() {
        let over = TodoSchedule(mode: .point, endAt: date(14, 0), occupancyBufferMinutes: 9999)
        XCTAssertEqual(over.normalized().occupancyBufferMinutes, TodoOccupancy.maxBufferMinutes)
        let negative = TodoSchedule(mode: .point, endAt: date(14, 0), occupancyBufferMinutes: -30)
        XCTAssertEqual(negative.normalized().occupancyBufferMinutes, 0)
        let unset = TodoSchedule(mode: .point, endAt: date(14, 0))
        XCTAssertNil(unset.normalized().occupancyBufferMinutes, "未设置必须保持 nil，否则与「不占用」再也分不开")
    }

    func testBufferSurvivesJSONRoundTrip() throws {
        let schedule = TodoSchedule(mode: .point, endAt: date(14, 0), occupancyBufferMinutes: 45)
        let raw = try XCTUnwrap(TodoScheduleCodec.encode(schedule))
        let decoded = try XCTUnwrap(TodoScheduleCodec.decode(raw))
        XCTAssertEqual(decoded.occupancyBufferMinutes, 45)
        XCTAssertEqual(decoded.effectiveOccupancyBufferMinutes, 45)
    }

    func testLegacyJSONWithoutBufferDecodesAsNil() throws {
        // 手写一份「升级前」的 JSON：没有 occupancyBufferMinutes 这个键。
        // 必须能解码（缺可选字段不炸），且落到默认 30。
        let raw = """
        {"mode":"point","startAt":0,"endAt":0,"isAllDay":false,\
        "recurrence":{"rule":"不重复","customDays":3,"mode":"afterCompletion","weekdays":[],"monthDays":[]}}
        """
        let decoded = try XCTUnwrap(TodoScheduleCodec.decode(raw))
        XCTAssertNil(decoded.occupancyBufferMinutes)
        XCTAssertEqual(decoded.effectiveOccupancyBufferMinutes, 30)
    }

    func testUnsetBufferIsNotWrittenIntoJSON() throws {
        // 未设置就等于「用默认」，不该往每条待办的 JSON 里塞一个 null / 30
        let raw = try XCTUnwrap(TodoScheduleCodec.encode(TodoSchedule(mode: .point, endAt: date(14, 0))))
        XCTAssertFalse(raw.contains("occupancyBufferMinutes"))
    }

    func testBufferSurvivesRescheduleAndNextOccurrence() {
        let schedule = TodoSchedule(mode: .point, endAt: date(14, 0), occupancyBufferMinutes: 60)
        XCTAssertEqual(schedule.rescheduled(to: date(16, 0)).occupancyBufferMinutes, 60)
        let recurring = TodoSchedule(
            mode: .point,
            startAt: date(14, 0),
            endAt: date(14, 0),
            recurrence: TodoRecurrenceConfig(rule: .daily),
            occupancyBufferMinutes: 60
        )
        let next = TodoScheduleRule.nextSchedule(from: recurring, after: date(14, 0), calendar: calendar)
        XCTAssertEqual(next?.occupancyBufferMinutes, 60, "周期副本必须携带占用缓冲")
    }

    // MARK: - 与日程事实合并

    func testFactoryMergesCalendarAndTodoOccupancy() {
        let fact = HomeScheduleFact.make(
            windowStart: date(9, 0),
            windowEnd: date(18, 0),
            calendarBusy: [HomeBusyInterval(start: date(10, 0), end: date(11, 0))],
            todoSchedules: [TodoSchedule(mode: .point, endAt: date(14, 0))],
            reminders: [date(14, 0)]
        )
        XCTAssertEqual(fact.busy.count, 2)
        XCTAssertTrue(fact.hasOccupancy)
        XCTAssertTrue(fact.busy.contains { $0.start == date(13, 30) && $0.end == date(14, 30) })
    }

    func testOccupancyActuallyReducesFreeTime() {
        // 同一天同一窗口：加了 14:00 的待办后，空闲必须少 60 分钟
        let window = (start: date(9, 0), end: date(18, 0))
        let without = DayScheduleCalculator.make(
            schedule: HomeScheduleFact.make(windowStart: window.start, windowEnd: window.end),
            now: date(9, 0)
        )
        let with = DayScheduleCalculator.make(
            schedule: HomeScheduleFact.make(
                windowStart: window.start,
                windowEnd: window.end,
                todoSchedules: [TodoSchedule(mode: .point, endAt: date(14, 0))]
            ),
            now: date(9, 0)
        )
        XCTAssertEqual(without.freeMinutes - with.freeMinutes, 60)
    }

    func testOccupancyOutsideWindowDoesNotLeakIntoFreeTime() {
        // 窗口外的占用必须被裁剪掉，不能凭空扣掉窗口内的空闲
        let plan = DayScheduleCalculator.make(
            schedule: HomeScheduleFact.make(
                windowStart: date(9, 0),
                windowEnd: date(18, 0),
                todoSchedules: [TodoSchedule(mode: .point, endAt: date(20, 0))]
            ),
            now: date(9, 0)
        )
        XCTAssertEqual(plan.freeMinutes, 9 * 60)
    }

    func testPreviewReflectsOccupancy() {
        // 表单预览直接读区间端点，视图自己格式化时刻；规则不落到文案里
        let schedule = TodoSchedule(mode: .point, endAt: date(14, 0))
        let interval = TodoOccupancy.interval(for: schedule)
        XCTAssertEqual(interval?.start, date(13, 30))
        XCTAssertEqual(interval?.end, date(14, 30))
        let none = TodoSchedule(mode: .point, endAt: date(14, 0), occupancyBufferMinutes: 0)
        XCTAssertNil(TodoOccupancy.interval(for: none))
    }
}
