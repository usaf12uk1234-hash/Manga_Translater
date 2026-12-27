//
//  RubyEraser.swift
//  MangaTranslater
//
//  추가(2026-12, 원본 aca5576 이후): 세로줄 오른쪽에 남는 후리가나를 찾는다.
//  Vision 의 줄 상자에는 후리가나가 들어 있지 않아, 상자만 덮으면 작은 글자가 남는다.
//

import Foundation
import CoreGraphics

enum RubyEraser {

    struct Pixel: Hashable {
        let x: Int
        let y: Int
    }

    /// 덮은 자리(`cover`) 오른쪽 띠에서 지울 픽셀을 고른다.
    ///
    /// 후리가나는 띠 안에서 끝나지만 말풍선 테두리나 바깥 그림은 띠 끝까지 이어진다.
    /// 그래서 위·아래·오른쪽 끝에 닿지 않는 작은 덩어리만 고르면 테두리는 남는다.
    /// - Parameters:
    ///   - thickness: 본문 글자 폭
    ///   - background: 말풍선 바탕 밝기(0~255)
    static func pixels(rightOf cover: CGRect, thickness: CGFloat, page: GrayPage, background: Int) -> [Pixel] {
        let left = max(0, Int(cover.maxX))
        let right = min(page.width, left + Int((thickness * 0.75).rounded()))
        let bottom = max(0, Int(cover.minY - thickness * 0.3))
        let top = min(page.height, Int(cover.maxY + thickness * 0.3))
        let columns = right - left
        let rows = top - bottom
        guard columns > 2, rows > 2 else { return [] }

        func isInk(_ x: Int, _ y: Int) -> Bool {
            abs(page.value(x: left + x, y: bottom + y) - background) > 60
        }

        // 이어진 잉크끼리 번호를 매긴다(대각선도 이어진 것으로 본다)
        var labels = [Int](repeating: 0, count: columns * rows)
        var components: [[Int]] = []
        for start in labels.indices where labels[start] == 0 && isInk(start % columns, start / columns) {
            let label = components.count + 1
            labels[start] = label
            var members = [start]
            var cursor = 0
            while cursor < members.count {
                let x = members[cursor] % columns
                let y = members[cursor] / columns
                cursor += 1
                for nextY in max(0, y - 1)...min(rows - 1, y + 1) {
                    for nextX in max(0, x - 1)...min(columns - 1, x + 1) {
                        let next = nextY * columns + nextX
                        guard labels[next] == 0, isInk(nextX, nextY) else { continue }
                        labels[next] = label
                        members.append(next)
                    }
                }
            }
            components.append(members)
        }

        let isRuby = components.map { members -> Bool in
            var minX = columns, maxX = 0, minY = rows, maxY = 0
            for member in members {
                minX = min(minX, member % columns)
                maxX = max(maxX, member % columns)
                minY = min(minY, member / columns)
                maxY = max(maxY, member / columns)
            }
            let touchesEnd = minY == 0 || maxY == rows - 1 || maxX == columns - 1
            let width = CGFloat(maxX - minX + 1)
            let height = CGFloat(maxY - minY + 1)
            return !touchesEnd
                && width <= thickness * 0.65
                && height <= thickness * 1.4
                && max(width, height) >= thickness * 0.08
        }

        // 획 가장자리의 흐린 픽셀까지 지우되, 남길 덩어리는 건드리지 않는다
        var result = Set<Pixel>()
        for (index, members) in components.enumerated() where isRuby[index] {
            for member in members {
                let x = member % columns
                let y = member / columns
                for nextY in max(0, y - 2)...min(rows - 1, y + 2) {
                    for nextX in max(0, x - 2)...min(columns - 1, x + 2) {
                        let label = labels[nextY * columns + nextX]
                        guard label == 0 || isRuby[label - 1] else { continue }
                        result.insert(Pixel(x: left + nextX, y: bottom + nextY))
                    }
                }
            }
        }
        return Array(result)
    }
}
