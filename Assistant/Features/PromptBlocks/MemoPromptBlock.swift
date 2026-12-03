import AssistantCore
import Foundation
import SwiftData

/// 近期备忘块（同时聚合语音备忘与结构化收集箱备忘，彻底打通只进不出的纯文本孤岛）。
struct MemoPromptBlock: PromptBlockProvider {
    let id: PromptBlockID = .memo

    func makeBlock(context: ModelContext, query: String) -> PromptBlock {
        InboxMemoMigrationService.migrateIfNeeded(context: context)

        var voiceDescriptor = FetchDescriptor<VoiceMemo>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        voiceDescriptor.fetchLimit = 2
        let voiceMemos = (try? context.fetch(voiceDescriptor)) ?? []

        let cutoff = Calendar.current.date(byAdding: .day, value: -14, to: .now) ?? .distantPast
        var inboxDescriptor = FetchDescriptor<InboxMemoRecord>(
            predicate: #Predicate<InboxMemoRecord> { !$0.isArchived && $0.createdAt >= cutoff },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        inboxDescriptor.fetchLimit = 3
        let inboxMemos = (try? context.fetch(inboxDescriptor)) ?? []

        var parts: [String] = []
        for m in voiceMemos.prefix(2) {
            let snippet = (m.summary ?? m.transcription ?? "").prefix(30)
            parts.append(snippet.isEmpty ? m.title : "\(m.title)：\(snippet)")
        }
        for item in inboxMemos.prefix(3) {
            parts.append(String(item.content.prefix(36)))
        }

        let memoText = parts.isEmpty ? "无" : parts.joined(separator: "；")
        return PromptBlock(id: id, text: "• 近期备忘与收集箱：\(memoText)")
    }
}
