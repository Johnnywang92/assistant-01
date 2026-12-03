import Foundation
import XCTest
@testable import AssistantCore

final class LeisureTripModeTests: XCTestCase {

    private func makeDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 10) -> Date {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = h
        return comps.date!
    }

    func testSummarizeCalculatesDailyAverageRelaxedAmountAndBudgetProgress() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        let items = [
            LeisureTripExpenseSnapshot(
                date: makeDate(2026, 11, 18, 9),
                title: "往返机票",
                categoryName: "交通出行",
                amountCNY: 1800,
                excludesFromBudget: true
            ),
            LeisureTripExpenseSnapshot(
                date: makeDate(2026, 11, 19, 13),
                title: "海鲜大餐",
                categoryName: "餐饮美食",
                amountCNY: 420,
                excludesFromBudget: true
            ),
            LeisureTripExpenseSnapshot(
                date: makeDate(2026, 11, 20, 11),
                title: "便利店饮料",
                categoryName: "餐饮美食",
                amountCNY: 30,
                excludesFromBudget: false
            )
        ]

        let summary = LeisureTripAnalytics.summarize(
            items: items,
            tripName: "三亚度假",
            tripStartDate: makeDate(2026, 11, 18, 8),
            tripEndDate: makeDate(2026, 11, 20, 20),
            tripBudgetCNY: 5000,
            calendar: cal
        )

        XCTAssertEqual(summary.tripName, "三亚度假")
        XCTAssertEqual(summary.itemCount, 3)
        XCTAssertEqual(summary.totalAmount, 2250, accuracy: 0.001)
        XCTAssertEqual(summary.relaxedAmount, 2220, accuracy: 0.001)
        XCTAssertEqual(summary.dayCount, 3)
        XCTAssertEqual(summary.dailyAverage, 750, accuracy: 0.001)
        XCTAssertEqual(summary.tripBudgetCNY, 5000)
        XCTAssertEqual(summary.budgetRemaining ?? -1, 2750, accuracy: 0.001)
        XCTAssertEqual(summary.budgetUsedRatio ?? -1, 0.45, accuracy: 0.001)
        XCTAssertEqual(summary.categoryBreakdown.first?.categoryName, "交通出行")
        XCTAssertEqual(summary.categoryBreakdown.count, 2)
    }

    func testUnlimitedBudgetReturnsNilRemainingAndRatio() {
        let items = [
            LeisureTripExpenseSnapshot(
                date: makeDate(2026, 11, 20, 12),
                title: "迪士尼门票",
                categoryName: "休闲娱乐",
                amountCNY: 599,
                excludesFromBudget: true
            )
        ]
        let summary = LeisureTripAnalytics.summarize(
            items: items,
            tripName: "周末短途",
            tripBudgetCNY: nil
        )
        XCTAssertNil(summary.tripBudgetCNY)
        XCTAssertNil(summary.budgetRemaining)
        XCTAssertNil(summary.budgetUsedRatio)
        XCTAssertEqual(summary.dayCount, 1)
        XCTAssertEqual(summary.dailyAverage, 599, accuracy: 0.001)
    }
}
