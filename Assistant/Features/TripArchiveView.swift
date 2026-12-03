import AssistantCore
import SwiftData
import SwiftUI
import UIKit

// MARK: - 历史行程统一包装模型

enum ArchivedTripItem: Identifiable, Hashable {
    case leisure(LeisureTripSession)
    case business(BusinessTripSession)

    var id: String {
        switch self {
        case .leisure(let session): return "leisure-\(session.id.uuidString)"
        case .business(let session): return "business-\(session.id.uuidString)"
        }
    }

    var sessionID: UUID {
        switch self {
        case .leisure(let session): return session.id
        case .business(let session): return session.id
        }
    }

    var name: String {
        switch self {
        case .leisure(let session): return session.name
        case .business(let session): return session.name
        }
    }

    var destination: String {
        switch self {
        case .leisure(let session): return session.destination
        case .business(let session): return session.destination
        }
    }

    var startDate: Date {
        switch self {
        case .leisure(let session): return session.startDate
        case .business(let session): return session.startDate
        }
    }

    var endDate: Date? {
        switch self {
        case .leisure(let session): return session.endDate
        case .business(let session): return session.endDate
        }
    }

    var defaultCurrencyCode: String {
        switch self {
        case .leisure(let session): return session.defaultCurrencyCode
        case .business(let session): return session.defaultCurrencyCode
        }
    }

    var isBusiness: Bool {
        if case .business = self { return true }
        return false
    }

    var typeLabel: String {
        isBusiness ? "出差" : "出游"
    }

    var iconName: String {
        isBusiness ? "briefcase.fill" : "sun.max.fill"
    }

    var accentColor: Color {
        isBusiness ? .indigo : .teal
    }

    var sortDate: Date {
        endDate ?? startDate
    }

    var dayCount: Int {
        let calendar = Calendar.current
        let startDay = calendar.startOfDay(for: startDate)
        let endDay = calendar.startOfDay(for: endDate ?? startDate)
        let diff = calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0
        return max(diff + 1, 1)
    }

    var dateRangeText: String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "M月d日"
        let startText = fmt.string(from: startDate)
        guard let endDate else { return "\(startText) 起" }
        let endText = fmt.string(from: endDate)
        if startText == endText {
            return "\(startText) · 1天"
        }
        return "\(startText) – \(endText) · \(dayCount)天"
    }
}

// MARK: - 历史行程账本列表页

struct TripArchiveListView: View {
    enum FilterKind: String, CaseIterable, Identifiable {
        case all = "全部"
        case leisure = "出游"
        case business = "出差"
        var id: String { rawValue }
    }

    @ObservedObject private var leisureManager = LeisureTripModeManager.shared
    @ObservedObject private var businessManager = BusinessTripModeManager.shared
    @Query(sort: \ExpenseRecord.date, order: .reverse) private var allRecords: [ExpenseRecord]

    @State private var selectedFilter: FilterKind = .all

    init(initialFilter: FilterKind = .all) {
        _selectedFilter = State(initialValue: initialFilter)
    }

    private var archivedTrips: [ArchivedTripItem] {
        var items: [ArchivedTripItem] = []
        if selectedFilter == .all || selectedFilter == .leisure {
            items.append(contentsOf: leisureManager.recentTrips.map { .leisure($0) })
        }
        if selectedFilter == .all || selectedFilter == .business {
            items.append(contentsOf: businessManager.recentTrips.map { .business($0) })
        }
        return items.sorted { $0.sortDate > $1.sortDate }
    }

    private func matchingRecords(for trip: ArchivedTripItem) -> [ExpenseRecord] {
        let tag = trip.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else { return [] }
        return allRecords.filter { record in
            guard !record.isIncome else { return false }
            let recordTag = record.projectTag?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard recordTag == tag else { return false }
            if trip.isBusiness {
                return true
            } else {
                return !record.isExcludedFromPersonalSpend
            }
        }
    }

    var body: some View {
        List {
            Section {
                Picker("行程类型", selection: $selectedFilter) {
                    ForEach(FilterKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

            if archivedTrips.isEmpty {
                Section {
                    ContentUnavailableView(
                        "暂无已结束的行程",
                        systemImage: "suitcase.rolling",
                        description: Text("结束一次出游或出差后，该行程的汇总报告与账单明细会自动归档在这里。")
                    )
                    .padding(.vertical, 16)
                }
            } else {
                Section {
                    ForEach(archivedTrips) { trip in
                        let records = matchingRecords(for: trip)
                        NavigationLink {
                            TripArchiveDetailView(trip: trip)
                        } label: {
                            tripRow(trip: trip, records: records)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                removeArchivedTrip(trip)
                            } label: {
                                Label("移除归档", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("共 \(archivedTrips.count) 次历史行程")
                } footer: {
                    Text("左滑可从历史行程列表中移除归档记录，不会删除已记账单。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .themedScrollContentBackground()
        .themedAppBackground()
        .navigationTitle("历史行程账本")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tripRow(trip: ArchivedTripItem, records: [ExpenseRecord]) -> some View {
        let total = records.reduce(0.0) { $0 + $1.amount }
        let currency = ExpenseCurrency(rawValue: trip.defaultCurrencyCode) ?? .cny

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
                    .fill(trip.accentColor.opacity(0.14))
                    .frame(width: 42, height: 42)
                Image(systemName: trip.iconName)
                    .font(.headline)
                    .foregroundStyle(trip.accentColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(trip.name)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(trip.typeLabel)
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(trip.accentColor.opacity(0.14)))
                        .foregroundStyle(trip.accentColor)
                }

                HStack(spacing: 4) {
                    Text(trip.dateRangeText)
                    if !trip.destination.isEmpty {
                        Text("· \(trip.destination)")
                    }
                    if currency != .cny {
                        Text("· \(currency.flag)")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)

                statusBadgeRow(for: trip, records: records, total: total)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "¥%.2f", total))
                    .font(.system(.subheadline, design: .rounded).bold())
                    .foregroundStyle(.primary)
                Text("\(records.count) 笔")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func statusBadgeRow(for trip: ArchivedTripItem, records: [ExpenseRecord], total: Double) -> some View {
        switch trip {
        case .leisure(let session):
            HStack(spacing: 6) {
                let dailyAvg = total / Double(max(trip.dayCount, 1))
                Text("日均 ¥\(String(format: "%.0f", dailyAvg))")
                    .font(.caption2)
                    .foregroundStyle(.teal)
                if let budget = session.tripBudgetCNY, budget > 0 {
                    let over = total > budget
                    Text(over ? "超预算 ¥\(String(format: "%.0f", total - budget))" : "预算内")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill((over ? Color.orange : Color.teal).opacity(0.14)))
                        .foregroundStyle(over ? .orange : .teal)
                }
            }
        case .business:
            let pendingCount = records.filter { !$0.isReimbursed }.count
            let missingReceiptCount = records.filter { $0.receiptImageData == nil }.count
            HStack(spacing: 6) {
                if records.isEmpty {
                    Text("无报销记录")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else if pendingCount == 0 {
                    Text("已全部报销")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.green.opacity(0.14)))
                        .foregroundStyle(.green)
                } else {
                    Text("待报销 \(pendingCount) 笔")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.purple.opacity(0.14)))
                        .foregroundStyle(.purple)
                }
                if missingReceiptCount > 0 {
                    Text("缺票 \(missingReceiptCount)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func removeArchivedTrip(_ trip: ArchivedTripItem) {
        Haptic.light()
        switch trip {
        case .leisure(let session):
            leisureManager.removeHistoryTrip(id: session.id)
        case .business(let session):
            businessManager.removeHistoryTrip(id: session.id)
        }
    }
}

// MARK: - 单次历史行程专属回顾页

struct TripArchiveDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \ExpenseRecord.date, order: .reverse) private var allRecords: [ExpenseRecord]

    let trip: ArchivedTripItem

    @State private var showingAddExpenseSheet = false
    @State private var recordToEdit: ExpenseRecord? = nil
    @State private var showingBatchReimburseConfirm = false
    @State private var showingResumeConfirm = false
    @State private var sharePayload: ShareExportPayload? = nil
    @State private var toastMessage: String? = nil

    private struct ShareExportPayload: Identifiable {
        let id = UUID()
        let items: [Any]
    }

    private var tripRecords: [ExpenseRecord] {
        let tag = trip.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else { return [] }
        return allRecords.filter { record in
            guard !record.isIncome else { return false }
            let recordTag = record.projectTag?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard recordTag == tag else { return false }
            return trip.isBusiness ? true : !record.isExcludedFromPersonalSpend
        }
    }

    private var dailyGroupedRecords: [(dayTitle: String, items: [ExpenseRecord])] {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "M月d日 EEEE"

        let calendar = Calendar.current
        let grouped = Dictionary(grouping: tripRecords) { calendar.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { day in
            (fmt.string(from: day), grouped[day] ?? [])
        }
    }

    private var leisureSummary: LeisureTripSummary? {
        guard case .leisure(let session) = trip else { return nil }
        return LeisureTripAnalytics.summarize(
            items: tripRecords.map { $0.toLeisureTripSnapshot() },
            tripName: session.name,
            tripStartDate: session.startDate,
            tripEndDate: session.endDate,
            tripBudgetCNY: session.tripBudgetCNY
        )
    }

    private var businessSummary: ReimbursementTripSummary? {
        guard case .business(let session) = trip else { return nil }
        return BusinessTripReimbursementFormatter.summarize(
            items: tripRecords.map { $0.toReimbursementItem() },
            tripName: session.name
        )
    }

    var body: some View {
        List {
            heroHeaderSection
            summarySection
            actionsSection
            timelineRecordsSections
        }
        .listStyle(.insetGrouped)
        .themedScrollContentBackground()
        .themedAppBackground()
        .navigationTitle(trip.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAddExpenseSheet = true
                } label: {
                    Label("补记一笔", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAddExpenseSheet) {
            if case .leisure(let session) = trip {
                AddOrEditExpenseSheet(
                    recordToEdit: nil,
                    initialProjectTag: session.name,
                    initialPending: false,
                    initialExcludesFromBudget: session.relaxDailyBudget
                )
            } else {
                AddOrEditExpenseSheet(
                    recordToEdit: nil,
                    initialProjectTag: trip.name,
                    initialPending: true
                )
            }
        }
        .sheet(item: $recordToEdit) { record in
            AddOrEditExpenseSheet(recordToEdit: record)
        }
        .sheet(item: $sharePayload) { payload in
            ShareActivityView(activityItems: payload.items)
        }
        .alert("全部标记为已报销？", isPresented: $showingBatchReimburseConfirm) {
            Button("确认核销（\(businessSummary?.pendingCount ?? 0) 笔）") {
                markAllPendingAsReimbursed()
            }
            Button("取消", role: .cancel) {}
        } message: {
            let count = businessSummary?.pendingCount ?? 0
            let amount = businessSummary?.pendingAmount ?? 0
            Text("将「\(trip.name)」下 \(count) 笔待报销记录（共 ¥\(String(format: "%.2f", amount))）标记为已报销。")
        }
        .alert("重新开启「\(trip.name)」？", isPresented: $showingResumeConfirm) {
            Button("重新开启") {
                resumeTrip()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("开启后，后续新记账会自动归集到本次\(trip.typeLabel)行程中。")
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

    // MARK: - 1. 行程信息头部卡

    private var heroHeaderSection: some View {
        let currency = ExpenseCurrency(rawValue: trip.defaultCurrencyCode) ?? .cny
        return Section {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(trip.accentColor.opacity(0.16))
                        .frame(width: 46, height: 46)
                    Image(systemName: trip.iconName)
                        .font(.title3)
                        .foregroundStyle(trip.accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(trip.name)
                            .font(.headline)
                        Text("已归档 · \(trip.typeLabel)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(trip.accentColor.opacity(0.14)))
                            .foregroundStyle(trip.accentColor)
                    }

                    Text(trip.dateRangeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        if !trip.destination.isEmpty {
                            Label(trip.destination, systemImage: "mappin.and.ellipse")
                        }
                        Text("\(currency.flag) \(currency.rawValue)")
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                }

                Spacer()
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - 2. 行程总结概览

    @ViewBuilder
    private var summarySection: some View {
        if let summary = leisureSummary {
            Section("出游消费总结") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        metricCard(
                            title: "总花费",
                            value: String(format: "¥%.2f", summary.totalAmount),
                            subtitle: "共 \(summary.itemCount) 笔",
                            color: .primary
                        )
                        metricCard(
                            title: "日均花费",
                            value: String(format: "¥%.1f", summary.dailyAverage),
                            subtitle: "共 \(trip.dayCount) 天",
                            color: .teal
                        )
                        metricCard(
                            title: "不卡预算",
                            value: String(format: "¥%.1f", summary.relaxedAmount),
                            subtitle: "不占日常额度",
                            color: .orange
                        )
                    }

                    if let tripBudget = summary.tripBudgetCNY,
                       let ratio = summary.budgetUsedRatio,
                       let remaining = summary.budgetRemaining {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("旅行参考预算 ¥\(Int(tripBudget))")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if remaining >= 0 {
                                    Text("结余 ¥\(String(format: "%.0f", remaining))")
                                        .font(.caption.bold().monospacedDigit())
                                        .foregroundStyle(.teal)
                                } else {
                                    Text("超出 ¥\(String(format: "%.0f", abs(remaining)))")
                                        .font(.caption.bold().monospacedDigit())
                                        .foregroundStyle(.orange)
                                }
                            }
                            ProgressView(value: min(max(ratio, 0), 1.0))
                                .tint(remaining >= 0 ? .teal : .orange)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: AppRadius.small).fill(Color.teal.opacity(0.08)))
                    }

                    if !summary.categoryBreakdown.isEmpty {
                        categoryBreakdownView(
                            items: summary.categoryBreakdown.map { ($0.categoryName, $0.amount, $0.ratio) },
                            accent: .teal
                        )
                    }
                }
                .padding(.vertical, 4)
            }
        } else if let summary = businessSummary {
            Section("出差报销总结") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        metricCard(
                            title: "报销总额",
                            value: String(format: "¥%.2f", summary.totalAmount),
                            subtitle: "共 \(summary.itemCount) 笔",
                            color: .primary
                        )
                        metricCard(
                            title: "待报销",
                            value: String(format: "¥%.2f", summary.pendingAmount),
                            subtitle: "\(summary.pendingCount) 笔",
                            color: .orange
                        )
                        metricCard(
                            title: "已报销",
                            value: String(format: "¥%.2f", summary.reimbursedAmount),
                            subtitle: "\(summary.reimbursedCount) 笔",
                            color: .green
                        )
                    }

                    HStack(spacing: 8) {
                        Image(systemName: summary.missingReceiptCount == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(summary.missingReceiptCount == 0 ? .green : .orange)
                        if summary.itemCount == 0 {
                            Text("本次出差暂无报销记录")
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

                    if !summary.categoryBreakdown.isEmpty {
                        categoryBreakdownView(
                            items: summary.categoryBreakdown.map { ($0.categoryName, $0.amount, $0.ratio) },
                            accent: .indigo
                        )
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func categoryBreakdownView(items: [(name: String, amount: Double, ratio: Double)], accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("花费分类构成")
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.name) { cat in
                        HStack(spacing: 4) {
                            Text(cat.name)
                                .font(.caption2.weight(.medium))
                            Text(String(format: "¥%.1f", cat.amount))
                                .font(.caption2.monospacedDigit().bold())
                                .foregroundStyle(accent)
                            Text("\(Int(round(cat.ratio * 100)))%")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(accent.opacity(0.10)))
                    }
                }
            }
        }
    }

    private func metricCard(title: String, value: String, subtitle: String, color: Color) -> some View {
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

    // MARK: - 3. 行程操作区

    private var actionsSection: some View {
        Section("行程操作") {
            if trip.isBusiness {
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
                        Label("导出本次报销单", systemImage: "square.and.arrow.up")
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
                .disabled(tripRecords.isEmpty)

                if let summary = businessSummary, summary.pendingCount > 0 {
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
            }

            Button {
                showingResumeConfirm = true
            } label: {
                Label("重新开启本次\(trip.typeLabel)", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(trip.accentColor)
            }
        }
    }

    // MARK: - 4. 按天分组的行程消费明细

    @ViewBuilder
    private var timelineRecordsSections: some View {
        if dailyGroupedRecords.isEmpty {
            Section("行程消费明细") {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("本次行程暂无关联的消费记录")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("可点击右上角「+」为本次行程补录消费。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        } else {
            ForEach(dailyGroupedRecords, id: \.dayTitle) { group in
                let dayTotal = group.items.reduce(0.0) { $0 + $1.amount }
                Section {
                    ForEach(group.items) { item in
                        Button {
                            recordToEdit = item
                        } label: {
                            recordRow(item)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            if trip.isBusiness {
                                Button {
                                    toggleReimbursedStatus(for: item)
                                } label: {
                                    Label(
                                        item.isReimbursed ? "恢复待报销" : "已报销",
                                        systemImage: item.isReimbursed ? "arrow.uturn.backward.circle" : "checkmark.circle.fill"
                                    )
                                }
                                .tint(item.isReimbursed ? .orange : .green)
                            } else {
                                Button {
                                    toggleBudgetExclusion(for: item)
                                } label: {
                                    Label(
                                        item.excludesFromBudget ? "计入日常预算" : "不卡预算",
                                        systemImage: item.excludesFromBudget ? "shield" : "sun.max.fill"
                                    )
                                }
                                .tint(item.excludesFromBudget ? .orange : .teal)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(group.dayTitle)
                        Spacer()
                        Text(String(format: "¥%.2f", dayTotal))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .textCase(nil)
                }
            }
        }
    }

    private func recordRow(_ item: ExpenseRecord) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(trip.accentColor.opacity(0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: item.category.icon)
                    .font(.subheadline)
                    .foregroundStyle(trip.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.body)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(item.date.formatted(date: .omitted, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if trip.isBusiness {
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
                    } else if item.excludesFromBudget {
                        Text("不卡预算")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.teal.opacity(0.14)))
                            .foregroundStyle(.teal)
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

    // MARK: - 操作实现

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

    private func toggleBudgetExclusion(for item: ExpenseRecord) {
        item.excludesFromBudget.toggle()
        guard context.saveReportingFailure({ SaveFailureCenter.shared.report($0, action: "更新预算归属") }) else {
            Haptic.error()
            return
        }
        Haptic.success()
        showToast(item.excludesFromBudget ? "已设为不卡日常预算" : "已恢复计入日常预算")
    }

    private func markAllPendingAsReimbursed() {
        var updatedCount = 0
        for item in tripRecords where !item.isReimbursed {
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

    private func resumeTrip() {
        switch trip {
        case .leisure(let session):
            LeisureTripModeManager.shared.resumeTrip(session)
        case .business(let session):
            BusinessTripModeManager.shared.resumeTrip(session)
        }
        Haptic.success()
        dismiss()
    }

    private func exportPDF(includeReceipts: Bool) {
        do {
            let url = try ReimbursementExporter.writePDFFile(
                tripName: trip.name,
                records: tripRecords,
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
            let items = tripRecords.map { $0.toReimbursementItem() }
            let url = try ReimbursementExporter.writeCSVFile(tripName: trip.name, items: items)
            Haptic.success()
            sharePayload = ShareExportPayload(items: [url])
        } catch {
            Haptic.error()
            showToast("导出 CSV 失败：\(error.localizedDescription)")
        }
    }

    private func copyMarkdownToClipboard() {
        let items = tripRecords.map { $0.toReimbursementItem() }
        let md = BusinessTripReimbursementFormatter.exportMarkdown(tripName: trip.name, items: items)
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
