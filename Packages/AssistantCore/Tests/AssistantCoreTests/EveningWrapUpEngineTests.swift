import AssistantCore
import Foundation
import Testing

@Suite("EveningWrapUpEngine")
struct EveningWrapUpEngineTests {

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test("仅在晚间且今日 0 记录时展示，已有记录不打扰")
    func showsOnlyAtEveningWithZeroRecords() {
        let afternoon = makeDate(2026, 12, 2, hour: 15)
        let evening = makeDate(2026, 12, 2, hour: 21)
        let state = EveningWrapUpState()

        #expect(!EveningWrapUpEngine.shouldShow(isEnabled: true, todayRecordCount: 0, state: state, now: afternoon, calendar: calendar))
        #expect(!EveningWrapUpEngine.shouldShow(isEnabled: true, todayRecordCount: 1, state: state, now: evening, calendar: calendar))
        #expect(!EveningWrapUpEngine.shouldShow(isEnabled: false, todayRecordCount: 0, state: state, now: evening, calendar: calendar))
        #expect(EveningWrapUpEngine.shouldShow(isEnabled: true, todayRecordCount: 0, state: state, now: evening, calendar: calendar))
    }

    @Test("连续忽略 3 次后自动降频为 3 天一次，完成后重置计数")
    func throttlesAfterThreeConsecutiveIgnoresAndResetsOnComplete() {
        var state = EveningWrapUpState()
        for day in 1...3 {
            state = EveningWrapUpEngine.markingDismissed(state, now: makeDate(2026, 12, day, hour: 21), calendar: calendar)
        }
        #expect(state.consecutiveIgnores == 3)

        // 第 4 天、第 5 天处于降频静默期
        #expect(!EveningWrapUpEngine.shouldShow(isEnabled: true, todayRecordCount: 0, state: state, now: makeDate(2026, 12, 4, hour: 21), calendar: calendar))
        #expect(!EveningWrapUpEngine.shouldShow(isEnabled: true, todayRecordCount: 0, state: state, now: makeDate(2026, 12, 5, hour: 21), calendar: calendar))

        // 第 6 天（距第 3 天满 3 天）恢复展示
        let day6 = makeDate(2026, 12, 6, hour: 21)
        #expect(EveningWrapUpEngine.shouldShow(isEnabled: true, todayRecordCount: 0, state: state, now: day6, calendar: calendar))

        // 完成后重置忽略次数，且当天不再重复展示
        state = EveningWrapUpEngine.markingCompleted(state, now: day6, calendar: calendar)
        #expect(state.consecutiveIgnores == 0)
        #expect(!EveningWrapUpEngine.shouldShow(isEnabled: true, todayRecordCount: 0, state: state, now: day6, calendar: calendar))
    }

    @Test("收口卡选项不超过 3 个")
    func hasAtMostThreeOptions() {
        #expect(EveningWrapUpOption.allCases.count <= 3)
    }
}
