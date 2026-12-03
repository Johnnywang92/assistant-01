import AssistantCore
import SwiftData
import SwiftUI

/// 「小助记得你什么」长期记忆管理页：
/// - 所有 L3 记忆对用户完全透明：可见、可改、可删
/// - 蒸馏出的新事实先进入「待确认」队列，用户一键确认后才会注入端侧大模型
struct MemoryFactCenterView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \MemoryFact.createdAt, order: .reverse)
    private var allFacts: [MemoryFact]

    @State private var showingAddSheet = false
    @State private var editingFact: MemoryFact?
    @State private var distillToast: String?

    private var pendingFacts: [MemoryFact] {
        allFacts.filter { $0.status == .pending && $0.supersededBy == nil }
    }

    private var confirmedFacts: [MemoryFact] {
        allFacts
            .filter { $0.isActiveForPrompt }
            .sorted { $0.effectiveConfidence() > $1.effectiveConfidence() }
    }

    var body: some View {
        List {
            if let toast = distillToast {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.purple)
                        Text(toast)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // 1. 待确认队列
            if !pendingFacts.isEmpty {
                Section {
                    ForEach(pendingFacts) { fact in
                        pendingRow(fact)
                    }
                } header: {
                    Text("\(L10n.tr("待你确认"))（\(pendingFacts.count)）")
                } footer: {
                    Text(L10n.tr("小助从近期对话与收集箱中整理出的候选记忆，确认后才会在相关话题下生效。"))
                }
            }

            // 2. 已确认生效的长期记忆
            Section {
                if confirmedFacts.isEmpty {
                    ContentUnavailableView(
                        L10n.tr("还没有已确认的长期记忆"),
                        systemImage: "brain",
                        description: Text(L10n.tr("你可以手动添加一条偏好，或点右上角整理近期对话与收集箱"))
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(confirmedFacts) { fact in
                        confirmedRow(fact)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                editingFact = fact
                            }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            deleteConfirmedFact(confirmedFacts[idx])
                        }
                    }
                }
            } header: {
                Text("\(L10n.tr("小助已记住"))（\(confirmedFacts.count)）")
            } footer: {
                Text(L10n.tr("健康与财务类记忆仅在你聊到相关话题时才会被参考，久未确认的条目会自动降权。"))
            }
        }
        .navigationTitle(L10n.tr("小助记得你什么"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    runDistillationNow()
                } label: {
                    Image(systemName: "wand.and.stars")
                }
                .accessibilityLabel(L10n.tr("整理近期对话与备忘"))

                Button {
                    showingAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(L10n.tr("添加一条记忆"))
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            MemoryFactEditorSheet(existingFact: nil) { content, category, sensitivity in
                let fact = MemoryFact(
                    category: category,
                    content: content,
                    confidence: 1.0,
                    sourceType: "manual",
                    createdAt: .now,
                    lastConfirmedAt: .now,
                    status: .confirmed,
                    sensitivity: sensitivity
                )
                context.insert(fact)
                context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "保存长期记忆") }
                RetentionMetricsService.shared.recordMemoryFactConfirmed()
            }
        }
        .sheet(item: $editingFact) { fact in
            MemoryFactEditorSheet(existingFact: fact) { newContent, newCategory, newSensitivity in
                supersedeFact(fact, content: newContent, category: newCategory, sensitivity: newSensitivity)
            }
        }
    }

    private func pendingRow(_ fact: MemoryFact) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                categoryBadge(fact.category)
                sensitivityBadge(fact.sensitivity)
                Spacer()
                Text(fact.sourceTypeRaw == "dialogue" ? L10n.tr("来自对话") : L10n.tr("来自收集箱"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(fact.content)
                .font(.subheadline)
            HStack(spacing: 10) {
                Button {
                    confirmFact(fact)
                } label: {
                    Label(L10n.tr("确认记住"), systemImage: "checkmark.circle.fill")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                Button(role: .destructive) {
                    rejectFact(fact)
                } label: {
                    Label(L10n.tr("不需要"), systemImage: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }

    private func confirmedRow(_ fact: MemoryFact) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                categoryBadge(fact.category)
                sensitivityBadge(fact.sensitivity)
                Spacer()
                let pct = Int((fact.effectiveConfidence() * 100).rounded())
                Text("权重 \(pct)%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(fact.content)
                .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    private func categoryBadge(_ category: MemoryFactCategory) -> some View {
        Text(L10n.tr(category.displayName))
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.purple.opacity(0.12), in: Capsule())
            .foregroundStyle(.purple)
    }

    private func sensitivityBadge(_ sensitivity: MemoryFactSensitivity) -> some View {
        let (label, color): (String, Color) = {
            switch sensitivity {
            case .general: return ("普通", .secondary)
            case .health: return ("健康 · 话题门控", .teal)
            case .finance: return ("财务 · 话题门控", .orange)
            }
        }()
        return Text(L10n.tr(label))
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
            .foregroundStyle(color)
    }

    private func confirmFact(_ fact: MemoryFact) {
        fact.status = .confirmed
        fact.lastConfirmedAt = .now
        context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "确认记忆") }
        RetentionMetricsService.shared.recordMemoryFactConfirmed()
        Haptic.light()
    }

    private func rejectFact(_ fact: MemoryFact) {
        fact.status = .rejected
        context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "拒绝记忆") }
        RetentionMetricsService.shared.recordMemoryFactDeleted()
        Haptic.light()
    }

    private func deleteConfirmedFact(_ fact: MemoryFact) {
        fact.status = .rejected
        context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "删除记忆") }
        RetentionMetricsService.shared.recordMemoryFactDeleted()
    }

    /// 修订版覆盖语义：编辑旧事实时创建新事实并用 `supersededBy` 关联旧记录
    private func supersedeFact(
        _ oldFact: MemoryFact,
        content: String,
        category: MemoryFactCategory,
        sensitivity: MemoryFactSensitivity
    ) {
        let replacement = MemoryFact(
            category: category,
            content: content,
            confidence: 1.0,
            sourceType: oldFact.sourceTypeRaw,
            createdAt: .now,
            lastConfirmedAt: .now,
            status: .confirmed,
            sensitivity: sensitivity,
            sourceRef: oldFact.sourceRef
        )
        oldFact.supersededBy = replacement.id
        context.insert(replacement)
        context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "更新长期记忆") }
    }

    private func runDistillationNow() {
        let wasEnabled = RetentionFeatureFlags.memoryDistillationEnabled
        if !wasEnabled {
            RetentionFeatureFlags.memoryDistillationEnabled = true
        }
        let added = MemoryDistillationService.shared.distillPendingSources(context: context)
        if !wasEnabled {
            RetentionFeatureFlags.memoryDistillationEnabled = false
        }
        distillToast = added > 0
            ? "新整理出 \(added) 条候选记忆，请在上方「待你确认」中查看。"
            : "近期对话与收集箱暂时没有发现新的长期偏好。"
        Haptic.light()
    }
}

// MARK: - 手动添加 / 编辑记忆表单

private struct MemoryFactEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existingFact: MemoryFact?
    let onSave: (String, MemoryFactCategory, MemoryFactSensitivity) -> Void

    @State private var content: String = ""
    @State private var category: MemoryFactCategory = .preference
    @State private var sensitivity: MemoryFactSensitivity = .general

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.tr("记忆内容")) {
                    TextField(L10n.tr("例如：对花生过敏 / 每月 10 号发工资"), text: $content, axis: .vertical)
                        .lineLimit(2...4)
                }
                Section(L10n.tr("分类与敏感分级")) {
                    Picker(L10n.tr("类别"), selection: $category) {
                        ForEach(MemoryFactCategory.allCases) { item in
                            Text(L10n.tr(item.displayName)).tag(item)
                        }
                    }
                    Picker(L10n.tr("敏感分级"), selection: $sensitivity) {
                        Text(L10n.tr("普通")).tag(MemoryFactSensitivity.general)
                        Text(L10n.tr("健康（仅健康话题注入）")).tag(MemoryFactSensitivity.health)
                        Text(L10n.tr("财务（仅财务话题注入）")).tag(MemoryFactSensitivity.finance)
                    }
                }
            }
            .navigationTitle(existingFact == nil ? L10n.tr("添加长期记忆") : L10n.tr("编辑记忆"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("保存")) {
                        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        onSave(trimmed, category, sensitivity)
                        dismiss()
                    }
                    .disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let existingFact {
                    content = existingFact.content
                    category = existingFact.category
                    sensitivity = existingFact.sensitivity
                }
            }
        }
    }
}

// MARK: - 记忆与留存灰度开关 + 本地指标诊断面板

struct RetentionLabSettingsView: View {
    @AppStorage(RetentionFeatureFlags.microInsightEnabledKey) private var microInsightEnabled: Bool = true
    @AppStorage(RetentionFeatureFlags.microInsightDailyCapKey) private var microInsightDailyCap: Int = MicroInsightEngine.defaultDailyCap
    @AppStorage(RetentionFeatureFlags.userProfilePromptBlockEnabledKey) private var userProfileBlockEnabled: Bool = false
    @AppStorage(RetentionFeatureFlags.eveningWrapUpEnabledKey) private var eveningWrapUpEnabled: Bool = false
    @AppStorage(RetentionFeatureFlags.crossDomainReportEnabledKey) private var crossDomainReportEnabled: Bool = false
    @AppStorage(RetentionFeatureFlags.memoryDistillationEnabledKey) private var memoryDistillationEnabled: Bool = false

    @ObservedObject private var metrics = RetentionMetricsService.shared

    var body: some View {
        let summary = metrics.summary()
        Form {
            Section(L10n.tr("阶段功能开关（端侧灰度）")) {
                Toggle(L10n.tr("第 1 周 · Omnibox 即时微洞察"), isOn: $microInsightEnabled)
                Stepper("\(L10n.tr("每日微洞察上限"))：\(microInsightDailyCap) 次", value: $microInsightDailyCap, in: 1...20)
                Toggle(L10n.tr("第 2 周 · 个人画像 Prompt 块（≤300 tok）"), isOn: $userProfileBlockEnabled)
                Toggle(L10n.tr("第 3 周 · 晚间 15 秒收口卡"), isOn: $eveningWrapUpEnabled)
                Toggle(L10n.tr("第 3 周 · 周报跨领域洞察与避坑账单"), isOn: $crossDomainReportEnabled)
                Toggle(L10n.tr("第 5 周 · 对话/备忘自动蒸馏（待确认模式）"), isOn: $memoryDistillationEnabled)
            }

            Section {
                metricRow("次日留存 / 7 日留存", "\(summary.day1Retained ? "是" : "否") / \(summary.day7Retained ? "是" : "否")")
                metricRow("近 7 天记录次数 / 记录天数", "\(summary.weeklyRecordCount) 次 / \(summary.weeklyActiveRecordDays) 天")
                metricRow("微洞察 曝光 / 点击 / 关闭", "\(summary.microInsightShown) / \(summary.microInsightClicks) / \(summary.microInsightDismisses)")
                if let ratio = summary.microInsightClickToDismissRatio {
                    metricRow("微洞察点击/关闭比", String(format: "%.2f", ratio))
                }
                if let wrapRate = summary.wrapUpRecoveryRate {
                    metricRow("收口卡补录率", "\(Int((wrapRate * 100).rounded()))%")
                }
                if let confirmRate = summary.memoryFactConfirmRate, let deleteRate = summary.memoryFactDeleteRate {
                    metricRow("记忆确认率 / 删除率", "\(Int((confirmRate * 100).rounded()))% / \(Int((deleteRate * 100).rounded()))%")
                }
            } header: {
                Text(L10n.tr("端侧核心指标（仅本机可见）"))
            } footer: {
                Text(L10n.tr("所有指标仅存于本机 UserDefaults，不上传任何服务器。"))
            }
        }
        .navigationTitle(L10n.tr("记忆与留存实验"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func metricRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(L10n.tr(title))
            Spacer()
            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
