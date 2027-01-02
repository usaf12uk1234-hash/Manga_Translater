//
//  TranslationQualityTests.swift
//  MangaTranslaterTests
//
//  추가(2026-12): 번역 품질 설정 — 고품질 방식 실패 때 되돌아가기, 앞 대사·이름표 보내기, 서비스별 옵션.
//  번역이 실제로 나아졌는지는 아이폰에서 같은 화를 비교해야 안다.
//

import Foundation
import Testing
import AppCore
import ComicNet
@testable import MangaTranslater

@Suite("번역 품질 설정")
@MainActor
struct TranslationQualityTests {

    // MARK: 애플 고품질 방식

    /// 전체 테스트가 몰리면 차례가 수십 초 늦게 올 수 있어 제한 시간을 넉넉히 둔다.
    private static func makeBridge() -> AppleTranslationBridge { AppleTranslationBridge(timeLimit: .seconds(600)) }

    /// 요청이 끝날 때까지 화면처럼 `process` 를 부른다. 멈추더라도 브리지의 제한 시간이 끝낸다.
    private static func serve(
        _ bridge: AppleTranslationBridge,
        until task: Task<[String], Error>,
        _ answer: @escaping @MainActor (Int, [String]) throws -> [String]
    ) async -> (result: Result<[String], Error>, calls: Int) {
        var calls = 0
        var isDone = false
        let waiter = Task { @MainActor in
            let result = await task.result
            isDone = true
            return result
        }
        while !isDone {
            await bridge.process { texts in
                calls += 1
                return try answer(calls, texts)
            }
            await Task.yield()
        }
        return (await waiter.value, calls)
    }

    private struct Refused: Error {}

    @Test("고품질 방식이 실패하면 기존 방식으로 한 번 더 번역하고, 안내는 한 번만 한다")
    func fallsBackOnce() async throws {
        guard AppleTranslationBridge.supportsHighQuality else { return }
        let bridge = Self.makeBridge()
        for round in 0..<2 {
            let task = Task { try await bridge.translatePreferringHighQuality(["a"], source: .auto, target: .korean) }
            let served = await Self.serve(bridge, until: task) { call, texts in
                if call == 1 { throw Refused() }
                return texts.map { $0 + "!" }
            }
            #expect(try served.result.get() == ["a!"])
            #expect(served.calls == 2)
            #expect(bridge.lastUsedFallback)
            #expect(bridge.takeFallbackNotice() == (round == 0))
        }
    }

    @Test("고품질 방식이 세 번 이어서 실패하면 더 시도하지 않는다")
    func stopsTryingAfterRepeatedFailures() async throws {
        guard AppleTranslationBridge.supportsHighQuality else { return }
        let bridge = Self.makeBridge()
        var calls: [Int] = []
        for _ in 0..<4 {
            let task = Task { try await bridge.translatePreferringHighQuality(["a"], source: .auto, target: .korean) }
            let served = await Self.serve(bridge, until: task) { call, texts in
                if call == 1, calls.count < 3 { throw Refused() }
                return texts
            }
            calls.append(served.calls)
        }
        #expect(calls == [2, 2, 2, 1])
        #expect(bridge.lastUsedFallback)

        // 다른 언어로 바꾸면 고품질을 다시 시도한다.
        let other = Task { try await bridge.translatePreferringHighQuality(["a"], source: .auto, target: .english) }
        _ = await Self.serve(bridge, until: other) { _, texts in texts }
        #expect(!bridge.lastUsedFallback)
    }

    @Test("취소는 실패로 보지 않고 다시 번역하지도 않는다")
    func cancelDoesNotFallBack() async throws {
        let bridge = Self.makeBridge()
        let task = Task { try await bridge.translatePreferringHighQuality(["a"], source: .auto, target: .korean) }
        let served = await Self.serve(bridge, until: task) { _, texts in
            bridge.cancel()
            return texts
        }
        #expect(throws: CancellationError.self) { try served.result.get() }
        #expect(served.calls == 1)
        #expect(!bridge.takeFallbackNotice())
    }

    // MARK: 외부 AI

    private static func reply(_ content: String) -> StubTransport.Outcome {
        let payload: [String: Any] = ["choices": [["message": ["content": content]]]]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return .success(data: data, statusCode: 200, headers: [:])
    }

    private static func translator(
        _ transport: StubTransport, baseURL: String, chunkSize: Int = 40
    ) -> DeepSeekTranslator {
        DeepSeekTranslator(
            apiKey: "demo-key", baseURL: baseURL, model: "m",
            transport: transport, sleeper: { _ in }, chunkSize: chunkSize
        )
    }

    private static func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        let object = try JSONSerialization.jsonObject(with: data)
        return try #require(object as? [String: Any])
    }

    private static func systemText(_ request: URLRequest) throws -> String {
        let messages = try #require(try body(request)["messages"] as? [[String: String]])
        return messages.first?["content"] ?? ""
    }

    @Test("서비스마다 맞는 옵션만 보낸다")
    func optionsPerService() async throws {
        let cases: [(url: String, temperature: Double?, effort: String?, thinking: String?)] = [
            ("https://api.deepseek.com", 1.3, nil, "disabled"),
            ("https://generativelanguage.googleapis.com/v1beta/openai/", nil, "minimal", nil),
            ("https://api.openai.com/v1", nil, "none", nil),
            ("https://api.example.com", 1.1, nil, nil),
        ]
        for item in cases {
            let transport = StubTransport(outcomes: [Self.reply("[\"ok\"]")])
            _ = try await Self.translator(transport, baseURL: item.url)
                .translate(["a"], source: .japanese, target: .korean)
            let request = try #require(transport.requests.first)
            let body = try Self.body(request)
            #expect(body["temperature"] as? Double == item.temperature)
            #expect(body["reasoning_effort"] as? String == item.effort)
            #expect((body["thinking"] as? [String: String])?["type"] == item.thinking)
        }
    }

    @Test("옵션을 거절하면(400) 옵션 없이 한 번만 다시 보낸다")
    func retriesWithoutOptions() async throws {
        let refused = StubTransport.Outcome.success(data: Data("bad option".utf8), statusCode: 400, headers: [:])
        let transport = StubTransport(outcomes: [refused, Self.reply("[\"ok\"]")])
        let out = try await Self.translator(transport, baseURL: "https://api.openai.com/v1")
            .translate(["a"], source: .japanese, target: .korean)
        #expect(out == ["ok"])
        #expect(transport.requestCount == 2)
        let last = try #require(transport.requests.last)
        let body = try Self.body(last)
        #expect(body["reasoning_effort"] == nil)
        #expect(body["messages"] != nil)

        let always = StubTransport(outcomes: [refused, refused])
        await #expect(throws: TranslationError.http(status: 400, body: "bad option")) {
            _ = try await Self.translator(always, baseURL: "https://api.openai.com/v1")
                .translate(["a"], source: .japanese, target: .korean)
        }
        #expect(always.requestCount == 2)
    }

    @Test("이름표와 최근 대사만 참고로 보내고, 나눠 보낼 때는 앞 묶음도 이어 준다")
    func sendsReference() async throws {
        let transport = StubTransport(outcomes: [Self.reply("[\"첫째\"]"), Self.reply("[\"둘째\"]")])
        let previous = (0..<20).map { DialoguePair(source: "s\($0);", translated: "t\($0);") }
        _ = try await Self.translator(transport, baseURL: "https://api.example.com", chunkSize: 1).translate(
            ["one", "two"], source: .japanese, target: .korean,
            context: TranslationContext(previous: previous, glossary: "太郎=타로")
        )
        #expect(transport.requests.count == 2)
        let first = try Self.systemText(transport.requests[0])
        #expect(first.contains("太郎=타로"))
        #expect(first.contains("s19;") && first.contains("s8;") && !first.contains("s7;"))
        let second = try Self.systemText(transport.requests[1])
        #expect(second.contains("첫째"))
    }

    @Test("참고할 것이 없으면 지시문에 빈 참고란을 넣지 않는다")
    func noEmptyReference() {
        let prompt = DeepSeekTranslator.systemPrompt(source: .japanese, target: .korean)
        #expect(prompt.contains("한국어") && prompt.contains("일본어"))
        #expect(!prompt.contains("[Glossary") && !prompt.contains("[Earlier"))
    }

    // MARK: 짧은 대사와 남은 일본어

    @Test("짧은 대사는 사전으로 옮기고 문장부호를 살린다")
    func shortPhrases() {
        #expect(ShortPhrases.korean(for: "うん") == "응")
        #expect(ShortPhrases.korean(for: "う ん…") == "응…")
        #expect(ShortPhrases.korean(for: "ウン！？") == "응?!")
        #expect(ShortPhrases.korean(for: "うーん。") == "으음")
        #expect(ShortPhrases.korean(for: "うんと言った") == nil)
        #expect(ShortPhrases.korean(for: "…") == nil)
    }

    @Test("한국어 번역에 남은 가나와 한자를 찾는다")
    func findsLeftoverJapanese() {
        #expect(JapaneseLeftover.isIn("너무苦手해"))
        #expect(JapaneseLeftover.isIn("기울기를求める"))
        #expect(JapaneseLeftover.isIn("정말ﾀﾞﾒ"))
        #expect(!JapaneseLeftover.isIn("진짜 못해… OK? 100%"))
    }

    @Test("사전에 있는 대사는 번역기에 보내지 않고 순서를 지킨다")
    func mixesDictionaryAndTranslator() async throws {
        let suite = "TranslationQualityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.translationBackend = .appleOnDevice
        settings.targetLanguage = .korean
        let bridge = Self.makeBridge()
        let pipeline = PageTranslationPipeline(
            settings: settings, resolver: { _ in nil }, appleBridge: bridge,
            makeRecognizer: { _, _ in VisionTextRecognizer(languages: ["ja-JP"]) }, bubbleReader: nil
        )
        let lines = ["うん", "元気", "えっ"].map {
            MangaTextLine(text: $0, boundingBox: CGRect(x: 0, y: 0, width: 0.1, height: 0.1), isVertical: true)
        }
        var sent: [String] = []
        let task = Task { try await pipeline.translate(lines, detectedSource: .japanese).map(\.translated) }
        let served = await Self.serve(bridge, until: task) { _, texts in
            sent += texts
            return texts.map { _ in "잘 지내" }
        }
        #expect(try served.result.get() == ["응", "잘 지내", "엇"])
        #expect(sent == ["元気"])
    }

    // MARK: 저장본과 설정

    @Test("품질·모델이 다르면 저장본도 다르다")
    func engineSeparatesCache() throws {
        let suite = "TranslationQualityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        var names: Set<String> = []
        func record() {
            names.insert(PageTranslationKey(
                manga: Manga(sourceID: SourceID("demo"), url: "https://a.test/m", title: "m"),
                chapterID: "1", page: 0, source: .japanese, target: .korean,
                backend: settings.translationBackend, engine: settings.translationEngine
            ).pageFileName)
        }
        settings.translationBackend = .appleOnDevice
        settings.usesHighQualityOnDevice = true
        record()
        settings.usesHighQualityOnDevice = false
        record()
        settings.translationBackend = .bringYourOwnKey
        settings.deepSeekModel = "a"
        record()
        settings.deepSeekModel = "b"
        record()
        #expect(names.count == (AppleTranslationBridge.supportsHighQuality ? 4 : 3))
    }

    @Test("새 설정은 저장·복원되고, 예전 백업에 없으면 기본값이다")
    func settingsRoundTrip() throws {
        var snapshot = SettingsSnapshot()
        snapshot.usesHighQualityOnDevice = true
        snapshot.keepsSoundEffects = false
        snapshot.translationGlossary = "太郎=타로"
        let decoded = try JSONDecoder().decode(SettingsSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(decoded == snapshot)
        let old = try JSONDecoder().decode(SettingsSnapshot.self, from: Data("{}".utf8))
        #expect(!old.usesHighQualityOnDevice && old.translationGlossary.isEmpty && old.keepsSoundEffects)
    }

    @Test("백업할 설정에 새 설정도 들어가 복원해도 그대로다")
    func snapshotKeepsNewSettings() throws {
        let suite = "TranslationQualityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.usesHighQualityOnDevice = true
        settings.keepsSoundEffects = false
        settings.translationGlossary = "太郎=타로"
        let saved = settings.snapshot()
        settings.resetToDefaults()
        #expect(!settings.usesHighQualityOnDevice && settings.keepsSoundEffects)
        #expect(settings.translationGlossary.isEmpty)
        settings.apply(saved)
        #expect(settings.usesHighQualityOnDevice && !settings.keepsSoundEffects)
        #expect(settings.translationGlossary == "太郎=타로")
    }
}
