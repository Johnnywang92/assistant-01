import Foundation

// MARK: - 晚间 15 秒收口卡策略引擎（纯逻辑，可独立单测）

/// 晚间收口卡单次点选选项（严格 ≤ 3 项，一次点击完成）
public enum EveningWrapUpOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case great   // 状态不错
    case steady  // 正常度过
    case tired   // 今天很累

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .great: return "状态不错"
        case .steady: return "正常度过"
        case .tired: return "今天很累"
        }
    }

    public var systemImage: String {
        switch self {
        case .great: return "sun.max.fill"
        case .steady: return "cloud.sun.fill"
        case .tired: return "moon.zzz.fill"
        }
    }

    /// 映射为日唯一情绪微记录分值（1...5）
    public var moodScore: Int {
        switch self {
        case .great: return 5
        case .steady: return 3
        case .tired: return 2
        }
    }

    public var energyScore: Int {
        switch self {
        case .great: return 4
        case .steady: return 3
        case .tired: return 1
        }
    }

    public var stressScore: Int {
        switch self {
        case .great: return 1
        case .steady: return 2
        case .tired: return 4
        }
    }
}

/// 晚间收口卡防打扰与降频状态（持久化到 UserDefaults）
public struct EveningWrapUpState: Codable, Equatable, Sendable {
    public var consecutiveIgnores: Int
    public var lastDismissedDayKey: String?
    public var lastCompletedDayKey: String?

    public init(
        consecutiveIgnores: Int = 0,
        lastDismissedDayKey: String? = nil,
        lastCompletedDayKey: String? = nil
    ) {
        self.consecutiveIgnores = consecutiveIgnores
        self.lastDismissedDayKey = lastDismissedDayKey
        self.lastCompletedDayKey = lastCompletedDayKey
    }
}

/// 晚间收口卡展示与降频规则：
/// - 仅在晚间（默认 ≥ 20:00）且「今日一条记录都没有」时展示，不打扰已记录用户
/// - 连续忽略 ≥ 3 次后自动降频为每 3 天最多展示 1 次
/// - 用户完成一次收口后，连续忽略计数归零
public enum EveningWrapUpEngine {

    public static let eveningStartHour: Int = 20
    public static let ignoreThrottleThreshold: Int = 3
    public static let throttledCooldownDays: Int = 3

    public static func shouldShow(
        isEnabled: Bool,
        todayRecordCount: Int,
        state: EveningWrapUpState,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Bool {
        guard isEnabled else { return false }
        guard todayRecordCount == 0 else { return false }

        let hour = calendar.component(.hour, from: now)
        guard hour >= eveningStartHour else { return false }

        let todayKey = MicroInsightEngine.makeDayKey(now, calendar: calendar)
        if state.lastCompletedDayKey == todayKey || state.lastDismissedDayKey == todayKey {
            return false
        }

        // 连续忽略 ≥ 3 次后降频：距离上次忽略不足 3 天则静默
        if state.consecutiveIgnores >= ignoreThrottleThreshold,
           let lastDismissedKey = state.lastDismissedDayKey,
           let lastDismissedDate = parseDayKey(lastDismissedKey, calendar: calendar) {
            let todayStart = calendar.startOfDay(for: now)
            let days = calendar.dateComponents([.day], from: lastDismissedDate, to: todayStart).day ?? 0
            if days < throttledCooldownDays {
                return false
            }
        }

        return true
    }

    public static func markingDismissed(
        _ state: EveningWrapUpState,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> EveningWrapUpState {
        var next = state
        let todayKey = MicroInsightEngine.makeDayKey(now, calendar: calendar)
        if next.lastDismissedDayKey != todayKey {
            next.consecutiveIgnores += 1
            next.lastDismissedDayKey = todayKey
        }
        return next
    }

    public static func markingCompleted(
        _ state: EveningWrapUpState,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> EveningWrapUpState {
        var next = state
        next.consecutiveIgnores = 0
        next.lastCompletedDayKey = MicroInsightEngine.makeDayKey(now, calendar: calendar)
        return next
    }

    private static func parseDayKey(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
