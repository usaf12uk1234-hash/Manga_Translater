//
//  MangaOCREngine.swift
//  MangaOCR
//
//  추가(2026-12): 잘라 낸 말풍선 그림 한 장을 읽는다. 모델 안에 글자 찾기, 후리가나 제거,
//  읽는 순서 정하기가 모두 들어 있어 여기서는 입력을 만들고 글자표로 바꾸기만 한다.
//

import Foundation
import COnnxBridge

public struct MangaOCRError: Error, CustomStringConvertible {
    public let description: String
}

/// 인식한 글자 하나. 좌표는 넣은 그림의 픽셀(왼쪽 위 원점).
public struct MangaOCRGlyph: Sendable, Equatable {
    public let text: String
    public let minX: Double
    public let minY: Double
    public let maxX: Double
    public let maxY: Double
    public let score: Float

    public var midX: Double { (minX + maxX) / 2 }
    public var midY: Double { (minY + maxY) / 2 }
}

/// ONNX Runtime 세션은 여러 스레드에서 동시에 불러도 되므로 `@unchecked Sendable` 이다.
public final class MangaOCREngine: @unchecked Sendable {

    private let session: OpaquePointer
    private let vocabulary: [String]

    /// config.json 의 n_cls.
    private static let classCount = 6818
    private static let maximumCharacters = 1024

    /// 패키지에 든 모델을 연다. 수백 ms 걸릴 수 있으므로 메인 스레드에서 부르지 않는다.
    public init(threads: Int = 4) throws {
        let folder = Bundle.module.bundleURL.appendingPathComponent("Model", isDirectory: true)
        vocabulary = try Self.loadVocabulary(folder.appendingPathComponent("vocab.json"))

        var message = [CChar](repeating: 0, count: 512)
        let model = folder.appendingPathComponent("model_q8_fast.onnx").path
        guard let session = manga_ocr_create(model, Int32(threads), &message, message.count) else {
            throw MangaOCRError(description: String(cString: message))
        }
        self.session = session
    }

    deinit {
        manga_ocr_destroy(session)
    }

    /// 읽는 순서대로 글자를 돌려준다. 글자가 없으면 빈 배열.
    public func read(_ image: RGBImage) throws -> [MangaOCRGlyph] {
        let input = MangaOCRPreprocessor.run(image)
        let pixels = input.planes.map(Float.init)
        var characters = [MangaOCRCharacter](repeating: MangaOCRCharacter(), count: Self.maximumCharacters)
        var message = [CChar](repeating: 0, count: 512)
        let count = manga_ocr_run(
            session, pixels, Int64(input.height), Int64(input.width),
            &characters, Int32(characters.count), &message, message.count
        )
        guard count >= 0 else { throw MangaOCRError(description: String(cString: message)) }
        return characters.prefix(Int(count)).compactMap { character in
            guard let index = Int(exactly: character.classIndex), vocabulary.indices.contains(index),
                  !vocabulary[index].isEmpty else { return nil }
            return MangaOCRGlyph(
                text: vocabulary[index],
                minX: Double(character.x0) * input.scaleX,
                minY: Double(character.y0) * input.scaleY,
                maxX: Double(character.x1) * input.scaleX,
                maxY: Double(character.y1) * input.scaleY,
                score: character.score
            )
        }
    }

    /// 글자표 + 빈 칸 + 세로쓰기 속 가로 "!?" 묶음 (core.py `load_vocab`, `COMBOS`).
    private static func loadVocabulary(_ url: URL) throws -> [String] {
        struct File: Decodable { let characters: [String] }
        let characters = try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).characters
        guard characters.count <= classCount else {
            throw MangaOCRError(description: "unexpected vocabulary size \(characters.count)")
        }
        let marks = ["!", "?"]
        let pairs = marks.flatMap { a in marks.map { a + $0 } }
        let triples = marks.flatMap { a in pairs.map { a + $0 } }
        return characters + Array(repeating: "", count: classCount - characters.count) + pairs + triples
    }
}
