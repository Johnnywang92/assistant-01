import Foundation

// MARK: - 睡眠夜样本与「夜」时间轴（纯规则，不碰 HealthKit / SwiftData）

/// 「夜」的归属：以 12:00 为界——`nightKey` 当日 12:00 → 次日 12:00。
/// 例：10-28 23:30 入睡、10-29 07:00 醒来，同属 `nightKey = 10-28` 这一夜。
/// 凌晨重算只覆盖本夜，identifier 归属才有唯一答案。
///
/// 时刻的内部表示 `offset` = 距该夜 12:00 的**墙上时钟**分钟数，范围 `[0, 1440)`：
/// `23:45 → 705`、`00:00 → 720`、`00:30 → 750`。
/// 跨 0 点的样本取中位数不会翻转到中午（23:50 与 00:10 的中位是 00:00，不是 12:00）。
///
/// offset ↔ Date 一律走**日历分量换算**（见 `date(nightKey:offset:)`），
/// 绝不用「12:00 + offset×60 秒」——后者在 DST 切换日或跨时区时会偏一小时。
public struct SleepNightSample: Equatable, Sendable {
    /// 夜归属日（该日 00:00，经日历归一）
    public let nightKey: Date
    /// 入睡时刻 offset：当夜**最长连续睡眠段**的 start。
    /// 傍晚沙发小睡、夜醒后的新片段都不会污染锚点。
    public let onsetOffset: Int
    /// 当夜**总** asleep 分钟（多源合并重叠区间后求和，沿用 `sleepHours` 口径，不含 `inBed`）。
    /// 睡眠债只用这个字段——用最长段时长会把夜醒多的人系统性判成欠债。
    public let asleepMinutes: Int

    public init(nightKey: Date, onsetOffset: Int, asleepMinutes: Int) {
        self.nightKey = nightKey
        self.onsetOffset = onsetOffset
        self.asleepMinutes = asleepMinutes
    }
}

/// 睡眠夜的归一化与时间轴换算纯规则。
public enum SleepNightNormalizer {

    /// 夜醒桥接窗口：睡眠阶段之间不超过这个时长的空档视为同一夜的连续睡眠。
    ///
    /// HealthKit 的分期数据里，Core/Deep/REM 之间夹着 `awake` 样本；归一化时
    /// `awake` 被过滤掉，就留下 5–30 分钟的空档。若按「严格相邻」合并，整夜会被
    /// 切碎，**最长的一段往往是后半夜的 REM**，onset 就被误记成 01:30–02:30，
    /// 进而把就寝建议整体带晚（2026-12-04 用户反馈「我很少这么晚睡」）。
    /// 傍晚小睡与主睡眠之间通常隔数小时，不会被桥接，仍不会污染锚点。
    public static let nightWakeBridgeMinutes = 30

    /// 主睡眠最短时长：不足此时长的组视为小睡，不参与 onset 判定。
    /// 这样「傍晚沙发小睡 30 分钟 + 23:30 主睡眠」仍取 23:30，
    /// 而「23:00 主睡眠 + 长时间夜醒 + 后半夜再入睡」仍取 23:00。
    public static let minMainSleepMinutes = 90

    // MARK: 时间轴

    /// 任意时刻 → 所属夜的 nightKey（当日 12:00 前归昨日，含 12:00 整归今日）。
    public static func nightKey(for date: Date, calendar: Calendar) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: dayStart) else {
            return dayStart
        }
        if date < noon,
           let yesterday = calendar.date(byAdding: .day, value: -1, to: dayStart) {
            return yesterday
        }
        return dayStart
    }

    /// 用于排期「即将到来的就寝提醒」的目标夜归属：
    /// - 若当前处于清晨或白天（05:00 以后的任意时刻），目标夜均为当日（today）的夜晚；
    /// - 若当前处于深夜/凌晨（00:00 ~ 04:59）：
    ///   若在凌晨 3 点前，仍属于当夜（昨日夜，提醒就寝）；
    ///   若在凌晨 3 点及以后，当夜作息已彻底结束，顺延为今日（today）夜晚。
    public static func upcomingNightKey(for date: Date, calendar: Calendar) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        let hour = calendar.component(.hour, from: date)
        if hour >= 5 {
            return dayStart
        }
        if hour < 3, let yesterday = calendar.date(byAdding: .day, value: -1, to: dayStart) {
            return yesterday
        }
        return dayStart
    }

    /// 时刻 → 夜内 offset（距该夜 12:00 的墙上时钟分钟数，`[0, 1440)`）。
    /// 日期不属于该夜窗口时返回 nil。
    public static func offset(of date: Date, nightKey: Date, calendar: Calendar) -> Int? {
        let key = self.nightKey(for: date, calendar: calendar)
        guard key == calendar.startOfDay(for: nightKey) else { return nil }
        let wall = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        let dayShift = calendar.isDate(date, inSameDayAs: key) ? 0 : 1
        let value = dayShift * 1440 + wall - 720
        return (0..<1440).contains(value) ? value : nil
    }

    /// 夜内 offset → 墙上时钟 (hour, minute)。
    public static func wallClock(of offset: Int) -> (hour: Int, minute: Int) {
        let wall = (720 + offset) % 1440
        return (wall / 60, wall % 60)
    }

    /// offset → Date。经日历分量换算（nightKey 当日/次日 + hour/minute），DST 安全。
    public static func date(nightKey: Date, offset: Int, calendar: Calendar) -> Date? {
        guard (0..<1440).contains(offset) else { return nil }
        let dayShift = offset >= 720 ? 1 : 0
        let (hour, minute) = wallClock(of: offset)
        guard let base = calendar.date(byAdding: .day, value: dayShift, to: calendar.startOfDay(for: nightKey)) else {
            return nil
        }
        var comps = calendar.dateComponents([.year, .month, .day], from: base)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return calendar.date(from: comps)
    }

    /// "HH:mm" → offset（距当日 12:00 的分钟数）。供「期望就寝时间」等设置项持久化互转。
    /// 约定：HH:mm ≥ 12:00 视为当夜（23:00 → 660），HH:mm < 12:00 视为次日凌晨（00:30 → 750）。
    public static func offset(hourMinute: String) -> Int? {
        let parts = hourMinute.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        let wall = parts[0] * 60 + parts[1]
        return wall >= 720 ? wall - 720 : wall + 720
    }

    /// offset → "HH:mm"（设置项展示用）。
    public static func hourMinute(offset: Int) -> String {
        let (h, m) = wallClock(of: offset)
        return String(format: "%02d:%02d", h, m)
    }

    // MARK: 样本归一化

    /// 把一夜的原始 asleep 区间（可多来源、可重叠、可碎片）归一成 `SleepNightSample`。
    /// - 区间先裁剪到夜窗口（当日 12:00 → 次日 12:00），再合并重叠/相邻区间（多源去重）；
    /// - `asleepMinutes` = 合并后总时长（物理经过时间，沿用 `sleepHours` 口径）；
    /// - `onsetOffset` = **最长睡眠组**的 start。一个「组」= 若干合并段，段间空档
    ///   ≤ `nightWakeBridgeMinutes` 视为同一次睡眠（夜醒），因此 onset 是真正躺下
    ///   的时刻，而不是被夜醒切碎后「最长那一段」（后半夜 REM）的起点；
    /// - 窗口内没有任何 asleep 区间 → nil（该夜无数据，不是 0 分钟）。
    public static func sample(
        nightKey: Date,
        segments: [(start: Date, end: Date)],
        calendar: Calendar
    ) -> SleepNightSample? {
        guard let windowStart = date(nightKey: nightKey, offset: 0, calendar: calendar),
              let lastMinute = date(nightKey: nightKey, offset: 1439, calendar: calendar),
              let windowEndExclusive = calendar.date(byAdding: .minute, value: 1, to: lastMinute) else {
            return nil
        }

        // 1. 裁剪到夜窗口
        var clipped: [(start: Date, end: Date)] = []
        for seg in segments {
            let start = max(seg.start, windowStart)
            let end = min(seg.end, windowEndExclusive)
            if end > start {
                clipped.append((start, end))
            }
        }
        guard !clipped.isEmpty else { return nil }

        // 2. 按 start 排序并合并重叠/相邻区间（多数据源重叠只算一次）
        clipped.sort { $0.start < $1.start }
        var merged: [(start: Date, end: Date)] = []
        for seg in clipped {
            if var last = merged.last, seg.start <= last.end {
                last.end = max(last.end, seg.end)
                merged[merged.count - 1] = last
            } else {
                merged.append(seg)
            }
        }

        // 3. 总时长：物理经过时间，**不含夜醒空档**（睡眠债口径不受桥接影响）
        let totalMinutes = Int(merged.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) } / 60.0)
        guard totalMinutes > 0 else { return nil }

        // 4. 夜醒桥接：段间空档 ≤ nightWakeBridgeMinutes 视为同一次睡眠。
        //    关键：onset 取**最长组的最早 start**，不是最长单段的 start——
        //    否则被 awake 切碎的整夜会挑出后半夜 REM，把就寝建议整体带晚。
        let bridge = TimeInterval(Self.nightWakeBridgeMinutes * 60)
        var groups: [(start: Date, end: Date, asleep: TimeInterval)] = []
        for seg in merged {
            if let last = groups.last,
               seg.start.timeIntervalSince(last.end) <= bridge {
                groups[groups.count - 1].end = seg.end
                groups[groups.count - 1].asleep += seg.end.timeIntervalSince(seg.start)
            } else {
                groups.append((seg.start, seg.end, seg.end.timeIntervalSince(seg.start)))
            }
        }
        // 主睡眠候选取「够长」的组，onset 取其中**最早**的 start。
        // 只取最长组仍会在「长时间夜醒把整夜切成两段」时误取后半夜。
        let mainGroups = groups.filter { $0.asleep >= TimeInterval(Self.minMainSleepMinutes * 60) }
        let candidates = mainGroups.isEmpty ? groups : mainGroups
        guard let first = candidates.min(by: { $0.start < $1.start }),
              let onset = offset(of: first.start, nightKey: nightKey, calendar: calendar) else {
            return nil
        }
        return SleepNightSample(nightKey: calendar.startOfDay(for: nightKey), onsetOffset: onset, asleepMinutes: totalMinutes)
    }
}
