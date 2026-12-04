import SwiftUI
import Combine
import UniformTypeIdentifiers

enum WorkspaceLocation {
    static let bookmarkKey = "MarginWorkspaceBookmark"
    static let pathKey = "MarginWorkspacePath"
    static let scopeKey = "MarginWorkspaceUsesSecurityScope"
    static var legacy: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MarginNotes", isDirectory: true) }
    static func restore(from defaults: UserDefaults = .standard) throws -> URL? {
        guard let data = defaults.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        #if os(macOS)
        let scoped = defaults.object(forKey: scopeKey) == nil || defaults.bool(forKey: scopeKey)
        let options: URL.BookmarkResolutionOptions = scoped ? [.withSecurityScope, .withoutUI] : [.withoutUI]
        let url = try URL(resolvingBookmarkData: data, options: options, bookmarkDataIsStale: &stale)
        #else
        let url = try URL(resolvingBookmarkData: data, options: [.withoutUI], bookmarkDataIsStale: &stale)
        #endif
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else {
            throw NSError(domain: "Workspace", code: 1, userInfo: [NSLocalizedDescriptionKey: "上次选择的资料库目前不可用。连接原磁盘或等待 iCloud 文件夹可用后重试，也可以在存储设置中更换位置。"])
        }
        if stale { try remember(url, in: defaults) }
        return url
    }
    static func remember(_ url: URL, in defaults: UserDefaults = .standard) throws {
        #if os(macOS)
        #if MARGIN_LOCAL_BUILD
        // The existing standalone Mac build does not adopt App Sandbox; use its normal URL bookmark API.
        let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let scoped = false
        #else
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        let scoped = true
        #endif
        #else
        let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let scoped = false
        #endif
        defaults.set(data, forKey: bookmarkKey); defaults.set(url.path, forKey: pathKey); defaults.set(scoped, forKey: scopeKey)
    }
}

@MainActor struct WorkspaceSetup: View {
    @ObservedObject var bootstrap: Bootstrap
    var settings = false
    @Environment(\.dismiss) private var dismiss
    @ViewState private var choosing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                AppLogo().frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 12))
            }
            Label(settings ? "资料库存储位置" : "选择你的资料库", systemImage: "folder.badge.gearshape").font(.title2.bold())
            Text("选择一个文件夹保存页面和文件，也可以选择 iCloud Drive 中的文件夹。应用会记住这个位置。").foregroundStyle(.secondary)
            if let store = bootstrap.store { Text(store.repository.root.path).font(.caption.monospaced()).textSelection(.enabled) }
            if let error = bootstrap.error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Button(settings ? "更换文件夹…" : "选择文件夹…") { choose() }.buttonStyle(.borderedProminent)
                if !settings, FileManager.default.fileExists(atPath: WorkspaceLocation.legacy.appendingPathComponent("workspace.json").path) {
                    Button("继续使用原资料库") { bootstrap.open(WorkspaceLocation.legacy, remember: true) }
                }
                if settings { Spacer(); Button("完成") { dismiss() } }
                else if bootstrap.error != nil { Button("重试原位置") { bootstrap.restore() } }
            }
            if settings, let store = bootstrap.store {
                ICloudStorageSettings(files: store.iCloudFiles)
                ScrollBoundaryToggle(store: store)
            }
            if settings { Text("更换位置会打开所选文件夹中的资料库。搬迁时请移动整个资料库文件夹；索引与批注导出不包含原文件。").font(.caption).foregroundStyle(.secondary) }
        }.padding(32).frame(minWidth: 460, idealWidth: 600, minHeight: 260)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                switch result { case .success(let url): bootstrap.open(url, remember: true); case .failure(let error): if (error as? CocoaError)?.code != .userCancelled { bootstrap.error = error.localizedDescription } }
            }
    }
    private func choose() {
        #if os(macOS)
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false; panel.prompt = "使用此资料库"; panel.directoryURL = bootstrap.store?.repository.root
        if panel.runModal() == .OK, let url = panel.url { bootstrap.open(url, remember: true) }
        #else
        choosing = true
        #endif
    }
}

@MainActor private struct ScrollBoundaryToggle: View {
    @ObservedObject var store: AppStore
    var body: some View {
        Toggle("选中块滑到底/顶后继续滑动画布（关闭后仅在块内滚动）", isOn: $store.scrollOuterCanvasAtBlockBoundary)
            .font(.callout)
    }
}

@MainActor struct WorkspaceLoadingView: View {
    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("正在打开资料库…").font(.headline)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background)
            .accessibilityIdentifier("workspace-loading")
            #if os(macOS)
            .frame(minWidth: 980, minHeight: 680)
            #endif
    }
}

@MainActor final class LibraryWindowRegistry: ObservableObject {
    static let shared = LibraryWindowRegistry()
    struct Entry {
        let id: UUID
        weak var bootstrap: Bootstrap?
        var rootURL: URL?
        var service: AgentDocumentService?
    }
    @Published private(set) var entries: [UUID: Entry] = [:]
    @Published var activeWindowID: UUID?

    var activeBootstrap: Bootstrap? {
        if let activeWindowID, let entry = entries[activeWindowID]?.bootstrap { return entry }
        return entries.values.compactMap(\.bootstrap).first
    }

    var activeService: AgentDocumentService? {
        if let activeWindowID, let service = entries[activeWindowID]?.service { return service }
        return entries.values.compactMap(\.service).first
    }

    func register(_ bootstrap: Bootstrap) {
        entries[bootstrap.windowID] = Entry(id: bootstrap.windowID, bootstrap: bootstrap, rootURL: nil, service: nil)
        if activeWindowID == nil { activeWindowID = bootstrap.windowID }
    }

    func activate(_ windowID: UUID) {
        guard entries[windowID] != nil else { return }
        if activeWindowID != windowID { activeWindowID = windowID }
    }

    func canOpen(_ url: URL, in windowID: UUID) -> Bool {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        return !entries.values.contains { entry in
            entry.id != windowID && entry.rootURL?.standardizedFileURL.resolvingSymlinksInPath() == canonical
        }
    }

    func update(windowID: UUID, rootURL: URL?, service: AgentDocumentService?) {
        guard var entry = entries[windowID] else { return }
        entry.rootURL = rootURL
        entry.service = service
        entries[windowID] = entry
        if rootURL != nil { activeWindowID = windowID }
    }

    func unregister(_ windowID: UUID) {
        entries.removeValue(forKey: windowID)
        if activeWindowID == windowID {
            activeWindowID = entries.values.first(where: { $0.rootURL != nil })?.id ?? entries.keys.first
        }
    }

    func service(forWorkspaceID workspaceID: String) -> AgentDocumentService? {
        entries.values.first { $0.service?.workspaceID == workspaceID }?.service
    }

    var openWorkspaces: [(service: AgentDocumentService, active: Bool)] {
        entries.values
            .compactMap(\.service)
            .sorted { $0.workspaceID < $1.workspaceID }
            .map { service in (service, service.workspaceID == activeService?.workspaceID) }
    }
}

@MainActor final class Bootstrap: ObservableObject {
    let windowID = UUID()
    @Published var store: AppStore?
    @Published var error: String?
    @Published var showingStorage = false
    @Published var showingAgent = false
    @Published var showingGuide = false
    @Published var showingGuideTip = false
    @Published var agent: AgentController?
    @Published private(set) var isLoading = false
    private var activeURL: URL?
    private var activeAccess = false
    private var openTask: Task<Void, Never>?
    private var requestID = UUID()
    private let loader: @Sendable (URL, String) async throws -> AppStore.StartupState
    private let guideDefaults: UserDefaults
    init(restoreOnInit: Bool = true,
         registerWindow: Bool = false,
         guideDefaults: UserDefaults = .standard,
         loader: @escaping @Sendable (URL, String) async throws -> AppStore.StartupState = { root, device in
             try await Task.detached(priority: .userInitiated) { try AppStore.prepareStartup(root: root, device: device) }.value
         }) {
        self.loader = loader
        self.guideDefaults = guideDefaults
        if registerWindow { LibraryWindowRegistry.shared.register(self) }
        guard restoreOnInit else { return }
        #if MARGIN_LOCAL_BUILD
        MacWindowCheck.beginStartup()
        #endif
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--data-dir"), index + 1 < args.count {
            open(URL(fileURLWithPath: args[index + 1]), remember: false); return
        }
        #if MARGIN_LOCAL_BUILD
        if let root = MacWindowCheck.fixtureRoot { open(root, remember: false); return }
        #endif
        restore()
    }
    func restore() {
        let request = beginRequest()
        openTask = Task { [weak self] in
            do {
                let url = try await Task.detached(priority: .userInitiated) { try WorkspaceLocation.restore() }.value
                guard let self, self.isCurrent(request) else { return }
                if let url { await self.load(url, remember: false, request: request) }
                else { self.isLoading = false; self.openTask = nil }
            } catch { self?.failed(error, request: request) }
        }
    }
    func open(_ url: URL, remember: Bool) {
        let request = beginRequest()
        openTask = Task { [weak self] in await self?.load(url, remember: remember, request: request) }
    }
    private func beginRequest() -> UUID {
        openTask?.cancel()
        showingGuideTip = false
        requestID = UUID(); isLoading = true; error = nil
        return requestID
    }
    private func isCurrent(_ request: UUID) -> Bool { request == requestID && !Task.isCancelled }
    private func failed(_ error: Error, request: UUID) {
        guard isCurrent(request) else { return }
        self.error = error.localizedDescription; isLoading = false; openTask = nil
    }
    private func load(_ url: URL, remember: Bool, request: UUID) async {
        guard isCurrent(request) else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        var adopted = false
        defer { if accessed && !adopted { url.stopAccessingSecurityScopedResource() } }
        do {
            guard LibraryWindowRegistry.shared.canOpen(url, in: windowID) else {
                throw openError("该资料库已在另一个窗口中打开，请直接切换到对应窗口。")
            }
            if let id = store?.folderOverviewEditingID, store?.finishFolderOverviewEditing(noteID: id) == false {
                throw openError("当前资料库还未保存成功，请先完成保存。")
            }
            store?.finishBlockEditing()
            if let store, !store.saveEditors() { throw openError("当前有文件未保存成功，请先处理编辑区提示。") }
            if let store, store.repository.root.standardizedFileURL.resolvingSymlinksInPath() == url.standardizedFileURL.resolvingSymlinksInPath() {
                guard store.flush() else { throw openError("当前资料库还未保存成功，请先完成保存。") }
                if remember { try WorkspaceLocation.remember(url) }
                store.refreshVisibleReferences()
                isLoading = false; showingStorage = false; openTask = nil
                return
            }
            store?.stopKernels()
            if let store, !store.flush() { throw openError("当前资料库还未保存成功，请先完成保存。") }
            let device = AppStore.deviceIdentifier()
            let prepared = try await loader(url, device)
            // A slow earlier folder or restore must never replace a newer choice.
            guard isCurrent(request) else { return }
            // Keep the previous library until the new one is ready. Menu/agent
            // changes made while loading must also be durable before switching.
            if let id = store?.folderOverviewEditingID, store?.finishFolderOverviewEditing(noteID: id) == false {
                throw openError("当前资料库还未保存成功，请先完成保存。")
            }
            store?.finishBlockEditing()
            if let store, !store.saveEditors() || !store.flush() { throw openError("当前资料库还未保存成功，请先完成保存。") }
            let next = try AppStore(root: url, prepared: prepared)
            if remember { try WorkspaceLocation.remember(url) }
            let args = ProcessInfo.processInfo.arguments
            let windowFixture = (args.contains("--verify-window") && args.contains("--data-dir"))
                || Bundle.main.object(forInfoDictionaryKey: "MarginWindowCheck") as? Bool == true
            if !windowFixture {
                // Updating the app never seeds or restores tutorial pages in an
                // existing library. Old, user-editable examples remain available.
                do {
                    if next.workspace.notes.contains(where: { $0.id == ShowcaseCatalog.rootPageID }) {
                        next.showcaseCatalog = try ShowcaseCatalog.load()
                    }
                }
                catch { next.message = error.localizedDescription }
            }
            agent?.stop()
            if activeAccess { activeURL?.stopAccessingSecurityScopedResource() }
            activeURL = url; activeAccess = accessed; adopted = true
            store = next; error = nil; showingStorage = false
            let controller = AgentController(store: next, sharedHub: true)
            agent = controller
            LibraryWindowRegistry.shared.update(windowID: windowID, rootURL: url, service: controller.service)
            controller.resume()
            isLoading = false; openTask = nil
            if !windowFixture {
                showingGuideTip = GuidePresentation.consumeAutomaticPresentation(isNewLibrary: next.isNewLibrary, defaults: guideDefaults)
            }
        } catch { failed(error, request: request) }
    }
    func closeWindow() {
        openTask?.cancel(); openTask = nil
        if let id = store?.folderOverviewEditingID { _ = store?.finishFolderOverviewEditing(noteID: id) }
        store?.finishBlockEditing()
        _ = store?.saveEditors()
        store?.stopKernels()
        _ = store?.flush()
        #if os(macOS)
        if let store { PDFWindow.shared.closeReaders(for: store) }
        #endif
        agent?.stop()
        if activeAccess { activeURL?.stopAccessingSecurityScopedResource() }
        activeAccess = false; activeURL = nil
        LibraryWindowRegistry.shared.unregister(windowID)
        store = nil; agent = nil
    }
    private func openError(_ message: String) -> NSError {
        NSError(domain: "Workspace", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }
    func presentGuide() { showingGuideTip = false; showingGuide = true }
    func dismissGuideTip() { showingGuideTip = false }
}
