import SwiftUI
import Combine

// Name the public property-wrapper type explicitly; some SDKs also export a State macro.
typealias ViewState<Value> = SwiftUI.State<Value>

private struct ActiveBootstrapKey: FocusedValueKey {
    typealias Value = Bootstrap
}

extension FocusedValues {
    var activeBootstrap: Bootstrap? {
        get { self[ActiveBootstrapKey.self] }
        set { self[ActiveBootstrapKey.self] = newValue }
    }
}

#if os(macOS)
@MainActor private final class WindowFocusObserverView: NSView {
    var onBecomeKey: () -> Void = {}
    private var observer: NSObjectProtocol?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        guard let window else { return }
        if window.isKeyWindow { onBecomeKey() }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onBecomeKey() }
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}

private struct WindowFocusObserver: NSViewRepresentable {
    let onBecomeKey: () -> Void
    func makeNSView(context: Context) -> WindowFocusObserverView { WindowFocusObserverView() }
    func updateNSView(_ view: WindowFocusObserverView, context: Context) { view.onBecomeKey = onBecomeKey }
}
#endif

@MainActor private struct LibraryWindowScene: View {
    @StateObject private var bootstrap = Bootstrap(restoreOnInit: LibraryWindowRegistry.shared.entries.isEmpty, registerWindow: true)
    var body: some View {
        Group {
            if let store = bootstrap.store {
                LibraryView(store: store, openStorage: { bootstrap.showingStorage = true }, openAgent: { bootstrap.showingAgent = true },
                            openGuide: bootstrap.presentGuide, showGuideTip: bootstrap.showingGuideTip,
                            dismissGuideTip: bootstrap.dismissGuideTip).preferredColorScheme(.light)
                    .id(store.repository.root)
                    .navigationTitle(store.repository.root.lastPathComponent)
                    .overlay { if bootstrap.isLoading { WorkspaceLoadingView() } }
                    .sheet(isPresented: $bootstrap.showingStorage) { WorkspaceSetup(bootstrap: bootstrap, settings: true) }
                    .sheet(isPresented: $bootstrap.showingAgent) { if let agent = bootstrap.agent { AgentSettings(controller: agent) } }
                    .sheet(isPresented: $bootstrap.showingGuide) { FeatureGuideView(store: store) }
                #if MARGIN_LOCAL_BUILD
                    .task { await MacWindowCheck.observe(store: store) }
                #endif
            }
            else if bootstrap.isLoading { WorkspaceLoadingView() }
            else { WorkspaceSetup(bootstrap: bootstrap) }
        }
        .focusedSceneValue(\.activeBootstrap, bootstrap)
        #if os(macOS)
        .background(WindowFocusObserver { LibraryWindowRegistry.shared.activate(bootstrap.windowID) }.frame(width: 0, height: 0))
        #endif
        .onDisappear { bootstrap.closeWindow() }
    }
}

@main @MainActor struct MarginNotesApp: App {
    @FocusedValue(\.activeBootstrap) private var focusedBootstrap: Bootstrap?
    @Environment(\.openWindow) private var openWindow
    private var activeBootstrap: Bootstrap? { focusedBootstrap ?? LibraryWindowRegistry.shared.activeBootstrap }
    var body: some Scene {
        WindowGroup(AppBrand.name, id: "library") {
            LibraryWindowScene()
        }
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        #endif
        .commands {
            CommandGroup(after: .newItem) {
                Button("新建资料库窗口") { openWindow(id: "library") }.keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .pasteboard) {
                Button("剪切") { activeBootstrap?.store?.cutFocused() }.keyboardShortcut("x", modifiers: .command)
                    .disabled(activeBootstrap?.store?.canCutFocused != true)
                Button("复制") { activeBootstrap?.store?.copyFocused() }.keyboardShortcut("c", modifiers: .command)
                Button("粘贴") { activeBootstrap?.store?.pasteFocused() }.keyboardShortcut("v", modifiers: .command)
                Button("移动到这里") { activeBootstrap?.store?.moveFocused() }.keyboardShortcut("v", modifiers: [.command, .option])
                Divider()
                Button("全选框内内容") { activeBootstrap?.store?.selectAllFocused() }.keyboardShortcut("a", modifiers: .command)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("撤销") { activeBootstrap?.store?.undoFocused() }.keyboardShortcut("z", modifiers: .command)
                Button("重做") { activeBootstrap?.store?.redoFocused() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandMenu("笔记") {
                Button("搜索与快速跳转") { activeBootstrap?.store?.showingQuickSearch = true }.keyboardShortcut("k", modifiers: .command)
                Button("显示/隐藏批注连线") { activeBootstrap?.store?.multiSelection.showConnections.toggle() }
                Divider()
                Button("功能教程") { activeBootstrap?.presentGuide() }.disabled(activeBootstrap?.store == nil)
                Button("示例场景") { activeBootstrap?.store?.openShowcase() }
                Divider()
                Button("新建笔记") { activeBootstrap?.store?.create() }.keyboardShortcut("n", modifiers: .command)
                Button("新建子页面") { if let store = activeBootstrap?.store { store.create(parent: store.selection) } }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("粘贴为链接块") { activeBootstrap?.store?.pasteLink() }.keyboardShortcut("v", modifiers: [.command, .option, .shift])
                Button("插入文字框") { activeBootstrap?.store?.insert(.text) }.keyboardShortcut("t", modifiers: [.command, .shift])
                Button("插入公式") { activeBootstrap?.store?.insert(.formula) }.keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
                Button("加粗") { activeBootstrap?.store?.formatText(.bold) }.keyboardShortcut("b", modifiers: .command)
                Button("斜体") { activeBootstrap?.store?.formatText(.italic) }.keyboardShortcut("i", modifiers: .command)
                Button("荧光标记") { activeBootstrap?.store?.formatText(.highlight) }.keyboardShortcut("h", modifiers: [.command, .shift])
                Button("增大字号") { activeBootstrap?.store?.formatText(.grow(2)) }.keyboardShortcut("=", modifiers: [.command, .shift])
                Button("减小字号") { activeBootstrap?.store?.formatText(.grow(-2)) }.keyboardShortcut("-", modifiers: [.command, .shift])
                #if os(macOS)
                Button("显示字体") { if let store = activeBootstrap?.store { FontPanel.shared.show(store) } }.keyboardShortcut("t", modifiers: .command)
                #endif
                Button("放大页面") { if let store = activeBootstrap?.store { store.fitToWidth = false; store.zoom = min(6, store.zoom + 0.1) } }.keyboardShortcut("=", modifiers: .command)
                Button("缩小页面") { if let store = activeBootstrap?.store { store.fitToWidth = false; store.zoom = max(0.25, store.zoom - 0.1) } }.keyboardShortcut("-", modifiers: .command)
                Button("铺满页面宽度") { activeBootstrap?.store?.fitToWidth = true }.keyboardShortcut("0", modifiers: .command)
                Divider()
                Button("撤销画布操作") { activeBootstrap?.store?.undo() }.keyboardShortcut("z", modifiers: [.command, .option])
                Button("重做画布操作") { activeBootstrap?.store?.redo() }.keyboardShortcut("z", modifiers: [.command, .option, .shift])
                Button("保存到本机") { activeBootstrap?.store?.saveEditors(); activeBootstrap?.store?.flush() }.keyboardShortcut("s", modifiers: .command)
                Button("恢复未完成的文件移动") { activeBootstrap?.store?.clipboardMoves.recoverPending() }
                Button("存储位置…") { activeBootstrap?.showingStorage = true }
                Button("Agent 接入…") { activeBootstrap?.showingAgent = true }.disabled(activeBootstrap?.agent == nil)
            }
        }
        #if os(macOS)
        Settings {
            if let bootstrap = activeBootstrap {
                WorkspaceSetup(bootstrap: bootstrap, settings: true)
            } else {
                WorkspaceSetup(bootstrap: Bootstrap(restoreOnInit: false, registerWindow: false), settings: true)
            }
        }
        #endif
    }
}
