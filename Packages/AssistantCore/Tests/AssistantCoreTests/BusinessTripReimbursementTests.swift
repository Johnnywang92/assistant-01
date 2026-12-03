import Foundation
import XCTest
@testable import AssistantCore

final class BusinessTripReimbursementTests: XCTestCase {

    private func makeDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 10, _ min: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = h
        comps.minute = min
        return comps.date!
    }

    func testSummarizeCalculatesTotalsReceiptsAndCategories() {
        let items = [
            ReimbursementItem(
                date: makeDate(2026, 11, 18, 8, 30),
                title: "北京到上海高铁",
                categoryName: "交通出行",
                amountCNY: 553.0,
                projectTag: "上海出差",
                status: .pending,
                hasReceipt: true
            ),
            ReimbursementItem(
                date: makeDate(2026, 11, 18, 19, 0),
                title: "客户晚餐",
                categoryName: "餐饮美食",
                amountCNY: 320.5,
                projectTag: "上海出差",
                status: .pending,
                hasReceipt: false
            ),
            ReimbursementItem(
                date: makeDate(2026, 11, 19, 12, 0),
                title: "酒店住宿",
                categoryName: "居家日用",
                amountCNY: 680.0,
                projectTag: "上海出差",
                status: .reimbursed,
                hasReceipt: true
            ),
            ReimbursementItem(
                date: makeDate(2026, 11, 19, 15, 0),
                title: "机场打车",
                categoryName: "交通出行",
                amountCNY: 95.0,
                projectTag: "上海出差",
                status: .pending,
                hasReceipt: true
            )
        ]

        let summary = BusinessTripReimbursementFormatter.summarize(items: items, tripName: "上海出差")
        XCTAssertEqual(summary.tripName, "上海出差")
        XCTAssertEqual(summary.itemCount, 4)
        XCTAssertEqual(summary.totalAmount, 1648.5, accuracy: 0.001)
        XCTAssertEqual(summary.pendingAmount, 968.5, accuracy: 0.001)
        XCTAssertEqual(summary.reimbursedAmount, 680.0, accuracy: 0.001)
        XCTAssertEqual(summary.pendingCount, 3)
        XCTAssertEqual(summary.reimbursedCount, 1)
        XCTAssertEqual(summary.receiptAttachedCount, 3)
        XCTAssertEqual(summary.missingReceiptCount, 1)
        XCTAssertEqual(summary.categoryBreakdown.first?.categoryName, "居家日用")
        XCTAssertEqual(summary.categoryBreakdown.count, 3)
        XCTAssertEqual(summary.earliestDate, makeDate(2026, 11, 18, 8, 30))
        XCTAssertEqual(summary.latestDate, makeDate(2026, 11, 19, 15, 0))
    }

    func testExportCSVIncludesBOMForeignCurrencyAndEscaping() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let items = [
            ReimbursementItem(
                date: makeDate(2026, 11, 18, 9, 15),
                title: "一兰拉面, \"新宿店\"",
                categoryName: "餐饮美食",
                amountCNY: 57.60,
                currencyCode: "JPY",
                foreignAmount: 1200,
                exchangeRateToCNY: 0.0480,
                projectTag: "东京出差",
                status: .pending,
                hasReceipt: true
            )
        ]

        let csv = BusinessTripReimbursementFormatter.exportCSV(tripName: "东京出差", items: items, timeZone: tz)
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}序号,日期时间,出差/项目,费用类别,消费说明,人民币金额(CNY)"))
        XCTAssertTrue(csv.contains("\"一兰拉面, \"\"新宿店\"\"\""))
        XCTAssertTrue(csv.contains(",57.60,JPY,1200.00,0.0480,待报销,已附凭证"))
        XCTAssertTrue(csv.contains("合计,,东京出差,共 1 笔"))
    }

    func testExportMarkdownFormatsSummaryAndSanitizesPipes() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let items = [
            ReimbursementItem(
                date: makeDate(2026, 11, 19, 14, 0),
                title: "高铁|一等座",
                categoryName: "交通出行",
                amountCNY: 880.0,
                projectTag: "北京出差",
                status: .pending,
                hasReceipt: false
            )
        ]

        let md = BusinessTripReimbursementFormatter.exportMarkdown(tripName: "北京出差", items: items, timeZone: tz)
        XCTAssertTrue(md.contains("# 出差报销清单：北京出差"))
        XCTAssertTrue(md.contains("**¥880.00**"))
        XCTAssertTrue(md.contains("缺 1 笔凭证"))
        XCTAssertTrue(md.contains("| 1 | 11-19 14:00 | 交通出行 | 高铁/一等座 | ¥880.00 | - | 待报销 | 缺票 |"))
    }
}
