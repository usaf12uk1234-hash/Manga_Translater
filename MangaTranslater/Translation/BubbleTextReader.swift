//
//  BubbleTextReader.swift
//  MangaTranslater
//
//  추가(2026-12, 원본 aca5576 이후): 애플 Vision 은 글자 위치 찾기에만 쓰고,
//  말풍선으로 묶은 영역을 잘라 만화 전용 모델(MangaOCR)로 다시 읽는다.
//  모델이 실패하거나 결과가 미덥지 않으면 Vision 이 읽은 글자를 그대로 쓴다.
//

import Foundation
import CoreGraphics
import AppCore
import MangaOCR

/// 말풍선 글자를 다시 읽는 기능. 테스트에서 모델 없이 바꿔 끼울 수 있게 나눴다.
protocol BubbleTextReading: Sendable {
    /// `bubbles` 와 같은 개수·순서로 돌려준다. 상자는 바꾸지 않는다.
    func reread(_ bubbles: [MangaTextLine], in page: CGImage, source: TranslationLanguage) -> [MangaTextLine]
}

/// 실제 구현. 모델은 처음 쓸 때 한 번만 연다.
final class MangaBubbleReader: BubbleTextReading {

    private static let engine: MangaOCREngine? = {
        do {
            return try MangaOCREngine()
        } catch {
            diag("만화 OCR: 모델을 열지 못함, Vision 글자를 사용 —— \(error)")
            return nil
        }
    }()

    func reread(_ bubbles: [MangaTextLine], in page: CGImage, source: TranslationLanguage) -> [MangaTextLine] {
        guard bubbles.contains(where: { BubbleTextRules.shouldReread($0.text, source: source) }),
              let engine = Self.engine,
              let raster = PageRaster(page) else { return bubbles }

        let startedAt = Date()
        var replaced = 0
        let result = bubbles.map { bubble -> MangaTextLine in
            guard BubbleTextRules.shouldReread(bubble.text, source: source) else { return bubble }
            let region = BubbleTextRules.region(for: bubble, pageSize: raster.size)
            guard let crop = raster.crop(region.crop) else { return bubble }
            do {
                let glyphs = try engine.read(crop.image)
                let text = BubbleTextRules.text(from: glyphs, origin: crop.origin, inside: region.bubble)
                guard BubbleTextRules.isAcceptable(text, insteadOf: bubble.text) else { return bubble }
                var updated = bubble
                updated.text = text
                replaced += 1
                return updated
            } catch {
                diag("만화 OCR: 인식 실패, Vision 글자를 사용 —— \(error)")
                return bubble
            }
        }
        diag("만화 OCR: 말풍선 \(bubbles.count)개 중 \(replaced)개 다시 읽음"
            + String(format: " %.2fs", Date().timeIntervalSince(startedAt)))
        return result
    }
}

/// 판단 규칙(모델 없이 시험할 수 있는 부분).
enum BubbleTextRules {

    /// 모델은 일본어 전용이다. 자동 감지일 때는 가나가 보이는 말풍선만 맡긴다.
    static func shouldReread(_ text: String, source: TranslationLanguage) -> Bool {
        switch source {
        case .japanese: return true
        case .auto: return text.unicodeScalars.contains { (0x3041...0x30FF).contains($0.value) }
        default: return false
        }
    }

    /// 말풍선 상자와, 글자 획이 잘리지 않게 여유를 둔 자를 영역. 왼쪽 위 원점 픽셀 좌표.
    static func region(for bubble: MangaTextLine, pageSize: CGSize) -> (bubble: CGRect, crop: CGRect) {
        func topLeft(_ box: CGRect) -> CGRect {
            var rect = MangaTypesetter.pixelRect(from: box, pageSize: pageSize)
            rect.origin.y = pageSize.height - rect.maxY
            return rect
        }
        let rect = topLeft(bubble.boundingBox)
        let sizes = (bubble.sourceBoxes ?? [bubble.boundingBox])
            .map(topLeft)
            .map { min($0.width, $0.height) }
            .sorted()
        let margin = max(2, sizes[sizes.count / 2] * 0.25)
        return (rect, rect.insetBy(dx: -margin, dy: -margin))
    }

    /// 여유 영역에 걸린 옆 말풍선 글자는 버린다(글자 중심이 말풍선 상자 밖).
    static func text(from glyphs: [MangaOCRGlyph], origin: CGPoint, inside bubble: CGRect) -> String {
        glyphs
            .filter { bubble.contains(CGPoint(x: origin.x + $0.midX, y: origin.y + $0.midY)) }
            .map(\.text)
            .joined()
    }

    /// 결과가 비었거나 원래보다 지나치게 짧으면 쓰지 않는다.
    /// 후리가나가 빠지면 조금 짧아지는 것은 정상이라 기준을 느슨하게 둔다.
    static func isAcceptable(_ text: String, insteadOf original: String) -> Bool {
        let count = text.filter { !$0.isWhitespace }.count
        return count > 0 && count * 3 >= original.filter { !$0.isWhitespace }.count
    }
}

/// 쪽 전체를 RGB 로 펼친 것. 말풍선마다 그림을 다시 그리지 않기 위함.
struct PageRaster {
    private let width: Int
    private let height: Int
    private let pixels: [UInt8]

    var size: CGSize { CGSize(width: width, height: height) }

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var buffer = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        self.pixels = buffer
    }

    /// 왼쪽 위 원점 영역을 잘라 낸다. 쪽 밖은 잘려 나가며, 실제 시작점을 함께 돌려준다.
    func crop(_ rect: CGRect) -> (image: RGBImage, origin: CGPoint)? {
        let bounded = rect.integral.intersection(CGRect(origin: .zero, size: size))
        guard !bounded.isNull, bounded.width >= 4, bounded.height >= 4 else { return nil }
        let left = Int(bounded.minX)
        let top = Int(bounded.minY)
        let columns = Int(bounded.width)
        let rows = Int(bounded.height)
        var output = [UInt8]()
        output.reserveCapacity(columns * rows * 3)
        for y in top..<(top + rows) {
            for x in left..<(left + columns) {
                let index = (y * width + x) * 4
                output.append(pixels[index])
                output.append(pixels[index + 1])
                output.append(pixels[index + 2])
            }
        }
        return (RGBImage(width: columns, height: rows, pixels: output), CGPoint(x: left, y: top))
    }
}
