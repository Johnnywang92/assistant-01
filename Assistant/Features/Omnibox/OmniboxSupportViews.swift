import SwiftData
import SwiftUI

// MARK: - 收集箱列表（memo.inbox 落地的备忘内容）

struct OmniboxMemoListView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \InboxMemoRecord.createdAt, order: .reverse)
    private var allMemos: [InboxMemoRecord]
    @State private var showArchived = false

    private var visibleMemos: [InboxMemoRecord] {
        allMemos.filter { showArchived ? $0.isArchived : !$0.isArchived }
    }

    private var archivedCount: Int {
        allMemos.filter(\.isArchived).count
    }

    var body: some View {
        NavigationStack {
            Group {
                if visibleMemos.isEmpty {
                    ContentUnavailableView(
                        L10n.tr(showArchived ? "没有已归档的收集箱备忘" : "收集箱是空的"),
                        systemImage: showArchived ? "archivebox" : "tray",
                        description: Text(L10n.tr(showArchived ? "归档后的随手备忘会暂存在这里" : "投喂口无法归类的随手内容都会先落在这里"))
                    )
                } else {
                    List {
                        ForEach(visibleMemos) { memo in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(memo.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if memo.distilledAt != nil {
                                        Text(L10n.tr("已整理"))
                                            .font(.caption2)
                                            .foregroundStyle(.purple)
                                    }
                                }
                                Text(memo.content)
                                    .font(.subheadline)
                            }
                            .padding(.vertical, 2)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    memo.isArchived.toggle()
                                    context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "更新收集箱状态") }
                                } label: {
                                    Label(
                                        L10n.tr(memo.isArchived ? "恢复" : "归档"),
                                        systemImage: memo.isArchived ? "tray.and.arrow.up" : "archivebox"
                                    )
                                }
                                .tint(memo.isArchived ? .blue : .orange)
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                context.delete(visibleMemos[index])
                            }
                            context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "删除收集箱备忘") }
                        }
                    }
                }
            }
            .navigationTitle(L10n.tr(showArchived ? "已归档备忘" : "收集箱"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if archivedCount > 0 || showArchived {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(showArchived ? L10n.tr("收件箱") : "\(L10n.tr("归档"))(\(archivedCount))") {
                            showArchived.toggle()
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(L10n.tr("关闭")) { dismiss() }
                }
            }
            .onAppear {
                InboxMemoMigrationService.migrateIfNeeded(context: context)
            }
        }
    }
}

// MARK: - 历史投喂（事务列表 + 跨启动撤销）

struct OmniboxHistoryView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \OmniboxTransaction.createdAt, order: .reverse)
    private var transactions: [OmniboxTransaction]
    @State private var undoError: String?
    @State private var showUndoError = false

    var body: some View {
        NavigationStack {
            Group {
                if transactions.isEmpty {
                    ContentUnavailableView(
                        L10n.tr("还没有投喂记录"),
                        systemImage: "clock.arrow.circlepath",
                        description: Text(L10n.tr("每次投喂都会在这里留一条可追溯的事务"))
                    )
                } else {
                    List {
                        ForEach(transactions) { transaction in
                            transactionRow(transaction)
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                context.delete(transactions[index])
                            }
                            context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "保存") }
                        }
                    }
                }
            }
            .navigationTitle(L10n.tr("投喂历史"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(L10n.tr("关闭")) { dismiss() }
                }
            }
            .alert(L10n.tr("撤销失败"), isPresented: $showUndoError) {
                Button(L10n.tr("好"), role: .cancel) {}
            } message: {
                Text(undoError ?? "")
            }
        }
    }

    private func transactionRow(_ transaction: OmniboxTransaction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(transaction.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                statusTag(transaction.status)
                Spacer()
                Text(transaction.engineRaw == "llm" ? "AI" : L10n.tr("规则"))
                    .font(.caption2.bold())
                    .foregroundStyle(.purple)
                if transaction.imageCount > 0 {
                    Label("\(transaction.imageCount)", systemImage: "photo.on.rectangle")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(transaction.decodedActions) { action in
                Label(
                    action.summary.isEmpty ? action.capability.displayName : action.summary,
                    systemImage: action.capability.systemImage
                )
                .font(.caption)
                .lineLimit(1)
            }

            if transaction.status == .executed, let tokens = decodedUndoTokens(transaction), !tokens.isEmpty {
                Button(role: .destructive) {
                    undo(transaction, tokens: tokens)
                } label: {
                    Label(L10n.tr("撤销此次投喂"), systemImage: "arrow.uturn.backward")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 2)
    }

    private func statusTag(_ status: OmniboxTransactionStatus) -> some View {
        let (text, color): (String, Color) = {
            switch status {
            case .planned: return (L10n.tr("未执行"), .gray)
            case .executed: return (L10n.tr("已执行"), .green)
            case .undone: return (L10n.tr("已撤销"), .orange)
            }
        }()
        return Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }

    private func decodedUndoTokens(_ transaction: OmniboxTransaction) -> [OmniboxUndoToken]? {
        guard let undoJSON = transaction.undoJSON else { return nil }
        return try? JSONDecoder().decode([OmniboxUndoToken].self, from: undoJSON)
    }

    private func undo(_ transaction: OmniboxTransaction, tokens: [OmniboxUndoToken]) {
        do {
            try OmniboxExecutor.undoTokens(tokens, context: context)
            transaction.status = .undone
            transaction.undoJSON = nil
            context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "保存") }
            WidgetSnapshotSyncController.shared.refreshSnapshot(context: context)
        } catch {
            undoError = error.localizedDescription
            showUndoError = true
        }
    }
}
