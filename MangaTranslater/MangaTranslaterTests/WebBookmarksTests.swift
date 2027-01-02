//
//  WebBookmarksTests.swift
//  MangaTranslaterTests
//
//  추가(2027-01): 웹 탭 북마크 저장 규칙.
//

import Foundation
import Testing
@testable import MangaTranslater

@Suite("웹 북마크")
@MainActor
struct WebBookmarksTests {

    private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "WebBookmarksTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private static func url(_ text: String) -> URL? { URL(string: text) }

    @Test("추가한 북마크는 앱을 다시 켜도 남고, 한 번 더 누르면 빠진다")
    func toggleAndReload() throws {
        try Self.withDefaults { defaults in
            let first = WebBookmarks(defaults: defaults)
            first.toggle(Self.url("https://a.test/m/1"), title: "  1화 ")
            first.toggle(Self.url("https://a.test/m/2"), title: "")

            let second = WebBookmarks(defaults: defaults)
            #expect(second.items.map(\.title) == ["a.test", "1화"])
            #expect(second.contains(Self.url("https://a.test/m/1#page3")))

            second.toggle(Self.url("https://a.test/m/1"), title: "1화")
            #expect(WebBookmarks(defaults: defaults).items.map(\.address) == ["https://a.test/m/2"])
        }
    }

    @Test("로그인 정보는 저장하지 않고, 웹 주소가 아니면 저장하지 않는다")
    func storesOnlySafeAddresses() throws {
        try Self.withDefaults { defaults in
            let bookmarks = WebBookmarks(defaults: defaults)
            bookmarks.toggle(Self.url("https://me:pw@a.test/m?token=abc"), title: "x")
            #expect(bookmarks.items.map(\.address) == ["https://a.test/m"])
            bookmarks.toggle(Self.url("about:blank"), title: "x")
            bookmarks.toggle(nil, title: "x")
            #expect(bookmarks.items.count == 1)
        }
    }

    @Test("# 뒤로 화를 구분하는 사이트는 화마다 따로 저장한다")
    func keepsHashRoutes() throws {
        try Self.withDefaults { defaults in
            let bookmarks = WebBookmarks(defaults: defaults)
            bookmarks.toggle(Self.url("https://a.test/#/chapter/1"), title: "1")
            bookmarks.toggle(Self.url("https://a.test/#/chapter/2"), title: "2")
            #expect(bookmarks.items.map(\.address) == ["https://a.test/#/chapter/2", "https://a.test/#/chapter/1"])
            bookmarks.toggle(Self.url("https://b.test/#/in/3?token=abc"), title: "b")
            #expect(bookmarks.items.first?.address == "https://b.test/#/in/3")
            bookmarks.toggle(Self.url("https://c.test/#/token=abc"), title: "c")
            #expect(bookmarks.items.first?.address == "https://c.test/")
        }
    }

    @Test("이름 바꾸기·순서 바꾸기·지우기")
    func edit() throws {
        try Self.withDefaults { defaults in
            let bookmarks = WebBookmarks(defaults: defaults)
            for name in ["c", "b", "a"] { bookmarks.toggle(Self.url("https://a.test/\(name)"), title: name) }
            bookmarks.move(from: IndexSet(integer: 0), to: 3)
            #expect(bookmarks.items.map(\.title) == ["b", "c", "a"])
            bookmarks.move(from: IndexSet(integer: 2), to: 0)
            #expect(bookmarks.items.map(\.title) == ["a", "b", "c"])
            bookmarks.rename(bookmarks.items[1], to: " 새 이름 ")
            bookmarks.rename(bookmarks.items[2], to: "  ")
            bookmarks.remove(at: IndexSet(integer: 0))
            #expect(WebBookmarks(defaults: defaults).items.map(\.title) == ["새 이름", "c"])
        }
    }
}
