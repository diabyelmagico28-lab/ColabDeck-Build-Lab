import SwiftUI
import UIKit
import WebKit

final class WebViewControllerBridge: ObservableObject {
    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    weak var webView: WKWebView?
    @Published var canGoBack: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0
    @Published var isDesktopMode: Bool = false
    @Published var processTerminated: Bool = false
    @Published var lastError: String?

    @Published var popup: WKWebView?
    @Published var popupHost = ""
    var popupObservation: NSKeyValueObservation?

    // Never hand off an OAuth callback URL to another browser.
    func closePopup() {
        popupObservation?.invalidate()
        popupObservation = nil
        popup?.navigationDelegate = nil
        popup?.uiDelegate = nil
        popup?.stopLoading()
        popup = nil
        popupHost = ""
    }

    func goBack() { webView?.goBack() }

    func stopLoading() {
        webView?.stopLoading()
        isLoading = false
    }

    func reload() {
        processTerminated = false
        lastError = nil
        webView?.reload()
    }

    func applyContentMode(to wv: WKWebView) {
        wv.customUserAgent = isDesktopMode ? Self.desktopUserAgent : Self.mobileUserAgent
    }

    func toggleDesktopMode() {
        isDesktopMode.toggle()
        processTerminated = false
        lastError = nil
        guard let wv = webView else { return }
        applyContentMode(to: wv)
        wv.reload()
    }
}

@MainActor
final class LauncherBridgesStore: ObservableObject {
    private var bridges: [UUID: WebViewControllerBridge] = [:]

    func bridge(for slotID: UUID) -> WebViewControllerBridge {
        if let existing = bridges[slotID] { return existing }
        let created = WebViewControllerBridge()
        bridges[slotID] = created
        return created
    }

    func prune(keeping validIDs: Set<UUID>) {
        let stale = bridges.keys.filter { !validIDs.contains($0) }
        for id in stale {
            bridges[id]?.closePopup()
            bridges.removeValue(forKey: id)
        }
    }
}

struct ColabWebView: UIViewRepresentable {
    let urlString: String
    var websiteDataStore: WKWebsiteDataStore = .default()
    @ObservedObject var bridge: WebViewControllerBridge
    let onPairingDetected: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(bridge: bridge, onPairingDetected: onPairingDetected)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = websiteDataStore
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences.preferredContentMode = bridge.isDesktopMode ? .desktop : .mobile

        let controller = WKUserContentController()
        let observerJS = """
        (function() {
          if (window.__colabDeckObserverInstalled) return;
          window.__colabDeckObserverInstalled = true;
          window.__colabDeckLastPosted = "";
          function checkPairing() {
            try {
              const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.colabDeckPairing;
              if (!handler) return;
              const el = document.querySelector('[data-colabdeck-pairing]');
              if (!el) return;
              const link = el.getAttribute('data-colabdeck-pairing');
              if (link && link.startsWith('colabdeck://') && link !== window.__colabDeckLastPosted) {
                handler.postMessage(link);
                window.__colabDeckLastPosted = link;
              }
            } catch (_) {}
          }
          setInterval(checkPairing, 1500);
        })();
        """
        let script = WKUserScript(source: observerJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        controller.addUserScript(script)
        controller.add(context.coordinator, name: "colabDeckPairing")
        config.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        bridge.applyContentMode(to: webView)

        bridge.webView = webView
        context.coordinator.observeProgress(on: webView)
        context.coordinator.loadedURLString = urlString
        if let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.loadedURLString != urlString {
            if bridge.popup != nil { bridge.closePopup() }
            context.coordinator.loadedURLString = urlString
            context.coordinator.lastAutoDeliveredLink = nil
            DispatchQueue.main.async {
                bridge.processTerminated = false
                bridge.lastError = nil
            }
            if let url = URL(string: urlString) {
                uiView.load(URLRequest(url: url))
            }
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.retryTask?.cancel()
        coordinator.detachPopup()
        coordinator.progressObservation?.invalidate()
        coordinator.progressObservation = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "colabDeckPairing")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate {
        private let bridge: WebViewControllerBridge
        private let onPairingDetected: (URL) -> Void
        var lastAutoDeliveredLink: String?
        var loadedURLString: String = ""
        var retryTask: Task<Void, Never>?
        var progressObservation: NSKeyValueObservation?
        private var activeDownloadDestinations: [ObjectIdentifier: URL] = [:]

        init(bridge: WebViewControllerBridge, onPairingDetected: @escaping (URL) -> Void) {
            self.bridge = bridge
            self.onPairingDetected = onPairingDetected
        }

        func observeProgress(on webView: WKWebView) {
            progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                DispatchQueue.main.async {
                    self?.bridge.estimatedProgress = wv.estimatedProgress
                }
            }
        }

        private func deliver(_ url: URL, deduplicate: Bool) {
            let link = url.absoluteString
            if deduplicate {
                guard lastAutoDeliveredLink != link else { return }
                lastAutoDeliveredLink = link
            }
            DispatchQueue.main.async {
                self.onPairingDetected(url)
            }
        }

        private func syncBridge(_ webView: WKWebView, loading: Bool) {
            DispatchQueue.main.async {
                self.bridge.isLoading = loading
                self.bridge.canGoBack = webView.canGoBack
            }
        }

        private func topViewController() -> UIViewController? {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
            let window = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first
            var vc = window?.rootViewController
            while let presented = vc?.presentedViewController, !presented.isBeingDismissed {
                vc = presented
            }
            return vc
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            if webView === bridge.webView {
                DispatchQueue.main.async {
                    self.bridge.processTerminated = false
                    self.bridge.lastError = nil
                }
                syncBridge(webView, loading: true)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if webView === bridge.webView { syncBridge(webView, loading: false) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if webView === bridge.webView {
                let nsErr = error as NSError
                if nsErr.code != NSURLErrorCancelled {
                    DispatchQueue.main.async { self.bridge.lastError = error.localizedDescription }
                }
                syncBridge(webView, loading: false)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if webView === bridge.webView {
                let nsErr = error as NSError
                if nsErr.code != NSURLErrorCancelled {
                    DispatchQueue.main.async { self.bridge.lastError = error.localizedDescription }
                }
                syncBridge(webView, loading: false)
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard webView === bridge.webView else {
                if webView === bridge.popup { bridge.closePopup() }
                return
            }
            DispatchQueue.main.async {
                self.bridge.isLoading = false
                self.bridge.processTerminated = true
                self.bridge.lastError = "تم إيقاف محرّك الصفحة مؤقتًا بسبب ضغط الذاكرة. اضغط إعادة تحميل للاستكمال."
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url, url.scheme?.lowercased() == "colabdeck" {
                deliver(url, deduplicate: false)
                return nil
            }
            // Replace a stale popup when a new Google/GitHub auth window is requested.
            if webView === bridge.webView, let existingPopup = bridge.popup {
                let reqHost = navigationAction.request.url?.host?.lowercased() ?? ""
                if reqHost.contains("accounts.google.com") || reqHost.contains("github.com") || existingPopup.url == nil {
                    bridge.closePopup()
                } else {
                    return nil
                }
            }
            // Return the related WebKit window so the OAuth callback retains
            // window.opener and can signal Colab and close itself.
            guard webView === bridge.webView, bridge.popup == nil else { return nil }
            let child = WKWebView(frame: .zero, configuration: configuration)
            child.uiDelegate = self
            child.navigationDelegate = self
            child.customUserAgent = webView.customUserAgent
            child.allowsBackForwardNavigationGestures = true
            bridge.popup = child
            bridge.popupObservation = child.observe(\.url, options: [.initial, .new]) { [weak self] view, _ in
                DispatchQueue.main.async { [weak self, weak view] in
                    guard let self, let view, view === self.bridge.popup else { return }
                    self.bridge.popupHost = view.url?.host ?? ""
                }
            }
            return child
        }

        func detachPopup() {
            if bridge.popup != nil { bridge.closePopup() }
        }

        func webViewDidClose(_ webView: WKWebView) {
            guard webView === bridge.popup else { return }
            bridge.closePopup()
            // Give Colab time to process postMessage. Only retry a still-visible
            // notebook error, never refresh a running notebook on popup close.
            guard let parent = bridge.webView, parent.url?.host == "colab.research.google.com",
                  parent.url?.path.hasPrefix("/github/") == true else { return }
            let original = parent.url
            retryTask?.cancel()
            retryTask = Task { @MainActor [weak self, weak parent] in
                do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                guard let self, let parent, parent === self.bridge.webView,
                      parent.url == original, !parent.isLoading, self.bridge.popup == nil else { return }
                let check = """
                Array.from(document.querySelectorAll('[role="dialog"],dialog[open],mwc-dialog,md-dialog'))
                  .some(el => el.getClientRects().length && /Notebook not found/i.test(el.innerText || ''))
                """
                parent.evaluateJavaScript(check) { [weak self, weak parent] result, _ in
                    guard let self, let parent, result as? Bool == true,
                          parent.url == original, !parent.isLoading, self.bridge.popup == nil else { return }
                    parent.reload()
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            DispatchQueue.main.async {
                guard let presenter = self.topViewController() else {
                    completionHandler()
                    return
                }
                let alert = UIAlertController(title: "تنبيه", message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "حسناً", style: .default) { _ in completionHandler() })
                presenter.present(alert, animated: true)
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            DispatchQueue.main.async {
                guard let presenter = self.topViewController() else {
                    completionHandler(false)
                    return
                }
                let alert = UIAlertController(title: "تأكيد", message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "إلغاء", style: .cancel) { _ in completionHandler(false) })
                alert.addAction(UIAlertAction(title: "موافق", style: .default) { _ in completionHandler(true) })
                presenter.present(alert, animated: true)
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (String?) -> Void
        ) {
            DispatchQueue.main.async {
                guard let presenter = self.topViewController() else {
                    completionHandler(nil)
                    return
                }
                let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
                alert.addTextField { tf in tf.text = defaultText }
                alert.addAction(UIAlertAction(title: "إلغاء", style: .cancel) { _ in completionHandler(nil) })
                alert.addAction(UIAlertAction(title: "موافق", style: .default) { _ in
                    completionHandler(alert.textFields?.first?.text)
                })
                presenter.present(alert, animated: true)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            if let url = navigationAction.request.url,
               url.scheme?.lowercased() == "colabdeck" {
                // Explicit tap on pairing button always re-delivers even after disconnect().
                deliver(url, deduplicate: false)
                decisionHandler(.cancel, preferences)
                return
            }
            if navigationAction.shouldPerformDownload {
                decisionHandler(.download, preferences)
                return
            }
            preferences.allowsContentJavaScript = true
            preferences.preferredContentMode = bridge.isDesktopMode ? .desktop : .mobile
            decisionHandler(.allow, preferences)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if !navigationResponse.canShowMIMEType {
                decisionHandler(.download)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        private func sanitizedDownloadFilename(_ suggested: String) -> String {
            let trimmed = suggested.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            let last = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
            let cleaned = last.replacingOccurrences(of: ":", with: "_").trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
                return "download"
            }
            return String(cleaned.prefix(120))
        }

        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String,
            completionHandler: @escaping (URL?) -> Void
        ) {
            let fm = FileManager.default
            let folder = fm.temporaryDirectory
                .appendingPathComponent("ColabDeckDownloads", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let dest = folder.appendingPathComponent(sanitizedDownloadFilename(suggestedFilename), isDirectory: false)
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                activeDownloadDestinations[ObjectIdentifier(download)] = dest
                completionHandler(dest)
            } catch {
                DispatchQueue.main.async {
                    self.bridge.lastError = "تعذّر تجهيز مسار التحميل: \(error.localizedDescription)"
                }
                completionHandler(nil)
            }
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let dest = activeDownloadDestinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
            DispatchQueue.main.async {
                guard let presenter = self.topViewController() else { return }
                let sheet = UIActivityViewController(activityItems: [dest], applicationActivities: nil)
                if let pop = sheet.popoverPresentationController {
                    pop.sourceView = presenter.view
                    pop.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                    pop.permittedArrowDirections = []
                }
                presenter.present(sheet, animated: true)
            }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            if let dest = activeDownloadDestinations.removeValue(forKey: ObjectIdentifier(download)) {
                try? FileManager.default.removeItem(at: dest.deletingLastPathComponent())
            }
            let nsErr = error as NSError
            if nsErr.code != NSURLErrorCancelled {
                DispatchQueue.main.async {
                    self.bridge.lastError = "تعذّر تحميل الملف: \(error.localizedDescription)"
                }
            }
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.webView === bridge.webView, message.name == "colabDeckPairing",
                  let link = message.body as? String,
                  let url = URL(string: link),
                  url.scheme?.lowercased() == "colabdeck" else {
                return
            }
            deliver(url, deduplicate: true)
        }
    }
}

private struct LauncherPopup: UIViewRepresentable {
    let child: WKWebView
    func makeUIView(context: Context) -> WKWebView { child }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct ColabLauncherOverlay: View {
    let slots: [LauncherWebSlot]
    let activeSlotID: UUID?
    let onSelectSlot: (UUID) -> Void
    let onAddIsolatedSlot: () -> Void
    let onCloseSlot: (UUID) -> Void
    let onSlotPairingDetected: (LauncherWebSlot, URL) -> Void
    let onMinimize: () -> Void
    let onCloseAll: () -> Void

    @StateObject private var bridgesStore = LauncherBridgesStore()

    private var activeSlot: LauncherWebSlot? {
        if let activeSlotID, let found = slots.first(where: { $0.id == activeSlotID }) {
            return found
        }
        return slots.first
    }

    var body: some View {
        let current = activeSlot
        let currentBridge = current.map { bridgesStore.bridge(for: $0.id) }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onMinimize) {
                    Label("تصغير", systemImage: "chevron.down.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Spacer()

                Text(current?.title ?? "Colab")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)

                Spacer()

                if let b = currentBridge {
                    LauncherNavControls(bridge: b)
                }

                if let urlStr = current?.urlString, let safariURL = URL(string: urlStr) {
                    Button {
                        UIApplication.shared.open(safariURL)
                    } label: {
                        Image(systemName: "safari")
                    }
                    .accessibilityLabel("فتح رابط الدفتر في المتصفح")
                }

                Button(role: .destructive, action: onCloseAll) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                }
                .accessibilityLabel("إغلاق التبويبات")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.systemBackground))

            // Multi-session isolated slot strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(slots) { slot in
                        let isSelected = slot.id == current?.id
                        HStack(spacing: 4) {
                            Button {
                                onSelectSlot(slot.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: slot.usesDefaultStore ? "person.crop.circle.fill" : "person.2.badge.key.fill")
                                        .font(.caption2)
                                    Text(slot.title)
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)

                            if slots.count > 1 {
                                Button {
                                    onCloseSlot(slot.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("إغلاق \(slot.title)")
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
                        )
                    }

                    if slots.count < 3 {
                        Button(action: onAddIsolatedSlot) {
                            Label("جلسة معزولة", systemImage: "plus.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.cyan.opacity(0.15), in: Capsule())
                                .foregroundStyle(.cyan)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
            .background(Color(.systemBackground))

            if let b = currentBridge {
                LauncherLoadingBar(bridge: b)
                LauncherErrorBanner(bridge: b)
            }

            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                Text(bannerHint(for: current))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemBackground))

            Divider()

            ZStack {
                ForEach(slots) { slot in
                    let isSelected = slot.id == current?.id
                    let slotBridge = bridgesStore.bridge(for: slot.id)
                    let store = slot.usesDefaultStore ? WKWebsiteDataStore.default() : WKWebsiteDataStore(forIdentifier: slot.id)
                    LauncherSlotPane(
                        slot: slot,
                        isSelected: isSelected,
                        websiteDataStore: store,
                        bridge: slotBridge,
                        onPairingDetected: { url in
                            onSlotPairingDetected(slot, url)
                        }
                    )
                    .id(slot.id)
                }
            }
        }
        .background(Color(.systemBackground))
        .onChange(of: slots.map(\.id)) { _, ids in
            bridgesStore.prune(keeping: Set(ids))
        }
    }

    private func bannerHint(for slot: LauncherWebSlot?) -> String {
        guard let slot else { return "اختر جلسة للبدء." }
        if !slot.usesDefaultStore {
            return "ملف تصفح معزول: يمكنك ربط خادم مستقل (المهام المستقلة فقط دون دمج VRAM) مع الالتزام بشروط استخدام مزوّد الخدمة."
        }
        let notebookURL = slot.urlString
        if notebookURL.hasPrefix("https://colab.research.google.com/drive/") {
            return "افتح الدفتر بحساب Google المالك، اختر GPU وشغّل الخلية ▶ ثم اضغط الربط. استخدم Safari إذا تعذّر الدخول."
        } else if notebookURL.contains("colab.research.google.com") {
            return "بعد تفويض GitHub، حدّث الدفتر إذا استمر الخطأ. اختر GPU وشغّل الخلية ▶ ثم اضغط زر الربط."
        }
        return "إذا تعذّر تسجيل الدخول هنا، افتح الرابط بأيقونة Safari."
    }
}

private struct LauncherNavControls: View {
    @ObservedObject var bridge: WebViewControllerBridge

    var body: some View {
        Button { bridge.goBack() } label: {
            Image(systemName: "chevron.backward").accessibilityLabel("رجوع")
        }
        .disabled(!bridge.canGoBack)

        Button { bridge.toggleDesktopMode() } label: {
            Image(systemName: bridge.isDesktopMode ? "iphone" : "desktopcomputer")
        }
        .accessibilityLabel(bridge.isDesktopMode ? "التبديل لوضع الهاتف" : "التبديل لوضع سطح المكتب")

        if bridge.isLoading {
            Button { bridge.stopLoading() } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("إيقاف التحميل")
        } else {
            Button { bridge.reload() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("إعادة تحميل الصفحة")
        }
    }
}

private struct LauncherLoadingBar: View {
    @ObservedObject var bridge: WebViewControllerBridge

    var body: some View {
        if bridge.isLoading {
            ProgressView(value: min(max(bridge.estimatedProgress, 0.05), 1.0), total: 1.0)
                .progressViewStyle(.linear)
                .tint(.cyan)
        }
    }
}

private struct LauncherErrorBanner: View {
    @ObservedObject var bridge: WebViewControllerBridge

    var body: some View {
        if let message = bridge.lastError {
            HStack(spacing: 8) {
                Image(systemName: bridge.processTerminated ? "arrow.triangle.2.circlepath.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(bridge.processTerminated ? .orange : .red)
                Text(message)
                    .font(.caption2)
                    .lineLimit(2)
                Spacer()
                Button("إعادة تحميل") { bridge.reload() }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                if !bridge.processTerminated {
                    Button { bridge.lastError = nil } label: {
                        Image(systemName: "xmark").font(.caption2)
                    }
                    .accessibilityLabel("إخفاء الخطأ")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background((bridge.processTerminated ? Color.orange : Color.red).opacity(0.14))
        }
    }
}

private struct LauncherSlotPane: View {
    let slot: LauncherWebSlot
    let isSelected: Bool
    let websiteDataStore: WKWebsiteDataStore
    @ObservedObject var bridge: WebViewControllerBridge
    let onPairingDetected: (URL) -> Void

    var body: some View {
        ColabWebView(urlString: slot.urlString, websiteDataStore: websiteDataStore, bridge: bridge, onPairingDetected: onPairingDetected)
            .opacity(isSelected ? 1.0 : 0.01)
            .allowsHitTesting(isSelected)
            .accessibilityHidden(!isSelected || bridge.popup != nil)
            .overlay {
                if isSelected, let child = bridge.popup {
                    VStack(spacing: 0) {
                        HStack {
                            Button("رجوع للدفتر") { bridge.closePopup() }
                            Spacer()
                            Text(verbatim: bridge.popupHost)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.head)
                            Button { child.reload() } label: { Image(systemName: "arrow.clockwise") }
                                .accessibilityLabel("إعادة تحميل النافذة")
                        }
                        .padding(12)
                        Divider()
                        LauncherPopup(child: child).id(ObjectIdentifier(child))
                    }
                    .background(Color(.systemBackground))
                }
            }
    }
}
