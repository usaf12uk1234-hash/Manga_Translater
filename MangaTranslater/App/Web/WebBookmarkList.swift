//
//  WebBookmarkList.swift
//  MangaTranslater
//
//  추가(2027-01): 웹 탭 북마크 목록.
//

import SwiftUI

struct WebBookmarkList: View {

    let bookmarks: WebBookmarks
    let onOpen: (WebBookmark) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var renaming: WebBookmark?
    @State private var newTitle = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(bookmarks.items) { bookmark in
                    Button {
                        onOpen(bookmark)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bookmark.title).foregroundStyle(Color.primary).lineLimit(2)
                            Text(bookmark.address)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button(L("web.bookmarks.rename")) {
                            newTitle = bookmark.title
                            renaming = bookmark
                        }
                    }
                }
                .onDelete { bookmarks.remove(at: $0) }
                .onMove { bookmarks.move(from: $0, to: $1) }
            }
            .overlay {
                if bookmarks.items.isEmpty {
                    ContentUnavailableView(
                        L("web.bookmarks.empty"),
                        systemImage: "star",
                        description: Text(L("web.bookmarks.emptyMessage"))
                    )
                }
            }
            .navigationTitle(L("web.bookmarks"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !bookmarks.items.isEmpty { EditButton() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("web.dismiss")) { dismiss() }
                }
            }
            .alert(L("web.bookmarks.rename"), isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            ), presenting: renaming) { bookmark in
                TextField(L("web.bookmarks.rename"), text: $newTitle)
                Button(L("common.ok")) { bookmarks.rename(bookmark, to: newTitle) }
                Button(L("common.cancel"), role: .cancel) {}
            }
        }
    }
}
