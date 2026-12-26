//
//  AppleTranslationBridgeTests.swift
//  MangaTranslaterTests
//
//  기기 내 번역 브리지의 요청 관리 규칙(설정 유지, 한 번만 응답, 시간 초과, 취소).
//  실제 TranslationSession 은 쓰지 않는다. 애플 번역 자체가 되는지는 실기기에서 확인해야 한다.
//  원문 언어를 .auto 로 두어 언어팩 상태 조회도 하지 않는다.
//

import Foundation
import Testing
import AppCore
@testable import MangaTranslater

@Suite("Apple 번역 브리지")
@MainActor
struct AppleTranslationBridgeTests {

    /// 요청을 시작하고, 브리지가 요청을 등록할 때까지 기다린다.
    private static func start(
        _ bridge: AppleTranslationBridge,
        _ texts: [String]
    ) async -> Task<[String], Error> {
        let before = bridge.configuration
        let task = Task { try await bridge.translate(texts, source: .auto, target: .korean) }
        let deadline = Date().addingTimeInterval(30)
        while bridge.configuration == before, Date() < deadline { await Task.yield() }
        return task
    }

    @Test("번역하는 동안과 끝난 뒤에 configuration 이 바뀌지 않는다")
    func keepsConfigurationWhileTranslating() async throws {
        let bridge = AppleTranslationBridge()
        let task = await Self.start(bridge, ["a", "b"])
        let before = bridge.configuration
        #expect(before != nil)

        await bridge.process { texts in
            #expect(bridge.configuration == before)
            return texts.map { $0 + "!" }
        }
        #expect(try await task.value == ["a!", "b!"])
        #expect(bridge.configuration == before)
    }

    @Test("같은 언어의 다음 요청은 configuration 이 달라져 다시 실행된다")
    func nextRequestRetriggers() async throws {
        let bridge = AppleTranslationBridge()
        let first = await Self.start(bridge, ["a"])
        let firstConfiguration = bridge.configuration
        await bridge.process { $0 }
        _ = try await first.value

        let second = await Self.start(bridge, ["b"])
        #expect(bridge.configuration != firstConfiguration)
        await bridge.process { $0 }
        #expect(try await second.value == ["b"])
    }

    @Test("응답이 없으면 시간 초과로 끝나고, 다음 요청은 정상 처리된다")
    func timesOut() async throws {
        let bridge = AppleTranslationBridge(timeLimit: .milliseconds(50))
        let task = await Self.start(bridge, ["a"])
        await #expect(throws: TranslationError.timedOut) { try await task.value }

        // 이미 끝난 요청이므로 아무 일도 하지 않아야 한다
        await bridge.process { _ in
            Issue.record("끝난 요청을 다시 처리함")
            return []
        }
    }

    @Test("취소하면 대기가 풀리고, 늦게 온 응답은 무시된다")
    func cancelReleasesAndIgnoresLateResult() async throws {
        let bridge = AppleTranslationBridge()
        let task = await Self.start(bridge, ["a"])
        await bridge.process { texts in
            bridge.cancel()
            return texts
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("줄 수가 다르면 오류로 끝난다")
    func countMismatch() async throws {
        let bridge = AppleTranslationBridge()
        let task = await Self.start(bridge, ["a", "b"])
        await bridge.process { _ in ["하나"] }
        await #expect(throws: TranslationError.countMismatch(expected: 2, got: 1)) { try await task.value }
    }
}
