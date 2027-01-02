//
//  WebBookmarks.swift
//  MangaTranslater
//
//  추가(2027-01): 웹 탭 북마크. 사용자가 직접 저장한 것이므로 방문 기록을 지워도 남는다.
//

import Foundation
import Observation

struct WebBookmark: Codable, Equatable, Identifiable {
    /// 로그인 정보를 뺀 주소(`WebAddress.storable`). 같은 주소는 하나만 둔다.
    let address: String
    var title: String

    var id: String { address }
}

@MainActor
@Observable
final class WebBookmarks {

    private(set) var items: [WebBookmark]

    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "webReader.bookmarks"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([WebBookmark].self, from: $0) } ?? []
    }

    func contains(_ url: URL?) -> Bool {
        guard let address = url.flatMap(Self.address) else { return false }
        return items.contains { $0.address == address }
    }

    /// 없으면 맨 위에 더하고, 있으면 뺀다.
    func toggle(_ url: URL?, title: String?) {
        guard let url, let address = Self.address(of: url) else { return }
        if contains(url) {
            items.removeAll { $0.address == address }
        } else {
            items.insert(WebBookmark(address: address, title: Self.name(title) ?? url.host ?? address), at: 0)
        }
        save()
    }

    /// 빈 이름이면 바꾸지 않는다.
    func rename(_ bookmark: WebBookmark, to title: String) {
        guard let name = Self.name(title), let index = items.firstIndex(where: { $0.id == bookmark.id }) else { return }
        items[index].title = name
        save()
    }

    func remove(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) { items.remove(at: index) }
        save()
    }

    func move(from offsets: IndexSet, to destination: Int) {
        let moved = offsets.map { items[$0] }
        let target = destination - offsets.filter { $0 < destination }.count
        for index in offsets.sorted(by: >) { items.remove(at: index) }
        items.insert(contentsOf: moved, at: target)
        save()
    }

    /// `#` 뒤로 화를 구분하는 사이트(`#/chapter/2`)만 그 부분을 남긴다. `?` 뒤와 값이 든 것은 로그인 정보일 수 있어 뺀다.
    private static func address(of url: URL) -> String? {
        guard let base = WebAddress.storable(url) else { return nil }
        let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment ?? ""
        let route = fragment.prefix { $0 != "?" }
        guard route.hasPrefix("/") || route.hasPrefix("!/"), !route.contains("=") else { return base }
        return base + "#" + route
    }

    private static func name(_ title: String?) -> String? {
        let trimmed = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(200))
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.key) }
    }
}
