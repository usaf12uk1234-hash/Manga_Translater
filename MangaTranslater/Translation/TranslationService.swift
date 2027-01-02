//
//  TranslationService.swift
//  MangaTranslater
//
//  翻译后端：协议 + 自备密钥（BYOK，OpenAI 兼容端点）。
//
//  后端有三条路（《开发手册》6.2）：
//  - BYOK：用户自带 Key，直连 DeepSeek 或**任意 OpenAI 兼容服务**；
//  - 云服务：走官方托管代理（`CloudTranslationService`，见 Cloud/）；
//  - Apple 端上翻译：系统框架（`AppleTranslationBridge`）。
//
//  三者都实现同一个 `MangaTranslator`，于是编排器（TranslationController）
//  里只有一处 `switch`，翻译之外的一切（队列、进度、缓存、排版）完全共用。
//
//  接口契约（务必保持）：返回数组的**长度与顺序**必须与入参一致，
//  否则排版会把译文盖到错误的文字框上——这比翻错一行更糟，
//  因此长度不符一律抛 `countMismatch` 而不是尽力对齐。
//
//  수정(2026-12, 원본 aca5576 대비): 시간 초과 오류 timedOut 추가.
//  앞 대사·이름표 함께 보내기, 한국어 전용 지시문, 서비스별 "생각" 끄기.
//

import Foundation
import AppCore
import ComicNet

// MARK: - 错误

enum TranslationError: LocalizedError, Equatable {
    case missingAPIKey
    case badURL
    case http(status: Int, body: String)
    case emptyResponse
    case countMismatch(expected: Int, got: Int)
    case noTextRecognized
    case imageUnavailable
    case cancelled
    /// 기기 내 번역이 제한 시간 안에 끝나지 않음.
    case timedOut
    /// 云服务未登录。
    case notSignedIn
    /// 云服务免费额度用尽。
    case quotaExceeded(remaining: Int)
    /// 云服务需要订阅（免费额度与订阅都不满足时）。
    case subscriptionRequired
    /// 云服务侧的其他失败（含服务端返回的业务错误）。
    case cloud(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return L("translation.error.missingKey")
        case .badURL:
            return L("translation.error.badURL")
        case let .http(status, body):
            return String(format: L("translation.error.http"), status, body)
        case .emptyResponse:
            return L("translation.error.empty")
        case let .countMismatch(expected, got):
            return String(format: L("translation.error.countMismatch"), expected, got)
        case .noTextRecognized:
            return L("translation.error.noText")
        case .imageUnavailable:
            return L("translation.error.imageUnavailable")
        case .cancelled:
            return L("translation.error.cancelled")
        case .timedOut:
            return L("translation.error.timedOut")
        case .notSignedIn:
            return L("translation.error.notSignedIn")
        case let .quotaExceeded(remaining):
            return String(format: L("translation.error.quotaExceeded"), remaining)
        case .subscriptionRequired:
            return L("translation.error.subscriptionRequired")
        case let .cloud(reason):
            return String(format: L("translation.error.cloud"), reason)
        }
    }

    /// 额度类错误：界面据此显示「升级云服务」入口，而不是普通失败横幅。
    var isQuotaRelated: Bool {
        switch self {
        case .quotaExceeded, .subscriptionRequired: return true
        default: return false
        }
    }
}

// MARK: - 协议

/// 翻译后端。
protocol MangaTranslator: Sendable {
    /// 批量翻译。返回数组长度、顺序必须与 `texts` 一致。
    func translate(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage
    ) async throws -> [String]

    /// 앞 대사와 이름표를 참고해 번역한다. 지원하지 않는 방식은 참고 자료를 무시한다.
    func translate(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage,
        context: TranslationContext
    ) async throws -> [String]
}

extension MangaTranslator {
    func translate(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage,
        context: TranslationContext
    ) async throws -> [String] {
        try await translate(texts, source: source, target: target)
    }
}

// MARK: - 分块

/// 把一批文本切成定长块（保留顺序）。
///
/// 抽出来给所有后端共用：一页可能有几十行对白，整批发过去可能顶到上下文上限，
/// 结果就是模型丢掉一部分、条数与输入不符而整页失败。
/// 按块翻译再按原顺序拼起来，单块失败只影响该块。
enum TranslationChunking {
    /// 默认块大小（条）。
    static let defaultSize = 40

    static func chunks(of texts: [String], size: Int = defaultSize) -> [[String]] {
        guard size > 0 else { return texts.isEmpty ? [] : [texts] }
        guard !texts.isEmpty else { return [] }
        var result: [[String]] = []
        var index = 0
        while index < texts.count {
            let end = min(index + size, texts.count)
            result.append(Array(texts[index..<end]))
            index = end
        }
        return result
    }
}

// MARK: - 自备密钥（OpenAI 兼容）

/// 走 OpenAI 兼容 `/chat/completions` 的后端。
///
/// 拆成「分块 + 重试」两件事，都是被真实使用暴露出来的：
/// 1. **分块**：一页可能有几十行对白，整批发过去可能顶到上下文上限，
///    结果就是模型丢掉一部分、条数与输入不符而整页失败。按 `chunkSize` 切块
///    逐块翻译再按原顺序拼起来，单块失败只影响该块。
/// 2. **重试**：接口偶发 5xx / 超时。仅对「可重试」的错误重试，
///    4xx（Key 错、参数错）直接抛出——重试只会把同一个错误再撞一遍。
struct DeepSeekTranslator: MangaTranslator {

    let apiKey: String
    let baseURL: String
    let model: String

    private let transport: HTTPTransporting
    private let sleeper: @Sendable (TimeInterval) async throws -> Void
    /// 单次请求最多携带的文本条数。
    private let chunkSize: Int
    /// 单块的最大尝试次数（含首次）。
    private let maxAttempts: Int

    init(
        apiKey: String,
        baseURL: String,
        model: String,
        transport: HTTPTransporting = URLSessionTransport(timeoutSeconds: 60),
        sleeper: @escaping @Sendable (TimeInterval) async throws -> Void = { interval in
            guard interval > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64((interval * 1_000_000_000).rounded()))
        },
        chunkSize: Int = 40,
        maxAttempts: Int = 2
    ) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.model = model
        self.transport = transport
        self.sleeper = sleeper
        self.chunkSize = max(1, chunkSize)
        self.maxAttempts = max(1, maxAttempts)
    }

    // MARK: 主入口

    func translate(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage
    ) async throws -> [String] {
        try await translate(texts, source: source, target: target, context: TranslationContext())
    }

    func translate(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage,
        context: TranslationContext
    ) async throws -> [String] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TranslationError.missingAPIKey }
        guard !texts.isEmpty else { return [] }

        var results: [String] = []
        results.reserveCapacity(texts.count)
        var context = context
        for chunk in Self.chunks(of: texts, size: chunkSize) {
            let translated = try await translateChunk(
                chunk, source: source, target: target, context: context, key: key
            )
            results.append(contentsOf: translated)
            context.previous += zip(chunk, translated).map { DialoguePair(source: $0, translated: $1) }
        }
        guard results.count == texts.count else {
            throw TranslationError.countMismatch(expected: texts.count, got: results.count)
        }
        return results
    }

    /// 把输入切成定长块（保留顺序）。
    static func chunks(of texts: [String], size: Int) -> [[String]] {
        TranslationChunking.chunks(of: texts, size: size)
    }

    // MARK: 单块

    private func translateChunk(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage,
        context: TranslationContext,
        key: String
    ) async throws -> [String] {
        let trimmed = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        let endpoint = trimmed + "/chat/completions"
        // 用项目统一的 URL 校验（只认 http/https 且必须有主机名），
        // 而不是只看 `URL(string:)` 是否返回 nil：新版 Foundation 会把非法字符
        // 百分号编码后照样返回一个相对 URL，那种「看起来成功」的地址发出去只会得到
        // 一个莫名的网络错误。
        guard ModelValidation.isValidURLString(endpoint), let url = URL(string: endpoint) else {
            throw TranslationError.badURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let options = ChatOptions.recommended(forHost: url.host)
        var payload = ChatRequest(
            model: model,
            messages: [
                ChatMessage(role: "system", content: Self.systemPrompt(source: source, target: target, context: context)),
                ChatMessage(role: "user", content: Self.userPrompt(texts: texts)),
            ],
            stream: false,
            temperature: options.temperature,
            reasoning_effort: options.reasoningEffort,
            thinking: options.disablesThinking ? ChatRequest.Thinking(type: "disabled") : nil
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let content: String
        do {
            content = try await send(request)
        } catch TranslationError.http(status: 400, _) {
            // 모델마다 받는 옵션이 달라 거절할 수 있다. 꼭 필요한 값만으로 한 번 더 보낸다.
            try Task.checkCancellation()
            payload.temperature = nil
            payload.reasoning_effort = nil
            payload.thinking = nil
            request.httpBody = try JSONEncoder().encode(payload)
            content = try await send(request)
        }
        return try Self.parseTranslations(content, expected: texts.count)
    }

    /// 发送请求（含可重试错误的重试）。
    private func send(_ request: URLRequest) async throws -> String {
        var lastError: TranslationError = .emptyResponse
        for attempt in 0..<maxAttempts {
            do {
                let (data, response) = try await transport.send(request)
                let status = response.statusCode
                guard (200..<300).contains(status) else {
                    let body = String(data: data, encoding: .utf8) ?? ""
                    let error = TranslationError.http(status: status, body: String(body.prefix(300)))
                    lastError = error
                    guard Self.isRetryable(status: status), attempt < maxAttempts - 1 else { throw error }
                    try await sleeper(Self.backoff(attempt: attempt))
                    continue
                }
                guard let decoded = try? JSONDecoder().decode(ChatResponse.self, from: data),
                      let content = decoded.choices.first?.message.content else {
                    throw TranslationError.emptyResponse
                }
                return content
            } catch let error as TranslationError {
                lastError = error
                throw error
            } catch is CancellationError {
                throw TranslationError.cancelled
            } catch {
                // 传输层错误（超时 / 断连）值得再试一次
                lastError = .cloud((error as NSError).localizedDescription)
                guard attempt < maxAttempts - 1 else { throw lastError }
                try await sleeper(Self.backoff(attempt: attempt))
            }
        }
        throw lastError
    }

    static func isRetryable(status: Int) -> Bool {
        status == 408 || status == 429 || (500...599).contains(status)
    }

    static func backoff(attempt: Int) -> TimeInterval {
        min(4, 0.6 * pow(2, Double(max(0, attempt))))
    }

    // MARK: 提示词

    static func systemPrompt(
        source: TranslationLanguage,
        target: TranslationLanguage,
        context: TranslationContext = TranslationContext()
    ) -> String {
        let base = target == .korean ? koreanPrompt(source: source) : generalPrompt(source: source, target: target)
        return base + reference(context)
    }

    /// 한국어는 높임말과 생략된 주어 때문에 따로 지시한다.
    private static func koreanPrompt(source: TranslationLanguage) -> String {
        let hint: String
        switch source {
        case .japanese: hint = "일본어"
        case .english: hint = "영어"
        case .simplifiedChinese, .traditionalChinese: hint = "중국어"
        case .korean: hint = "한국어"
        case .auto: hint = "자동 판단"
        }
        return """
        당신은 만화를 한국어로 옮기는 전문 번역가입니다. 사용자는 JSON 문자열 배열을 보냅니다. \
        각 항목은 같은 쪽에 있는 말풍선이나 내레이션 하나입니다. 원문 언어: \(hint).
        규칙:
        1. JSON 문자열 배열 하나만 출력합니다. 항목 수와 순서는 입력과 똑같이 하고, 합치거나 나누지 않습니다. 설명이나 코드 블록은 쓰지 않습니다.
        2. 한국 만화책처럼 짧고 자연스러운 입말로 옮깁니다. 직역투를 피하고, 뜻을 더하거나 빼지 않습니다.
        3. 반말과 존댓말은 원문의 말투와 인물 관계에 맞추고, 같은 인물의 말투를 유지합니다.
        4. 일본어에서 생략된 주어는 한국어로도 자연스러우면 생략합니다. 누구인지 확실하지 않으면 지어내지 않습니다.
        5. 이름은 소리 나는 대로 적고 항상 똑같이 씁니다. 의성어·의태어는 한국어 표현으로 바꿉니다.
        6. 원문은 글자 인식 결과라 오타가 있을 수 있습니다. 문맥으로 분명할 때만 바로잡아 옮깁니다.
        7. 항목 순서가 실제 읽는 순서와 다를 수 있으니 쪽 전체를 보고 판단합니다.
        """
    }

    /// 참고 자료. 번역할 글과 섞이지 않게 지시문 끝에 붙인다.
    private static func reference(_ context: TranslationContext) -> String {
        var result = ""
        let glossary = context.glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !glossary.isEmpty {
            result += "\n\n[Glossary: source=translation. Always use these translations.]\n" + glossary
        }
        let previous = context.previous.suffix(TranslationContext.maximumPairs)
        if !previous.isEmpty, let data = try? JSONEncoder().encode(Array(previous)) {
            result += "\n\n[Earlier dialogue, for tone and names only. Do not translate or output it.]\n"
                + String(decoding: data, as: UTF8.self)
        }
        return result
    }

    private static func generalPrompt(source: TranslationLanguage, target: TranslationLanguage) -> String {
        let sourceHint = source.promptName.isEmpty ? L("translation.prompt.autoSource") : source.promptName
        return """
        你是一名资深的漫画本地化译者。用户会给你一个 JSON 字符串数组，每一项是一段漫画对白或旁白。
        请把每一项翻译成\(target.promptName)。源语言为\(sourceHint)。
        要求：
        1. 严格只输出一个 JSON 字符串数组，长度与顺序和输入完全一致；不要输出解释、标题或 Markdown 代码块。
        2. 译文简洁、口语化，符合漫画对白语气，不要逐字硬译。
        3. 拟声词/语气词翻成自然的目标语言表达。
        """
    }

    static func userPrompt(texts: [String]) -> String {
        let data = (try? JSONEncoder().encode(texts)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    // MARK: 解析

    /// 从模型输出里提取 JSON 字符串数组，并校验条数。
    static func parseTranslations(_ content: String, expected: Int) throws -> [String] {
        let cleaned = stripCodeFences(content)
        guard let start = cleaned.firstIndex(of: "["),
              let end = cleaned.lastIndex(of: "]"),
              start <= end else {
            throw TranslationError.emptyResponse
        }
        let json = String(cleaned[start...end])
        guard let data = json.data(using: .utf8) else {
            throw TranslationError.emptyResponse
        }

        var result: [String]?
        if let strings = try? JSONDecoder().decode([String].self, from: data) {
            result = strings
        } else if let any = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            result = any.map { $0 as? String ?? String(describing: $0) }
        }

        guard let translations = result else { throw TranslationError.emptyResponse }
        guard translations.count == expected else {
            throw TranslationError.countMismatch(expected: expected, got: translations.count)
        }
        return translations
    }

    /// 去掉 ```json ... ``` 代码块围栏。
    static func stripCodeFences(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("```") {
            if let newline = value.firstIndex(of: "\n") {
                value = String(value[value.index(after: newline)...])
            }
            if let range = value.range(of: "```", options: .backwards) {
                value = String(value[..<range.lowerBound])
            }
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - OpenAI 兼容请求 / 响应

private struct ChatMessage: Encodable {
    let role: String
    let content: String
}

private struct ChatRequest: Encodable {
    struct Thinking: Encodable { let type: String }

    let model: String
    let messages: [ChatMessage]
    let stream: Bool
    // 아래는 nil 이면 보내지 않는다.
    var temperature: Double?
    var reasoning_effort: String?
    var thinking: Thinking?
}

/// 서비스별 옵션. 번역에는 긴 "생각"이 필요 없고 느려지기만 하므로 끄거나 가장 낮춘다.
struct ChatOptions: Equatable {
    var temperature: Double?
    var reasoningEffort: String?
    var disablesThinking = false

    static func recommended(forHost host: String?) -> ChatOptions {
        switch host?.lowercased() {
        case "api.deepseek.com":
            // 1.3 은 DeepSeek 문서의 번역 권장값.
            return ChatOptions(temperature: 1.3, disablesThinking: true)
        case "generativelanguage.googleapis.com":
            // Gemini 3 부터는 완전히 끌 수 없다.
            return ChatOptions(reasoningEffort: "minimal")
        case "api.openai.com":
            return ChatOptions(reasoningEffort: "none")
        default:
            return ChatOptions(temperature: 1.1)
        }
    }
}

private struct ChatResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable { let content: String? }
        let message: Message
    }
    let choices: [Choice]
}
