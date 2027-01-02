//
//  TextLineGrouper.swift
//  MangaTranslater
//
//  추가(2026-12, 원본 aca5576 이후): OCR 이 따로 내놓은 줄을 말풍선 단위로 묶는다.
//  줄마다 따로 번역하면 문장이 끊겨 어색해지므로, 묶은 문장을 한 번에 번역한다.
//

import Foundation
import CoreGraphics

enum TextLineGrouper {

    /// 이웃한 줄을 묶고, 읽는 순서(세로쓰기: 오른쪽→왼쪽, 가로쓰기: 위→아래)로 글을 잇는다.
    /// - Parameter joinsShortWords: 한 글자씩 나뉜 짧은 세로 대사도 묶을지.
    static func group(
        _ lines: [MangaTextLine], pageSize: CGSize, joinsShortWords: Bool = true
    ) -> [MangaTextLine] {
        guard lines.count > 1, pageSize.width > 0, pageSize.height > 0 else { return lines }
        let rects = lines.map { MangaTypesetter.pixelRect(from: $0.boundingBox, pageSize: pageSize) }

        var remaining = Array(lines.indices)
        var result: [MangaTextLine] = []
        while !remaining.isEmpty {
            var members = [remaining.removeFirst()]
            var cursor = 0
            while cursor < members.count {
                let current = members[cursor]
                cursor += 1
                let joined = remaining.filter {
                    belongTogether(lines[current], rects[current], lines[$0], rects[$0], joinsShortWords: joinsShortWords)
                }
                members.append(contentsOf: joined)
                remaining.removeAll { joined.contains($0) }
            }
            result.append(merge(members, lines: lines, rects: rects, joinsShortWords: joinsShortWords))
        }
        return result
    }

    // MARK: - 판정

    private static func belongTogether(
        _ a: MangaTextLine, _ ra: CGRect,
        _ b: MangaTextLine, _ rb: CGRect,
        joinsShortWords: Bool
    ) -> Bool {
        let xGap = max(ra.minX, rb.minX) - min(ra.maxX, rb.maxX)   // 음수면 겹침
        let yGap = max(ra.minY, rb.minY) - min(ra.maxY, rb.maxY)

        if a.isVertical || b.isVertical {
            // 한 글자는 방향을 알 수 없어 가로로 표시되므로 세로줄과 묶일 수 있게 둔다.
            guard a.isVertical || a.text.count == 1, b.isVertical || b.text.count == 1 else { return false }
            let width = min(ra.width, rb.width)
            // 한 글자와 "…" 는 상자 폭이 글자 모양에 따라 크게 달라진다.
            let isShort = joinsShortWords && min(a.text.count, b.text.count) == 1
            guard max(ra.width, rb.width) <= width * (isShort ? 3 : 2.2) else { return false }
            let isNextColumn = xGap <= width * 0.9 && -yGap >= min(ra.height, rb.height) * 0.4
            let isSameColumn = -xGap >= width * 0.6 && yGap >= (joinsShortWords ? -width * 0.5 : 0)
                && yGap <= (joinsShortWords ? max(ra.width, rb.width) : width) * 0.8
            return isNextColumn || isSameColumn
        }

        if joinsShortWords, a.text.count == 1, b.text.count == 1, isStacked(ra, rb) { return true }

        let height = min(ra.height, rb.height)
        return max(ra.height, rb.height) <= height * 1.6
            && yGap <= height * 0.6
            && -xGap >= min(ra.width, rb.width) * 0.5
    }

    /// 한 글자씩 위아래로 놓인 것("う" 아래 "ん"). 방향을 알 수 없어 둘 다 가로로 표시된다.
    private static func isStacked(_ a: CGRect, _ b: CGRect) -> Bool {
        let xOverlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let yGap = max(a.minY, b.minY) - min(a.maxY, b.maxY)
        let size = max(a.width, a.height, b.width, b.height)
        return xOverlap >= min(a.width, b.width) * 0.6
            && abs(a.midY - b.midY) >= size * 0.5
            && yGap <= size * 0.8
            && size <= min(max(a.width, a.height), max(b.width, b.height)) * 2
    }

    // MARK: - 합치기

    private static func merge(
        _ members: [Int], lines: [MangaTextLine], rects: [CGRect], joinsShortWords: Bool
    ) -> MangaTextLine {
        guard members.count > 1 else { return lines[members[0]] }
        let isVertical = members.contains { lines[$0].isVertical }
            || (joinsShortWords && members.allSatisfy { lines[$0].text.count == 1 }
                && members.dropFirst().allSatisfy { isStacked(rects[members[0]], rects[$0])
                    || abs(rects[members[0]].midX - rects[$0].midX) < rects[$0].width * 0.5 })
        let ordered = isVertical
            ? verticalOrder(members, rects: rects, joinsShortWords: joinsShortWords)
            : members.sorted { rects[$0].midY > rects[$1].midY }   // 원점이 왼쪽 아래

        var text = ""
        for index in ordered {
            let next = lines[index].text
            // 일본어·중국어는 붙여 쓰고, 영문끼리 만나는 곳만 띄운다.
            if let last = text.last, let first = next.first, last.isASCII, first.isASCII { text += " " }
            text += next
        }
        let boxes = ordered.map { lines[$0].boundingBox }
        return MangaTextLine(
            text: text,
            boundingBox: boxes.dropFirst().reduce(boxes[0]) { $0.union($1) },
            isVertical: isVertical,
            confidence: ordered.map { lines[$0].confidence }.min() ?? 0,
            sourceBoxes: boxes
        )
    }

    /// 같은 세로줄이 위아래로 나뉜 경우를 먼저 한 열로 모은 뒤, 오른쪽 열부터 위→아래로 읽는다.
    private static func verticalOrder(_ members: [Int], rects: [CGRect], joinsShortWords: Bool) -> [Int] {
        func columnWidth(_ a: CGRect, _ b: CGRect) -> CGFloat {
            joinsShortWords ? max(a.width, b.width) : min(a.width, b.width)
        }
        var columns: [[Int]] = []
        for index in members.sorted(by: { rects[$0].midX > rects[$1].midX }) {
            // 좁은 글자는 같은 줄에서도 가운데가 어긋나므로 넓은 쪽 폭으로 견준다.
            if let anchor = columns.last?.first,
               abs(rects[anchor].midX - rects[index].midX) < columnWidth(rects[anchor], rects[index]) * 0.5 {
                columns[columns.count - 1].append(index)
            } else {
                columns.append([index])
            }
        }
        return columns.flatMap { column in column.sorted { rects[$0].midY > rects[$1].midY } }
    }
}
