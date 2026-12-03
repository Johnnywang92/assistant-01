import AssistantCore
import Foundation

/// 记忆与留存核心指标的端侧本地统计服务（严格离线，不上传任何数据）。
///
/// 覆盖修订版方案的全部 5 类核心指标：
/// 1. 次日 / 7 日留存（基于首次活跃日与活跃日集合）
/// 2. 周均记录次数、周记录天数
/// 3. 漏记后 24 小时内补录率（第 3 周收口卡接入）
/// 4. MemoryFact 确认率 / 删除率（第 5 周记忆层接入）
/// 5. 微洞察展示 / 点击 / 关闭比
@MainActor
public final class RetentionMetricsService: ObservableObject {
    public static let shared = RetentionMetricsService()

    public struct Store: Codable, Equatable, Sendable {
        public var firstActiveDayKey: String?
        /// 最近 90 天内活跃日期键集合（yyyy-MM-dd）
        public var activeDayKeys: [String] = []
        /// 每日有效记录数（yyyy-MM-dd → 次数）
        public var dailyRecordCounts: [String: Int] = [:]

        // 微洞察指标
        public var microInsightShownCount: Int = 0
        public var microInsightClickCount: Int = 0
        public var microInsightDismissCount: Int = 0

        // 收口卡补录指标（预留第 3 周）
        public var wrapUpOfferedCount: Int = 0
        public var wrapUpRecoveredCount: Int = 0

        // MemoryFact 质量指标（预留第 5 周）
        public var memoryFactConfirmedCount: Int = 0
        public var memoryFactDeletedCount: Int = 0

        public init() {}
    }

    public struct Summary: Equatable, Sendable {
        public let day1Retained: Bool
        public let day7Retained: Bool
        public let weeklyRecordCount: Int
        public let weeklyActiveRecordDays: Int
        public let microInsightShown: Int
        public let microInsightClicks: Int
        public let microInsightDismisses: Int
        public let microInsightClickToDismissRatio: Double?
        public let wrapUpRecoveryRate: Double?
        public let memoryFactConfirmRate: Double?
        public let memoryFactDeleteRate: Double?
    }

    private static let storageKey = "retention_metrics_store_v1"
    private let defaults: UserDefaults

    @Published public private(set) var store: Store

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(Store.self, from: data) {
            self.store = decoded
        } else {
            self.store = Store()
        }
    }

    // MARK: - 事件记录

    /// 记录用户当日活跃（App 进入前台或产生有效操作时调用）
    public func recordActiveDay(now: Date = .now, calendar: Calendar = .current) {
        let key = MicroInsightEngine.makeDayKey(now, calendar: calendar)
        if store.firstActiveDayKey == nil {
            store.firstActiveDayKey = key
        }
        if !store.activeDayKeys.contains(key) {
            store.activeDayKeys.append(key)
            pruneOldKeys(now: now, calendar: calendar)
        }
        persist()
    }

    /// 记录一次有效数据录入（记账 / 饮食 / 待办 / 备忘等）
    public func recordEntry(count: Int = 1, now: Date = .now, calendar: Calendar = .current) {
        guard count > 0 else { return }
        let key = MicroInsightEngine.makeDayKey(now, calendar: calendar)
        if store.firstActiveDayKey == nil {
            store.firstActiveDayKey = key
        }
        if !store.activeDayKeys.contains(key) {
            store.activeDayKeys.append(key)
        }
        store.dailyRecordCounts[key, default: 0] += count
        pruneOldKeys(now: now, calendar: calendar)
        persist()
    }

    public func recordMicroInsightShown() {
        store.microInsightShownCount += 1
        persist()
    }

    public func recordMicroInsightClicked() {
        store.microInsightClickCount += 1
        persist()
    }

    public func recordMicroInsightDismissed() {
        store.microInsightDismissCount += 1
        persist()
    }

    public func recordWrapUpOffered() {
        store.wrapUpOfferedCount += 1
        persist()
    }

    public func recordWrapUpRecovered() {
        store.wrapUpRecoveredCount += 1
        persist()
    }

    public func recordMemoryFactConfirmed() {
        store.memoryFactConfirmedCount += 1
        persist()
    }

    public func recordMemoryFactDeleted() {
        store.memoryFactDeletedCount += 1
        persist()
    }

    // MARK: - 指标汇总

    public func summary(now: Date = .now, calendar: Calendar = .current) -> Summary {
        let activeSet = Set(store.activeDayKeys)
        let (d1, d7) = computeRetention(activeSet: activeSet, calendar: calendar)

        var weeklyRecords = 0
        var weeklyDays = 0
        for offset in 0..<7 {
            if let day = calendar.date(byAdding: .day, value: -offset, to: now) {
                let key = MicroInsightEngine.makeDayKey(day, calendar: calendar)
                let cnt = store.dailyRecordCounts[key] ?? 0
                if cnt > 0 {
                    weeklyRecords += cnt
                    weeklyDays += 1
                }
            }
        }

        let clickToDismiss: Double? = {
            if store.microInsightDismissCount > 0 {
                return Double(store.microInsightClickCount) / Double(store.microInsightDismissCount)
            }
            return store.microInsightClickCount > 0 ? Double(store.microInsightClickCount) : nil
        }()

        let wrapUpRate: Double? = store.wrapUpOfferedCount > 0
            ? Double(store.wrapUpRecoveredCount) / Double(store.wrapUpOfferedCount)
            : nil

        let totalFactDecisions = store.memoryFactConfirmedCount + store.memoryFactDeletedCount
        let confirmRate: Double? = totalFactDecisions > 0
            ? Double(store.memoryFactConfirmedCount) / Double(totalFactDecisions)
            : nil
        let deleteRate: Double? = totalFactDecisions > 0
            ? Double(store.memoryFactDeletedCount) / Double(totalFactDecisions)
            : nil

        return Summary(
            day1Retained: d1,
            day7Retained: d7,
            weeklyRecordCount: weeklyRecords,
            weeklyActiveRecordDays: weeklyDays,
            microInsightShown: store.microInsightShownCount,
            microInsightClicks: store.microInsightClickCount,
            microInsightDismisses: store.microInsightDismissCount,
            microInsightClickToDismissRatio: clickToDismiss,
            wrapUpRecoveryRate: wrapUpRate,
            memoryFactConfirmRate: confirmRate,
            memoryFactDeleteRate: deleteRate
        )
    }

    // MARK: - 私有辅助

    private func computeRetention(activeSet: Set<String>, calendar: Calendar) -> (Bool, Bool) {
        guard let firstKey = store.firstActiveDayKey,
              let firstDate = parseDayKey(firstKey, calendar: calendar) else {
            return (false, false)
        }
        let d1Key = calendar.date(byAdding: .day, value: 1, to: firstDate)
            .map { MicroInsightEngine.makeDayKey($0, calendar: calendar) }
        let d7Key = calendar.date(byAdding: .day, value: 7, to: firstDate)
            .map { MicroInsightEngine.makeDayKey($0, calendar: calendar) }
        return (
            d1Key.map { activeSet.contains($0) } ?? false,
            d7Key.map { activeSet.contains($0) } ?? false
        )
    }

    private func parseDayKey(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private func pruneOldKeys(now: Date, calendar: Calendar) {
        guard let cutoffDate = calendar.date(byAdding: .day, value: -90, to: now) else { return }
        let cutoffKey = MicroInsightEngine.makeDayKey(cutoffDate, calendar: calendar)
        store.activeDayKeys = Array(Set(store.activeDayKeys.filter { $0 >= cutoffKey })).sorted()
        store.dailyRecordCounts = store.dailyRecordCounts.filter { $0.key >= cutoffKey }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(store) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
