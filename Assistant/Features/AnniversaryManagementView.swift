import SwiftData
import SwiftUI

/// 纪念日与重要日子管理视图
struct AnniversaryManagementView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \AnniversaryItem.targetDate) private var anniversaries: [AnniversaryItem]

    @State private var showingAddSheet = false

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
                    ForEach(sortedAnniversaries) { item in
                        AnniversaryCardRow(item: item)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    .onDelete(perform: deleteItems)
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
