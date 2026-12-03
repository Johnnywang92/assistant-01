import AssistantCore
import SwiftData
import SwiftUI
import UIKit

/// 出差模式与报销中心：管理出差行程、核对发票凭证、批量核销已报销，以及一键导出 PDF / CSV / Markdown 报销单。
struct BusinessTripReimbursementView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @ObservedObject private var tripManager = BusinessTripModeManager.shared
    @Query(sort: \ExpenseRecord.date, order: .reverse) private var allRecords: [ExpenseRecord]

    /// 选中的行程过滤作用域（nil 表示「全部报销记录」）
    @State private var selectedTripTag: String? = nil
    @State private var hasInitializedSelection = false
    @State private var showOnlyMissingReceipt = false
    @State private var showOnlyPending = false

    @State private var showingTripEditor = false
    @State private var isEditingActiveTrip = false
    @State private var showingEndTripConfirm = false
    @State private var showingBatchReimburseConfirm = false
    @State private var showingAddExpenseSheet = false
    @State private var recordToEdit: ExpenseRecord? = nil

    @State private var sharePayload: ShareExportPayload? = nil
    @State private var toastMessage: String? = nil

    private struct ShareExportPayload: Identifiable {
        let id = UUID()
        let items: [Any]
    }

    /// 所有与报销/出差相关的支出记录（待报销、已报销，或带有出差/项目标签的支出）。
    private var reimbursementRecords: [ExpenseRecord] {
        allRecords.filter { record in
            guard !record.isIncome else { return false }
            let hasTag = (record.projectTag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            return record.isPending || record.isReimbursed || hasTag
        }
    }

    /// 所有可选的行程标签列表（当前进行中优先，其次历史行程与账单中出现的标签）。
    private var availableTripTags: [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for tag in tripManager.suggestedTripTags {
            if seen.insert(tag).inserted {
                result.append(tag)
            }
        }
        for record in reimbursementRecords {
            if let tag = record.projectTag?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tag.isEmpty,
               seen.insert(tag).inserted {
                result.append(tag)
            }
        }
        return result
    }

    /// 按当前选中的行程过滤后的记录（用于汇总和导出）。
    private var scopedRecords: [ExpenseRecord] {
        guard let selectedTripTag, !selectedTripTag.isEmpty else {
            return reimbursementRecords
        }
        return reimbursementRecords.filter {
            $0.projectTag?.trimmingCharacters(in: .whitespacesAndNewlines) == selectedTripTag
        }
    }

    /// 按「仅看缺票 / 仅看待报销」进一步筛选的展示列表。
    private var displayedRecords: [ExpenseRecord] {
        scopedRecords.filter { record in
            if showOnlyMissingReceipt && record.receiptImageData != nil { return false }
            if showOnlyPending && record.isReimbursed { return false }
            return true
        }
    }

    private var currentScopeTitle: String {
        selectedTripTag ?? "全部出差报销"
    }

    private var summary: ReimbursementTripSummary {
        BusinessTripReimbursementFormatter.summarize(
            items: scopedRecords.map { $0.toReimbursementItem() },
            tripName: currentScopeTitle
        )
    }

    var body: some View {
        NavigationStack {
            List {
                tripModeStatusSection
                if !tripManager.recentTrips.isEmpty {
                    Section {
                        NavigationLink {
                            TripArchiveListView(initialFilter: .business)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(.indigo)
                                Text("查看已结束的出差账本")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(tripManager.recentTrips.count) 次")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !availableTripTags.isEmpty {
                    tripScopePickerSection
                }
                summaryOverviewSection
                actionsSection
                recordsListSection
            }
            .listStyle(.insetGrouped)
            .themedScrollContentBackground()
            .themedAppBackground()
            .navigationTitle("出差模式与报销")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingAddExpenseSheet = true
                    } label: {
                        Label("记报销", systemImage: "plus")
                    }
                }
            }
            .onAppear {
                if !hasInitializedSelection {
                    hasInitializedSelection = true
                    if let activeName = tripManager.activeTripName {
                        selectedTripTag = activeName
                    }
                }
            }
            .sheet(isPresented: $showingTripEditor) {
                BusinessTripEditorSheet(
                    existingTrip: isEditingActiveTrip ? tripManager.activeTrip : nil
                ) { newName in
                    selectedTripTag = newName
                    showToast(isEditingActiveTrip ? "已更新出差行程设置" : "已开启出差模式：\(newName)")
                }
            }
            .sheet(isPresented: $showingAddExpenseSheet) {
                AddOrEditExpenseSheet(
                    recordToEdit: nil,
                    initialProjectTag: selectedTripTag ?? tripManager.activeTripName,
                    initialPending: true
                )
            }
            .sheet(item: $recordToEdit) { record in
                AddOrEditExpenseSheet(recordToEdit: record)
            }
            .sheet(item: $sharePayload) { payload in
                ShareActivityView(activityItems: payload.items)
            }
            .alert("结束本次出差？", isPresented: $showingEndTripConfirm) {
                Button("结束出差", role: .destructive) {
                    let endedName = tripManager.activeTripName ?? "本次出差"
                    tripManager.endActiveTrip()
                    Haptic.success()
                    showToast("已结束「\(endedName)」，仍可继续补票和导出报销单")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("结束后新增记账将恢复普通个人模式；本次出差的报销账单会完整保留，随时可导出报销单。")
            }
            .alert("全部标记为已报销？", isPresented: $showingBatchReimburseConfirm) {
                Button("确认核销（\(summary.pendingCount) 笔）") {
                    markAllScopedPendingAsReimbursed()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将「\(currentScopeTitle)」下 \(summary.pendingCount) 笔待报销记录（共 ¥\(String(format: "%.2f", summary.pendingAmount))）标记为已报销，不会计入个人日常支出。")
            }
            .overlay(alignment: .bottom) {
                if let toast = toastMessage {
                    Text(toast)
                        .font(.footnote.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.black.opacity(0.85)))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.bottom, 24)
                }
            }
        }
    }

    // MARK: - 1. 出差模式控制卡

    private var tripModeStatusSection: some View {
        Section {
            if let trip = tripManager.activeTrip, trip.isActive {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(Color.indigo.opacity(0.16))
                                .frame(width: 40, height: 40)
                            Image(systemName: "briefcase.fill")
                                .font(.headline)
                                .foregroundStyle(.indigo)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(trip.name)
                                    .font(.headline)
                                Text("出差中")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.indigo.opacity(0.15)))
                                    .foregroundStyle(.indigo)
                            }

                            let currency = ExpenseCurrency(rawValue: trip.defaultCurrencyCode) ?? .cny
                            let destPart = trip.destination.isEmpty ? "" : "\(trip.destination) · "
                            let autoPart = trip.autoMarkReimbursable ? "自动标待报销" : "手动标报销"
                            Text("\(destPart)\(currency.flag) \(currency.rawValue) · \(autoPart)")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text("开始于 \(trip.startDate.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }

                        Spacer()
                    }

                    HStack(spacing: 10) {
                        Button {
                            isEditingActiveTrip = true
                            showingTripEditor = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "slider.horizontal.3")
                                Text("修改行程")
                            }
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(role: .destructive) {
                            showingEndTripConfirm = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "flag.checkered")
                                Text("结束出差")
                            }
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(Color(.tertiarySystemFill))
                                .frame(width: 40, height: 40)
                            Image(systemName: "briefcase")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("未开启出差模式")
                                .font(.headline)
                            Text("开启后，所有速记、语音、拍单据和万能框支出将自动归集到同一行程并标记待报销，不占用个人月预算。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Button {
                        isEditingActiveTrip = false
                        showingTripEditor = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "airplane.departure")
                            Text("开启出差模式")
                        }
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("出差模式状态")
        }
    }

    // MARK: - 2. 行程范围切换

    private var tripScopePickerSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    scopeChip(title: "全部报销", isSelected: selectedTripTag == nil) {
                        selectedTripTag = nil
                    }
                    ForEach(availableTripTags, id: \.self) { tag in
                        let isCurrent = tag == tripManager.activeTripName
                        scopeChip(
                            title: isCurrent ? "💼 \(tag)" : "#\(tag)",
                            isSelected: selectedTripTag == tag
                        ) {
                            selectedTripTag = tag
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("按出差行程筛选")
        }
    }

    private func scopeChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptic.selection()
            action()
        } label: {
            Text(title)
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(isSelected ? Color.indigo : Color(.tertiarySystemFill))
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. 报销汇总概览卡

    private var summaryOverviewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    summaryMetricCard(
                        title: "报销总额",
                        value: String(format: "¥%.2f", summary.totalAmount),
                        subtitle: "共 \(summary.itemCount) 笔",
                        color: .primary
                    )
                    summaryMetricCard(
                        title: "待报销",
                        value: String(format: "¥%.2f", summary.pendingAmount),
                        subtitle: "\(summary.pendingCount) 笔",
                        color: .orange
                    )
                    summaryMetricCard(
                        title: "已报销",
                        value: String(format: "¥%.2f", summary.reimbursedAmount),
                        subtitle: "\(summary.reimbursedCount) 笔",
                        color: .green
                    )
                }

                // 凭证完整度提示条
                HStack(spacing: 8) {
                    Image(systemName: summary.missingReceiptCount == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(summary.missingReceiptCount == 0 ? .green : .orange)
                    if summary.itemCount == 0 {
                        Text("当前行程暂无报销记录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if summary.missingReceiptCount == 0 {
                        Text("发票凭证已齐全（\(summary.receiptAttachedCount)/\(summary.itemCount)）")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    } else {
                        Text("凭证完整度 \(summary.receiptAttachedCount)/\(summary.itemCount)，还有 \(summary.missingReceiptCount) 笔缺发票")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: AppRadius.small)
                        .fill(summary.missingReceiptCount == 0 ? Color.green.opacity(0.08) : Color.orange.opacity(0.10))
                )

                // 分类小计胶囊
                if !summary.categoryBreakdown.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("费用分类汇总")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(summary.categoryBreakdown) { cat in
                                    HStack(spacing: 4) {
                                        Text(cat.categoryName)
                                            .font(.caption2.weight(.medium))
                                        Text(String(format: "¥%.1f", cat.amount))
                                            .font(.caption2.monospacedDigit().bold())
                                            .foregroundStyle(.indigo)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(Color.indigo.opacity(0.08)))
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("报销汇总 · \(currentScopeTitle)")
        }
    }

    private func summaryMetricCard(title: String, value: String, subtitle: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.subheadline, design: .rounded).bold())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(RoundedRectangle(cornerRadius: AppRadius.medium).fill(AppColor.surface))
    }

    // MARK: - 4. 导出与一键核销操作栏

    private var actionsSection: some View {
        Section {
            Menu {
                Button {
                    exportPDF(includeReceipts: true)
                } label: {
                    Label("导出 PDF 报销单（含发票附页）", systemImage: "doc.richtext")
                }

                Button {
                    exportPDF(includeReceipts: false)
                } label: {
                    Label("导出 PDF 报销单（仅明细表）", systemImage: "doc.plaintext")
                }

                Button {
                    exportCSV()
                } label: {
                    Label("导出 Excel 表格（CSV）", systemImage: "tablecells")
                }

                Button {
                    copyMarkdownToClipboard()
                } label: {
                    Label("复制报销清单（Markdown）", systemImage: "doc.on.clipboard")
                }
            } label: {
                HStack {
                    Label("一键导出报销单", systemImage: "square.and.arrow.up")
                        .font(.subheadline.bold())
                        .foregroundStyle(.indigo)
                    Spacer()
                    Text("PDF / Excel / 清单")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .disabled(scopedRecords.isEmpty)

            if summary.pendingCount > 0 {
                Button {
                    showingBatchReimburseConfirm = true
                } label: {
                    HStack {
                        Label("一键全部标记已报销", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.bold())
                            .foregroundStyle(.green)
                        Spacer()
                        Text("\(summary.pendingCount) 笔 · ¥\(String(format: "%.2f", summary.pendingAmount))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("报销操作")
        }
    }

    // MARK: - 5. 明细与凭证核对列表

    private var recordsListSection: some View {
        Section {
            if !scopedRecords.isEmpty {
                HStack(spacing: 12) {
                    Toggle("仅看待报销", isOn: $showOnlyPending)
                        .toggleStyle(.button)
                        .controlSize(.mini)
                        .tint(.orange)

                    Toggle("仅看缺发票", isOn: $showOnlyMissingReceipt)
                        .toggleStyle(.button)
                        .controlSize(.mini)
                        .tint(.red)

                    Spacer()

                    Text("显示 \(displayedRecords.count) 笔")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if displayedRecords.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(scopedRecords.isEmpty ? "当前行程还没有报销支出" : "没有符合筛选条件的记录")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if scopedRecords.isEmpty {
                        Text("开启出差模式后直接记账，或点击右上角「+」补录报销单据。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                ForEach(displayedRecords) { item in
                    Button {
                        recordToEdit = item
                    } label: {
                        reimbursementRow(item)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            toggleReimbursedStatus(for: item)
                        } label: {
                            Label(
                                item.isReimbursed ? "恢复待报销" : "已报销",
                                systemImage: item.isReimbursed ? "arrow.uturn.backward.circle" : "checkmark.circle.fill"
                            )
                        }
                        .tint(item.isReimbursed ? .orange : .green)
                    }
                }
            }
        } header: {
            Text("费用明细与凭证核对")
        } footer: {
            Text("点击任意账目可查看或补拍发票凭证；右滑单笔账目可快速切换「待报销 / 已报销」。")
        }
    }

    private func reimbursementRow(_ item: ExpenseRecord) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(item.isReimbursed ? Color.green.opacity(0.14) : Color.indigo.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: item.category.icon)
                    .font(.subheadline)
                    .foregroundStyle(item.isReimbursed ? .green : .indigo)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.body)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(item.date.formatted(date: .numeric, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Text(item.isReimbursed ? "已报销" : "待报销")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(item.isReimbursed ? Color.green.opacity(0.14) : Color.purple.opacity(0.14)))
                        .foregroundStyle(item.isReimbursed ? .green : .purple)

                    if item.receiptImageData != nil {
                        Label("已附票", systemImage: "doc.text.image")
                            .font(.caption2.bold())
                            .foregroundStyle(.blue)
                    } else {
                        Label("缺票", systemImage: "camera.badge.ellipsis")
                            .font(.caption2.bold())
                            .foregroundStyle(.orange)
                    }
                }
                .lineLimit(1)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "¥%.2f", item.amount))
                    .font(.system(.body, design: .rounded).bold())
                if let foreign = item.formattedForeignAmount {
                    Text(foreign)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 动作实现

    private func toggleReimbursedStatus(for item: ExpenseRecord) {
        if item.isReimbursed {
            item.isReimbursed = false
            item.isPending = true
        } else {
            item.isPending = false
            item.isReimbursed = true
        }
        guard context.saveReportingFailure({ SaveFailureCenter.shared.report($0, action: "更新报销状态") }) else {
            Haptic.error()
            return
        }
        Haptic.success()
        showToast(item.isReimbursed ? "已标记为已报销" : "已恢复为待报销")
    }

    private func markAllScopedPendingAsReimbursed() {
        var updatedCount = 0
        for item in scopedRecords where !item.isReimbursed {
            item.isPending = false
            item.isReimbursed = true
            updatedCount += 1
        }
        guard updatedCount > 0 else { return }
        guard context.saveReportingFailure({ SaveFailureCenter.shared.report($0, action: "批量核销报销") }) else {
            Haptic.error()
            return
        }
        Haptic.success()
        showToast("已完成 \(updatedCount) 笔报销核销")
    }

    private func exportPDF(includeReceipts: Bool) {
        do {
            let url = try ReimbursementExporter.writePDFFile(
                tripName: currentScopeTitle,
                records: scopedRecords,
                includeReceiptImages: includeReceipts
            )
            Haptic.success()
            sharePayload = ShareExportPayload(items: [url])
        } catch {
            Haptic.error()
            showToast("导出 PDF 失败：\(error.localizedDescription)")
        }
    }

    private func exportCSV() {
        do {
            let items = scopedRecords.map { $0.toReimbursementItem() }
            let url = try ReimbursementExporter.writeCSVFile(tripName: currentScopeTitle, items: items)
            Haptic.success()
            sharePayload = ShareExportPayload(items: [url])
        } catch {
            Haptic.error()
            showToast("导出 CSV 失败：\(error.localizedDescription)")
        }
    }

    private func copyMarkdownToClipboard() {
        let items = scopedRecords.map { $0.toReimbursementItem() }
        let md = BusinessTripReimbursementFormatter.exportMarkdown(tripName: currentScopeTitle, items: items)
        UIPasteboard.general.string = md
        Haptic.success()
        showToast("已复制报销清单，可直接粘贴到微信/钉钉/飞书")
    }

    private func showToast(_ text: String) {
        AppMotion.animate { toastMessage = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            AppMotion.animate { toastMessage = nil }
        }
    }
}

// MARK: - 开启 / 编辑出差行程弹窗

struct BusinessTripEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tripManager = BusinessTripModeManager.shared

    let existingTrip: BusinessTripSession?
    var onSaved: ((_ tripName: String) -> Void)? = nil

    @State private var name: String = ""
    @State private var destination: String = ""
    @State private var selectedCurrency: ExpenseCurrency = .cny
    @State private var autoMarkReimbursable: Bool = true
    @State private var hasLoaded = false

    private let quickTemplates = ["北京出差", "上海出差", "深圳出差", "广州出差", "杭州出差", "海外出差"]

    private var isEditing: Bool { existingTrip != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("出差行程信息") {
                    TextField("行程名称（如：上海客户拜访）", text: $name)
                    TextField("出差城市 / 目的地（可选）", text: $destination)

                    if !isEditing {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(quickTemplates, id: \.self) { tpl in
                                    Button(tpl) {
                                        name = tpl
                                        if destination.isEmpty && tpl != "海外出差" {
                                            destination = tpl.replacingOccurrences(of: "出差", with: "")
                                        }
                                        Haptic.selection()
                                    }
                                    .font(.caption.bold())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color.indigo.opacity(0.12)))
                                    .foregroundStyle(.indigo)
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("报销与币种偏好") {
                    Picker("默认记账币种", selection: $selectedCurrency) {
                        ForEach(ExpenseCurrency.allCases) { cur in
                            Text(cur.pickerLabel).tag(cur)
                        }
                    }

                    Toggle("出差支出自动标记「待报销」", isOn: $autoMarkReimbursable)

                    Text("开启后，速记、语音、拍单据和万能框记账均会自动打上本次行程标签并标记待报销，不会计入个人月预算；遇到私人消费时可在记账时单笔关闭。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !isEditing && !tripManager.recentTrips.isEmpty {
                    Section("快速恢复历史行程") {
                        ForEach(tripManager.recentTrips.prefix(5)) { trip in
                            Button {
                                tripManager.resumeTrip(trip)
                                Haptic.success()
                                onSaved?(trip.name)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(trip.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text("开始于 \(trip.startDate.formatted(date: .abbreviated, time: .omitted))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("继续本次")
                                        .font(.caption.bold())
                                        .foregroundStyle(.indigo)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(isEditing ? "编辑出差设置" : "开启出差模式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "保存" : "开启") {
                        submit()
                    }
                    .fontWeight(.bold)
                }
            }
            .onAppear {
                guard !hasLoaded else { return }
                hasLoaded = true
                if let existingTrip {
                    name = existingTrip.name
                    destination = existingTrip.destination
                    selectedCurrency = ExpenseCurrency(rawValue: existingTrip.defaultCurrencyCode) ?? .cny
                    autoMarkReimbursable = existingTrip.autoMarkReimbursable
                } else {
                    selectedCurrency = ExpenseCurrency.preferred()
                }
            }
        }
    }

    private func submit() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if isEditing {
            tripManager.updateActiveTrip(
                name: trimmedName,
                destination: destination,
                currencyCode: selectedCurrency.rawValue,
                autoMarkReimbursable: autoMarkReimbursable
            )
            Haptic.success()
            onSaved?(tripManager.activeTripName ?? trimmedName)
        } else {
            tripManager.startTrip(
                name: trimmedName,
                destination: destination,
                currencyCode: selectedCurrency.rawValue,
                autoMarkReimbursable: autoMarkReimbursable
            )
            Haptic.success()
            onSaved?(tripManager.activeTripName ?? trimmedName)
        }
        dismiss()
    }
}
