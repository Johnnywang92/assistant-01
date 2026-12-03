import AssistantCore
import Foundation
import SwiftData

/// L3 语义长期记忆模型（全部对用户可见、可改、可删，默认进入「待确认」队列，不静默生效）。
@Model
public final class MemoryFact {
    public var id: UUID
    public var categoryRaw: String
    public var content: String
    public var confidence: Double
    /// 来源类型：dialogue / inboxMemo / manual
    public var sourceTypeRaw: String
    public var createdAt: Date
    public var lastConfirmedAt: Date?
    public var expiresAt: Date?

    // 修订版增强字段
    /// pending / confirmed / rejected
    public var statusRaw: String
    /// general / health / finance
    public var sensitivityRaw: String
    /// 来源记录 ID（可追溯）
    public var sourceRef: String?
    /// 若被新事实覆盖，记录覆盖者的 UUID
    public var supersededBy: UUID?

    public init(
        id: UUID = UUID(),
        category: MemoryFactCategory = .general,
        content: String,
        confidence: Double = 0.8,
        sourceType: String = "manual",
        createdAt: Date = .now,
        lastConfirmedAt: Date? = nil,
        expiresAt: Date? = nil,
        status: MemoryFactStatus = .pending,
        sensitivity: MemoryFactSensitivity = .general,
        sourceRef: String? = nil,
        supersededBy: UUID? = nil
    ) {
        self.id = id
        self.categoryRaw = category.rawValue
        self.content = content
        self.confidence = confidence
        self.sourceTypeRaw = sourceType
        self.createdAt = createdAt
        self.lastConfirmedAt = lastConfirmedAt
        self.expiresAt = expiresAt
        self.statusRaw = status.rawValue
        self.sensitivityRaw = sensitivity.rawValue
        self.sourceRef = sourceRef
        self.supersededBy = supersededBy
    }

    public var category: MemoryFactCategory {
        get { MemoryFactCategory(rawValue: categoryRaw) ?? .general }
        set { categoryRaw = newValue.rawValue }
    }

    public var status: MemoryFactStatus {
        get { MemoryFactStatus(rawValue: statusRaw) ?? .pending }
        set { statusRaw = newValue.rawValue }
    }

    public var sensitivity: MemoryFactSensitivity {
        get { MemoryFactSensitivity(rawValue: sensitivityRaw) ?? .general }
        set { sensitivityRaw = newValue.rawValue }
    }

    /// 随 `lastConfirmedAt` 衰减后的当前有效置信度
    public func effectiveConfidence(now: Date = .now) -> Double {
        MemoryDistillationEngine.effectiveConfidence(
            baseConfidence: confidence,
            lastConfirmedAt: lastConfirmedAt,
            createdAt: createdAt,
            now: now
        )
    }

    public var isActiveForPrompt: Bool {
        guard status == .confirmed, supersededBy == nil else { return false }
        if let exp = expiresAt, exp < .now { return false }
        return true
    }
}
