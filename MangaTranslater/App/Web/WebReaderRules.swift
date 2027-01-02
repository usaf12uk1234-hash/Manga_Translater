//
//  WebReaderRules.swift
//  MangaTranslater
//
//  추가(2026-12): 웹 브라우저의 판단 규칙. 화면 없이 시험할 수 있도록 따로 둔다.
//

import Foundation
import CoreGraphics

enum WebAddress {

    /// 주소창 글을 주소로. 주소처럼 보이지 않으면 검색한다.
    static func url(from input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if isWeb(URL(string: text)), let url = URL(string: text), url.host?.isEmpty == false { return url }
        let looksLikeHost = !text.contains(where: \.isWhitespace) && !text.contains("://")
            && text.prefix(while: { $0 != "/" && $0 != "?" && $0 != ":" }).split(separator: ".").count >= 2
        if looksLikeHost, let url = URL(string: "https://" + text), url.host?.isEmpty == false { return url }
        var search = URLComponents(string: "https://www.google.com/search")
        search?.queryItems = [URLQueryItem(name: "q", value: text)]
        return search?.url
    }

    static func isWeb(_ url: URL?) -> Bool {
        ["http", "https"].contains(url?.scheme?.lowercased() ?? "")
    }

    /// 같은 사이트인지 볼 때 쓰는 이름(a.b.example.co.kr → example.co.kr).
    static func site(of url: URL?) -> String? {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return nil }
        let parts = host.split(separator: ".")
        guard parts.count > 2, !parts.allSatisfy({ Int($0) != nil }) else { return host }
        let keep = isPublicSuffix(parts.suffix(2).joined(separator: ".")) ? 3 : 2
        return parts.suffix(keep).joined(separator: ".")
    }

    /// "co.kr" 처럼 여러 사이트가 함께 쓰는 끝부분인지.
    static func isPublicSuffix(_ host: String) -> Bool {
        let secondLevel: Set<Substring> = ["co", "com", "ne", "or", "go", "ac", "net", "org", "gov", "edu", "re", "pe"]
        let parts = host.split(separator: ".")
        return parts.count == 2 && parts[1].count == 2 && secondLevel.contains(parts[0])
    }

    /// 브라우저 기본값(strict-origin-when-cross-origin)과 같은 Referer.
    static func referer(page: URL?, target: URL) -> String? {
        guard let page, isWeb(page), var parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
        if page.scheme?.lowercased() == "https", target.scheme?.lowercased() != "https" { return nil }
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        let sameOrigin = page.scheme == target.scheme && page.host == target.host && page.port == target.port
        if !sameOrigin {
            parts.path = "/"
            parts.query = nil
        }
        return parts.string
    }

    /// 그림을 받을 때 붙일 쿠키.
    ///
    /// 번역한 그림은 페이지가 읽을 수 있으므로, 보던 페이지와 그림 주소 **양쪽에** 해당하는 쿠키만 보낸다.
    /// 다른 사이트의 로그인 쿠키로 받은 그림이 페이지에 넘어가면 안 된다.
    static func cookieHeader(_ cookies: [HTTPCookie], page: URL?, target: URL, now: Date = Date()) -> String? {
        guard let page, isWeb(page), isWeb(target),
              let pageHost = page.host?.lowercased(), let host = target.host?.lowercased() else { return nil }
        let isSecure = page.scheme?.lowercased() == "https" && target.scheme?.lowercased() == "https"
        let path = target.path.isEmpty ? "/" : target.path
        let usable = cookies.filter { cookie in
            if cookie.isSecure, !isSecure { return false }
            if let expires = cookie.expiresDate, expires <= now { return false }
            let base = cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/"
            guard path == cookie.path || path.hasPrefix(base) else { return false }
            return covers(cookie.domain, pageHost) && covers(cookie.domain, host)
        }
        guard !usable.isEmpty else { return nil }
        return HTTPCookie.requestHeaderFields(with: usable)["Cookie"]
    }

    /// 점으로 시작하는 쿠키 도메인은 하위 도메인까지, 아니면 그 호스트에만 해당한다.
    private static func covers(_ cookieDomain: String, _ host: String) -> Bool {
        let domain = cookieDomain.lowercased()
        guard domain.hasPrefix(".") else { return domain == host }
        return host == domain.dropFirst() || host.hasSuffix(domain)
    }

    /// 앱이 페이지 대신 받아도 되는 그림 주소인지. 인터넷 페이지가 집 안 기기(공유기 등)의 그림을 읽지 못하게 한다.
    /// 주소에 적힌 이름만 본다. 보통 도메인이 집 안 IP 를 가리키게 해 둔 경우까지는 걸러내지 못한다.
    static func canFetchImage(page: URL?, target: URL) -> Bool {
        guard isWeb(target), let host = target.host?.lowercased(), !host.isEmpty else { return false }
        return !isLocal(host) || host == page?.host?.lowercased()
    }

    private static func isLocal(_ rawHost: String) -> Bool {
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        // IPv6 숫자 주소로 만화 그림을 주는 사이트는 사실상 없으므로 모두 막는다.
        if host.contains(":") { return true }
        // 점이 없는 이름과 숫자(10진수·16진수로 적은 IP 포함)도 집 안 주소로 본다.
        guard host.contains(".") else { return true }
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard numbers.count == 4, let a = numbers[0], let b = numbers[1], numbers[2] != nil, numbers[3] != nil else {
            // "127.1", "0x7f.0.0.1" 처럼 줄여 쓴 IP. 정상 도메인의 마지막 부분은 숫자로 시작하지 않는다.
            return host.split(separator: ".").last?.first?.isNumber ?? true
        }
        // 0 으로 시작하는 칸은 8진수로 읽힐 수 있어 뜻이 분명하지 않다.
        if host.split(separator: ".").contains(where: { $0.count > 1 && $0.hasPrefix("0") }) { return true }
        return a == 0 || a == 10 || a == 127 || (a == 169 && b == 254) || (a == 192 && b == 168)
            || (a == 172 && (16...31).contains(b)) || (a == 100 && (64...127).contains(b))
    }

    /// 같은 작품을 이어 보는 중으로 볼 수 있는지. 앞 대사를 참고로 넘길 때 쓴다.
    /// 주소만으로는 확실하지 않으므로, 같은 페이지이거나 같은 폴더 안일 때만 그렇다고 본다.
    static func isSameSeries(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b, let site = origin(of: a), site == origin(of: b) else { return false }
        if a.path == b.path { return a.query == b.query }
        let folder = a.deletingLastPathComponent().path
        return folder != "/" && folder == b.deletingLastPathComponent().path
    }

    /// 그림을 나눠 보관할 때 쓰는 페이지의 출처. 알 수 없으면 nil(보관하지 않는다).
    static func origin(of page: URL?) -> String? {
        guard let page, isWeb(page), let scheme = page.scheme?.lowercased(),
              let host = page.host?.lowercased(), !host.isEmpty else { return nil }
        return "\(scheme)://\(host):\(page.port ?? (scheme == "https" ? 443 : 80))"
    }

    /// 다음에 이어 볼 주소로 저장할 글. 로그인 정보로 보이는 값이 있으면 `?` 뒤를 통째로 뺀다.
    static func storable(_ url: URL) -> String? {
        guard isWeb(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        let words = [
            "token", "oauth", "session", "passw", "secret", "signature", "apikey", "accesskey", "credential", "assertion",
        ]
        let names: Set<String> = [
            "authorization", "key", "code", "sid", "sig", "pwd", "ticket", "jwt", "otp", "state", "sso",
            "refresh",
        ]
        let authorNames: Set<String> = ["author", "authors", "authorid", "authorname", "searchauthor"]
        let isPrivate = (parts.queryItems ?? []).contains { item in
            let name = item.name.lowercased().filter { $0.isLetter || $0.isNumber }
            // 값 안에 다른 주소가 통째로 들어 있으면 그 안의 로그인 정보까지는 알 수 없다.
            // auth_code, client_auth, authorization_code 등은 빼되 작가(author)는 남긴다.
            if name.contains("auth"), !authorNames.contains(name) { return true }
            let holdsAddress = item.value.map { $0.contains("://") || $0.contains("?") || $0.contains("#") } ?? false
            return names.contains(name) || words.contains { name.contains($0) } || holdsAddress
        }
        if isPrivate { parts.query = nil }
        return parts.string
    }
}

/// 그림을 받는 도중 다른 주소로 넘어갈 때마다 쿠키와 Referer 를 새 주소에 맞게 다시 정한다.
final class ImageRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    private let page: URL?
    private let cookies: [HTTPCookie]
    /// 사용자가 직접 막은 주소. 앱이 대신 받는 그림에는 웹 화면의 차단 규칙이 통하지 않는다.
    private let blocked: [String]

    init(page: URL?, cookies: [HTTPCookie], blocked: [String]) {
        self.page = page
        self.cookies = cookies
        self.blocked = blocked
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(Self.prepared(request, page: page, cookies: cookies, blocked: blocked))
    }

    /// 받으면 안 되는 주소면 nil.
    static func prepared(
        _ request: URLRequest, page: URL?, cookies: [HTTPCookie], blocked: [String] = []
    ) -> URLRequest? {
        guard let url = request.url, WebAddress.canFetchImage(page: page, target: url),
              !AdBlockRules.matches(url, custom: blocked) else { return nil }
        var request = request
        request.setValue(WebAddress.cookieHeader(cookies, page: page, target: url), forHTTPHeaderField: "Cookie")
        request.setValue(WebAddress.referer(page: page, target: url), forHTTPHeaderField: "Referer")
        return request
    }
}

enum WebNavigationRule {

    enum Decision: Equatable {
        case allow
        /// 막고, 사용자가 원하면 갈 수 있게 알린다.
        case ask
    }

    /// 지금 보던 화면이 다른 곳으로 옮겨 갈 때.
    /// - Parameters:
    ///   - isScripted: 사용자가 누른 링크·양식·뒤로 가기가 아니라 페이지가 스스로 옮기는 경우.
    ///   - isFollowingRequest: 이미 허락한 이동의 중간 단계(서버가 다른 주소로 넘기는 경우).
    ///   - isBlockedByHand: 사용자가 직접 넣은 차단 주소인 경우. 누른 링크나
    ///     서버가 넘기는 중이라도 묻는다. 사용자가 직접 연 경우는 부르는 쪽에서 뺀다.
    static func page(
        from current: URL?,
        to target: URL,
        isScripted: Bool,
        isFollowingRequest: Bool,
        blocksAds: Bool,
        isBlockedByHand: Bool = false
    ) -> Decision {
        if target.scheme?.lowercased() == "about" { return .allow }
        // 앱스토어 등 다른 앱을 여는 주소는 웹 화면에서 처리할 수 없으므로 항상 묻는다.
        guard WebAddress.isWeb(target) else { return .ask }
        if blocksAds, isBlockedByHand { return .ask }
        guard blocksAds, isScripted, !isFollowingRequest, let site = WebAddress.site(of: current) else { return .allow }
        return site == WebAddress.site(of: target) ? .allow : .ask
    }

    static func staysOnPage(from current: URL?, to target: URL) -> Bool {
        guard target.fragment != nil, let current else { return false }
        return current.absoluteString.prefix { $0 != "#" } == target.absoluteString.prefix { $0 != "#" }
    }

    /// 새 창을 열려고 할 때. 허락하면 지금 화면에서 연다.
    static func newWindow(
        from current: URL?, to target: URL, blocksAds: Bool, isBlockedByHand: Bool = false
    ) -> Decision {
        guard WebAddress.isWeb(target) else { return .ask }
        guard blocksAds else { return .allow }
        if isBlockedByHand { return .ask }
        return WebAddress.site(of: current) == WebAddress.site(of: target) ? .allow : .ask
    }
}

/// 세로로 아주 긴 그림(웹툰)을 여백에서 나눈다. 통째로 읽으면 글자가 작아져 찾지 못한다.
enum LongImageSlicer {

    /// 한 장으로 다룰 수 있는 최대 비율(높이 ÷ 폭).
    static let maximumRatio = 2.2

    /// - Parameter rowSpread: 줄마다 가장 밝은 점과 어두운 점의 차이. 작을수록 여백이다.
    static func ranges(rowSpread: [Int], width: Int) -> [Range<Int>] {
        let height = rowSpread.count
        guard width > 0, height > 0 else { return [] }
        let limit = Int(Double(width) * maximumRatio)
        var result: [Range<Int>] = []
        var start = 0
        while height - start > limit {
            let ideal = start + width * 8 / 5
            let window = (start + width)..<(start + width * 2)
            let cut = window.min { a, b in
                (rowSpread[a], abs(a - ideal)) < (rowSpread[b], abs(b - ideal))
            } ?? ideal
            result.append(start..<cut)
            start = cut
        }
        result.append(start..<height)
        return result
    }

    static func ranges(of image: CGImage) -> [Range<Int>] {
        let width = image.width, height = image.height
        guard Double(height) > Double(width) * maximumRatio else { return [0..<height] }
        let columns = 64
        var pixels = [UInt8](repeating: 255, count: columns * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: columns, height: height,
                bitsPerComponent: 8, bytesPerRow: columns,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: height))
            return true
        }
        guard drawn else { return [0..<height] }
        let spread = (0..<height).map { row -> Int in
            let line = pixels[(row * columns)..<((row + 1) * columns)]
            return Int(line.max() ?? 0) - Int(line.min() ?? 0)
        }
        return ranges(rowSpread: spread, width: width)
    }
}
