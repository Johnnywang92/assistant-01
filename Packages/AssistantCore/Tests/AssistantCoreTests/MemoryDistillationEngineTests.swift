import AssistantCore
import Foundation
import Testing

@Suite("MemoryDistillationEngine")
struct MemoryDistillationEngineTests {

    @Test("提取高信号偏好与敏感分级，忽略一次性工具指令")
    func extractsPersonalFactsAndSkipsOneOffCommands() {
        let healthFacts = MemoryDistillationEngine.extractCandidates(
            from: "我对花生轻度过敏，平时喝奶茶要无糖。",
            sourceRef: "msg-1",
            sourceType: "dialogue"
        )
        #expect(healthFacts.count == 1)
        #expect(healthFacts[0].sensitivity == .health)
        #expect(healthFacts[0].confidence >= 0.8)

        let financeFacts = MemoryDistillationEngine.extractCandidates(
            from: "我每月 10 号发工资",
            sourceRef: "msg-2",
            sourceType: "inboxMemo"
        )
        #expect(financeFacts.count == 1)
        #expect(financeFacts[0].category == .finance)
        #expect(financeFacts[0].sensitivity == .finance)

        // 一次性指令与纯问句不应被抽取
        let commandFacts = MemoryDistillationEngine.extractCandidates(
            from: "帮我记账午饭 35 元",
            sourceRef: "msg-3",
            sourceType: "dialogue"
        )
        #expect(commandFacts.isEmpty)

        let questionFacts = MemoryDistillationEngine.extractCandidates(
            from: "我今天预算还剩多少？",
            sourceRef: "msg-4",
            sourceType: "dialogue"
        )
        #expect(questionFacts.isEmpty)
    }

    @Test("置信度随 lastConfirmedAt 衰减，半衰期为 60 天")
    func decaysConfidenceOverTime() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t60 = t0.addingTimeInterval(60 * 86_400)
        let t180 = t0.addingTimeInterval(180 * 86_400)

        let fresh = MemoryDistillationEngine.effectiveConfidence(
            baseConfidence: 0.8,
            lastConfirmedAt: t0,
            createdAt: t0,
            now: t0
        )
        let half = MemoryDistillationEngine.effectiveConfidence(
            baseConfidence: 0.8,
            lastConfirmedAt: t0,
            createdAt: t0,
            now: t60
        )
        let stale = MemoryDistillationEngine.effectiveConfidence(
            baseConfidence: 0.8,
            lastConfirmedAt: t0,
            createdAt: t0,
            now: t180
        )

        #expect(abs(fresh - 0.8) < 0.001)
        #expect(abs(half - 0.4) < 0.001)
        #expect(stale < half)
        #expect(stale >= MemoryDistillationEngine.minDecayedConfidence)
    }
}
