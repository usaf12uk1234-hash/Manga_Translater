//
//  DialogueRules.swift
//  MangaTranslater
//
//  추가(2027-01, 원본 aca5576 이후): 번역기에 맡기기 전후의 판단 규칙.
//  - 말풍선 밖 효과음·간판 고르기
//  - 번역기가 자주 틀리는 짧은 일본어 대사
//  - 한국어 번역에 일본어가 남았는지
//

import Foundation
import CoreGraphics

/// 번역하지 않고 그림 그대로 둘 글자.
enum OutsideTextRules {

    /// 대사를 놓치지 않는 쪽이 중요하므로, 바탕이 그림이면서 효과음이나 간판으로 보일 때만 뺀다.
    static func dialogue(_ bubbles: [MangaTextLine], page: GrayPage) -> [MangaTextLine] {
        let pageSize = CGSize(width: page.width, height: page.height)
        let sizes = bubbles.map { thickness(of: $0, pageSize: pageSize) }
        // 견줄 대사가 적으면 크기로 판단하지 않는다.
        let typical = sizes.count >= 4 ? sizes.sorted()[sizes.count / 2] : nil
        return zip(bubbles, sizes).filter { bubble, size in
            guard looksLikeEffectOrSign(bubble, size: size, typical: typical) else { return true }
            return hasPlainBackground(bubble, thickness: size, page: page)
        }.map(\.0)
    }

    static func looksLikeEffectOrSign(_ bubble: MangaTextLine, size: CGFloat, typical: CGFloat?) -> Bool {
        // "ウン" 처럼 뜻이 정해진 말은 가타카나여도 대사다.
        guard ShortPhrases.korean(for: bubble.text) == nil else { return false }
        let letters = bubble.text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "ー" }
        guard !letters.isEmpty else { return false }
        let isKatakana = letters.allSatisfy { (0x30A1...0x30FC).contains($0.value) }
        // "ダメッ", "ママ" 같은 낱말과 가르기 위해 효과음다운 모양(ピッ, ザー, ドキドキ)만 본다.
        if isKatakana, letters.count <= 5, let last = letters.last {
            let half = letters.count / 2
            let isRepeated = half > 1 && letters.count % 2 == 0 && letters.prefix(half).elementsEqual(letters.suffix(half))
            if letters.count <= 2 && (last == "ッ" || last == "ー") || isRepeated { return true }
        }
        guard let typical else { return false }
        return !bubble.isVertical && size < typical * 0.6
    }

    /// 글자 상자 바로 바깥이 한 가지 밝기인지. 말풍선과 네모 칸은 그렇고, 그림 위는 그렇지 않다.
    static func hasPlainBackground(_ bubble: MangaTextLine, thickness: CGFloat, page: GrayPage) -> Bool {
        let pageSize = CGSize(width: page.width, height: page.height)
        let box = MangaTypesetter.pixelRect(from: bubble.boundingBox, pageSize: pageSize)
        let inner = box.insetBy(dx: -2, dy: -2)
        let margin = max(3, thickness * 0.3)
        let outer = inner.insetBy(dx: -margin, dy: -margin)
        let left = max(0, Int(outer.minX)), right = min(page.width, Int(outer.maxX))
        let bottom = max(0, Int(outer.minY)), top = min(page.height, Int(outer.maxY))
        guard left < right, bottom < top else { return true }
        var values: [Int] = []
        for y in bottom..<top {
            for x in left..<right where !inner.contains(CGPoint(x: x, y: y)) {
                values.append(page.value(x: x, y: y))
            }
        }
        guard !values.isEmpty else { return true }
        let middle = values.sorted()[values.count / 2]
        let same = values.filter { abs($0 - middle) <= 40 }.count
        return Double(same) >= Double(values.count) * 0.6
    }

    private static func thickness(of bubble: MangaTextLine, pageSize: CGSize) -> CGFloat {
        let sizes = (bubble.sourceBoxes ?? [bubble.boundingBox])
            .map { MangaTypesetter.pixelRect(from: $0, pageSize: pageSize) }
            .map { min($0.width, $0.height) }
            .sorted()
        return sizes[sizes.count / 2]
    }
}

/// 앞뒤 문맥 없이도 뜻이 정해지는 짧은 일본어 대사. 기기 내 번역은 이런 말을 그대로 두거나 틀린다.
enum ShortPhrases {

    private static let korean: [String: String] = [
        "うん": "응", "ううん": "아니", "うーん": "으음", "うぅん": "으음", "ん": "응", "んー": "으음",
        "はい": "네", "いいえ": "아니요", "いや": "아니",
        "え": "어", "えっ": "엇", "ええっ": "에엑", "えー": "에이",
        "あ": "아", "あっ": "앗", "あー": "아아", "ああ": "아아",
        "お": "오", "おっ": "오", "おー": "오오", "おお": "오오",
        "へ": "헤", "へー": "헤에", "へえ": "헤에", "へぇ": "헤에",
        "ふーん": "흐음", "ふうん": "흐음", "ふん": "흥",
        "わ": "와", "わっ": "왓", "わー": "와아", "わあ": "와아", "うわ": "우와", "うわっ": "우왓", "うわー": "우와아",
        "ねー": "있잖아", "ねえ": "있잖아", "ねぇ": "있잖아",
        "おまたせ": "많이 기다렸지", "お待たせ": "많이 기다렸지",
        "おじゃまします": "실례합니다", "お邪魔します": "실례합니다",
        "ただいま": "다녀왔어", "おかえり": "어서 와",
        "いただきます": "잘 먹겠습니다", "ごちそうさま": "잘 먹었습니다",
        "おやすみ": "잘 자", "またね": "또 봐", "ありがとう": "고마워", "ごめん": "미안",
    ]

    /// 사전에 없는 말이면 nil. 끝의 문장부호는 한국어식으로 이어 붙인다.
    static func korean(for text: String) -> String? {
        let marks = Set<Character>("。．.、，,…‥・！!？?～~〜")
        var word = text.filter { !$0.isWhitespace }
        var tail = ""
        while let last = word.last, marks.contains(last) {
            tail.insert(last, at: tail.startIndex)
            word.removeLast()
        }
        guard !word.isEmpty, let translated = korean[hiragana(word)] else { return nil }

        var ending = ""
        if tail.contains(where: { "…‥・".contains($0) }) || tail.filter({ "。．.".contains($0) }).count > 1 {
            ending += "…"
        }
        if tail.contains(where: { "？?".contains($0) }) { ending += "?" }
        if tail.contains(where: { "！!".contains($0) }) { ending += "!" }
        return translated + ending
    }

    private static func hiragana(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (0x30A1...0x30F6).contains(scalar.value), let shifted = Unicode.Scalar(scalar.value - 0x60) {
                result.append(shifted)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }
}

enum JapaneseLeftover {
    /// 한국어 번역에 가나나 한자가 남았는지.
    static func isIn(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            switch $0.value {
            case 0x3005, 0x3041...0x3096, 0x30A1...0x30FA, 0xFF66...0xFF9D, 0x3400...0x4DBF, 0x4E00...0x9FFF: return true
            default: return false
            }
        }
    }
}
