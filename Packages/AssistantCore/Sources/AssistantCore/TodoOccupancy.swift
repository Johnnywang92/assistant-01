import Foundation

// MARK: - 待办在当日节奏 / 时间轴里的时间占用
//
// 历史上定时待办只作为「提醒时间点」进入时间带（`HomeScheduleFact.reminders`），
// 完全不占时间：于是「今天 14:00 有个会」在首页节奏里是一个几乎看不见的窄点，
// 空闲时长也照旧把 14:00 前后算成空闲——用户按自己的日程根本排不进新事。
//
// 现在的口径：**一条有时间的事项默认占用它前后各 30 分钟**（准备 + 收尾），
// 用户可以逐条拉长、缩短，或设成 0（完全不占时间）。
//
// 红线：
// - 规则只在这里，App 层不得自己拼 `addingTimeInterval(-1800)`；
// - 三处日程组装（首页 / 小组件 / 今日时间轴）必须共用同一份区间，
//   否则首页说剩 4h、时间轴说 3h30m 这种静默偏差会立刻回来；
// - 「全天」「不设时间」不占时间，与系统日历全天日程口径一致。

public enum TodoOccupancy {

    /// 未设置时的默认缓冲：前后各 30 分钟。
    public static let defaultBufferMinutes = 30

    /// 上限。前后各 4 小时足以覆盖「长途出行 / 大型活动」，
    /// 再大就会把整个窗口吞掉、让空闲时长失去意义。
    public static let maxBufferMinutes = 240

    /// 表单步进粒度。
    public static let stepMinutes = 15

    /// 把任意输入收敛到合法域。`nil` 走默认值——注意 0 是**用户显式选择**的
    /// 「不占用」，必须原样保留，不能被默认值顶掉。
    public static func bufferMinutes(_ raw: Int?) -> Int {
        let value = raw ?? defaultBufferMinutes
        return min(max(value, 0), maxBufferMinutes)
    }

    /// 时间点形态：`point` 前后各 `buffer` 分钟。buffer = 0 时不产生占用（返回 nil）。
    public static func pointInterval(at point: Date, bufferMinutes raw: Int? = nil) -> HomeBusyInterval? {
        let buffer = bufferMinutes(raw)
        guard buffer > 0 else { return nil }
        let delta = TimeInterval(buffer) * 60
        return HomeBusyInterval(start: point.addingTimeInterval(-delta), end: point.addingTimeInterval(delta))
    }

    /// 时间段形态：事项自身时长 + 前后各 `buffer` 分钟。
    /// buffer = 0 时仍占自身那一段（用户已经显式给了起止时间）。
    public static func rangeInterval(
        start: Date,
        end: Date,
        bufferMinutes raw: Int? = nil
    ) -> HomeBusyInterval? {
        guard end > start else { return pointInterval(at: end, bufferMinutes: raw) }
        let delta = TimeInterval(bufferMinutes(raw)) * 60
        return HomeBusyInterval(
            start: start.addingTimeInterval(-delta),
            end: end.addingTimeInterval(delta)
        )
    }

    /// 一条日程的占用区间。nil = 不占时间（不设时间 / 全天 / 缓冲为 0 的时间点）。
    public static func interval(for schedule: TodoSchedule) -> HomeBusyInterval? {
        guard schedule.mode != .none, !schedule.isAllDay else { return nil }
        switch schedule.mode {
        case .none:
            return nil
        case .point:
            return pointInterval(at: schedule.endAt, bufferMinutes: schedule.occupancyBufferMinutes)
        case .range:
            return rangeInterval(
                start: schedule.startAt,
                end: schedule.endAt,
                bufferMinutes: schedule.occupancyBufferMinutes
            )
        }
    }

    public static func intervals(for schedules: [TodoSchedule]) -> [HomeBusyInterval] {
        schedules.compactMap { interval(for: $0) }
    }
}

extension HomeScheduleFact {

    /// 组装当日窗口事实的**唯一入口**：系统日历占用 + 待办占用合并。
    ///
    /// 三处调用点（首页 `homeSchedule`、小组件 `homeScheduleFact`、时间轴 `buildFreeSlots`）
    /// 一律走这里，避免某处忘了把待办占用并进 `busy` 而各自谎报空闲时长。
    public static func make(
        windowStart: Date,
        windowEnd: Date,
        calendarBusy: [HomeBusyInterval] = [],
        todoSchedules: [TodoSchedule] = [],
        reminders: [Date] = [],
        calendarReadable: Bool = true
    ) -> HomeScheduleFact {
        HomeScheduleFact(
            windowStart: windowStart,
            windowEnd: windowEnd,
            busy: calendarBusy + TodoOccupancy.intervals(for: todoSchedules),
            reminders: reminders,
            calendarReadable: calendarReadable
        )
    }
}
