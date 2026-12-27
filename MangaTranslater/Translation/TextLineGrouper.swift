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
    static func group(_ lines: [MangaTextLine], pageSize: CGSize) -> [MangaTextLine] {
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
                    belongTogether(lines[current], rects[current], lines[$0], rects[$0])
                }
                members.append(contentsOf: joined)
                remaining.removeAll { joined.contains($0) }
            }
            result.append(merge(members, lines: lines, rects: rects))
        }
        return result
    }

    // MARK: - 판정

    private static func belongTogether(
        _ a: MangaTextLine, _ ra: CGRect,
        _ b: MangaTextLine, _ rb: CGRect
    ) -> Bool {
        let xGap = max(ra.minX, rb.minX) - min(ra.maxX, rb.maxX)   // 음수면 겹침
        let yGap = max(ra.minY, rb.minY) - min(ra.maxY, rb.maxY)

        if a.isVertical || b.isVertical {
            // 한 글자는 방향을 알 수 없어 가로로 표시되므로 세로줄과 묶일 수 있게 둔다.
            guard a.isVertical || a.text.count == 1, b.isVertical || b.text.count == 1 else { return false }
            let width = min(ra.width, rb.width)
            guard max(ra.width, rb.width) <= width * 2.2 else { return false }
            let isNextColumn = xGap <= width * 0.9 && -yGap >= min(ra.height, rb.height) * 0.4
            let isSameColumn = -xGap >= width * 0.6 && yGap >= 0 && yGap <= width * 0.8
            return isNextColumn || isSameColumn
        }

        let height = min(ra.height, rb.height)
        return max(ra.height, rb.height) <= height * 1.6
            && yGap <= height * 0.6
            && -xGap >= min(ra.width, rb.width) * 0.5
    }

    // MARK: - 합치기

    private static func merge(_ members: [Int], lines: [MangaTextLine], rects: [CGRect]) -> MangaTextLine {
        guard members.count > 1 else { return lines[members[0]] }
        let isVertical = members.contains { lines[$0].isVertical }
        let ordered = isVertical
            ? verticalOrder(members, rects: rects)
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
    private static func verticalOrder(_ members: [Int], rects: [CGRect]) -> [Int] {
        var columns: [[Int]] = []
        for index in members.sorted(by: { rects[$0].midX > rects[$1].midX }) {
            if let anchor = columns.last?.first,
               abs(rects[anchor].midX - rects[index].midX) < min(rects[anchor].width, rects[index].width) * 0.5 {
                columns[columns.count - 1].append(index)
            } else {
                columns.append([index])
            }
        }
        return columns.flatMap { column in column.sorted { rects[$0].midY > rects[$1].midY } }
    }
}
