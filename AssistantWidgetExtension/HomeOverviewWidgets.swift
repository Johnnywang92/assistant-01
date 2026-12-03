import AppIntents
import AssistantCore
import SwiftUI
import WidgetKit

// MARK: - 今日概览小组件（中号 4×2）
//
// 与 App 首页同源：完成环数字、空闲时长、今日节奏、主任务
// 全部来自主 App 写入的 `snapshot.homeOverview`，**扩展不自己算**。
//
// 为什么值得单独做一个小组件：
// App 首页的概览卡回答的是「今天还剩多少、节奏如何、接下来做什么」，
// 这三件事恰恰是桌面上一瞥就该知道的信息。

struct HomeOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HomeOverviewWidget", provider: SnapshotTimelineProvider()) { entry in
            HomeOverviewWidgetView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("今日概览")
        .description("完成进度、今日空闲与接下来的主任务，与 App 首页一致")
        .supportedFamilies([.systemMedium, .systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct HomeOverviewWidgetView: View {
    let snapshot: WidgetSnapshot

    private var overview: WidgetHomeOverview {
        snapshot.homeOverview ?? .empty
    }

    var body: some View {
        Group {
            if let entry = snapshot.homeOverview {
                content(entry)
            } else {
                emptyState
            }
        }
        .widgetContainerBackground()
        .widgetURL(URL(string: "assistant://todos"))
        .modifier(HomeOverviewAccessoryModifier(overview: overview))
    }

    // MARK: 中号（4×2）

    @ViewBuilder
    private func content(_ entry: WidgetHomeOverview) -> some View {
        HStack(spacing: 14) {
            // 完成环
            ZStack {
                WidgetProgressRing(fraction: entry.progressFraction, lineWidth: 8, tint: WidgetTheme.primary)
                VStack(spacing: 0) {
                    Text("\(entry.done)")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(WidgetTheme.text)
                    Text("/ \(entry.total)")
                        .font(.system(size: 11))
                        .foregroundStyle(WidgetTheme.secondaryText)
                }
            }
            .frame(width: 52, height: 52)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "clock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(WidgetTheme.primary)
                    Text(entry.freeTimeText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WidgetTheme.text)
                    Text("空闲")
                        .font(.system(size: 11))
                        .foregroundStyle(WidgetTheme.secondaryText)
                }

                WidgetRhythmBar(freeRatio: entry.freeRatio, busyRatio: entry.busyRatio)
                    .frame(height: 6)
                    .clipShape(Capsule())

                if let title = entry.priorityTaskTitle, !title.isEmpty {
                    HStack(spacing: 4) {
                        Text("接下来")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(WidgetTheme.primary)
                        Text(title)
                            .font(.system(size: 12))
                            .foregroundStyle(WidgetTheme.text)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "checkmark.seal.fill")
                .font(.title3)
                .foregroundStyle(WidgetTheme.success)
            Text("还没有今日数据")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("打开 App 后自动同步")
                .font(.caption2)
                .foregroundStyle(WidgetTheme.tertiaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 锁屏 accessory 家族

/// 按 `widgetFamily` 分派到锁屏形态。
/// 与既有 `GlanceAccessoryModifier` 同模式：`widgetAccessoryCircular` 等是
/// `View` 扩展，不能在 `ViewModifier.body` 内部对 `Content` 调用。
struct HomeOverviewAccessoryModifier: ViewModifier {
    let overview: WidgetHomeOverview

    @Environment(\.widgetFamily) private var family

    @ViewBuilder
    func body(content: Content) -> some View {
        switch family {
        case .accessoryCircular:
            circular
        case .accessoryRectangular:
            rectangular
        case .accessoryInline:
            inline
        default:
            content
        }
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            WidgetProgressRing(fraction: overview.progressFraction, lineWidth: 4, tint: .white)
            Text("\(overview.done)")
                .font(.system(size: 15, weight: .bold, design: .rounded))
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("今日 \(overview.done)/\(overview.total)")
                .font(.headline)
            Text("\(overview.freeTimeText)空闲")
                .font(.caption)
            if let title = overview.priorityTaskTitle, !title.isEmpty {
                Text(title)
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
    }

    private var inline: some View {
        Text("今日 \(overview.done)/\(overview.total) · 空闲 \(overview.freeTimeText)")
    }
}

// MARK: - 纪念日倒计时小组件（中号 4×2 + 小号 2×2 + 锁屏，支持 30 分钟自动轮换与点击原地翻页）

struct AnniversaryTimelineEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let activeIndex: Int
}

struct AnniversaryTimelineProvider: TimelineProvider {
    /// 自动轮换间隔（30 分钟，符合 WidgetKit 刷新预算，避免触发系统限流）
    private static let rotationInterval: TimeInterval = 30 * 60
    /// 每次时间线预生成 12 帧（覆盖 6 小时）
    private static let timelineSlots: Int = 12

    func placeholder(in context: Context) -> AnniversaryTimelineEntry {
        AnniversaryTimelineEntry(date: .now, snapshot: .empty, activeIndex: 0)
    }

    func getSnapshot(in context: Context, completion: @escaping (AnniversaryTimelineEntry) -> Void) {
        let snapshot = WidgetSnapshotStore.load()
        let idx = WidgetSnapshotStore.anniversaryPageIndex(count: snapshot.anniversaries.count)
        completion(AnniversaryTimelineEntry(date: .now, snapshot: snapshot, activeIndex: idx))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AnniversaryTimelineEntry>) -> Void) {
        let now = Date.now
        let snapshot = WidgetSnapshotStore.load()
        let count = snapshot.anniversaries.count

        guard count > 1 else {
            let entry = AnniversaryTimelineEntry(date: now, snapshot: snapshot, activeIndex: 0)
            let nextRefresh = now.addingTimeInterval(3600)
            completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
            return
        }

        let baseIndex = WidgetSnapshotStore.anniversaryPageIndex(count: count)
        var entries: [AnniversaryTimelineEntry] = []
        entries.reserveCapacity(Self.timelineSlots)
        for slot in 0..<Self.timelineSlots {
            let slotDate = now.addingTimeInterval(Double(slot) * Self.rotationInterval)
            let idx = (baseIndex + slot) % count
            entries.append(AnniversaryTimelineEntry(date: slotDate, snapshot: snapshot, activeIndex: idx))
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

/// 纪念日倒计时。
///
/// 数据来自主 App 写入的 `snapshot.anniversaries`，农历换算由 Core 统一处理
/// （`AnniversaryCountdown`），扩展只渲染。支持每 30 分钟自动轮换及桌面点击原地翻页。
struct AnniversaryCountdownWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AnniversaryCountdownWidget", provider: AnniversaryTimelineProvider()) { entry in
            AnniversaryCountdownWidgetView(snapshot: entry.snapshot, activeIndex: entry.activeIndex)
        }
        .configurationDisplayName("纪念日倒数")
        .description("支持多纪念日定时轮换与桌面翻页，支持农历")
        .supportedFamilies([.systemMedium, .systemSmall, .accessoryRectangular, .accessoryInline])
        .contentMarginsDisabled()
    }
}

struct AnniversaryCountdownWidgetView: View {
    let snapshot: WidgetSnapshot
    let activeIndex: Int

    @Environment(\.widgetFamily) private var family

    private var entries: [WidgetAnniversaryEntry] {
        snapshot.anniversaries
    }

    private var safeIndex: Int {
        guard !entries.isEmpty else { return 0 }
        return ((activeIndex % entries.count) + entries.count) % entries.count
    }

    private var currentEntry: WidgetAnniversaryEntry? {
        guard !entries.isEmpty else { return nil }
        return entries[safeIndex]
    }

    /// 除当前展示项外的其余纪念日（按轮换顺序排列）
    private var rotatedOthers: [WidgetAnniversaryEntry] {
        guard entries.count > 1 else { return [] }
        return (1..<entries.count).map { offset in
            entries[(safeIndex + offset) % entries.count]
        }
    }

    var body: some View {
        Group {
            if let current = currentEntry {
                switch family {
                case .systemSmall:
                    smallCalendarCard(current)
                default:
                    mediumCalendarCard(current)
                }
            } else {
                emptyState
            }
        }
        .widgetContainerBackground()
        .widgetURL(URL(string: "assistant://anniversaries"))
        .modifier(AnniversaryAccessoryModifier(entry: currentEntry))
    }

    private func calendarHeaderText(for entry: WidgetAnniversaryEntry) -> String {
        if let nextDate = entry.nextDate {
            return AnniversaryCalendarDateFormat.monthDayText(nextDate)
        }
        return "纪念日"
    }

    // MARK: 小号（2×2 全铺整页台历卡片，无外围白边）

    @ViewBuilder
    private func smallCalendarCard(_ current: WidgetAnniversaryEntry) -> some View {
        VStack(spacing: 0) {
            // 日历顶栏 + 装订孔（铺满顶部，避开小组件圆角）
            HStack(spacing: 4) {
                ringHole
                Spacer(minLength: 2)
                Text(calendarHeaderText(for: current))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if current.isLunar {
                    Text("农历")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.white.opacity(0.24)))
                }
                Spacer(minLength: 2)
                ringHole
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 8)
            .background(
                LinearGradient(
                    colors: [WidgetTheme.anniversaryAccent, WidgetTheme.anniversaryAccentDeep],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            // 日历纸面主体
            ZStack {
                Color(.systemBackground)

                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 0.75)

                VStack(spacing: 3) {
                    Text(current.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    if current.daysUntil == 0 {
                        Text("今天")
                            .font(.system(size: 34, weight: .heavy, design: .rounded))
                            .foregroundStyle(WidgetTheme.anniversaryAccent)
                            .lineLimit(1)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(current.daysUntil)")
                                .font(.system(size: 40, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(Color(.label))
                                .minimumScaleFactor(0.6)
                                .lineLimit(1)
                            Text("天后")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }

                    if entries.count > 1 {
                        HStack(spacing: 4) {
                            Text(current.yearsCount > 1
                                 ? "第\(current.yearsCount)年 · \(current.passedDays)天"
                                 : "已伴 \(current.passedDays) 天")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(Color(.secondaryLabel))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)

                            Spacer(minLength: 2)

                            Button(intent: FlipAnniversaryWidgetIntent(step: 1)) {
                                HStack(spacing: 2) {
                                    Text("\(safeIndex + 1)/\(entries.count)")
                                        .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 7.5, weight: .bold))
                                }
                                .foregroundStyle(WidgetTheme.anniversaryAccent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(WidgetTheme.anniversaryAccent.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Text(current.yearsCount > 1
                             ? "第 \(current.yearsCount) 年 · 已伴 \(current.passedDays) 天"
                             : "已相伴 \(current.passedDays) 天")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color(.secondaryLabel))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .id(current.id)
                .transition(.push(from: .bottom))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 中号（4×2 全铺横向台历卡片，无外围白边）

    @ViewBuilder
    private func mediumCalendarCard(_ current: WidgetAnniversaryEntry) -> some View {
        VStack(spacing: 0) {
            // 顶部整宽日历色带 + 装订孔 + 翻页按钮
            HStack(spacing: 6) {
                ringHole

                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("纪念日")
                        .font(.system(size: 11.5, weight: .bold))
                    if current.isLunar {
                        Text("农历")
                            .font(.system(size: 8.5, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.white.opacity(0.24)))
                    }
                }
                .foregroundStyle(.white)

                Spacer(minLength: 4)

                if let nextDate = current.nextDate {
                    Text("\(AnniversaryCalendarDateFormat.monthDayText(nextDate)) · \(AnniversaryCalendarDateFormat.weekdayText(nextDate))")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                }

                if entries.count > 1 {
                    Button(intent: FlipAnniversaryWidgetIntent(step: 1)) {
                        HStack(spacing: 2) {
                            Text("\(safeIndex + 1)/\(entries.count)")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.white.opacity(0.22)))
                    }
                    .buttonStyle(.plain)
                }

                ringHole
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(
                LinearGradient(
                    colors: [WidgetTheme.anniversaryAccent, WidgetTheme.anniversaryAccentDeep],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )

            // 日历纸面主体：左侧大号倒计时 + 右侧详情与后续纪念日
            HStack(spacing: 14) {
                // 左侧大号倒计时
                VStack(spacing: 2) {
                    if current.daysUntil == 0 {
                        Text("今天")
                            .font(.system(size: 32, weight: .heavy, design: .rounded))
                            .foregroundStyle(WidgetTheme.anniversaryAccent)
                            .lineLimit(1)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(current.daysUntil)")
                                .font(.system(size: 38, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(Color(.label))
                                .minimumScaleFactor(0.6)
                                .lineLimit(1)
                            Text("天")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }

                    Text(current.daysUntil == 0 ? "第 \(current.yearsCount) 年" : "天后 · 第\(current.yearsCount)年")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(WidgetTheme.anniversaryAccent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(width: 92)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 0.75)
                    .padding(.vertical, 6)

                // 右侧标题、里程碑与后续预告
                VStack(alignment: .leading, spacing: 4) {
                    Text(current.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)

                    Text("已相伴 \(current.passedDays) 天")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)

                    let others = rotatedOthers.prefix(2)
                    if !others.isEmpty {
                        Divider().opacity(0.45).padding(.vertical, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(others)) { item in
                                HStack(spacing: 5) {
                                    if let nextDate = item.nextDate {
                                        Text(AnniversaryCalendarDateFormat.monthDayText(nextDate))
                                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                                            .foregroundStyle(WidgetTheme.anniversaryAccent)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .fill(WidgetTheme.anniversaryAccent.opacity(0.12))
                                            )
                                    } else {
                                        Circle()
                                            .fill(WidgetTheme.anniversaryAccent.opacity(0.6))
                                            .frame(width: 4, height: 4)
                                    }

                                    Text(item.title)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Color(.secondaryLabel))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text(item.countdownText)
                                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                                        .foregroundStyle(Color(.tertiaryLabel))
                                }
                            }
                        }
                    }

                    Spacer(minLength: 0)
                }
            }
            .id(current.id)
            .transition(.push(from: .bottom))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var ringHole: some View {
        Circle()
            .fill(Color.white.opacity(0.88))
            .frame(width: 5, height: 5)
            .overlay(
                Circle()
                    .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5)
            )
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "calendar.badge.plus")
                .font(.title2)
                .foregroundStyle(WidgetTheme.anniversaryAccent)
            Text("还没有纪念日")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AnniversaryAccessoryModifier: ViewModifier {
    let entry: WidgetAnniversaryEntry?

    @Environment(\.widgetFamily) private var family

    @ViewBuilder
    func body(content: Content) -> some View {
        switch family {
        case .accessoryRectangular:
            rectangular
        case .accessoryInline:
            inline
        default:
            content
        }
    }

    @ViewBuilder
    private var rectangular: some View {
        if let entry {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(entry.countdownText)
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private var inline: some View {
        if let entry {
            Text("\(entry.title) · \(entry.countdownText)")
        }
    }
}
