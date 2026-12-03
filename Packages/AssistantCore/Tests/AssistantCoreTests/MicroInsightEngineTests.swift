import AssistantCore
import Foundation
import Testing

@Suite("MicroInsightEngine")
struct MicroInsightEngineTests {

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test("记账微洞察：同模板 3 天内不重复，超过 3 天可复用")
    func deduplicatesWithinThreeDays() {
        let day1 = makeDate(2026, 12, 1, hour: 12)
        let day2 = makeDate(2026, 12, 2, hour: 12)
        let day5 = makeDate(2026, 12, 5, hour: 12)

        let input = ExpenseMicroInsightInput(
            amount: 35,
            isIncome: false,
            title: "午饭",
            todayExpenseCount: 1,
            todayTotalExpense: 35,
            isBudgetEnabled: true,
            safeToSpendToday: 85,
            isTodayOverspent: false
        )

        let r1 = MicroInsightEngine.generateExpenseInsight(
            input: input,
            persona: .warmRoommate,
            state: MicroInsightHistoryState(),
            now: day1,
            calendar: calendar,
            selectionSeed: 0
        )
        #expect(r1 != nil)

        // 次日使用相同 seed，不应选出同一个模板 ID
        let r2 = MicroInsightEngine.generateExpenseInsight(
            input: input,
            persona: .warmRoommate,
            state: r1!.updatedState,
            now: day2,
            calendar: calendar,
            selectionSeed: 0
        )
        #expect(r2 != nil)
        #expect(r2!.templateID != r1!.templateID)

        // 超过 3 天后（第 5 天），day1 的模板解除冷却，seed 0 可再次命中
        let r5 = MicroInsightEngine.generateExpenseInsight(
            input: input,
            persona: .warmRoommate,
            state: r2!.updatedState,
            now: day5,
            calendar: calendar,
            selectionSeed: 0
        )
        #expect(r5 != nil)
        #expect(r5!.templateID == r1!.templateID)
    }

    @Test("每日频控：达到上限后回落为 nil，次日自动重置")
    func enforcesDailyCapAndResetsNextDay() {
        let day1 = makeDate(2026, 12, 1, hour: 10)
        let day2 = makeDate(2026, 12, 2, hour: 10)
        let input = FoodMicroInsightInput(
            foodName: "玉米",
            calories: 180,
            todayRecordCount: 1,
            todayTotalCalories: 180
        )

        var state = MicroInsightHistoryState()
        for i in 0..<3 {
            let res = MicroInsightEngine.generateFoodInsight(
                input: input,
                persona: .wittyMentor,
                state: state,
                dailyCap: 3,
                now: day1,
                calendar: calendar,
                selectionSeed: i
            )
            #expect(res != nil)
            state = res!.updatedState
        }

        // 第 4 次触发超上限，返回 nil
        let capped = MicroInsightEngine.generateFoodInsight(
            input: input,
            persona: .wittyMentor,
            state: state,
            dailyCap: 3,
            now: day1,
            calendar: calendar,
            selectionSeed: 99
        )
        #expect(capped == nil)

        // 次日重置计数，恢复触发
        let nextDay = MicroInsightEngine.generateFoodInsight(
            input: input,
            persona: .wittyMentor,
            state: state,
            dailyCap: 3,
            now: day2,
            calendar: calendar,
            selectionSeed: 0
        )
        #expect(nextDay != nil)
        #expect(nextDay!.updatedState.dailyCount == 1)
    }

    @Test("超预算语气只接住不批评，不出现负面指责词")
    func depletedBudgetCopyIsGentleAndNonJudgmental() {
        let day = makeDate(2026, 12, 2, hour: 19)
        let input = ExpenseMicroInsightInput(
            amount: 120,
            isIncome: false,
            title: "聚餐",
            todayExpenseCount: 3,
            todayTotalExpense: 210,
            isBudgetEnabled: true,
            safeToSpendToday: 0,
            isTodayOverspent: true
        )

        let forbiddenWords = ["超支", "超了", "浪费", "剁手", "克制"]
        for persona in MicroInsightPersona.allCases {
            var state = MicroInsightHistoryState()
            for idx in 0..<6 {
                let res = MicroInsightEngine.generateExpenseInsight(
                    input: input,
                    persona: persona,
                    state: state,
                    dailyCap: 10,
                    now: day,
                    calendar: calendar,
                    selectionSeed: idx
                )
                #expect(res != nil)
                let text = res!.text
                for word in forbiddenWords {
                    #expect(!text.contains(word), "文案包含批评词 \(word): \(text)")
                }
                state = res!.updatedState
            }
        }
    }

    @Test("饮食微洞察仅引用可算数值，不做营养评价")
    func foodInsightOnlyCitesComputableNumbers() {
        let day = makeDate(2026, 12, 2, hour: 13)
        let input = FoodMicroInsightInput(
            foodName: "牛肉面",
            calories: 560,
            todayRecordCount: 2,
            todayTotalCalories: 920
        )

        let forbiddenNutritionJudgments = ["蛋白质", "碳水", "油腻", "不健康", "偏高", "超标"]
        for persona in MicroInsightPersona.allCases {
            var state = MicroInsightHistoryState()
            for idx in 0..<6 {
                let res = MicroInsightEngine.generateFoodInsight(
                    input: input,
                    persona: persona,
                    state: state,
                    dailyCap: 10,
                    now: day,
                    calendar: calendar,
                    selectionSeed: idx
                )
                #expect(res != nil)
                let text = res!.text
                #expect(text.contains("920"))
                for word in forbiddenNutritionJudgments {
                    #expect(!text.contains(word), "饮食文案包含营养评价 \(word): \(text)")
                }
                state = res!.updatedState
            }
        }
    }
}
