//
//  SourceLanguageGuess.swift
//  MangaTranslater
//
//  추가(2026-12, 원본 aca5576 이후): 원문 언어가 "자동"일 때 한 쪽의 글자를 보고 언어를 정한다.
//  언어를 정하지 않고 애플 번역에 넘기면, 판별하지 못할 때마다 언어 선택 창이 떠 읽기를 막는다.
//

import Foundation
import NaturalLanguage
import AppCore

enum SourceLanguageGuess {

    /// 가나는 일본어에만 쓰인다. 장음 부호나 가운뎃점은 다른 글에도 잘못 섞이므로 뺀다.
    static func containsKana(_ texts: [String]) -> Bool {
        texts.contains { text in
            text.unicodeScalars.contains {
                (0x3041...0x3096).contains($0.value) || (0x30A1...0x30FA).contains($0.value)
            }
        }
    }

    /// - Parameter previous: 같은 작품에서 앞서 정한 언어. 글자가 적어 애매한 쪽에 쓴다.
    /// - Returns: `.auto` 가 아닌 언어.
    static func resolve(_ texts: [String], previous: TranslationLanguage?) -> TranslationLanguage {
        if containsKana(texts) { return .japanese }
        if let previous { return previous }

        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.english, .korean, .simplifiedChinese, .traditionalChinese, .japanese]
        recognizer.processString(texts.joined(separator: "\n"))
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= 0.6 else { return .japanese }
        switch language {
        case .english: return .english
        case .korean: return .korean
        case .simplifiedChinese: return .simplifiedChinese
        case .traditionalChinese: return .traditionalChinese
        default: return .japanese
        }
    }
}
