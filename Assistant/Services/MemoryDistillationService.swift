import AssistantCore
import Foundation
import OSLog
import SwiftData

/// 对话与收集箱备忘的幂等记忆蒸馏服务。
///
/// 工程约束（修订版方案）：
/// 1. **先落库、后打标、最后才允许删原始流水**：先写入 `MemoryFact` 并 `save()` 成功后，
///    再给源记录写入 `distilledAt`；若中途崩溃，源记录 `distilledAt` 仍为 nil，下次可幂等重试。
/// 2. **默认不静默生效**：所有蒸馏出的事实一律以 `.pending`（待确认）状态落库，由用户在「小助记得你什么」页确认或删除。
/// 3. **尊重拒绝记录**：与已有 `.pending / .confirmed / .rejected` 事实归一化后重复的候选项不再重复打扰。
@MainActor
final class MemoryDistillationService {
    static let shared = MemoryDistillationService()

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Assistant", category: "MemoryDistillation")

    private init() {}

    /// 蒸馏一批即将过期或待整理的对话记录。
    /// - Returns: `true` 表示全部蒸馏并落盘成功，调用方可以安全执行后续清理；`false` 表示落盘失败，禁止删除源记录。
    @discardableResult
    func distillDialogueRecords(
        _ records: [DialogueMessageRecord],
        context: ModelContext,
        now: Date = .now
    ) -> Bool {
        let targets = records.filter { $0.distilledAt == nil }
        guard !targets.isEmpty else { return true }

        var existingKeys = loadExistingFactKeys(context: context)
        var insertedFacts: [MemoryFact] = []

        for record in targets where record.isUser {
            let candidates = MemoryDistillationEngine.extractCandidates(
                from: record.text,
                sourceRef: record.id.uuidString,
                sourceType: "dialogue"
            )
            for candidate in candidates {
                let key = MemoryDistillationEngine.normalizeKey(candidate.content)
                guard !key.isEmpty, !existingKeys.contains(key) else { continue }
                existingKeys.insert(key)

                let fact = MemoryFact(
                    category: candidate.category,
                    content: candidate.content,
                    confidence: candidate.confidence,
                    sourceType: candidate.sourceType,
                    createdAt: now,
                    status: .pending,
                    sensitivity: candidate.sensitivity,
                    sourceRef: candidate.sourceRef
                )
                context.insert(fact)
                insertedFacts.append(fact)
            }
        }

        // 第 1 步：先把新提取的 MemoryFact 落盘
        if !insertedFacts.isEmpty {
            do {
                try context.save()
            } catch {
                Self.log.error("蒸馏事实落盘失败，中止清理保护源数据: \(error.localizedDescription, privacy: .private)")
                return false
            }
        }

        // 第 2 步：落盘成功后，再给源记录打上 distilledAt 幂等标记
        for record in targets {
            record.distilledAt = now
        }
        do {
            try context.save()
            return true
        } catch {
            Self.log.error("标记对话 distilledAt 失败: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    /// 主动扫描全部尚未蒸馏的收集箱备忘与近期用户对话，返回本次新生成的待确认记忆条数。
    @discardableResult
    func distillPendingSources(context: ModelContext, now: Date = .now) -> Int {
        guard RetentionFeatureFlags.memoryDistillationEnabled else { return 0 }

        InboxMemoMigrationService.migrateIfNeeded(context: context)

        var existingKeys = loadExistingFactKeys(context: context)
        var newlyCreatedCount = 0

        // 1. 蒸馏未处理的收集箱备忘
        let pendingMemos = (try? context.fetch(FetchDescriptor<InboxMemoRecord>(
            predicate: #Predicate { $0.distilledAt == nil }
        ))) ?? []

        var memoFactsInserted = false
        for memo in pendingMemos {
            let candidates = MemoryDistillationEngine.extractCandidates(
                from: memo.content,
                sourceRef: memo.id.uuidString,
                sourceType: "inboxMemo"
            )
            for candidate in candidates {
                let key = MemoryDistillationEngine.normalizeKey(candidate.content)
                guard !key.isEmpty, !existingKeys.contains(key) else { continue }
                existingKeys.insert(key)

                let fact = MemoryFact(
                    category: candidate.category,
                    content: candidate.content,
                    confidence: candidate.confidence,
                    sourceType: candidate.sourceType,
                    createdAt: now,
                    status: .pending,
                    sensitivity: candidate.sensitivity,
                    sourceRef: candidate.sourceRef
                )
                context.insert(fact)
                newlyCreatedCount += 1
                memoFactsInserted = true
            }
        }

        if memoFactsInserted {
            do {
                try context.save()
            } catch {
                Self.log.error("备忘蒸馏事实落盘失败: \(error.localizedDescription, privacy: .private)")
                return 0
            }
        }

        if !pendingMemos.isEmpty {
            for memo in pendingMemos {
                memo.distilledAt = now
            }
            do {
                try context.save()
            } catch {
                Self.log.error("备忘蒸馏标记落盘失败: \(error.localizedDescription, privacy: .private)")
            }
        }

        // 2. 蒸馏未处理的用户对话
        let pendingDialogues = (try? context.fetch(FetchDescriptor<DialogueMessageRecord>(
            predicate: #Predicate { $0.distilledAt == nil }
        ))) ?? []

        if !pendingDialogues.isEmpty {
            let beforeCount = (try? context.fetchCount(FetchDescriptor<MemoryFact>())) ?? 0
            _ = distillDialogueRecords(pendingDialogues, context: context, now: now)
            let afterCount = (try? context.fetchCount(FetchDescriptor<MemoryFact>())) ?? 0
            newlyCreatedCount += max(0, afterCount - beforeCount)
        }

        return newlyCreatedCount
    }

    private func loadExistingFactKeys(context: ModelContext) -> Set<String> {
        let allFacts = (try? context.fetch(FetchDescriptor<MemoryFact>())) ?? []
        var keys = Set<String>()
        for fact in allFacts where fact.supersededBy == nil {
            let key = MemoryDistillationEngine.normalizeKey(fact.content)
            if !key.isEmpty {
                keys.insert(key)
            }
        }
        return keys
    }
}
