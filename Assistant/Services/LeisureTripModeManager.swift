import AssistantCore
import Combine
import Foundation

/// 出游模式全局状态管理器。
///
/// 开启出游模式后：
/// - 可一键开启「不卡日常预算」：出游支出自动归集到本次旅行并跳过日常「今日安心花 / 月预算 / 超支告警」，
///   旅途中放心玩、不被红字和超支推送打扰。
/// - 可选填独立的旅行参考预算与默认币种（出国游自动切换外币换算）。
/// - 结束后行程自动归档至 `recentTrips`，随时可在出游账本回顾本次旅行总花费与分类占比。
@MainActor
public final class LeisureTripModeManager: ObservableObject {
    public static let shared = LeisureTripModeManager()

    private static let activeTripKey = "leisure_trip_active_session_v1"
    private static let recentTripsKey = "leisure_trip_recent_sessions_v1"
    private static let maxRecentCount = 24

    @Published public private(set) var activeTrip: LeisureTripSession?
    @Published public private(set) var recentTrips: [LeisureTripSession] = []

    /// 当前是否处于出游模式。
    public var isActive: Bool {
        activeTrip?.isActive == true
    }

    /// 当前是否开启了「出游不卡日常预算」。
    public var isBudgetRelaxed: Bool {
        activeTrip?.isActive == true && activeTrip?.relaxDailyBudget == true
    }

    /// 当前出游行程名称（未开启时返回 nil）。
    public var activeTripName: String? {
        guard let trip = activeTrip, trip.isActive else { return nil }
        let trimmed = trip.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 历史与当前出游行程名称集合（用于过滤出游账本与快速选标签）。
    public var knownTripTags: [String] {
        var result: [String] = []
        var seen: Set<String> = []
        if let active = activeTripName {
            result.append(active)
            seen.insert(active)
        }
        for trip in recentTrips {
            let trimmed = trip.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private let defaults: UserDefaults

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadFromStorage()
    }

    // MARK: - 生命周期操作

    /// 开启一次新的出游行程（若出差模式正在运行则自动归档结束，避免一笔账身份冲突）。
    public func startTrip(
        name: String,
        destination: String = "",
        currencyCode: String = "CNY",
        relaxDailyBudget: Bool = true,
        tripBudgetCNY: Double? = nil
    ) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? defaultTripName(destination: destination) : cleanName
        let cleanDestination = destination.trimmingCharacters(in: .whitespacesAndNewlines)

        // 与出差模式互斥：进入出游模式时自动结束进行中的出差模式
        if BusinessTripModeManager.shared.isActive {
            BusinessTripModeManager.shared.endActiveTrip()
        }

        if let existing = activeTrip, existing.isActive {
            archiveTrip(existing, endedAt: .now)
        }

        let session = LeisureTripSession(
            name: finalName,
            destination: cleanDestination,
            startDate: .now,
            endDate: nil,
            defaultCurrencyCode: currencyCode,
            relaxDailyBudget: relaxDailyBudget,
            tripBudgetCNY: tripBudgetCNY,
            isActive: true
        )
        activeTrip = session

        if let currency = ExpenseCurrency(rawValue: currencyCode) {
            UserDefaults.standard.set(currency.rawValue, forKey: ExpenseCurrency.preferredCurrencyKey)
        }

        persist()
    }

    /// 更新当前出游设置。
    public func updateActiveTrip(
        name: String,
        destination: String,
        currencyCode: String,
        relaxDailyBudget: Bool,
        tripBudgetCNY: Double?
    ) {
        guard var current = activeTrip, current.isActive else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty {
            current.name = cleanName
        }
        current.destination = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        current.defaultCurrencyCode = currencyCode
        current.relaxDailyBudget = relaxDailyBudget
        current.tripBudgetCNY = (tripBudgetCNY ?? 0) > 0 ? tripBudgetCNY : nil
        activeTrip = current

        if let currency = ExpenseCurrency(rawValue: currencyCode) {
            UserDefaults.standard.set(currency.rawValue, forKey: ExpenseCurrency.preferredCurrencyKey)
        }

        persist()
    }

    /// 实时一键切换「不卡日常预算」开关。
    public func setBudgetRelaxed(_ relaxed: Bool) {
        guard var current = activeTrip, current.isActive else { return }
        current.relaxDailyBudget = relaxed
        activeTrip = current
        persist()
    }

    /// 结束当前出游并归档（账单完整保留，日常预算告警自动恢复正常）。
    public func endActiveTrip() {
        guard let current = activeTrip else { return }
        archiveTrip(current, endedAt: .now)
        activeTrip = nil
        persist()
    }

    /// 重新激活历史出游行程。
    public func resumeTrip(_ trip: LeisureTripSession) {
        if BusinessTripModeManager.shared.isActive {
            BusinessTripModeManager.shared.endActiveTrip()
        }
        if let existing = activeTrip, existing.isActive, existing.id != trip.id {
            archiveTrip(existing, endedAt: .now)
        }
        recentTrips.removeAll { $0.id == trip.id }
        var reactivated = trip
        reactivated.isActive = true
        reactivated.endDate = nil
        activeTrip = reactivated
        persist()
    }

    /// 从历史列表移除一条已归档出游行程记录（不删除对应账单）。
    public func removeHistoryTrip(id: UUID) {
        recentTrips.removeAll { $0.id == id }
        persist()
    }

    /// 根据行程名称查找对应的行程会话（用于读取开始日期、结束日期和旅行参考预算）。
    public func session(named tag: String) -> LeisureTripSession? {
        if let activeTrip, activeTrip.name == tag {
            return activeTrip
        }
        return recentTrips.first { $0.name == tag }
    }

    // MARK: - 记账默认属性推导

    /// 为新建账单计算默认的「不卡日常预算」与「行程标签」。
    public func defaultsForNewExpense(
        isIncome: Bool,
        forceDisableAutoTag: Bool = false,
        explicitExcludesFromBudget: Bool = false,
        explicitTag: String? = nil
    ) -> (excludesFromBudget: Bool, projectTag: String?) {
        let trimmedExplicit = explicitTag?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedExplicit = (trimmedExplicit?.isEmpty == false) ? trimmedExplicit : nil

        guard !isIncome, !forceDisableAutoTag, let trip = activeTrip, trip.isActive else {
            return (explicitExcludesFromBudget, normalizedExplicit)
        }

        let tag = normalizedExplicit ?? activeTripName
        let relaxed = explicitExcludesFromBudget || trip.relaxDailyBudget
        return (relaxed, tag)
    }

    // MARK: - 内部持久化

    private func defaultTripName(destination: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月"
        let monthPrefix = formatter.string(from: .now)
        let cleanDest = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanDest.isEmpty ? "\(monthPrefix)出游" : "\(cleanDest)之旅"
    }

    private func archiveTrip(_ session: LeisureTripSession, endedAt: Date) {
        var archived = session
        archived.isActive = false
        archived.endDate = endedAt
        recentTrips.removeAll { $0.id == archived.id }
        recentTrips.insert(archived, at: 0)
        if recentTrips.count > Self.maxRecentCount {
            recentTrips = Array(recentTrips.prefix(Self.maxRecentCount))
        }
    }

    private func loadFromStorage() {
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: Self.activeTripKey),
           let decoded = try? decoder.decode(LeisureTripSession.self, from: data),
           decoded.isActive {
            activeTrip = decoded
        } else {
            activeTrip = nil
        }

        if let data = defaults.data(forKey: Self.recentTripsKey),
           let decoded = try? decoder.decode([LeisureTripSession].self, from: data) {
            recentTrips = decoded
        } else {
            recentTrips = []
        }
    }

    private func persist() {
        let encoder = JSONEncoder()
        if let activeTrip, let data = try? encoder.encode(activeTrip) {
            defaults.set(data, forKey: Self.activeTripKey)
        } else {
            defaults.removeObject(forKey: Self.activeTripKey)
        }

        if let data = try? encoder.encode(recentTrips) {
            defaults.set(data, forKey: Self.recentTripsKey)
        }
    }
}
