import Combine
import SwiftData
import SwiftUI

/// 纪念日与重要日子管理视图
struct AnniversaryManagementView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \AnniversaryItem.targetDate) private var anniversaries: [AnniversaryItem]

    @State private var showingAddSheet = false
    @State private var isAllListExpanded = false

    private var sortedAnniversaries: [AnniversaryItem] {
        anniversaries.sorted { lhs, rhs in
            if lhs.daysUntilNext != rhs.daysUntilNext {
                return lhs.daysUntilNext < rhs.daysUntilNext
            }
            return lhs.title < rhs.title
        }
    }

    var body: some View {
        List {
            Section {
                Text("记录恋爱纪念日、结婚纪念日、家人生日与人生里程碑。助手会自动计算累计天数、倒数天数，并提前预警以备惊喜礼物。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if sortedAnniversaries.isEmpty {
                ContentUnavailableView(
                    "暂无纪念日记录",
                    systemImage: "calendar.badge.plus",
                    description: Text("点击右上角 + 记录属于你们的特殊日子")
                )
            } else {
                Section {
                    AnniversaryFlipCalendarDeck(items: sortedAnniversaries)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                Section {
                    if isAllListExpanded {
                        ForEach(sortedAnniversaries) { item in
                            AnniversaryCardRow(item: item)
                                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                        .onDelete(perform: deleteItems)
                    }
                } header: {
                    Button {
                        Haptic.selection()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            isAllListExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text("全部纪念日（\(sortedAnniversaries.count)）")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(isAllListExpanded ? "收起" : "展开")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Image(systemName: "chevron.right")
                                .font(.caption2.bold())
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(isAllListExpanded ? 90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("纪念日")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .iconButton("新增纪念日")
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            AddAnniversarySheet()
        }
    }

    private func deleteItems(at offsets: IndexSet) {
        let targets = offsets.map { sortedAnniversaries[$0] }
        for item in targets {
            context.delete(item)
        }
        if context.saveReportingFailure({ SaveFailureCenter.shared.report($0, action: "保存") }) {
            WidgetSnapshotSyncController.shared.refreshSnapshot(context: context)
        }
    }
}

// MARK: - 台历 3D 翻页卡片（支持手势翻页与自动轮播）

private struct AnniversaryFlipCalendarDeck: View {
    let items: [AnniversaryItem]

    @State private var currentIndex: Int = 0
    @State private var underneathIndex: Int = 0
    @State private var flipAngle: Double = 0
    @State private var isFlipping: Bool = false
    @State private var isAutoFlipEnabled: Bool = true
    @State private var lastManualFlipAt: Date = .distantPast

    private let autoFlipTimer = Timer.publish(every: 4.0, on: .main, in: .common).autoconnect()

    private var safeCurrentIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(currentIndex, 0), items.count - 1)
    }

    private var safeUnderneathIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(underneathIndex, 0), items.count - 1)
    }

    private var topPageOpacity: Double {
        let absAngle = abs(flipAngle)
        if absAngle <= 60 { return 1.0 }
        return max(0, 1.0 - (absAngle - 60) / 35.0)
    }

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                // 底部纸堆厚度装饰
                if items.count > 1 {
                    RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous)
                        .fill(AppColor.surface.opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                        )
                        .padding(.horizontal, 12)
                        .offset(y: 13)

                    RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous)
                        .fill(AppColor.surface.opacity(0.86))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                        .padding(.horizontal, 6)
                        .offset(y: 7)
                }

                // 下层待显露页
                if items.count > 1 {
                    flipCalendarSheet(items[safeUnderneathIndex])
                        .scaleEffect(isFlipping ? 0.99 : 0.97)
                        .opacity(isFlipping ? 1.0 : 0.85)
                }

                // 顶层可翻页台历
                flipCalendarSheet(items[safeCurrentIndex])
                    .opacity(topPageOpacity)
                    .rotation3DEffect(
                        .degrees(flipAngle),
                        axis: (x: 1, y: 0, z: 0),
                        anchor: .top,
                        perspective: 0.45
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard items.count > 1 else { return }
                        lastManualFlipAt = .now
                        flipForward()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 24)
                            .onEnded { value in
                                guard items.count > 1 else { return }
                                lastManualFlipAt = .now
                                let dx = value.translation.width
                                let dy = value.translation.height
                                if abs(dx) > abs(dy) {
                                    if dx < -24 { flipForward() }
                                    else if dx > 24 { flipBackward() }
                                } else {
                                    if dy < -24 { flipForward() }
                                    else if dy > 24 { flipBackward() }
                                }
                            }
                    )
            }
            .padding(.bottom, items.count > 1 ? 8 : 0)

            // 翻页控制栏（仅多条纪念日时展示）
            if items.count > 1 {
                HStack(spacing: 10) {
                    Button {
                        lastManualFlipAt = .now
                        flipBackward()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.bold())
                            .frame(width: 28, height: 26)
                            .background(Capsule().fill(Color(.tertiarySystemFill)))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("上一页纪念日")

                    Text("\(safeCurrentIndex + 1) / \(items.count)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)

                    Button {
                        lastManualFlipAt = .now
                        flipForward()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .frame(width: 28, height: 26)
                            .background(Capsule().fill(Color(.tertiarySystemFill)))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("下一页纪念日")

                    Spacer()

                    Button {
                        Haptic.selection()
                        isAutoFlipEnabled.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isAutoFlipEnabled ? "play.circle.fill" : "pause.circle")
                                .font(.caption)
                            Text(isAutoFlipEnabled ? "自动翻页" : "已暂停")
                                .font(.caption2.bold())
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(
                                isAutoFlipEnabled
                                    ? WidgetTheme.anniversaryAccent.opacity(0.14)
                                    : Color(.tertiarySystemFill)
                            )
                        )
                        .foregroundStyle(isAutoFlipEnabled ? WidgetTheme.anniversaryAccent : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .onAppear {
            syncUnderneathForForward()
        }
        .onChange(of: items.count) { _, newCount in
            if newCount == 0 {
                currentIndex = 0
                underneathIndex = 0
            } else {
                currentIndex = min(currentIndex, newCount - 1)
                syncUnderneathForForward()
            }
        }
        .onReceive(autoFlipTimer) { _ in
            guard isAutoFlipEnabled, items.count > 1, !isFlipping else { return }
            // 用户刚手动翻过页时跳过紧邻的一次自动翻页，避免抢手
            if Date.now.timeIntervalSince(lastManualFlipAt) < 3.0 { return }
            flipForward(playHaptic: false)
        }
    }

    private func accentColor(for item: AnniversaryItem) -> Color {
        switch item.category {
        case "家人生日", "朋友生日", "生日":
            return AppColor.warning
        case "人生里程碑", "重要里程碑":
            return AppColor.info
        default:
            return WidgetTheme.anniversaryAccent
        }
    }

    private func categoryIcon(for item: AnniversaryItem) -> String {
        switch item.category {
        case "家人生日", "朋友生日", "生日":
            return "birthday.cake.fill"
        case "人生里程碑", "重要里程碑":
            return "flag.fill"
        default:
            return "heart.fill"
        }
    }

    private func flipCalendarSheet(_ item: AnniversaryItem) -> some View {
        let accent = accentColor(for: item)
        return VStack(spacing: 0) {
            // 台历顶部色带 + 双装订环
            HStack(spacing: 10) {
                ringHole
                HStack(spacing: 5) {
                    Image(systemName: categoryIcon(for: item))
                        .font(.caption.bold())
                    Text(L10n.tr(item.category))
                        .font(.subheadline.bold())
                    if item.isLunar {
                        Text("农历")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(.white.opacity(0.24)))
                    }
                }
                .foregroundStyle(.white)

                Spacer(minLength: 4)

                Text(AnniversaryCalendarDateFormat.fullCalendarDateText(item.nextAnniversaryDate))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)

                ringHole
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, 13)
            .background(
                LinearGradient(
                    colors: [accent, accent.opacity(0.84)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )

            // 日历纸面主体（饱满台历比例，居中大字倒计时 + 起始日期与备注）
            ZStack {
                AppColor.surface

                // 台历纸面中缝横折线
                Rectangle()
                    .fill(Color.primary.opacity(0.055))
                    .frame(height: 0.75)

                VStack(spacing: 12) {
                    Text(L10n.tr(item.title))
                        .font(.title3.bold())
                        .foregroundStyle(AppColor.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)

                    if item.daysUntilNext == 0 {
                        Text("今天")
                            .font(.system(size: 56, weight: .heavy, design: .rounded))
                            .foregroundStyle(accent)
                            .padding(.vertical, 4)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(item.daysUntilNext)")
                                .font(.system(size: 64, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(AppColor.text)
                                .minimumScaleFactor(0.75)
                                .lineLimit(1)
                            Text("天后")
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(AppColor.secondaryText)
                        }
                    }

                    HStack(spacing: 8) {
                        Text("第 \(item.nextYearsCount) 年")
                            .font(.caption.bold())
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(accent.opacity(0.14)))
                            .foregroundStyle(accent)

                        Text("已走过 \(item.passedDays) 天")
                            .font(.caption)
                            .foregroundStyle(AppColor.secondaryText)
                    }

                    VStack(spacing: 3) {
                        Text("起始 \(item.targetDate, format: .dateTime.year().month().day())")
                            .font(.caption2)
                            .foregroundStyle(AppColor.secondaryText.opacity(0.85))
                        if let notes = item.notes, !notes.isEmpty {
                            Text(notes)
                                .font(.caption2)
                                .foregroundStyle(AppColor.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, AppSpacing.lg)
                .padding(.vertical, 26)
            }
            .frame(maxWidth: .infinity, minHeight: 224)
        }
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous)
                .strokeBorder(accent.opacity(0.24), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.09), radius: 10, x: 0, y: 5)
    }

    private var ringHole: some View {
        Circle()
            .fill(Color.white.opacity(0.92))
            .frame(width: 8.5, height: 8.5)
            .overlay(
                Circle()
                    .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.6)
            )
    }

    private func syncUnderneathForForward() {
        guard items.count > 1 else {
            underneathIndex = 0
            return
        }
        underneathIndex = (safeCurrentIndex + 1) % items.count
    }

    private func flipForward(playHaptic: Bool = true) {
        guard items.count > 1, !isFlipping else { return }
        let nextIndex = (safeCurrentIndex + 1) % items.count
        underneathIndex = nextIndex
        isFlipping = true
        if playHaptic { Haptic.light() }

        withAnimation(.easeInOut(duration: 0.36)) {
            flipAngle = -96
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.37) {
            currentIndex = nextIndex
            flipAngle = 0
            isFlipping = false
            syncUnderneathForForward()
        }
    }

    private func flipBackward() {
        guard items.count > 1, !isFlipping else { return }
        let prevIndex = (safeCurrentIndex - 1 + items.count) % items.count
        underneathIndex = safeCurrentIndex
        currentIndex = prevIndex
        flipAngle = -94
        isFlipping = true
        Haptic.light()

        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
            flipAngle = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.44) {
            isFlipping = false
            syncUnderneathForForward()
        }
    }
}

struct AnniversaryCardRow: View {
    let item: AnniversaryItem

    private var accentColor: Color {
        switch item.category {
        case "家人生日", "朋友生日", "生日":
            return AppColor.warning
        case "人生里程碑", "重要里程碑":
            return AppColor.info
        default:
            return WidgetTheme.anniversaryAccent
        }
    }

    private var categoryIcon: String {
        switch item.category {
        case "家人生日", "朋友生日", "生日":
            return "birthday.cake.fill"
        case "人生里程碑", "重要里程碑":
            return "flag.fill"
        default:
            return "heart.fill"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 日历卡片顶栏（带装订环、分类与下一次公历日期）
            HStack(spacing: 8) {
                calendarRingHole

                HStack(spacing: 4) {
                    Image(systemName: categoryIcon)
                        .font(.caption2.bold())
                    Text(L10n.tr(item.category))
                        .font(.caption.bold())
                    if item.isLunar {
                        Text("农历")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.white.opacity(0.24)))
                    }
                }
                .foregroundStyle(.white)

                Spacer(minLength: 4)

                Text(AnniversaryCalendarDateFormat.fullCalendarDateText(item.nextAnniversaryDate))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)

                calendarRingHole
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
            .background(
                LinearGradient(
                    colors: [accentColor, accentColor.opacity(0.86)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )

            // 日历纸面主体：左侧纪念日详情 + 右侧撕页日历倒计时块
            HStack(spacing: AppSpacing.md) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr(item.title))
                        .font(.headline.bold())
                        .foregroundStyle(AppColor.text)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text("第 \(item.nextYearsCount) 年")
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(accentColor.opacity(0.14)))
                            .foregroundStyle(accentColor)

                        Text("已走过 \(item.passedDays) 天")
                            .font(.caption2)
                            .foregroundStyle(AppColor.secondaryText)
                    }

                    Text("起始 \(item.targetDate, format: .dateTime.year().month().day())")
                        .font(.caption)
                        .foregroundStyle(AppColor.secondaryText)

                    if let notes = item.notes, !notes.isEmpty {
                        Text(notes)
                            .font(.caption2)
                            .foregroundStyle(AppColor.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                AnniversaryCalendarTile(
                    headerText: AnniversaryCalendarDateFormat.monthDayText(item.nextAnniversaryDate),
                    daysUntil: item.daysUntilNext,
                    footerText: item.daysUntilNext == 0 ? "第\(item.nextYearsCount)年" : "天后",
                    accent: accentColor
                )
                .frame(width: 78, height: 82)
            }
            .padding(AppSpacing.md)
            .background(AppColor.surface)
        }
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous)
                .strokeBorder(accentColor.opacity(0.22), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.06), radius: 6, x: 0, y: 3)
    }

    private var calendarRingHole: some View {
        Circle()
            .fill(Color.white.opacity(0.88))
            .frame(width: 6, height: 6)
            .overlay(
                Circle()
                    .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5)
            )
    }
}

struct AddAnniversarySheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var category = "恋爱相识"
    @State private var targetDate = Date.now
    @State private var notes = ""

    let categories = ["恋爱相识", "结婚纪念", "家人生日", "朋友生日", "人生里程碑", "其他"]

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("名称（如：在一起、结婚、妈妈生日）", text: $title)
                    Picker("分类", selection: $category) {
                        ForEach(categories, id: \.self) { c in Text(L10n.tr(c)).tag(c) }
                    }
                    DatePicker("发生/起始日期", selection: $targetDate, displayedComponents: .date)
                    TextField("备忘灵感（如：想送的礼物/心仪餐厅）", text: $notes)
                }

                Section("提醒策略") {
                    Text("系统默认会在：当天、提前 1 天、提前 3 天、提前 7 天 自动发出提醒。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("添加纪念日")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let item = AnniversaryItem(
                            title: title,
                            category: category,
                            targetDate: targetDate,
                            notes: notes.isEmpty ? nil : notes
                        )
                        context.insert(item)
                        guard context.saveReportingFailure({ SaveFailureCenter.shared.report($0, action: "添加纪念日") }) else {
                            Haptic.error()
                            return
                        }
                        WidgetSnapshotSyncController.shared.refreshSnapshot(context: context)
                        dismiss()
                    }
                    .disabled(title.isEmpty)
                }
            }
        }
    }
}
