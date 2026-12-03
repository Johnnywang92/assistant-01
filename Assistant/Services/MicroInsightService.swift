import AssistantCore
import Foundation
import SwiftData

/// 即时微洞察 App 侧编排服务。
///
/// 职责：
/// 1. 聚合本机 SwiftData 与预算快照，喂给 Core 的 `MicroInsightEngine`（纯规则、零推理延迟）。
/// 2. 持久化 3 天文案去重与每日频控状态。
/// 3. 同步更新 `RetentionMetricsService` 的记录与微洞察曝光指标。
@MainActor
final class MicroInsightService {
    static let shared = MicroInsightService()

    private static let stateKey = "micro_insight_history_state_v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var currentPersona: MicroInsightPersona {
        let raw = defaults.string(forKey: "selected_companion_persona")
        return MicroInsightPersona(rawValueOrDefault: raw)
    }

    private func loadState() -> MicroInsightHistoryState {
        guard let data = defaults.data(forKey: Self.stateKey),
              let decoded = try? JSONDecoder().decode(MicroInsightHistoryState.self, from: data) else {
            return MicroInsightHistoryState()
        }
        return decoded
    }

    private func saveState(_ state: MicroInsightHistoryState) {
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.stateKey)
        }
    }

    /// 记账完成后生成即时微洞察（受功能开关、每日频控与 3 天去重约束）
    func evaluateExpenseInsight(
        for record: ExpenseRecord,
        context: ModelContext,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> (text: String, templateID: String)? {
        RetentionMetricsService.shared.recordEntry(now: now, calendar: calendar)
        guard RetentionFeatureFlags.microInsightEnabled else { return nil }

        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let allExpenses = (try? context.fetch(FetchDescriptor<ExpenseRecord>())) ?? []

        let todayExpenses = allExpenses.filter {
            !$0.isIncome && !$0.isExcludedFromDailyBudget && $0.date >= startOfToday && $0.date < endOfToday
        }
        let todayCount = max(1, todayExpenses.count)
        let todayTotal = todayExpenses.reduce(0.0) { $0 + $1.amount }

        let budget = BudgetSettings.monthlyBudget
        var isBudgetEnabled = false
        var safeToSpendToday = 0.0
        var isTodayOverspent = false

        if budget > 0 && !record.isIncome && !LeisureTripModeManager.shared.isBudgetRelaxed {
            let stsInput = SafeToSpendCalculator.inputFromRecords(
                records: allExpenses,
                fixedMonthlyTotal: RecurringExpenseManager.shared.monthlyEstimatedTotal,
                calendar: calendar,
                now: now
            )
            let stsResult = SafeToSpendCalculator.compute(input: stsInput, now: now, calendar: calendar)
            isBudgetEnabled = stsResult.isEnabled
            safeToSpendToday = stsResult.safeToSpendToday
            isTodayOverspent = stsResult.isTodayOverspent
        }

        let input = ExpenseMicroInsightInput(
            amount: record.amount,
            isIncome: record.isIncome,
            title: record.title,
            todayExpenseCount: todayCount,
            todayTotalExpense: todayTotal,
            isBudgetEnabled: isBudgetEnabled,
            safeToSpendToday: safeToSpendToday,
            isTodayOverspent: isTodayOverspent
        )

        let state = loadState()
        guard let result = MicroInsightEngine.generateExpenseInsight(
            input: input,
            persona: currentPersona,
            state: state,
            dailyCap: RetentionFeatureFlags.microInsightDailyCap,
            now: now,
            calendar: calendar
        ) else {
            return nil
        }

        saveState(result.updatedState)
        RetentionMetricsService.shared.recordMicroInsightShown()
        return (result.text, result.templateID)
    }

    /// 饮食录入完成后生成即时微洞察（仅引用可算数值，不做营养评价）
    func evaluateFoodInsight(
        for record: FoodIntakeRecord,
        context: ModelContext,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> (text: String, templateID: String)? {
        RetentionMetricsService.shared.recordEntry(now: now, calendar: calendar)
        guard RetentionFeatureFlags.microInsightEnabled else { return nil }

        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let todayFoods = (try? context.fetch(FetchDescriptor<FoodIntakeRecord>(
            predicate: #Predicate<FoodIntakeRecord> { $0.date >= startOfToday && $0.date < endOfToday }
        ))) ?? []

        let todayCount = max(1, todayFoods.count)
        let todayTotalCalories = todayFoods.reduce(0.0) { $0 + $1.consumedCalories }

        let input = FoodMicroInsightInput(
            foodName: record.foodName,
            calories: record.consumedCalories,
            todayRecordCount: todayCount,
            todayTotalCalories: todayTotalCalories
        )

        let state = loadState()
        guard let result = MicroInsightEngine.generateFoodInsight(
            input: input,
            persona: currentPersona,
            state: state,
            dailyCap: RetentionFeatureFlags.microInsightDailyCap,
            now: now,
            calendar: calendar
        ) else {
            return nil
        }

        saveState(result.updatedState)
        RetentionMetricsService.shared.recordMicroInsightShown()
        return (result.text, result.templateID)
    }
}
