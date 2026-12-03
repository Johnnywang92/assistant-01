import Foundation
import SwiftData

/// 结构化收集箱备忘模型（替代纯文本 `Documents/omnibox_memo.txt`）。
///
/// 设计要点：
/// - 解决旧版纯文本“只进不出的垃圾桶”问题，支持归档、搜索与 `MemoPromptBlock` 读取
/// - 预置 `distilledAt: Date?` 标记，供第 5 周记忆蒸馏管道实现幂等抽取与安全过期清理
@Model
public final class InboxMemoRecord {
    public var id: UUID
    public var content: String
    public var createdAt: Date
    public var isArchived: Bool
    /// 蒸馏时间戳（非空表示已进入记忆蒸馏流程，用于幂等保护）
    public var distilledAt: Date?
    /// 来源（omnibox / legacy_migration）
    public var sourceRaw: String

    public init(
        id: UUID = UUID(),
        content: String,
        createdAt: Date = .now,
        isArchived: Bool = false,
        distilledAt: Date? = nil,
        sourceRaw: String = "omnibox"
    ) {
        self.id = id
        self.content = content
        self.createdAt = createdAt
        self.isArchived = isArchived
        self.distilledAt = distilledAt
        self.sourceRaw = sourceRaw
    }
}

/// 一次性、幂等地将旧版 `Documents/omnibox_memo.txt` 迁移到 `InboxMemoRecord`。
/// 迁移完成后将旧文件重命名为 `omnibox_memo.txt.migrated`，不直接删原文件以防数据丢失。
@MainActor
enum InboxMemoMigrationService {
    private static let migratedFlagKey = "inbox_memo_txt_migrated_v1"

    private static let lineDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func migrateIfNeeded(context: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: migratedFlagKey) else { return }

        let url = MemoCapabilityProvider.memoFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let raw = try? String(contentsOf: url, encoding: .utf8) else {
            UserDefaults.standard.set(true, forKey: migratedFlagKey)
            return
        }

        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if !lines.isEmpty {
            for line in lines {
                let (date, text) = parseLine(line)
                guard !text.isEmpty else { continue }
                let record = InboxMemoRecord(
                    content: text,
                    createdAt: date ?? .now,
                    isArchived: false,
                    sourceRaw: "legacy_migration"
                )
                context.insert(record)
            }
            let saved = context.saveReportingFailure { error in
                SaveFailureCenter.shared.report(error, action: "迁移收集箱备忘")
            }
            guard saved else { return }
        }

        // 重命名留档，避免重复导入也不物理销毁原文件
        let backupURL = url.deletingLastPathComponent().appendingPathComponent("omnibox_memo.txt.migrated")
        if FileManager.default.fileExists(atPath: backupURL.path) {
            try? FileManager.default.removeItem(at: backupURL)
        }
        try? FileManager.default.moveItem(at: url, to: backupURL)
        UserDefaults.standard.set(true, forKey: migratedFlagKey)
    }

    private static func parseLine(_ line: String) -> (Date?, String) {
        if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
            let dateStr = String(line[line.index(after: line.startIndex)..<end])
            let content = String(line[line.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            return (lineDateFormatter.date(from: dateStr), content)
        }
        return (nil, line)
    }
}
