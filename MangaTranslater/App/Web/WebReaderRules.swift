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
        let secondLevel: Set<Substring> = ["co", "com", "ne", "or", "go", "ac", "net", "org", "gov", "edu", "re", "pe"]
        let keep = parts[parts.count - 1].count == 2 && secondLevel.contains(parts[parts.count - 2]) ? 3 : 2
        return parts.suffix(keep).joined(separator: ".")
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
    static func page(
        from current: URL?,
        to target: URL,
        isScripted: Bool,
        isFollowingRequest: Bool,
        blocksAds: Bool
    ) -> Decision {
        if target.scheme?.lowercased() == "about" { return .allow }
        // 앱스토어 등 다른 앱을 여는 주소는 웹 화면에서 처리할 수 없으므로 항상 묻는다.
        guard WebAddress.isWeb(target) else { return .ask }
        guard blocksAds, isScripted, !isFollowingRequest, let site = WebAddress.site(of: current) else { return .allow }
        return site == WebAddress.site(of: target) ? .allow : .ask
    }

    static func staysOnPage(from current: URL?, to target: URL) -> Bool {
        guard target.fragment != nil, let current else { return false }
        return current.absoluteString.prefix { $0 != "#" } == target.absoluteString.prefix { $0 != "#" }
    }

    /// 새 창을 열려고 할 때. 허락하면 지금 화면에서 연다.
    static func newWindow(from current: URL?, to target: URL, blocksAds: Bool) -> Decision {
        guard WebAddress.isWeb(target) else { return .ask }
        guard blocksAds else { return .allow }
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
