//
//  TranslationModels.swift
//  MangaTranslater
//
//  页内翻译 —— 数据模型与缓存键。
//
//  流程：页图 → Vision OCR（含位置/方向）→ 翻译后端 → 排版合成 → 带译文的整页图。
//
//  与旧工程的差别（《开发手册》附录 B）：
//  - 缓存键从 `(gid, page)` 泛化为 `(sourceID, mangaURL, page)`——本项目没有 gid，
//    作品的稳定标识是「来源 + 作品地址」，阅读器只知道这三样。
//  - 수정(2026-12, 원본 aca5576 대비): 말풍선으로 묶기 전의 줄 상자 sourceBoxes 추가,
//    캐시 키에 화·언어·엔진(variant) 추가.
//  - 平台图像类型统一为 `UIImage`（只支持 iOS 18+，不再需要 AppKit 分支）。
//

import Foundation
import CoreGraphics
import UIKit
import AppCore
import ComicDownload

// MARK: - 平台图像

/// 平台图像类型。App 只跑 iOS，这里统一到 `UIImage`。
///
/// 保留这个别名而不是到处写 `UIImage`：排版与 OCR 的代码来自跨平台实现，
/// 保留别名可以让「平台相关」只在一处出现。
typealias PlatformImage = UIImage

// MARK: - 识别结果

/// 一行被识别出来的原文（含位置与方向）。
struct MangaTextLine: Identifiable, Sendable, Equatable, Codable {
    let id: UUID
    /// 识别出的原文。
    var text: String
    /// Vision 归一化坐标（原点在**左下角**，取值 0~1）。
    var boundingBox: CGRect
    /// 是否竖排（日漫常见）。
    var isVertical: Bool
    /// Vision 置信度（0~1，用于多策略合并时择优）。
    var confidence: Float
    /// 여러 줄을 묶은 경우 원래 줄들의 상자. nil 이면 `boundingBox` 하나.
    var sourceBoxes: [CGRect]?

    init(
        id: UUID = UUID(),
        text: String,
        boundingBox: CGRect,
        isVertical: Bool,
        confidence: Float = 1,
        sourceBoxes: [CGRect]? = nil
    ) {
        self.id = id
        self.text = text
        self.boundingBox = boundingBox
        self.isVertical = isVertical
        self.confidence = confidence
        self.sourceBoxes = sourceBoxes
    }
}

/// 翻译并排版后的一条内容（供渲染层与缓存清单使用）。
struct MangaTranslatedLine: Identifiable, Sendable, Equatable, Codable {
    let id: UUID
    /// 原文。
    var source: String
    /// 译文。
    var translated: String
    /// Vision 归一化坐标（原点左下）。
    var boundingBox: CGRect
    /// 是否竖排。
    var isVertical: Bool
    /// 지워야 할 원문 줄들의 상자. nil 이면 `boundingBox` 하나.
    var sourceBoxes: [CGRect]?

    init(
        id: UUID = UUID(),
        source: String,
        translated: String,
        boundingBox: CGRect,
        isVertical: Bool,
        sourceBoxes: [CGRect]? = nil
    ) {
        self.id = id
        self.source = source
        self.translated = translated
        self.boundingBox = boundingBox
        self.isVertical = isVertical
        self.sourceBoxes = sourceBoxes
    }
}

// MARK: - 阶段

/// 翻译阶段 —— 驱动阅读器里的进度浮层。
enum TranslationStage: Equatable, Sendable {
    case idle
    case recognizing
    case translating
    case rendering
    case done
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .recognizing, .translating, .rendering: return true
        case .idle, .done, .failed: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return ""
        case .recognizing: return L("translation.stage.recognizing")
        case .translating: return L("translation.stage.translating")
        case .rendering: return L("translation.stage.rendering")
        case .done: return L("translation.stage.done")
        case .failed(let message): return message
        }
    }
}

// MARK: - 앞 대사

/// 원문과 번역 한 쌍. 말투와 이름을 이어 가도록 다음 번역에 참고로 보낸다.
struct DialoguePair: Sendable, Equatable, Codable {
    let source: String
    let translated: String
}

/// 번역할 글 말고 함께 알려 주는 것.
struct TranslationContext: Sendable, Equatable {
    /// 참고로 보내는 앞 대사 수. 쪽마다 다시 보내므로 요금과 속도를 생각해 제한한다.
    static let maximumPairs = 12

    var previous: [DialoguePair] = []
    var glossary = ""
}

extension TranslationLanguage {
    /// 한국어·영어는 세로로 쓰면 읽기 어려워 말풍선 안에 가로로 놓는다.
    var usesHorizontalLayout: Bool { self == .korean || self == .english }
}

extension AppSettings {
    /// 같은 번역 방식 안에서 결과를 바꾸는 것(모델, 품질). 방식끼리 비교할 수 있게 저장본을 나눈다.
    var translationEngine: String {
        guard targetLanguage.usesHorizontalLayout else { return modelName }
        // 그리는 방식을 바꾸면 숫자를 올려 예전 그림 대신 새로 만들게 한다.
        let layout = keepsSoundEffects ? "r2" : "r2+effects"
        return modelName.isEmpty ? layout : modelName + "+" + layout
    }

    private var modelName: String {
        switch translationBackend {
        case .appleOnDevice:
            // 예전 iOS 에서는 설정과 상관없이 같은 모델을 쓴다.
            if #available(iOS 26.4, *), usesHighQualityOnDevice { return "high" }
            return ""
        case .bringYourOwnKey:
            let address = deepSeekBaseURL.hasSuffix("/") ? String(deepSeekBaseURL.dropLast()) : deepSeekBaseURL
            return address + "#" + deepSeekModel
        case .cloudService: return ""
        }
    }
}

// MARK: - 缓存键

/// 译文缓存键：**来源 + 作品地址 + 页号**。
///
/// 为什么不用 `Manga.id`：`Manga.id` 就是 `<sourceID>|<url>`，
/// 展开成三段可以避免「先把 id 拆开再比较」这种容易出错的写法，
/// 也让缓存清单文件里的字段名自带含义、便于人工排查。
struct PageTranslationKey: Hashable, Sendable, CustomStringConvertible {
    let sourceID: SourceID
    let mangaURL: String
    /// 从 0 开始的页序号。
    let page: Int
    /// 같은 쪽 번호라도 결과가 달라지는 조건(화, 원문·번역 언어, 엔진).
    /// 이것이 없으면 2화 1쪽에 1화 1쪽의 번역이 나온다.
    let variant: String

    init(sourceID: SourceID, mangaURL: String, page: Int, variant: String = "") {
        self.sourceID = sourceID
        self.mangaURL = mangaURL
        self.page = max(0, page)
        self.variant = variant
    }

    init(
        manga: Manga,
        chapterID: String,
        page: Int,
        source: TranslationLanguage,
        target: TranslationLanguage,
        backend: TranslationBackend,
        engine: String = ""
    ) {
        self.init(
            sourceID: manga.sourceID,
            mangaURL: manga.url,
            page: page,
            variant: [
                source.rawValue, target.rawValue,
                backend.rawValue + (engine.isEmpty ? "" : "+" + engine), chapterID,
            ].joined(separator: "|")
        )
    }

    var description: String {
        "\(sourceID.rawValue)|\(mangaURL)|\(page)" + (variant.isEmpty ? "" : "|\(variant)")
    }

    /// 译文缓存目录名（作品粒度）。
    ///
    /// 主键里含 `/` 与 `:`（因为含 URL），直接当目录名会有路径穿越风险；
    /// 统一走 `FileNameSanitizer`（可读部分 + 稳定哈希）转成安全片段。
    ///
    /// 缓存按「作品一个目录、页号作文件名」组织，于是「删掉某作品的译文」
    /// 就是删一个目录，不需要扫描全部文件再逐个比对主键。
    var mangaStem: String {
        FileNameSanitizer.segment("\(sourceID.rawValue)|\(mangaURL)")
    }

    /// 页在缓存目录里的文件名（不含扩展名）。
    var pageFileName: String {
        variant.isEmpty ? String(page) : "\(page)-\(FileNameSanitizer.segment(variant))"
    }
}
