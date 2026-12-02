import SwiftUI

// MARK: - 小组件视觉令牌
//
// 小组件扩展与主 App 是两个进程、两套模块，**不能共享 App 的 `AppTheme`**：
// `Assistant/Theme/AppTheme.swift` 属于主 App target，扩展 target 编译时看不到它。
//
// 所以小组件侧的令牌独立成文件放在 `WidgetShared/`（主 App 与扩展都编译这个目录）。
// 数值与 App 首页保持一致（§3.1 色板 / §3.2 字号 / §3.3 圆角），
// 但**不引入依赖**——小组件只用系统动态色，保证深浅色自动适配。
//
// 变更纪律：改这里的数值时同步改 `AppTheme.swift` 的对应项，
// 否则桌面与 App 会出现视觉分叉。

enum WidgetTheme {
    // MARK: 色板（§3.1）

    /// 主蓝
    static let primary = Color(red: 0.102, green: 0.451, blue: 0.910)
    /// 完成环轨道
    static let ringTrack = Color(red: 0.910, green: 0.933, blue: 0.984)
    /// 主任务行底
    static let priorityRow = Color(red: 0.918, green: 0.945, blue: 1.0)
    /// 主文字
    static let text = Color(red: 0.125, green: 0.129, blue: 0.141)
    /// 次级文字
    static let secondaryText = Color(red: 0.373, green: 0.388, blue: 0.408)
    /// 三级文字
    static let tertiaryText = Color(red: 0.604, green: 0.627, blue: 0.651)
    /// 成功绿
    static let success = Color(red: 0.204, green: 0.659, blue: 0.325)
    /// 警告黄（色块）
    static let warning = Color(red: 0.984, green: 0.737, blue: 0.016)
    /// 警告文字（深色，在浅黄底上对比 ≥ 4.5:1）
    static let warningText = Color(red: 0.698, green: 0.416, blue: 0.0)
    /// 时间带：空闲段
    static let timelineFree = Color(red: 0.910, green: 0.933, blue: 0.984)
    /// 时间带：已安排段
    static let timelineBusy = Color(red: 0.102, green: 0.451, blue: 0.910)
    /// 时间带：提醒点
    static let timelineReminder = Color(red: 0.984, green: 0.737, blue: 0.016)
    /// 纪念日日历头色（暖玫瑰红，兼顾经典日历红与纪念日氛围）
    static let anniversaryAccent = Color(red: 0.906, green: 0.275, blue: 0.412)
    /// 纪念日日历头深色渐变尾
    static let anniversaryAccentDeep = Color(red: 0.792, green: 0.184, blue: 0.345)

    // MARK: 圆角（§3.3）

    static let cardRadius: CGFloat = 16
    static let blockRadius: CGFloat = 8
    static let chipRadius: CGFloat = 12
}

/// 小组件用的完成环。宽度按比例算，不写死像素。
struct WidgetProgressRing: View {
    let fraction: Double
    let lineWidth: CGFloat
    let tint: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(WidgetTheme.ringTrack, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            Circle()
                .trim(from: 0, to: max(0.001, min(1, fraction)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// 小组件用的今日节奏条。色块宽度按 `weight × GeometryReader` 算。
struct WidgetRhythmBar: View {
    /// 空闲段占比
    let freeRatio: Double
    /// 已安排段占比
    let busyRatio: Double

    var body: some View {
        GeometryReader { geo in
            let free = max(0, min(1, freeRatio))
            let busy = max(0, min(1, busyRatio))
            HStack(spacing: 1) {
                Rectangle()
                    .fill(WidgetTheme.timelineFree)
                    .frame(width: geo.size.width * free)
                Rectangle()
                    .fill(WidgetTheme.timelineBusy)
                    .frame(width: geo.size.width * busy)
                if free + busy < 1 {
                    Rectangle()
                        .fill(WidgetTheme.timelineFree)
                }
            }
        }
    }
}

// MARK: - 纪念日日历卡片共享组件（App 与桌面小组件同源）

enum AnniversaryCalendarDateFormat {
    private static let weekdaySymbols = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    static func monthDayText(_ date: Date, calendar: Calendar = .current) -> String {
        let m = calendar.component(.month, from: date)
        let d = calendar.component(.day, from: date)
        return "\(m)月\(d)日"
    }

    static func monthShortText(_ date: Date, calendar: Calendar = .current) -> String {
        let m = calendar.component(.month, from: date)
        return "\(m)月"
    }

    static func weekdayText(_ date: Date, calendar: Calendar = .current) -> String {
        let idx = max(1, min(7, calendar.component(.weekday, from: date))) - 1
        return weekdaySymbols[idx]
    }

    static func fullCalendarDateText(_ date: Date, calendar: Calendar = .current) -> String {
        let y = calendar.component(.year, from: date)
        let m = calendar.component(.month, from: date)
        let d = calendar.component(.day, from: date)
        return "\(y)年\(m)月\(d)日 · \(weekdayText(date, calendar: calendar))"
    }
}

/// 撕页/台历风格的纪念日倒计时日历块，供 App 纪念日卡片、临近筹备横幅与桌面小组件共用。
struct AnniversaryCalendarTile: View {
    let headerText: String
    let daysUntil: Int
    var footerText: String? = nil
    var accent: Color = WidgetTheme.anniversaryAccent
    var compact: Bool = false

    private var cornerRadius: CGFloat {
        compact ? 10 : 14
    }

    var body: some View {
        VStack(spacing: 0) {
            // 日历顶部色带 + 装订孔
            HStack(spacing: 3) {
                ringHole
                Spacer(minLength: 2)
                Text(headerText)
                    .font(.system(size: compact ? 9 : 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                ringHole
            }
            .padding(.horizontal, compact ? 5 : 7)
            .padding(.vertical, compact ? 3.5 : 5)
            .background(
                LinearGradient(
                    colors: [accent, accent.opacity(0.86)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            // 日历纸面主体（带中间翻页折痕）
            ZStack {
                Color(.systemBackground)

                // 翻页日历中线折痕
                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 0.75)

                VStack(spacing: compact ? 0 : 1) {
                    if daysUntil == 0 {
                        Text("今天")
                            .font(.system(size: compact ? 16 : 22, weight: .heavy, design: .rounded))
                            .foregroundStyle(accent)
                            .minimumScaleFactor(0.75)
                            .lineLimit(1)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 1.5) {
                            Text("\(daysUntil)")
                                .font(.system(size: compact ? 18 : 26, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Color(.label))
                                .minimumScaleFactor(0.6)
                                .lineLimit(1)
                            Text("天")
                                .font(.system(size: compact ? 9 : 11, weight: .semibold))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }

                    if let footerText, !footerText.isEmpty {
                        Text(footerText)
                            .font(.system(size: compact ? 8 : 9.5, weight: .medium))
                            .foregroundStyle(daysUntil == 0 ? accent : Color(.secondaryLabel))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .padding(.horizontal, compact ? 4 : 6)
                .padding(.vertical, compact ? 4 : 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.07), radius: compact ? 2 : 4, x: 0, y: compact ? 1 : 2)
    }

    private var ringHole: some View {
        Circle()
            .fill(Color.white.opacity(0.85))
            .frame(width: compact ? 3.5 : 4.5, height: compact ? 3.5 : 4.5)
            .overlay(
                Circle()
                    .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5)
            )
    }
}
