import Foundation

// MARK: - 周报跨领域洞察 + 避坑账单 + 柔性完成率（纯逻辑，带样本量门槛与非因果措辞约束）

/// 按天聚合的跨领域样本点
public struct CrossDomainDaySample: Equatable, Sendable {
    public let dayKey: String
    public let sleepHours: Double?
    public let moodScore: Int?
    public let totalExpense: Double
    public let foodExpense: Double
    public let isWeekend: Bool

    public init(
        dayKey: String,
        sleepHours: Double? = nil,
        moodScore: Int? = nil,
        totalExpense: Double = 0,
        foodExpense: Double = 0,
        isWeekend: Bool = false
    ) {
        self.dayKey = dayKey
        self.sleepHours = sleepHours
        self.moodScore = moodScore
        self.totalExpense = totalExpense
        self.foodExpense = foodExpense
        self.isWeekend = isWeekend
    }
}

/// 跨领域规律卡片数据
public struct CrossDomainInsight: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let sampleFootnote: String

    public init(id: String, title: String, detail: String, sampleFootnote: String) {
        self.id = id
        self.title = title
        self.detail = detail
        self.sampleFootnote = sampleFootnote
    }
}

/// 避坑成就账单（所有金额均明确标注“预计”）
public struct AvoidanceBillSummary: Equatable, Sendable {
    public let subscriptionRemindersCount: Int
    public let expiryRemindersCount: Int
    public let parcelsCompletedCount: Int
    public let estimatedSavedAmount: Double

    public var totalAvoidanceCount: Int {
        subscriptionRemindersCount + expiryRemindersCount + parcelsCompletedCount
    }

    public var headlineText: String {
        if estimatedSavedAmount >= 1 {
            let amt = Int(estimatedSavedAmount.rounded())
            return "本期为你提醒与避坑 \(totalAvoidanceCount) 次，预计减少隐性损失约 ¥\(amt)"
        }
        return "本期为你提醒与避坑 \(totalAvoidanceCount) 次，重要琐事都没漏掉"
    }

    public init(
        subscriptionRemindersCount: Int,
        expiryRemindersCount: Int,
        parcelsCompletedCount: Int,
        estimatedSavedAmount: Double
    ) {
        self.subscriptionRemindersCount = subscriptionRemindersCount
        self.expiryRemindersCount = expiryRemindersCount
        self.parcelsCompletedCount = parcelsCompletedCount
        self.estimatedSavedAmount = max(0, estimatedSavedAmount)
    }
}

/// 柔性完成率（替代易引发挫败感的绝对断签清零）
public struct FlexibleCompletionSummary: Equatable, Sendable {
    public let activeDays: Int
    public let totalDays: Int

    public var ratio: Double {
        guard totalDays > 0 else { return 0 }
        return min(1.0, Double(activeDays) / Double(totalDays))
    }

    public var labelText: String {
        "\(activeDays)/\(totalDays) 天"
    }

    public var encouragementText: String {
        if activeDays == 0 {
            return "随时可以从今天记第一笔开始"
        } else if ratio >= 0.7 {
            return "本周节奏很稳，漏一两天也不影响整体趋势"
        } else if ratio >= 0.4 {
            return "稳步记录中，保持轻松节奏就好"
        } else {
            return "已经有 \(activeDays) 天留痕，慢慢攒出自己的生活画像"
        }
    }

    public init(activeDays: Int, totalDays: Int) {
        self.activeDays = max(0, activeDays)
        self.totalDays = max(1, totalDays)
    }
}

/// 跨领域规律分析器：
/// - 样本量硬门槛：总有效天数 ≥ 8 天，且对比两组各自 ≥ 3 天，不足直接不输出（防伪相关）
/// - 措辞严格非因果：只用「倾向于」，绝不下因果结论
public enum CrossDomainReportEngine {

    public static let minTotalValidDays: Int = 8
    public static let minGroupDays: Int = 3

    public static func analyzeInsights(from samples: [CrossDomainDaySample]) -> [CrossDomainInsight] {
        var insights: [CrossDomainInsight] = []

        // 1. 睡眠 × 餐饮消费
        let sleepSamples = samples.filter { $0.sleepHours != nil }
        if sleepSamples.count >= minTotalValidDays {
            let shortSleep = sleepSamples.filter { ($0.sleepHours ?? 0) < 6.0 }
            let goodSleep = sleepSamples.filter { ($0.sleepHours ?? 0) >= 7.0 }
            if shortSleep.count >= minGroupDays && goodSleep.count >= minGroupDays {
                let shortAvg = average(shortSleep.map(\.foodExpense))
                let goodAvg = average(goodSleep.map(\.foodExpense))
                if goodAvg >= 1, shortAvg - goodAvg >= 10 {
                    let liftPercent = Int(((shortAvg - goodAvg) / goodAvg * 100).rounded())
                    if liftPercent >= 20 {
                        insights.append(CrossDomainInsight(
                            id: "sleep_food_expense",
                            title: "睡眠与餐饮消费",
                            detail: "近期睡眠不足 6 小时的日子，餐饮消费倾向于比睡得充足的日子高出约 \(liftPercent)%。",
                            sampleFootnote: "基于近 \(sleepSamples.count) 个有效日（短睡 \(shortSleep.count) 天 vs 充足 \(goodSleep.count) 天）"
                        ))
                    }
                }
            }
        }

        // 2. 情绪 × 日常总支出
        let moodSamples = samples.filter { $0.moodScore != nil }
        if moodSamples.count >= minTotalValidDays {
            let lowMood = moodSamples.filter { ($0.moodScore ?? 3) <= 2 }
            let highMood = moodSamples.filter { ($0.moodScore ?? 3) >= 4 }
            if lowMood.count >= minGroupDays && highMood.count >= minGroupDays {
                let lowAvg = average(lowMood.map(\.totalExpense))
                let highAvg = average(highMood.map(\.totalExpense))
                if highAvg >= 1, lowAvg - highAvg >= 15 {
                    let liftPercent = Int(((lowAvg - highAvg) / highAvg * 100).rounded())
                    if liftPercent >= 20 {
                        insights.append(CrossDomainInsight(
                            id: "mood_total_expense",
                            title: "情绪与消费波动",
                            detail: "情绪偏低落的日子，日均支出倾向于比状态轻快时高出约 \(liftPercent)%。",
                            sampleFootnote: "基于近 \(moodSamples.count) 个有效日（偏低 \(lowMood.count) 天 vs 轻快 \(highMood.count) 天）"
                        ))
                    }
                }
            }
        }

        // 3. 周末 × 工作日支出节奏
        let expenseDays = samples.filter { $0.totalExpense > 0 }
        if expenseDays.count >= minTotalValidDays {
            let weekends = expenseDays.filter(\.isWeekend)
            let workdays = expenseDays.filter { !$0.isWeekend }
            if weekends.count >= minGroupDays && workdays.count >= minGroupDays {
                let wkndAvg = average(weekends.map(\.totalExpense))
                let wkdyAvg = average(workdays.map(\.totalExpense))
                if wkdyAvg >= 1, wkndAvg - wkdyAvg >= 20 {
                    let liftPercent = Int(((wkndAvg - wkdyAvg) / wkdyAvg * 100).rounded())
                    if liftPercent >= 25 {
                        insights.append(CrossDomainInsight(
                            id: "weekend_rhythm",
                            title: "周末消费节奏",
                            detail: "周末日均支出倾向于比工作日高出约 \(liftPercent)%，开启「工作日蓄水」预算模式会更从容。",
                            sampleFootnote: "基于近 \(expenseDays.count) 个消费日（周末 \(weekends.count) 天 vs 工作日 \(workdays.count) 天）"
                        ))
                    }
                }
            }
        }

        return insights
    }

    /// 冷启动迷你周报文案：数据尚不足 8 天时给出温和阶段性总结，避免报告空窗
    public static func coldStartMiniWeeklyCopy(activeDays: Int, totalEntries: Int) -> String? {
        guard activeDays > 0 && activeDays < minTotalValidDays else { return nil }
        return "这是你的迷你周报起步期：已留痕 \(activeDays) 天（共 \(totalEntries) 条记录）。攒满 8 个有效日后，小助会自动为你解锁睡眠、情绪与消费的跨领域规律。"
    }

    private static func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }
}
