import AssistantCore
import SwiftData
import SwiftUI

/// 晚间 15 秒收口卡：
/// - 仅在晚间（≥ 20:00）且今日一条记录都没有时出现，不打扰已记录用户
/// - 最多 3 个选项，一次点击完成记录
/// - 连续忽略 3 次自动降频，并提供一键关闭入口
struct EveningWrapUpCardView: View {
    @Environment(\.modelContext) private var context
    @AppStorage(RetentionFeatureFlags.eveningWrapUpEnabledKey) private var isEnabled: Bool = false
    @AppStorage("selected_companion_persona") private var selectedPersonaRaw: String = CompanionPersonaType.warmRoommate.rawValue

    @State private var shouldDisplay = false
    @State private var completedFeedback: String?
    @State private var offeredRecordedToday = false

    private static let stateKey = "evening_wrap_up_state_v1"

    private var persona: CompanionPersonaType {
        CompanionPersonaType(rawValue: selectedPersonaRaw) ?? .warmRoommate
    }

    var body: some View {
        Group {
            if let feedback = completedFeedback {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(feedback)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous))
                .transition(.opacity)
            } else if shouldDisplay {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: persona.avatarIcon)
                            .foregroundStyle(persona.accentColor)
                        Text(L10n.tr("今天还没留痕，15 秒收个口？"))
                            .font(.subheadline.bold())
                        Spacer()
                        Menu {
                            Button(L10n.tr("今晚先跳过")) {
                                dismissForToday()
                            }
                            Button(L10n.tr("关闭晚间收口卡"), role: .destructive) {
                                isEnabled = false
                                withAnimation { shouldDisplay = false }
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(4)
                        }
                        .accessibilityLabel(L10n.tr("关闭晚间收口卡"))
                    }

                    HStack(spacing: 8) {
                        ForEach(EveningWrapUpOption.allCases) { option in
                            Button {
                                complete(with: option)
                            } label: {
                                Label(L10n.tr(option.title), systemImage: option.systemImage)
                                    .font(.caption.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(.bordered)
                            .tint(persona.accentColor)
                        }
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: AppRadius.large, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onAppear {
            evaluateVisibility()
        }
        .onChange(of: isEnabled) { _, _ in
            evaluateVisibility()
        }
    }

    private func evaluateVisibility() {
        guard isEnabled else {
            shouldDisplay = false
            return
        }
        let todayCount = countTodayRecords()
        let state = loadState()
        let show = EveningWrapUpEngine.shouldShow(
            isEnabled: isEnabled,
            todayRecordCount: todayCount,
            state: state
        )
        shouldDisplay = show
        if show && !offeredRecordedToday {
            offeredRecordedToday = true
            RetentionMetricsService.shared.recordWrapUpOffered()
        }
    }

    private func complete(with option: EveningWrapUpOption) {
        let saved = PsychRecordStore.saveMoodCheckIn(
            day: .now,
            mood: option.moodScore,
            energy: option.energyScore,
            stress: option.stressScore,
            note: "晚间快捷收口：\(option.title)",
            in: context
        )
        guard saved else { return }

        let next = EveningWrapUpEngine.markingCompleted(loadState())
        saveState(next)
        RetentionMetricsService.shared.recordWrapUpRecovered()
        RetentionMetricsService.shared.recordEntry()
        Haptic.light()

        withAnimation(.easeInOut(duration: 0.25)) {
            shouldDisplay = false
            completedFeedback = "已记下今天的「\(option.title)」，早点休息~"
        }
    }

    private func dismissForToday() {
        let next = EveningWrapUpEngine.markingDismissed(loadState())
        saveState(next)
        Haptic.light()
        withAnimation(.easeOut(duration: 0.2)) {
            shouldDisplay = false
        }
    }

    private func countTodayRecords() -> Int {
        let cal = Calendar.current
        let start = cal.startOfDay(for: .now)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? .now

        let expenseCount = (try? context.fetchCount(FetchDescriptor<ExpenseRecord>(
            predicate: #Predicate { $0.date >= start && $0.date < end }
        ))) ?? 0
        if expenseCount > 0 { return expenseCount }

        let foodCount = (try? context.fetchCount(FetchDescriptor<FoodIntakeRecord>(
            predicate: #Predicate { $0.date >= start && $0.date < end }
        ))) ?? 0
        if foodCount > 0 { return foodCount }

        let moodCount = (try? context.fetchCount(FetchDescriptor<MoodCheckInRecord>(
            predicate: #Predicate { $0.day >= start && $0.day < end }
        ))) ?? 0
        if moodCount > 0 { return moodCount }

        let memoCount = (try? context.fetchCount(FetchDescriptor<InboxMemoRecord>(
            predicate: #Predicate { $0.createdAt >= start && $0.createdAt < end }
        ))) ?? 0
        return memoCount
    }

    private func loadState() -> EveningWrapUpState {
        guard let data = UserDefaults.standard.data(forKey: Self.stateKey),
              let decoded = try? JSONDecoder().decode(EveningWrapUpState.self, from: data) else {
            return EveningWrapUpState()
        }
        return decoded
    }

    private func saveState(_ state: EveningWrapUpState) {
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.stateKey)
        }
    }
}
