import SwiftUI
import WebKit
import UniformTypeIdentifiers
#if os(macOS)
import QuickLookUI
#endif
#if SWIFT_PACKAGE
import MarginCore
#endif

extension AttachmentFormat {
    static var importTypes: [UTType] {
        // Eligibility is a regular-file/path policy, not a preview-format list.
        // Directories remain rejected by FileIndexPolicy and file-picker options.
        [.data]
    }
}

struct GenericFileDescriptor: Equatable {
    let filename: String
    var kind: String {
        let ext = (filename as NSString).pathExtension
        return ext.isEmpty ? "文件" : ext.uppercased() + " 文件"
    }
}

/// An index for an unsupported format never feeds its bytes to a text decoder or
/// launches an application merely because its card became visible.
@MainActor struct GenericFilePreview: View {
    let url: URL
    let filename: String
    var openFile: ((URL) -> Void)? = nil
    private var descriptor: GenericFileDescriptor { GenericFileDescriptor(filename: filename.isEmpty ? url.lastPathComponent : filename) }
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text(descriptor.filename).font(.headline).lineLimit(3).multilineTextAlignment(.center)
            Text(descriptor.kind).font(.caption).foregroundStyle(.secondary)
            Text("此格式可通过系统应用打开。").font(.caption).foregroundStyle(.secondary)
            #if os(macOS)
            Button("打开原文件", action: openOriginal).buttonStyle(.borderedProminent)
                .accessibilityIdentifier("generic-file-open")
            #else
            ShareLink(item: url) { Label("用其他应用打开", systemImage: "square.and.arrow.up") }
                .buttonStyle(.borderedProminent)
            #endif
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("generic-file-preview")
    }
    func openOriginal() {
        guard url.isFileURL else { return }
        if let openFile { openFile(url); return }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #endif
    }
}

#if os(macOS)
@MainActor final class OfficeQuickLookHost: NSView {
    private let preview: QLPreviewView?
    private var pendingURL: URL?
    private var currentURL: URL?
    private var lastStamp: (Date?, UInt64?)?
    private var isTornDown = false
    private var keyObserver: NSObjectProtocol?
    var allowsInteraction = false
    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        preview = QLPreviewView(frame: frameRect, style: .normal)
        super.init(frame: frameRect)
        if let preview {
            preview.autostarts = true
            addSubview(preview)
        }
    }
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    override func layout() {
        super.layout()
        preview?.frame = bounds
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver); self.keyObserver = nil }
        guard let window, !isTornDown else { return }
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncPreviewItem() }
        }
        syncPreviewItem()
    }
    deinit {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        allowsInteraction ? super.hitTest(point) : nil
    }
    override func scrollWheel(with event: NSEvent) {
        if !allowsInteraction {
            var current = superview
            while let view = current {
                if let viewport = view as? CanvasScrollView { viewport.scrollWheel(with: event); return }
                current = view.superview
            }
        }
        super.scrollWheel(with: event)
    }
    override func magnify(with event: NSEvent) {
        // Enclosing CanvasViewport owns zoom uniformly.
    }
    func update(url: URL, interactive: Bool) {
        allowsInteraction = interactive
        pendingURL = url
        guard window != nil, !isTornDown else { return }
        syncPreviewItem()
    }
    private func syncPreviewItem() {
        guard window != nil, !isTornDown, let url = pendingURL else { return }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = (attrs?[.modificationDate] as? Date, (attrs?[.size] as? NSNumber)?.uint64Value)
        if currentURL != url {
            currentURL = url
            lastStamp = stamp
            preview?.previewItem = url as QLPreviewItem
        } else if let prev = lastStamp, prev != stamp {
            lastStamp = stamp
            preview?.refreshPreviewItem()
        }
    }
    func teardown() {
        isTornDown = true
        pendingURL = nil
        currentURL = nil
        // QLPreviewView asserts internally if close() or previewItem = nil runs
        // before activation or after AppKit already deactivated it on window/view removal.
    }
}

@MainActor struct OfficePreview: NSViewRepresentable {
    let url: URL
    var interactive = false
    func makeNSView(context: Context) -> OfficeQuickLookHost {
        let view = OfficeQuickLookHost(frame: .zero)
        view.update(url: url, interactive: interactive)
        return view
    }
    func updateNSView(_ view: OfficeQuickLookHost, context: Context) {
        view.update(url: url, interactive: interactive)
    }
    static func dismantleNSView(_ view: OfficeQuickLookHost, coordinator: ()) {
        view.teardown()
    }
}
#else
@MainActor struct OfficePreview: View {
    let url: URL
    var interactive = false
    var body: some View {
        GenericFilePreview(url: url, filename: url.lastPathComponent)
    }
}
#endif

@MainActor final class AttachmentNavigation: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var html: String?
    private(set) var measurementID = UUID().uuidString
    var heightChanged: ((CGFloat) -> Void)?
    static let measurementScript = """
    (() => {
      const token = document.querySelector('meta[name="libere-attachment-id"]')?.content;
      if (!token || !document.body) return;
      const report = () => {
        const body = document.body, style = getComputedStyle(body);
        const height = Math.max(body.getBoundingClientRect().height, body.scrollHeight) + parseFloat(style.marginTop || 0) + parseFloat(style.marginBottom || 0);
        window.webkit.messageHandlers.libereAttachmentHeight.postMessage({token, height: Math.ceil(height)});
      };
      new ResizeObserver(report).observe(document.body);
      document.fonts?.ready.then(report); report();
    })();
    """
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any],
              data["token"] as? String == measurementID, let height = data["height"] as? Double,
              height.isFinite, height > 0 else { return }
        heightChanged?(min(100_000, max(240, height)))
    }
    func makeView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "libereAttachmentHeight")
        config.userContentController.addUserScript(WKUserScript(source: Self.measurementScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        #if os(macOS)
        let view = AttachmentContentWebView(frame: .zero, configuration: config)
        #else
        let view = WKWebView(frame: .zero, configuration: config)
        #endif
        view.navigationDelegate = self
        #if os(iOS)
        view.isOpaque = false; view.backgroundColor = .white
        #endif
        return view
    }
    func load(_ document: String, in view: WKWebView) {
        if html != document {
            html = document; measurementID = UUID().uuidString
            view.loadHTMLString(document.replacingOccurrences(of: "</head>", with: "<meta name=\"libere-attachment-id\" content=\"\(measurementID)\"></head>"), baseURL: nil)
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let localDocument = action.navigationType == .other && action.targetFrame?.isMainFrame == true
            && action.request.url?.absoluteString == "about:blank"
        decisionHandler(localDocument ? .allow : .cancel)
    }
}

@MainActor struct AttachmentWebView: View {
    let html: String
    var heightChanged: ((CGFloat) -> Void)? = nil
    var body: some View { VectorWebSurface { AttachmentNativeWebView(html: html, heightChanged: heightChanged) } }
}
#if os(macOS)
@MainActor final class AttachmentContentWebView: WKWebView {
    var scrollsWithPaper = false
    private var clearObserver: NSObjectProtocol?
    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        clearObserver = NotificationCenter.default.addObserver(forName: SinglePagePDFView.clearTextSelectionNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let responder = self.window?.firstResponder as? NSView, responder === self || responder.isDescendant(of: self) {
                    self.window?.makeFirstResponder(nil)
                }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError("Use init(frame:configuration:)") }
    deinit {
        if let clearObserver { NotificationCenter.default.removeObserver(clearObserver) }
    }
    override func scrollWheel(with event: NSEvent) {
        if scrollsWithPaper {
            var current = superview
            while let view = current {
                if let viewport = view as? CanvasScrollView { viewport.scrollWheel(with: event); return }
                current = view.superview
            }
        }
        super.scrollWheel(with: event)
    }
}
@MainActor struct AttachmentNativeWebView: NSViewRepresentable {
    let html: String
    var heightChanged: ((CGFloat) -> Void)? = nil
    func makeCoordinator() -> AttachmentNavigation { AttachmentNavigation() }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateNSView(_ view: WKWebView, context: Context) {
        WebVectorScale.apply(to: view)
        (view as? AttachmentContentWebView)?.scrollsWithPaper = heightChanged != nil
        context.coordinator.heightChanged = heightChanged
        context.coordinator.load(html, in: view)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: AttachmentNavigation) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "libereAttachmentHeight")
        coordinator.heightChanged = nil
    }
}
#else
@MainActor struct AttachmentNativeWebView: UIViewRepresentable {
    let html: String
    var heightChanged: ((CGFloat) -> Void)? = nil
    func makeCoordinator() -> AttachmentNavigation { AttachmentNavigation() }
    func makeUIView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateUIView(_ view: WKWebView, context: Context) {
        view.scrollView.isScrollEnabled = heightChanged == nil
        WebVectorScale.apply(to: view)
        context.coordinator.heightChanged = heightChanged; context.coordinator.load(html, in: view)
    }
}
#endif
