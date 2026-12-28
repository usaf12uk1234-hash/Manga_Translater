//
//  AdBlocker.swift
//  MangaTranslater
//
//  추가(2026-12): 광고 차단 목록을 내려받아 WebKit 규칙으로 만들고 보관한다.
//
//  목록 원문은 앱에 넣지 않고 각 배포처에서 직접 받는다(목록마다 라이선스가 다르다).
//  받지 못하면 전에 만든 규칙을, 그것도 없으면 `AdBlockRules.builtInHosts` 만 쓴다.
//

import Foundation
import Observation
import WebKit
import AppCore

@MainActor
@Observable
final class AdBlocker {

    struct Source: Sendable {
        let id: String
        let url: URL
    }

    nonisolated static let sources: [Source] = [
        ("easylist", "https://easylist.to/easylist/easylist.txt"),
        ("listkr", "https://cdn.jsdelivr.net/npm/@list-kr/filterslists@latest/dist/filterslist-uBlockOrigin.txt"),
        ("japanese", "https://filters.adtidy.org/extension/ublock/filters/7.txt"),
    ].compactMap { id, address in URL(string: address).map { Source(id: id, url: $0) } }

    enum State: Equatable {
        case preparing
        /// 내려받은 목록까지 적용됨.
        case ready
        /// 기본 도메인만 적용됨.
        case basicOnly
    }

    private(set) var state: State = .preparing

    /// 변환 방법이 바뀌면 올린다. 예전 규칙을 다시 쓰지 않게 된다.
    private static let version = 1
    private static let prefix = "mt-adblock-"
    private static let updatedKey = "webReader.adBlock.updatedAt.v\(version)"
    private static let refreshInterval: TimeInterval = 4 * 24 * 3600

    @ObservationIgnored private var lists: [String: WKContentRuleList] = [:]
    @ObservationIgnored private var preparation: Task<Void, Never>?
    /// 적용할 규칙이 바뀌었을 때.
    @ObservationIgnored var onChange: (() -> Void)?

    var ruleLists: [WKContentRuleList] { Array(lists.values) }

    /// 기본 규칙과 저장된 규칙이 준비되면 돌아온다. 새 목록 받기는 뒤에서 이어진다.
    func prepare() async {
        if let preparation { return await preparation.value }
        let task = Task { await loadStored() }
        preparation = task
        await task.value
        Task { await refreshIfNeeded() }
    }

    private func loadStored() async {
        let basic = Self.prefix + "v\(Self.version)-basic"
        if let list = await Self.compile(AdBlockRules.builtIn(), identifier: basic) { lists[basic] = list }
        for identifier in await Self.storedIdentifiers() where identifier != basic {
            guard identifier.hasPrefix(Self.prefix + "v\(Self.version)-") else {
                if identifier.hasPrefix(Self.prefix) { await Self.remove(identifier) }
                continue
            }
            if let list = await Self.lookUp(identifier) { lists[identifier] = list }
        }
        state = lists.count > 1 ? .ready : .preparing
        onChange?()
    }

    private func refreshIfNeeded() async {
        let updated = UserDefaults.standard.double(forKey: Self.updatedKey)
        if state == .ready, Date().timeIntervalSince1970 - updated < Self.refreshInterval { return }
        var failures = 0
        for source in Self.sources {
            if await refresh(source) == false { failures += 1 }
        }
        state = lists.count > 1 ? .ready : .basicOnly
        if failures == 0 {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.updatedKey)
        }
        onChange?()
    }

    private func refresh(_ source: Source) async -> Bool {
        guard let converted = await Self.download(source) else { return false }
        let base = Self.prefix + "v\(Self.version)-\(source.id)-"
        var fresh: [String: WKContentRuleList] = [:]
        var broken = 0
        for (kind, chunks) in [("net", converted.network), ("css", converted.cosmetic)] {
            for (index, chunk) in chunks.enumerated() {
                let identifier = base + "\(kind)-\(index)"
                if let list = await Self.compile(chunk, identifier: identifier) {
                    fresh[identifier] = list
                } else {
                    broken += 1
                }
            }
        }
        diag("광고차단: \(source.id) 주소=\(converted.networkCount) 숨김=\(converted.cosmeticCount) 실패묶음=\(broken)")
        guard !fresh.isEmpty else { return false }
        for old in lists.keys where old.hasPrefix(base) && fresh[old] == nil {
            lists[old] = nil
            await Self.remove(old)
        }
        lists.merge(fresh) { $1 }
        return broken == 0
    }

    nonisolated static func download(_ source: Source) async -> AdBlockRules.Converted? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: source.url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            return await Task.detached(priority: .utility) {
                let converted = AdBlockRules.convert(text)
                // 안내 페이지 같은 엉뚱한 응답으로 기존 규칙을 덮어쓰지 않는다.
                return converted.networkCount + converted.cosmeticCount >= 100 ? converted : nil
            }.value
        } catch {
            return nil
        }
    }

    // MARK: - WebKit 저장소

    static func compile(_ json: String, identifier: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { list, error in
                if let error { diag("광고차단: \(identifier) 규칙 만들기 실패 \(error.localizedDescription)") }
                continuation.resume(returning: list)
            }
        }
    }

    private static func lookUp(_ identifier: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    private static func storedIdentifiers() async -> [String] {
        await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().getAvailableContentRuleListIdentifiers { identifiers in
                continuation.resume(returning: identifiers ?? [])
            }
        }
    }

    private static func remove(_ identifier: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            WKContentRuleListStore.default().removeContentRuleList(forIdentifier: identifier) { _ in
                continuation.resume()
            }
        }
    }
}
