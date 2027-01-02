//
//  PageTranslationPipeline.swift
//  MangaTranslater
//
//  추가(2026-12): 그림 한 장을 번역하는 과정. 책 화면(TranslationController)과
//  웹 브라우저(WebReaderModel)가 같은 과정을 쓰도록 TranslationController 에서 떼어냈다.
//

import Foundation
import CoreGraphics
import UIKit
import AppCore

@MainActor
struct PageTranslationPipeline {

    let settings: AppSettings
    let resolver: TranslationController.Resolver
    let appleBridge: AppleTranslationBridge
    let makeRecognizer: TranslationController.RecognizerFactory
    /// 말풍선을 만화 전용 모델로 다시 읽는다. nil 이면 Vision 글자를 그대로 쓴다.
    let bubbleReader: BubbleTextReading?

    /// 방금 번역이 고품질 대신 기존 방식으로 된 것인지. 다음에 다시 시도하도록 저장하지 않는다.
    var lastUsedFallback: Bool {
        settings.translationBackend == .appleOnDevice && appleBridge.lastUsedFallback
    }

    /// 글자 위치와 내용. Vision 은 CPU 를 오래 쓰므로 주 스레드 밖에서 돌린다.
    func recognize(
        _ cgImage: CGImage,
        previousSource: TranslationLanguage?
    ) async throws -> (lines: [MangaTextLine], source: TranslationLanguage) {
        let sourceLanguage = settings.sourceLanguage
        let recognizer = makeRecognizer(sourceLanguage, settings.usesLineDropFallback)
        let bubbleReader = self.bubbleReader
        let result: ([MangaTextLine], TranslationLanguage) = try await Task.detached(priority: .userInitiated) {
            let recognized = try await recognizer.recognizeLines(in: cgImage)
            let bubbles = TextLineGrouper.group(
                recognized,
                pageSize: CGSize(width: cgImage.width, height: cgImage.height)
            )
            let detected = sourceLanguage == .auto
                ? SourceLanguageGuess.resolve(bubbles.map(\.text), previous: previousSource)
                : sourceLanguage
            return (bubbleReader?.reread(bubbles, in: cgImage, source: detected) ?? bubbles, detected)
        }.value
        return (lines: result.0, source: result.1)
    }

    /// - Parameter previous: 바로 앞 대사. 내 API 키 번역에서만 참고로 쓴다.
    func translate(
        _ lines: [MangaTextLine],
        detectedSource: TranslationLanguage,
        previous: [DialoguePair] = []
    ) async throws -> [MangaTranslatedLine] {
        let translations = try await translate(lines.map(\.text), detectedSource: detectedSource, previous: previous)
        guard translations.count == lines.count else {
            throw TranslationError.countMismatch(expected: lines.count, got: translations.count)
        }
        return zip(lines, translations).map { line, text in
            MangaTranslatedLine(
                source: line.text,
                translated: text,
                boundingBox: line.boundingBox,
                isVertical: line.isVertical,
                sourceBoxes: line.sourceBoxes
            )
        }
    }

    func render(_ original: PlatformImage, lines: [MangaTranslatedLine]) -> PlatformImage {
        let options = MangaTypesetter.Options(
            useSampledBackground: settings.translationUsesSampledBackground,
            showOriginalText: settings.translationShowsOriginalText,
            fontScale: CGFloat(settings.fontScale),
            // 한국어·영어는 세로로 쓰면 읽기 어렵다. 중국어·일본어는 원래 방식을 유지한다.
            prefersHorizontal: settings.targetLanguage == .korean || settings.targetLanguage == .english
        )
        return MangaTypesetter.render(original: original, lines: lines, options: options)
    }

    private func translate(
        _ texts: [String],
        detectedSource: TranslationLanguage,
        previous: [DialoguePair]
    ) async throws -> [String] {
        switch settings.translationBackend {
        case .appleOnDevice:
            if settings.usesHighQualityOnDevice {
                return try await appleBridge.translatePreferringHighQuality(
                    texts,
                    source: detectedSource,
                    target: settings.targetLanguage
                )
            }
            return try await appleBridge.translate(
                texts,
                source: detectedSource,
                target: settings.targetLanguage
            )
        case .bringYourOwnKey, .cloudService:
            guard let translator = resolver(settings.translationBackend) else {
                throw TranslationError.notSignedIn
            }
            // 클라우드는 참고 자료를 받지 않으므로 무시된다.
            return try await translator.translate(
                texts,
                source: settings.translationBackend == .bringYourOwnKey ? detectedSource : settings.sourceLanguage,
                target: settings.targetLanguage,
                context: TranslationContext(previous: previous, glossary: settings.translationGlossary)
            )
        }
    }
}
