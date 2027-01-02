//
//  WebReaderView.swift
//  MangaTranslater
//
//  추가(2026-12): 웹 브라우저 탭.
//

import SwiftUI
import WebKit
import Translation

struct WebReaderView: View {

    @Environment(AppEnvironment.self) private var environment

    @State private var model: WebReaderModel?
    @State private var address = ""
    @State private var isConfirmingClear = false
    @State private var isClearing = false
    @State private var isOnScreen = false
    @State private var isEditingBlockList = false
    @State private var isShowingBookmarks = false
    @State private var bookmarks = WebBookmarks()
    @FocusState private var isEditingAddress: Bool

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            isOnScreen = true
            let model = self.model ?? environment.makeWebReaderModel()
            self.model = model
            Task { if isOnScreen { await model.appear() } }
        }
        .onDisappear {
            isOnScreen = false
            model?.disappear()
        }
        .translationTask(model?.appleBridge.configuration) { session in
            guard let model else { return }
            await model.appleBridge.run(session: session)
        }
    }

    private func content(_ model: WebReaderModel) -> some View {
        VStack(spacing: 0) {
            addressBar(model)
            if model.isLoading {
                ProgressView(value: min(max(model.progress, 0), 1)).progressViewStyle(.linear)
            }
            if let blocked = model.blocked { blockedBanner(blocked, model) }
            if model.isPickingAds { pickingBanner(model) }
            ZStack {
                WebReaderContainer(webView: model.webView).id(ObjectIdentifier(model.webView))
                if model.pageURL == nil, !model.isLoading { startPage }
                if model.isPickingAds {
                    AdPickingCover(scrollView: model.webView.scrollView) { model.pickAd(at: $0) }
                }
            }
            toolbar(model)
        }
        .onChange(of: model.pageURL) { _, url in
            if !isEditingAddress { address = url?.absoluteString ?? "" }
        }
        .onChange(of: isEditingAddress) { _, isEditing in
            if !isEditing { address = model.pageURL?.absoluteString ?? address }
        }
        .alert(L("common.notice"), isPresented: Binding(
            get: { model.message != nil },
            set: { if !$0 { model.message = nil } }
        )) {
            Button(L("common.ok")) {}
        } message: {
            Text(model.message ?? "")
        }
        .confirmationDialog(L("web.clearData"), isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button(L("web.clearData.confirm"), role: .destructive) { clearBrowsingData(model) }
            Button(L("common.cancel"), role: .cancel) {}
        } message: {
            Text(L("web.clearData.message"))
        }
        .sheet(isPresented: $isEditingBlockList) {
            BlockedAddressList(
                adBlocker: model.adBlocker,
                blocksAds: model.blocksAds,
                canPick: model.pageURL != nil,
                onPick: { model.startPickingAds() },
                onChanged: { model.reloadForBlockList() }
            )
        }
        .sheet(isPresented: $isShowingBookmarks) {
            WebBookmarkList(bookmarks: bookmarks) { model.open($0.address) }
        }
        .disabled(isClearing)
    }

    private func clearBrowsingData(_ model: WebReaderModel) {
        isClearing = true
        Task {
            await model.clearBrowsingData()
            let fresh = environment.makeWebReaderModel()
            self.model = fresh
            address = ""
            isClearing = false
            // 지우는 사이 다른 탭으로 갔으면 돌아올 때 시작한다.
            if isOnScreen { await fresh.appear() }
        }
    }

    private func addressBar(_ model: WebReaderModel) -> some View {
        HStack(spacing: 12) {
            Button { isShowingBookmarks = true } label: { Image(systemName: "book") }
                .accessibilityLabel(L("web.bookmarks"))
            TextField(L("web.address"), text: $address)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($isEditingAddress)
                .onSubmit {
                    model.open(address)
                    isEditingAddress = false
                }
            if isEditingAddress, !address.isEmpty {
                Button { address = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L("web.clear"))
            } else {
                let isSaved = bookmarks.contains(model.pageURL)
                Button { bookmarks.toggle(model.pageURL, title: model.webView.title) } label: {
                    Image(systemName: isSaved ? "star.fill" : "star")
                }
                .disabled(model.pageURL == nil || model.isLoading)
                .accessibilityLabel(L(isSaved ? "web.bookmarks.remove" : "web.bookmarks.add"))
                Button { model.reloadOrStop() } label: {
                    Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                }
                .disabled(model.pageURL == nil)
                .accessibilityLabel(L(model.isLoading ? "web.stop" : "web.reload"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private func blockedBanner(_ blocked: WebReaderModel.BlockedNavigation, _ model: WebReaderModel) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("web.blocked")).font(.caption.bold())
                Text(blocked.url.host ?? blocked.url.absoluteString)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if WebAddress.isWeb(blocked.url), AdBlockRules.customAddress(from: blocked.url.host ?? "") != nil {
                Button(L("web.blockList.always")) { model.alwaysBlock(blocked) }.font(.caption)
            }
            Button(L("web.openAnyway")) { model.openBlocked() }.font(.caption)
            Button { model.dismissBlocked() } label: { Image(systemName: "xmark") }
                .font(.caption)
                .accessibilityLabel(L("web.dismiss"))
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func pickingBanner(_ model: WebReaderModel) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("web.pick.title")).font(.caption.bold())
                if let last = model.pickedAds.last {
                    Text(last == .failed ? L("web.pick.once") : L("web.pick.saved"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(L("web.pick.undo")) { model.undoPickedAd() }
                .font(.caption)
                .disabled(model.pickedAds.isEmpty || model.isHandlingPick)
            Button(L("web.pick.done")) { model.stopPickingAds() }
                .font(.caption.bold())
                .disabled(model.isHandlingPick)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var startPage: some View {
        ContentUnavailableView(
            L("web.start.title"),
            systemImage: "globe",
            description: Text(L("web.start.message"))
        )
        .background(Color(.systemBackground))
    }

    private func toolbar(_ model: WebReaderModel) -> some View {
        HStack {
            Button { model.goBack() } label: { Image(systemName: "chevron.backward") }
                .disabled(!model.canGoBack)
                .accessibilityLabel(L("web.back"))
            Spacer()
            Button { model.goForward() } label: { Image(systemName: "chevron.forward") }
                .disabled(!model.canGoForward)
                .accessibilityLabel(L("web.forward"))
            Spacer()
            toggle(
                L("web.translate"),
                systemImage: model.translatesImages ? "character.bubble.fill" : "character.bubble",
                status: translationStatus(model),
                isOn: model.translatesImages
            ) { model.setTranslatesImages(!model.translatesImages) }
            Spacer()
            toggle(
                L("web.adblock"),
                systemImage: model.blocksAds ? "shield.fill" : "shield.slash",
                status: adBlockStatus(model),
                isOn: model.blocksAds
            ) { model.setBlocksAds(!model.blocksAds) }
            Spacer()
            Button { isEditingBlockList = true } label: { Image(systemName: "hand.raised") }
                .accessibilityLabel(L("web.blockList"))
            Spacer()
            Button { isConfirmingClear = true } label: { Image(systemName: "trash") }
                .accessibilityLabel(L("web.clearData"))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func toggle(
        _ title: String, systemImage: String, status: String, isOn: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: systemImage)
                Text(status).font(.caption2).lineLimit(1)
            }
        }
        .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
        .accessibilityLabel(title)
        .accessibilityValue(status)
    }

    private func translationStatus(_ model: WebReaderModel) -> String {
        guard model.translatesImages else { return L("web.translate.off") }
        if model.isTranslating { return L("web.translate.working") }
        guard model.translatedCount > 0 else { return L("web.translate.on") }
        return String(format: L("web.translate.count"), model.translatedCount)
    }

    private func adBlockStatus(_ model: WebReaderModel) -> String {
        guard model.blocksAds else { return L("web.adblock.off") }
        switch model.adBlocker.state {
        case .preparing: return L("web.adblock.preparing")
        case .ready: return L("web.adblock.on")
        case .basicOnly: return L("web.adblock.basic")
        }
    }
}

/// 지울 광고를 고르는 동안 웹 화면을 덮는 막. 광고가 눌려 다른 사이트로 넘어가지 않게 한다.
private struct AdPickingCover: View {

    let scrollView: UIScrollView
    let onTap: (CGPoint) -> Void

    /// 끌기 시작할 때의 위치. 막이 손가락을 받으므로 아래 화면을 대신 움직인다.
    @State private var startOffset: CGFloat?

    var body: some View {
        Color.accentColor.opacity(0.12)
            .contentShape(Rectangle())
            .onTapGesture(count: 1, coordinateSpace: .local) { point in onTap(point) }
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        let start = startOffset ?? scrollView.contentOffset.y
                        startOffset = start
                        let inset = scrollView.adjustedContentInset
                        let lowest = -inset.top
                        let highest = max(lowest, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
                        scrollView.contentOffset.y = min(max(start - value.translation.height, lowest), highest)
                    }
                    .onEnded { _ in startOffset = nil }
            )
    }
}

/// 모델이 가진 WKWebView 를 그대로 보여 준다. 새로 만들면 페이지가 처음부터 다시 열린다.
private struct WebReaderContainer: UIViewRepresentable {

    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
