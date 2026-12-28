//
//  RegressionPropertyTests.swift
//  MangaTranslaterTests
//
//  추가(2026-12): 고친 버그를 예시 하나가 아니라 "언제나 지켜야 할 성질"로 확인한다.
//  무작위 입력은 씨앗이 고정되어 있어 실패하면 같은 입력으로 다시 볼 수 있다.
//

import Foundation
import Testing
import AppCore
@testable import MangaTranslater

/// SplitMix64. 실행할 때마다 같은 순서로 나온다.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &self)] }

    mutating func word(_ length: ClosedRange<Int> = 1...8) -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<Int.random(in: length, using: &self)).map { _ in pick(letters) })
    }
}

@Suite("고친 버그의 성질")
struct RegressionPropertyTests {

    private static let rounds = 300

    @Test("다른 사이트의 쿠키는 어떤 조합에서도 붙지 않는다")
    func cookiesNeverCrossSites() throws {
        var random = SeededRandom(seed: 1)
        let hosts = ["a.test", "www.a.test", "img.a.test", "b.test", "www.b.test", "xa.test", "a.test.b.test"]
        for _ in 0..<Self.rounds {
            let page = random.pick(hosts), target = random.pick(hosts), owner = random.pick(hosts)
            let wide = Bool.random(using: &random)
            let cookie = try #require(HTTPCookie(properties: [
                .name: "n", .value: "v", .domain: (wide ? "." : "") + owner, .path: "/",
            ]))
            func covers(_ host: String) -> Bool { host == owner || (wide && host.hasSuffix("." + owner)) }
            let header = WebAddress.cookieHeader(
                [cookie], page: URL(string: "https://\(page)/"), target: try #require(URL(string: "https://\(target)/1.jpg"))
            )
            #expect((header != nil) == (covers(page) && covers(target)), "\(page) \(target) \(owner) \(wide)")
        }
    }

    @Test("인터넷 페이지는 집 안 주소를 어떻게 적어도 읽지 못한다")
    func privateAddressesAreNeverFetched() throws {
        var random = SeededRandom(seed: 2)
        let page = URL(string: "https://manga.example/")
        for _ in 0..<Self.rounds {
            func byte(_ range: ClosedRange<Int> = 0...255) -> Int { Int.random(in: range, using: &random) }
            let parts = random.pick([
                [127, byte(), byte(), byte()], [10, byte(), byte(), byte()], [192, 168, byte(), byte()],
                [172, byte(16...31), byte(), byte()], [169, 254, byte(), byte()], [0, byte(), byte(), byte()],
            ])
            let number = parts.reduce(0) { $0 * 256 + $1 }
            let forms = [
                parts.map(String.init).joined(separator: "."),
                parts.map { "0" + String($0, radix: 8) }.joined(separator: "."),
                parts.map { "0x" + String($0, radix: 16) }.joined(separator: "."),
                String(number), "0x" + String(number, radix: 16),
            ]
            for host in forms {
                let url = try #require(URL(string: "http://\(host)/a.png"))
                #expect(!WebAddress.canFetchImage(page: page, target: url), "\(host)")
            }
        }
    }

    @Test("저장하는 주소에는 로그인 정보가 남지 않는다")
    func storedAddressesHaveNoSecrets() throws {
        var random = SeededRandom(seed: 3)
        for _ in 0..<Self.rounds {
            let name = random.pick(["access_token", "Session", "sid", "code", "X-Signature", "password", "jwt"])
            let text = "https://\(random.word()):SECRET@a.test/\(random.word())?\(random.word())=1&\(name)=SECRET#SECRET"
            let url = try #require(URL(string: text))
            let stored = try #require(WebAddress.storable(url))
            #expect(!stored.contains("SECRET"), "\(text)")
        }
    }

    @Test("긴 그림을 나눈 조각은 전체를 빠짐없이 덮고 최대 비율을 넘지 않는다")
    func slicesCoverTheImage() {
        var random = SeededRandom(seed: 4)
        for _ in 0..<Self.rounds {
            let width = Int.random(in: 1...120, using: &random)
            let spread = (0..<Int.random(in: 1...1500, using: &random)).map { _ in Int.random(in: 0...255, using: &random) }
            let ranges = LongImageSlicer.ranges(rowSpread: spread, width: width)
            #expect(ranges.first?.lowerBound == 0 && ranges.last?.upperBound == spread.count)
            #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
            #expect(ranges.allSatisfy { !$0.isEmpty && Double($0.count) <= Double(width) * LongImageSlicer.maximumRatio })
        }
    }

    @Test("화·언어·엔진·쪽 중 하나라도 다르면 저장 위치가 다르다")
    func cacheKeysDoNotCollide() {
        var random = SeededRandom(seed: 5)
        let manga = Manga(sourceID: SourceID("demo"), url: "https://a.test/m", title: "m")
        let languages: [TranslationLanguage] = [.auto, .japanese, .english, .korean]
        var seen: [String: String] = [:]
        for _ in 0..<Self.rounds {
            let chapter = random.pick(["", "1", "2", "/ch/1", "/ch/1|x", random.word()])
            let page = Int.random(in: 0...30, using: &random)
            let source = random.pick(languages), target = random.pick(languages)
            let backend = random.pick([TranslationBackend.appleOnDevice, .bringYourOwnKey, .cloudService])
            let key = PageTranslationKey(
                manga: manga, chapterID: chapter, page: page, source: source, target: target, backend: backend
            )
            let input = "\(page) \(source) \(target) \(backend) \(chapter)"
            let earlier = seen.updateValue(input, forKey: key.pageFileName)
            #expect(earlier == nil || earlier == input)
        }
    }

    @Test("자동 원문 언어는 항상 정해지고, 가나가 있으면 일본어다")
    func sourceLanguageIsAlwaysDecided() {
        var random = SeededRandom(seed: 6)
        for _ in 0..<60 {
            let text = random.pick(["ー・", "漢字", "hello there", "안녕하세요", "", "…!?"]) + random.word()
            let previous = random.pick([nil, TranslationLanguage.english, .korean, .japanese])
            let plain = SourceLanguageGuess.resolve([text], previous: previous)
            #expect(plain != .auto)
            if let previous { #expect(plain == previous) }
            #expect(SourceLanguageGuess.resolve([text, "の"], previous: previous) == .japanese)
        }
    }

    @Test("직접 막은 도메인은 자신과 하위 도메인에만 맞고, 다시 다듬어도 같다")
    func customAddressesMatchOnlyTheirDomain() throws {
        var random = SeededRandom(seed: 7)
        for _ in 0..<Self.rounds {
            let host = "\(random.word(3...8)).\(random.word(3...8)).test"
            let address = try #require(AdBlockRules.customAddress(from: "https://\(host.uppercased())/"))
            #expect(AdBlockRules.customAddress(from: address) == address)
            func blocks(_ text: String) throws -> Bool {
                AdBlockRules.matches(try #require(URL(string: text)), custom: [address])
            }
            let other = random.word()
            #expect(try blocks("https://\(host)/\(other)"))
            #expect(try blocks("http://\(other).\(host):8080/"))
            #expect(try !blocks("https://\(other)\(host)/"))
            #expect(try !blocks("https://\(host).\(other).test/"))
            #expect(try !blocks("https://safe.test/?u=https://\(host)/"))
        }
    }

    @MainActor
    @Test("번역 요청은 성공·취소·오류가 어떤 순서로 와도 꼭 한 번 끝난다")
    func bridgeAlwaysFinishes() async {
        var random = SeededRandom(seed: 8)
        let bridge = AppleTranslationBridge()
        for round in 0..<60 {
            let before = bridge.configuration
            let task = Task { try await bridge.translate(["\(round)"], source: .auto, target: .korean) }
            let deadline = Date().addingTimeInterval(30)
            while bridge.configuration == before, Date() < deadline { await Task.yield() }
            let action = Int.random(in: 0...3, using: &random)
            switch action {
            case 0: await bridge.process { $0 }
            case 1: bridge.cancel()
            case 2: await bridge.process { _ in [] }
            default: await bridge.process { texts in bridge.cancel(); return texts }
            }
            bridge.cancel()
            let result = await task.result
            #expect(((try? result.get()) == ["\(round)"]) == (action == 0))
        }
    }
}
