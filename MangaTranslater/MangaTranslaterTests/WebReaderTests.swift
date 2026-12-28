//
//  WebReaderTests.swift
//  MangaTranslaterTests
//
//  추가(2026-12): 웹 브라우저의 주소·이동 판단, 광고 차단 규칙, 페이지 스크립트.
//

import Foundation
import Testing
import UIKit
import WebKit
@testable import MangaTranslater

@Suite("웹 브라우저 규칙")
struct WebReaderRulesTests {

    @Test("주소창 글을 주소 또는 검색으로 바꾼다", arguments: [
        ("https://a.example/1?x=2", "https://a.example/1?x=2"),
        ("  example.com/ch/3 ", "https://example.com/ch/3"),
        ("example.com:8080/a", "https://example.com:8080/a"),
    ])
    func addresses(input: String, expected: String) {
        #expect(WebAddress.url(from: input)?.absoluteString == expected)
    }

    @Test("주소가 아닌 글과 위험한 주소는 검색으로 보낸다", arguments: ["원피스 1화", "manga", "javascript:alert(1)", "file:///etc/hosts"])
    func searches(input: String) {
        #expect(WebAddress.url(from: input)?.host == "www.google.com")
    }

    @Test("사이트 이름은 하위 도메인을 떼고 비교한다")
    func sites() {
        #expect(WebAddress.site(of: URL(string: "https://img.a.example.com/x")) == "example.com")
        #expect(WebAddress.site(of: URL(string: "https://m.example.co.kr")) == "example.co.kr")
        #expect(WebAddress.site(of: URL(string: "http://192.168.0.10/x")) == "192.168.0.10")
    }

    @Test("다른 사이트의 그림을 받을 때 보던 페이지의 전체 주소를 넘기지 않는다")
    func referers() throws {
        let page = try #require(URL(string: "https://a.example/read/1?token=secret#p"))
        let other = try #require(URL(string: "https://cdn.example.net/1.jpg"))
        let same = try #require(URL(string: "https://a.example/1.jpg"))
        let plain = try #require(URL(string: "http://a.example/1.jpg"))
        #expect(WebAddress.referer(page: page, target: other) == "https://a.example/")
        #expect(WebAddress.referer(page: page, target: same) == "https://a.example/read/1?token=secret")
        #expect(WebAddress.referer(page: page, target: plain) == nil)
    }

    private static func cookie(_ name: String, domain: String, secure: Bool = false, path: String = "/") throws -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: "1", .domain: domain, .path: path]
        if secure { properties[.secure] = "TRUE" }
        return try #require(HTTPCookie(properties: properties))
    }

    @Test("그림에는 보던 사이트의 쿠키만 붙인다")
    func imageCookies() throws {
        let cookies = [
            try Self.cookie("shared", domain: ".manga.example"),
            try Self.cookie("hostOnly", domain: "www.manga.example"),
            try Self.cookie("other", domain: ".bank.example"),
            try Self.cookie("safe", domain: ".manga.example", secure: true),
        ]
        func header(_ page: String, _ target: String) throws -> String? {
            WebAddress.cookieHeader(cookies, page: URL(string: page), target: try #require(URL(string: target)))
        }
        let page = "https://www.manga.example/1"
        let sibling = try #require(try header(page, "https://img.manga.example/1.jpg"))
        #expect(sibling.contains("shared") && sibling.contains("safe") && !sibling.contains("hostOnly"))
        #expect(try header(page, "https://www.bank.example/me.png") == nil)
        #expect(try header("https://evil.example/", "https://www.bank.example/me.png") == nil)
        #expect(try header("https://evilmanga.example/", "https://img.manga.example/1.jpg") == nil)
        #expect(try header(page, "http://img.manga.example/1.jpg")?.contains("safe") == false)
    }

    @Test("그림 주소가 다른 사이트로 넘어가면 쿠키를 떼고, 집 안 기기로는 가지 않는다")
    func imageRedirects() throws {
        let page = URL(string: "https://evil.example/")
        let cookies = [try Self.cookie("a", domain: ".evil.example"), try Self.cookie("b", domain: ".bank.example")]
        var request = URLRequest(url: try #require(URL(string: "https://www.bank.example/me.png")))
        request.setValue("a=1; b=1", forHTTPHeaderField: "Cookie")
        let next = try #require(ImageRedirectGuard.prepared(request, page: page, cookies: cookies))
        #expect(next.value(forHTTPHeaderField: "Cookie") == nil)

        for address in ["http://192.168.0.1/a.png", "http://127.1/a.png", "http://localhost./a", "http://router/a",
                        "http://[::1]/a", "http://0300.0250.0.1/a", "http://2130706433/a",
                        "http://0177.0.0.1/a", "http://012.0.0.1/a", "file:///etc/hosts"] {
            let url = try #require(URL(string: address))
            #expect(ImageRedirectGuard.prepared(URLRequest(url: url), page: page, cookies: cookies) == nil, "\(address)")
        }
        let banner = try #require(URL(string: "https://ads.example.net/1.jpg"))
        #expect(ImageRedirectGuard.prepared(URLRequest(url: banner), page: page, cookies: []) != nil)
        #expect(ImageRedirectGuard.prepared(
            URLRequest(url: banner), page: page, cookies: [], blocked: ["ads.example.net"]
        ) == nil)
        let nas = try #require(URL(string: "http://192.168.0.10/1.jpg"))
        #expect(WebAddress.canFetchImage(page: URL(string: "http://192.168.0.10/"), target: nas))
        #expect(WebAddress.canFetchImage(page: page, target: try #require(URL(string: "https://cdn1.example.net/1.jpg"))))
    }

    @Test("마지막 주소를 저장할 때 로그인 정보는 뺀다", arguments: [
        ("https://a.example/read?no=12#p3", "https://a.example/read?no=12"),
        ("https://a.example/cb?access_token=x&no=1", "https://a.example/cb"),
        ("https://user:pw@a.example/1", "https://a.example/1"),
        ("https://a.example/1?api-key=x", "https://a.example/1"),
        ("https://a.example/1?auth_code=x", "https://a.example/1"),
        ("https://a.example/1?authorization=x", "https://a.example/1"),
        ("https://a.example/1?next=https://b.example/?t=1", "https://a.example/1"),
        ("https://a.example/1?author=kim", "https://a.example/1?author=kim"),
        ("https://a.example/1?client_auth=x", "https://a.example/1"),
        ("https://a.example/1?authorisation=x", "https://a.example/1"),
        ("https://a.example/1?auth_origin=x", "https://a.example/1"),
        ("https://a.example/1?next=%2Fcb%3Faccess_token%3Dx", "https://a.example/1"),
        ("https://a.example/1?author_id=3", "https://a.example/1?author_id=3"),
        ("https://a.example/1?authorization_code=x", "https://a.example/1"),
    ])
    func storedAddress(input: String, expected: String) throws {
        #expect(WebAddress.storable(try #require(URL(string: input))) == expected)
    }

    @Test("보관함은 페이지의 출처별로 나뉜다")
    func origins() {
        #expect(WebAddress.origin(of: URL(string: "https://A.example/1")) == "https://a.example:443")
        #expect(WebAddress.origin(of: URL(string: "https://a.example:443/2")) == "https://a.example:443")
        #expect(WebAddress.origin(of: URL(string: "http://a.example/1")) == "http://a.example:80")
        #expect(WebAddress.origin(of: URL(string: "about:blank")) == nil)
    }

    @Test("페이지가 스스로 다른 사이트로 넘기는 것만 막는다")
    func pageMoves() throws {
        let here = URL(string: "https://manga.example.com/1")
        let ad = try #require(URL(string: "https://ad.example.net/"))
        let next = try #require(URL(string: "https://www.example.com/2"))
        let store = try #require(URL(string: "itms-apps://apps.apple.com/app/id1"))
        func decide(_ url: URL, scripted: Bool = true, following: Bool = false, blocks: Bool = true) -> WebNavigationRule.Decision {
            WebNavigationRule.page(from: here, to: url, isScripted: scripted, isFollowingRequest: following, blocksAds: blocks)
        }
        #expect(decide(ad) == .ask)
        #expect(decide(next) == .allow)
        #expect(decide(ad, scripted: false) == .allow)
        #expect(decide(ad, following: true) == .allow)
        #expect(decide(ad, blocks: false) == .allow)
        #expect(decide(store, scripted: false, blocks: false) == .ask)
        #expect(WebNavigationRule.newWindow(from: here, to: ad, blocksAds: true) == .ask)
        #expect(WebNavigationRule.newWindow(from: here, to: next, blocksAds: true) == .allow)
    }

    @Test("긴 그림은 여백에서 나누고 빠지거나 겹치는 줄이 없다")
    func slicing() {
        var spread = [Int](repeating: 200, count: 1000)
        for row in 170..<180 { spread[row] = 0 }
        let ranges = LongImageSlicer.ranges(rowSpread: spread, width: 100)
        #expect((170..<180).contains(ranges[0].upperBound))
        #expect(ranges.first?.lowerBound == 0)
        #expect(ranges.last?.upperBound == 1000)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        #expect(ranges.allSatisfy { Double($0.count) <= 100 * LongImageSlicer.maximumRatio })
        #expect(LongImageSlicer.ranges(rowSpread: [Int](repeating: 0, count: 150), width: 100) == [0..<150])
    }
}

@Suite("광고 차단 규칙")
struct AdBlockRulesTests {

    static let sample = """
    [Adblock Plus 2.0]
    ! 설명
    ||ads.example.com^
    ||track.example.net^$third-party,script
    ||pop.example.org^$popup
    ||pop2.example.org^$popup,third-party
    ||frame.example.org^$subdocument
    ||cdn.example.org/ads/*/banner.$image,domain=a.example|b.example
    ||odd.example.org^$removeparam=x
    ||한글.example^
    @@||ads.example.com/player.js$script
    /generic-ad.
    ##.ad-box
    ##.kept
    #@#.kept
    site.example#@#.ad-box
    a.example,b.example##div[id^="ad_"]
    google.*##.never-global
    ##.x:has-text(광고)
    a.example#?#.y:-abp-has(.z)
    a.example##+js(abort)
    """

    private func rules(_ json: String) throws -> [[String: Any]] {
        try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
    }

    @Test("옮길 수 있는 규칙만 옮긴다")
    func converts() throws {
        let converted = AdBlockRules.convert(Self.sample)
        #expect(converted.networkCount == 4)
        #expect(converted.cosmeticCount == 2)

        let network = try rules(try #require(converted.network.first))
        #expect(network.count == 5)
        // 예외는 앞의 규칙만 되돌리므로 맨 뒤에 있어야 한다.
        #expect((network.last?["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules")

        let hides = try rules(try #require(converted.cosmetic.first))
        let general = try #require(hides.first?["trigger"] as? [String: Any])
        #expect(general["unless-domain"] as? [String] == ["*site.example"])
        let limited = try #require(hides.last?["trigger"] as? [String: Any])
        #expect(limited["if-domain"] as? [String] == ["*a.example", "*b.example"])
    }

    @Test("주소 규칙은 그 도메인과 하위 도메인에만 맞는다")
    func filterMatches() throws {
        let filter = try #require(AdBlockRules.urlFilter("ads.example.com^"))
        func matches(_ address: String) -> Bool {
            address.range(of: filter, options: .regularExpression) != nil
        }
        #expect(matches("https://ads.example.com/x.js"))
        #expect(matches("https://cdn.ads.example.com:8443/x.js"))
        #expect(!matches("https://myads.example.com/x.js"))
        #expect(!matches("https://ads.example.com.evil.test/x.js"))
        #expect(!matches("https://manga.test/?from=ads.example.com/"))
    }

    @Test("직접 넣은 주소를 다듬는다", arguments: [
        ("ads.example.com", "ads.example.com"),
        (" https://Ads.Example.com/ ", "ads.example.com"),
        ("||ads.example.com^", "ads.example.com"),
        ("https://ads.example.com./", "ads.example.com"),
        ("https://ads.example.com/foo/../banner", "ads.example.com/banner"),
        ("ads.example.com/banner?next=https://other.test", "ads.example.com/banner"),
        ("https://ads.example.com/banner/1.js?x=2#y", "ads.example.com/banner/1.js"),
    ])
    func customAddresses(input: String, expected: String) {
        #expect(AdBlockRules.customAddress(from: input) == expected)
    }

    @Test("너무 넓거나 주소가 아닌 글은 받지 않는다", arguments: ["", "com", "co.kr", "광고 주소", "javascript:alert(1)", "a..b", "file:///x"])
    func rejectsCustomAddresses(input: String) {
        #expect(AdBlockRules.customAddress(from: input) == nil)
    }

    @Test("경로로 막은 주소는 포트가 있어도 맞고, 끝에 / 가 없는 주소도 맞는다")
    func customAddressForms() throws {
        let address = try #require(AdBlockRules.customAddress(from: "https://ads.example.com:8443/banner"))
        func blocks(_ text: String, _ custom: String) throws -> Bool {
            AdBlockRules.matches(try #require(URL(string: text)), custom: [custom])
        }
        #expect(try blocks("https://ads.example.com:8443/banner", address))
        #expect(try blocks("https://ads.example.com/banner/1.js", address))
        #expect(try !blocks("https://ads.example.com/comic/1.jpg", address))
        #expect(try !blocks("https://ads.example.com/banners", address))
        #expect(try blocks("https://ads.example.com", "ads.example.com"))
        #expect(try blocks("https://user@ads.example.com/x", "ads.example.com"))
        #expect(try blocks("https://ads.example.com./x", "ads.example.com"))
        #expect(try !blocks("https://ads.example.com:pw@safe.test/", "ads.example.com"))
    }

    @Test("직접 막은 주소는 누른 링크와 새 창이라도 묻고, 차단을 끄면 묻지 않는다")
    func handBlockedMoves() throws {
        let here = URL(string: "https://manga.example.com/1")
        let ad = try #require(URL(string: "https://ads.example.net/x"))
        func decide(following: Bool = false, blocks: Bool = true) -> WebNavigationRule.Decision {
            WebNavigationRule.page(
                from: here, to: ad, isScripted: false, isFollowingRequest: following,
                blocksAds: blocks, isBlockedByHand: true
            )
        }
        #expect(decide() == .ask)
        #expect(decide(following: true) == .ask)
        #expect(decide(blocks: false) == .allow)
        #expect(WebNavigationRule.newWindow(from: ad, to: ad, blocksAds: true, isBlockedByHand: true) == .ask)
    }

    @Test("사용자가 스스로 연 막은 주소만, 같은 항목 안에서만 묻지 않는다")
    func approvals() throws {
        let rules = ["ads.test", "a.test/ad1", "a.test/ad2"]
        func asks(_ target: String, known: String?) throws -> Bool {
            AdBlockRules.needsApproval(
                try #require(URL(string: target)), custom: rules, known: [nil, known.flatMap { URL(string: $0) }]
            )
        }
        #expect(try asks("https://ads.test/x", known: nil))
        #expect(try !asks("https://ads.test/x", known: "https://ads.test/"))
        #expect(try asks("https://a.test/ad2", known: "https://a.test/ad1"))
        #expect(try asks("https://a.test/ad1", known: "https://a.test/comic"))
        #expect(try asks("https://ads.test/", known: "https://a.test/ad1"))
        #expect(try !asks("https://a.test/comic", known: nil))
    }

    @Test("눌러 지운 광고는 그 사이트의 숨김 규칙이 되고 주소 차단에는 쓰이지 않는다")
    func hiddenEntries() throws {
        let entry = try #require(AdBlockRules.hiddenEntry(host: "m.a.test", selector: "#top > div.ad-box"))
        #expect(entry == "m.a.test###top > div.ad-box")
        #expect(AdBlockRules.hidden(entry)?.host == "m.a.test")
        #expect(AdBlockRules.hidden(entry)?.selector == "#top > div.ad-box")
        #expect(AdBlockRules.hidden("ads.example.com") == nil)
        #expect(AdBlockRules.hiddenEntry(host: "", selector: "div") == nil)
        #expect(AdBlockRules.hiddenEntry(host: "a.test", selector: "") == nil)
        let page = try #require(URL(string: "https://m.a.test/1"))
        #expect(!AdBlockRules.matches(page, custom: [entry]))
        #expect(AdBlockRules.customAddress(from: "a.test##.ad") == nil)

        let made = try rules(AdBlockRules.custom([entry]))
        #expect(made.count == 1)
        #expect((made.first?["trigger"] as? [String: Any])?["if-domain"] as? [String] == ["m.a.test"])
        #expect((made.first?["action"] as? [String: Any])?["selector"] as? String == "#top > div.ad-box")
    }

    @MainActor
    @Test("눌러 지운 광고를 WebKit 이 받아들이고, 되돌리면 사라진다")
    func hiddenRulesCompile() async throws {
        let suite = "AdBlockRulesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let blocker = AdBlocker(defaults: defaults)
        let selector = "body > div.ad-box:nth-of-type(2)"
        let first = await blocker.hide(host: "a.test", selector: selector)
        #expect(first == .added("a.test##" + selector))
        #expect(await blocker.hide(host: "a.test", selector: selector) == .alreadyHidden)
        #expect(await blocker.hide(host: "a.test", selector: "") == .failed)
        #expect(await blocker.hide(host: "a.test", selector: "a[href*=\"//ads.test\"], iframe[src*=\"//ads.test\"]") != .failed)
        // 규칙을 만드는 사이 페이지가 바뀌면 저장하지 않는다.
        let before = blocker.customAddresses
        #expect(await blocker.hide(host: "b.test", selector: selector, isWanted: { false }) == .failed)
        #expect(blocker.customAddresses == before)
        #expect(blocker.ruleLists.count == 1)
        for entry in blocker.customAddresses { await blocker.unblock(entry) }
        #expect(blocker.ruleLists.isEmpty)
    }

    @MainActor
    @Test("직접 넣은 주소는 저장되고, 지우면 규칙도 사라진다")
    func customListIsStored() async throws {
        let suite = "AdBlockRulesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let blocker = AdBlocker(defaults: defaults)
        #expect(await blocker.block("ads.example.com"))
        #expect(await blocker.block("https://ads.example.com/"))
        #expect(await blocker.block("https://cdn.example.net/ad.js"))
        #expect(await blocker.block("com") == false)
        #expect(blocker.ruleLists.count == 1)
        #expect(AdBlocker(defaults: defaults).customAddresses == ["ads.example.com", "cdn.example.net/ad.js"])
        await blocker.unblock("ads.example.com")
        await blocker.unblock("cdn.example.net/ad.js")
        #expect(blocker.ruleLists.isEmpty)
        #expect(AdBlocker(defaults: defaults).customAddresses.isEmpty)
    }

    @MainActor
    @Test("WebKit 이 변환한 규칙을 받아들인다")
    func compiles() async throws {
        let converted = AdBlockRules.convert(Self.sample)
        for (index, json) in ([AdBlockRules.builtIn()] + converted.network + converted.cosmetic).enumerated() {
            let list = await AdBlocker.compile(json, identifier: "test-\(index)")
            #expect(list != nil)
        }
    }

    /// 실제 공개 목록을 받아 확인한다. 바깥 서버에 기대므로 따로 켤 때만 돈다.
    @MainActor
    @Test("실제 목록이 모두 규칙으로 만들어진다", .enabled(if: ProcessInfo.processInfo.environment["AD_LISTS_LIVE"] == "1"))
    func liveLists() async throws {
        for source in AdBlocker.sources {
            let converted = try #require(await AdBlocker.download(source))
            var broken = 0
            let started = Date()
            for (index, json) in (converted.network + converted.cosmetic).enumerated() {
                if await AdBlocker.compile(json, identifier: "live-\(source.id)-\(index)") == nil { broken += 1 }
            }
            print("AD_LISTS \(source.id) network=\(converted.networkCount) cosmetic=\(converted.cosmeticCount) broken=\(broken) seconds=\(Date().timeIntervalSince(started))")
            #expect(broken == 0)
        }
    }
}

@MainActor
@Suite("웹 페이지 스크립트", .serialized)
struct WebReaderScriptTests {

    private final class Loader: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }

    private static func picture(_ color: UIColor, width: CGFloat = 600, height: CGFloat = 800) -> String {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image {
            color.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return image.jpegData(compressionQuality: 0.8)?.base64EncodedString() ?? ""
    }

    @Test("누른 광고와 그 상자만 숨기고, 되돌리면 다시 보인다")
    func picksAndRestoresAd() async throws {
        let world = WKContentWorld.world(name: WebReaderScript.messageName)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let loader = Loader()
        webView.navigationDelegate = loader
        let page = """
        <meta name="viewport" content="width=device-width"><body style="margin:0">
        <div id="comic" style="height:300px">comic</div>
        <div class="ad-box" id="ad12345"><a style="display:block" href="/go"><div style="height:100px"></div></a></div>
        <div class="item" style="height:100px"><a style="display:block" href="https://ads.test/x"><div style="height:100px"></div></a></div>
        <div class="item" style="height:100px"></div>
        """
        await withCheckedContinuation { continuation in
            loader.continuation = continuation
            webView.loadHTMLString(page, baseURL: URL(string: "https://a.test/"))
        }
        func call(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
            try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: world)
        }
        func tap(_ y: Double) async throws -> String? {
            (try await call(AdPickerScript.pick, ["x": 100.0, "y": y]) as? [String: Any])?["selector"] as? String
        }
        func height(_ selector: String) async throws -> Int? {
            try await call("return document.querySelector('\(selector)').offsetHeight") as? Int
        }

        // 이름에 광고라고 적힌 상자
        #expect(try await tap(350) == "body > div.ad-box:nth-of-type(2)")
        #expect(try await height(".ad-box") == 0)
        #expect(try await height("#comic") == 300)
        _ = try await call(AdPickerScript.undo)
        #expect(try await height(".ad-box") == 100)
        // 흔한 이름이지만 광고 사이트로 가는 링크: 상자가 아니라 링크를 저장한다.
        #expect(try await tap(450) == "a[href^=\"https://ads.test/\"]")
        _ = try await call(AdPickerScript.undo)
        // 광고인지 알 수 없는 상자와 만화는 숨기기만 하고 저장하지 않는다.
        #expect(try await tap(550) == "")
        #expect(try await tap(100) == "")
        #expect(try await height("#comic") == 0)
    }

    @Test("큰 그림만 골라 바꾸고, 끄면 원본으로 돌아온다")
    func replacesAndRestores() async throws {
        let world = WKContentWorld.world(name: WebReaderScript.messageName)
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebReaderScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world
        ))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: configuration)
        let loader = Loader()
        webView.navigationDelegate = loader
        let page = """
        <meta name="viewport" content="width=device-width"><body style="margin:0">
        <img id="icon" src="data:image/jpeg;base64,\(Self.picture(.green, width: 100, height: 100))">
        <img id="page" style="width:100%" src="data:image/jpeg;base64,\(Self.picture(.red))">
        """
        await withCheckedContinuation { continuation in
            loader.continuation = continuation
            webView.loadHTMLString(page, baseURL: nil)
        }
        func call(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
            try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: world)
        }
        let source = "return document.getElementById('page').src"
        let original = try await call(source) as? String

        let next = try #require(try await call("return window.__mangaTranslator.next()") as? [String: Any])
        let id = try #require(next["id"] as? String)
        #expect(next["url"] as? String == original)
        #expect(next["page"] as? String == "about:blank")
        #expect(((try await call("return await window.__mangaTranslator.read(id)", ["id": id])) as? String)?.isEmpty == false)

        let shown = try await call(
            "return await window.__mangaTranslator.show(id, data)", ["id": id, "data": Self.picture(.blue)]
        ) as? Bool
        #expect(shown == true)
        #expect(try await call(source) as? String != original)
        // 이미 바꾼 그림과 작은 그림은 다시 고르지 않는다.
        #expect(try await call("return window.__mangaTranslator.next()") as? [String: Any] == nil)

        _ = try await call("window.__mangaTranslator.reset()")
        #expect(try await call(source) as? String == original)
    }
}
