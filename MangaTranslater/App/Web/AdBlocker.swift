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
    /// 사용자가 직접 넣은 차단 주소. 넣은 순서대로.
    private(set) var customAddresses: [String]

    /// 변환 방법이 바뀌면 올린다. 예전 규칙을 다시 쓰지 않게 된다.
    private static let version = 1
    private static let prefix = "mt-adblock-"
    private static let updatedKey = "webReader.adBlock.updatedAt.v\(version)"
    private static let refreshInterval: TimeInterval = 4 * 24 * 3600

    @ObservationIgnored private var lists: [String: WKContentRuleList] = [:]
    @ObservationIgnored private var preparation: Task<Void, Never>?
    /// 적용할 규칙이 바뀌었을 때.
    @ObservationIgnored var onChange: (() -> Void)?

    /// 직접 넣은 주소의 규칙. `lists` 의 개수로 상태를 정하므로 섞지 않는다.
    @ObservationIgnored private var customList: WKContentRuleList?
    @ObservationIgnored private var lastEdit: Task<Bool, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    private static let customKey = "webReader.adBlock.custom"
    private static let customIdentifier = "mt-userblock"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        customAddresses = defaults.stringArray(forKey: Self.customKey) ?? []
    }

    var ruleLists: [WKContentRuleList] { Array(lists.values) + (customList.map { [$0] } ?? []) }

    // MARK: - 직접 넣은 주소

    /// - Returns: 막을 수 있는 주소가 아니면 false.
    func block(_ input: String) async -> Bool {
        guard let address = AdBlockRules.customAddress(from: input) else { return false }
        return await edit { $0.contains(address) ? $0 : $0 + [address] }
    }

    enum HideResult: Equatable {
        case failed
        case alreadyHidden
        /// 새로 넣은 항목. 되돌릴 때 이것만 지운다.
        case added(String)
    }

    /// 화면에서 눌러 지운 광고를 다음에도 숨긴다.
    /// - Parameter isWanted: 규칙을 만든 뒤 다시 묻는다. false 면 저장하지 않는다.
    func hide(
        host: String, selector: String, isWanted: @escaping @MainActor () -> Bool = { true }
    ) async -> HideResult {
        guard let entry = AdBlockRules.hiddenEntry(host: host, selector: selector) else { return .failed }
        await waitForEdits()
        if customAddresses.contains(entry) { return .alreadyHidden }
        let isAdded = await edit(isWanted: isWanted) { $0.contains(entry) ? $0 : $0 + [entry] }
        return isAdded ? .added(entry) : .failed
    }

    /// - Returns: 규칙을 다시 만들지 못해 그대로 남았으면 false.
    @discardableResult
    func unblock(_ address: String) async -> Bool {
        await edit { $0.filter { $0 != address } }
    }

    /// 진행 중인 추가·삭제가 규칙에 반영될 때까지 기다린다.
    func waitForEdits() async { _ = await lastEdit?.value }

    /// 한 번에 하나씩 처리한다. 규칙을 만들지 못하면 목록과 이전 규칙을 그대로 둔다.
    private func edit(
        isWanted: @escaping @MainActor () -> Bool = { true },
        _ change: @escaping @MainActor ([String]) -> [String]
    ) async -> Bool {
        let previous = lastEdit
        let task = Task { @MainActor () -> Bool in
            _ = await previous?.value
            let addresses = change(customAddresses)
            guard addresses != customAddresses || customList == nil else { return true }
            var list: WKContentRuleList?
            if !addresses.isEmpty {
                list = await Self.compile(AdBlockRules.custom(addresses), identifier: Self.customIdentifier)
                if list == nil { return false }
            }
            guard isWanted() else { return false }
            customList = list
            if addresses != customAddresses {
                customAddresses = addresses
                defaults.set(addresses, forKey: Self.customKey)
            }
            onChange?()
            return true
        }
        lastEdit = task
        return await task.value
    }

    /// 기본 규칙과 저장된 규칙이 준비되면 돌아온다. 새 목록 받기는 뒤에서 이어진다.
    func prepare() async {
        if let preparation { return await preparation.value }
        let task = Task { await loadStored() }
        preparation = task
        await task.value
        Task { await refreshIfNeeded() }
    }

    private func loadStored() async {
        _ = await edit { $0 }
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
