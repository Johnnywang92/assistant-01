import AssistantCore
import Foundation
import Testing

@Suite("UserProfilePromptComposer")
struct UserProfilePromptComposerTests {

    @Test("敏感话题门控：普通问句不注入健康和财务事实，相关话题才注入")
    func gatesSensitiveFactsByTopic() {
        let facts = [
            UserProfileFactSnippet(content: "习惯晚上 11 点后开启勿扰", sensitivity: .general, weight: 0.9),
            UserProfileFactSnippet(content: "对花生轻度过敏", sensitivity: .health, weight: 1.0),
            UserProfileFactSnippet(content: "每月 10 号发工资", sensitivity: .finance, weight: 1.0)
        ]

        let generalResult = UserProfilePromptComposer.compose(
            dietarySummary: nil,
            confirmedFacts: facts,
            query: "今天有什么快递"
        )
        #expect(generalResult != nil)
        #expect(generalResult!.contains("勿扰"))
        #expect(!generalResult!.contains("花生"))
        #expect(!generalResult!.contains("工资"))

        let healthResult = UserProfilePromptComposer.compose(
            dietarySummary: nil,
            confirmedFacts: facts,
            query: "晚饭吃什么比较健康"
        )
        #expect(healthResult != nil)
        #expect(healthResult!.contains("花生"))
        #expect(!healthResult!.contains("工资"))

        let financeResult = UserProfilePromptComposer.compose(
            dietarySummary: nil,
            confirmedFacts: facts,
            query: "这个月预算还剩多少钱"
        )
        #expect(financeResult != nil)
        #expect(financeResult!.contains("工资"))
        #expect(!financeResult!.contains("花生"))
    }

    @Test("严格遵守 token 上限（300 tokens）")
    func respectsMaxTokenBudget() {
        let longDiet = String(repeating: "偏好微辣少糖常喝美式", count: 25)
        let facts = (1...8).map { i in
            UserProfileFactSnippet(content: "已确认偏好条目\(i)：" + String(repeating: "习惯细节", count: 12), sensitivity: .general, weight: 1.0)
        }

        let result = UserProfilePromptComposer.compose(
            dietarySummary: longDiet,
            confirmedFacts: facts,
            query: "随便聊聊",
            maxTokens: 300
        )
        #expect(result != nil)
        #expect(PromptTokenEstimator.estimateTokens(result!) <= 300)
    }

    @Test("无饮食画像且无事实时返回 nil")
    func returnsNilWhenEmpty() {
        let result = UserProfilePromptComposer.compose(
            dietarySummary: nil,
            confirmedFacts: [],
            query: "你好"
        )
        #expect(result == nil)
    }
}
