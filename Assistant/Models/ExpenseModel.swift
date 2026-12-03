import Foundation
import SwiftData
@_exported import AssistantCore

public extension ExpenseCurrency {
    var displayName: String {
        L10n.isEnglish ? englishName : chineseName
    }

    var pickerLabel: String {
        "\(flag) \(L10n.tr(chineseName)) (\(rawValue))"
    }

    var shortBadge: String {
        "\(flag) \(rawValue)"
    }
}

/// 收支类别
public enum ExpenseCategory: String, Codable, CaseIterable, Sendable {
    case food = "餐饮美食"
    case transport = "交通出行"
    case living = "居家日用"
    case shopping = "购物消费"
    case entertainment = "休闲娱乐"
    case medical = "医疗健康"
    case pets = "宠物萌宠"
    case digital = "数码家电"
    case social = "人情社交"
    case income = "职业收入"
    case otherIncome = "其它收入"
    case other = "其它支出"

    public var icon: String {
        switch self {
        case .food: return "fork.knife"
        case .transport: return "car.fill"
        case .living: return "house.fill"
        case .shopping: return "bag.fill"
        case .entertainment: return "gamecontroller.fill"
        case .medical: return "cross.case.fill"
        case .pets: return "pawprint.fill"
        case .digital: return "laptopcomputer"
        case .social: return "heart.fill"
        case .income: return "yensign.circle.fill"
        case .otherIncome: return "arrow.down.left.circle.fill"
        case .other: return "ellipsis.circle.fill"
        }
    }

    public var isIncome: Bool {
        self == .income || self == .otherIncome
    }

    public var displayName: String {
        L10n.tr(rawValue)
    }
}

/// 记账明细存储模型
@Model
public final class ExpenseRecord {
    public var id: UUID
    public var amount: Double                // 金额（正数）
    public var isIncome: Bool               // true: 收入, false: 支出
    public var categoryRaw: String          // ExpenseCategory.rawValue
    public var title: String                // 消费项目/描述，如 "吃麦当劳"
    public var rawText: String              // 用户一句话输入的原文
    public var date: Date                   // 账单归属日期时间
    public var createdAt: Date
    public var linkedItemID: UUID?          // 关联的收纳物品（StoredItem.id），用于日均持有成本归集
    public var currencyCode: String?        // 记账原币种代码（nil 或 "CNY" 表示人民币，如 "JPY"、"USD"）
    public var foreignAmount: Double?       // 外币原币金额（amount 始终存折算后的人民币金额）
    public var exchangeRateToCNY: Double?   // 记账时使用的汇率（1 外币 = x 人民币）
    public var isPending: Bool = false      // 是否为待到账/待结算（如报销待到账、借出待还、项目尾款待收）
    public var pendingDueDate: Date?        // 预期到账/交割日期
    public var projectTag: String?          // 关联的项目/业务标签（如 "客户A"）
    /// 原始单据照片（报销凭证）。
    ///
    /// 曾经是 `@Transient`（只存在内存）：用户拍的单据在重启后消失、不进备份，
    /// 编辑页还会显示「这笔账单没有保存原始单据」。SchemaV10 起改为持久化。
    /// 用 externalStorage 把字节放到库外的独立文件，避免把几 MB 图片塞进 SQLite 主库。
    @Attribute(.externalStorage) public var receiptImageData: Data?
    /// AA 分摊人数字段。存 `Int?` 而不是非可选 Int：旧库升级时新增非可选属性
    /// 需要给存量行补默认值，可选属性是**纯加法**，轻量迁移最稳。
    public var splitCountStored: Int?
    public var splitParticipantsStored: String?
    /// 是否已完成报销核销（SchemaV15 纯加法可选列）。
    /// 与 `isPending` 共同决定是否计入个人支出：待报销（`isPending`）和已报销（`isReimbursed`）
    /// 均属于公司/他人报销项，不计入个人「今日支出 / 本月支出 / 安心花 / 预算告警」。
    public var isReimbursedStored: Bool?
    /// 是否不计入日常预算/安心花/超支告警（SchemaV16 纯加法可选列，如「出游模式 · 不卡预算」）。
    /// 与报销不同：它仍属于个人真实消费，但不会挤占日常月预算池或触发超支提醒。
    public var excludesFromBudgetStored: Bool?

    /// AA 分摊人数（对外接口保持原样，读写落到 `splitCountStored`）。
    /// 计算属性不参与 SwiftData 持久化，不需要（也不能）标 @Transient。
    public var splitCount: Int {
        get { splitCountStored ?? 1 }
        set { splitCountStored = newValue }
    }

    /// AA 分摊参与人（逗号分隔）。
    public var splitParticipants: String {
        get { splitParticipantsStored ?? "" }
        set { splitParticipantsStored = newValue }
    }

    /// 是否已完成报销核销。
    public var isReimbursed: Bool {
        get { isReimbursedStored ?? false }
        set { isReimbursedStored = newValue ? true : nil }
    }

    /// 是否排除在个人日常消费/预算统计之外（待结算/待报销 或 已报销核销）。
    public var isExcludedFromPersonalSpend: Bool {
        isPending || isReimbursed
    }

    /// 是否不卡日常预算（如出游模式开启「不卡预算」时的旅行支出）。
    public var excludesFromBudget: Bool {
        get { excludesFromBudgetStored ?? false }
        set { excludesFromBudgetStored = newValue ? true : nil }
    }

    /// 是否排除在「日常月预算 / 今日安心花 / 超支告警」之外（公费报销项 或 出游不卡预算项）。
    public var isExcludedFromDailyBudget: Bool {
        isExcludedFromPersonalSpend || excludesFromBudget
    }

    /// 是否属于报销类支出记录（待报销或已报销的非收入记录）。
    public var isReimbursementExpense: Bool {
        !isIncome && (isPending || isReimbursed)
    }

    public init(
        amount: Double,
        isIncome: Bool = false,
        category: ExpenseCategory = .other,
        title: String,
        rawText: String = "",
        date: Date = .now,
        currencyCode: String? = nil,
        foreignAmount: Double? = nil,
        exchangeRateToCNY: Double? = nil,
        isPending: Bool = false,
        pendingDueDate: Date? = nil,
        projectTag: String? = nil,
        isReimbursed: Bool = false,
        excludesFromBudget: Bool = false
    ) {
        self.id = UUID()
        self.amount = abs(amount)
        self.isIncome = isIncome
        self.categoryRaw = category.rawValue
        self.title = title
        self.rawText = rawText
        self.date = date
        self.createdAt = .now
        self.linkedItemID = nil
        self.currencyCode = currencyCode
        self.foreignAmount = foreignAmount
        self.exchangeRateToCNY = exchangeRateToCNY
        self.isPending = isPending
        self.pendingDueDate = pendingDueDate
        self.projectTag = projectTag
        self.receiptImageData = nil
        self.splitCount = 1
        self.splitParticipants = ""
        self.isReimbursedStored = isReimbursed ? true : nil
        self.excludesFromBudgetStored = excludesFromBudget ? true : nil
    }

    public var category: ExpenseCategory {
        get { ExpenseCategory(rawValue: categoryRaw) ?? (isIncome ? .otherIncome : .other) }
        set { categoryRaw = newValue.rawValue }
    }

    public var currency: ExpenseCurrency {
        get {
            guard let code = currencyCode else { return .cny }
            return ExpenseCurrency(rawValue: code) ?? .cny
        }
        set {
            currencyCode = newValue == .cny ? nil : newValue.rawValue
        }
    }

    /// 是否为外币记账且存有有效原币金额
    public var isForeignCurrency: Bool {
        currency != .cny && (foreignAmount ?? 0) > 0
    }

    /// 格式化外币原币金额（如 "JP¥1500"、"$25.50"；人民币返回 nil）
    public var formattedForeignAmount: String? {
        guard isForeignCurrency, let foreignAmount else { return nil }
        return currency.formatAmount(foreignAmount)
    }

    /// 带国旗与原币符号的展示徽章（如 "🇯🇵 JP¥1500"）
    public var formattedForeignBadge: String? {
        guard let formatted = formattedForeignAmount else { return nil }
        return "\(currency.flag) \(formatted)"
    }

    /// 「今日支出」的唯一口径：归属日为今天、非收入、非待结算且非已报销公费支出。
    ///
    /// 待到账/待结算（报销待到账、借出待还等）以及已报销核销的公费支出不计入个人今日支出。
    /// App 头部汇总、小组件快照与语音播报共用此判定，避免各处各算一套，
    /// 让同一笔报销账在「今日支出」上出现两个数字。
    public func countsAsTodayExpense(now: Date, calendar: Calendar) -> Bool {
        !isIncome && !isExcludedFromPersonalSpend && calendar.isDate(date, inSameDayAs: now)
    }

    /// 转换为纯值类型报销条目快照（供汇总统计与 CSV / Markdown / PDF 导出使用）。
    public func toReimbursementItem() -> ReimbursementItem {
        ReimbursementItem(
            id: id,
            date: date,
            title: title,
            categoryName: category.rawValue,
            amountCNY: amount,
            currencyCode: currencyCode,
            foreignAmount: foreignAmount,
            exchangeRateToCNY: exchangeRateToCNY,
            projectTag: projectTag,
            status: isReimbursed ? .reimbursed : .pending,
            hasReceipt: receiptImageData != nil
        )
    }

    /// 转换为纯值类型出游消费快照（供出游模式统计汇总使用）。
    public func toLeisureTripSnapshot() -> LeisureTripExpenseSnapshot {
        LeisureTripExpenseSnapshot(
            id: id,
            date: date,
            title: title,
            categoryName: category.rawValue,
            amountCNY: amount,
            excludesFromBudget: excludesFromBudget
        )
    }
}

/// 智能自然语言记账解析器（离线正则与语义关键词分析）
public struct ExpenseParseResult: Equatable {
    public var amount: Double               // 折算后的人民币金额（CNY）
    public var isIncome: Bool
    public var category: ExpenseCategory
    public var title: String
    public var date: Date
    public var splitCount: Int = 1
    public var splitParticipants: String = ""
    public var currency: ExpenseCurrency = .cny
    public var foreignAmount: Double? = nil
    public var exchangeRateToCNY: Double? = nil

    public var isForeignCurrency: Bool {
        currency != .cny && (foreignAmount ?? 0) > 0
    }
}

public enum ExpenseNaturalLanguageParser {

    private static let titleAmountCleanupRegex: NSRegularExpression? = {
        let currencyUnitPattern = "(?:日元|日币|日圓|円|JPY|yen|美元|美金|美刀|刀|USD|dollars?|bucks?|欧元|欧|EUR|euros?|港币|港元|HKD|韩元|韩币|KRW|won|泰铢|铢|THB|baht|英镑|镑|GBP|pounds?|新币|新加坡元|新元|SGD|新台币|台币|TWD|NTD|林吉特|马币|令吉|MYR|RM|澳元|澳币|AUD|加元|加币|CAD|瑞郎|瑞士法郎|CHF|澳门元|葡币|MOP|元|块钱|块|RMB|CNY|yuan)"
        let spokenFractionTail = "(?:\\s*(?:[0-9]+|[零〇一二两三四五六七八九十]+)\\s*(?:毛|角)?)?"
        return try? NSRegularExpression(
            pattern: "(?:JP[¥￥]|HK\\$|NT\\$|US\\$|MOP\\$|S\\$|A\\$|C\\$|RM|CHF|[¥￥\\$€£₩฿])?\\s*(?:[0-9]+(?:[.．][0-9]{1,2})?\\s*(?:\(currencyUnitPattern)\(spokenFractionTail)|毛|角)?|[零〇一二两三四五六七八九十百千万]+\\s*\(currencyUnitPattern)\(spokenFractionTail))",
            options: [.caseInsensitive]
        )
    }()

    /// 供其它模块（如万能框兜底解析）复用的文本归一化：剥千分位逗号 + 口语单位统一。
    public static func normalizeForLooseExtraction(_ text: String) -> String {
        ExpenseAmountExtractor.normalize(text)
    }

    /// 解析一句话记账文本，例如："中午吃麦当劳花了 38 块"、"一兰拉面 1200日元"、"星巴克 $6.5"
    public static func parse(_ text: String, defaultCurrency: ExpenseCurrency = .cny) -> ExpenseParseResult? {
        parseSingle(text, defaultCurrency: defaultCurrency)
    }

    /// 解析一句话**多笔**记账文本，例如："咖啡10.9元，午餐22元，公交1元" → 3 笔。
    /// 单笔文本返回单元素数组；完全无法识别时返回空数组。
    /// 拆分逻辑在 AssistantCore.MultiExpenseSegmenter（拆错即静默记错账，有单元测试兜底）。
    public static func parseMulti(_ text: String, defaultCurrency: ExpenseCurrency = .cny) -> [ExpenseParseResult] {
        guard let segments = MultiExpenseSegmenter.split(text), segments.count >= 2 else {
            return parseSingle(text, defaultCurrency: defaultCurrency).map { [$0] } ?? []
        }
        let sharedDate = extractDate(from: normalizeSpeechText(text))
        return segments.compactMap { segment in
            guard var result = parseSingle(segment, defaultCurrency: defaultCurrency) else { return nil }
            // 段内无日期词时继承整句日期（"昨天咖啡10.9元，午餐22元" 两笔都算昨天）
            if !Self.containsDateKeyword(segment) {
                result.date = sharedDate
            }
            return result
        }
    }

    private static func parseSingle(_ text: String, defaultCurrency: ExpenseCurrency = .cny) -> ExpenseParseResult? {
        let explicitCurrency = ExpenseCurrency.detectExplicitCurrency(in: text)
        let trimmed = normalizeSpeechText(text)
        guard !trimmed.isEmpty else { return nil }

        // 1. 提取原始数值金额
        guard let rawAmount = extractAmount(from: trimmed), rawAmount > 0 else {
            return nil
        }

        let resolvedCurrency = explicitCurrency ?? defaultCurrency
        let cnyAmount: Double
        let foreignAmt: Double?
        let rateToCNY: Double?
        if resolvedCurrency != .cny {
            let rate = resolvedCurrency.currentRateToCNY
            cnyAmount = resolvedCurrency.convertToCNY(rawAmount, rate: rate)
            foreignAmt = rawAmount
            rateToCNY = rate
        } else {
            cnyAmount = (rawAmount * 100).rounded() / 100
            foreignAmt = nil
            rateToCNY = nil
        }

        // 2. 判断收支类型
        let isIncome = determineIsIncome(from: trimmed)

        // 3. 推断消费分类
        let category = determineCategory(from: trimmed, isIncome: isIncome)

        // 4. 识别相对日期（如 "昨天吃烤肉花了200"）
        let date = extractDate(from: trimmed)

        // 5. 提炼项目标题
        let title = extractTitle(from: trimmed, amount: rawAmount, isIncome: isIncome)

        var result = ExpenseParseResult(
            amount: cnyAmount,
            isIncome: isIncome,
            category: category,
            title: title,
            date: date,
            currency: resolvedCurrency,
            foreignAmount: foreignAmt,
            exchangeRateToCNY: rateToCNY
        )
        if let match = trimmed.range(of: "(?:AA|split|平摊|均摊|分摊)\\s*[：:]?\\s*(\\d+)\\s*(?:人|份|people|ways)?", options: [.regularExpression, .caseInsensitive]),
           let count = Int(trimmed[match].filter(\.isNumber)), count > 1 {
            result.splitCount = count
        }
        return result
    }

    // MARK: - 收入/支出判断
    private static func determineIsIncome(from text: String) -> Bool {
        let lower = text.lowercased()
        let incomeKeywords = [
            "收入", "进账", "到账", "收到", "发工资", "工资", "奖金", "年终奖", "红包收入", "收红包",
            "兼职", "副业", "退款", "报销", "利息", "理财收益", "收账", "赚到", "入账",
            "salary", "paycheck", "bonus", "income", "earned", "refund", "reimbursement", "dividend"
        ]
        for kw in incomeKeywords {
            if lower.contains(kw) && !text.contains("发红包") && !text.contains("给红包") {
                return true
            }
        }
        return false
    }

    // MARK: - 智能分类匹配
    private static func determineCategory(from text: String, isIncome: Bool) -> ExpenseCategory {
        let lower = text.lowercased()
        if isIncome {
            if text.contains("工资") || text.contains("奖金") || text.contains("薪水") || text.contains("薪资")
                || lower.contains("salary") || lower.contains("paycheck") || lower.contains("bonus") {
                return .income
            }
            return .otherIncome
        }

        let dict: [(ExpenseCategory, [String])] = [
            (.food, ["吃", "喝", "饭", "麦当劳", "肯德基", "星巴克", "咖啡", "奶茶", "外卖", "美团", "饿了么", "午餐", "晚餐", "早餐", "午饭", "晚饭", "早饭", "夜宵", "烧烤", "火锅", "零食", "面包", "水果", "蔬菜", "菜场", "买菜", "食堂", "便利店", "可乐", "饮品", "快餐", "餐厅", "lunch", "dinner", "breakfast", "coffee", "starbucks", "mcdonald", "kfc", "food", "meal", "snack", "fruit", "grocery", "groceries", "restaurant", "burger", "pizza", "tea"]),
            (.transport, ["打车", "滴滴", "地铁", "公交", "加油", "停车", "高铁", "机票", "火车", "车票", "高速费", "打车费", "单车", "共享单车", "代驾", "过路费", "洗车", "修车", "轮渡", "taxi", "uber", "lyft", "subway", "metro", "bus", "train", "flight", "parking", "gas", "fuel", "toll"]),
            (.living, ["房租", "水电", "电费", "水费", "燃气", "物业", "话费", "充话费", "宽带", "超市", "山姆", "日用品", "卫生纸", "洗洁精", "洗发水", "沐浴露", "牙膏", "理发", "剪头发", "洗衣", "保洁", "家政", "rent", "utility", "utilities", "electric", "water bill", "internet", "phone bill", "supermarket", "haircut", "laundry"]),
            (.shopping, ["买衣服", "衣服", "裤子", "鞋子", "裙子", "淘宝", "京东", "拼多多", "网购", "包包", "首饰", "化妆品", "护肤品", "防晒", "口红", "香水", "clothes", "shirt", "shoes", "dress", "pants", "shopping", "amazon", "bag", "cosmetics", "skincare"]),
            (.entertainment, ["电影", "看电影", "游戏", "充值", "皮肤", "Steam", "steam", "任天堂", "旅游", "门票", "KTV", "演唱会", "剧本杀", "密室", "捏脚", "按摩", "健身", "游泳", "movie", "cinema", "game", "concert", "ticket", "gym", "fitness", "massage", "travel"]),
            (.medical, ["药", "买药", "医院", "看病", "挂号", "体检", "诊所", "眼药水", "感冒药", "创口贴", "口罩", "检查费", "治疗", "牙医", "补牙", "medicine", "pharmacy", "hospital", "doctor", "clinic", "dentist", "medical"]),
            (.pets, ["猫", "狗", "宠物", "猫粮", "狗粮", "猫砂", "罐头", "绝育", "驱虫", "宠物医院", "牵引绳", "猫爬架", "pet", "cat food", "dog food", "vet", "kitty", "puppy"]),
            (.digital, ["手机", "电脑", "耳机", "键盘", "鼠标", "平板", "iPad", "充电线", "充电宝", "显示器", "数码", "家电", "冰箱", "洗衣机", "空调", "phone", "laptop", "macbook", "ipad", "airpods", "headphones", "keyboard", "mouse", "charger", "monitor"]),
            (.social, ["红包", "发红包", "请客", "聚餐", "礼金", "份子钱", "送礼", "人情", "请客吃饭", "借给", "gift", "present", "treat", "party"])
        ]

        for (cat, keywords) in dict {
            for kw in keywords {
                if lower.contains(kw) {
                    return cat
                }
            }
        }

        return .other
    }

    // MARK: - 日期推断
    private static func extractDate(from text: String) -> Date {
        let cal = Calendar.current
        let lower = text.lowercased()
        if text.contains("昨天") || text.contains("寻日") || lower.contains("yesterday") {
            return cal.date(byAdding: .day, value: -1, to: .now) ?? .now
        }
        if text.contains("前天") || lower.contains("two days ago") {
            return cal.date(byAdding: .day, value: -2, to: .now) ?? .now
        }
        if text.contains("大前天") || lower.contains("three days ago") {
            return cal.date(byAdding: .day, value: -3, to: .now) ?? .now
        }
        return .now
    }

    /// 段内是否自带日期词（多笔拆分时决定用段内日期还是整句共享日期）
    private static func containsDateKeyword(_ text: String) -> Bool {
        let lower = text.lowercased()
        return text.contains("昨天") || text.contains("寻日") || text.contains("前天") || text.contains("大前天")
            || lower.contains("yesterday") || lower.contains("two days ago") || lower.contains("three days ago")
    }

    // MARK: - 标题提炼
    private static func extractTitle(from text: String, amount: Double, isIncome: Bool) -> String {
        var clean = text
        // 移除修饰词、时间词、代词与消费动词
        let removePatterns = [
            "帮我记一下", "帮我记一笔", "记一下", "记一笔", "记录", "记账", "帮我记",
            "大前天", "前天", "昨天", "昨日", "今天", "今日", "刚刚", "刚才",
            "中午", "早上", "晚上", "下午", "上午", "夜里",
            "一共", "总共", "累计", "大概", "差不多",
            "花了", "花掉", "付了", "用去", "支出", "消费了", "消费", "共计", "为", "是"
        ]
        for p in removePatterns {
            clean = clean.replacingOccurrences(of: p, with: "")
        }

        // 移除数字金额与货币单位（如 "69.9元"、"69.9块"、"¥69.9"、"$69.9"、"69.9"）
        if let amtRegex = titleAmountCleanupRegex {
            clean = amtRegex.stringByReplacingMatches(
                in: clean,
                range: NSRange(clean.startIndex..., in: clean),
                withTemplate: ""
            )
        }

        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: " ，。、,!？?元块¥￥$€£₩฿円"))
        if clean.hasPrefix("我") {
            clean = String(clean.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: " ，。、,!？?的"))
        }
        if clean.isEmpty {
            return isIncome ? L10n.tr("收到款项") : L10n.tr("日常消费")
        }
        return clean
    }

    // MARK: - 语音文本归一化与中文数字（实现已下沉至 AssistantCore.ExpenseAmountExtractor）
    private static func normalizeSpeechText(_ text: String) -> String {
        ExpenseAmountExtractor.normalize(text)
    }

    private static func extractAmount(from text: String) -> Double? {
        ExpenseAmountExtractor.extractAmount(from: text)
    }

    private static func numberValue(_ value: String) -> Double? {
        ExpenseAmountExtractor.numberValue(value)
    }
}
