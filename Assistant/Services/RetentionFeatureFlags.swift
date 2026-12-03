import AssistantCore
import Foundation

/// 记忆与留存优化方案的本地功能开关（纯端侧 UserDefaults，支持分阶段灰度与回滚）
public enum RetentionFeatureFlags {
    public static let microInsightEnabledKey = "retention_flag_micro_insight_enabled"
    public static let microInsightDailyCapKey = "retention_flag_micro_insight_daily_cap"
    public static let userProfilePromptBlockEnabledKey = "retention_flag_user_profile_prompt_block_enabled"
    public static let eveningWrapUpEnabledKey = "retention_flag_evening_wrap_up_enabled"
    public static let crossDomainReportEnabledKey = "retention_flag_cross_domain_report_enabled"
    public static let memoryDistillationEnabledKey = "retention_flag_memory_distillation_enabled"

    /// 第 1 周：Omnibox 即时微洞察（记账 / 饮食）
    public static var microInsightEnabled: Bool {
        get { UserDefaults.standard.object(forKey: microInsightEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: microInsightEnabledKey) }
    }

    /// 每日微洞察触发上限（默认 6 次，超限回落简洁回执）
    public static var microInsightDailyCap: Int {
        get {
            if let val = UserDefaults.standard.object(forKey: microInsightDailyCapKey) as? Int {
                return min(max(1, val), 20)
            }
            return MicroInsightEngine.defaultDailyCap
        }
        set {
            UserDefaults.standard.set(min(max(1, newValue), 20), forKey: microInsightDailyCapKey)
        }
    }

    /// 第 2 周：最小版 UserProfilePromptBlock（带 token 上限）
    public static var userProfilePromptBlockEnabled: Bool {
        get { UserDefaults.standard.object(forKey: userProfilePromptBlockEnabledKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: userProfilePromptBlockEnabledKey) }
    }

    /// 第 3~4 周：晚间 15 秒收口卡
    public static var eveningWrapUpEnabled: Bool {
        get { UserDefaults.standard.object(forKey: eveningWrapUpEnabledKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: eveningWrapUpEnabledKey) }
    }

    /// 第 3~4 周：周报跨领域洞察与避坑账单
    public static var crossDomainReportEnabled: Bool {
        get { UserDefaults.standard.object(forKey: crossDomainReportEnabledKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: crossDomainReportEnabledKey) }
    }

    /// 第 5~6 周：MemoryFact 与对话/备忘蒸馏管道
    public static var memoryDistillationEnabled: Bool {
        get { UserDefaults.standard.object(forKey: memoryDistillationEnabledKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: memoryDistillationEnabledKey) }
    }
}
