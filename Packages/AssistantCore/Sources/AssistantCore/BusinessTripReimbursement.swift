import Foundation

// MARK: - 出差行程会话模型

/// 一次出差行程会话（支持当前进行中与历史归档，便于结束后继续整理与导出报销单）。
public struct BusinessTripSession: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var destination: String
    public var startDate: Date
    public var endDate: Date?
    public var defaultCurrencyCode: String
    public var autoMarkReimbursable: Bool
    public var isActive: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        destination: String = "",
        startDate: Date = .now,
        endDate: Date? = nil,
        defaultCurrencyCode: String = "CNY",
        autoMarkReimbursable: Bool = true,
        isActive: Bool = true
    ) {
        self.id = id
        self.name = name
        self.destination = destination
        self.startDate = startDate
        self.endDate = endDate
        self.defaultCurrencyCode = defaultCurrencyCode
        self.autoMarkReimbursable = autoMarkReimbursable
        self.isActive = isActive
    }
}

// MARK: - 报销状态与汇总模型

/// 单笔公费支出的报销状态。
public enum ReimbursementStatus: String, Codable, CaseIterable, Sendable {
    case pending = "待报销"
    case reimbursed = "已报销"
}

/// 用于报销汇总与导出的纯值类型条目快照（与 SwiftData 解耦，便于单测与多端复用）。
public struct ReimbursementItem: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var title: String
    public var categoryName: String
    public var amountCNY: Double
    public var currencyCode: String?
    public var foreignAmount: Double?
    public var exchangeRateToCNY: Double?
    public var projectTag: String?
    public var status: ReimbursementStatus
    public var hasReceipt: Bool

    public init(
        id: UUID = UUID(),
        date: Date,
        title: String,
        categoryName: String,
        amountCNY: Double,
        currencyCode: String? = nil,
        foreignAmount: Double? = nil,
        exchangeRateToCNY: Double? = nil,
        projectTag: String? = nil,
        status: ReimbursementStatus,
        hasReceipt: Bool
    ) {
        self.id = id
        self.date = date
        self.title = title
        self.categoryName = categoryName
        self.amountCNY = amountCNY
        self.currencyCode = currencyCode
        self.foreignAmount = foreignAmount
        self.exchangeRateToCNY = exchangeRateToCNY
        self.projectTag = projectTag
        self.status = status
        self.hasReceipt = hasReceipt
    }

    public var isForeignCurrency: Bool {
        guard let code = currencyCode, !code.isEmpty, code != "CNY", let foreignAmount, foreignAmount > 0 else {
            return false
        }
        return true
    }
}

/// 报销单按消费分类的小计项。
public struct ReimbursementCategorySubtotal: Identifiable, Equatable, Sendable {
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

/// 单次出差行程（或全部报销视图）的汇总统计。
public struct ReimbursementTripSummary: Equatable, Sendable {
    public var tripName: String
    public var totalAmount: Double
    public var pendingAmount: Double
    public var reimbursedAmount: Double
    public var itemCount: Int
    public var pendingCount: Int
    public var reimbursedCount: Int
    public var receiptAttachedCount: Int
    public var missingReceiptCount: Int
    public var categoryBreakdown: [ReimbursementCategorySubtotal]
    public var earliestDate: Date?
    public var latestDate: Date?

    public var receiptCompletionRatio: Double {
        guard itemCount > 0 else { return 1.0 }
        return Double(receiptAttachedCount) / Double(itemCount)
    }
}

// MARK: - 汇总与报销单格式化引擎

public enum BusinessTripReimbursementFormatter {

    /// 单次 O(N) 归集指定条目列表的报销汇总统计。
    public static func summarize(items: [ReimbursementItem], tripName: String) -> ReimbursementTripSummary {
        var total = 0.0
        var pending = 0.0
        var reimbursed = 0.0
        var pendingCount = 0
        var reimbursedCount = 0
        var receiptAttached = 0
        var earliest: Date?
        var latest: Date?
        var categoryMap: [String: (amount: Double, count: Int)] = [:]

        for item in items {
            total += item.amountCNY
            switch item.status {
            case .pending:
                pending += item.amountCNY
                pendingCount += 1
            case .reimbursed:
                reimbursed += item.amountCNY
                reimbursedCount += 1
            }
            if item.hasReceipt {
                receiptAttached += 1
            }
            if let curEarliest = earliest {
                if item.date < curEarliest { earliest = item.date }
            } else {
                earliest = item.date
            }
            if let curLatest = latest {
                if item.date > curLatest { latest = item.date }
            } else {
                latest = item.date
            }
            let existing = categoryMap[item.categoryName] ?? (0, 0)
            categoryMap[item.categoryName] = (existing.amount + item.amountCNY, existing.count + 1)
        }

        let breakdown: [ReimbursementCategorySubtotal] = categoryMap.map { key, val in
            ReimbursementCategorySubtotal(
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

        return ReimbursementTripSummary(
            tripName: tripName,
            totalAmount: total,
            pendingAmount: pending,
            reimbursedAmount: reimbursed,
            itemCount: items.count,
            pendingCount: pendingCount,
            reimbursedCount: reimbursedCount,
            receiptAttachedCount: receiptAttached,
            missingReceiptCount: items.count - receiptAttached,
            categoryBreakdown: breakdown,
            earliestDate: earliest,
            latestDate: latest
        )
    }

    /// 导出带 UTF-8 BOM 的 Excel 友好型 CSV 报销明细表。
    public static func exportCSV(
        tripName: String,
        items: [ReimbursementItem],
        timeZone: TimeZone = .current
    ) -> String {
        let sorted = items.sorted { $0.date < $1.date }
        let summary = summarize(items: sorted, tripName: tripName)
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = timeZone
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"

        var rows: [String] = []
        rows.append(["序号", "日期时间", "出差/项目", "费用类别", "消费说明", "人民币金额(CNY)", "原币种", "原币金额", "换算汇率", "报销状态", "凭证状态"].map(escapeCSV).joined(separator: ","))

        for (index, item) in sorted.enumerated() {
            let tag = item.projectTag?.isEmpty == false ? item.projectTag! : tripName
            let currency = item.isForeignCurrency ? (item.currencyCode ?? "CNY") : "CNY"
            let foreignStr = item.isForeignCurrency ? String(format: "%.2f", item.foreignAmount ?? 0) : ""
            let rateStr = item.isForeignCurrency ? String(format: "%.4f", item.exchangeRateToCNY ?? 1) : ""
            let receiptStr = item.hasReceipt ? "已附凭证" : "缺凭证"
            let cols = [
                String(index + 1),
                dateFormatter.string(from: item.date),
                tag,
                item.categoryName,
                item.title,
                String(format: "%.2f", item.amountCNY),
                currency,
                foreignStr,
                rateStr,
                item.status.rawValue,
                receiptStr
            ]
            rows.append(cols.map(escapeCSV).joined(separator: ","))
        }

        // 汇总行
        rows.append([
            "合计",
            "",
            tripName,
            "共 \(summary.itemCount) 笔",
            "待报销 ¥\(String(format: "%.2f", summary.pendingAmount)) / 已报销 ¥\(String(format: "%.2f", summary.reimbursedAmount))",
            String(format: "%.2f", summary.totalAmount),
            "CNY",
            "",
            "",
            summary.pendingCount == 0 ? "全部已报销" : "待报销 \(summary.pendingCount) 笔",
            "已附 \(summary.receiptAttachedCount)/\(summary.itemCount)"
        ].map(escapeCSV).joined(separator: ","))

        return "\u{FEFF}" + rows.joined(separator: "\r\n") + "\r\n"
    }

    /// 导出结构化 Markdown 报销清单（适合直接粘贴发微信/钉钉/飞书/邮件）。
    public static func exportMarkdown(
        tripName: String,
        items: [ReimbursementItem],
        timeZone: TimeZone = .current
    ) -> String {
        let sorted = items.sorted { $0.date < $1.date }
        let summary = summarize(items: sorted, tripName: tripName)
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = timeZone
        dayFormatter.dateFormat = "yyyy-MM-dd"

        let dateTimeFormatter = DateFormatter()
        dateTimeFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateTimeFormatter.timeZone = timeZone
        dateTimeFormatter.dateFormat = "MM-dd HH:mm"

        var lines: [String] = []
        lines.append("# 出差报销清单：\(tripName)")
        if let start = summary.earliestDate, let end = summary.latestDate {
            let startStr = dayFormatter.string(from: start)
            let endStr = dayFormatter.string(from: end)
            lines.append("- 费用周期：\(startStr == endStr ? startStr : "\(startStr) 至 \(endStr)")")
        }
        lines.append("- 报销总额：**¥\(String(format: "%.2f", summary.totalAmount))**（共 \(summary.itemCount) 笔）")
        lines.append("- 待报销：¥\(String(format: "%.2f", summary.pendingAmount))（\(summary.pendingCount) 笔） · 已报销：¥\(String(format: "%.2f", summary.reimbursedAmount))（\(summary.reimbursedCount) 笔）")
        lines.append("- 凭证完整度：\(summary.receiptAttachedCount)/\(summary.itemCount)" + (summary.missingReceiptCount > 0 ? "（缺 \(summary.missingReceiptCount) 笔凭证）" : "（已齐全）"))

        if !summary.categoryBreakdown.isEmpty {
            lines.append("")
            lines.append("## 分类汇总")
            for cat in summary.categoryBreakdown {
                lines.append("- \(cat.categoryName)：¥\(String(format: "%.2f", cat.amount))（\(cat.count) 笔）")
            }
        }

        lines.append("")
        lines.append("## 费用明细")
        if sorted.isEmpty {
            lines.append("_暂无报销记录_")
        } else {
            lines.append("| 序号 | 时间 | 类别 | 说明 | 金额(CNY) | 原币 | 状态 | 凭证 |")
            lines.append("|---:|---|---|---|---:|---|---|---|")
            for (idx, item) in sorted.enumerated() {
                let foreign = item.isForeignCurrency
                    ? "\(item.currencyCode ?? "") \(String(format: "%.2f", item.foreignAmount ?? 0))"
                    : "-"
                let safeTitle = item.title.replacingOccurrences(of: "|", with: "/")
                lines.append("| \(idx + 1) | \(dateTimeFormatter.string(from: item.date)) | \(item.categoryName) | \(safeTitle) | ¥\(String(format: "%.2f", item.amountCNY)) | \(foreign) | \(item.status.rawValue) | \(item.hasReceipt ? "已附" : "缺票") |")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func escapeCSV(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
            let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return field
    }
}
