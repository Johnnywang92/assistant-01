import AssistantCore
import Combine
import Foundation

/// 出差模式全局状态管理器。
///
/// 开启出差模式后：
/// - 一句话极速记账、语音记账、手动记账（含拍发票）及万能框记账均会自动带入当前出差行程标签，
///   并根据配置默认标为「待报销」（单笔也可随时临时取消，转为个人自费）。
/// - 结束后行程自动归档至 `recentTrips`，随时可在「出差报销中心」核对凭证、补拍发票、
///   一键批量核销已报销或导出 CSV / Markdown / 带单据附页 PDF 报销单。
@MainActor
public final class BusinessTripModeManager: ObservableObject {
    public static let shared = BusinessTripModeManager()

    private static let activeTripKey = "business_trip_active_session_v1"
    private static let recentTripsKey = "business_trip_recent_sessions_v1"
    private static let maxRecentCount = 24

    @Published public private(set) var activeTrip: BusinessTripSession?
    @Published public private(set) var recentTrips: [BusinessTripSession] = []

    /// 当前是否处于出差模式。
    public var isActive: Bool {
        activeTrip?.isActive == true
    }

    /// 当前出差行程名称（未开启时返回 nil）。
    public var activeTripName: String? {
        guard let trip = activeTrip, trip.isActive else { return nil }
        let trimmed = trip.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 供记账弹窗/标签选择器展示的历史与当前出差名称（去重保序）。
    public var suggestedTripTags: [String] {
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

    /// 开启一次新的出差行程。若此前已有进行中的行程，先自动归档。
    public func startTrip(
        name: String,
        destination: String = "",
        currencyCode: String = "CNY",
        autoMarkReimbursable: Bool = true
    ) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? defaultTripName(destination: destination) : cleanName
        let cleanDestination = destination.trimmingCharacters(in: .whitespacesAndNewlines)

        if LeisureTripModeManager.shared.isActive {
            LeisureTripModeManager.shared.endActiveTrip()
        }

        if let existing = activeTrip, existing.isActive {
            archiveTrip(existing, endedAt: .now)
        }

        let session = BusinessTripSession(
            name: finalName,
            destination: cleanDestination,
            startDate: .now,
            endDate: nil,
            defaultCurrencyCode: currencyCode,
            autoMarkReimbursable: autoMarkReimbursable,
            isActive: true
        )
        activeTrip = session

        // 若出差行程指定了外币，自动同步记账默认币种，省去重复切换
        if let currency = ExpenseCurrency(rawValue: currencyCode) {
            UserDefaults.standard.set(currency.rawValue, forKey: ExpenseCurrency.preferredCurrencyKey)
        }

        persist()
    }

    /// 更新当前进行中的出差配置。
    public func updateActiveTrip(
        name: String,
        destination: String,
        currencyCode: String,
        autoMarkReimbursable: Bool
    ) {
        guard var current = activeTrip, current.isActive else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty {
            current.name = cleanName
        }
        current.destination = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        current.defaultCurrencyCode = currencyCode
        current.autoMarkReimbursable = autoMarkReimbursable
        activeTrip = current

        if let currency = ExpenseCurrency(rawValue: currencyCode) {
            UserDefaults.standard.set(currency.rawValue, forKey: ExpenseCurrency.preferredCurrencyKey)
        }

        persist()
    }

    /// 结束当前出差并归档到历史行程列表（账单数据保留，可继续补票和导出报销单）。
    public func endActiveTrip() {
        guard let current = activeTrip else { return }
        archiveTrip(current, endedAt: .now)
        activeTrip = nil
        persist()
    }

    /// 从历史列表重新激活某次出差（例如中途补记账）。
    public func resumeTrip(_ trip: BusinessTripSession) {
        if LeisureTripModeManager.shared.isActive {
            LeisureTripModeManager.shared.endActiveTrip()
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

    /// 从历史列表移除一条已归档行程记录（不删除对应账单）。
    public func removeHistoryTrip(id: UUID) {
        recentTrips.removeAll { $0.id == id }
        persist()
    }

    // MARK: - 记账默认属性推导

    /// 为新建账单计算默认的「待报销」与「项目/出差标签」。
    /// - Parameters:
    ///   - isIncome: 是否为收入（收入不走报销垫付）
    ///   - forceDisableAutoTag: 用户在速记栏手动点「本次自费」时传 true
    ///   - explicitPending: 调用方显式指定的待结算状态（如 Omnibox 参数）
    ///   - explicitTag: 调用方显式指定的标签（如 `#项目A`）
    public func defaultsForNewExpense(
        isIncome: Bool,
        forceDisableAutoTag: Bool = false,
        explicitPending: Bool = false,
        explicitTag: String? = nil
    ) -> (isPending: Bool, projectTag: String?) {
        let trimmedExplicit = explicitTag?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedExplicit = (trimmedExplicit?.isEmpty == false) ? trimmedExplicit : nil

        guard !isIncome, !forceDisableAutoTag, let trip = activeTrip, trip.isActive else {
            return (explicitPending, normalizedExplicit)
        }

        let tag = normalizedExplicit ?? activeTripName
        let pending = explicitPending || trip.autoMarkReimbursable
        return (pending, tag)
    }

    // MARK: - 内部持久化

    private func defaultTripName(destination: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月"
        let monthPrefix = formatter.string(from: .now)
        let cleanDest = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanDest.isEmpty ? "\(monthPrefix)出差" : "\(cleanDest)出差"
    }

    private func archiveTrip(_ session: BusinessTripSession, endedAt: Date) {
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
           let decoded = try? decoder.decode(BusinessTripSession.self, from: data),
           decoded.isActive {
            activeTrip = decoded
        } else {
            activeTrip = nil
        }

        if let data = defaults.data(forKey: Self.recentTripsKey),
           let decoded = try? decoder.decode([BusinessTripSession].self, from: data) {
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
