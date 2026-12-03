import AssistantCore
import Foundation
import SwiftData

/// 全局共享的 SwiftData 容器。App 界面和 App Intent（后台）用同一个。
enum Persistence {
    private static var storedRecoveryError: String?
    static var recoveryError: String? {
        _ = shared
        return storedRecoveryError
    }

    static var storeFiles: [URL] {
        guard let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return [] }
        return ["default.store", "default.store-wal", "default.store-shm"]
            .map { directory.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 主库文件路径（默认配置的 default.store）。供文件层维护（如密码迁移后的残留清理）使用。
    static var storeURL: URL? {
        guard let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return directory.appendingPathComponent("default.store")
    }

    static let shared: ModelContainer = {
        StartupMetrics.mark("store.open begin")
        do {
            // 优先采用单次直达的自动轻量迁移打开：V1~V9 全部为纯加法变更（新增可选/默认字段与新模型），
            // 直接按最新 Schema 打开仅反射 1 次当前模型全集，避免每次冷启动在主线程同步反射
            // V1~V9 共 9 套历史 Schema（340+ 模型描述符）导致的启动白屏与卡死。
            let container = try openStoreAutoMigrate()
            StartupMetrics.mark("store.open ready(autoMigrate)")
            return container
        } catch {
            // 若直达轻量迁移未能处理，回退到显式版本化迁移计划（AssistantMigrationPlan）；仍不动磁盘文件。
            do {
                let container = try openStore()
                StartupMetrics.mark("store.open ready")
                return container
            } catch {
                // 不删除或覆盖原库。仅用内存容器承载恢复页，禁止进入正常业务界面。
                storedRecoveryError = Self.diagnose(openError: error)
                let memSchema = Schema(AssistantSchemaV18.models)
                if let memContainer = try? ModelContainer(for: memSchema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)) {
                    return memContainer
                }
                fatalError("无法打开数据库或恢复页: \(error)")
            }
        }
    }()

    /// 带版本化迁移打开持久库。
    /// 旧库（V1）经 lightweight 阶段自动升级到 V2；**任何失败都不动磁盘文件**，
    /// 由调用方走恢复页导出原库。详见 `AssistantMigrationPlan`。
    private static func openStore() throws -> ModelContainer {
        let schema = Schema(AssistantSchemaV18.models)
        let config = ModelConfiguration(schema: schema)
        #if DEBUG
        Self.assertSchemaCoverage()
        #endif
        return try StartupMetrics.measure("openStore(versioned)") {
            try ModelContainer(for: schema, migrationPlan: AssistantMigrationPlan.self, configurations: config)
        }
    }

    /// 单次直达轻量升级路径：仅反射当前最新 Schema 一次，消除多版本 Schema 反射堆叠。
    private static func openStoreAutoMigrate() throws -> ModelContainer {
        let schema = Schema(AssistantSchemaV18.models)
        let config = ModelConfiguration(schema: schema)
        #if DEBUG
        Self.assertSchemaCoverage()
        #endif
        return try StartupMetrics.measure("openStore(autoMigrate)") {
            try ModelContainer(for: schema, configurations: config)
        }
    }

    /// 打开失败时生成可诊断的错误描述：附带库文件路径与体积，
    /// 让恢复页能引导用户导出原文件，而不是只显示一句「打不开」。
    private static func diagnose(openError: Error) -> String {
        var lines: [String] = [openError.localizedDescription]
        let files = storeFiles
        if !files.isEmpty {
            lines.append("数据库文件：")
            for url in files {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                lines.append("• \(url.lastPathComponent)（\(size / 1024) KB）")
            }
            lines.append("路径：\(files[0].deletingLastPathComponent().path)")
        }
        lines.append("原文件未被修改，可通过下方导出备份后重建数据库。")
        return lines.joined(separator: "\n")
    }

    /// V1 的每个模型必须仍在当前版本中：轻量迁移只能加字段/加模型，
    /// 删模型会让旧库升级后静默丢表。DEBUG 下断言，发布构建不增开销。
    private static func assertSchemaCoverage() {
        let v1 = Set(AssistantSchemaV1.models.map { String(describing: $0) })
        let current = Set(AssistantSchemaV18.models.map { String(describing: $0) })
        let missing = v1.subtracting(current)
        assert(missing.isEmpty, "V1 模型从当前版本消失，旧库升级会丢数据：\(missing.sorted())")
    }
}

/// Schema V1：引入迁移计划（版本化容器）之前，旧版 App 在真机上实际持久化的模型全集
/// （即无版本容器最后一次使用的 31 模型清单，到 LifeEventGuest 为止）。
/// 真机旧库的内容与此对齐时，V1→V2 轻量迁移才能直接命中；对不上的库由
/// `openStoreAutoMigrate()` 兜底。**已发布版本的模型清单不可再改：新增模型请开 V3。**
enum AssistantSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [
            TodoItem.self,
            RawMessage.self,
            DataUsageRecord.self,
            LearnedPlace.self,
            LocationStaySample.self,
            PeriodicHabit.self,
            MedicationPlan.self,
            SubscriptionItem.self,
            ItemExpiryItem.self,
            AnniversaryItem.self,
            PasswordVaultItem.self,
            IDDocumentItem.self,
            ExpenseRecord.self,
            DepartureCheckItem.self,
            VoiceMemo.self,
            VehicleProfile.self,
            StoredItem.self,
            DialogueMessageRecord.self,
            PetProfile.self,
            ChildProfile.self,
            ChildGrowthRecord.self,
            ChildMilestoneRecord.self,
            ChildHealthVisitRecord.self,
            ChildVaccinationRecord.self,
            LifeReminderAction.self,
            LifeEventProject.self,
            LifeEventStage.self,
            LifeEventTask.self,
            LifeEventPerson.self,
            LifeEventExpense.self,
            LifeEventGuest.self
        ]
    }
}

/// Schema V2：当前版本。V2 相对 V1 纯加法（Omnibox 事务 + 技能路径 3 模型 + 各模型默认值字段），
/// 走 lightweight 迁移即可。后续再有加法请新开 V3，不要原地改本清单。
enum AssistantSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [
            TodoItem.self,
            RawMessage.self,
            DataUsageRecord.self,
            LearnedPlace.self,
            LocationStaySample.self,
            PeriodicHabit.self,
            MedicationPlan.self,
            SubscriptionItem.self,
            ItemExpiryItem.self,
            AnniversaryItem.self,
            PasswordVaultItem.self,
            IDDocumentItem.self,
            ExpenseRecord.self,
            DepartureCheckItem.self,
            VoiceMemo.self,
            VehicleProfile.self,
            StoredItem.self,
            DialogueMessageRecord.self,
            PetProfile.self,
            ChildProfile.self,
            ChildGrowthRecord.self,
            ChildMilestoneRecord.self,
            ChildHealthVisitRecord.self,
            ChildVaccinationRecord.self,
            LifeReminderAction.self,
            LifeEventProject.self,
            LifeEventStage.self,
            LifeEventTask.self,
            LifeEventPerson.self,
            LifeEventExpense.self,
            LifeEventGuest.self,
            OmniboxTransaction.self,
            SkillPath.self,
            SkillStage.self,
            SkillPracticeLog.self
        ]
    }
}

/// Schema V3：当前版本。V3 相对 V2 纯加法（新增家庭常备药 MedicineItem），走 lightweight 迁移即可。
/// 已发布版本 V2 清单不可再改；后续再有加法请新开 V4。
enum AssistantSchemaV3: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(3, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV2.models + [
            MedicineItem.self
        ]
    }
}

/// Schema V4：已发布版本。V4 相对 V3 纯加法（新增饮食热量记录 FoodIntakeRecord），
/// 走 lightweight 迁移即可。已发布版本 V4 清单不可再改；后续再有加法请新开 V5。
enum AssistantSchemaV4: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(4, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV3.models + [
            FoodIntakeRecord.self
        ]
    }
}

/// Schema V5：已发布版本。V5 相对 V4 纯加法（新增饮水与饮品记录 WaterIntakeRecord），
/// 走 lightweight 迁移即可。已发布版本 V5 清单不可再改；后续再有加法请新开 V6。
enum AssistantSchemaV5: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(5, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV4.models + [
            WaterIntakeRecord.self
        ]
    }
}

/// Schema V6：已发布版本。V6 相对 V5 纯加法（新增判别反馈 OmniboxJudgmentFeedback），
/// 走 lightweight 迁移即可。已发布版本 V5 清单不可再改；后续再有加法请新开 V7。
enum AssistantSchemaV6: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(6, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV5.models + [
            OmniboxJudgmentFeedback.self
        ]
    }
}

/// Schema V7：已发布版本。V7 相对 V6 纯加法（新增每日健康快照 HealthDaySnapshotRecord），
/// 走 lightweight 迁移即可。已发布版本 V6 清单不可再改；后续再有加法请新开 V8。
enum AssistantSchemaV7: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(7, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV6.models + [
            HealthDaySnapshotRecord.self
        ]
    }
}

/// Schema V8：已发布版本。V8 相对 V7 纯加法（新增心理量表记录 PsychScaleRecord
/// 与每日情绪微记录 MoodCheckInRecord），走 lightweight 迁移即可。
/// 已发布版本 V8 清单不可再改；后续再有加法请新开 V9。
enum AssistantSchemaV8: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(8, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV7.models + [
            PsychScaleRecord.self,
            MoodCheckInRecord.self
        ]
    }
}

/// Schema V9：当前版本。V9 相对 V8 纯加法（新增宠物健康成长记录 PetRecord），走 lightweight 迁移即可。
enum AssistantSchemaV9: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(9, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV8.models + [
            PetRecord.self
        ]
    }
}

/// Schema V10：ExpenseRecord 的单据照片与 AA 分摊字段从 `@Transient`（只存内存）
/// 改为持久化属性。纯加法（三个可选属性 + 外部存储），走 lightweight 迁移。
///
/// 为什么必须升版本：这三个字段以前根本不进 schema，用户拍的单据/填的分摊
/// 重启即丢、不进备份（审计报告 PLT-01）。模型清单不变，只改属性。
enum AssistantSchemaV10: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(10, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV9.models
    }
}

/// Schema V11：TodoItem 新增 `scheduleRaw: String?`，承载时间点/时间段/全天与日历锚点重复。
/// 纯加法（单个可选字符串属性），模型清单不变，lightweight 迁移可完成；
/// 旧库该列为 NULL，`TodoItem.schedule` 自动回落 legacy 解释，行为与 V10 完全一致。
/// 刻意不新增 Date / [Int] 等多个列：日后扩展日程字段无需再升 Schema。
enum AssistantSchemaV11: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(11, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV10.models
    }
}

/// Schema V12：语音备忘支持「一条备忘 = 一组有序录音片段」、分享卡独立标题、
/// 纯文字备忘，以及用户手改标题保护。
///
/// 全部是**可选属性的纯加法**，模型清单不变、不新增 @Model、不加 @Relationship：
/// 旧库这些列为 NULL，`VoiceMemo.segments` 回落成原来的单段，
/// `isTextOnly`/`titleIsUserEdited` 回落 false，行为与 V11 完全一致。
/// 片段结构存 JSON，日后扩展字段无需再升 Schema。
enum AssistantSchemaV12: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(12, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV11.models
    }
}

/// Schema V13：待办新增「服药打卡确认时刻」可选列。
///
/// **纯加法**：`TodoItem.doseConfirmedAt: Date?`，模型清单不变、不新增 @Model、
/// 不加 @Relationship。旧库该列为 NULL，一律不作为服药证据，行为与 V12 完全一致。
///
/// 为什么需要它：「完成」不等于「服用」——逾期清理里的「算了不做」也会把待办
/// 标记为完成。拿 `completedAt` 当服药证据，放弃的那一顿会被算成「已服」，
/// 漏服被静默掩盖。只有明确的服药打卡动作才写这一列。
enum AssistantSchemaV13: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(13, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV12.models
    }
}

/// Schema V14：新增「身体档案」两张独立表。
///
/// **纯加法**：`AssistantSchemaV13.models + [BodyMetricProfile, BodyVitalRecord]`。
/// 不修改任何历史 @Model、不追加 @Relationship（V1~V13 共用运行时类型，
/// 给旧模型加关系会让迁移失败甚至白屏）。旧库没有这两张表，升级后为空，
/// 用户首次进入档案页时由 `ensureProfile(in:)` 幂等建一条档案。
enum AssistantSchemaV14: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(14, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV13.models + [
            BodyMetricProfile.self,
            BodyVitalRecord.self
        ]
    }
}

/// Schema V15：记账记录新增「已报销核销」可选列（`ExpenseRecord.isReimbursedStored: Bool?`）。
///
/// **纯加法**：模型清单与 V14 完全一致、不新增 @Model、不加 @Relationship。
/// 旧库该列为 NULL，等价于 `false`，轻量迁移零风险。
enum AssistantSchemaV15: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(15, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV14.models
    }
}

/// Schema V16：记账记录新增「不卡日常预算」可选列（`ExpenseRecord.excludesFromBudgetStored: Bool?`）。
///
/// **纯加法**：模型清单与 V15 完全一致、不新增 @Model、不加 @Relationship。
/// 旧库该列为 NULL，等价于 `false`，轻量迁移零风险。
enum AssistantSchemaV16: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(16, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV15.models
    }
}

/// Schema V17：新增结构化收集箱备忘模型 `InboxMemoRecord`（替代纯文本 `omnibox_memo.txt`，预置 `distilledAt`）。
/// 纯加法变更，轻量迁移零风险。
enum AssistantSchemaV17: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(17, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV16.models + [InboxMemoRecord.self]
    }
}

/// Schema V18：新增长期语义记忆模型 `MemoryFact`（含 status / sensitivity / sourceRef / supersededBy），
/// 并为 `DialogueMessageRecord` 新增可选 `distilledAt: Date?` 列保证蒸馏幂等。纯加法轻量迁移。
enum AssistantSchemaV18: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(18, 0, 0) }
    static var models: [any PersistentModel.Type] {
        AssistantSchemaV17.models + [MemoryFact.self]
    }
}

/// 显式版本化迁移计划。**不要再回到「打不开就删库重建」**——
/// 旧代码首次失败即删 default.store，用户数据直接蒸发；现在失败走恢复页导出原库。
enum AssistantMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [
            AssistantSchemaV1.self, AssistantSchemaV2.self, AssistantSchemaV3.self,
            AssistantSchemaV4.self, AssistantSchemaV5.self, AssistantSchemaV6.self,
            AssistantSchemaV7.self, AssistantSchemaV8.self, AssistantSchemaV9.self,
            AssistantSchemaV10.self, AssistantSchemaV11.self, AssistantSchemaV12.self,
            AssistantSchemaV13.self, AssistantSchemaV14.self, AssistantSchemaV15.self,
            AssistantSchemaV16.self, AssistantSchemaV17.self, AssistantSchemaV18.self
        ]
    }

    static var stages: [MigrationStage] {
        // V1→V2→…→V18 全是「加字段（带默认值/可选）+ 加模型」，系统 lightweight 迁移可完成。
        // 若未来出现不兼容变更（删字段/改类型），在此插自定义阶段，
        // 并把目标版本的该字段改回可选或提供默认值——不要静默丢数据。
        [
            .lightweight(fromVersion: AssistantSchemaV1.self, toVersion: AssistantSchemaV2.self),
            .lightweight(fromVersion: AssistantSchemaV2.self, toVersion: AssistantSchemaV3.self),
            .lightweight(fromVersion: AssistantSchemaV3.self, toVersion: AssistantSchemaV4.self),
            .lightweight(fromVersion: AssistantSchemaV4.self, toVersion: AssistantSchemaV5.self),
            .lightweight(fromVersion: AssistantSchemaV5.self, toVersion: AssistantSchemaV6.self),
            .lightweight(fromVersion: AssistantSchemaV6.self, toVersion: AssistantSchemaV7.self),
            .lightweight(fromVersion: AssistantSchemaV7.self, toVersion: AssistantSchemaV8.self),
            .lightweight(fromVersion: AssistantSchemaV8.self, toVersion: AssistantSchemaV9.self),
            .lightweight(fromVersion: AssistantSchemaV9.self, toVersion: AssistantSchemaV10.self),
            .lightweight(fromVersion: AssistantSchemaV10.self, toVersion: AssistantSchemaV11.self),
            .lightweight(fromVersion: AssistantSchemaV11.self, toVersion: AssistantSchemaV12.self),
            .lightweight(fromVersion: AssistantSchemaV12.self, toVersion: AssistantSchemaV13.self),
            .lightweight(fromVersion: AssistantSchemaV13.self, toVersion: AssistantSchemaV14.self),
            .lightweight(fromVersion: AssistantSchemaV14.self, toVersion: AssistantSchemaV15.self),
            .lightweight(fromVersion: AssistantSchemaV15.self, toVersion: AssistantSchemaV16.self),
            .lightweight(fromVersion: AssistantSchemaV16.self, toVersion: AssistantSchemaV17.self),
            .lightweight(fromVersion: AssistantSchemaV17.self, toVersion: AssistantSchemaV18.self)
        ]
    }
}

public enum AppSettings {
    /// 助手名称（用户可自定义，默认："小助" / "Assistant"）
    static var assistantName: String {
        get {
            let name = UserDefaults.standard.string(forKey: "assistant_custom_name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if name.isEmpty || name == "小助" || name == "Assistant" {
                return L10n.isEnglish ? "Assistant" : "小助"
            }
            return name
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed.isEmpty ? "小助" : trimmed, forKey: "assistant_custom_name")
        }
    }

    /// 对用户的称呼（默认："你" / "You"）
    static var userTitle: String {
        get {
            let title = UserDefaults.standard.string(forKey: "user_preferred_title")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if title.isEmpty || title == "你" || title == "You" {
                return L10n.isEnglish ? "You" : "你"
            }
            return title
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed.isEmpty ? "你" : trimmed, forKey: "user_preferred_title")
        }
    }

    /// 运行模式：提醒模式（默认）、安静模式、记录模式
    static var currentMode: AssistantMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: "assistant_mode"),
                  let mode = AssistantMode(rawValue: raw) else {
                return .alert
            }
            return mode
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "assistant_mode") }
    }

    /// 语音对话中是否启用 TTS 语音朗读回答
    static var voiceReplyEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "voice_reply_enabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "voice_reply_enabled") }
    }

    /// 剩余流量低于此值（MB）时生成待办
    static var lowDataThresholdMB: Double {
        get { UserDefaults.standard.object(forKey: "lowDataThresholdMB") as? Double ?? 1024 }
        set { UserDefaults.standard.set(newValue, forKey: "lowDataThresholdMB") }
    }

    /// 对话记录保留策略（默认保留 30 天，支持 7 天 / 30 天 / 不保留 / 永久）
    static var dialogueRetentionPolicy: DialogueRetentionPolicy {
        get {
            guard let raw = UserDefaults.standard.string(forKey: "dialogue_retention_policy"),
                  let policy = DialogueRetentionPolicy(rawValue: raw) else {
                return .thirtyDays // 默认开启 30 天自动保留
            }
            return policy
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "dialogue_retention_policy")
        }
    }

    /// 每日纯水补水目标（毫升，默认 1700ml 纯水）
    public static var dailyWaterGoalML: Double {
        get {
            let val = UserDefaults.standard.double(forKey: "daily_water_goal_ml")
            return val > 0 ? val : 1700
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "daily_water_goal_ml")
        }
    }

    /// 每日睡眠目标时长（小时，与「睡前提醒」sleepReminder.sleepGoalMinutes 同源，默认 7.0 小时）
    public static var dailySleepGoalHours: Double {
        let mins = UserDefaults.standard.object(forKey: "sleepReminder.sleepGoalMinutes") as? Int ?? 420
        return mins > 0 ? Double(mins) / 60.0 : 7.0
    }

    /// 每日热量摄入目标（千卡，与「食物热量估算」daily_calorie_goal_kcal 同源，默认 2000 千卡）
    public static var dailyCalorieGoalKcal: Double {
        get {
            let val = UserDefaults.standard.double(forKey: "daily_calorie_goal_kcal")
            return val > 0 ? val : 2000
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "daily_calorie_goal_kcal")
        }
    }

    // MARK: - 判别层阈值覆盖（调试页「一键应用」写入；nil = 沿用内置经验值）

    /// 阈值覆盖持久化。返回 nil 表示未覆盖，调用方应回退 `IntentDecisionPolicy.default`。
    static var intentThresholdOverride: (minTop: Double, minMargin: Double)? {
        get {
            guard UserDefaults.standard.object(forKey: "intent_threshold_min_top") != nil,
                  UserDefaults.standard.object(forKey: "intent_threshold_min_margin") != nil else {
                return nil
            }
            return (
                UserDefaults.standard.double(forKey: "intent_threshold_min_top"),
                UserDefaults.standard.double(forKey: "intent_threshold_min_margin")
            )
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.minTop, forKey: "intent_threshold_min_top")
                UserDefaults.standard.set(newValue.minMargin, forKey: "intent_threshold_min_margin")
            } else {
                UserDefaults.standard.removeObject(forKey: "intent_threshold_min_top")
                UserDefaults.standard.removeObject(forKey: "intent_threshold_min_margin")
            }
        }
    }

    /// 投喂口判别层当前生效阈值：覆盖优先，否则内置经验值。
    /// 与 `OmniboxIntentRouter.policy` 单点接线——改这里即全局生效。
    static var intentDecisionPolicy: IntentDecisionPolicy {
        if let override = intentThresholdOverride {
            return IntentDecisionPolicy(minTopProbability: override.minTop, minMargin: override.minMargin)
        }
        return .default
    }
}
