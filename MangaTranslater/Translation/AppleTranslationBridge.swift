//
//  AppleTranslationBridge.swift
//  MangaTranslater
//
//  Apple 端上翻译（iOS 18+ 的 Translation 框架）—— 免费、无需配置。
//
//  框架的 `TranslationSession` 只能由 SwiftUI 的 `.translationTask` 提供，
//  因此这里持有「待翻译文本 + 结果 continuation」，由视图侧用 `.translationTask` 消费：
//  编排器 `await bridge.translate(...)` → 本类设置 `configuration` 触发视图修饰符
//  → 视图调用 `run(session:)` → continuation 回填结果。
//
//  已知约束（据此定并行度）：同一时刻只支持一个会话，因此端上翻译时并行度必须为 1。
//
//  수정(2026-12, 원본 aca5576 대비): 번역 도중 configuration 을 바꾸지 않음,
//  묶음 번역, 제한 시간, 취소 시 대기 해제, 고품질 방식(iOS 26.4+).
//

import Foundation
import Observation
import Translation
import AppCore

@available(iOS 18.0, *)
@MainActor
@Observable
final class AppleTranslationBridge {

    /// 供视图绑定：非 nil 时触发 `.translationTask`。
    ///
    /// 애플 문서: configuration 을 바꾼 뒤에 이전 session 을 쓰면 안 된다(fatalError).
    /// 그래서 번역이 끝나도 nil 로 되돌리지 않고, 다음 요청 때 `invalidate()` 로 다시 실행시킨다.
    private(set) var configuration: TranslationSession.Configuration?

    /// 진행 중인 요청. continuation 은 `finish` 에서만, 꺼낸 뒤 한 번만 resume 한다.
    private struct Request {
        let id: UUID
        let texts: [String]
        let continuation: CheckedContinuation<[String], Error>
    }

    @ObservationIgnored private var active: Request?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    /// 언어팩을 내려받아야 하는 상태인지(내려받기는 몇 분 걸릴 수 있어 제한 시간을 늘린다).
    @ObservationIgnored private var needsDownload = false

    /// 고품질 방식이 이어서 실패한 횟수. 쪽마다 실패를 기다리지 않도록 몇 번 뒤에는 쓰지 않는다.
    @ObservationIgnored private var highQualityFailures = 0
    @ObservationIgnored private var highQualityLanguages: [TranslationLanguage] = []
    /// 마지막 번역이 고품질 대신 기존 방식으로 된 것인지. 그런 결과를 고품질로 저장하지 않기 위함.
    @ObservationIgnored private(set) var lastUsedFallback = false
    @ObservationIgnored private var hasFallbackNotice = false
    @ObservationIgnored private var hasShownFallbackNotice = false
    private static let maximumHighQualityFailures = 3
    /// 남은 일본어를 다시 번역하다 실패한 횟수. 쪽마다 기다리지 않도록 몇 번 실패하면 한동안 쉰다.
    @ObservationIgnored private var retranslateFailures = 0

    @ObservationIgnored private let timeLimit: Duration
    @ObservationIgnored private let extraDownloadTime: Duration

    init(timeLimit: Duration = .seconds(60), extraDownloadTime: Duration = .seconds(540)) {
        self.timeLimit = timeLimit
        self.extraDownloadTime = extraDownloadTime
    }

    /// 고품질 방식으로 번역하고, 실패하면 같은 글을 기존 방식으로 한 번 더 번역한다.
    func translatePreferringHighQuality(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage
    ) async throws -> [String] {
        guard !texts.isEmpty, Self.supportsHighQuality else { return try await translate(texts, source: source, target: target) }
        if highQualityLanguages != [source, target] {
            highQualityLanguages = [source, target]
            highQualityFailures = 0
        }
        guard highQualityFailures < Self.maximumHighQualityFailures else {
            let result = try await translate(texts, source: source, target: target)
            lastUsedFallback = true
            return result
        }
        do {
            let result = try await translate(texts, source: source, target: target, highQuality: true)
            highQualityFailures = 0
            return result
        } catch {
            // 사용자가 껐거나 시스템이 끊은 것은 품질 방식의 문제가 아니다.
            if Task.isCancelled || error is CancellationError || error as? TranslationError == .cancelled { throw error }
            diag("애플 번역: 고품질 실패, 기존 방식으로 다시 —— \(error)")
            highQualityFailures += 1
            let result = try await translate(texts, source: source, target: target)
            lastUsedFallback = true
            if !hasShownFallbackNotice { hasFallbackNotice = true }
            return result
        }
    }

    /// 일부 글만 다른 방식으로 다시 번역한다. 그 방식이 이 기기에 준비되어 있지 않거나 실패하면 nil.
    func retranslate(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage,
        highQuality: Bool
    ) async throws -> [String]? {
        guard Self.supportsHighQuality else { return nil }
        guard retranslateFailures < 2 else {
            retranslateFailures = retranslateFailures < 12 ? retranslateFailures + 1 : 0
            return nil
        }
        // 내려받기 창이 갑자기 뜨지 않도록 이미 있는 것만 쓴다.
        let from = Self.localeLanguage(for: source) ?? Locale.Language(identifier: "ja")
        let to = Locale.Language(identifier: target.rawValue)
        guard await Self.availability(highQuality: highQuality).status(from: from, to: to) == .installed else {
            return nil
        }
        try Task.checkCancellation()
        // 쪽 전체가 어떤 방식으로 번역됐는지는 바꾸지 않는다.
        let wasFallback = lastUsedFallback
        defer { lastUsedFallback = wasFallback }
        do {
            let result = try await translate(texts, source: source, target: target, highQuality: highQuality)
            retranslateFailures = 0
            return result
        } catch {
            // 시스템이 끊은 것(.cancelled)까지 던지면 이미 번역한 쪽 전체를 잃는다.
            if Task.isCancelled || error is CancellationError { throw error }
            diag("애플 번역: 남은 일본어 다시 번역 실패 —— \(error)")
            retranslateFailures += 1
            return nil
        }
    }

    /// 기존 방식으로 바꿔 번역했다는 안내를 띄울 때인지. 한 번만 true 를 준다.
    func takeFallbackNotice() -> Bool {
        guard hasFallbackNotice else { return false }
        hasFallbackNotice = false
        hasShownFallbackNotice = true
        return true
    }

    /// 触发一次 Apple 端上翻译。
    func translate(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage,
        highQuality: Bool = false
    ) async throws -> [String] {
        lastUsedFallback = false
        guard !texts.isEmpty else { return [] }
        guard active == nil else { throw TranslationError.cancelled }
        let sourceLanguage = Self.localeLanguage(for: source)
        let targetLanguage = Locale.Language(identifier: target.rawValue)
        return try await withCheckedThrowingContinuation { cont in
            let request = Request(id: UUID(), texts: texts, continuation: cont)
            active = request
            startTimeout(for: request.id, source: sourceLanguage, target: targetLanguage, highQuality: highQuality)
            if var current = configuration,
               current.source == sourceLanguage, current.target == targetLanguage {
                // 같은 언어로 새 Configuration 을 만들면 값이 같아 다시 실행되지 않는다.
                if #available(iOS 26.4, *) { current.preferredStrategy = highQuality ? .highFidelity : .lowLatency }
                current.invalidate()
                configuration = current
            } else if #available(iOS 26.4, *) {
                configuration = TranslationSession.Configuration(
                    source: sourceLanguage,
                    target: targetLanguage,
                    preferredStrategy: highQuality ? .highFidelity : .lowLatency
                )
            } else {
                configuration = TranslationSession.Configuration(source: sourceLanguage, target: targetLanguage)
            }
        }
    }

    /// 由视图的 `.translationTask` 调用。
    func run(session: TranslationSession) async {
        await process { texts in
            let batch = texts.map { TranslationSession.Request(sourceText: $0) }
            // 응답은 요청 순서대로 돌아온다(애플 문서).
            return try await session.translations(from: batch).map(\.targetText)
        }
    }

    /// 진행 중인 요청을 처리한다. 실제 세션 없이 시험할 수 있도록 번역 동작을 인자로 받는다.
    func process(using translator: @MainActor ([String]) async throws -> [String]) async {
        guard let request = active else { return }
        diag("翻译/Apple: 会话开始 行=\(request.texts.count)")
        do {
            let results = try await translator(request.texts)
            guard results.count == request.texts.count else {
                throw TranslationError.countMismatch(expected: request.texts.count, got: results.count)
            }
            finish(request.id, with: .success(results))
        } catch is CancellationError {
            // 사용자가 끈 경우는 이미 `cancel()` 에서 끝났다. 여기 남아 있으면 시스템이 끊은 것이므로 알린다.
            finish(request.id, with: .failure(TranslationError.cancelled))
        } catch {
            finish(request.id, with: .failure(error))
        }
    }

    /// 用户取消了本次翻译（关闭翻译或退出阅读器）。静默结束，不显示失败横幅。
    func cancel() {
        guard let request = active else { return }
        finish(request.id, with: .failure(CancellationError()))
    }

    // MARK: - 내부

    /// 유일한 종료 지점. 이미 끝난 요청(늦게 온 응답, 시간 초과 뒤 응답)은 무시한다.
    private func finish(_ id: UUID, with result: Result<[String], Error>) {
        guard let request = active, request.id == id else { return }
        active = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        request.continuation.resume(with: result)
    }

    private func startTimeout(
        for id: UUID, source: Locale.Language?, target: Locale.Language, highQuality: Bool
    ) {
        needsDownload = false
        if let source {
            // 제한 시간과 별개의 Task: 이 조회가 멈춰도 제한 시간은 동작해야 한다.
            Task { [weak self] in
                let status = await AppleTranslationBridge.availability(highQuality: highQuality).status(from: source, to: target)
                diag("翻译/Apple: 语言包状态=\(status)")
                guard let self, self.active?.id == id else { return }
                self.needsDownload = status == .supported
            }
        }
        // 고품질 모델은 더 오래 걸릴 수 있다.
        let timeLimit = highQuality ? self.timeLimit * 2 : self.timeLimit
        timeoutTask = Task { [weak self, extraDownloadTime] in
            try? await Task.sleep(for: timeLimit)
            guard !Task.isCancelled else { return }
            if self?.needsDownload == true {
                try? await Task.sleep(for: extraDownloadTime)
                guard !Task.isCancelled else { return }
            }
            self?.finish(id, with: .failure(TranslationError.timedOut))
        }
    }

    private static func availability(highQuality: Bool) -> LanguageAvailability {
        if #available(iOS 26.4, *) {
            return LanguageAvailability(preferredStrategy: highQuality ? .highFidelity : .lowLatency)
        }
        return LanguageAvailability()
    }

    // MARK: - 고품질 방식 상태(설정 화면 안내용)

    enum HighQualityStatus {
        case ready, needsDownload, unsupported, needsNewerSystem
    }

    static var supportsHighQuality: Bool {
        if #available(iOS 26.4, *) { return true }
        return false
    }

    /// 원문 언어가 자동이면 일본어로 본다.
    static func highQualityStatus(
        source: TranslationLanguage, target: TranslationLanguage
    ) async -> HighQualityStatus {
        guard supportsHighQuality else { return .needsNewerSystem }
        let from = localeLanguage(for: source) ?? Locale.Language(identifier: "ja")
        let to = Locale.Language(identifier: target.rawValue)
        switch await availability(highQuality: true).status(from: from, to: to) {
        case .installed: return .ready
        case .supported: return .needsDownload
        default: return .unsupported
        }
    }

    static func localeLanguage(for source: TranslationLanguage) -> Locale.Language? {
        switch source {
        case .auto: return nil
        case .japanese: return Locale.Language(identifier: "ja")
        case .english: return Locale.Language(identifier: "en")
        case .simplifiedChinese: return Locale.Language(identifier: "zh-Hans")
        case .traditionalChinese: return Locale.Language(identifier: "zh-Hant")
        case .korean: return Locale.Language(identifier: "ko")
        }
    }
}
