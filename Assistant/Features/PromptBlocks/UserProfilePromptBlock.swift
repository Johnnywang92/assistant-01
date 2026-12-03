import AssistantCore
import Foundation
import SwiftData

/// 最小版用户综合画像提示词块（带 300 token 上限与敏感话题门控）。
///
/// 第 2 周：聚合 `DietaryPreferenceService.promptSummary`（并预留已确认 `MemoryFact` 入口）；
/// 受 `RetentionFeatureFlags.userProfilePromptBlockEnabled` 开关控制，关闭或无有效内容时返回空文本（零 token 占用）。
struct UserProfilePromptBlock: PromptBlockProvider {
    let id: PromptBlockID = .userProfile

    func makeBlock(context: ModelContext, query: String) -> PromptBlock {
        guard RetentionFeatureFlags.userProfilePromptBlockEnabled else {
            return PromptBlock(id: id, text: "")
        }

        let dietarySummary = DietaryPreferenceService.shared.promptSummary(with: context)

        // 仅注入已确认、未过期、未被覆盖的长期记忆事实，并按衰减后的有效置信度排序
        let confirmedRaw = MemoryFactStatus.confirmed.rawValue
        let confirmedRecords = (try? context.fetch(FetchDescriptor<MemoryFact>(
            predicate: #Predicate<MemoryFact> { $0.statusRaw == confirmedRaw && $0.supersededBy == nil }
        ))) ?? []

        let now = Date.now
        let confirmedFacts: [UserProfileFactSnippet] = confirmedRecords
            .filter { $0.isActiveForPrompt }
            .map { fact in
                UserProfileFactSnippet(
                    content: fact.content,
                    sensitivity: fact.sensitivity,
                    weight: fact.effectiveConfidence(now: now)
                )
            }

        let composed = UserProfilePromptComposer.compose(
            dietarySummary: dietarySummary,
            confirmedFacts: confirmedFacts,
            query: query,
            maxTokens: UserProfilePromptComposer.defaultMaxTokens,
            maxFacts: UserProfilePromptComposer.defaultMaxFacts
        ) ?? ""

        return PromptBlock(id: id, text: composed)
    }
}
