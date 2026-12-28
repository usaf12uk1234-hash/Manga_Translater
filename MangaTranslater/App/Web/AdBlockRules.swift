//
//  AdBlockRules.swift
//  MangaTranslater
//
//  추가(2026-12): 공개 광고 차단 목록(Adblock Plus 문법)을 WebKit 콘텐츠 규칙 JSON 으로 바꾼다.
//
//  확실히 옮길 수 있는 규칙만 쓴다. `||도메인` 으로 시작하는 주소 규칙과 표준 CSS 선택자만 받고,
//  뜻을 모르는 옵션이 하나라도 있으면 그 줄은 버린다. 잘못 옮기면 만화 그림까지 막힐 수 있기 때문이다.
//

import Foundation

enum AdBlockRules {

    struct Converted: Sendable {
        /// 주소 차단. 묶음마다 예외 규칙이 뒤에 붙어 있다(예외는 같은 목록 안에서만 통한다).
        var network: [String] = []
        /// 화면 요소 숨김.
        var cosmetic: [String] = []
        var networkCount = 0
        var cosmeticCount = 0
    }

    /// 한 목록에 넣을 규칙 수. WebKit 상한보다 훨씬 작게 잡아, 한 묶음이 잘못돼도 나머지는 살린다.
    static let chunkSize = 20_000

    /// 목록을 내려받지 못했을 때도 쓰는 기본 차단 도메인.
    static let builtInHosts = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "amazon-adsystem.com",
        "adnxs.com", "criteo.com", "criteo.net", "pubmatic.com", "rubiconproject.com", "openx.net",
        "taboola.com", "outbrain.com", "mgid.com", "exoclick.com", "exosrv.com", "juicyads.com",
        "trafficjunky.net", "popads.net", "popcash.net", "propellerads.com", "adsterra.com",
        "hilltopads.net", "clickadu.com", "onclickads.net", "nend.net", "i-mobile.co.jp",
        "microad.jp", "microad.net", "ad-stir.com", "realclick.co.kr", "adop.cc", "dable.io",
    ]

    static func builtIn() -> String {
        json(builtInHosts.map { host in
            [
                "trigger": ["url-filter": hostPrefix + escape(host) + "[/:]", "load-type": ["third-party"]],
                "action": ["type": "block"],
            ]
        })
    }

    // MARK: - 직접 넣은 주소

    /// 사용자가 적은 글을 `도메인` 또는 `도메인/경로` 로 다듬는다. 쓸 수 없으면 nil.
    /// 주소 전체를 붙여 넣어도 되고, `||도메인^` 처럼 차단 목록 문법으로 적어도 된다.
    static func customAddress(from input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("||") { text.removeFirst(2) }
        if text.hasSuffix("^") { text.removeLast() }
        // 숨김 규칙을 붙여 넣은 경우. `##` 뒤를 버리면 그 사이트 전체가 막힌다.
        guard !text.contains("##") else { return nil }
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let hasScheme = text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
        guard let url = URL(string: hasScheme ? text : "https://" + text)?.standardized, WebAddress.isWeb(url),
              let fullHost = url.host(percentEncoded: true)?.lowercased(),
              case let host = fullHost.hasSuffix(".") ? String(fullHost.dropLast()) : fullHost,
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty }),
              // "com" 이나 "co.kr" 을 막으면 상관없는 사이트까지 모두 막힌다.
              host.contains("."), !WebAddress.isPublicSuffix(host),
              host.utf8.allSatisfy({
                  (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D || $0 == 0x2E
              }) else { return nil }
        var path = url.path(percentEncoded: true)
        while path.hasSuffix("/") { path.removeLast() }
        return host + path
    }

    /// 직접 넣은 주소의 규칙. 화면 전체 이동은 여기서 막지 않는다(빈 화면만 남으므로 앱이 물어본다).
    static func custom(_ addresses: [String]) -> String {
        let hides = addresses.compactMap(hidden).map { entry -> [String: Any] in
            [
                "trigger": ["url-filter": ".*", "if-domain": [entry.host]] as [String: Any],
                "action": ["type": "css-display-none", "selector": entry.selector],
            ]
        }
        let blocks = addresses.filter { hidden($0) == nil }.flatMap(customFilters).flatMap { filter -> [[String: Any]] in
            let action = ["type": "block"]
            return [
                [
                    "trigger": [
                        "url-filter": filter,
                        "resource-type": [
                            "script", "image", "style-sheet", "font", "media", "fetch", "websocket", "ping", "other",
                        ],
                    ] as [String: Any],
                    "action": action,
                ],
                [
                    "trigger": [
                        "url-filter": filter,
                        "resource-type": ["document"],
                        "load-context": ["child-frame"],
                    ] as [String: Any],
                    "action": action,
                ],
            ]
        }
        return json(blocks + hides)
    }

    /// 화면에서 눌러 지운 광고를 `호스트##선택자` 로. 직접 막은 주소와 같은 목록에 넣는다.
    static func hiddenEntry(host: String, selector: String) -> String? {
        guard !selector.isEmpty, selector.count <= 1000, let address = customAddress(from: host),
              address == host.lowercased() else { return nil }
        return address + "##" + selector
    }

    static func hidden(_ entry: String) -> (host: String, selector: String)? {
        guard let mark = entry.range(of: "##") else { return nil }
        return (String(entry[..<mark.lowerBound]), String(entry[mark.upperBound...]))
    }

    static func matches(_ url: URL, custom addresses: [String]) -> Bool {
        !matching(url, custom: addresses).isEmpty
    }

    /// 이 주소를 막는 항목들.
    static func matching(_ url: URL, custom addresses: [String]) -> Set<String> {
        guard var host = url.host(percentEncoded: true)?.lowercased() else { return [] }
        // "a.com." 은 "a.com" 과 같은 곳이다.
        if host.hasSuffix(".") { host.removeLast() }
        let path = url.path(percentEncoded: true).lowercased()
        return Set(addresses.filter { address in
            let slash = address.firstIndex(of: "/") ?? address.endIndex
            let blockedHost = address[..<slash]
            let blockedPath = address[slash...].lowercased()
            guard host == blockedHost || host.hasSuffix("." + blockedHost) else { return false }
            return blockedPath.isEmpty || path == blockedPath || path.hasPrefix(blockedPath + "/")
        })
    }

    /// 막은 주소라서 물어봐야 하는지. `known`(사용자가 스스로 연 주소, 지금 보는 주소)을 막는 항목이
    /// 이 주소를 막는 항목을 모두 포함하면 이미 허락한 것으로 본다.
    static func needsApproval(_ url: URL, custom addresses: [String], known: [URL?]) -> Bool {
        let rules = matching(url, custom: addresses)
        guard !rules.isEmpty else { return false }
        return !known.contains { known in
            guard let known else { return false }
            return rules.isSubset(of: matching(known, custom: addresses))
        }
    }

    /// `matches` 와 같은 뜻의 WebKit 정규식. WebKit 은 "또는"(|)을 받지 않아 경로는 둘로 나눈다.
    private static func customFilters(_ address: String) -> [String] {
        // 하위 도메인이나 "아이디@" 가 앞에 붙은 경우까지.
        let start = "^[^:]+://([^/]*[.@])?"
        // 도메인 끝의 점과 포트는 있어도 없어도 맞는다.
        let port = "\\.?(:[0-9]+)?"
        guard let slash = address.firstIndex(of: "/") else { return [start + escape(address) + port + "/"] }
        let exact = start + escape(String(address[..<slash])) + port + escape(String(address[slash...]))
        return [exact + "$", exact + "[/?#]"]
    }

    static func convert(_ text: String) -> Converted {
        var blocks: [[String: Any]] = []
        var exceptions: [[String: Any]] = []
        var hides: [(selector: String, include: [String], exclude: [String])] = []
        var hideExceptions: [String: Set<String>] = [:]
        var neverHide: Set<String> = []

        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.count > 3, !line.hasPrefix("!"), !line.hasPrefix("[") else { return }
            if let hide = parseHide(line) {
                if hide.isException {
                    if hide.include.isEmpty {
                        neverHide.insert(hide.selector)
                    } else {
                        hideExceptions[hide.selector, default: []].formUnion(hide.include)
                    }
                } else {
                    hides.append((hide.selector, hide.include, hide.exclude))
                }
            } else if line.hasPrefix("@@||") {
                exceptions += networkRules(String(line.dropFirst(2)), action: "ignore-previous-rules")
            } else if line.hasPrefix("||") {
                blocks += networkRules(line, action: "block")
            }
        }

        let hideRules: [[String: Any]] = hides.compactMap { hide in
            guard !neverHide.contains(hide.selector) else { return nil }
            let allowed = hideExceptions[hide.selector] ?? []
            var trigger: [String: Any] = ["url-filter": ".*"]
            if hide.include.isEmpty {
                let exclude = Set(hide.exclude).union(allowed)
                if !exclude.isEmpty { trigger["unless-domain"] = exclude.sorted().map { "*" + $0 } }
            } else {
                // WebKit 은 포함과 제외를 함께 받지 않는다.
                guard hide.exclude.isEmpty else { return nil }
                let include = hide.include.filter { !allowed.contains($0) }
                guard !include.isEmpty else { return nil }
                trigger["if-domain"] = include.map { "*" + $0 }
            }
            return ["trigger": trigger, "action": ["type": "css-display-none", "selector": hide.selector]]
        }

        return Converted(
            network: chunks(blocks).map { json($0 + exceptions) },
            cosmetic: chunks(hideRules).map(json),
            networkCount: blocks.count,
            cosmeticCount: hideRules.count
        )
    }

    // MARK: - 주소 규칙

    /// 주소의 호스트가 여기부터 시작하거나 그 하위 도메인인 경우.
    private static let hostPrefix = "^[^:]+:(//)?([^/]+\\.)?"

    static func networkRules(_ rule: String, action: String) -> [[String: Any]] {
        var body = String(rule.dropFirst(2))
        var options: [String] = []
        if let mark = body.lastIndex(of: "$") {
            options = body[body.index(after: mark)...].split(separator: ",").map { $0.lowercased() }
            guard !options.isEmpty else { return [] }
            body = String(body[..<mark])
        }
        guard let filter = urlFilter(body) else { return [] }

        var trigger: [String: Any] = ["url-filter": filter]
        var types: [String] = []
        var coversFrames = false
        for option in options {
            switch option {
            case "third-party", "3p": trigger["load-type"] = ["third-party"]
            case "~third-party", "1p", "first-party": trigger["load-type"] = ["first-party"]
            case "script": types.append("script")
            case "image": types.append("image")
            case "stylesheet", "css": types.append("style-sheet")
            case "font": types.append("font")
            case "media": types.append("media")
            case "xmlhttprequest", "xhr": types.append("fetch")
            case "websocket": types.append("websocket")
            case "ping": types.append("ping")
            case "other": types.append("other")
            case "subdocument", "frame": coversFrames = true
            case "important": break
            // 새 창은 화면 쪽에서 따로 막는다. 다른 종류와 함께 적힌 경우에만 무시해도 뜻이 같다.
            case "popup": if options.count == 1 { return [] }
            default:
                guard option.hasPrefix("domain=") || option.hasPrefix("from="),
                      let domains = domainCondition(option) else { return [] }
                trigger[domains.key] = domains.values
            }
        }
        // "popup,third-party" 처럼 새 창만 가리키는 규칙을 모든 요청 차단으로 넓히지 않는다.
        if options.contains("popup"), types.isEmpty, !coversFrames { return [] }

        var rules: [[String: Any]] = []
        if !types.isEmpty || !coversFrames {
            var typed = trigger
            if !types.isEmpty { typed["resource-type"] = types }
            rules.append(["trigger": typed, "action": ["type": action]])
        }
        if coversFrames {
            var framed = trigger
            framed["resource-type"] = ["document"]
            framed["load-context"] = ["child-frame"]
            rules.append(["trigger": framed, "action": ["type": action]])
        }
        return rules
    }

    /// `||` 뒤의 문자열을 WebKit 정규식으로. 옮길 수 없으면 nil.
    static func urlFilter(_ body: String) -> String? {
        var body = body
        while body.hasSuffix("*") { body.removeLast() }
        guard body.count >= 4, body.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }),
              let first = body.first, first.isLetter || first.isNumber,
              body.filter({ $0 == "*" }).count <= 1 else { return nil }
        var result = hostPrefix
        var insideHost = true
        let characters = Array(body.lowercased())
        for (index, character) in characters.enumerated() {
            switch character {
            case "^":
                result += insideHost ? "[/:]" : "[^a-zA-Z0-9_.%-]"
                insideHost = false
            case "*":
                result += ".*"
                insideHost = false
            case "|":
                guard index == characters.count - 1 else { return nil }
                result += "$"
            default:
                if character == "/" || character == "?" || character == ":" { insideHost = false }
                result += escape(String(character))
            }
        }
        return result
    }

    private static func domainCondition(_ option: String) -> (key: String, values: [String])? {
        guard let equals = option.firstIndex(of: "=") else { return nil }
        let names = option[option.index(after: equals)...].split(separator: "|").map(String.init)
        let split = splitDomains(names)
        switch (split.include.isEmpty, split.exclude.isEmpty) {
        case (false, true): return ("if-domain", split.include.map { "*" + $0 })
        case (true, false) where !split.dropped: return ("unless-domain", split.exclude.map { "*" + $0 })
        default: return nil
        }
    }

    // MARK: - 숨김 규칙

    /// 표준 CSS 가 아닌 차단기 전용 문법. 하나라도 있으면 쓰지 않는다.
    private static let extendedSyntax = [
        ":-abp-", ":has-text(", ":contains(", ":matches-", ":upward(", ":xpath(", ":style(", ":remove",
        ":nth-ancestor(", ":min-text-length(", ":watch-attr", ":others(", ":if(", ":if-not(",
        ":spath(", ":shadow(", "[-ext-", "{", "+js(", "script:inject(",
    ]

    static func parseHide(
        _ line: String
    ) -> (selector: String, include: [String], exclude: [String], isException: Bool)? {
        let isException: Bool
        let mark: Range<String.Index>
        if let found = line.range(of: "#@#") {
            mark = found
            isException = true
        } else if let found = line.range(of: "##") {
            mark = found
            isException = false
        } else {
            return nil
        }
        let head = line[..<mark.lowerBound]
        // 주소 규칙 안의 "##" 를 숨김 규칙으로 잘못 읽지 않는다.
        guard !head.contains("/"), !head.contains("|"), !head.contains("$") else { return nil }
        let selector = line[mark.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !selector.isEmpty, !selector.hasPrefix("^"),
              !extendedSyntax.contains(where: { selector.contains($0) }) else { return nil }
        let split = splitDomains(head.split(separator: ",").map { $0.lowercased() })
        // 옮길 수 없는 도메인만 있던 규칙이 모든 사이트에 적용되면 안 된다.
        if split.dropped, split.include.isEmpty { return nil }
        return (selector, split.include, split.exclude, isException)
    }

    // MARK: - 공통

    private static func splitDomains(
        _ names: [String]
    ) -> (include: [String], exclude: [String], dropped: Bool) {
        var include: [String] = []
        var exclude: [String] = []
        var dropped = false
        for name in names {
            let isExcluded = name.hasPrefix("~")
            let domain = isExcluded ? String(name.dropFirst()) : name
            let isPlain = !domain.isEmpty && !domain.hasPrefix(".") && !domain.hasSuffix(".") && domain.utf8.allSatisfy {
                (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D || $0 == 0x2E
            }
            guard isPlain else { dropped = true; continue }
            if isExcluded { exclude.append(domain) } else { include.append(domain) }
        }
        return (include, exclude, dropped)
    }

    private static func escape(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\.+?()[]{}|^$*".contains(character) { result += "\\" }
            result.append(character)
        }
        return result
    }

    private static func chunks(_ rules: [[String: Any]]) -> [[[String: Any]]] {
        stride(from: 0, to: rules.count, by: chunkSize).map {
            Array(rules[$0..<min($0 + chunkSize, rules.count)])
        }
    }

    private static func json(_ rules: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: rules) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}
