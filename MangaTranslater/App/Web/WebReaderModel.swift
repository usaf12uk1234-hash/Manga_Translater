//
//  WebReaderModel.swift
//  MangaTranslater
//
//  추가(2026-12): 앱 안 웹 브라우저. 웹 만화 그림을 그 자리에서 번역한 그림으로 바꾼다.
//
//  한 번에 한 장만 처리한다(애플 번역은 동시 요청을 받지 않고, Vision 병렬 실행도 제한이 있다).
//

import Foundation
import Observation
import UIKit
import WebKit
import AppCore

@MainActor
@Observable
final class WebReaderModel: NSObject {

    /// 막은 이동. 사용자가 원하면 열 수 있다.
    struct BlockedNavigation: Equatable {
        let url: URL
    }

    // MARK: 화면 상태

    private(set) var pageURL: URL?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var progress = 0.0
    private(set) var isTranslating = false
    private(set) var translatedCount = 0
    private(set) var blocked: BlockedNavigation?
    var message: String?
    /// 지울 광고를 누르기를 기다리는 중인지.
    private(set) var isPickingAds = false
    /// 누른 광고를 처리하거나 되돌리는 중. 끝날 때까지 다음 누르기를 받지 않는다.
    private(set) var isHandlingPick = false
    /// 이번에 지운 광고. `failed` 는 저장하지 못해 지금만 숨긴 것이다.
    private(set) var pickedAds: [AdBlocker.HideResult] = []
    /// 고르는 동안 미뤄 둔 새로고침.
    @ObservationIgnored private var reloadsAfterPicking = false

    private(set) var translatesImages: Bool
    private(set) var blocksAds: Bool

    let webView: WKWebView
    let adBlocker = AdBlocker()
    var appleBridge: AppleTranslationBridge { pipeline.appleBridge }

    // MARK: 내부

    private enum Key {
        static let translates = "webReader.translatesImages"
        static let blocksAds = "webReader.blocksAds"
        static let lastPage = "webReader.lastPage"
    }

    @ObservationIgnored private let pipeline: PageTranslationPipeline
    @ObservationIgnored private let world = WKContentWorld.world(name: WebReaderScript.messageName)
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var workerID = 0
    /// 일하는 동안 새 그림이 생겼다는 알림이 왔는지.
    @ObservationIgnored private var hasNews = false
    @ObservationIgnored private var pickingID = 0
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var hasStarted = false
    /// 기록을 지우고 버리는 모델인지. 뒤늦게 깨어난 작업이 페이지를 다시 열지 못하게 한다.
    @ObservationIgnored private var isRetired = false
    /// 허락한 이동이 아직 끝나지 않았는지(서버가 다른 주소로 넘기는 중일 수 있다).
    @ObservationIgnored private var isFollowingRequest = false
    /// 사용자가 주소창이나 "열기"로 스스로 연 주소. 직접 막은 주소라도 이 이동만은 묻지 않는다.
    @ObservationIgnored private var openedURL: URL?
    /// 앱이 마지막으로 시작한 이동. 그것에 밀려 취소된 예전 이동의 실패 알림을 가려낸다.
    @ObservationIgnored private var startedNavigation: WKNavigation?
    /// 주소창에 넣었지만 차단 규칙을 기다리느라 아직 열지 않은 주소.
    @ObservationIgnored private var requestedURL: URL?
    /// 지금 화면에 떠 있는 페이지의 주소. `webView.url` 은 여는 중인 주소를 먼저 보여 주므로 따로 둔다.
    @ObservationIgnored private var shownURL: URL?
    /// 이어서 실패한 횟수. 설정 문제로 모든 그림에서 같은 실패를 되풀이하지 않게 한다.
    @ObservationIgnored private var failuresInRow = 0
    @ObservationIgnored private var appliedSettings = ""
    /// "자동"일 때 사이트별로 가나를 보고 확인한 원문 언어.
    @ObservationIgnored private var knownSource: [String: TranslationLanguage] = [:]
    /// 최근에 번역한 대사와 그것이 있던 페이지. 다음 그림의 말투·이름을 맞추는 데 쓴다.
    @ObservationIgnored private var recentDialogue: [DialoguePair] = []
    @ObservationIgnored private var dialoguePage: URL?
    /// 지금 그림에 기존 방식으로 대신 번역한 부분이 있는지.
    @ObservationIgnored private var hasFallbackPart = false
    @ObservationIgnored private let cache = NSCache<NSString, NSData>()
    @ObservationIgnored private let imageSession: URLSession

    init(pipeline: PageTranslationPipeline) {
        self.pipeline = pipeline
        let defaults = UserDefaults.standard
        // 유료 번역을 쓰는 사람이 모르는 사이 요금을 쓰지 않도록, 기기 안 번역일 때만 처음부터 켠다.
        translatesImages = defaults.object(forKey: Key.translates) as? Bool
            ?? (pipeline.settings.translationBackend == .appleOnDevice)
        blocksAds = defaults.object(forKey: Key.blocksAds) as? Bool ?? true
        cache.totalCostLimit = 80 * 1024 * 1024

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = 30
        // 쿠키는 받을 때마다 직접 정한다(`WebAddress.cookieHeader`). 자동으로 쌓이거나 붙지 않게 한다.
        sessionConfiguration.httpCookieStorage = nil
        sessionConfiguration.httpShouldSetCookies = false
        sessionConfiguration.urlCache = nil
        imageSession = URLSession(configuration: sessionConfiguration)

        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // 기본 WKWebView 표시에는 Safari 가 없어 일부 사이트가 지원하지 않는 브라우저로 본다.
        configuration.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebReaderScript.source,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        ))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        configuration.userContentController.add(
            WakeReceiver(model: self),
            contentWorld: world,
            name: WebReaderScript.messageName
        )
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        observe(\.url)
        observe(\.canGoBack)
        observe(\.canGoForward)
        observe(\.isLoading)
        observe(\.estimatedProgress)
        adBlocker.onChange = { [weak self] in self?.applyAdBlocking() }
    }

    private func observe<Value>(_ keyPath: KeyPath<WKWebView, Value>) {
        observations.append(webView.observe(keyPath) { [weak self] _, _ in
            Task { @MainActor in self?.syncState() }
        })
    }

    private func syncState() {
        pageURL = webView.url
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = webView.isLoading
        progress = webView.estimatedProgress
        // 페이지가 새로 열지 않고 주소만 바꾼 경우. 여는 중일 때의 주소는 아직 화면에 뜬 것이 아니다.
        // 페이지가 스스로 막은 주소인 척해 허락을 얻지 못하게, 허락 범위가 넓어지는 변경은 따르지 않는다.
        if !webView.isLoading, let url = webView.url,
           !AdBlockRules.needsApproval(url, custom: adBlocker.customAddresses, known: [shownURL]) {
            shownURL = url
        }
    }

    // MARK: - 화면에서 부르는 동작

    func appear() async {
        guard !isRetired else { return }
        isVisible = true
        if !hasStarted {
            hasStarted = true
            // 광고 차단이 준비되기 전에 첫 화면을 열면 그 화면의 광고는 막지 못한다.
            await adBlocker.prepare()
            guard !isRetired else { return }
            if webView.url == nil, requestedURL == nil, openedURL == nil, let last = UserDefaults.standard.string(forKey: Key.lastPage) {
                // 예전 버전은 로그인 정보가 든 주소도 그대로 저장했다.
                if let address = URL(string: last).flatMap(WebAddress.storable), let url = URL(string: address) {
                    UserDefaults.standard.set(address, forKey: Key.lastPage)
                    load(url)
                } else {
                    UserDefaults.standard.removeObject(forKey: Key.lastPage)
                }
            }
        }
        if appliedSettings != settingsSignature, translatesImages {
            await resetPage()
        }
        wake()
    }

    func disappear() {
        isVisible = false
        stopPickingAds()
        stopWorker()
    }

    func open(_ input: String) {
        guard let url = WebAddress.url(from: input) else { return }
        requestedURL = url
        Task {
            // 앱을 켜자마자 주소를 넣어도 차단 규칙이 준비된 뒤에 연다. 그사이 다른 주소를 넣었으면 나중 것만 연다.
            await adBlocker.prepare()
            guard requestedURL == url else { return }
            requestedURL = nil
            load(url)
        }
    }

    func openBlocked() {
        guard let url = blocked?.url else { return }
        blocked = nil
        if WebAddress.isWeb(url) { load(url) } else { UIApplication.shared.open(url) }
    }

    func dismissBlocked() { blocked = nil }

    /// 막힌 이동의 사이트를 직접 넣은 차단 주소에 더한다.
    func alwaysBlock(_ navigation: BlockedNavigation) {
        blocked = nil
        guard let host = navigation.url.host else { return }
        Task {
            if await adBlocker.block(host) == false { message = L("web.blockList.invalid") }
        }
    }

    /// 이미 화면에 뜬 광고는 새로 열어야 사라진다.
    func reloadForBlockList() {
        // 새로고침하면 고르기가 끊긴다.
        if isPickingAds {
            reloadsAfterPicking = true
            return
        }
        if blocksAds, !isRetired, webView.url != nil { webView.reload() }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    /// 방문 기록·쿠키·저장된 웹 자료를 모두 지운다. 앞뒤 이동 목록은 따로 지울 수 없으므로,
    /// 끝난 뒤 화면은 이 모델을 버리고 새로 만들어야 한다.
    func clearBrowsingData() async {
        isRetired = true
        disappear()
        UserDefaults.standard.removeObject(forKey: Key.lastPage)
        webView.navigationDelegate = nil
        webView.stopLoading()
        // 열려 있던 페이지가 지운 뒤에 다시 쿠키를 남기지 못하게 먼저 빈 화면으로 바꾼다.
        webView.loadHTMLString("", baseURL: nil)
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if !webView.isLoading, webView.url == nil || webView.url?.scheme == "about" { break }
        }
        await webView.configuration.websiteDataStore.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast
        )
        cache.removeAllObjects()
    }

    func reloadOrStop() {
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }

    func setTranslatesImages(_ isOn: Bool) {
        translatesImages = isOn
        UserDefaults.standard.set(isOn, forKey: Key.translates)
        failuresInRow = 0
        stopWorker()
        Task {
            await resetPage()
            wake()
        }
    }

    func setBlocksAds(_ isOn: Bool) {
        blocksAds = isOn
        UserDefaults.standard.set(isOn, forKey: Key.blocksAds)
        if !isOn { stopPickingAds() }
        applyAdBlocking()
        if webView.url != nil { webView.reload() }
    }

    // MARK: - 눌러서 지우기

    func startPickingAds() {
        guard blocksAds, !isRetired, !isPickingAds, webView.url != nil else { return }
        pickingID += 1
        pickedAds = []
        isHandlingPick = false
        isPickingAds = true
    }

    func stopPickingAds() {
        pickingID += 1
        isPickingAds = false
        isHandlingPick = false
        if reloadsAfterPicking {
            reloadsAfterPicking = false
            reloadForBlockList()
        }
    }

    /// - Parameter point: 웹 화면 왼쪽 위에서 잰 자리.
    func pickAd(at point: CGPoint) {
        guard isPickingAds, !isHandlingPick else { return }
        isHandlingPick = true
        let id = pickingID
        Task {
            guard pickingID == id else { return }
            var result: AdBlocker.HideResult?
            let arguments: [String: Any] = ["x": Double(point.x), "y": Double(point.y)]
            let answer = await call(AdPickerScript.pick, arguments)
            // 그사이 페이지가 바뀌었으면 되돌릴 수 없으므로 저장하지 않는다.
            guard pickingID == id else { return }
            if let picked = answer as? [String: Any] {
                result = .failed
                if let host = picked["host"] as? String, let selector = picked["selector"] as? String {
                    result = await adBlocker.hide(host: host, selector: selector) { [weak self] in self?.pickingID == id }
                }
            }
            guard pickingID == id else { return }
            if let result { pickedAds.append(result) }
            isHandlingPick = false
        }
    }

    func undoPickedAd() {
        guard isPickingAds, !isHandlingPick, let last = pickedAds.last else { return }
        isHandlingPick = true
        let id = pickingID
        Task {
            // 규칙을 지우지 못하면 숨긴 채로 두어 다시 누를 수 있게 한다.
            var isRemoved = true
            if case .added(let entry) = last { isRemoved = await adBlocker.unblock(entry) }
            guard pickingID == id else { return }
            if isRemoved, await call(AdPickerScript.undo) != nil, pickingID == id { pickedAds.removeLast() }
            if pickingID == id { isHandlingPick = false }
        }
    }

    private func load(_ url: URL) {
        guard !isRetired else { return }
        isFollowingRequest = true
        openedURL = url
        startedNavigation = webView.load(URLRequest(url: url))
    }

    /// 막은 사이트라도 사용자가 스스로 열었거나 이미 보고 있으면(새로고침, 같은 사이트 링크) 묻지 않는다.
    private func isBlockedByHand(_ url: URL) -> Bool {
        AdBlockRules.needsApproval(url, custom: adBlocker.customAddresses, known: [openedURL, shownURL])
    }

    private func applyAdBlocking() {
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        guard blocksAds else { return }
        for list in adBlocker.ruleLists { controller.add(list) }
    }

    // MARK: - 그림 번역

    private var settingsSignature: String {
        let settings = pipeline.settings
        return [
            settings.sourceLanguage.rawValue, settings.targetLanguage.rawValue,
            "\(settings.translationBackend)", settings.translationEngine, settings.translationGlossary,
            "\(settings.fontScale)",
            "\(settings.translationUsesSampledBackground)", "\(settings.translationShowsOriginalText)",
        ].joined(separator: "|")
    }

    /// 새 그림이 있을 수 있을 때마다 부른다. 이미 일하는 중이면 끝난 뒤 한 번 더 본다.
    fileprivate func wake() {
        guard translatesImages, isVisible, !isRetired, webView.url != nil else { return }
        guard worker == nil else {
            hasNews = true
            return
        }
        appliedSettings = settingsSignature
        workerID += 1
        let id = workerID
        worker = Task { [weak self] in
            await self?.work()
            guard let self, self.workerID == id else { return }
            self.worker = nil
            self.isTranslating = false
        }
    }

    private func stopWorker() {
        workerID += 1
        worker?.cancel()
        worker = nil
        // Task 취소만으로는 브리지에서 기다리는 요청이 풀리지 않는다.
        pipeline.appleBridge.cancel()
        isTranslating = false
    }

    private func work() async {
        while !Task.isCancelled {
            hasNews = false
            guard let next = await call("return window.__mangaTranslator ? window.__mangaTranslator.next() : null")
                    as? [String: Any],
                  let id = next["id"] as? String, let address = next["url"] as? String else {
                if hasNews { continue }
                return
            }
            guard !Task.isCancelled else { return }
            isTranslating = true
            let page = (next["page"] as? String).flatMap { URL(string: $0) }
            await handle(id: id, address: address, page: page)
            if failuresInRow >= 3 {
                failuresInRow = 0
                translatesImages = false
                return
            }
        }
    }

    private func handle(id: String, address: String, page: URL?) async {
        // 한 사이트에서 받은 그림을 다른 사이트에 넘기지 않도록 페이지의 출처별로 보관한다.
        let origin = WebAddress.origin(of: page)
        let cacheKey = (appliedSettings + "|" + (origin ?? "") + "|" + address) as NSString
        var mark = "failed"
        do {
            let output: Data?
            if origin != nil, let cached = cache.object(forKey: cacheKey) {
                output = cached as Data
            } else {
                guard let image = await loadImage(id: id, address: address, page: page) else {
                    // 보호된 그림일 수 있다. 다른 그림은 계속 진행한다.
                    diag("웹 번역: 그림을 받지 못함")
                    if !Task.isCancelled { await setMark(id, "failed") }
                    return
                }
                output = try await translate(image, page: page)
                // 멈춘 뒤에는 새 작업이 hasFallbackPart 를 바꿨을 수 있다.
                try Task.checkCancellation()
                // blob: 주소는 페이지마다 새로 생기므로 보관해도 다시 쓰이지 않는다.
                if let output, !hasFallbackPart, origin != nil, address.hasPrefix("http") {
                    cache.setObject(output as NSData, forKey: cacheKey, cost: output.count)
                }
            }
            try Task.checkCancellation()
            failuresInRow = 0
            mark = "done"
            if let output {
                let shown = await call(
                    "return await window.__mangaTranslator.show(id, data)",
                    ["id": id, "data": output.base64EncodedString()]
                ) as? Bool
                if shown == true { translatedCount += 1 }
            }
        } catch {
            // 끄기·화면 이동으로 멈춘 것은 실패가 아니다.
            guard !Task.isCancelled else { return }
            failuresInRow += 1
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            // 그림마다 같은 알림을 띄우지 않는다.
            if failuresInRow == 1 { message = reason }
            diag("웹 번역: 실패 \(reason)")
        }
        guard !Task.isCancelled else { return }
        await setMark(id, mark)
    }

    /// 번역한 그림(JPEG). 글자가 없으면 nil.
    private func translate(_ image: UIImage, page: URL?) async throws -> Data? {
        // 주소만으로는 같은 작품인지 알 수 없으므로 같은 페이지 안에서만 이어 준다.
        if page == nil || dialoguePage != page { recentDialogue = [] }
        dialoguePage = page
        hasFallbackPart = false
        guard let source = Self.upright(image) else { throw TranslationError.imageUnavailable }
        let site = WebAddress.site(of: webView.url) ?? ""
        let ranges = await Task.detached(priority: .userInitiated) { LongImageSlicer.ranges(of: source) }.value
        var changed: [(top: Int, image: UIImage)] = []
        for range in ranges {
            try Task.checkCancellation()
            let piece: CGImage
            if ranges.count == 1 {
                piece = source
            } else {
                let area = CGRect(x: 0, y: range.lowerBound, width: source.width, height: range.count)
                guard let cropped = source.cropping(to: area) else { throw TranslationError.imageUnavailable }
                piece = cropped
            }
            let (lines, language) = try await pipeline.recognize(piece, previousSource: knownSource[site])
            guard !lines.isEmpty else { continue }
            if pipeline.settings.sourceLanguage == .auto, SourceLanguageGuess.containsKana(lines.map(\.text)) {
                knownSource[site] = .japanese
            }
            // 이미 읽을 언어로 된 그림은 그대로 둔다.
            if language == pipeline.settings.targetLanguage { continue }
            try Task.checkCancellation()
            let translated = try await pipeline.translate(
                lines, detectedSource: language, previous: recentDialogue
            )
            try Task.checkCancellation()
            if pipeline.lastUsedFallback { hasFallbackPart = true }
            if pipeline.appleBridge.takeFallbackNotice() { message = L("translation.onDevice.fellBack") }
            recentDialogue += translated.map { DialoguePair(source: $0.source, translated: $0.translated) }
            recentDialogue = Array(recentDialogue.suffix(TranslationContext.maximumPairs))
            changed.append((range.lowerBound, pipeline.render(UIImage(cgImage: piece), lines: translated)))
        }
        guard let first = changed.first else { return nil }
        if ranges.count == 1 { return await Self.jpeg(first.image) }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: source.width, height: source.height)
        let combined = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: source).draw(at: .zero)
            for piece in changed { piece.image.draw(at: CGPoint(x: 0, y: piece.top)) }
        }
        return await Self.jpeg(combined)
    }

    private static func jpeg(_ image: UIImage) async -> Data? {
        await Task.detached(priority: .userInitiated) { image.jpegData(compressionQuality: 0.9) }.value
    }

    /// 회전 정보가 있는 그림은 보이는 방향대로 다시 그린다. 메모리를 지키려 아주 큰 그림은 다루지 않는다.
    private static func upright(_ image: UIImage) -> CGImage? {
        guard let cgImage = image.cgImage, cgImage.width * cgImage.height <= 30_000_000 else { return nil }
        guard image.imageOrientation != .up else { return cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(at: .zero)
        }.cgImage
    }

    // MARK: - 그림 받기

    private func loadImage(id: String, address: String, page: URL?) async -> UIImage? {
        if let url = URL(string: address), WebAddress.isWeb(url), let image = await download(url, page: page) { return image }
        guard let text = await call("return await window.__mangaTranslator.read(id)", ["id": id]) as? String,
              let data = Data(base64Encoded: text) else { return nil }
        return UIImage(data: data)
    }

    /// 페이지가 받을 때와 비슷한 Referer·브라우저 표시로 받는다. 쿠키는 보던 사이트의 것만 붙는다.
    private func download(_ url: URL, page: URL?) async -> UIImage? {
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let blocked = blocksAds ? adBlocker.customAddresses : []
        guard var request = ImageRedirectGuard.prepared(
            URLRequest(url: url), page: page, cookies: cookies, blocked: blocked
        ) else {
            return nil
        }
        request.setValue("image/avif,image/webp,image/png,image/jpeg,image/*;q=0.8", forHTTPHeaderField: "Accept")
        if let agent = await call("return navigator.userAgent") as? String {
            request.setValue(agent, forHTTPHeaderField: "User-Agent")
        }
        guard let (data, response) = try? await imageSession.data(
                  for: request, delegate: ImageRedirectGuard(page: page, cookies: cookies, blocked: blocked)
              ),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
              data.count <= 40 * 1024 * 1024 else { return nil }
        return UIImage(data: data)
    }

    // MARK: - 페이지 스크립트

    private func call(_ body: String, _ arguments: [String: Any] = [:]) async -> Any? {
        try? await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: world)
    }

    private func setMark(_ id: String, _ state: String) async {
        _ = await call("window.__mangaTranslator.mark(id, state)", ["id": id, "state": state])
    }

    private func resetPage() async {
        // 언어나 모델을 바꾼 뒤에는 예전 번역이 참고가 되지 않는다.
        recentDialogue = []
        _ = await call("if (window.__mangaTranslator) window.__mangaTranslator.reset()")
    }

    /// 웹 화면이 알림 받는 객체를 강하게 붙잡으므로, 모델을 직접 넘기면 서로 놓지 못한다.
    private final class WakeReceiver: NSObject, WKScriptMessageHandler {
        weak var model: WebReaderModel?

        init(model: WebReaderModel) { self.model = model }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            model?.wake()
        }
    }
}

// MARK: - 이동과 새 창

extension WebReaderModel: WKNavigationDelegate, WKUIDelegate {

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        // 새 창(targetFrame 없음)은 createWebViewWith 에서 판단한다.
        guard navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url else {
            return .allow
        }
        let decision = WebNavigationRule.page(
            from: webView.url,
            to: url,
            isScripted: navigationAction.navigationType == .other,
            isFollowingRequest: isFollowingRequest,
            blocksAds: blocksAds,
            isBlockedByHand: isBlockedByHand(url)
        )
        switch decision {
        case .allow:
            // 같은 페이지 안의 이동(#)은 끝났다는 알림이 오지 않으므로 표시하지 않는다.
            if !WebNavigationRule.staysOnPage(from: webView.url, to: url) { isFollowingRequest = true }
            return .allow
        case .ask:
            blocked = BlockedNavigation(url: url)
            return .cancel
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url, url.scheme?.lowercased() != "about", !url.absoluteString.isEmpty else {
            return nil
        }
        switch WebNavigationRule.newWindow(
            from: webView.url, to: url, blocksAds: blocksAds, isBlockedByHand: isBlockedByHand(url)
        ) {
        case .allow: load(url)
        case .ask: blocked = BlockedNavigation(url: url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        isFollowingRequest = false
        openedURL = nil
        startedNavigation = nil
        shownURL = webView.url
        blocked = nil
        translatedCount = 0
        failuresInRow = 0
        // 같은 주소에서 다른 작품이 열릴 수 있다.
        recentDialogue = []
        reloadsAfterPicking = false
        stopPickingAds()
        stopWorker()
        if let url = webView.url, let address = WebAddress.storable(url) {
            UserDefaults.standard.set(address, forKey: Key.lastPage)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isFollowingRequest = false
        openedURL = nil
        // 뒤로 가기로 되살아난 페이지에는 예전 번역이 남아 있을 수 있다.
        if !translatesImages { Task { await resetPage() } }
        wake()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error, of: navigation)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        report(error, of: navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // 메모리가 모자라 페이지가 꺼진 경우. 그대로 두면 빈 화면이 남는다.
        stopWorker()
        startedNavigation = nil
        webView.reload()
    }

    private func report(_ error: Error, of navigation: WKNavigation?) {
        if let startedNavigation, navigation !== startedNavigation { return }
        startedNavigation = nil
        isFollowingRequest = false
        openedURL = nil
        let error = error as NSError
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        // 102: 이동을 막았거나 규칙이 막은 경우, 104: 콘텐츠 차단 규칙이 막은 경우.
        if error.domain == "WebKitErrorDomain", [102, 104].contains(error.code) { return }
        message = error.localizedDescription
    }
}
