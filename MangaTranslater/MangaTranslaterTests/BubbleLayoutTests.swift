//
//  BubbleLayoutTests.swift
//  MangaTranslaterTests
//
//  말풍선 묶기와 가로 배치. 좌표는 실제 만화 한 쪽에서 잰 줄 상자이며, 글은 예시다.
//

import Foundation
import Testing
import CoreGraphics
import UIKit
@testable import MangaTranslater

@Suite("말풍선 묶기와 배치")
struct BubbleLayoutTests {

    private static let pageSize = CGSize(width: 920, height: 1299)

    /// 왼쪽 위 원점의 (x0, y0, x1, y1) → Vision 정규화 좌표(왼쪽 아래 원점).
    private static func line(
        _ text: String, _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, vertical: Bool = true
    ) -> MangaTextLine {
        MangaTextLine(
            text: text,
            boundingBox: CGRect(
                x: x0 / pageSize.width,
                y: (pageSize.height - y1) / pageSize.height,
                width: (x1 - x0) / pageSize.width,
                height: (y1 - y0) / pageSize.height
            ),
            isVertical: vertical
        )
    }

    @Test("세로줄을 말풍선별로 묶고 오른쪽부터 읽는다")
    func groupsVerticalColumns() {
        let groups = TextLineGrouper.group([
            Self.line("か", 411, 97, 436, 238),
            Self.line("い", 436, 97, 459, 218),
            Self.line("あ", 457, 105, 475, 143, vertical: false),   // 한 글자는 가로로 표시된다
            Self.line("별도1", 171, 93, 197, 218),
            Self.line("별도2", 115, 243, 137, 318),
            Self.line("다", 191, 998, 211, 1098),
            Self.line("나", 211, 998, 235, 1121),
            Self.line("가", 234, 985, 253, 1080),
            Self.line("마", 101, 1098, 125, 1216),
            Self.line("라", 124, 1098, 148, 1216),
        ], pageSize: Self.pageSize)

        #expect(Set(groups.map(\.text)) == ["あいか", "별도1", "별도2", "가나다", "라마"])
        #expect(groups.first { $0.text == "あいか" }?.sourceBoxes?.count == 3)
    }

    @Test("위아래로 나뉜 같은 세로줄은 위부터 읽는다")
    func joinsSplitColumn() {
        let groups = TextLineGrouper.group([
            Self.line("아래", 400, 210, 425, 300),
            Self.line("왼쪽", 372, 100, 397, 300),
            Self.line("위쪽", 401, 100, 426, 200),
        ], pageSize: Self.pageSize)
        #expect(groups.map(\.text) == ["위쪽아래왼쪽"])
    }

    @Test("멀리 떨어진 가로줄은 묶지 않고, 붙은 가로줄은 묶는다")
    func groupsHorizontalLines() {
        let groups = TextLineGrouper.group([
            Self.line("two", 100, 125, 300, 145, vertical: false),
            Self.line("one", 100, 100, 300, 120, vertical: false),
            Self.line("far", 100, 200, 300, 220, vertical: false),
        ], pageSize: Self.pageSize)
        #expect(Set(groups.map(\.text)) == ["one two", "far"])
    }

    @Test("낱말 단위로 줄을 나눈다")
    func wrapsByWord() {
        let lines = BubbleLayout.wrap(
            tokens: ["나는", "오렌지로", "할래"], widths: [2, 4, 2], spacesBefore: [true, true, true],
            space: 0.5, maxWidth: 7, allowsOverflow: false
        )
        #expect(lines == ["나는 오렌지로", "할래"])
    }

    @Test("세로줄 옆 후리가나는 고르고, 말풍선 테두리는 고르지 않는다")
    func findsRubyButNotBorder() throws {
        let context = try #require(CGContext(
            data: nil, width: 120, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 200))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        let ruby = [CGRect(x: 56, y: 90, width: 8, height: 8), CGRect(x: 56, y: 104, width: 8, height: 8)]
        context.fill(ruby)
        context.fill(CGRect(x: 68, y: 0, width: 2, height: 200))   // 띠를 지나는 테두리
        let page = try #require(context.makeImage().flatMap(GrayPage.init))

        let found = Set(RubyEraser.pixels(
            rightOf: CGRect(x: 26, y: 40, width: 26, height: 120), thickness: 24, page: page, background: 255
        ))
        #expect(!found.isEmpty)
        #expect(found.allSatisfy { $0.x < 68 })
        for box in ruby {
            for x in Int(box.minX)..<Int(box.maxX) {
                for y in Int(box.minY)..<Int(box.maxY) {
                    #expect(found.contains(RubyEraser.Pixel(x: x, y: y)))
                }
            }
        }
    }

    /// 회색 바탕에 흰 타원 말풍선과 가운데 세로 원문이 있는 쪽.
    private static func makeBubblePage() -> UIImage? {
        guard let context = CGContext(
            data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        let bubble = CGRect(x: 110, y: 80, width: 180, height: 240)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fillEllipse(in: bubble)
        context.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.setLineWidth(3)
        context.strokeEllipse(in: bubble)
        // 원문 글자 대신 획 모양
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for index in 0..<6 {
            context.fill(CGRect(x: 188, y: 125 + index * 26, width: 24, height: 5))
            context.fill(CGRect(x: 198, y: 118 + index * 26, width: 5, height: 20))
        }
        return context.makeImage().map { UIImage(cgImage: $0) }
    }

    @Test("좁은 세로 원문도 말풍선 폭을 써서 가로로 넣고, 테두리는 넘지 않는다")
    func rendersInsideBubble() throws {
        let page = try #require(Self.makeBubblePage())
        let rendered = MangaTypesetter.render(
            original: page,
            lines: [MangaTranslatedLine(
                source: "x",
                translated: "이번 기말 시험 범위 넓지 않았어?",
                boundingBox: CGRect(x: 186.0 / 400, y: 115.0 / 400, width: 28.0 / 400, height: 170.0 / 400),
                isVertical: true
            )],
            options: MangaTypesetter.Options(prefersHorizontal: true)
        )
        let before = try #require(page.cgImage.flatMap(GrayPage.init))
        let after = try #require(rendered.cgImage.flatMap(GrayPage.init))

        var darkBesideOriginalColumn = 0
        var changedOutsideBubble = 0
        for y in 0..<400 {
            for x in 0..<400 {
                let dx = Double(x - 200) / 87
                let dy = Double(y - 200) / 117
                let isInside = dx * dx + dy * dy < 1
                if isInside, !(180...220).contains(x), after.value(x: x, y: y) < 100 {
                    darkBesideOriginalColumn += 1
                }
                if !isInside, abs(after.value(x: x, y: y) - before.value(x: x, y: y)) > 8 {
                    changedOutsideBubble += 1
                }
            }
        }
        #expect(darkBesideOriginalColumn > 50, "글자가 원문의 좁은 세로 칸에만 들어감")
        #expect(changedOutsideBubble == 0, "말풍선 테두리나 바깥 그림을 건드림")
        // 지운 자리에 회색 상자가 남지 않아야 한다
        #expect(after.value(x: 200, y: 118) > 245)
    }

    @Test("한 글자씩 나뉜 짧은 세로 대사를 묶는다")
    func groupsSplitShortWords() {
        let single = TextLineGrouper.group([
            Self.line("ん", 401, 128, 424, 148, vertical: false),
            Self.line("う", 402, 100, 422, 124, vertical: false),
        ], pageSize: Self.pageSize)
        #expect(single.map(\.text) == ["うん"])
        #expect(single.first?.isVertical == true)

        let dotted = TextLineGrouper.group([
            Self.line("う", 402, 100, 422, 124, vertical: false),
            Self.line("ん…", 401, 121, 424, 180),
        ], pageSize: Self.pageSize)
        #expect(dotted.map(\.text) == ["うん…"])

        let shifted = TextLineGrouper.group([
            Self.line("ん…", 100, 124, 126, 180),
            Self.line("う", 100, 100, 110, 120, vertical: false),
        ], pageSize: Self.pageSize)
        #expect(shifted.map(\.text) == ["うん…"])
    }

    /// 흰 바탕에 검은 사각형들을 그린 쪽.
    private static func makePage(_ marks: [CGRect], size: Int = 200) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(marks)
        return context.makeImage()
    }

    @Test("글자는 지우고 상자 가장자리에 걸친 테두리는 남긴다")
    func eraserKeepsBorder() throws {
        let glyph = CGRect(x: 88, y: 80, width: 16, height: 40)
        let border = CGRect(x: 109, y: 0, width: 2, height: 200)
        let page = try #require(Self.makePage([glyph, border]).flatMap(GrayPage.init))
        // 상자(80~110)가 테두리 첫 줄까지 물고 있다
        let runs = BubbleEraser.runs(
            covering: [CGRect(x: 80, y: 70, width: 30, height: 60)], page: page, background: 255
        )
        #expect(runs.contains { $0.contains(CGPoint(x: 96, y: 100)) })
        #expect(!runs.contains { $0.maxX > border.minX })
    }

    @Test("이웃 번역문 자리로는 가운데까지만 넓힌다")
    func widensOnlyToMiddle() throws {
        let page = try #require(Self.makePage([]).flatMap(GrayPage.init))
        let a = CGRect(x: 40, y: 50, width: 20, height: 100)
        let b = CGRect(x: 100, y: 50, width: 20, height: 100)
        let wideA = BubbleLayout.widened(a, page: page, neighbors: [b], background: 255, targetWidth: 110)
        let wideB = BubbleLayout.widened(b, page: page, neighbors: [a], background: 255, targetWidth: 110)
        #expect(wideA.width > a.width && wideB.width > b.width)
        #expect(!wideA.intersects(wideB))
    }

    @Test("걸친 상자는 갈라 놓고, 안에 든 상자는 그대로 둔다")
    func separatesBoxes() {
        let apart = BubbleLayout.separated([
            CGRect(x: 0, y: 0, width: 50, height: 100), CGRect(x: 40, y: 20, width: 50, height: 100),
        ])
        #expect(apart[0].maxX <= apart[1].minX)
        #expect(apart[0].minX == 0 && apart[1].maxX == 90)
        let deep = BubbleLayout.separated([
            CGRect(x: 0, y: 0, width: 50, height: 100), CGRect(x: 20, y: 0, width: 50, height: 100),
        ])
        #expect(deep[0].maxX <= deep[1].minX)
        let nested = [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 20, y: 20, width: 20, height: 20)]
        #expect(BubbleLayout.separated(nested) == nested)
    }

    @Test("그림 위의 가타카나 효과음만 빼고, 같은 자리의 대사는 남긴다")
    func leavesSoundEffects() throws {
        // 왼쪽 절반은 촘촘한 줄무늬 그림, 오른쪽은 흰 말풍선
        let stripes = stride(from: 0, to: 100, by: 8).map { CGRect(x: $0, y: 0, width: 4, height: 200) }
        let page = try #require(Self.makePage(stripes).flatMap(GrayPage.init))
        func line(_ text: String, x: CGFloat) -> MangaTextLine {
            MangaTextLine(
                text: text, boundingBox: CGRect(x: x / 200, y: 0.4, width: 0.1, height: 0.25), isVertical: true
            )
        }
        let kept = OutsideTextRules.dialogue(
            [line("ピッ", x: 42), line("待って", x: 42), line("ダメ", x: 42), line("ママ", x: 42), line("ダメッ！", x: 42),
             line("ウン", x: 42), line("ピッ", x: 150)],
            page: page
        )
        #expect(kept.map(\.text) == ["待って", "ダメ", "ママ", "ダメッ！", "ウン", "ピッ"])
    }
}
