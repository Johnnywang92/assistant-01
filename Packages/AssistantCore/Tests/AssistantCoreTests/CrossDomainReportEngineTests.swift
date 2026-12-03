import AssistantCore
import Foundation
import Testing

@Suite("CrossDomainReportEngine")
struct CrossDomainReportEngineTests {

    @Test("样本量不足 8 天或单组不足 3 天时不输出规律")
    func enforcesSampleSizeThreshold() {
        // 总计只有 7 天，不足 8 天门槛
        let sevenDays: [CrossDomainDaySample] = (1...7).map { d in
            CrossDomainDaySample(
                dayKey: "2026-12-0\(d)",
                sleepHours: d <= 3 ? 5.0 : 8.0,
                foodExpense: d <= 3 ? 120 : 40
            )
        }
        #expect(CrossDomainReportEngine.analyzeInsights(from: sevenDays).isEmpty)

        // 总计 8 天，但短睡组只有 2 天（< 3）
        let unbalanced: [CrossDomainDaySample] = (1...8).map { d in
            CrossDomainDaySample(
                dayKey: "2026-12-0\(d)",
                sleepHours: d <= 2 ? 5.0 : 8.0,
                foodExpense: d <= 2 ? 150 : 40
            )
        }
        #expect(CrossDomainReportEngine.analyzeInsights(from: unbalanced).isEmpty)
    }

    @Test("满足样本量门槛时输出非因果措辞（含“倾向于”，不含“导致”）")
    func outputsNonCausalInsightWhenThresholdMet() {
        let samples: [CrossDomainDaySample] = (1...10).map { d in
            CrossDomainDaySample(
                dayKey: String(format: "2026-12-%02d", d),
                sleepHours: d <= 4 ? 5.2 : 7.8,
                foodExpense: d <= 4 ? 95 : 45
            )
        }
        let insights = CrossDomainReportEngine.analyzeInsights(from: samples)
        #expect(insights.count == 1)
        let detail = insights[0].detail
        #expect(detail.contains("倾向于"))
        #expect(!detail.contains("导致"))
        #expect(!detail.contains("造成"))
    }

    @Test("避坑账单金额明确标明“预计”")
    func avoidanceBillMarksAmountAsEstimated() {
        let bill = AvoidanceBillSummary(
            subscriptionRemindersCount: 2,
            expiryRemindersCount: 1,
            parcelsCompletedCount: 3,
            estimatedSavedAmount: 98
        )
        #expect(bill.totalAvoidanceCount == 6)
        #expect(bill.headlineText.contains("预计"))
    }
}
