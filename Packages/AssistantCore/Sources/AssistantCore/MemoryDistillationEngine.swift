import Foundation

// MARK: - 长期记忆蒸馏与置信度衰减引擎（纯逻辑，可独立单测）

/// 记忆事实类别
public enum MemoryFactCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case preference    // 个人偏好
    case dietary       // 饮食口味/忌口
    case health        // 健康与作息
    case finance       // 消费与财务习惯
    case relationship  // 人际与家人
    case decision      // 重要决策与经验
    case general       // 其它事实

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .preference: return "个人偏好"
        case .dietary: return "饮食忌口"
        case .health: return "健康作息"
        case .finance: return "财务习惯"
        case .relationship: return "人际家庭"
        case .decision: return "决策经验"
        case .general: return "一般事实"
        }
    }
}

/// 记忆事实确认状态（默认进入 pending，严禁静默确认）
public enum MemoryFactStatus: String, CaseIterable, Codable, Sendable {
    case pending    // 待用户确认
    case confirmed  // 已确认生效
    case rejected   // 用户已拒绝（不再重复提出）
}

/// 蒸馏提取出的候选事实
public struct DistilledFactCandidate: Equatable, Sendable {
    public let category: MemoryFactCategory
    public let sensitivity: MemoryFactSensitivity
    public let content: String
    public let confidence: Double
    public let sourceRef: String
    public let sourceType: String

    public init(
        category: MemoryFactCategory,
        sensitivity: MemoryFactSensitivity,
        content: String,
        confidence: Double,
        sourceRef: String,
        sourceType: String
    ) {
        self.category = category
        self.sensitivity = sensitivity
        self.content = content
        self.confidence = confidence
        self.sourceRef = sourceRef
        self.sourceType = sourceType
    }
}

/// 记忆蒸馏与衰减纯逻辑引擎
public enum MemoryDistillationEngine {

    /// 置信度衰减半衰期（天）：久未确认的记忆自动降权
    public static let confidenceHalfLifeDays: Double = 60.0
    public static let minDecayedConfidence: Double = 0.15

    /// 计算随 `lastConfirmedAt` 衰减后的有效置信度
    public static func effectiveConfidence(
        baseConfidence: Double,
        lastConfirmedAt: Date?,
        createdAt: Date,
        now: Date = .now
    ) -> Double {
        let clampedBase = min(max(baseConfidence, 0.0), 1.0)
        let anchor = lastConfirmedAt ?? createdAt
        let elapsedDays = max(0.0, now.timeIntervalSince(anchor) / 86_400.0)
        guard elapsedDays > 0 else { return clampedBase }

        let decay = pow(0.5, elapsedDays / confidenceHalfLifeDays)
        return max(min(clampedBase, minDecayedConfidence), clampedBase * decay)
    }

    /// 归一化内容键（用于去重与拒绝列表比对）
    public static func normalizeKey(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = trimmed.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
        }
        return String(String.UnicodeScalarView(filtered))
    }

    /// 从单条用户对话或收集箱备忘中提取候选长期事实（全部默认进待确认队列）。
    ///
    /// 宁缺毋滥：只抽取包含明确长期偏好、忌口、过敏、作息、财务周期或人际信息的句段，
    /// 跳过一次性操作指令（如“帮我记账 35 元”“查询今天快递”）。
    public static func extractCandidates(
        from text: String,
        sourceRef: String,
        sourceType: String
    ) -> [DistilledFactCandidate] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return [] }

        // 跳过纯问句或一次性工具指令
        if trimmed.hasSuffix("?") || trimmed.hasSuffix("？") {
            return []
        }

        let clauses = trimmed
            .components(separatedBy: CharacterSet(charactersIn: "。！？；\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 && $0.count <= 60 }

        var seenKeys = Set<String>()
        var results: [DistilledFactCandidate] = []

        for clause in clauses {
            guard let matched = classifyClause(clause) else { continue }
            let key = normalizeKey(clause)
            guard !key.isEmpty, !seenKeys.contains(key) else { continue }
            seenKeys.insert(key)

            results.append(DistilledFactCandidate(
                category: matched.category,
                sensitivity: matched.sensitivity,
                content: clause,
                confidence: matched.confidence,
                sourceRef: sourceRef,
                sourceType: sourceType
            ))
        }

        return results
    }

    private static func classifyClause(
        _ clause: String
    ) -> (category: MemoryFactCategory, sensitivity: MemoryFactSensitivity, confidence: Double)? {
        // 过滤明显的一次性命令句
        let commandPrefixes = ["帮我", "查一下", "查询", "打开", "提醒我今天", "记一笔", "记账"]
        if commandPrefixes.contains(where: { clause.hasPrefix($0) }) {
            return nil
        }

        // 1. 健康 / 过敏 / 忌口（高敏感）
        let healthTriggers = ["过敏", "戒糖", "戒烟", "戒酒", "乳糖不耐", "胃不好", "失眠", "不能喝咖啡", "血压", "痛风", "控糖"]
        if healthTriggers.contains(where: { clause.contains($0) }) {
            let category: MemoryFactCategory = (clause.contains("吃") || clause.contains("糖") || clause.contains("喝") || clause.contains("乳糖")) ? .dietary : .health
            return (category, .health, 0.88)
        }

        // 2. 财务周期 / 消费原则（高敏感）
        let financeTriggers = ["发工资", "还房贷", "还车贷", "房租", "预算上限", "每月固定", "理财习惯"]
        if financeTriggers.contains(where: { clause.contains($0) }) {
            return (.finance, .finance, 0.85)
        }

        // 3. 饮食偏好与口味
        let dietaryTriggers = ["不吃香菜", "不吃辣", "喜欢微辣", "喜欢吃", "爱喝", "不喝", "忌口", "偏好清淡", "少糖", "无糖"]
        if dietaryTriggers.contains(where: { clause.contains($0) }) {
            return (.dietary, .general, 0.82)
        }

        // 4. 人际与家庭事实
        let relationTriggers = ["我妈", "我爸", "老婆", "老公", "孩子", "女朋友", "男朋友", "闺蜜", "铁哥们"]
        let relationContext = ["喜欢", "生日", "过敏", "不吃", "习惯", "住在", "想要"]
        if relationTriggers.contains(where: { clause.contains($0) })
            && relationContext.contains(where: { clause.contains($0) }) {
            return (.relationship, .general, 0.80)
        }

        // 5. 长期个人习惯 / 偏好 / 决策经验
        let preferenceTriggers = ["我习惯", "我喜欢", "我讨厌", "我一般", "我通常", "以后尽量", "再也不买", "最满意"]
        if preferenceTriggers.contains(where: { clause.contains($0) }) {
            let isDecision = clause.contains("再也不买") || clause.contains("最满意") || clause.contains("踩坑")
            return (isDecision ? .decision : .preference, .general, 0.78)
        }

        return nil
    }
}
