import Foundation

// MARK: - 用户综合画像 Prompt 块组装器（带 token 上限与敏感话题门控）

/// 记忆事实的敏感分级（与第 5 周 MemoryFact 模型对齐）
public enum MemoryFactSensitivity: String, CaseIterable, Codable, Sendable, Equatable {
    case general
    case health
    case finance
}

/// 供 Prompt 块使用的已确认事实摘要
public struct UserProfileFactSnippet: Equatable, Sendable {
    public let content: String
    public let sensitivity: MemoryFactSensitivity
    /// 综合权重（如置信度 × 时间衰减），越大越优先
    public let weight: Double

    public init(content: String, sensitivity: MemoryFactSensitivity = .general, weight: Double = 1.0) {
        self.content = content
        self.sensitivity = sensitivity
        self.weight = weight
    }
}

/// 最小版 `UserProfilePromptBlock` 组装器（纯函数，无平台依赖）：
/// - 设独立 token 上限（默认 300 tokens），严格用 `PromptTokenEstimator` 控制不超限
/// - 健康、财务类事实仅在用户当前问句涉及相关话题时注入，避免无关泄露与噪声
/// - 聚合饮食偏好摘要 + Top 5 相关已确认事实
public enum UserProfilePromptComposer {

    public static let defaultMaxTokens: Int = 300
    public static let defaultMaxFacts: Int = 5

    private static let healthKeywords: [String] = [
        "健康", "睡", "累", "病", "药", "吃", "饭", "餐", "体重", "热量", "卡路里",
        "饮食", "忌口", "过敏", "运动", "心情", "情绪", "焦虑", "压力", "头疼", "胃", "咖啡", "奶茶"
    ]

    private static let financeKeywords: [String] = [
        "花", "消费", "钱", "预算", "账", "买", "贵", "省", "收入", "工资",
        "投资", "存款", "还贷", "房租", "报销", "安心花", "元", "块"
    ]

    public static func isHealthTopic(_ query: String) -> Bool {
        let q = query.lowercased()
        return healthKeywords.contains { q.contains($0) }
    }

    public static func isFinanceTopic(_ query: String) -> Bool {
        let q = query.lowercased()
        return financeKeywords.contains { q.contains($0) }
    }

    /// 组装紧凑的个人画像块；若没有任何有效信息，返回 `nil`。
    public static func compose(
        dietarySummary: String?,
        confirmedFacts: [UserProfileFactSnippet],
        query: String,
        maxTokens: Int = defaultMaxTokens,
        maxFacts: Int = defaultMaxFacts
    ) -> String? {
        guard maxTokens > 0 else { return nil }

        let allowHealth = isHealthTopic(query)
        let allowFinance = isFinanceTopic(query)

        // 1. 敏感话题门控过滤
        let eligibleFacts = confirmedFacts
            .map { UserProfileFactSnippet(content: $0.content.trimmingCharacters(in: .whitespacesAndNewlines), sensitivity: $0.sensitivity, weight: $0.weight) }
            .filter { !$0.content.isEmpty }
            .filter { fact in
                switch fact.sensitivity {
                case .general: return true
                case .health: return allowHealth
                case .finance: return allowFinance
                }
            }

        // 2. 按与 query 的相关度 + 权重排序，取 Top N
        let rankedFacts = eligibleFacts
            .sorted { lhs, rhs in
                let lScore = relevanceScore(for: lhs, query: query)
                let rScore = relevanceScore(for: rhs, query: query)
                if abs(lScore - rScore) > 0.0001 {
                    return lScore > rScore
                }
                return lhs.content < rhs.content
            }
            .prefix(max(0, maxFacts))

        var segments: [String] = []
        if let diet = dietarySummary?.trimmingCharacters(in: .whitespacesAndNewlines), !diet.isEmpty {
            segments.append("饮食画像：\(diet)")
        }
        if !rankedFacts.isEmpty {
            let factTexts = rankedFacts.map(\.content)
            for text in factTexts {
                segments.append(text)
            }
        }

        guard !segments.isEmpty else { return nil }

        // 3. 在 maxTokens 预算内贪心装配，确保严格不超限
        let prefix = "• 个人画像与已知偏好："
        guard PromptTokenEstimator.estimateTokens(prefix) < maxTokens else { return nil }

        var result = prefix
        var addedCount = 0
        for segment in segments {
            let separator = addedCount == 0 ? "" : "；"
            let candidate = result + separator + segment
            if PromptTokenEstimator.estimateTokens(candidate) <= maxTokens {
                result = candidate
                addedCount += 1
            } else if addedCount == 0 {
                // 第一条本身就超限：按字符安全截断至严格 <= maxTokens
                let trimmed = trimToFit(prefix: prefix, body: segment, maxTokens: maxTokens)
                if !trimmed.isEmpty {
                    result = prefix + trimmed
                    addedCount = 1
                }
                break
            } else {
                break
            }
        }

        return addedCount > 0 ? result : nil
    }

    private static func relevanceScore(for fact: UserProfileFactSnippet, query: String) -> Double {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return fact.weight }

        // 简单 2-gram 重叠度（纯中文友好，无分词器依赖）
        let qBigrams = bigrams(of: q)
        guard !qBigrams.isEmpty else { return fact.weight }
        let fBigrams = bigrams(of: fact.content)
        let overlap = qBigrams.intersection(fBigrams).count
        return fact.weight + Double(overlap) * 0.5
    }

    private static func bigrams(of text: String) -> Set<String> {
        let chars = Array(text.lowercased().filter { !$0.isWhitespace })
        guard chars.count >= 2 else { return [] }
        var set = Set<String>()
        for i in 0..<(chars.count - 1) {
            set.insert(String([chars[i], chars[i + 1]]))
        }
        return set
    }

    private static func trimToFit(prefix: String, body: String, maxTokens: Int) -> String {
        var chars = Array(body)
        while !chars.isEmpty {
            let candidate = prefix + String(chars) + "…"
            if PromptTokenEstimator.estimateTokens(candidate) <= maxTokens {
                return String(chars) + "…"
            }
            chars.removeLast()
        }
        return ""
    }
}
