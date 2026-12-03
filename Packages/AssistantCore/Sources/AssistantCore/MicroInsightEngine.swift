import Foundation

// MARK: - 即时微洞察引擎（纯逻辑，零推理延迟，可独立单测）

/// 微洞察所属业务域（第 1 周先落地记账与饮食）
public enum MicroInsightDomain: String, Codable, Sendable, Equatable {
    case expense
    case food
}

/// 搭子语气（与 App 侧 `CompanionPersonaType.rawValue` 严格对齐）
public enum MicroInsightPersona: String, CaseIterable, Codable, Sendable, Equatable {
    case warmRoommate = "warm_roommate"
    case wittyMentor = "witty_mentor"
    case zenMaster = "zen_master"

    public init(rawValueOrDefault raw: String?) {
        if let raw, let parsed = MicroInsightPersona(rawValue: raw) {
            self = parsed
        } else {
            self = .warmRoommate
        }
    }
}

/// 记账微洞察输入快照（纯数据）
public struct ExpenseMicroInsightInput: Equatable, Sendable {
    public let amount: Double
    public let isIncome: Bool
    public let title: String
    public let todayExpenseCount: Int
    public let todayTotalExpense: Double
    public let isBudgetEnabled: Bool
    public let safeToSpendToday: Double
    public let isTodayOverspent: Bool

    public init(
        amount: Double,
        isIncome: Bool,
        title: String,
        todayExpenseCount: Int,
        todayTotalExpense: Double,
        isBudgetEnabled: Bool,
        safeToSpendToday: Double,
        isTodayOverspent: Bool
    ) {
        self.amount = amount
        self.isIncome = isIncome
        self.title = title
        self.todayExpenseCount = todayExpenseCount
        self.todayTotalExpense = todayTotalExpense
        self.isBudgetEnabled = isBudgetEnabled
        self.safeToSpendToday = safeToSpendToday
        self.isTodayOverspent = isTodayOverspent
    }
}

/// 饮食微洞察输入快照（仅引用可算数据，不做营养好坏评价）
public struct FoodMicroInsightInput: Equatable, Sendable {
    public let foodName: String
    public let calories: Double
    public let todayRecordCount: Int
    public let todayTotalCalories: Double

    public init(
        foodName: String,
        calories: Double,
        todayRecordCount: Int,
        todayTotalCalories: Double
    ) {
        self.foodName = foodName
        self.calories = calories
        self.todayRecordCount = todayRecordCount
        self.todayTotalCalories = todayTotalCalories
    }
}

/// 频控与 3 天文案去重状态（由 App 侧持久化到 UserDefaults）
public struct MicroInsightHistoryState: Codable, Equatable, Sendable {
    /// 当天日期键（yyyy-MM-dd）
    public var dayKey: String
    /// 当天已触发次数
    public var dailyCount: Int
    /// 模板 ID → 最近一次展示时间戳
    public var lastUsedByTemplateID: [String: Date]

    public init(
        dayKey: String = "",
        dailyCount: Int = 0,
        lastUsedByTemplateID: [String: Date] = [:]
    ) {
        self.dayKey = dayKey
        self.dailyCount = dailyCount
        self.lastUsedByTemplateID = lastUsedByTemplateID
    }
}

/// 单次微洞察产出
public struct MicroInsightResult: Equatable, Sendable {
    public let domain: MicroInsightDomain
    public let templateID: String
    public let text: String
    public let updatedState: MicroInsightHistoryState

    public init(
        domain: MicroInsightDomain,
        templateID: String,
        text: String,
        updatedState: MicroInsightHistoryState
    ) {
        self.domain = domain
        self.templateID = templateID
        self.text = text
        self.updatedState = updatedState
    }
}

/// 即时微洞察纯逻辑引擎：
/// - 每类场景提供 6 条文案变体（满足 5~8 条要求）
/// - 同一模板 3 天内不重复
/// - 每日最多触发 `dailyCap` 次（默认 6 次），超限回落为 nil（简洁回执）
/// - 语气只表扬/接住，不批评；饮食类只引用可算数值，不做营养评价
public enum MicroInsightEngine {

    public static let defaultDailyCap: Int = 6
    public static let deduplicationDays: Int = 3

    // MARK: - 记账微洞察

    public static func generateExpenseInsight(
        input: ExpenseMicroInsightInput,
        persona: MicroInsightPersona,
        state: MicroInsightHistoryState,
        dailyCap: Int = defaultDailyCap,
        now: Date = .now,
        calendar: Calendar = .current,
        selectionSeed: Int? = nil
    ) -> MicroInsightResult? {
        guard canTriggerToday(state: state, dailyCap: dailyCap, now: now, calendar: calendar) else {
            return nil
        }

        let templates: [(id: String, text: String)]
        let amountText = formatAmount(input.amount)
        let todayTotalText = formatAmount(input.todayTotalExpense)
        let safeText = formatAmount(max(0, input.safeToSpendToday))
        let count = max(1, input.todayExpenseCount)

        if input.isIncome {
            templates = incomeTemplates(persona: persona, amountText: amountText)
        } else if input.isBudgetEnabled {
            if input.isTodayOverspent || input.safeToSpendToday <= 0 {
                templates = budgetDepletedTemplates(persona: persona, amountText: amountText, count: count)
            } else {
                templates = budgetComfortableTemplates(
                    persona: persona,
                    amountText: amountText,
                    safeText: safeText,
                    count: count
                )
            }
        } else {
            templates = noBudgetExpenseTemplates(
                persona: persona,
                amountText: amountText,
                todayTotalText: todayTotalText,
                count: count
            )
        }

        return pickAndAdvance(
            domain: .expense,
            templates: templates,
            state: state,
            now: now,
            calendar: calendar,
            selectionSeed: selectionSeed
        )
    }

    // MARK: - 饮食微洞察

    public static func generateFoodInsight(
        input: FoodMicroInsightInput,
        persona: MicroInsightPersona,
        state: MicroInsightHistoryState,
        dailyCap: Int = defaultDailyCap,
        now: Date = .now,
        calendar: Calendar = .current,
        selectionSeed: Int? = nil
    ) -> MicroInsightResult? {
        guard canTriggerToday(state: state, dailyCap: dailyCap, now: now, calendar: calendar) else {
            return nil
        }

        let kcal = Int(max(0, input.calories).rounded())
        let totalKcal = Int(max(0, input.todayTotalCalories).rounded())
        let count = max(1, input.todayRecordCount)

        let templates: [(id: String, text: String)]
        if count <= 1 {
            templates = firstFoodTemplates(persona: persona, kcal: kcal)
        } else {
            templates = multiFoodTemplates(persona: persona, kcal: kcal, count: count, totalKcal: totalKcal)
        }

        return pickAndAdvance(
            domain: .food,
            templates: templates,
            state: state,
            now: now,
            calendar: calendar,
            selectionSeed: selectionSeed
        )
    }

    // MARK: - 频控与 3 天去重

    public static func canTriggerToday(
        state: MicroInsightHistoryState,
        dailyCap: Int,
        now: Date,
        calendar: Calendar
    ) -> Bool {
        guard dailyCap > 0 else { return false }
        let todayKey = makeDayKey(now, calendar: calendar)
        if state.dayKey != todayKey {
            return true
        }
        return state.dailyCount < dailyCap
    }

    private static func pickAndAdvance(
        domain: MicroInsightDomain,
        templates: [(id: String, text: String)],
        state: MicroInsightHistoryState,
        now: Date,
        calendar: Calendar,
        selectionSeed: Int?
    ) -> MicroInsightResult? {
        guard !templates.isEmpty else { return nil }

        let cutoff = calendar.date(byAdding: .day, value: -deduplicationDays, to: now) ?? now.addingTimeInterval(-Double(deduplicationDays) * 86_400)

        let freshCandidates = templates.filter { candidate in
            guard let lastUsed = state.lastUsedByTemplateID[candidate.id] else { return true }
            return lastUsed <= cutoff
        }

        let chosen: (id: String, text: String)
        if !freshCandidates.isEmpty {
            let seed = abs(selectionSeed ?? Int(now.timeIntervalSince1970))
            chosen = freshCandidates[seed % freshCandidates.count]
        } else {
            // 兜底：若 3 天内全部用过，选最久未用的一条，保证不返回空也不连续撞车
            chosen = templates.min { lhs, rhs in
                let lDate = state.lastUsedByTemplateID[lhs.id] ?? .distantPast
                let rDate = state.lastUsedByTemplateID[rhs.id] ?? .distantPast
                return lDate < rDate
            } ?? templates[0]
        }

        let todayKey = makeDayKey(now, calendar: calendar)
        var nextState = state
        if nextState.dayKey == todayKey {
            nextState.dailyCount += 1
        } else {
            nextState.dayKey = todayKey
            nextState.dailyCount = 1
        }

        // 清理超过 14 天的陈旧模板记录，防止字典无限增长
        let pruneCutoff = calendar.date(byAdding: .day, value: -14, to: now) ?? now.addingTimeInterval(-14 * 86_400)
        nextState.lastUsedByTemplateID = nextState.lastUsedByTemplateID.filter { $0.value >= pruneCutoff }
        nextState.lastUsedByTemplateID[chosen.id] = now

        return MicroInsightResult(
            domain: domain,
            templateID: chosen.id,
            text: chosen.text,
            updatedState: nextState
        )
    }

    public static func makeDayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 0
        let m = comps.month ?? 0
        let d = comps.day ?? 0
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func formatAmount(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.01 {
            return String(format: "%.0f", value.rounded())
        }
        return String(format: "%.1f", value)
    }

    // MARK: - 记账文案池（每场景 6 条变体，只表扬/接住，不批评）

    private static func incomeTemplates(persona: MicroInsightPersona, amountText: String) -> [(String, String)] {
        switch persona {
        case .warmRoommate:
            return [
                ("exp_inc_w1", "进账 ¥\(amountText) 啦，辛苦攒下的小确幸稳稳落袋~"),
                ("exp_inc_w2", "又多了一笔 ¥\(amountText) 的收入，给你点个大大的赞！"),
                ("exp_inc_w3", "¥\(amountText) 已入账，今天的努力都有回应呢。"),
                ("exp_inc_w4", "收下这笔 ¥\(amountText)，账本看着都开心起来了~"),
                ("exp_inc_w5", "稳稳记好 ¥\(amountText) 进账，钱包又厚实了一点。"),
                ("exp_inc_w6", "每一笔 ¥\(amountText) 都算数，替你好好存着这份底气。")
            ]
        case .wittyMentor:
            return [
                ("exp_inc_m1", "¥\(amountText) 到账！这波回血相当漂亮。"),
                ("exp_inc_m2", "进账 ¥\(amountText)，今天属于正向现金流选手。"),
                ("exp_inc_m3", "账本喜提 +¥\(amountText)，继续保持这个势头。"),
                ("exp_inc_m4", "¥\(amountText) 稳稳落袋，干得不错！"),
                ("exp_inc_m5", "记好了，+¥\(amountText)，给今天的自己加个鸡腿。"),
                ("exp_inc_m6", "收入 +¥\(amountText)，这就是记账最爽的瞬间。")
            ]
        case .zenMaster:
            return [
                ("exp_inc_z1", "入账 ¥\(amountText)，有耕耘便有收获，心安即可。"),
                ("exp_inc_z2", "¥\(amountText) 归入账中，财来有度，静水深流。"),
                ("exp_inc_z3", "记下一笔 ¥\(amountText) 进账，步履从容。"),
                ("exp_inc_z4", "得 ¥\(amountText)，清晰落笔，心里有数。"),
                ("exp_inc_z5", "收入 ¥\(amountText) 已安放妥当，继续平常心前行。"),
                ("exp_inc_z6", "账目添 ¥\(amountText)，丰盈不在多寡，而在明晰。")
            ]
        }
    }

    private static func budgetComfortableTemplates(
        persona: MicroInsightPersona,
        amountText: String,
        safeText: String,
        count: Int
    ) -> [(String, String)] {
        switch persona {
        case .warmRoommate:
            return [
                ("exp_ok_w1", "这笔 ¥\(amountText) 记好啦，今天安心花还剩 ¥\(safeText)，节奏很稳~"),
                ("exp_ok_w2", "今天第 \(count) 笔已落账，安心花还有 ¥\(safeText) 的余量呢。"),
                ("exp_ok_w3", "记完这笔 ¥\(amountText)，今天还能安心花 ¥\(safeText)，从容得很~"),
                ("exp_ok_w4", "随手记下 ¥\(amountText) 真棒，今天还留有 ¥\(safeText) 安心额度。"),
                ("exp_ok_w5", "账本清清楚楚，今天安心花余额 ¥\(safeText)，完全不慌。"),
                ("exp_ok_w6", "记好今天第 \(count) 笔啦，安心花还余 ¥\(safeText)，继续稳稳过今天。")
            ]
        case .wittyMentor:
            return [
                ("exp_ok_m1", "¥\(amountText) 已入账，今天安心花还剩 ¥\(safeText)，控得住！"),
                ("exp_ok_m2", "今天第 \(count) 笔搞定，安心花还有 ¥\(safeText)，节奏在线。"),
                ("exp_ok_m3", "花 ¥\(amountText) 记 ¥\(amountText)，安心花余 ¥\(safeText)，账目透亮。"),
                ("exp_ok_m4", "记账速度一流！今日安心花还剩 ¥\(safeText)，稳扎稳打。"),
                ("exp_ok_m5", "这笔 ¥\(amountText) 没打乱阵脚，今天还能安心花 ¥\(safeText)。"),
                ("exp_ok_m6", "今天第 \(count) 笔已归位，余粮 ¥\(safeText)，很从容。")
            ]
        case .zenMaster:
            return [
                ("exp_ok_z1", "记下 ¥\(amountText)，今日安心花尚余 ¥\(safeText)，松弛有度。"),
                ("exp_ok_z2", "今日第 \(count) 笔落定，余 ¥\(safeText) 可安心支用。"),
                ("exp_ok_z3", "明账即明心，今日安心花还留有 ¥\(safeText)。"),
                ("exp_ok_z4", "¥\(amountText) 已录，仍有 ¥\(safeText) 余地，不必挂怀。"),
                ("exp_ok_z5", "收支有迹，今日安心花余 ¥\(safeText)，从容自若。"),
                ("exp_ok_z6", "随手落笔第 \(count) 记，今日额度尚余 ¥\(safeText)。")
            ]
        }
    }

    /// 安心花见底时的文案：严格只接住、不批评
    private static func budgetDepletedTemplates(
        persona: MicroInsightPersona,
        amountText: String,
        count: Int
    ) -> [(String, String)] {
        switch persona {
        case .warmRoommate:
            return [
                ("exp_dep_w1", "今天安心花见底啦，明天会宽松点，愿意记下来就已经很棒了~"),
                ("exp_dep_w2", "这笔 ¥\(amountText) 记好了，今天额度刚好用完，明天又是新起点。"),
                ("exp_dep_w3", "今天第 \(count) 笔已记下，安心花先歇一歇，明天会慢慢回弹的~"),
                ("exp_dep_w4", "哪怕今天安心花见底了也如实记账，这份坦诚特别难得。"),
                ("exp_dep_w5", "¥\(amountText) 记妥啦，今天额度先收口，明天节奏会更轻松。"),
                ("exp_dep_w6", "记清楚比省着更重要，今天安心花见底啦，明天再顺顺溜溜过。")
            ]
        case .wittyMentor:
            return [
                ("exp_dep_m1", "今天安心花见底啦，明天会宽松点，如实记账才是真本事。"),
                ("exp_dep_m2", "¥\(amountText) 已落账，今日额度打卡下班，明天重新满血。"),
                ("exp_dep_m3", "今天第 \(count) 笔记完，安心花先归零休息，明天再战。"),
                ("exp_dep_m4", "花得多也敢记，这心态稳！今天安心花见底，明天轻松点。"),
                ("exp_dep_m5", "记妥了，今天额度刚好跑完，明天的安心花会给你留空间。"),
                ("exp_dep_m6", "账目清楚就赢一半，今天安心花见底啦，明天见。")
            ]
        case .zenMaster:
            return [
                ("exp_dep_z1", "今日安心花已尽，不必自责，明日自会宽松些。"),
                ("exp_dep_z2", "¥\(amountText) 如实入账，盈亏皆有常，明日再续新篇。"),
                ("exp_dep_z3", "今日第 \(count) 笔落定，额度暂歇，心宽则路宽。"),
                ("exp_dep_z4", "看清流向即是进步，今日安心花见底，明日自可调匀。"),
                ("exp_dep_z5", "账已记明，今日额度先止于此，明天会舒展些。"),
                ("exp_dep_z6", "花得明白，记也坦然，今日见底不妨碍明日从容。")
            ]
        }
    }

    private static func noBudgetExpenseTemplates(
        persona: MicroInsightPersona,
        amountText: String,
        todayTotalText: String,
        count: Int
    ) -> [(String, String)] {
        switch persona {
        case .warmRoommate:
            return [
                ("exp_nb_w1", "记好今天第 \(count) 笔啦，今天一共花了 ¥\(todayTotalText)，心里清清爽爽~"),
                ("exp_nb_w2", "随手记下 ¥\(amountText) 真顺手，今天累计 ¥\(todayTotalText)。"),
                ("exp_nb_w3", "又把一笔 ¥\(amountText) 收进账本，坚持记账的你很靠谱~"),
                ("exp_nb_w4", "今天第 \(count) 笔落账，累计 ¥\(todayTotalText)，慢慢就有自己的消费画像啦。"),
                ("exp_nb_w5", "¥\(amountText) 记妥，每一笔都在帮你把生活理顺。"),
                ("exp_nb_w6", "今天已记 \(count) 笔（共 ¥\(todayTotalText)），这份好习惯替你留着呢。")
            ]
        case .wittyMentor:
            return [
                ("exp_nb_m1", "今天第 \(count) 笔入账，今日合计 ¥\(todayTotalText)，账目清清楚楚。"),
                ("exp_nb_m2", "¥\(amountText) 秒记！今天一共 ¥\(todayTotalText)，执行力在线。"),
                ("exp_nb_m3", "又一笔 ¥\(amountText) 归档，今天累计 \(count) 笔。"),
                ("exp_nb_m4", "记完这笔，今日总计 ¥\(todayTotalText)，透明得像玻璃。"),
                ("exp_nb_m5", "今天第 \(count) 笔搞定，继续保持随手记的好节奏。"),
                ("exp_nb_m6", "¥\(amountText) 已落袋为账，今日合计 ¥\(todayTotalText)。")
            ]
        case .zenMaster:
            return [
                ("exp_nb_z1", "今日第 \(count) 笔落定，累计 ¥\(todayTotalText)，明晰自安。"),
                ("exp_nb_z2", "记下 ¥\(amountText)，今日共支 ¥\(todayTotalText)，心中有数。"),
                ("exp_nb_z3", "随手一记，今日已留 \(count) 笔踪迹，累计 ¥\(todayTotalText)。"),
                ("exp_nb_z4", "¥\(amountText) 归于账册，点滴皆成脉络。"),
                ("exp_nb_z5", "今日第 \(count) 记完成，共 ¥\(todayTotalText)，不疾不徐。"),
                ("exp_nb_z6", "收支留痕，今日合计 ¥\(todayTotalText)，甚好。")
            ]
        }
    }

    // MARK: - 饮食文案池（每场景 6 条变体，仅引用可算数据，不做营养评价）

    private static func firstFoodTemplates(persona: MicroInsightPersona, kcal: Int) -> [(String, String)] {
        switch persona {
        case .warmRoommate:
            return [
                ("food_1_w1", "今天第 1 笔饮食记好啦，约 \(kcal) 千卡，开启认真记录的一天~"),
                ("food_1_w2", "记下了今天的第一餐（约 \(kcal) 千卡），慢慢帮你拼出饮食节奏。"),
                ("food_1_w3", "今天第 1 次饮食打卡完成，约 \(kcal) 千卡，随手一记很轻松吧~"),
                ("food_1_w4", "约 \(kcal) 千卡已入账，今天饮食记录顺利开张啦。"),
                ("food_1_w5", "替你记好今天第 1 餐（约 \(kcal) 千卡），后面吃了啥也随时告诉我。"),
                ("food_1_w6", "第一笔饮食落定，约 \(kcal) 千卡，好好吃饭最重要~")
            ]
        case .wittyMentor:
            return [
                ("food_1_m1", "今天第 1 餐搞定，约 \(kcal) 千卡，开头很利索。"),
                ("food_1_m2", "今日饮食进度 1 笔，约 \(kcal) 千卡，记录习惯在线。"),
                ("food_1_m3", "约 \(kcal) 千卡已存档，今天第 1 次打卡完成。"),
                ("food_1_m4", "第一餐约 \(kcal) 千卡记妥，数据底子打起来了。"),
                ("food_1_m5", "今天饮食账本开张：约 \(kcal) 千卡。"),
                ("food_1_m6", "秒记今天第 1 笔饮食，约 \(kcal) 千卡，继续保持。")
            ]
        case .zenMaster:
            return [
                ("food_1_z1", "今日第一餐已录，约 \(kcal) 千卡，一饭一蔬皆有迹。"),
                ("food_1_z2", "记下今日第 1 笔饮食（约 \(kcal) 千卡），心手相应。"),
                ("food_1_z3", "约 \(kcal) 千卡入册，今日饮食记录由此起笔。"),
                ("food_1_z4", "今日首记完成，约 \(kcal) 千卡，清晰明了。"),
                ("food_1_z5", "第一餐落定约 \(kcal) 千卡，安然度日。"),
                ("food_1_z6", "饮食首笔约 \(kcal) 千卡，留痕即觉察。")
            ]
        }
    }

    private static func multiFoodTemplates(
        persona: MicroInsightPersona,
        kcal: Int,
        count: Int,
        totalKcal: Int
    ) -> [(String, String)] {
        switch persona {
        case .warmRoommate:
            return [
                ("food_m_w1", "今天第 \(count) 笔饮食记好啦，这顿约 \(kcal) 千卡，今天累计约 \(totalKcal) 千卡~"),
                ("food_m_w2", "又记下一顿（约 \(kcal) 千卡），今天一共记了 \(count) 次、约 \(totalKcal) 千卡。"),
                ("food_m_w3", "记妥啦！今天已经记录 \(count) 笔饮食，合计约 \(totalKcal) 千卡，真有耐心~"),
                ("food_m_w4", "这笔约 \(kcal) 千卡已加进今天，累计 \(count) 笔共约 \(totalKcal) 千卡。"),
                ("food_m_w5", "今天第 \(count) 次饮食打卡完成，累计约 \(totalKcal) 千卡，数字清清楚楚~"),
                ("food_m_w6", "帮你记好这顿约 \(kcal) 千卡，今天总量约 \(totalKcal) 千卡啦。")
            ]
        case .wittyMentor:
            return [
                ("food_m_m1", "今天第 \(count) 笔饮食入账，本顿约 \(kcal) 千卡，今日累计约 \(totalKcal) 千卡。"),
                ("food_m_m2", "约 \(kcal) 千卡归档，今天已连记 \(count) 笔，合计约 \(totalKcal) 千卡。"),
                ("food_m_m3", "记录很稳！今天 \(count) 笔饮食合计约 \(totalKcal) 千卡。"),
                ("food_m_m4", "这顿约 \(kcal) 千卡记妥，今日总计约 \(totalKcal) 千卡，账面透明。"),
                ("food_m_m5", "第 \(count) 笔完成，今日累计约 \(totalKcal) 千卡，执行力拉满。"),
                ("food_m_m6", "+\(kcal) 千卡，今日 \(count) 笔共约 \(totalKcal) 千卡，清晰。")
            ]
        case .zenMaster:
            return [
                ("food_m_z1", "今日第 \(count) 笔饮食落定，本餐约 \(kcal) 千卡，合计约 \(totalKcal) 千卡。"),
                ("food_m_z2", "再添一记约 \(kcal) 千卡，今日共 \(count) 笔、约 \(totalKcal) 千卡。"),
                ("food_m_z3", "今日已录 \(count) 餐，总计约 \(totalKcal) 千卡，脉络分明。"),
                ("food_m_z4", "这笔约 \(kcal) 千卡入册，今日累计约 \(totalKcal) 千卡，心中有数。"),
                ("food_m_z5", "第 \(count) 笔饮食记妥，共约 \(totalKcal) 千卡，不蔓不枝。"),
                ("food_m_z6", "饮食留痕第 \(count) 记，今日总计约 \(totalKcal) 千卡。")
            ]
        }
    }
}
