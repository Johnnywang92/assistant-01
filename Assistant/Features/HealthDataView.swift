import AssistantCore
import SwiftData
import SwiftUI

/// Apple 健康数据页：展示当天的步数、活动能量、饮水与睡眠，
/// 并把健康侧数值与本地的运动 / 喝水 / 睡眠打卡待办并排呈现。
///
/// ## 诚实性约束（贯穿本文件）
/// HealthKit **不向 App 暴露读权限状态**：用户拒绝读取后，查询静默返回空，
/// 与「已授权但今天确实没数据」表现完全一致。因此本页**不显示「已授权 / 未授权」**，
/// 只区分三种可观察状态：
/// - 从未请求过 → 展示授权入口
/// - 请求过但没有数据 → 提示可能是未授权或确实无记录
/// - 有数据 → 展示数值
///
/// 任何情况下都**不会**把「读不到」渲染成「已完成」或「0 步」这类精确假值。
struct HealthDataView: View {
    @StateObject private var health = HealthKitService.shared
    @ObservedObject private var sleepScheduler = SleepReminderScheduler.shared
    @Query(sort: \FoodIntakeRecord.date, order: .reverse) private var foodRecords: [FoodIntakeRecord]
    @Query(sort: \WaterIntakeRecord.date, order: .reverse) private var waterRecords: [WaterIntakeRecord]
    /// 身体档案是**手动记录**，与 Apple 健康授权状态无关：
    /// 即便 HealthKit 读不到任何数据，用户也应该能记身高体重血压。
    /// 用项目既有的 `@Query(sort:order:)` 写法；不设时间窗口与 fetchLimit，
    /// 因为摘要要取真正最近的一条，且这是用户手动录入的小表（不是待办大表）。
    @Query(sort: \BodyVitalRecord.measuredAt, order: .reverse)
    private var vitalRecords: [BodyVitalRecord]
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVitalitySuggestionExpanded = false
    @State private var isPleasureAdviceExpanded = true
    @State private var isSleepWhyExpanded = false
    @State private var isSleepSkipBusy = false
    @State private var showDesiredBedtimeSheet = false
    @State private var showShareSheet = false
    @State private var dietTrendDays = 7
    @AppStorage("daily_water_goal_ml") private var dailyWaterGoalML: Double = 1700
    @AppStorage("daily_calorie_goal_kcal") private var dailyCalorieGoal: Double = 2000

    /// 本地打卡目标：与健康侧指标一一对应，饮水目标以「喝水记录」为准，睡眠目标以「睡前提醒」设置为准
    private var goals: [HealthGoal] {
        let waterGoal = dailyWaterGoalML > 0 ? dailyWaterGoalML : AppSettings.dailyWaterGoalML
        let sleepGoal = sleepScheduler.sleepGoalMinutes > 0
            ? Double(sleepScheduler.sleepGoalMinutes) / 60.0
            : AppSettings.dailySleepGoalHours
        return HealthGoal.defaults(waterGoalML: waterGoal, sleepGoalHours: sleepGoal)
    }

    /// 融合本地「喝水记录」后的当日快照：若今日在「喝水记录」中有记录，饮水指标优先以「喝水记录」的有效补水量为准
    private var effectiveSnapshot: HealthDaySnapshot? {
        health.snapshot?.overridingDietaryWater(todayEffectiveWaterML)
    }

    private var todayFoodCalories: Double? {
        let cal = Calendar.current
        let today = foodRecords.filter { cal.isDateInToday($0.date) }
        guard !today.isEmpty else { return nil }
        return today.reduce(0.0) { $0 + $1.consumedCalories }
    }

    private var todayEffectiveWaterML: Double? {
        let cal = Calendar.current
        let today = waterRecords.filter { cal.isDateInToday($0.date) }
        guard !today.isEmpty else { return nil }
        return today.reduce(0.0) { $0 + $1.effectiveHydrationML }
    }

    /// 身体档案派生的个人化参考（身高 / 体重 / 年龄 → BMI、基础代谢、补水与热量）。
    /// Provider 带短 TTL 缓存，body 求值不会触发 SwiftData fetch。
    private var bodyProfile: BodyProfileContext? {
        BodyProfileContextProvider.shared.context()
    }

    private var vitalityEvaluation: VitalityEvaluation? {
        guard health.snapshot?.readState == .hasData || todayFoodCalories != nil else { return nil }
        return VitalityEvaluator.evaluate(
            snapshot: health.snapshot,
            foodIntakeCalories: todayFoodCalories,
            profile: bodyProfile
        )
    }

    /// 近 N 天饮食摄入趋势（纯函数聚合在 AssistantCore.TrendAnalytics）
    private var dietTrend: TrendAnalytics.DietTrend {
        TrendAnalytics.dietTrend(
            entries: foodRecords.map {
                TrendAnalytics.DietEntry(date: $0.date, calories: $0.consumedCalories)
            },
            dayCount: dietTrendDays
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: AppSpacing.md) {
                if let pleasure = health.pleasureEvaluation {
                    pleasureScoreCard(pleasure)
                }
                if let vitality = vitalityEvaluation {
                    vitalityScoreCard(vitality)
                }
                if sleepScheduler.isEnabled, HealthKitService.isAvailable {
                    sleepTonightCard
                }
                bodyMetricsEntryCard
                waterTrackerEntryCard
                foodCalorieEntryCard
                if bodyProfile != nil {
                    Text("以上参考值按身高、体重、年龄与基础代谢公式估算，仅用于调整目标时参考，不构成医疗建议；指数也不对身体数值作分级解读。")
                        .font(.caption2)
                        .foregroundStyle(AppColor.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                DietTrendCard(trend: dietTrend, dayCount: $dietTrendDays)
                if !HealthKitService.isAvailable {
                    unavailableCard
                } else {
                    statusCard
                    if health.snapshot?.readState == .hasData {
                        metricCards
                        energyAndWorkoutSection
                        vitalSignsSection
                        todoCorrelationSection
                    }
                }
            }
            .padding(AppSpacing.lg)
        }
        .themedAppBackground()
        .navigationTitle("健康数据")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showShareSheet = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("分享健康日签")
            }
        }
        .sheet(isPresented: $showShareSheet) {
            HealthShareSheet(
                snapshot: effectiveSnapshot,
                vitality: vitalityEvaluation,
                pleasure: health.pleasureEvaluation,
                todayFoodCalories: todayFoodCalories,
                todayWaterML: todayEffectiveWaterML ?? health.snapshot?.value(for: .dietaryWater)?.value,
                goals: goals
            )
        }
        .task {
            await loadIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            // 回前台刷新：HealthKit 数据由系统「健康」App 随时更新，
            // 回到小助时数据可能已经变了。
            if phase == .active {
                Task { await health.refreshToday() }
            }
        }
    }

    // MARK: - 加载

    private func loadIfNeeded() async {
        // ① 先算一次今晚建议：卡片立刻有时间可看，不被 HealthKit 授权弹窗阻塞
        //   （以前排在授权与 refreshToday 之后，弹窗挂起时卡片一直停在「正在计算…」）
        await sleepScheduler.syncSleepReminders()
        // ② 首次进入且从未请求过授权时，检查系统是否需要弹窗；已经做过选择则直接拉数据
        if !health.hasRequestedAuthorization {
            if await health.needsAuthorizationRequest() {
                await health.requestAuthorization()
                // 授权后睡眠样本可能从「空」变成「有」，必须让缓存失效，否则
                // 接下来 10 分钟仍沿用空样本、卡片一直停在默认 23:00
                sleepScheduler.invalidateSleepSampleCache()
            }
        }
        await health.refreshToday()
        // ③ 睡眠夜样本刷新后重算今晚建议（幂等，顺带对齐通知注册状态）
        await sleepScheduler.syncSleepReminders()
    }

    // MARK: - 身体档案入口（手动记录，不依赖 HealthKit 授权）

    /// 摘要只用「最近一次记录」这一条，不做全表聚合。
    /// 没有记录时给引导文案，不显示「0 项」这种看似精确的假值。
    private var bodyMetricsEntryCard: some View {
        let latest = vitalRecords.first
        let summary: String = {
            guard let latest else { return "记录身高、体重、出生日期与血压 · 自动生成 BMI 与趋势" }
            let fields = BodyMetricField.allCases.filter { latest.metricValues[$0] != nil }
            guard let first = fields.first, let value = latest.metricValues[first] else {
                return "已有一条记录 · 可继续补充数值"
            }
            let leading = "\(BodyMetricDisplay.name(first)) \(BodyMetricCalculator.display(value, field: first))\(first.unit)"
            let more = fields.count > 1 ? " 等 \(fields.count) 项" : ""
            return "最近记录：\(leading)\(more)"
        }()
        let derived: String? = {
            guard let profile = bodyProfile else { return nil }
            var parts: [String] = []
            if let bmi = profile.bmi { parts.append("BMI \(BodyMetricCalculator.displayBMI(bmi))") }
            if let bmr = profile.bmrKcal { parts.append("基础代谢约 \(Int(bmr.rounded())) 千卡") }
            guard !parts.isEmpty else { return nil }
            return "按身高体重年龄：\(parts.joined(separator: " · "))"
        }()

        return NavigationLink {
            BodyMetricsView()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "person.text.rectangle.fill")
                    .font(.title2)
                    .foregroundStyle(AppColor.feature)
                VStack(alignment: .leading, spacing: 3) {
                    Text("身体档案与体征记录")
                        .font(.headline)
                        .foregroundStyle(AppColor.text)
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(AppColor.secondaryText)
                        .lineLimit(2)
                    if let derived {
                        Text(derived)
                            .font(.caption2)
                            .foregroundStyle(AppColor.feature)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(AppColor.secondaryText)
            }
            .padding(AppSpacing.md)
            .appCard()
        }
        .buttonStyle(.plain)
    }

    // MARK: - 喝水记录与折算入口卡

    private var waterTrackerEntryCard: some View {
        let cal = Calendar.current
        let today = waterRecords.filter { cal.isDateInToday($0.date) }
        let effectiveWater = Int(today.reduce(0.0) { $0 + $1.effectiveHydrationML }.rounded())
        let goal = Int(dailyWaterGoalML > 0 ? dailyWaterGoalML : AppSettings.dailyWaterGoalML)
        // 只展示参考值，绝不覆盖用户显式设置的目标。
        let reference: String? = bodyProfile?.referenceWaterML.map {
            "按体重参考约 \(Int($0.rounded())) ml/天 · 当前目标 \(goal) ml"
        }

        return NavigationLink {
            WaterTrackerView()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "drop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(AppColor.primary)
                VStack(alignment: .leading, spacing: 3) {
                    Text("喝水记录与饮品折算")
                        .font(.headline)
                        .foregroundStyle(AppColor.text)
                    Text(today.isEmpty
                         ? "一键记录白开水/咖啡/奶茶 · 智能折算有效补水与咖啡因"
                         : "今日已记 \(today.count) 次 · 补水 \(effectiveWater)/\(goal) ml (\(Int(Double(effectiveWater) / Double(max(goal, 1)) * 100))%)")
                        .font(.caption)
                        .foregroundStyle(AppColor.secondaryText)
                    if let reference {
                        Text(reference)
                            .font(.caption2)
                            .foregroundStyle(AppColor.feature)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(AppColor.secondaryText)
            }
            .padding(AppSpacing.md)
            .appCard()
        }
        .buttonStyle(.plain)
    }

    // MARK: - 饮食热量估算入口卡

    private var foodCalorieEntryCard: some View {
        let cal = Calendar.current
        let today = foodRecords.filter { cal.isDateInToday($0.date) }
        let totalCalories = Int(today.reduce(0.0) { $0 + $1.consumedCalories }.rounded())
        let goal = Int((dailyCalorieGoal > 0 ? dailyCalorieGoal : AppSettings.dailyCalorieGoalKcal).rounded())
        // 基础代谢 × 轻体力活动系数得到的参考消耗，只作展示，不覆盖用户目标。
        let reference: String? = bodyProfile?.referenceEnergyKcal.map {
            "按身高体重年龄参考约 \(Int($0.rounded())) 千卡/天 · 当前目标 \(goal) 千卡"
        }

        return NavigationLink {
            FoodPhotoCalorieView()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "fork.knife.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("食物照片热量估算")
                        .font(.headline)
                        .foregroundStyle(AppColor.text)
                    Text(today.isEmpty
                         ? "拍照或选图推测热量 · 没吃完可手动调整百分比"
                         : "今日已记 \(today.count) 餐 · 共摄入约 \(totalCalories)/\(goal) 千卡")
                        .font(.caption)
                        .foregroundStyle(AppColor.secondaryText)
                    if let reference {
                        Text(reference)
                            .font(.caption2)
                            .foregroundStyle(AppColor.feature)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(AppColor.secondaryText)
            }
            .padding(AppSpacing.md)
            .appCard()
        }
        .buttonStyle(.plain)
    }

    // MARK: - 今晚睡眠卡

    /// 期望就寝时间（"HH:mm"）↔ DatePicker 的换算。00:30 表示次日凌晨。
    private var desiredBedtimeBinding: Binding<Date> {
        Binding(
            get: {
                let parts = (sleepScheduler.desiredBedtimeHHmm ?? "23:00")
                    .split(separator: ":").compactMap { Int($0) }
                let hour = parts.count == 2 ? parts[0] : 23
                let minute = parts.count == 2 ? parts[1] : 0
                return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now
            },
            set: { date in
                let cal = Calendar.current
                sleepScheduler.desiredBedtimeHHmm = String(
                    format: "%02d:%02d",
                    cal.component(.hour, from: date),
                    cal.component(.minute, from: date)
                )
            }
        )
    }

    private var sleepTonightCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack {
                Label("今晚睡眠", systemImage: "moon.stars.fill")
                    .font(.headline)
                    .foregroundStyle(AppColor.text)
                Spacer()
                if let plan = sleepScheduler.tonightPlan {
                    sleepStatusPill(for: plan)
                }
            }

            // 通知权限被拒：诚实降级，不显示「已为你安排提醒」
            if sleepScheduler.notificationDenied {
                Text(SleepPlanCopy.notificationDeniedText())
                    .font(.footnote)
                    .foregroundStyle(AppColor.danger)
            }

            if let plan = sleepScheduler.tonightPlan {
                sleepPlanSummary(plan)
                sleepDebtAndLastNightRows(plan)
                sleepSkipControl(for: plan)

                if !sleepScheduler.hasDesiredBedtime {
                    Button {
                        showDesiredBedtimeSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "moon.zzz.fill")
                                .font(.caption)
                            Text("填写期望就寝时间，推荐会更贴合你的作息")
                                .font(.caption)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .foregroundStyle(AppColor.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("填写期望就寝时间")
                }

                // 「为什么是这个时间」：分钟数与正文同源，全部来自 plan 的真实字段
                let lines = SleepPlanCopy.reasonLines(for: plan)
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isSleepWhyExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text("为什么是这个时间")
                                    .font(.caption2.bold())
                                    .foregroundStyle(AppColor.secondaryText)
                                Image(systemName: isSleepWhyExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(AppColor.secondaryText)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(.isButton)

                        if isSleepWhyExpanded {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                                    HStack(alignment: .top, spacing: 6) {
                                        Circle()
                                            .fill(AppColor.secondaryText.opacity(0.5))
                                            .frame(width: 4, height: 4)
                                            .padding(.top, 6)
                                        Text(line)
                                            .font(.caption2)
                                            .foregroundStyle(AppColor.secondaryText)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .transition(.opacity)
                        }
                    }
                }
            } else {
                sleepEmptyState
            }
        }
        .padding(AppSpacing.md)
        .appCard()
        .sheet(isPresented: $showDesiredBedtimeSheet) {
            desiredBedtimeSheet
        }
    }

    /// `tonightPlan == nil` 的两种含义必须分开呈现：
    /// 「还在算」与「算完仍无结果」。以前一律显示「正在计算…」，用户看到的是
    /// 一张永远没有时间的卡（2026-12-04 反馈）。
    @ViewBuilder
    private var sleepEmptyState: some View {
        if sleepScheduler.hasAttemptedSync {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                Text("暂时算不出今晚的建议")
                    .font(.subheadline.bold())
                    .foregroundStyle(AppColor.text)
                Text("可能还没有足够的入睡记录，或健康数据暂时读不到。稍后再试一次即可。")
                    .font(.footnote)
                    .foregroundStyle(AppColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await sleepScheduler.syncSleepReminders() }
                } label: {
                    Label("重新计算", systemImage: "arrow.clockwise")
                        .font(.footnote.bold())
                }
                .buttonStyle(.bordered)
                .tint(AppColor.primary)
                .disabled(isSleepSkipBusy)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在结合你的作息计算今晚建议…")
                    .font(.footnote)
                    .foregroundStyle(AppColor.secondaryText)
            }
        }
    }

    /// 「今晚不提醒」的真按钮。
    ///
    /// 以前这里只有一个**状态胶囊**写着「今晚不提醒」，看起来像按钮但点了没有任何反应
    /// （2026-12-04 反馈）。现在：能提醒的夜晚给一个真按钮，点了立刻撤通知并把状态
    /// 切成「已关闭今晚的睡眠提醒」，同时给出「恢复提醒」的撤销出口。
    @ViewBuilder
    private func sleepSkipControl(for plan: SleepPlan) -> some View {
        if sleepScheduler.isTonightSkipped {
            HStack(spacing: 8) {
                Image(systemName: "bell.slash.fill")
                    .font(.caption)
                    .foregroundStyle(AppColor.secondaryText)
                Text("已关闭今晚的睡眠提醒")
                    .font(.footnote)
                    .foregroundStyle(AppColor.secondaryText)
                Spacer(minLength: 0)
                Button {
                    Task {
                        isSleepSkipBusy = true
                        await sleepScheduler.resumeTonight()
                        isSleepSkipBusy = false
                    }
                } label: {
                    Text("恢复提醒")
                        .font(.footnote.bold())
                }
                .buttonStyle(.bordered)
                .tint(AppColor.primary)
                .disabled(isSleepSkipBusy)
                .accessibilityLabel("恢复今晚的睡眠提醒")
            }
            .padding(.vertical, 2)
        } else if plan.outcome != .skipped {
            Button {
                Task {
                    isSleepSkipBusy = true
                    await sleepScheduler.skipTonight()
                    isSleepSkipBusy = false
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bell.slash")
                        .font(.caption)
                    Text("今晚不提醒")
                        .font(.footnote)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(AppColor.secondaryText)
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppColor.softFill(AppColor.secondaryText, opacity: 0.10),
                            in: RoundedRectangle(cornerRadius: AppRadius.small))
            }
            .buttonStyle(.plain)
            .disabled(isSleepSkipBusy)
            .accessibilityLabel("今晚不提醒")
            .accessibilityHint("关闭今晚的睡眠提醒，可随时恢复")
        }
    }

    @ViewBuilder
    private func sleepStatusPill(for plan: SleepPlan) -> some View {
        let (text, color): (String, Color) = {
            if sleepScheduler.isTonightSkipped {
                return ("已关闭提醒", AppColor.secondaryText)
            }
            switch plan.outcome {
            case .scheduled:
                return sleepScheduler.notificationDenied
                    ? ("通知未开启", AppColor.danger)
                    : ("已安排提醒", AppColor.success)
            case .immediate:
                return ("现在准备睡", AppColor.warning)
            case .skipped:
                // 两种跳过原因必须分开：以前一律写「今晚不提醒」，与按钮语义撞车
                return plan.isOutOfRange
                    ? ("作息超出范围", AppColor.secondaryText)
                    : ("已过就寝时间", AppColor.secondaryText)
            }
        }()
        Text(text)
            .font(.caption.bold())
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(AppColor.softFill(color), in: Capsule())
    }

    /// 「睡眠债」与「昨夜睡眠质量」两条**独立**指标行。
    ///
    /// 为什么必须分开：睡眠债是近 7 夜均值，昨夜质量是**这一夜**的事实。
    /// 只看均值时「昨晚只睡 4 小时但周均达标」会被完全糊掉（2026-12-04 反馈）。
    /// 两条文案都走 Core 的 `SleepPlanCopy`，App 不得自己拼数字。
    @ViewBuilder
    private func sleepDebtAndLastNightRows(_ plan: SleepPlan) -> some View {
        let debtLine = SleepPlanCopy.sleepDebtLine(for: plan)
        let qualityLine = SleepPlanCopy.lastNightQualityLine(for: plan)
        if debtLine != nil || qualityLine != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let debtLine {
                    sleepMetricRow(
                        icon: "chart.bar.fill",
                        title: "睡眠债",
                        detail: debtLine,
                        isWarning: (plan.sleepDebt?.debtMinutes ?? 0) > 0
                    )
                }
                if let qualityLine {
                    sleepMetricRow(
                        icon: "moon.zzz.fill",
                        title: "昨夜睡眠质量",
                        detail: qualityLine,
                        isWarning: plan.lastNightQuality?.needsEarlierBedtime ?? false
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func sleepMetricRow(icon: String, title: String, detail: String, isWarning: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(isWarning ? AppColor.warning : AppColor.feature)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2.bold())
                    .foregroundStyle(AppColor.text)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(AppColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            AppColor.softFill(isWarning ? AppColor.warning : AppColor.secondaryText,
                              opacity: isWarning ? 0.10 : 0.06),
            in: RoundedRectangle(cornerRadius: AppRadius.small)
        )
    }

    /// 卡片主句。**任何 outcome 都要给出时刻**——`skipped` 时读
    /// `plan.displayBedtimeOffset`（回落到基准），避免「今晚睡眠卡没有时间」。
    @ViewBuilder
    private func sleepPlanSummary(_ plan: SleepPlan) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.md) {
            VStack(spacing: 2) {
                Text(SleepNightNormalizer.hourMinute(offset: plan.displayBedtimeOffset))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    // 右侧正文很长，HStack 会挤压左侧固定宽度块，把 "02:30" 截成 "02:…"。
                    // 布局优先级 + 缩放兜底保证五个字符（HH:mm）永远完整可见。
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(plan.outcome == .skipped ? AppColor.secondaryText : AppColor.feature)
                Text(plan.outcome == .skipped ? "你的作息时刻" : "建议就寝")
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(AppColor.secondaryText)
            }
            .frame(width: 104, height: 60)
            .layoutPriority(1)
            .background(AppColor.softFill(plan.outcome == .skipped ? AppColor.secondaryText : AppColor.feature,
                                          opacity: 0.08),
                        in: RoundedRectangle(cornerRadius: AppRadius.card))

            VStack(alignment: .leading, spacing: 4) {
                Text(sleepHeadline(for: plan))
                    .font(.subheadline.bold())
                    .foregroundStyle(sleepHeadlineColor(for: plan))
                    .fixedSize(horizontal: false, vertical: true)
                Text(SleepPlanCopy.body(for: plan))
                    .font(.caption)
                    .foregroundStyle(AppColor.secondaryText)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)

                if let onset = sleepScheduler.lastNightSleepOnset {
                    let cal = Calendar.current
                    let h = cal.component(.hour, from: onset)
                    let m = cal.component(.minute, from: onset)
                    HStack(spacing: 4) {
                        Image(systemName: "bed.double.fill")
                            .font(.caption2)
                            .foregroundStyle(AppColor.feature)
                        Text("昨夜入睡时刻：\(String(format: "%02d:%02d", h, m))")
                            .font(.caption2)
                            .foregroundStyle(AppColor.secondaryText)
                        if let totalH = sleepScheduler.lastNightTotalSleepHours, totalH > 0 {
                            Text("· 总睡眠 \(String(format: "%.1f", totalH))h")
                                .font(.caption2)
                                .foregroundStyle(AppColor.secondaryText)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func sleepHeadline(for plan: SleepPlan) -> String {
        if sleepScheduler.isTonightSkipped {
            return "今晚不再提醒你"
        }
        switch plan.outcome {
        case .skipped:
            return plan.isOutOfRange
                ? "你的作息超出提醒范围（21:30–01:30）"
                : "今晚已过建议就寝时间"
        case .immediate:
            return "提醒时刻已过，现在就准备睡吧"
        case .scheduled:
            if sleepScheduler.notificationDenied {
                return "通知未开启，今晚不会提醒你"
            }
            if let fire = plan.fireOffset {
                return "将在 \(SleepNightNormalizer.hourMinute(offset: fire)) 提醒你准备（提前 \(plan.effectiveWindDownMinutes) 分钟）"
            }
            return "今晚按建议时刻就寝"
        }
    }

    private func sleepHeadlineColor(for plan: SleepPlan) -> Color {
        if sleepScheduler.isTonightSkipped { return AppColor.secondaryText }
        switch plan.outcome {
        case .immediate: return AppColor.warning
        case .skipped: return AppColor.text
        case .scheduled: return sleepScheduler.notificationDenied ? AppColor.danger : AppColor.text
        }
    }

    private var desiredBedtimeSheet: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("期望就寝时间", selection: desiredBedtimeBinding, displayedComponents: .hourAndMinute)
                } footer: {
                    Text("作为推荐的长期锚点：单晚调整不会偏离它超过 ±60 分钟，防止提醒把作息越带越偏。凌晨时间请选 00:30 这类次日时刻。")
                }
            }
            .navigationTitle("期望就寝时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        showDesiredBedtimeSheet = false
                        Task { await sleepScheduler.syncSleepReminders() }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 状态卡

    @ViewBuilder
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "heart.text.square.fill")
                    .foregroundStyle(AppColor.feature)
                Text("Apple 健康")
                    .font(.headline)
                Spacer()
                if health.isLoading {
                    ProgressView()
                }
            }

            switch currentState {
            case .notDetermined:
                Text("尚未连接「健康」。连接后可读取步数、运动能量、饮水与睡眠，让打卡页显示真实数值。")
                    .font(.footnote)
                    .foregroundStyle(AppColor.secondaryText)
                Button {
                    Task {
                        await health.requestAuthorization()
                        await health.refreshToday()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "link")
                        Text("连接 Apple 健康")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

            case .requestedNoData:
                if health.isLoading {
                    Text("正在从 Apple「健康」同步今日数据…")
                        .font(.footnote)
                        .foregroundStyle(AppColor.secondaryText)
                } else if health.hasEverConnected {
                    Text("已连接 Apple 健康，今日暂未同步到新记录（随身携带 iPhone 或佩戴 Apple Watch 即可自动产生步数与活力指标）。")
                        .font(.footnote)
                        .foregroundStyle(AppColor.secondaryText)
                } else {
                    Text("已向系统申请健康权限。若刚刚已在系统弹窗中允许，稍后产生步数或佩戴手表后将自动同步；若此前未开启，可前往系统「健康」或「设置」确认授权。")
                        .font(.footnote)
                        .foregroundStyle(AppColor.secondaryText)
                }
                HStack(spacing: AppSpacing.sm) {
                    Button {
                        Task {
                            await health.refreshToday()
                        }
                    } label: {
                        Label("立即刷新", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    Button("打开「健康」") { openHealthApp() }
                        .buttonStyle(.bordered)
                }
                .font(.footnote)

            case .hasData:
                Text("正在显示「健康」中的今日数据。数据只在本机读取，不会离开这台设备。")
                    .font(.footnote)
                    .foregroundStyle(AppColor.secondaryText)
            }
        }
        .padding(AppSpacing.md)
        .appCard()
    }

    /// 把「是否请求过」与「是否有数据」合成一个可展示的三态。
    private enum DisplayState {
        case notDetermined
        case requestedNoData
        case hasData
    }

    private var currentState: DisplayState {
        if health.snapshot?.readState == .hasData { return .hasData }
        if health.hasEverConnected || health.hasRequestedAuthorization || health.snapshot != nil {
            return .requestedNoData
        }
        return .notDetermined
    }

    private var unavailableCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Label("此设备不支持健康数据", systemImage: "iphone.slash")
                .font(.headline)
                .foregroundStyle(AppColor.warning)
            Text("iPad 等设备上没有「健康」数据源，本页无法展示任何数值。其它功能不受影响。")
                .font(.footnote)
                .foregroundStyle(AppColor.secondaryText)
        }
        .padding(AppSpacing.md)
        .appCard()
    }

    private func openHealthApp() {
        // 「健康」App 的 URL scheme 在部分系统版本上不可用，失败时静默降级
        if let url = URL(string: "x-apple-health://") {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - 指标卡

    private var metricCards: some View {
        // 健康数据读不到时用空快照兜底：所有指标落到 .noData。
        // 既不会强解包崩溃，也不会把「没读到」渲染成 0 步这类精确假值。
        let snapshot = effectiveSnapshot ?? health.snapshot
            ?? HealthDaySnapshot(day: .now, values: [:])
        let progresses = HealthMetrics.progress(for: snapshot, goals: goals)
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: AppSpacing.md),
                                  GridItem(.flexible(), spacing: AppSpacing.md)],
                          spacing: AppSpacing.md) {
            ForEach(progresses, id: \.goal.kind) { progress in
                metricCard(progress)
            }
        }
    }

    @ViewBuilder
    private func metricCard(_ progress: HealthGoalProgress) -> some View {
        let content = metricCardContent(progress)
        if progress.goal.kind == .dietaryWater {
            NavigationLink {
                WaterTrackerView()
            } label: {
                content
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }

    private func metricCardContent(_ progress: HealthGoalProgress) -> some View {
        let kind = progress.goal.kind
        let tint: Color = switch progress.status {
        case .achieved: AppColor.success
        case .notAchieved: AppColor.info
        case .noData: AppColor.secondaryText
        }

        return VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.xs) {
                Image(systemName: kind.iconName)
                    .foregroundStyle(tint)
                Text(kind.displayName)
                    .font(.caption)
                    .foregroundStyle(AppColor.secondaryText)
                Spacer()
                if progress.status == .achieved {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(AppColor.success)
                        .accessibilityLabel("已达标")
                }
            }

            // 无数据时显示占位文案，**不显示 0**——那会造成「今天走了 0 步」的假象
            if let actual = progress.actual {
                Text(HealthMetrics.format(actual, for: kind))
                    .font(.title3.bold())
                    .foregroundStyle(AppColor.text)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            } else {
                Text("暂无数据")
                    .font(.title3.bold())
                    .foregroundStyle(AppColor.secondaryText)
            }

            ProgressView(value: progress.ratio)
                .tint(tint)

            Text(subtitle(for: progress))
                .font(.caption2)
                .foregroundStyle(AppColor.secondaryText)
                .lineLimit(2)
        }
        .padding(AppSpacing.md)
        .appCard()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kind.displayName)，\(accessibilityText(for: progress))")
    }

    private func subtitle(for progress: HealthGoalProgress) -> String {
        switch progress.status {
        case .achieved:
            return "目标 \(HealthMetrics.format(progress.goal.target, for: progress.goal.kind))"
        case .notAchieved:
            return "目标 \(HealthMetrics.format(progress.goal.target, for: progress.goal.kind))"
        case .noData:
            return "未读取到数据"
        }
    }

    private func accessibilityText(for progress: HealthGoalProgress) -> String {
        switch progress.status {
        case .achieved:
            return "已达标"
        case .notAchieved:
            return "未达标"
        case .noData:
            return "暂无数据"
        }
    }

    // MARK: - 综合活力卡

    private func vitalityScoreCard(_ vitality: VitalityEvaluation) -> some View {
        let levelColor: Color = switch vitality.level {
        case .peak: AppColor.warning
        case .good: AppColor.success
        case .balanced: AppColor.info
        case .low: .yellow
        case .exhausted: AppColor.danger
        }

        return VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack {
                Label("活力指数", systemImage: "bolt.heart.fill")
                    .font(.headline)
                    .foregroundStyle(AppColor.text)
                Spacer()
                Text(vitality.level.badge)
                    .font(.caption.bold())
                    .foregroundStyle(levelColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppColor.softFill(levelColor), in: Capsule())
            }

            // 核心数值与极简摘要
            HStack(spacing: AppSpacing.md) {
                VStack(spacing: 2) {
                    Text("\(vitality.score)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(levelColor)
                    Text("满分 100")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AppColor.secondaryText)
                }
                .frame(width: 68, height: 56)
                .background(AppColor.softFill(levelColor, opacity: 0.08), in: RoundedRectangle(cornerRadius: AppRadius.card))

                Text(vitality.summary)
                    .font(.subheadline)
                    .foregroundStyle(AppColor.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }

            // 关键指标摘要（2列紧凑胶囊卡）
            if !vitality.highlights.isEmpty {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: AppSpacing.sm), GridItem(.flexible(), spacing: AppSpacing.sm)],
                    spacing: AppSpacing.sm
                ) {
                    ForEach(vitality.highlights) { h in
                        vitalityHighlightTile(h)
                    }
                }
            }

            // 调养建议：轻量收折，按需展开
            if !vitality.suggestion.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isVitalitySuggestionExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "lightbulb.fill")
                                .font(.caption2)
                                .foregroundStyle(AppColor.warning)
                            Text(isVitalitySuggestionExpanded ? "收起调养建议" : "查看生活调养建议")
                                .font(.caption2.bold())
                                .foregroundStyle(AppColor.secondaryText)
                            Image(systemName: isVitalitySuggestionExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(AppColor.secondaryText)
                        }
                    }
                    .buttonStyle(.plain)

                    if isVitalitySuggestionExpanded {
                        Text(vitality.suggestion)
                            .font(.caption)
                            .foregroundStyle(AppColor.secondaryText)
                            .lineSpacing(3)
                            .padding(AppSpacing.sm)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppRadius.chip))
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        }
        .padding(AppSpacing.md)
        .appCard()
    }

    private func vitalityHighlightTile(_ h: VitalityHighlight) -> some View {
        HStack(spacing: AppSpacing.xs) {
            Image(systemName: h.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(h.isPositive ? AppColor.success : AppColor.warning)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(h.title)
                    .font(.caption2)
                    .foregroundStyle(AppColor.secondaryText)
                Text(h.valueText)
                    .font(.caption.bold())
                    .foregroundStyle(AppColor.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppRadius.chip))
    }

    // MARK: - 能量与身体耗能

    private var energyAndWorkoutSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Text("能量消耗与健身")
                .font(.subheadline.bold())
                .foregroundStyle(AppColor.text)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: AppSpacing.md),
                                GridItem(.flexible(), spacing: AppSpacing.md)],
                      spacing: AppSpacing.md) {
                if let resting = health.snapshot?.restingEnergy {
                    statBox(title: "静息能量", value: HealthMetrics.format(resting, for: .restingEnergy), icon: "bolt.heart.fill", tint: .indigo)
                }
                if let total = health.snapshot?.totalEnergyBurned {
                    statBox(title: "身体总耗能", value: "\(Int(total.rounded())) 千卡", icon: "flame.fill", tint: .orange)
                }
            }

            if let workout = health.snapshot?.workoutSummary, workout.count > 0 {
                HStack(spacing: AppSpacing.sm) {
                    Image(systemName: "figure.run.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("健身记录")
                            .font(.caption.bold())
                            .foregroundStyle(AppColor.text)
                        Text(workout.summaryText)
                            .font(.caption2)
                            .foregroundStyle(AppColor.secondaryText)
                    }
                    Spacer()
                }
                .padding(AppSpacing.sm)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppRadius.medium))
            }
        }
        .padding(AppSpacing.md)
        .appCard()
    }

    // MARK: - 生命体征

    private var vitalSignsSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Text("生命体征与生理指标")
                .font(.subheadline.bold())
                .foregroundStyle(AppColor.text)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: AppSpacing.md),
                                GridItem(.flexible(), spacing: AppSpacing.md)],
                      spacing: AppSpacing.md) {
                if let hrv = health.snapshot?.heartRateVariability {
                    statBox(title: "心率变异性(HRV)", value: HealthMetrics.format(hrv, for: .heartRateVariability), icon: "waveform.path.ecg", tint: .purple)
                }
                if let restingHr = health.snapshot?.restingHeartRate {
                    statBox(title: "静息心率", value: HealthMetrics.format(restingHr, for: .restingHeartRate), icon: "heart.circle.fill", tint: .pink)
                }
                if let hr = health.snapshot?.heartRate {
                    statBox(title: "心率", value: HealthMetrics.format(hr, for: .heartRate), icon: "heart.fill", tint: .red)
                }
                if let onset = health.snapshot?.sleepOnset ?? sleepScheduler.lastNightSleepOnset {
                    let cal = Calendar.current
                    let h = cal.component(.hour, from: onset)
                    let m = cal.component(.minute, from: onset)
                    statBox(title: "入睡起始时刻", value: String(format: "%02d:%02d", h, m), icon: "moon.stars.fill", tint: .indigo)
                }
                if let rem = health.snapshot?.sleepREM {
                    statBox(title: "REM 快速眼动", value: HealthMetrics.format(rem, for: .sleepREM), icon: "brain.head.profile", tint: .indigo)
                }
                if let deep = health.snapshot?.sleepDeep {
                    statBox(title: "深度睡眠", value: HealthMetrics.format(deep, for: .sleepDeep), icon: "moon.zzz.fill", tint: .blue)
                }
                if let ox = health.snapshot?.bloodOxygen {
                    statBox(title: "血氧饱和度", value: HealthMetrics.format(ox, for: .bloodOxygen), icon: "lungs.fill", tint: .cyan)
                }
                if let temp = health.snapshot?.bodyTemperature {
                    statBox(title: "体温", value: HealthMetrics.format(temp, for: .bodyTemperature), icon: "thermometer.medium", tint: .orange)
                }
                if let speed = health.snapshot?.walkingSpeed {
                    statBox(title: "步行速度", value: HealthMetrics.format(speed, for: .walkingSpeed), icon: "figure.walk.motion", tint: .green)
                }
                if let resp = health.snapshot?.respiratoryRate {
                    statBox(title: "呼吸频率", value: HealthMetrics.format(resp, for: .respiratoryRate), icon: "wind", tint: .teal)
                }
            }
        }
        .padding(AppSpacing.md)
        .appCard()
    }

    // MARK: - 愉悦指数卡

    private struct PleasureHighlightTileItem: Identifiable {
        let id: String
        let icon: String
        let title: String
        let valueText: String
        let isPositive: Bool
    }

    private func pleasureHighlights(for eval: PleasureIndexEvaluation) -> [PleasureHighlightTileItem] {
        var items: [PleasureHighlightTileItem] = []

        // 1. 压力负荷
        items.append(PleasureHighlightTileItem(
            id: "stress",
            icon: "gauge.with.needle.fill",
            title: "压力负荷",
            valueText: "\(eval.stressScore)% · \(eval.stressLevel.rawValue)",
            isPositive: eval.stressScore <= 50
        ))

        // 2. 自主神经
        items.append(PleasureHighlightTileItem(
            id: "autonomic",
            icon: "figure.mind.and.body",
            title: "自主神经",
            valueText: eval.autonomicBalance.rawValue,
            isPositive: eval.autonomicBalance != .sympatheticDominant
        ))

        // 3. 心率变异性 / 静息心率
        let hrvDetail = eval.details.first(where: { $0.title.contains("HRV") || $0.title.contains("变异") })
        if let hrv = hrvDetail {
            items.append(PleasureHighlightTileItem(
                id: "hrv",
                icon: "heart.fill",
                title: "心率变异性",
                valueText: hrv.valueText,
                isPositive: hrv.isPositive
            ))
        } else if let rhr = eval.details.first(where: { $0.title.contains("静息") }) {
            items.append(PleasureHighlightTileItem(
                id: "rhr",
                icon: "heart.circle.fill",
                title: "静息心率",
                valueText: rhr.valueText,
                isPositive: rhr.isPositive
            ))
        }

        // 4. 睡眠 / 情绪修复。
        //    注意与活力卡去重：活力卡已展示「睡眠恢复 X 小时」，这里优先 REM；
        //    无 REM 只有时长兜底时改叫「睡眠情绪储备」——同一数值不该两张卡同名再放一遍。
        let sleepDetail = eval.details.first(where: { $0.title.contains("REM") })
            ?? eval.details.first(where: { $0.title.contains("睡眠") })
        if let sleep = sleepDetail {
            items.append(PleasureHighlightTileItem(
                id: "sleep",
                icon: sleep.title.contains("REM") ? "moon.stars.fill" : "sparkles",
                title: sleep.title.contains("REM") ? "REM情绪修复" : "睡眠情绪储备",
                valueText: sleep.valueText,
                isPositive: sleep.isPositive
            ))
        }

        // 补齐至 4 项（保持与活力指数卡一致的 2x2 极简布局）。
        // 跳过与活力卡重复的心率/睡眠时长原始条目，优先补 REM/深度睡眠等情绪修复向指标。
        if items.count < 4 {
            let preferred = eval.details.filter { $0.title.contains("REM") || $0.title.contains("深度") }
            for d in preferred {
                guard items.count < 4 else { break }
                if items.contains(where: { $0.id == d.id || $0.title == d.title }) { continue }
                items.append(PleasureHighlightTileItem(
                    id: d.id,
                    icon: d.title.contains("深度") ? "bed.double.fill" : "moon.stars.fill",
                    title: d.title.contains("深度") ? "深度睡眠" : d.title,
                    valueText: d.valueText,
                    isPositive: d.isPositive
                ))
            }
            for d in eval.details {
                guard items.count < 4 else { break }
                if items.contains(where: { $0.id == d.id || $0.title == d.title }) { continue }
                // 心率类与睡眠时长类不补：活力卡/生命体征区已展示，避免同一数值重复出现
                if d.title.contains("心率") && !d.title.contains("变异") { continue }
                if d.title.contains("睡眠时长") { continue }
                items.append(PleasureHighlightTileItem(
                    id: d.id,
                    icon: "sparkles",
                    title: d.title,
                    valueText: d.valueText,
                    isPositive: d.isPositive
                ))
            }
        }

        return items
    }

    private func pleasureScoreCard(_ eval: PleasureIndexEvaluation) -> some View {
        let stateColor: Color = switch eval.state {
        case .euphoric: AppColor.success
        case .serene: AppColor.info
        case .strained: AppColor.warning
        case .fatigued: .orange
        case .overloaded: AppColor.danger
        }

        let highlights = pleasureHighlights(for: eval)

        return VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack {
                Label("愉悦指数", systemImage: "heart.text.square.fill")
                    .font(.headline)
                    .foregroundStyle(AppColor.text)
                Spacer()
                Text(eval.state.badge)
                    .font(.caption.bold())
                    .foregroundStyle(stateColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppColor.softFill(stateColor), in: Capsule())
            }

            // 核心数值与极简摘要
            HStack(spacing: AppSpacing.md) {
                VStack(spacing: 2) {
                    Text("\(eval.pleasureScore)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(stateColor)
                    Text("满分 100")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AppColor.secondaryText)
                }
                .frame(width: 68, height: 56)
                .background(AppColor.softFill(stateColor, opacity: 0.08), in: RoundedRectangle(cornerRadius: AppRadius.card))

                Text(eval.summary)
                    .font(.subheadline)
                    .foregroundStyle(AppColor.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }

            // 关键指标摘要（2列紧凑胶囊卡，参考活力指数卡布局）
            if !highlights.isEmpty {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: AppSpacing.sm), GridItem(.flexible(), spacing: AppSpacing.sm)],
                    spacing: AppSpacing.sm
                ) {
                    ForEach(highlights) { h in
                        pleasureHighlightTile(h)
                    }
                }
            }

            // 身心关怀建议：轻量收折，按需展开
            if !eval.advice.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isPleasureAdviceExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.caption2)
                                .foregroundStyle(AppColor.primary)
                            Text(isPleasureAdviceExpanded ? "收起减压建议" : "查看身心减压建议")
                                .font(.caption2.bold())
                                .foregroundStyle(AppColor.secondaryText)
                            Image(systemName: isPleasureAdviceExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(AppColor.secondaryText)
                        }
                    }
                    .buttonStyle(.plain)

                    if isPleasureAdviceExpanded {
                        Text(eval.advice)
                            .font(.caption)
                            .foregroundStyle(AppColor.secondaryText)
                            .lineSpacing(3)
                            .padding(AppSpacing.sm)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppRadius.chip))
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        }
        .padding(AppSpacing.md)
        .appCard()
    }

    private func pleasureHighlightTile(_ h: PleasureHighlightTileItem) -> some View {
        HStack(spacing: AppSpacing.xs) {
            Image(systemName: h.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(h.isPositive ? AppColor.success : AppColor.warning)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(h.title)
                    .font(.caption2)
                    .foregroundStyle(AppColor.secondaryText)
                Text(h.valueText)
                    .font(.caption.bold())
                    .foregroundStyle(AppColor.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppRadius.chip))
    }

    private func statBox(title: String, value: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .font(.caption)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(AppColor.secondaryText)
            }
            Text(value)
                .font(.headline.bold())
                .foregroundStyle(AppColor.text)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
        }
        .padding(AppSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppRadius.medium))
    }

    // MARK: - 与本地打卡待办的关联

    /// 把健康侧数值与本地三类打卡待办放在一起看：
    /// 让人知道「今天已经走了 8000 步」时，手动打卡就有了真实依据。
    private var todoCorrelationSection: some View {
        let items: [(HealthRelatedTodoType, HealthGoalProgress)] = HealthRelatedTodoType.allCases.compactMap { type in
            guard let snapshot = effectiveSnapshot ?? health.snapshot,
                  let progress = HealthMetrics.progress(for: type, snapshot: snapshot, goals: goals) else {
                return nil
            }
            return (type, progress)
        }
        let achievedCount = items.filter { $0.1.status == .achieved }.count

        return VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack {
                Label("健康目标与打卡协同", systemImage: "checklist.checked")
                    .font(.subheadline.bold())
                    .foregroundStyle(AppColor.text)
                Spacer()
                Text("已达标 \(achievedCount)/\(items.count)")
                    .font(.caption2.bold())
                    .foregroundStyle(achievedCount == items.count && !items.isEmpty ? AppColor.success : AppColor.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        AppColor.softFill(achievedCount == items.count && !items.isEmpty ? AppColor.success : AppColor.primary),
                        in: Capsule()
                    )
            }

            VStack(spacing: AppSpacing.sm) {
                ForEach(items, id: \.0) { todoType, progress in
                    todoCorrelationTile(todoType: todoType, progress: progress)
                }
            }
        }
        .padding(AppSpacing.md)
        .appCard()
    }

    private func todoCorrelationTile(todoType: HealthRelatedTodoType, progress: HealthGoalProgress) -> some View {
        let tint = correlationTint(for: todoType)

        return VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: AppRadius.chip)
                        .fill(AppColor.softFill(tint))
                        .frame(width: 34, height: 34)
                    Image(systemName: icon(for: todoType))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(todoType.displayName)
                        .font(.subheadline.bold())
                        .foregroundStyle(AppColor.text)

                    Group {
                        if let actual = progress.actual {
                            Text("当前 \(HealthMetrics.format(actual, for: progress.goal.kind)) / 目标 \(HealthMetrics.format(progress.goal.target, for: progress.goal.kind))")
                        } else {
                            Text("目标 \(HealthMetrics.format(progress.goal.target, for: progress.goal.kind)) · 今日暂未记录")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(AppColor.secondaryText)
                }

                Spacer()

                correlationStatusBadge(for: progress, tint: tint)
            }

            // 进度条
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(.systemFill))
                        .frame(height: 6)
                    Capsule()
                        .fill(progress.status == .achieved ? AppColor.success : tint)
                        .frame(width: max(proxy.size.width * CGFloat(progress.ratio), progress.ratio > 0 ? 6 : 0), height: 6)
                }
            }
            .frame(height: 6)
        }
        .padding(AppSpacing.sm)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppRadius.card))
    }

    @ViewBuilder
    private func correlationStatusBadge(for progress: HealthGoalProgress, tint: Color) -> some View {
        switch progress.status {
        case .achieved:
            HStack(spacing: 3) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                Text("已达标")
                    .font(.caption2.bold())
            }
            .foregroundStyle(AppColor.success)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(AppColor.softFill(AppColor.success), in: Capsule())
        case .notAchieved:
            if let actual = progress.actual {
                let remaining = max(progress.goal.target - actual, 0)
                Text("还差 \(HealthMetrics.format(remaining, for: progress.goal.kind))")
                    .font(.caption2.bold())
                    .foregroundStyle(tint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(AppColor.softFill(tint), in: Capsule())
            } else {
                Text("未开始")
                    .font(.caption2)
                    .foregroundStyle(AppColor.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(.systemFill), in: Capsule())
            }
        case .noData:
            Text("暂无数据")
                .font(.caption2)
                .foregroundStyle(AppColor.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color(.systemFill), in: Capsule())
        }
    }

    private func correlationTint(for todoType: HealthRelatedTodoType) -> Color {
        switch todoType {
        case .exercise: return AppColor.success
        case .hydration: return AppColor.info
        case .sleep: return .indigo
        }
    }

    private func icon(for todoType: HealthRelatedTodoType) -> String {
        switch todoType {
        case .exercise: return "figure.run"
        case .hydration: return "drop.fill"
        case .sleep: return "bed.double.fill"
        }
    }
}
