import AssistantCore
import SwiftData
import SwiftUI

/// 出游模式主界面：开启/关闭不卡日常预算、独立归集旅行账单、查看日均花费与分类占比。
struct LeisureTripModeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @ObservedObject private var tripManager = LeisureTripModeManager.shared
    @Query(sort: \ExpenseRecord.date, order: .reverse) private var allRecords: [ExpenseRecord]

    @State private var selectedTripTag: String? = nil
    @State private var hasInitializedSelection = false
    @State private var showingTripEditor = false
    @State private var isEditingActiveTrip = false
    @State private var showingEndTripConfirm = false
    @State private var showingAddExpenseSheet = false
    @State private var recordToEdit: ExpenseRecord? = nil
    @State private var toastMessage: String? = nil

    private var knownLeisureTagSet: Set<String> {
        Set(tripManager.knownTripTags)
    }

    /// 所有属于出游模式的个人支出（标记了不卡预算，或标签属于已知出游行程，且非公费报销）。
    private var leisureRecords: [ExpenseRecord] {
        allRecords.filter { record in
            guard !record.isIncome && !record.isExcludedFromPersonalSpend else { return false }
            if record.excludesFromBudget { return true }
            if let tag = record.projectTag?.trimmingCharacters(in: .whitespacesAndNewlines),
               knownLeisureTagSet.contains(tag) {
                return true
            }
            return false
        }
    }

    private var availableTripTags: [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for tag in tripManager.knownTripTags {
            if seen.insert(tag).inserted {
                result.append(tag)
            }
        }
        for record in leisureRecords {
            if let tag = record.projectTag?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tag.isEmpty,
               seen.insert(tag).inserted {
                result.append(tag)
            }
        }
        return result
    }

    private var scopedRecords: [ExpenseRecord] {
        guard let selectedTripTag, !selectedTripTag.isEmpty else {
            return leisureRecords
        }
        return leisureRecords.filter {
            $0.projectTag?.trimmingCharacters(in: .whitespacesAndNewlines) == selectedTripTag
        }
    }

    private var currentScopeTitle: String {
        selectedTripTag ?? "全部出游账单"
    }

    private var selectedSession: LeisureTripSession? {
        guard let selectedTripTag else { return nil }
        return tripManager.session(named: selectedTripTag)
    }

    private var summary: LeisureTripSummary {
        LeisureTripAnalytics.summarize(
            items: scopedRecords.map { $0.toLeisureTripSnapshot() },
            tripName: currentScopeTitle,
            tripStartDate: selectedSession?.startDate,
            tripEndDate: selectedSession?.endDate,
            tripBudgetCNY: selectedSession?.tripBudgetCNY
        )
    }

    var body: some View {
        NavigationStack {
            List {
                tripModeStatusSection
                if !tripManager.recentTrips.isEmpty {
                    Section {
                        NavigationLink {
                            TripArchiveListView(initialFilter: .leisure)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(.teal)
                                Text("查看已结束的出游账本")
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
                recordsListSection
            }
            .listStyle(.insetGrouped)
            .themedScrollContentBackground()
            .themedAppBackground()
            .navigationTitle("出游模式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingAddExpenseSheet = true
                    } label: {
                        Label("记一笔", systemImage: "plus")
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
                LeisureTripEditorSheet(
                    existingTrip: isEditingActiveTrip ? tripManager.activeTrip : nil
                ) { newName in
                    selectedTripTag = newName
                    showToast(isEditingActiveTrip ? "已更新出游设置" : "已开启出游模式：\(newName)")
                }
            }
            .sheet(isPresented: $showingAddExpenseSheet) {
                AddOrEditExpenseSheet(
                    recordToEdit: nil,
                    initialProjectTag: selectedTripTag ?? tripManager.activeTripName,
                    initialPending: false,
                    initialExcludesFromBudget: tripManager.activeTrip?.relaxDailyBudget ?? true
                )
            }
            .sheet(item: $recordToEdit) { record in
                AddOrEditExpenseSheet(recordToEdit: record)
            }
            .alert("结束本次出游？", isPresented: $showingEndTripConfirm) {
                Button("结束出游", role: .destructive) {
                    let endedName = tripManager.activeTripName ?? "本次出游"
                    tripManager.endActiveTrip()
                    Haptic.success()
                    showToast("已结束「\(endedName)」，日常预算统计已恢复")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("结束后新增记账将恢复正常日常预算统计；本次出游期间标记为「不卡预算」的历史消费仍会保留，不挤占日常月预算。")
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

    // MARK: - 1. 出游模式状态与「不卡预算」实时开关

    private var tripModeStatusSection: some View {
        Section {
            if let trip = tripManager.activeTrip, trip.isActive {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(Color.teal.opacity(0.16))
                                .frame(width: 40, height: 40)
                            Image(systemName: "sun.max.fill")
                                .font(.headline)
                                .foregroundStyle(.teal)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(trip.name)
                                    .font(.headline)
                                Text("出游中")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.teal.opacity(0.16)))
                                    .foregroundStyle(.teal)
                            }

                            let currency = ExpenseCurrency(rawValue: trip.defaultCurrencyCode) ?? .cny
                            let destPart = trip.destination.isEmpty ? "" : "\(trip.destination) · "
                            let budgetPart = trip.tripBudgetCNY.map { "旅行参考 ¥\(Int($0))" } ?? "不设预算上限"
                            Text("\(destPart)\(currency.flag) \(currency.rawValue) · \(budgetPart)")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text("开始于 \(trip.startDate.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }

                        Spacer()
                    }

                    // 核心开关：实时切换「不卡日常预算」
                    Toggle(isOn: Binding(
                        get: { trip.relaxDailyBudget },
                        set: { newValue in
                            tripManager.setBudgetRelaxed(newValue)
                            Haptic.selection()
                            showToast(newValue ? "已开启不卡日常预算，放心玩！" : "已关闭不卡预算，恢复日常预算统计")
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("不卡日常预算")
                                .font(.subheadline.weight(.semibold))
                            Text("开启后出游消费不挤占「今日安心花」，也不弹超支告警")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(.teal)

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
                                Text("结束出游")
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
                            Image(systemName: "sun.max")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("未开启出游模式")
                                .font(.headline)
                            Text("度假或短途旅行时开启，可一键设置「不卡日常预算」，旅行花销独立记账、不把日常安心花打成负数，也不弹超支推送。")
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
                            Image(systemName: "airplane")
                            Text("开启出游模式")
                        }
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("出游模式状态")
        }
    }

    // MARK: - 2. 行程范围切换

    private var tripScopePickerSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    scopeChip(title: "全部出游", isSelected: selectedTripTag == nil) {
                        selectedTripTag = nil
                    }
                    ForEach(availableTripTags, id: \.self) { tag in
                        let isCurrent = tag == tripManager.activeTripName
                        scopeChip(
                            title: isCurrent ? "🌴 \(tag)" : "#\(tag)",
                            isSelected: selectedTripTag == tag
                        ) {
                            selectedTripTag = tag
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("按出游行程筛选")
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
                    Capsule().fill(isSelected ? Color.teal : Color(.tertiarySystemFill))
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. 出游消费概览卡

    private var summaryOverviewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    metricCard(
                        title: "本次已花",
                        value: String(format: "¥%.2f", summary.totalAmount),
                        subtitle: "共 \(summary.itemCount) 笔",
                        color: .primary
                    )
                    metricCard(
                        title: "日均花费",
                        value: String(format: "¥%.1f", summary.dailyAverage),
                        subtitle: summary.dayCount > 0 ? "第 \(summary.dayCount) 天" : "暂无记录",
                        color: .teal
                    )
                    metricCard(
                        title: "不卡预算",
                        value: String(format: "¥%.1f", summary.relaxedAmount),
                        subtitle: "不占日常额度",
                        color: .orange
                    )
                }

                // 可选旅行专属预算进度条（或「不设上限」轻松提示）
                if let tripBudget = summary.tripBudgetCNY, let ratio = summary.budgetUsedRatio, let remaining = summary.budgetRemaining {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("旅行参考预算 ¥\(Int(tripBudget))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if remaining >= 0 {
                                Text("余 ¥\(String(format: "%.0f", remaining))")
                                    .font(.caption.bold().monospacedDigit())
                                    .foregroundStyle(.teal)
                            } else {
                                Text("超出 ¥\(String(format: "%.0f", abs(remaining)))（仅供参考）")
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
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.teal)
                        Text("未设旅行上限 · 不卡预算放心玩，只帮你安静记账")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.teal)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: AppRadius.small).fill(Color.teal.opacity(0.08)))
                }

                if !summary.categoryBreakdown.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("出游花费构成")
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
                                            .foregroundStyle(.teal)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(Color.teal.opacity(0.10)))
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("出游账本 · \(currentScopeTitle)")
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

    // MARK: - 4. 明细列表

    private var recordsListSection: some View {
        Section {
            if scopedRecords.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "suitcase.rolling")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("当前行程还没有消费记录")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("开启出游模式后正常速记或语音记账，就会自动归集到这里。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                ForEach(scopedRecords) { item in
                    Button {
                        recordToEdit = item
                    } label: {
                        leisureRow(item)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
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
            Text("出游消费明细")
        } footer: {
            Text("点击任意账目可编辑；右滑可单笔切换「不卡预算 / 计入日常预算」。")
        }
    }

    private func leisureRow(_ item: ExpenseRecord) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.teal.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: item.category.icon)
                    .font(.subheadline)
                    .foregroundStyle(.teal)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.body)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(item.date.formatted(date: .numeric, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if item.excludesFromBudget {
                        Text("不卡预算")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.teal.opacity(0.15)))
                            .foregroundStyle(.teal)
                    } else {
                        Text("计入日常")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(.tertiarySystemFill)))
                            .foregroundStyle(.secondary)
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

    private func toggleBudgetExclusion(for item: ExpenseRecord) {
        item.excludesFromBudget.toggle()
        guard context.saveReportingFailure({ SaveFailureCenter.shared.report($0, action: "更新预算归属") }) else {
            Haptic.error()
            return
        }
        Haptic.success()
        showToast(item.excludesFromBudget ? "已设为不卡日常预算" : "已恢复计入日常预算")
    }

    private func showToast(_ text: String) {
        AppMotion.animate { toastMessage = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            AppMotion.animate { toastMessage = nil }
        }
    }
}

// MARK: - 开启 / 编辑出游行程弹窗

struct LeisureTripEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tripManager = LeisureTripModeManager.shared

    let existingTrip: LeisureTripSession?
    var onSaved: ((_ tripName: String) -> Void)? = nil

    @State private var name: String = ""
    @State private var destination: String = ""
    @State private var selectedCurrency: ExpenseCurrency = .cny
    @State private var relaxDailyBudget: Bool = true
    @State private var tripBudgetString: String = ""
    @State private var hasLoaded = false

    private let quickTemplates = ["周末短途", "国内度假", "日本出游", "东南亚度假", "自驾露营", "亲子出游"]

    private var isEditing: Bool { existingTrip != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("出游行程信息") {
                    TextField("行程名称（如：京都赏枫、三亚度假）", text: $name)
                    TextField("目的地（可选）", text: $destination)

                    if !isEditing {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(quickTemplates, id: \.self) { tpl in
                                    Button(tpl) {
                                        name = tpl
                                        if tpl == "日本出游" {
                                            selectedCurrency = .jpy
                                            destination = "日本"
                                        }
                                        Haptic.selection()
                                    }
                                    .font(.caption.bold())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color.teal.opacity(0.14)))
                                    .foregroundStyle(.teal)
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("预算与币种偏好") {
                    Toggle(isOn: $relaxDailyBudget) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("开启不卡日常预算")
                                .font(.body)
                            Text("出游花销不扣减日常「今日安心花」，也不弹超支推送")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(.teal)

                    HStack {
                        Text("旅行参考预算（可选）")
                        Spacer()
                        TextField("留空表示不设限", text: $tripBudgetString)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 140)
                    }

                    Picker("默认记账币种", selection: $selectedCurrency) {
                        ForEach(ExpenseCurrency.allCases) { cur in
                            Text(cur.pickerLabel).tag(cur)
                        }
                    }
                }

                if !isEditing && !tripManager.recentTrips.isEmpty {
                    Section("快速恢复历史出游") {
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
                                        .foregroundStyle(.teal)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(isEditing ? "编辑出游设置" : "开启出游模式")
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
                    relaxDailyBudget = existingTrip.relaxDailyBudget
                    if let b = existingTrip.tripBudgetCNY, b > 0 {
                        tripBudgetString = String(format: "%.0f", b)
                    }
                } else {
                    selectedCurrency = ExpenseCurrency.preferred()
                }
            }
        }
    }

    private func submit() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedBudget = Double(tripBudgetString.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        if isEditing {
            tripManager.updateActiveTrip(
                name: trimmedName,
                destination: destination,
                currencyCode: selectedCurrency.rawValue,
                relaxDailyBudget: relaxDailyBudget,
                tripBudgetCNY: parsedBudget
            )
            Haptic.success()
            onSaved?(tripManager.activeTripName ?? trimmedName)
        } else {
            tripManager.startTrip(
                name: trimmedName,
                destination: destination,
                currencyCode: selectedCurrency.rawValue,
                relaxDailyBudget: relaxDailyBudget,
                tripBudgetCNY: parsedBudget
            )
            Haptic.success()
            onSaved?(tripManager.activeTripName ?? trimmedName)
        }
        dismiss()
    }
}
