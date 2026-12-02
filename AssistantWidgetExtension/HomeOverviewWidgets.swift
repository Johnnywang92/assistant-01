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

// MARK: - 纪念日倒计时小组件（中号 4×2 + 锁屏）

/// 纪念日倒计时。
///
/// 数据来自主 App 写入的 `snapshot.anniversaries`，农历换算由 Core 统一处理
/// （`AnniversaryCountdown`），扩展只渲染。
struct AnniversaryCountdownWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AnniversaryCountdownWidget", provider: SnapshotTimelineProvider()) { entry in
            AnniversaryCountdownWidgetView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("纪念日倒数")
        .description("下一个纪念日还有多少天，支持农历")
        .supportedFamilies([.systemMedium, .systemSmall, .accessoryRectangular, .accessoryInline])
    }
}

struct AnniversaryCountdownWidgetView: View {
    let snapshot: WidgetSnapshot

    @Environment(\.widgetFamily) private var family

    private var entries: [WidgetAnniversaryEntry] {
        snapshot.anniversaries
    }

    var body: some View {
        Group {
            if let first = entries.first {
                switch family {
                case .systemSmall:
                    smallCalendarCard(first)
                default:
                    mediumCalendarCard(first)
                }
            } else {
                emptyState
            }
        }
        .widgetContainerBackground()
        .widgetURL(URL(string: "assistant://anniversaries"))
        .modifier(AnniversaryAccessoryModifier(entry: entries.first))
    }

    private func calendarHeaderText(for entry: WidgetAnniversaryEntry) -> String {
        if let nextDate = entry.nextDate {
            return AnniversaryCalendarDateFormat.monthDayText(nextDate)
        }
        return "纪念日"
    }

    // MARK: 小号（2×2 整页台历卡片）

    @ViewBuilder
    private func smallCalendarCard(_ first: WidgetAnniversaryEntry) -> some View {
        VStack(spacing: 0) {
            // 日历顶栏 + 装订孔
            HStack(spacing: 4) {
                ringHole
                Spacer(minLength: 2)
                Text(calendarHeaderText(for: first))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if first.isLunar {
                    Text("农历")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.white.opacity(0.24)))
                }
                Spacer(minLength: 2)
                ringHole
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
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

                VStack(spacing: 2) {
                    Text(first.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    if first.daysUntil == 0 {
                        Text("今天")
                            .font(.system(size: 30, weight: .heavy, design: .rounded))
                            .foregroundStyle(WidgetTheme.anniversaryAccent)
                            .lineLimit(1)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(first.daysUntil)")
                                .font(.system(size: 34, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Color(.label))
                                .minimumScaleFactor(0.6)
                                .lineLimit(1)
                            Text("天后")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }

                    Text(first.yearsCount > 1
                         ? "第 \(first.yearsCount) 年 · 已伴 \(first.passedDays) 天"
                         : "已相伴 \(first.passedDays) 天")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: WidgetTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: WidgetTheme.cardRadius, style: .continuous)
                .strokeBorder(WidgetTheme.anniversaryAccent.opacity(0.22), lineWidth: 1)
        )
    }

    // MARK: 中号（4×2 左侧翻页日历 + 右侧详情与后续纪念日）

    @ViewBuilder
    private func mediumCalendarCard(_ first: WidgetAnniversaryEntry) -> some View {
        HStack(spacing: 12) {
            // 左侧主日历倒计时块
            AnniversaryCalendarTile(
                headerText: calendarHeaderText(for: first),
                daysUntil: first.daysUntil,
                footerText: first.daysUntil == 0 ? "第\(first.yearsCount)年" : "天后",
                accent: WidgetTheme.anniversaryAccent
            )
            .frame(width: 102)
            .frame(maxHeight: .infinity)

            // 右侧标题、里程碑与后续预告
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(WidgetTheme.anniversaryAccent)
                    Text("纪念日")
                        .font(.caption2.bold())
                        .foregroundStyle(Color(.secondaryLabel))
                    if first.isLunar {
                        Text("农历")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(WidgetTheme.anniversaryAccent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(WidgetTheme.anniversaryAccent.opacity(0.14)))
                    }
                    Spacer(minLength: 0)
                    if let nextDate = first.nextDate {
                        Text(AnniversaryCalendarDateFormat.weekdayText(nextDate))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                }

                Text(first.title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)

                Text(first.yearsCount > 1
                     ? "第 \(first.yearsCount) 年 · 已相伴 \(first.passedDays) 天"
                     : "已相伴 \(first.passedDays) 天")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)

                let others = entries.dropFirst().prefix(2)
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
        .padding(.vertical, 2)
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
