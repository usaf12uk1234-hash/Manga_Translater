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
        let isHorizontal = settings.targetLanguage.usesHorizontalLayout
        let leavesEffects = settings.keepsSoundEffects && isHorizontal
        let result: ([MangaTextLine], TranslationLanguage) = try await Task.detached(priority: .userInitiated) {
            let recognized = try await recognizer.recognizeLines(in: cgImage)
            let bubbles = TextLineGrouper.group(
                recognized,
                pageSize: CGSize(width: cgImage.width, height: cgImage.height),
                joinsShortWords: isHorizontal
            )
            let detected = sourceLanguage == .auto
                ? SourceLanguageGuess.resolve(bubbles.map(\.text), previous: previousSource)
                : sourceLanguage
            let read = bubbleReader?.reread(bubbles, in: cgImage, source: detected) ?? bubbles
            guard leavesEffects, detected == .japanese || detected == .auto,
                  let page = GrayPage(cgImage) else { return (read, detected) }
            return (OutsideTextRules.dialogue(read, page: page), detected)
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
            prefersHorizontal: settings.targetLanguage.usesHorizontalLayout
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
            return try await translateOnDevice(texts, source: detectedSource, target: settings.targetLanguage)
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

    /// 짧은 대사는 사전으로, 나머지는 애플 번역으로. 일본어가 남은 대사만 다른 방식으로 한 번 더 번역한다.
    private func translateOnDevice(
        _ texts: [String], source: TranslationLanguage, target: TranslationLanguage
    ) async throws -> [String] {
        let isJapaneseToKorean = target == .korean && (source == .japanese || source == .auto)
        var results = texts.map { isJapaneseToKorean ? ShortPhrases.korean(for: $0) ?? "" : "" }
        let rest = results.indices.filter { results[$0].isEmpty }
        let prefersHighQuality = settings.usesHighQualityOnDevice
        let translated = prefersHighQuality
            ? try await appleBridge.translatePreferringHighQuality(rest.map { texts[$0] }, source: source, target: target)
            : try await appleBridge.translate(rest.map { texts[$0] }, source: source, target: target)
        for (index, text) in zip(rest, translated) { results[index] = text }

        // 고품질이 실패해 기존 방식으로 된 쪽은 고품질로 다시 해도 실패한다.
        let leftovers = rest.filter { JapaneseLeftover.isIn(results[$0]) }
        guard isJapaneseToKorean, !leftovers.isEmpty, !appleBridge.lastUsedFallback,
              let again = try await appleBridge.retranslate(
                leftovers.map { texts[$0] }, source: source, target: target, highQuality: !prefersHighQuality
              ) else { return results }
        for (index, text) in zip(leftovers, again) where !text.isEmpty && !JapaneseLeftover.isIn(text) {
            results[index] = text
        }
        return results
    }
}
