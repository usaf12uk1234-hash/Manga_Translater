//
//  BubbleEraser.swift
//  MangaTranslater
//
//  추가(2027-01, 원본 aca5576 이후): 원문 글자를 지울 자리를 고른다.
//  글자 상자를 통째로 칠하면 상자에 걸친 말풍선 테두리와 그림까지 지워진다.
//

import Foundation
import CoreGraphics

enum BubbleEraser {

    /// 칠할 자리를 가로 한 줄씩의 토막으로 돌려준다.
    ///
    /// 글자 획은 상자 근처에서 끝나지만 테두리와 그림은 더 멀리 이어진다.
    /// 그래서 상자 안쪽은 모두 지우고, 상자 가장자리와 바깥 여유에서는 멀리 이어진 잉크를 남긴다.
    /// - Parameters:
    ///   - boxes: 한 말풍선에 든 원문 줄 상자(픽셀, 원점 왼쪽 아래)
    ///   - background: 말풍선 바탕 밝기(0~255)
    static func runs(covering boxes: [CGRect], page: GrayPage, background: Int) -> [CGRect] {
        guard let first = boxes.first else { return [] }
        let thickness = boxes.map { min($0.width, $0.height) }.sorted()[boxes.count / 2]
        let reach = max(4, thickness * 0.5)
        let window = boxes.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -reach, dy: -reach)
        let left = max(0, Int(window.minX.rounded(.down)))
        let right = min(page.width, Int(window.maxX.rounded(.up)))
        let bottom = max(0, Int(window.minY.rounded(.down)))
        let top = min(page.height, Int(window.maxY.rounded(.up)))
        let columns = right - left
        let rows = top - bottom
        guard columns > 0, rows > 0 else { return [] }

        // 0: 바깥, 1: 여유와 가장자리, 2: 안쪽
        var zone = [UInt8](repeating: 0, count: columns * rows)
        func mark(_ rect: CGRect, _ value: UInt8) {
            let minX = max(left, Int(rect.minX.rounded())), maxX = min(right, Int(rect.maxX.rounded()))
            let minY = max(bottom, Int(rect.minY.rounded())), maxY = min(top, Int(rect.maxY.rounded()))
            guard minX < maxX, minY < maxY else { return }
            for y in minY..<maxY {
                for x in minX..<maxX {
                    let index = (y - bottom) * columns + (x - left)
                    zone[index] = max(zone[index], value)
                }
            }
        }
        let edge = thickness * 0.15
        for box in boxes {
            mark(box.insetBy(dx: -max(2, box.width * 0.08), dy: -max(2, box.height * 0.02)), 1)
            mark(box.insetBy(dx: min(edge, box.width * 0.2), dy: min(edge, box.height * 0.2)), 2)
        }

        // 이어진 잉크 덩어리마다 지울지 정한다(대각선도 이어진 것으로 본다)
        var isInk = [Bool](repeating: false, count: columns * rows)
        for y in 0..<rows {
            for x in 0..<columns {
                isInk[y * columns + x] = abs(page.value(x: left + x, y: bottom + y) - background) > 40
            }
        }
        var erases = zone.map { $0 > 0 }
        var keeps = [Bool](repeating: false, count: columns * rows)
        var visited = [Bool](repeating: false, count: columns * rows)
        for start in isInk.indices where isInk[start] && !visited[start] {
            visited[start] = true
            var members = [start]
            var cursor = 0
            var reachesEnd = false
            var covered = 0
            while cursor < members.count {
                let index = members[cursor]
                cursor += 1
                let x = index % columns
                let y = index / columns
                if x == 0 || y == 0 || x == columns - 1 || y == rows - 1 { reachesEnd = true }
                if zone[index] > 0 { covered += 1 }
                for nextY in max(0, y - 1)...min(rows - 1, y + 1) {
                    for nextX in max(0, x - 1)...min(columns - 1, x + 1) {
                        let next = nextY * columns + nextX
                        guard isInk[next], !visited[next] else { continue }
                        visited[next] = true
                        members.append(next)
                    }
                }
            }
            if reachesEnd {
                for member in members where zone[member] < 2 {
                    erases[member] = false
                    keeps[member] = true
                }
            } else if covered * 2 >= members.count {
                // 상자 밖으로 조금 나온 획도 함께 지운다
                for member in members { erases[member] = true }
            }
        }

        // 지우는 획 가장자리의 흐린 픽셀은 지우고, 남기는 선 가장자리의 흐린 픽셀은 남긴다
        func isNextTo(_ flags: [Bool], _ x: Int, _ y: Int) -> Bool {
            for nextY in max(0, y - 1)...min(rows - 1, y + 1) {
                for nextX in max(0, x - 1)...min(columns - 1, x + 1) where flags[nextY * columns + nextX] {
                    return true
                }
            }
            return false
        }
        // 빈 여유 픽셀까지 기준으로 삼으면 테두리 너머로 한 칸 더 번진다
        let erasedInk = isInk.indices.map { isInk[$0] && erases[$0] }
        var result: [CGRect] = []
        for y in 0..<rows {
            var runStart: Int?
            for x in 0...columns {
                var shouldErase = false
                if x < columns {
                    let index = y * columns + x
                    shouldErase = erases[index]
                    if !isInk[index], zone[index] < 2 {
                        shouldErase = (shouldErase || isNextTo(erasedInk, x, y)) && !isNextTo(keeps, x, y)
                    }
                }
                if shouldErase {
                    if runStart == nil { runStart = x }
                } else if let begin = runStart {
                    result.append(CGRect(x: left + begin, y: bottom + y, width: x - begin, height: 1))
                    runStart = nil
                }
            }
        }
        return result
    }
}
