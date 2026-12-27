//
//  MangaOCRTests.swift
//  MangaTranslaterTests
//
//  추가(2026-12): 만화 전용 글자 인식. 그림은 모두 코드로 그리며 만화 원본은 쓰지 않는다.
//

import Foundation
import Testing
import CoreGraphics
import CoreText
import UIKit
import AppCore
import MangaOCR
@testable import MangaTranslater

@Suite("만화 글자 인식")
struct MangaOCRTests {

    // MARK: 전처리

    private static func pattern(width: Int, height: Int) -> RGBImage {
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                pixels.append(UInt8((x * 7 + y * 13) % 256))
                pixels.append(UInt8((x * x + y * 3) % 256))
                pixels.append((x / 5 + y / 7) % 2 == 0 ? 0 : 255)
            }
        }
        return RGBImage(width: width, height: height, pixels: pixels)
    }

    private static func fnv(_ bytes: [UInt8]) -> UInt64 {
        bytes.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }

    /// 기준값은 원본 파이썬 core.preprocess(Pillow 13)로 같은 무늬를 처리해 얻었다.
    @Test("전처리 결과가 원본 파이썬과 바이트까지 같다", arguments: [
        (173, 260, 208, 304, 0x4771_3200_9894_44b0 as UInt64),
        (40, 300, 96, 672, 0xad7b_b1ed_b345_900a as UInt64),
        (500, 90, 576, 112, 0xb4f2_cd34_04a5_411e as UInt64),
    ])
    func preprocessingMatchesReference(width: Int, height: Int, outWidth: Int, outHeight: Int, hash: UInt64) {
        let output = MangaOCRPreprocessor.run(Self.pattern(width: width, height: height))
        #expect(output.width == outWidth)
        #expect(output.height == outHeight)
        #expect(Self.fnv(output.planes) == hash)
    }

    // MARK: 실제 모델

    private static let pageSize = CGSize(width: 600, height: 800)
    /// 왼쪽 위 원점. 오른쪽 열부터 읽는다.
    private static let columns = ["今日はとても", "暑いから早く", "帰ろうよ"]
    private static let columnBoxes = (0..<3).map { index in
        CGRect(x: 380 - CGFloat(index) * 38, y: 200, width: 30, height: CGFloat(columns[index].count) * 34)
    }

    /// 흰 쪽에 세로 세 줄. 글자마다 자리를 정해 그린다.
    private static func makePage() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 600, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: pageSize))
        let font = CTFontCreateWithName("HiraginoSans-W3" as CFString, 28, nil)
        for (column, box) in zip(columns, columnBoxes) {
            for (row, character) in column.enumerated() {
                let line = CTLineCreateWithAttributedString(NSAttributedString(
                    string: String(character),
                    attributes: [kCTFontAttributeName as NSAttributedString.Key: font]
                ))
                let top = box.minY + CGFloat(row) * 34
                context.textPosition = CGPoint(x: box.minX + 1, y: pageSize.height - top - 27)
                CTLineDraw(line, context)
            }
        }
        return try #require(context.makeImage())
    }

    private static func normalized(_ box: CGRect) -> CGRect {
        CGRect(
            x: box.minX / pageSize.width, y: (pageSize.height - box.maxY) / pageSize.height,
            width: box.width / pageSize.width, height: box.height / pageSize.height
        )
    }

    private static func bubble(_ text: String, _ boxes: [CGRect]) -> MangaTextLine {
        let normalizedBoxes = boxes.map(normalized)
        return MangaTextLine(
            text: text,
            boundingBox: normalizedBoxes.dropFirst().reduce(normalizedBoxes[0]) { $0.union($1) },
            isVertical: true,
            sourceBoxes: normalizedBoxes
        )
    }

    @Test("Vision 이 틀리게 읽은 세로 말풍선을 바르게 다시 읽는다")
    func rereadsVerticalBubble() throws {
        let wrong = Self.bubble("今日ほとても暑いかる早く帰ろラよ", Self.columnBoxes)
        let result = MangaBubbleReader().reread([wrong], in: try Self.makePage(), source: .japanese)
        #expect(result.map(\.text) == [Self.columns.joined()])
        #expect(result.first?.boundingBox == wrong.boundingBox)
        #expect(result.first?.sourceBoxes == wrong.sourceBoxes)
        #expect(result.first?.id == wrong.id)
    }

    @Test("옆 말풍선 글자는 섞지 않고, 글자가 없는 곳은 원래 글자를 남긴다")
    func ignoresNeighboursAndKeepsFallback() throws {
        let middle = Self.bubble("暑い", [Self.columnBoxes[1]])
        let blank = Self.bubble("そのまま", [CGRect(x: 50, y: 50, width: 30, height: 120)])
        let result = MangaBubbleReader().reread([middle, blank], in: try Self.makePage(), source: .japanese)
        #expect(result.map(\.text) == [Self.columns[1], "そのまま"])
    }

    // MARK: 규칙

    @Test("일본어일 때만 모델에 맡긴다")
    func rereadsOnlyJapanese() {
        #expect(BubbleTextRules.shouldReread("HELLO", source: .japanese))
        #expect(BubbleTextRules.shouldReread("そうだ", source: .auto))
        #expect(!BubbleTextRules.shouldReread("你好", source: .auto))
        #expect(!BubbleTextRules.shouldReread("そうだ", source: .simplifiedChinese))
    }

    @Test("원문 언어가 자동이어도 항상 구체적인 언어로 정한다")
    func resolvesSourceLanguage() {
        #expect(SourceLanguageGuess.resolve(["そうだ", "OK"], previous: nil) == .japanese)
        #expect(SourceLanguageGuess.resolve(["……"], previous: nil) == .japanese)
        #expect(SourceLanguageGuess.resolve(["大丈夫"], previous: .japanese) == .japanese)
        #expect(SourceLanguageGuess.resolve(
            ["I think we should go home before it gets dark."], previous: nil
        ) == .english)
    }

    @Test("비었거나 지나치게 짧은 결과는 쓰지 않는다")
    func rejectsPoorResults() {
        #expect(!BubbleTextRules.isAcceptable("", insteadOf: "あ"))
        #expect(!BubbleTextRules.isAcceptable("あ", insteadOf: "あいうえおか"))
        #expect(BubbleTextRules.isAcceptable("性感帯", insteadOf: "せいかんたい性感帯"))
    }

    // MARK: 캐시 키

    private static func key(
        chapter: String = "1", source: TranslationLanguage = .japanese,
        target: TranslationLanguage = .korean, backend: TranslationBackend = .appleOnDevice
    ) -> PageTranslationKey {
        PageTranslationKey(
            manga: Manga(sourceID: SourceID("demo"), url: "https://example.com/m/1", title: "Demo"),
            chapterID: chapter, page: 0, source: source, target: target, backend: backend
        )
    }

    @Test("화·언어·엔진이 다르면 캐시 파일도 다르고, 작품 폴더는 같다")
    func cacheKeySeparatesVariants() {
        let keys = [
            Self.key(), Self.key(chapter: "https://example.com/c/2"), Self.key(source: .auto),
            Self.key(target: .english), Self.key(backend: .cloudService),
        ]
        #expect(Set(keys.map(\.pageFileName)).count == keys.count)
        #expect(Set(keys.map(\.mangaStem)).count == 1)
        #expect(keys.allSatisfy { !$0.pageFileName.contains("/") && !$0.pageFileName.contains(":") })
    }
}
