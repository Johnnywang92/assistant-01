import Foundation

// MARK: - 出游模式会话模型

/// 一次出游/度假行程会话（支持开启「不卡日常预算」，并可选独立旅行预算与专属币种）。
public struct LeisureTripSession: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var destination: String
    public var startDate: Date
    public var endDate: Date?
    public var defaultCurrencyCode: String
    /// 核心开关：开启后本次出游支出不占用日常「今日安心花 / 月预算」，且静默日常预算超支告警。
    public var relaxDailyBudget: Bool
    /// 可选的本次出游专属参考预算（CNY）；nil 或 <= 0 表示完全不设限、放心玩。
    public var tripBudgetCNY: Double?
    public var isActive: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        destination: String = "",
        startDate: Date = .now,
        endDate: Date? = nil,
        defaultCurrencyCode: String = "CNY",
        relaxDailyBudget: Bool = true,
        tripBudgetCNY: Double? = nil,
        isActive: Bool = true
    ) {
        self.id = id
        self.name = name
        self.destination = destination
        self.startDate = startDate
        self.endDate = endDate
        self.defaultCurrencyCode = defaultCurrencyCode
        self.relaxDailyBudget = relaxDailyBudget
        self.tripBudgetCNY = (tripBudgetCNY ?? 0) > 0 ? tripBudgetCNY : nil
        self.isActive = isActive
    }
}

// MARK: - 出游账单快照与汇总

public struct LeisureTripExpenseSnapshot: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var title: String
    public var categoryName: String
    public var amountCNY: Double
    public var excludesFromBudget: Bool

    public init(
        id: UUID = UUID(),
        date: Date,
        title: String,
        categoryName: String,
        amountCNY: Double,
        excludesFromBudget: Bool
    ) {
        self.id = id
        self.date = date
        self.title = title
        self.categoryName = categoryName
        self.amountCNY = amountCNY
        self.excludesFromBudget = excludesFromBudget
    }
}

public struct LeisureTripCategorySubtotal: Identifiable, Equatable, Sendable {
    public var id: String { categoryName }
    public var categoryName: String
    public var amount: Double
    public var count: Int
    public var ratio: Double

    public init(categoryName: String, amount: Double, count: Int, ratio: Double) {
        self.categoryName = categoryName
        self.amount = amount
        self.count = count
        self.ratio = ratio
    }
}

public struct LeisureTripSummary: Equatable, Sendable {
    public var tripName: String
    public var totalAmount: Double
    public var relaxedAmount: Double
    public var itemCount: Int
    public var dayCount: Int
    public var dailyAverage: Double
    public var tripBudgetCNY: Double?
    public var budgetRemaining: Double?
    public var budgetUsedRatio: Double?
    public var categoryBreakdown: [LeisureTripCategorySubtotal]
}

public enum LeisureTripAnalytics {

    /// 单次 O(N) 归集出游消费汇总（含日均花费、旅行专属预算进度、分类占比）。
    public static func summarize(
        items: [LeisureTripExpenseSnapshot],
        tripName: String,
        tripStartDate: Date? = nil,
        tripEndDate: Date? = nil,
        tripBudgetCNY: Double? = nil,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> LeisureTripSummary {
        var total = 0.0
        var relaxed = 0.0
        var earliest: Date?
        var latest: Date?
        var categoryMap: [String: (amount: Double, count: Int)] = [:]

        for item in items {
            total += item.amountCNY
            if item.excludesFromBudget {
                relaxed += item.amountCNY
            }
            if let e = earliest {
                if item.date < e { earliest = item.date }
            } else {
                earliest = item.date
            }
            if let l = latest {
                if item.date > l { latest = item.date }
            } else {
                latest = item.date
            }
            let existing = categoryMap[item.categoryName] ?? (0, 0)
            categoryMap[item.categoryName] = (existing.amount + item.amountCNY, existing.count + 1)
        }

        let startRef = tripStartDate ?? earliest
        let endRef = tripEndDate ?? (tripStartDate != nil ? max(now, latest ?? now) : latest)
        let dayCount: Int = {
            guard let startRef, let endRef else { return items.isEmpty ? 0 : 1 }
            let d1 = calendar.startOfDay(for: startRef)
            let d2 = calendar.startOfDay(for: endRef)
            let diff = calendar.dateComponents([.day], from: d1, to: d2).day ?? 0
            return max(diff + 1, 1)
        }()

        let dailyAvg = dayCount > 0 ? total / Double(dayCount) : 0
        let validBudget = (tripBudgetCNY ?? 0) > 0 ? tripBudgetCNY : nil
        let remaining = validBudget.map { $0 - total }
        let ratio = validBudget.map { total / $0 }

        let breakdown: [LeisureTripCategorySubtotal] = categoryMap.map { key, val in
            LeisureTripCategorySubtotal(
                categoryName: key,
                amount: val.amount,
                count: val.count,
                ratio: total > 0 ? val.amount / total : 0
            )
        }.sorted { lhs, rhs in
            if abs(lhs.amount - rhs.amount) > 0.001 {
                return lhs.amount > rhs.amount
            }
            return lhs.categoryName < rhs.categoryName
        }

        return LeisureTripSummary(
            tripName: tripName,
            totalAmount: total,
            relaxedAmount: relaxed,
            itemCount: items.count,
            dayCount: dayCount,
            dailyAverage: dailyAvg,
            tripBudgetCNY: validBudget,
            budgetRemaining: remaining,
            budgetUsedRatio: ratio,
            categoryBreakdown: breakdown
        )
    }
}
