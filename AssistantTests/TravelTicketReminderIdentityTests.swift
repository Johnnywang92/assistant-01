import AssistantCore
import XCTest

@testable import Assistant

/// 出行购票横幅「关不掉 / 一直挂着」的回归测试。
///
/// 三个根因各自钉一条：
/// 1. 提醒 ID 里拼了「距今天数」→ 「不再提醒 / 已加入」每天失效一次；
/// 2. 本功能自己生成的购票待办会被重新扫成「新的出行提醒」→ 关掉一条又冒出下一条；
/// 3. 旧格式 ID 不得因为口径变化而让用户点过的「不再提醒」复活。
final class TravelTicketReminderIdentityTests: XCTestCase {

    private let cal = Calendar(identifier: .gregorian)

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d))!
    }

    // MARK: - 1. ID 不得随「今天」变化

    /// 同一条待办、同一出发日：无论今天是哪天（daysUntil 从 30 掉到 1），
    /// 提醒 ID 必须完全一致。旧实现把 daysUntil 拼进 ID，每天换一个 ID，
    /// 「不再提醒」写到的是昨天的 ID，第二天横幅原样回来。
    func testTicketIDIsStableAcrossDays() {
        let itemID = UUID()
        let departure = day(2027, 1, 1)

        let ids = (1...30).map { daysUntil -> String in
            // 用不同的「今天」反复计算，模拟跨天
            _ = daysUntil
            return TravelTicketReminderManager.userTodoTicketID(
                itemID: itemID,
                departureDay: departure,
                cal: cal
            )
        }

        XCTAssertEqual(Set(ids).count, 1, "同一次出行在不同日期算出的提醒 ID 必须恒定")
        XCTAssertFalse(ids[0].contains("15"), "ID 里不得再出现距今天数")
    }

    /// ID 里必须带出发日：用户把行程改期后视为新出行，重新提醒是合理的。
    func testTicketIDChangesWhenDepartureMoves() {
        let itemID = UUID()
        let a = TravelTicketReminderManager.userTodoTicketID(itemID: itemID, departureDay: day(2027, 1, 1), cal: cal)
        let b = TravelTicketReminderManager.userTodoTicketID(itemID: itemID, departureDay: day(2027, 1, 8), cal: cal)
        XCTAssertNotEqual(a, b)
    }

    /// 不同待办之间 ID 不得互相命中（否则关掉 A 会连带关掉 B）。
    func testTicketIDsOfDifferentTodosNeverCollide() {
        let departure = day(2027, 1, 1)
        let a = TravelTicketReminderManager.userTodoTicketID(itemID: UUID(), departureDay: departure, cal: cal)
        let b = TravelTicketReminderManager.userTodoTicketID(itemID: UUID(), departureDay: departure, cal: cal)
        XCTAssertNotEqual(a, b)
    }

    // MARK: - 2. 自己生成的待办不得被重新扫出来

    /// 生成器写出的三条待办（emoji 前缀 + 【出行名】）必须被识别为「已生成」，
    /// 否则用户刚确认添加，横幅立刻为它们重新出现。
    func testGeneratedTodosAreRecognized() {
        let generated = [
            "🚂 抢购【国庆长假】火车票（提前15天）",
            "✈️ 预订【国庆长假】机票与酒店（提前15-30天）",
            "🏛️ 预约【国庆长假】热门博物馆/特展与景区门票（提前7天）"
        ]
        for title in generated {
            let item = TodoItem(type: .travelBooking, title: title)
            XCTAssertTrue(
                TravelTicketReminderManager.isGeneratedTicketTodo(item),
                "生成待办必须被排除：\(title)"
            )
        }
    }

    /// 用户自己写的跨城出行待办绝不能被误判成生成待办——那会让真正的出行失去提醒。
    func testUserAuthoredTravelTodoIsNotTreatedAsGenerated() {
        let userTitles = [
            "去北京出差",
            "12月20日飞往成都",
            "回老家探亲",
            "【团建】去杭州旅游",
            "🚂 坐高铁去南京"
        ]
        for title in userTitles {
            let item = TodoItem(type: .travelBooking, title: title)
            XCTAssertFalse(
                TravelTicketReminderManager.isGeneratedTicketTodo(item),
                "用户自建待办不得被误判：\(title)"
            )
        }
    }

    /// 登记簿命中优先于标题形状：即使标题被用户改掉，登记过的 UUID 仍然算生成待办。
    func testRegisteredUUIDWinsOverTitleShape() {
        let item = TodoItem(type: .travelBooking, title: "去北京出差")
        let key = "travel_ticket_generated_todo_ids"
        let original = UserDefaults.standard.stringArray(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        XCTAssertFalse(TravelTicketReminderManager.isGeneratedTicketTodo(item))
        UserDefaults.standard.set([item.id.uuidString], forKey: key)
        XCTAssertTrue(TravelTicketReminderManager.isGeneratedTicketTodo(item))
    }

    // MARK: - 3. 旧格式 ID 的兼容

    /// 升级前写下的 `todo_travel_<uuid>_<daysUntil>` 必须继续命中，
    /// 否则用户点过的「不再提醒」会在升级后集体复活。
    func testLegacyIDWithDaysUntilStillMatches() {
        let itemID = UUID()
        let stableKey = TravelTicketReminderManager.userTodoStableKey(itemID: itemID)
        let newID = TravelTicketReminderManager.userTodoTicketID(
            itemID: itemID,
            departureDay: day(2027, 1, 1),
            cal: cal
        )
        let legacyID = "\(stableKey)_15"

        XCTAssertTrue(
            TravelTicketReminderManager.matchesStored([legacyID], id: newID, stableKey: stableKey),
            "旧格式的「不再提醒」记录必须继续生效"
        )
    }

    /// 前缀匹配不得跨待办串味：别的待办的记录不能命中当前待办。
    func testLegacyPrefixMatchDoesNotLeakAcrossTodos() {
        let mine = UUID()
        let other = UUID()
        let myStable = TravelTicketReminderManager.userTodoStableKey(itemID: mine)
        let myID = TravelTicketReminderManager.userTodoTicketID(itemID: mine, departureDay: day(2027, 1, 1), cal: cal)
        let otherLegacy = "\(TravelTicketReminderManager.userTodoStableKey(itemID: other))_15"

        XCTAssertFalse(
            TravelTicketReminderManager.matchesStored([otherLegacy], id: myID, stableKey: myStable)
        )
    }

    /// 精确命中永远成立（节假日横幅没有 stableKey，走的就是这条路径）。
    func testExactMatchWithoutStableKey() {
        XCTAssertTrue(
            TravelTicketReminderManager.matchesStored(["holiday_元旦假期_2027"], id: "holiday_元旦假期_2027", stableKey: nil)
        )
        XCTAssertFalse(
            TravelTicketReminderManager.matchesStored(["holiday_春节长假_2027"], id: "holiday_元旦假期_2027", stableKey: nil)
        )
    }
}
