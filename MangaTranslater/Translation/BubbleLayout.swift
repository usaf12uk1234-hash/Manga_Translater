//
//  BubbleLayout.swift
//  MangaTranslater
//
//  추가(2026-12, 원본 aca5576 이후): 번역문을 말풍선 안에 가로로 배치하기 위한 계산.
//  그리기는 MangaTypesetter 가 한다.
//

import Foundation
import CoreGraphics

/// 쪽 전체의 밝기 값(좌표 원점은 CGContext 와 같은 왼쪽 아래).
struct GrayPage {
    let width: Int
    let height: Int
    private var pixels: [UInt8]

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var buffer = [UInt8](repeating: 255, count: width * height)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        self.pixels = buffer
    }

    func value(x: Int, y: Int) -> Int {
        // 메모리의 첫 줄은 그림의 맨 위
        Int(pixels[(height - 1 - y) * width + x])
    }

    mutating func set(_ value: Int, x: Int, y: Int) {
        pixels[(height - 1 - y) * width + x] = UInt8(min(255, max(0, value)))
    }
}

enum BubbleLayout {

    struct Fit: Equatable {
        var fontSize: CGFloat
        var lines: [String]
        /// 실제로 글자를 놓을 영역(픽셀).
        var rect: CGRect
    }

    static let minimumFontSize: CGFloat = 8

    /// 글자가 가장 크게 들어가는 영역과 줄바꿈을 고른다.
    ///
    /// 말풍선은 둥글어서 원문 높이를 다 쓰면 테두리에 걸려 폭을 넓힐 수 없다.
    /// 그래서 높이를 몇 단계로 줄여 보며 비교한다.
    /// - Parameters:
    ///   - neighbors: 다른 번역문이 들어갈 상자. 이쪽으로는 가운데까지만 넓힌다
    ///   - background: 말풍선 바탕 밝기(0~255)
    ///   - unitWidth: 글꼴 크기 1 일 때의 글자 폭
    ///   - lineHeight: 글꼴 크기 1 일 때의 줄 높이
    static func bestFit(
        text: String,
        box: CGRect,
        page: GrayPage?,
        neighbors: [CGRect] = [],
        background: Int,
        maxFontSize: CGFloat,
        lineHeight: CGFloat,
        unitWidth: (String) -> CGFloat
    ) -> Fit {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let pieces = characterPieces(of: words)
        let wordWidths = words.map(unitWidth)
        let pieceWidths = pieces.map { unitWidth($0.text) }
        let space = unitWidth(" ")

        var best: (score: CGFloat, fit: Fit)?
        for fraction in [1.0, 0.85, 0.7, 0.55] as [CGFloat] {
            let start = box.insetBy(dx: 0, dy: box.height * (1 - fraction) / 2)
            let rect = widened(
                start, page: page, neighbors: neighbors, background: background,
                targetWidth: max(box.width, box.height * 1.1)
            )
            let area = CGSize(width: rect.width * 0.92, height: rect.height)
            if let (size, lines) = fit(
                tokens: words, widths: wordWidths, spacesBefore: words.map { _ in true },
                space: space, area: area, maxFontSize: maxFontSize, lineHeight: lineHeight, allowsOverflow: false
            ), size > (best?.score ?? 0) {
                best = (size, Fit(fontSize: size, lines: lines, rect: rect))
            }
            // 낱말 중간에서 끊는 배치는 글자가 확실히 더 커질 때만 쓴다.
            if let (size, lines) = fit(
                tokens: pieces.map(\.text), widths: pieceWidths, spacesBefore: pieces.map(\.startsWord),
                space: space, area: area, maxFontSize: maxFontSize, lineHeight: lineHeight, allowsOverflow: false
            ), size * 0.7 > (best?.score ?? 0) {
                best = (size * 0.7, Fit(fontSize: size, lines: lines, rect: rect))
            }
        }
        if let best { return best.fit }

        // 어떤 크기로도 안 들어가면 가장 작은 글자로 전부 보여 준다(대사를 빠뜨리지 않기 위함).
        let lines = wrap(
            tokens: pieces.map(\.text), widths: pieceWidths, spacesBefore: pieces.map(\.startsWord),
            space: space, maxWidth: box.width / minimumFontSize, allowsOverflow: true
        ) ?? [text]
        return Fit(fontSize: minimumFontSize, lines: lines, rect: box)
    }

    /// 바탕색이 이어지는 동안 좌우로 넓힌다. 테두리·그림·다른 글자를 만나면 멈춘다.
    static func widened(
        _ rect: CGRect, page: GrayPage?, neighbors: [CGRect] = [], background: Int, targetWidth: CGFloat
    ) -> CGRect {
        guard let page else { return rect }
        var left = max(0, Int(rect.minX.rounded(.down)))
        var right = min(page.width, Int(rect.maxX.rounded(.up)))
        let bottom = max(0, Int(rect.minY.rounded(.down)))
        let top = min(page.height, Int(rect.maxY.rounded(.up)))
        guard left < right, bottom < top else { return rect }

        let allowed = Int(Double(top - bottom) * 0.015)
        func isClear(_ x: Int) -> Bool {
            guard x >= 2, x < page.width - 2 else { return false }
            var different = 0
            for y in bottom..<top where abs(page.value(x: x, y: y) - background) > 40 {
                different += 1
                if different > allowed { return false }
            }
            return true
        }

        // 붙은 말풍선은 사이에 테두리가 없어 밝기만으로는 이웃 글자 자리까지 넓어진다.
        var leftLimit = 0
        var rightLimit = page.width
        for other in neighbors where other.minY < rect.maxY && other.maxY > rect.minY {
            if other.midX > rect.midX {
                rightLimit = min(rightLimit, Int((rect.maxX + other.minX) / 2) - 1)
            } else {
                leftLimit = max(leftLimit, Int((rect.minX + other.maxX) / 2) + 2)
            }
        }

        var growsLeft = true
        var growsRight = true
        while growsLeft || growsRight, CGFloat(right - left) < targetWidth {
            if growsLeft {
                growsLeft = left > leftLimit && isClear(left - 1)
                if growsLeft { left -= 1 }
            }
            if growsRight {
                growsRight = right < rightLimit && isClear(right)
                if growsRight { right += 1 }
            }
        }
        return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }

    /// 서로 걸친 상자를 덜 걸친 방향으로 갈라 번역문이 겹치지 않게 한다.
    /// 한쪽이 다른 쪽에 거의 들어가 있으면 가르지 않는다(글자를 놓을 자리가 없어진다).
    static func separated(_ boxes: [CGRect]) -> [CGRect] {
        var result = boxes
        for a in result.indices {
            for b in result.indices where b > a {
                let overlap = result[a].intersection(result[b])
                guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
                let widthShare = overlap.width / min(result[a].width, result[b].width)
                let heightShare = overlap.height / min(result[a].height, result[b].height)
                guard min(widthShare, heightShare) < 0.8 else { continue }
                if widthShare <= heightShare {
                    let (left, right) = result[a].midX <= result[b].midX ? (a, b) : (b, a)
                    result[left].size.width = overlap.midX - result[left].minX
                    let end = result[right].maxX
                    result[right].origin.x = overlap.midX
                    result[right].size.width = end - overlap.midX
                } else {
                    let (low, high) = result[a].midY <= result[b].midY ? (a, b) : (b, a)
                    result[low].size.height = overlap.midY - result[low].minY
                    let end = result[high].maxY
                    result[high].origin.y = overlap.midY
                    result[high].size.height = end - overlap.midY
                }
            }
        }
        return result
    }

    // MARK: - 줄바꿈

    private static func fit(
        tokens: [String], widths: [CGFloat], spacesBefore: [Bool], space: CGFloat,
        area: CGSize, maxFontSize: CGFloat, lineHeight: CGFloat, allowsOverflow: Bool
    ) -> (CGFloat, [String])? {
        var size = max(minimumFontSize, maxFontSize)
        while size >= minimumFontSize {
            if let lines = wrap(
                tokens: tokens, widths: widths, spacesBefore: spacesBefore,
                space: space, maxWidth: area.width / size, allowsOverflow: allowsOverflow
            ), CGFloat(lines.count) * lineHeight * size <= area.height {
                return (size, lines)
            }
            size -= 1
        }
        return nil
    }

    /// 폭(글꼴 크기 1 기준)에 맞춰 줄을 나눈다. 한 조각이 폭보다 넓으면 nil.
    static func wrap(
        tokens: [String], widths: [CGFloat], spacesBefore: [Bool],
        space: CGFloat, maxWidth: CGFloat, allowsOverflow: Bool
    ) -> [String]? {
        var lines: [String] = []
        var current = ""
        var currentWidth: CGFloat = 0
        for index in tokens.indices {
            if widths[index] > maxWidth, !allowsOverflow { return nil }
            let gap = spacesBefore[index] ? space : 0
            if !current.isEmpty, currentWidth + gap + widths[index] <= maxWidth {
                current += (spacesBefore[index] ? " " : "") + tokens[index]
                currentWidth += gap + widths[index]
            } else {
                if !current.isEmpty { lines.append(current) }
                current = tokens[index]
                currentWidth = widths[index]
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    /// 글자 단위 조각. 문장부호가 줄 맨 앞에 오지 않도록 앞 글자에 붙인다.
    private static func characterPieces(of words: [String]) -> [(text: String, startsWord: Bool)] {
        let trailing = Set<Character>("?!.,…·~—-)]」』”’？！。、，）ー")
        var pieces: [(text: String, startsWord: Bool)] = []
        for word in words {
            for (offset, character) in word.enumerated() {
                if offset > 0, trailing.contains(character) {
                    pieces[pieces.count - 1].text.append(character)
                } else {
                    pieces.append((String(character), offset == 0))
                }
            }
        }
        return pieces
    }
}
