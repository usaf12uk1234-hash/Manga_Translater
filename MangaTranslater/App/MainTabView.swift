//
//  MainTabView.swift
//  MangaTranslater
//
//  主信息架构：书架 / 浏览 / 网页 / 下载 / 设置。
//  수정(2026-12, 원본 aca5576 대비): 웹 브라우저 탭 추가.
//

import SwiftUI

struct MainTabView: View {

    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        TabView {
            LibraryView()
                .tabItem {
                    Label(L("tab.library"), systemImage: "books.vertical")
                }

            BrowseView()
                .tabItem {
                    Label(L("tab.browse"), systemImage: "square.grid.2x2")
                }

            WebReaderView()
                .tabItem {
                    Label(L("tab.web"), systemImage: "globe")
                }

            DownloadsView()
                .tabItem {
                    Label(L("tab.downloads"), systemImage: "arrow.down.circle")
                }

            SettingsView()
                .tabItem {
                    Label(L("tab.settings"), systemImage: "gearshape")
                }
        }
    }
}

#Preview {
    MainTabView()
        .environment(AppEnvironment.makeDefault())
}
