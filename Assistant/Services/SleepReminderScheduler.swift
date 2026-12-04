import AssistantCore
import Foundation
import SwiftData
@preconcurrency import UserNotifications

/// 睡前提醒的调度层：把 Core 算出的 `SleepPlan` 变成系统通知/卡片状态。
///
/// ## 触发结构（两层，解决「不开 App 就没提醒」的单点失效）
/// - **兜底层**：每次进前台（任意时段）为「本夜 + 未来 2 夜」计算计划并注册通知。
///   计划的修正项只含睡眠债（基于近 7 夜，白天任意时刻都已是完整事实），
///   不依赖当日未收工的数据。identifier 按夜幂等，重复进前台只是覆盖时刻。
/// - **精修层**：夜间时段进前台时用最新数据重算本夜并覆盖同 identifier。
///   若原通知已送达（delivered），去重规则拦截，不会补发第二条。
///
/// 综合考量：运动情况、食物摄入与夜宵/咖啡因、天气与气温突变、四季时令节律、
/// 睡前药物、身体活力指数、手机屏幕使用时长等全维度多源指标。
///
/// ## 每夜最多提醒一次（审查 B）
/// `alreadyReminded` = delivered 含本夜 identifier ∨ `lastRemindedNightKey == 本夜`。
/// 一旦观察到送达就持久化 nightKey，用户清掉通知中心也不会导致重发。
/// `.immediate`（T_fire 已过、T_bed 未到）只推卡片状态，绝不发「now+2min」通知。
@MainActor
final class SleepReminderScheduler: ObservableObject {
    static let shared = SleepReminderScheduler()

    /// 今晚的计划（「今晚睡眠」卡的数据源）；nil = 尚未同步或本夜已跳过
    @Published private(set) var tonightPlan: SleepPlan?
    /// 通知权限被拒（UI 须显示去系统设置的降级文案，不得显示「已为你安排今晚提醒」）
    @Published private(set) var notificationDenied = false
    /// 最近一次记录到的入睡起始时间点（昨夜实际入睡时刻）
    @Published private(set) var lastNightSleepOnset: Date?
    /// 最近一次记录到的总睡眠时长（小时）
    @Published private(set) var lastNightTotalSleepHours: Double?
    /// 用户是否主动点了「今晚不提醒」（只作用于本夜，跨夜自动失效）
    @Published private(set) var isTonightSkipped = false
    /// 是否已经完整跑过一次巡检。用来区分「还在算」与「算不出结果」——
    /// 两者都表现为 `tonightPlan == nil`，但 UI 文案与出口完全不同。
    @Published private(set) var hasAttemptedSync = false

    // MARK: 持久化设置

    private enum Keys {
        static let enabled = "sleepReminder.enabled"
        static let desiredHHmm = "sleepReminder.desiredBedtime"
        static let pseudoDesiredHHmm = "sleepReminder.pseudoDesiredBedtime"
        /// 推断锚点的算法版本。v1 冻结于「夜醒分期把入睡算成 02:20」的旧口径，
        /// 必须在归一化修好后作废重算，否则旧锚点会一直污染弱样本混合。
        static let pseudoDesiredVersion = "sleepReminder.pseudoDesiredVersion"
        static let windDown = "sleepReminder.windDownMinutes"
        static let goal = "sleepReminder.sleepGoalMinutes"
        static let lastRemindedNight = "sleepReminder.lastRemindedNightKey"
        static let skippedNight = "sleepReminder.skippedNightKey"
    }

    /// 推断锚点版本：2 = 夜醒桥接与「主睡眠组最早起点」修正后的口径。
    private static let currentPseudoDesiredVersion = 2

    /// 28 夜样本缓存有效期（秒）：睡眠债这类修正项以夜为单位变化，10 分钟足够新鲜。
    private static let sleepSampleRefreshSeconds: TimeInterval = 10 * 60

    /// 28 夜样本的内存缓存（审计 SVC-08：此前每次回前台都在主 actor 上重新拉取）。
    /// 样本本身不落盘（`SleepNightSample` 是纯计算值），所以冷启动必然重新拉一次；
    /// 同一进程内重复进前台则按上面的有效期命中缓存。
    private var cachedSleepSamples: [SleepNightSample] = []
    private var cachedSamplesAt: Date?
    private var cachedSamplesNightKey: Date?
    /// 是否已经真正拉取过一次（即便结果为空，也按间隔节流，避免无数据用户每次前台都打 HealthKit）。
    private var hasFetchedSleepSamples = false

    /// 通知交互分类：「推迟 20 分钟」（用户显式要求的补提醒，不受「每夜一次」限制）
    static let categoryIdentifier = "SLEEP_BEDTIME_CATEGORY"
    static let actionSnooze20M = "ACTION_SLEEP_SNOOZE_20M"

    // 设置项 setter 触发 objectWillChange，让设置页/卡片上的 Binding 能即时刷新
    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Keys.enabled) as? Bool ?? true }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: Keys.enabled)
        }
    }

    /// 期望就寝时间（引导页一次填写；"HH:mm"，00:30 表示次日凌晨）
    var desiredBedtimeHHmm: String? {
        get { UserDefaults.standard.string(forKey: Keys.desiredHHmm) }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: Keys.desiredHHmm)
        }
    }

    /// 用户是否已填写期望就寝时间（空串/非法值视为未填写）
    var hasDesiredBedtime: Bool {
        desiredBedtimeHHmm.flatMap { SleepNightNormalizer.offset(hourMinute: $0) } != nil
    }

    /// 冻结的 pseudo-desired（14 夜后自动学习，只写一次）
    private var pseudoDesiredHHmm: String? {
        UserDefaults.standard.string(forKey: Keys.pseudoDesiredHHmm)
    }

    var windDownMinutes: Int {
        get { UserDefaults.standard.object(forKey: Keys.windDown) as? Int ?? 30 }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: Keys.windDown)
        }
    }

    var sleepGoalMinutes: Int {
        get { UserDefaults.standard.object(forKey: Keys.goal) as? Int ?? 420 }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: Keys.goal)
        }
    }

    // MARK: 通知分类与交互

    /// 构造睡前提醒的通知分类对象
    static func makeCategory() -> UNNotificationCategory {
        let snooze = UNNotificationAction(
            identifier: actionSnooze20M,
            title: "20 分钟后",
            options: [],
            icon: UNNotificationActionIcon(systemImageName: "clock.arrow.circlepath")
        )
        return UNNotificationCategory(
            identifier: categoryIdentifier,
            actions: [snooze],
            intentIdentifiers: [],
            options: []
        )
    }

    /// 异步注册睡前提醒的通知分类（「推迟 20 分钟」），避免冷启动并发覆盖
    static func registerCategoryAsync() async {
        let category = makeCategory()
        let center = UNUserNotificationCenter.current()
        var updated = await center.notificationCategories()
        updated.insert(category)
        center.setNotificationCategories(updated)
    }

    /// 注册睡前提醒的通知分类（「推迟 20 分钟」）。启动时调用一次。
    static func registerCategory() {
        Task {
            await registerCategoryAsync()
        }
    }

    /// 通知快捷操作回调（AppDelegate 转发）。
    /// 「推迟 20 分钟」是用户显式要求的补提醒：绕过「每夜最多一条」，
    /// 用独立 identifier 注册一次性 +20min 通知，不覆盖本夜主提醒记录。
    static func handleNotificationResponse(_ response: UNNotificationResponse) {
        guard response.actionIdentifier == actionSnooze20M else { return }
        let original = response.notification.request
        let content = UNMutableNotificationContent()
        content.title = original.content.title
        content.body = original.content.body
        content.sound = .default
        content.categoryIdentifier = categoryIdentifier
        content.userInfo = original.content.userInfo

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 20 * 60, repeats: false)
        let request = UNNotificationRequest(
            identifier: original.identifier + "-snooze",
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                print("Failed to snooze sleep reminder: \(error)")
            }
        }
    }

    // MARK: 授权与巡检入口

    /// 显式请求系统通知权限（设置页开启开关或引导时调用）
    @discardableResult
    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            notificationDenied = !granted
            if granted {
                await syncSleepReminders()
            }
            return granted
        } catch {
            notificationDenied = true
            return false
        }
    }

    /// 前台与后台巡检调用（幂等）。计算本夜 + 未来 2 夜并注册/清理通知。
    func syncSleepReminders() async {
        guard isEnabled, HealthKitService.isAvailable else {
            tonightPlan = nil
            hasAttemptedSync = true
            return
        }

        let center = UNUserNotificationCenter.current()
        var settings = await center.notificationSettings()
        // 若处于未决状态且用户开启了提醒，主动尝试请求授权以唤醒系统权限弹窗
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            settings = await center.notificationSettings()
        }
        let authorized = (settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral)
        notificationDenied = settings.authorizationStatus == .denied

        let now = Date.now
        let calendar = Calendar.current
        // 关键修复：白天使用 upcomingNightKey 锁定今日即将到来的夜晚，避免清晨命中已过期的昨夜。
        // 先算出来再取样本，样本缓存按「夜归属日 + 有效期」命中。
        let tonightKey = SleepNightNormalizer.upcomingNightKey(for: now, calendar: calendar)
        // 「今晚不提醒」是**按夜归属日**记录的：跨过 05:00 换夜后自动失效，
        // 不需要任何清理逻辑，也不会误伤明晚。
        let skippedKey = skippedNightKey
        isTonightSkipped = skippedKey.map { calendar.isDate($0, inSameDayAs: tonightKey) } ?? false
        let samples = await sleepSamples(nightKey: tonightKey, now: now, calendar: calendar)
        let userDesiredOffset = desiredBedtimeHHmm.flatMap { SleepNightNormalizer.offset(hourMinute: $0) }

        // 提取昨夜/最近一次的实际入睡起始时间点与总时长
        // 「昨夜」必须是**目标夜之前**的最近一夜：与 Planner 内部的
        // `key < nightKey` 过滤同口径，否则凌晨时段会把「正在进行的这一夜」
        // 当成昨夜，睡眠债与昨夜质量就都算错了。
        let lastNightSample = samples.last { $0.nightKey < tonightKey }
        if let lastSample = lastNightSample {
            self.lastNightSleepOnset = SleepNightNormalizer.date(nightKey: lastSample.nightKey, offset: lastSample.onsetOffset, calendar: calendar)
            self.lastNightTotalSleepHours = Double(lastSample.asleepMinutes) / 60.0
        } else if let snapshotOnset = HealthKitService.shared.snapshot?.sleepOnset {
            self.lastNightSleepOnset = snapshotOnset
            self.lastNightTotalSleepHours = HealthKitService.shared.snapshot?.sleepHours
        }

        // pseudo-desired 是**系统推断**的参考锚点，不是用户期望。旧版本冻结于
        // 「夜醒分期把入睡算成 02:20」的口径，必须作废重算；否则它即使不再当
        // 硬护栏，也会在弱样本混合时把作息带晚（2026-12-04 用户反馈 01:10）。
        invalidateStalePseudoDesiredIfNeeded()

        // pseudo-desired：从未填写期望且样本攒够 14 夜 → 把当时习惯**冻结**为长期锚
        if userDesiredOffset == nil,
           SleepReminderPlanner.shouldFreezePseudoDesired(hasDesired: false, sampleCount: samples.count) {
            freezePseudoDesired(samples: samples, now: now, calendar: calendar)
        }
        let desiredOffset = userDesiredOffset
            ?? pseudoDesiredHHmm.flatMap { SleepNightNormalizer.offset(hourMinute: $0) }

        // 查已送达（每夜最多一次的权威依据）
        let deliveredIDs = Set(await center.deliveredNotifications().map(\.request.identifier))

        // 汇聚当日多维情景感知因素（运动、饮食、天气、温度、季节、药物、活力、屏幕时间等）
        let context = Persistence.shared.mainContext
        let contextFactors = await collectContextFactors(
            context: context,
            calendar: calendar,
            targetNightKey: tonightKey,
            lastNightSample: lastNightSample
        )

        var tonight: SleepPlan?
        for dayOffset in 0...2 {
            guard let nightKey = calendar.date(byAdding: .day, value: dayOffset, to: tonightKey) else { continue }
            let plan = SleepReminderPlanner.plan(.init(
                now: now,
                calendar: calendar,
                nightKey: nightKey,
                samples: samples,
                desiredBedtimeOffset: desiredOffset,
                desiredBedtimeIsExplicit: userDesiredOffset != nil,
                sleepGoalMinutes: sleepGoalMinutes,
                windDownMinutes: windDownMinutes,
                contextFactors: dayOffset == 0 ? contextFactors : nil
            ))

            let id = SleepReminderPlanner.notificationID(nightKey: plan.nightKey, calendar: calendar)
            let isDelivered = deliveredIDs.contains(id)
            let isLastRemindedSameDay = lastRemindedNightKey.map { calendar.isDate($0, inSameDayAs: plan.nightKey) } ?? false
            let alreadyReminded = isDelivered || isLastRemindedSameDay
            if isDelivered {
                lastRemindedNightKey = plan.nightKey
            }
            // 只对「本夜」生效；未来 2 夜的兜底注册不受用户跳过影响
            let userSkipped = dayOffset == 0 && isTonightSkipped

            let action = SleepReminderPolicy.action(
                plan: plan,
                alreadyReminded: alreadyReminded,
                notificationAuthorized: authorized,
                userSkipped: userSkipped
            )

            switch action {
            case .schedule(let fireAt):
                registerNotification(plan: plan, fireAt: fireAt, id: id)
            case .showCardOnly:
                // 前台临场时段：只亮卡片，不发通知；清掉可能存在的旧注册
                center.removePendingNotificationRequests(withIdentifiers: [id])
            case .none:
                // 已提醒过 / 计划跳过 / 权限拒绝 / 用户跳过：一律清掉本夜注册，杜绝补发
                center.removePendingNotificationRequests(withIdentifiers: [id])
            }
            if dayOffset == 0 {
                tonight = plan // 卡片展示今晚建议
            }
        }
        tonightPlan = tonight
        hasAttemptedSync = true
    }

    // MARK: - 用户显式操作：「今晚不提醒」

    /// 今晚不再提醒：撤掉本夜已注册的通知，并让卡片立刻反馈。
    ///
    /// 只写 `skippedNightKey`，**不写** `lastRemindedNightKey`——
    /// 后者代表「已经真的提醒过」，写进去会让「恢复提醒」永远失效。
    func skipTonight() async {
        let calendar = Calendar.current
        let key = SleepNightNormalizer.upcomingNightKey(for: .now, calendar: calendar)
        skippedNightKey = key
        isTonightSkipped = true
        // 立刻撤掉本夜注册（不等下一次巡检），避免用户点了还收到提醒
        let id = SleepReminderPlanner.notificationID(nightKey: key, calendar: calendar)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        await syncSleepReminders()
    }

    /// 撤销「今晚不提醒」：恢复本夜提醒（若计划仍可提醒）。
    func resumeTonight() async {
        skippedNightKey = nil
        isTonightSkipped = false
        await syncSleepReminders()
    }

    /// 让 28 夜样本缓存失效（HealthKit 授权状态变化后调用）。
    /// 不加这个出口的话，授权刚通过后的 10 分钟内仍会沿用「空样本」，
    /// 卡片会一直停在默认 23:00。
    func invalidateSleepSampleCache() {
        hasFetchedSleepSamples = false
        cachedSamplesAt = nil
        cachedSamplesNightKey = nil
        cachedSleepSamples = []
    }

    // MARK: 私有

    /// 取 28 夜睡眠样本：带内存缓存 + 最小间隔节流（审计 SVC-08）。
    ///
    /// 为什么不是每次回前台都拉：`fetchSleepNights(days: 28)` 要跨 28 夜取全部睡眠样本
    /// 并在主 actor 上按夜分组归一；而「睡眠债」这类修正项以夜为单位变化。
    /// 缓存命中条件：同一夜归属日 + `sleepSampleRefreshSeconds`（600s）内。
    /// 拉取为空时保留旧缓存，避免一次 HealthKit 抖动把计划算成「零睡眠」。
    /// 冷启动缓存为空，必然拉一次——因此这里不需要（也无法靠）持久化时间戳跳过拉取。
    private func sleepSamples(nightKey: Date, now: Date, calendar: Calendar) async -> [SleepNightSample] {
        if hasFetchedSleepSamples,
           let cachedAt = cachedSamplesAt,
           let cachedNightKey = cachedSamplesNightKey,
           calendar.isDate(cachedNightKey, inSameDayAs: nightKey),
           now.timeIntervalSince(cachedAt) < Self.sleepSampleRefreshSeconds {
            return cachedSleepSamples
        }

        let fetched = await HealthKitService.shared.fetchSleepNights(days: 28)
        hasFetchedSleepSamples = true
        cachedSamplesAt = now
        cachedSamplesNightKey = nightKey
        if !fetched.isEmpty {
            cachedSleepSamples = fetched
            return fetched
        }
        // 拉取失败或确实没有数据：有旧缓存就继续用旧的（宁可计划略旧，也别把睡眠债清零）。
        if !cachedSleepSamples.isEmpty {
            print("⚠️ [SleepReminder] 睡眠样本刷新为空，沿用 \(cachedSleepSamples.count) 夜缓存")
        }
        return cachedSleepSamples
    }

    /// 汇聚今日情景感知各维因素
    private func collectContextFactors(
        context: ModelContext,
        calendar: Calendar,
        targetNightKey: Date,
        lastNightSample: SleepNightSample?
    ) async -> SleepContextFactors {
        let healthSnapshot = HealthKitService.shared.snapshot
        let workoutMin = healthSnapshot?.workoutMinutes
        let activeCal = healthSnapshot?.activeEnergy
        let hrv = healthSnapshot?.heartRateVariability

        // 饮食记录
        var foodCalories: Double?
        var lastFoodIntake: Date?
        var hasLateCaffeine = false

        let todayStart = calendar.startOfDay(for: .now)
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? .now
        let foodDesc = FetchDescriptor<FoodIntakeRecord>(
            predicate: #Predicate<FoodIntakeRecord> { record in
                record.date >= todayStart && record.date < tomorrowStart
            },
            sortBy: [SortDescriptor(\.date, order: .forward)]
        )
        if let foods = try? context.fetch(foodDesc), !foods.isEmpty {
            foodCalories = foods.reduce(0.0) { $0 + $1.consumedCalories }
            lastFoodIntake = foods.map(\.date).max()

            let caffeineKeywords = ["咖啡", "拿铁", "美式", "卡布", "摩卡", "生椰", "浓茶", "乌龙", "绿茶", "红茶", "普洱", "奶茶", "能量饮料", "红牛", "魔爪", "可乐", "caffeine", "coffee", "tea"]
            hasLateCaffeine = foods.contains { record in
                let lower = record.foodName.lowercased()
                let isCaff = caffeineKeywords.contains { lower.contains($0) }
                let hr = calendar.component(.hour, from: record.date)
                return isCaff && hr >= 14
            }
        }

        // 同步检查「喝水记录」中的午后咖啡因摄入（14:00 后记录的咖啡/茶/奶茶）
        if !hasLateCaffeine {
            let waterDesc = FetchDescriptor<WaterIntakeRecord>(
                predicate: #Predicate<WaterIntakeRecord> { record in
                    record.date >= todayStart && record.date < tomorrowStart
                }
            )
            if let waters = try? context.fetch(waterDesc) {
                hasLateCaffeine = waters.contains { record in
                    let hr = calendar.component(.hour, from: record.date)
                    return record.caffeineMG > 0 && hr >= 14
                }
            }
        }

        // 天气与温度
        let weather = WeatherAlertService.shared.cachedWeatherSnapshot
        let isTempDropAlert = WeatherAlertService.shared.currentBanner?.type == .tempDrop
        let weatherDesc = weather?.conditionDescription
        let isRainy = weather?.isRainyOrSnowy ?? false
        let tempC = weather?.temperatureCelsius

        // 季节节律
        let season = Season.current(for: targetNightKey, calendar: calendar)

        // 睡前待服药物
        var pendingMeds: [String] = []
        let medDesc = FetchDescriptor<MedicationPlan>()
        if let medPlans = try? context.fetch(medDesc) {
            for plan in medPlans where plan.isEnabled {
                let isBedtime = (plan.mealRelation == .bedtime)
                let isLatePoint = plan.dailyTimePoints.contains { tp in
                    guard let h = Int(tp.prefix(2)) else { return false }
                    return h >= 20
                }
                if isBedtime || isLatePoint {
                    // 口径统一到 Core：只看「今天有没有服药记录」。
                    // 改动前用 `isDateInToday`（读墙上时钟），与小组件不可复现地错位。
                    let takenToday = MedicationHabitDoseResolver.isMedicationTakenToday(
                        lastTakenAt: plan.lastTakenAt, now: .now, calendar: calendar)
                    if !takenToday {
                        pendingMeds.append(plan.medName)
                    }
                }
            }
        }

        // 活力指数
        let vitality = VitalityEvaluator.evaluate(
            snapshot: healthSnapshot ?? .empty(day: .now),
            foodIntakeCalories: foodCalories,
            profile: BodyProfileContextProvider.shared.context()
        )

        // 屏幕时间
        let screenMinutes = ScreenTimeTracker.shared.todayScreenTimeMinutes

        // 昨夜睡眠质量：时长取昨夜样本的总睡眠（与睡眠债同源），
        // 恢复性睡眠占比 = (深睡 + REM) / 总睡眠。三者任一缺失就不给占比，
        // 绝不把「读不到分期」当成「恢复性睡眠 0%」。
        let lastNightMinutes = lastNightSample?.asleepMinutes
        var restorativeRatio: Double?
        if let total = healthSnapshot?.sleepHours, total > 0,
           let deep = healthSnapshot?.sleepDeep,
           let rem = healthSnapshot?.sleepREM {
            let ratio = (deep + rem) / total
            restorativeRatio = min(1, max(0, ratio))
        }

        // 愉悦指数 / 压力：**只在真的读到生理数据时才传**。
        // `PleasureIndexEvaluator` 在无数据时会返回 70 分基准值（defaultEvaluation），
        // 那是「没有依据的默认值」——当真实读数用会凭空造出一条修正。
        let hasPhysiology = healthSnapshot?.readState == .hasData
        let pleasure = hasPhysiology ? HealthKitService.shared.pleasureEvaluation : nil

        return SleepContextFactors(
            workoutMinutes: workoutMin,
            activeEnergyBurned: activeCal,
            lastWorkoutEndTime: nil,
            foodCalories: foodCalories,
            lastFoodIntakeTime: lastFoodIntake,
            hasLateCaffeineIntake: hasLateCaffeine,
            weatherDescription: weatherDesc,
            isRainyOrSnowy: isRainy,
            temperatureCelsius: tempC,
            isTempDropAlert: isTempDropAlert,
            season: season,
            pendingBedtimeMedications: pendingMeds,
            vitalityScore: Double(vitality.score),
            vitalityLevel: vitality.level,
            screenTimeMinutes: screenMinutes > 0 ? screenMinutes : nil,
            hrvSDNN: hrv,
            lastNightSleepMinutes: lastNightMinutes,
            lastNightRestorativeRatio: restorativeRatio,
            pleasureScore: pleasure?.pleasureScore,
            stressScore: pleasure?.stressScore
        )
    }

    private var lastRemindedNightKey: Date? {
        get {
            guard let ts = UserDefaults.standard.object(forKey: Keys.lastRemindedNight) as? Double else { return nil }
            return Date(timeIntervalSince1970: ts)
        }
        set {
            UserDefaults.standard.set(newValue?.timeIntervalSince1970, forKey: Keys.lastRemindedNight)
        }
    }

    /// 用户主动跳过的夜归属日。nil = 未跳过。
    private var skippedNightKey: Date? {
        get {
            guard let ts = UserDefaults.standard.object(forKey: Keys.skippedNight) as? Double else { return nil }
            return Date(timeIntervalSince1970: ts)
        }
        set {
            UserDefaults.standard.set(newValue?.timeIntervalSince1970, forKey: Keys.skippedNight)
        }
    }

    /// 旧算法冻结的 pseudo 锚点必须作废一次。用 UserDefaults 版本号而不是
    /// 「值看着不合理就丢」——后者会把夜班族的真实作息误判成脏数据。
    private func invalidateStalePseudoDesiredIfNeeded() {
        let stored = UserDefaults.standard.integer(forKey: Keys.pseudoDesiredVersion)
        guard stored < Self.currentPseudoDesiredVersion else { return }
        UserDefaults.standard.removeObject(forKey: Keys.pseudoDesiredHHmm)
        UserDefaults.standard.set(Self.currentPseudoDesiredVersion, forKey: Keys.pseudoDesiredVersion)
    }

    /// 冻结 pseudo-desired 时的锚点 = 习惯中位（当前样本组）。
    /// 只在 pseudo 为空时冻结一次。
    private func freezePseudoDesired(samples: [SleepNightSample], now: Date, calendar: Calendar) {
        guard pseudoDesiredHHmm == nil else { return }
        let plan = SleepReminderPlanner.plan(.init(
            now: now,
            calendar: calendar,
            nightKey: SleepNightNormalizer.nightKey(for: now, calendar: calendar),
            samples: samples,
            desiredBedtimeOffset: nil
        ))
        guard let habit = plan.habitOffset else { return }
        UserDefaults.standard.set(SleepNightNormalizer.hourMinute(offset: habit), forKey: Keys.pseudoDesiredHHmm)
        UserDefaults.standard.set(Self.currentPseudoDesiredVersion, forKey: Keys.pseudoDesiredVersion)
    }

    private func registerNotification(plan: SleepPlan, fireAt: Date, id: String) {
        let content = UNMutableNotificationContent()
        content.title = SleepPlanCopy.headline(for: plan)
        content.subtitle = L10n.choose("睡眠作息提醒 · 就寝准备", "Sleep Wind-Down")
        content.body = SleepPlanCopy.body(for: plan)
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = "sleep-bedtime"
        // 挂上「推迟 20 分钟」动作；userInfo 供 AppDelegate 路由
        content.categoryIdentifier = Self.categoryIdentifier
        content.userInfo = ["type": "sleepBedtime", "nightId": id]

        // 墙上时钟触发（DST 安全）：一次性、不重复
        var comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireAt)
        comps.second = 0
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        let center = UNUserNotificationCenter.current()
        center.add(request) { error in
            if let error {
                print("Failed to schedule sleep reminder: \(error)")
            }
        }
    }
}
