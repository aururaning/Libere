import SwiftUI
import Combine
import UniformTypeIdentifiers
import PDFKit
#if SWIFT_PACKAGE
import MarginCore
#endif

struct NoteTree: Identifiable {
    let note: Note
    var children: [NoteTree]?
    var id: UUID { note.id }
    static func build(_ workspace: Workspace) -> [NoteTree] {
        let alive = workspace.notes.filter { !$0.deleted }
        let ids = Set(alive.map(\.id))
        let children = Dictionary(grouping: alive, by: \.parentID).mapValues { $0.sorted(by: Workspace.sidebarLess) }
        var visited: Set<UUID> = []
        func branch(_ note: Note) -> NoteTree {
            visited.insert(note.id)
            var nested: [NoteTree] = []
            for child in children[note.id] ?? [] where !visited.contains(child.id) {
                nested.append(branch(child))
            }
            return NoteTree(note: note, children: nested.isEmpty ? nil : nested)
        }
        let roots = alive.filter { $0.parentID == nil || !ids.contains($0.parentID!) }.sorted(by:Workspace.sidebarLess)
        var result: [NoteTree] = []
        for root in roots where !visited.contains(root.id) { result.append(branch(root)) }
        // A malformed/imported parent cycle must not make pages disappear.
        for note in alive where visited.insert(note.id).inserted { result.append(NoteTree(note: note, children: nil)) }
        return result
    }
}

@MainActor struct LibraryView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: AppStore
    var openStorage: () -> Void = {}
    var openAgent: () -> Void = {}
    var openGuide: () -> Void = {}
    var showGuideTip = false
    var dismissGuideTip: () -> Void = {}
    @Environment(\.scenePhase) private var phase
    @ViewState private var showingImporter = false
    @ViewState private var importingBackup = false
    @ViewState private var importCollapsed = false
    @ViewState private var exporting = false
    @ViewState private var backup: BackupDocument?
    @ViewState private var inspector = false
    @ViewState private var showingReferences = false
    @ViewState private var referenceAsPage = false
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 210, ideal: 245, max: 320)
        } detail: {
            VStack(spacing: 0) {
                if store.showTrash { trashView }
                else if let note = store.note {
                    titlebar(note)
                    if note.id == ShowcaseCatalog.rootPageID, let catalog = store.showcaseCatalog {
                        ShowcaseHome(store: store, catalog: catalog)
                    }
                    else if note.isFolder { folderView(note) }
                    else {
                        if let scene = store.showcaseCatalog?.scenario(containing: note.id) { ShowcaseGuide(store: store, scenario: scene) }
                        tools
                        if store.tool == .ink {
                            ScrollView(.horizontal, showsIndicators: false) { InkControls(store: store).padding(.horizontal, 20).padding(.vertical, 7) }
                            Divider()
                        }
                        HStack(spacing: 0) {
                            NoteCanvas(store: store, note: note)
                            if inspector { Divider(); InspectorView(store: store).frame(width: 216) }
                        }
                    }
                } else {
                    ContentUnavailableView { Label("留一页给新的想法", systemImage: "square.and.pencil") }
                    description: { Text("新建笔记，或从左侧选择已有页面。") }
                    actions: { Button("新建笔记") { store.create() }.buttonStyle(.borderedProminent) }
                }
                if let note = store.note, !store.showTrash {
                    DisclosureGroup("标签与引用") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                PageTagsEditor(store: store, noteID: note.id)
                                BacklinksView(store: store, noteID: note.id)
                            }
                        }.frame(maxHeight: 240)
                    }.font(.caption).padding(.horizontal, 16).padding(.vertical, 6)
                }
                statusbar
            }
        }
        .tint(Palette.accent)
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: importingBackup ? [.marginBackup, .json] : AttachmentFormat.importTypes) { result in
            do {
                let url = try result.get()
                if importingBackup { try store.importBackup(url) }
                else { store.importFile(url, collapsed: importCollapsed) }
            } catch let error as CocoaError where error.code == .userCancelled {
                return
            } catch { store.message = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: backup, contentType: .marginBackup, defaultFilename: "\(AppBrand.name)-Backup") { result in
            if case .failure(let error) = result { store.message = error.localizedDescription }
        }
        .sheet(item:$store.deletionRequest) { request in DeletePageSheet(store:store,id:request.id) }
        .sheet(item: $store.purgeRequest) { request in PurgePagesSheet(store: store, request: request) }
        .sheet(isPresented: $store.showingQuickSearch) { QuickSearchView(store: store) }
        .sheet(isPresented: Binding(get: { store.movingPageID != nil }, set: { if !$0 { store.movingPageID = nil } })) {
            if let id = store.movingPageID { MovePageSheet(store: store, pageID: id) }
        }
        .sheet(item: $store.formulaEditor) { block in FormulaEditor(store: store, block: block) }
        .sheet(isPresented: $showingReferences) { FileReferencePicker(store: store, asPage: referenceAsPage) }
        .alert("提示", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("知道了", role: .cancel) { store.message = nil }
        } message: { Text(store.message ?? "") }
        .onChange(of: store.selection) { _, _ in store.blockSelection = nil; store.tool = .select; store.formatting.clear(); store.showTrash = false }
        .onChange(of: phase) { _, next in
            if next == .active {
                store.refreshVisibleReferences()
                Task { await store.cloud?.refresh() }
            } else {
                if let id = store.folderOverviewEditingID { store.finishFolderOverviewEditing(noteID: id) }
                store.saveEditors(); store.flush()
            }
        }
        .background(LibraryClipboardScope(store: store).frame(width: 0, height: 0))
        .overlayPreferenceValue(GuideButtonAnchorKey.self) { anchor in
            if showGuideTip, let anchor {
                GeometryReader { geometry in
                    GuideTipLayer(target: geometry[anchor], size: geometry.size,
                                  dismiss: dismissGuideTip, openGuide: openGuide)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                ClipboardMoveStatusView(coordinator: store.clipboardMoves)
                ClipboardPasteStatusView(coordinator: store.clipboardPastes)
            }
        }
        .onReceive(timer) { _ in if phase == .active { Task { await store.cloud?.refresh(); await store.maintainICloudFiles() } } }
        .task { await store.maintainICloudFiles() }
        .task { if UserDefaults.standard.bool(forKey: "MarginCloudEnabled") { store.enableCloud() } }
        #if os(macOS)
        .frame(minWidth: 980, minHeight: 680)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            if let id = store.folderOverviewEditingID { store.finishFolderOverviewEditing(noteID: id) }
            store.iCloudFiles.persist(); store.stopKernels(); store.flush()
        }
        #else
        .fullScreenCover(item: $store.readerBlock) { block in
            if let id = store.selection { AttachmentReader(store: store, noteID: id, block: block, initialPage: store.readerInitialPage) }
        }
        #endif
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField("搜索标题与笔记", text: $store.search).textFieldStyle(.plain) }.padding(9).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 6)
            ScrollViewReader { proxy in
            List(selection: Binding(get: { store.selection }, set: { if let id = $0 { store.select(id) } })) {
                Section {
                    SidebarRootRow(store: store)
                    if store.search.isEmpty {
                        ForEach(sidebarItems, id: \.note.id) { item in
                            PageDragRow(store:store,note:item.note) {
                            HStack(spacing: 5) {
                                if item.hasChildren {
                                    SidebarDisclosureButton(pageID: item.note.id, title: item.note.title,
                                        expanded: store.expandedPages.contains(item.note.id), selected: store.selection == item.note.id) {
                                        Motion.perform(reduceMotion: reduceMotion) {
                                            if store.expandedPages.contains(item.note.id) { store.expandedPages.remove(item.note.id) }
                                            else { store.expandedPages.insert(item.note.id) }
                                        }
                                    }
                                } else { Color.clear.frame(width: SidebarDisclosureButton.size.width, height: SidebarDisclosureButton.size.height) }
                                row(item.note)
                            }.padding(.leading, CGFloat(item.depth) * 14)
                            }.tag(item.note.id).id(item.note.id)
                        }
                    } else {
                        ForEach(store.workspace.notes.filter { !$0.deleted && ($0.title.localizedCaseInsensitiveContains(store.search) || $0.summary.localizedCaseInsensitiveContains(store.search)) }) { note in PageDragRow(store:store,note:note) { row(note) }.tag(note.id) }
                    }
                }
            }.listStyle(.sidebar).background(SidebarKeyboard(store:store))
                .onChange(of: store.selection) { _, id in if let id { proxy.scrollTo(id) } }
                .onChange(of: store.renaming) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
            }
            HStack {
                Menu { Button("新建笔记") { store.create() }; Button("新建文件夹") { store.create(folder: true) }; Button("引用文件为子页面") { referenceAsPage = true; showingReferences = true } }
                label: { Label("新建", systemImage: "plus") }
                Spacer()
                Button { store.showTrash.toggle() } label: { Image(systemName: "shippingbox") }.buttonStyle(.plain).accessibilityLabel("回收站").help("回收站")
                Menu {
                    Button("导出索引与批注") { do { backup = try store.backup(); exporting = true } catch { store.message = error.localizedDescription } }
                    Button("导入索引与批注") { importingBackup = true; showingImporter = true }
                    Button("Agent 接入…",action:openAgent)
                    Toggle("删除含子项时提示",isOn:$store.confirmSubtreeDeletion)
                    Toggle("选中块滑到底/顶后继续滑动画布", isOn: $store.scrollOuterCanvasAtBlockBoundary)
                    Divider()
                    Button("启用 iCloud") { store.enableCloud() }
                    Button("存储位置…", action: openStorage)
                    Divider()
                    Button("下载本页的 iCloud 文件") { store.iCloudFiles.downloadPage(store.currentPageFileURLs) }
                        .disabled(store.currentPageFileURLs.isEmpty)
                    Button("释放本页未使用的本地下载") {
                        Task { await store.iCloudFiles.releasePage(store.currentPageFileURLs, isProtected: { store.isICloudFileProtected($0, includingCurrentPage: false) }) }
                    }.disabled(store.currentPageFileURLs.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
            }.padding(16)
        }
    }
    private var sidebarItems: [(note: Note, depth: Int, hasChildren: Bool)] {
        let index = store.treeIndex
        var result: [(note: Note, depth: Int, hasChildren: Bool)] = []
        result.reserveCapacity(index.noteByID.count)
        var visited: Set<UUID> = []
        func visit(_ note: Note, depth: Int) {
            guard visited.insert(note.id).inserted else { return }
            let children = index.children(of: note.id)
            result.append((note, depth, !children.isEmpty))
            if store.expandedPages.contains(note.id) {
                for child in children { visit(child, depth: depth + 1) }
            }
        }
        for root in index.children(of: nil) { visit(root, depth: 0) }
        return result
    }
    private func row(_ note: Note) -> some View {
        HStack(spacing: 6) {
            Image(systemName: note.isFolder ? "folder" : "doc.text").foregroundStyle(.secondary)
            if store.renaming == note.id {
                SidebarNameField(text: $store.renameDraft, commit: {
                    guard store.renaming == note.id else { return true }
                    store.commitRename(); return store.renaming == nil
                }, cancel: { if store.renaming == note.id { store.cancelRename() } }, owner: store, noteID: note.id).frame(height: 23)
            }
            else { Text(note.title.isEmpty ? "未命名" : note.title) }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                if store.showTrash && store.renaming != note.id { store.select(note.id) }
            })
            .lineLimit(1).contextMenu {
                pageActions(note)
            }
    }
    @ViewBuilder private func pageActions(_ note: Note) -> some View {
        Button("复制（⌘C）") { _ = store.copyPage(note.id) }
        Button("粘贴页面或文件夹到这里（⌘V）") { store.pastePages(into: note.id) }
        Button("移动到这里（⌘⌥V）") { store.pastePages(into: note.id, move: true) }
        if note.sourceNoteID != nil { Button("前往原页面") { store.revealPageSource(note.id) } }
        Divider()
        Button("重命名（Enter）") { store.beginRename(note.id) }
        Button("新建子页面") { store.create(parent: note.id) }
        Button("新建子文件夹") { store.create(folder: true, parent: note.id) }
        Button("引用文件为子页面") { store.select(note.id); referenceAsPage = true; showingReferences = true }
        Button("移动到…") { store.movingPageID = note.id }
        Button("移入回收站（⌘⌫）", role: .destructive) { store.requestTrash(note.id) }
        #if os(macOS)
        Button("打开原文件夹") { if store.flush() { NSWorkspace.shared.open(store.directories.directory(for: note.id, in: store.workspace)) } }
        #endif
    }
    private func titlebar(_ note: Note) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(breadcrumb(note)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                PageTitleField(noteID: note.id, title: note.title, commit: { store.renamePage($0, to: $1) }, owner: store)
                    .id(note.id).frame(height: 31)
            }
            Spacer()
            Button(action: openGuide) { Image(systemName: "questionmark.circle").frame(width: 32, height: 32).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("功能教程").accessibilityLabel("功能教程")
                .accessibilityIdentifier("feature-guide-button")
                .anchorPreference(key: GuideButtonAnchorKey.self, value: .bounds) { $0 }
            if !note.isFolder {
                Button { inspector.toggle() } label: { Image(systemName: "sidebar.right") }.buttonStyle(.plain).help("画布与批注设置")
            }
            if note.isFolder {
                Button("子文件夹", systemImage: "folder.badge.plus") { store.create(folder: true, parent: note.id) }
                    .buttonStyle(.plain).help("新建子文件夹").accessibilityIdentifier("new-child-folder")
            }
            Button("子页面", systemImage: "doc.badge.plus") { store.create(parent: note.id) }.buttonStyle(.plain).help("新建子页面")
        }.padding(.horizontal, 16).padding(.vertical, 10).background(.background)
    }
    private func breadcrumb(_ note: Note) -> String {
        var titles: [String] = []; var id = note.parentID; var visited: Set<UUID> = [note.id]
        while let next = id, !visited.contains(next), let parent = store.workspace.notes.first(where: { $0.id == next }) {
            titles.insert(parent.title, at: 0); visited.insert(next); id = parent.parentID
        }
        return (["知识库"] + titles).joined(separator: "  /  ")
    }
    private var tools: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 13) {
                ForEach(EditorTool.allCases, id: \.self) { tool in
                    Button { choose(tool) } label: {
                        Group {
                            if tool == .text { Text(tool.title) }
                            else { Label(tool.title, systemImage: tool.icon) }
                        }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 7)
                            .background(store.tool == tool ? Palette.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain)
                }
                Divider().frame(height: 20)
                Button { store.insert(.formula) } label: { Label("公式", systemImage: "function") }.buttonStyle(.plain)
                Menu {
                    Button("添加索引并展开") { importCollapsed = false; importingBackup = false; showingImporter = true }
                    Button("添加索引并收起") { importCollapsed = true; importingBackup = false; showingImporter = true }
                } label: { Label("添加文件索引", systemImage: "doc.badge.plus") }
                Menu {
                    ForEach(LinkDisplayMode.allCases, id: \.self) { mode in Button("粘贴为" + mode.title) { store.pasteLink(mode: mode) } }
                } label: { Label("粘贴链接", systemImage: "link") }
                Button { referenceAsPage = false; showingReferences = true } label: { Label("引用", systemImage: "doc.on.doc") }.buttonStyle(.plain)
                Divider().frame(height: 20)
                Button { store.undo() } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(.plain).disabled(!store.canUndo).help("撤销画布操作")
                Button { store.redo() } label: { Image(systemName: "arrow.uturn.forward") }.buttonStyle(.plain).disabled(!store.canRedo)
                Button { store.fitToWidth = false; store.zoom = max(0.25, store.zoom - 0.1) } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.plain)
                Text("\(Int(store.zoom * 100))%").font(.caption.monospacedDigit()).frame(width: 38)
                Button { store.fitToWidth = false; store.zoom = min(6, store.zoom + 0.1) } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.plain)
                Button { store.fitToWidth = true } label: { Image(systemName: "arrow.left.and.right") }.buttonStyle(.plain).help("铺满页面宽度")
            }.padding(.horizontal, 20).padding(.vertical, 9)
        }.background(.background).overlay(alignment: .bottom) { Divider() }
    }
    private func choose(_ tool: EditorTool) {
        if tool == .anchor {
            guard let block = store.block else { store.message = "先选中要批注的内容块。"; return }
            store.addAnnotation(to: block.id); return
        }
        store.tool = tool
        if tool != .select { store.formatting.clear() }
    }
    private var statusbar: some View {
        HStack(spacing: 8) {
            Circle().fill(store.saveStatus == "已保存到本机" ? Palette.accent : Color.secondary).frame(width: 5, height: 5)
            Text(store.saveStatus)
            if let progress = store.operationProgress {
                Divider().frame(height: 12)
                if let completed = progress.completed, let total = progress.total, total > 0 {
                    ProgressView(value: Double(min(completed, total)), total: Double(total))
                        .progressViewStyle(.linear).frame(width: 110)
                    Text("\(progress.title) (\(completed)/\(total))").lineLimit(1)
                } else {
                    ProgressView().progressViewStyle(.linear).frame(width: 90)
                    Text(progress.title).lineLimit(1)
                }
            }
            Spacer()
            Button { if store.cloud == nil { store.enableCloud() } else { Task { await store.cloud?.refresh(); await store.maintainICloudFiles() } } } label: {
                Label(store.cloudStatus, systemImage: "icloud")
            }.buttonStyle(.plain)
        }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 18).frame(height: 29).background(.background)
            .animation(Motion.animation(Motion.gentle, reduceMotion: reduceMotion), value: store.operationProgress)
    }
    private func folderView(_ note: Note) -> some View {
        let children = store.workspace.children(note.id)
        let childCounts = Dictionary(grouping: store.workspace.notes.filter { !$0.deleted }, by: \.parentID).mapValues(\.count)
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                FolderOverview(store: store, noteID: note.id).id(note.id)
                if children.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("文件夹还是空的").font(.headline)
                        HStack {
                            Button("新建子笔记", systemImage: "doc.badge.plus") { store.create(parent: note.id) }
                            Button("新建子文件夹", systemImage: "folder.badge.plus") { store.create(folder: true, parent: note.id) }
                            Button("引用文件", systemImage: "link") { store.select(note.id); referenceAsPage = true; showingReferences = true }
                        }.buttonStyle(.bordered)
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(.background, in: RoundedRectangle(cornerRadius: 14))
                }
                Text("\(children.count) 个子项目").font(.subheadline).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 18)], spacing: 18) {
                    ForEach(children) { child in
                        let summary = child.summary
                        Button { store.select(child.id) } label: {
                            VStack(alignment: .leading, spacing: 12) {
                                Image(systemName: child.isFolder ? "folder.fill" : "doc.text").font(.title2).foregroundStyle(Palette.accent)
                                Text(child.title).font(.headline).lineLimit(2)
                                Text(summary.isEmpty ? "留一页给新的想法" : summary).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                Spacer(minLength: 0)
                                Text("\(child.blocks.count) 个内容块 · \(childCounts[child.id] ?? 0) 个子项目").font(.caption2).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 160).padding(20).background(.background, in: RoundedRectangle(cornerRadius: 14))
                        }.buttonStyle(.plain).contextMenu { pageActions(child) }
                            .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
                                store.indexDroppedFiles(providers: providers, at: nil, noteID: child.id)
                            }
                    }
                }
            }.padding(28)
                .background(FolderWheelRouter(store: store, pageID: note.id).frame(width: 0, height: 0))
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.desk)
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
                store.indexDroppedFiles(providers: providers, at: nil, noteID: note.id)
            }
    }
    private var trashView: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("回收站").font(.title.bold())
                Spacer()
                Button("返回页面") { store.showTrash = false }
                Button("清空回收站", role: .destructive) { store.requestPurge() }.disabled(!store.workspace.notes.contains(where: \.deleted))
            }.padding()
            Text("永久清除只移除页面与批注记录，原文件保留。清空前会再次确认。")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            List(store.workspace.notes.filter(\.deleted)) { note in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(note.title, systemImage: note.isFolder ? "folder" : "doc.text")
                        Text("原位置：" + (note.originalParentPath ?? "旧记录未记录位置")).font(.caption).foregroundStyle(.secondary)
                        if let date = note.deletedAt { Text(date, style: .date).font(.caption2).foregroundStyle(.secondary) }
                        if !note.summary.isEmpty { Text(note.summary).font(.caption).lineLimit(3).foregroundStyle(.secondary) }
                        else if !note.blocks.filter(\.isFilePlugin).isEmpty {
                            Text(note.blocks.filter(\.isFilePlugin).prefix(4).map(\.assetName).joined(separator: " · ")).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                        }
                        if note.ink?.isEmpty == false { Label("含手写批注", systemImage: "pencil.tip").font(.caption2).foregroundStyle(.secondary) }
                    }
                    Spacer(); Button("恢复") { store.recover(note.id) }
                    Button("永久清除", role: .destructive) { store.requestPurge(note.id) }
                }
            }
        }
    }
}

@MainActor struct InspectorView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("画布").font(.headline)
                Picker("纸张", selection: Binding(get: { store.note?.paper ?? .continuous }, set: { store.changePaper($0) })) {
                    ForEach(PaperKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("显示点阵", isOn: $store.grid)
                Toggle("文字吸附对齐", isOn: $store.snap)
                Button("整理版面", systemImage: "square.grid.2x2") { store.arrange() }
                Divider()
                if let block = store.block {
                    Text(block.kind == .pdf ? "资料与批注" : "内容块").font(.headline)
                    Toggle("锁定位置与大小", isOn: Binding(get: { block.locked }, set: { value in store.checkpoint(); store.editBlock(block.id) { $0.locked = value } }))
                    Text("\(Int(block.frame.width)) × \(Int(block.frame.height))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if block.kind == .text { textControls(block) }
                    if block.kind == .formula {
                        Button("编辑公式") { store.formulaEditor = block }
                        Stepper("字号 \(Int(block.fontSize))", value: Binding(get: { block.fontSize }, set: { value in store.editBlock(block.id) { $0.fontSize = value } }), in: 12...64, step: 2)
                    }
                    if block.kind.hasAttachment {
                        Button("阅读与页内批注", systemImage: "pencil.and.outline") { store.openAttachment(block) }
                        Text("附件内的手写与文字按页保存。下方批注点属于页外，翻页时保持原位。").font(.caption).foregroundStyle(.secondary)
                    }
                    anchorControls(block)
                    if block.anchorID != nil { Button("解除批注关联") { store.checkpoint(); store.editBlock(block.id) { $0.anchorID = nil } } }
                    Button("删除内容块", role: .destructive) { store.deleteBlock(block.id) }.disabled(block.locked)
                } else {
                    Label("点击内容块边缘，查看设置。", systemImage: "cursorarrow").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                Text("手写始终自由，不参与吸附和重排。").font(.caption).foregroundStyle(.secondary)
            }.font(.system(size: 12)).padding(18)
        }.background(.background)
    }
    @ViewBuilder private func anchorControls(_ block: Block) -> some View {
        Button(block.kind.hasAttachment ? "添加页外文字批注" : "添加文字批注", systemImage: "text.bubble") { store.addAnnotation(to: block.id) }
        Button("自定批注点位置", systemImage: "scope") { store.selectBlock(block.id); store.tool = .anchor }
        Text("文字批注自动放在附近空位；点击圆点可继续编辑。自定位置后自动回到选择。").font(.caption).foregroundStyle(.secondary)
        ForEach(store.note?.anchors.filter { $0.ownerID == block.id } ?? []) { anchor in
            VStack(alignment: .leading, spacing: 6) {
                TextField("名称", text: Binding(get: { anchor.label }, set: { label in store.edit { note in if let i = note.anchors.firstIndex(where: { $0.id == anchor.id }) { note.anchors[i].label = label } } }))
                Picker("对齐", selection: Binding(get: { anchor.edge }, set: { store.changeAnchor(anchor.id, edge: $0) })) {
                    ForEach(AnchorEdge.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden()
                HStack { Button("打开批注") { store.annotate(anchor) }; Spacer(); Button(role: .destructive) { store.removeAnchor(anchor.id) } label: { Image(systemName: "trash") } }
            }.padding(10).background(Palette.desk, in: RoundedRectangle(cornerRadius: 8))
        }
    }
    private func textControls(_ block: Block) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !block.usesMarkdown {
                Button("使用 Markdown 编辑") { store.checkpoint(); store.formatting.clear(); store.editBlock(block.id) { $0.textFormat = .markdown } }
            }
            Text("先点击文字或选中一段文字，再设置格式。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { store.formatText(.bold) } label: { Image(systemName: "bold") }
                Button { store.formatText(.italic) } label: { Image(systemName: "italic") }
                Button { store.formatText(.highlight) } label: { Image(systemName: "highlighter") }
            }
            HStack { Button("A−") { store.formatText(.grow(-2)) }; Button("A+") { store.formatText(.grow(2)) } }
            if block.usesMarkdown {
                HStack {
                    Button("行内公式") { store.formatText(.inlineFormula) }
                    Button("独立公式") { store.formatText(.displayFormula) }
                }
                Text("$…$ 行内 · $$…$$ 独立\n编辑时输入源码，预览时排版。字体和字号作用于整个 Markdown 框。").font(.caption).foregroundStyle(.secondary)
            }
            Menu("字体") {
                Button("系统字体") { store.formatText(.font("system")) }
                Button("宋体") { store.formatText(.font("Songti SC")) }
                Button("苹方") { store.formatText(.font("PingFang SC")) }
                Button("等宽字体") { store.formatText(.font("Menlo")) }
            }
            Toggle("左侧强调线", isOn: Binding(get: { block.quote }, set: { value in store.editBlock(block.id) { $0.quote = value } }))
            Picker("底色", selection: Binding(get: { block.tint }, set: { value in store.editBlock(block.id) { $0.tint = value } })) {
                Text("白色").tag("paper"); Text("浅灰").tag("gray"); Text("浅蓝").tag("blue")
                if block.tint == "yellow" { Text("浅灰").tag("yellow") }; if block.tint == "green" { Text("浅蓝").tag("green") }
            }
        }
    }
}

@MainActor struct AttachmentReader: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: AppStore
    let noteID: UUID
    let block: Block
    @ObservedObject var navigation = AttachmentReaderNavigation()
    var initialPage: Int? = nil
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @ViewState private var page = 0
    @ViewState private var pageCount = 0
    @ViewState private var loadedContent: String?
    @ViewState private var mode = "read"
    @ViewState private var zoom = 1.0
    @ViewState private var notebook: NotebookSession?
    @ViewState private var textFile: TextFileSession?
    @ViewState private var exportOriginal = false
    @ViewState private var original: AttachmentExport?
    @ViewState private var showingThumbnails = false
    private var current: Block? { store.workspace.notes.first { $0.id == noteID && !$0.deleted }?.blocks.first { $0.id == block.id } }
    private var paging: AttachmentPagination { AttachmentPagination(page: page, pageCount: pageCount) }
    private var modeSelection: Binding<String> {
        Binding(get: { mode }, set: { next in
            guard next != mode, store.prepareAttachmentNavigation() else { return }
            mode = next
            showingThumbnails = false
        })
    }
    var body: some View {
        if let current {
            ICloudFileGate(files: store.iCloudFiles, url: store.attachmentURL(for: current), close: close) { readerContent }
        } else { readerContent }
    }
    private var readerContent: some View {
        NavigationStack {
            if let current {
                VStack(spacing: 0) {
                    HStack {
                        Picker("批注方式", selection: modeSelection) {
                            Text("浏览").tag("read"); Text("手写").tag("ink"); Text("文字批注").tag("text")
                            if AttachmentFormat(filename: current.assetName) == .notebook { Text("Notebook").tag("notebook") }
                            else if current.kind == .file && AttachmentFormat(filename: current.assetName)?.isTextEditable == true { Text("编辑文本").tag("source") }
                        }.pickerStyle(.segmented).frame(maxWidth: 300)
                        Spacer()
                        if current.kind == .pdf {
                            Button { Motion.perform(reduceMotion: reduceMotion) { showingThumbnails.toggle() } } label: {
                                Label(showingThumbnails ? "返回阅读" : "缩略图", systemImage: showingThumbnails ? "doc.richtext" : "square.grid.2x2")
                            }.buttonStyle(.bordered).accessibilityIdentifier("reader-thumbnails-toggle")
                            Button { turnPage(-1) } label: { Image(systemName: "chevron.left") }.disabled(!paging.hasPrevious).accessibilityLabel("上一页")
                            ReaderPagePicker(page: page, count: pageCount, jump: jumpPage)
                            Button { turnPage(1) } label: { Image(systemName: "chevron.right") }.disabled(!paging.hasNext).accessibilityLabel("下一页")
                        }
                        if !showingThumbnails {
                            Button { zoom = max(0.25, zoom - 0.25) } label: { Image(systemName: "minus.magnifyingglass") }
                            Text("\(Int((zoom * 100).rounded()))%").font(.caption.monospacedDigit()).frame(width: 42)
                            Button { zoom = min(6, zoom + 0.25) } label: { Image(systemName: "plus.magnifyingglass") }
                            Button { zoom = 1 } label: { Image(systemName: "arrow.left.and.right") }.help("适合页面宽度")
                        }
                    }.padding(12)
                    if mode == "ink" && !showingThumbnails { ScrollView(.horizontal, showsIndicators: false) { InkControls(store: store).padding(.horizontal, 12).padding(.bottom, 8) } }
                    Text(showingThumbnails ? "点击任意页面缩略图立即跳转。" : mode == "text" ? "双击页面空白处添加文字；双击批注编辑，拖动四向箭头移动。" : current.locked ? "附件已锁定 · 预览页保持固定，阅读器可独立翻页批注" : "阅读器与画布预览同步当前页 · 页内批注随页保存")
                        .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
                    Divider()
                    if showingThumbnails && current.kind == .pdf {
                        PDFThumbnailGridView(store: store, block: current, currentPage: page, pageCount: pageCount) { target in
                            Motion.perform(reduceMotion: reduceMotion) { showingThumbnails = false }
                            jumpPage(target)
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    } else if mode == "notebook", let notebook {
                        NotebookEditor(session: notebook, filename: current.assetName, documentZoom: $zoom,
                                       focus: { store.blockKeyboardFocus = false; store.formatting.clear() })
                    } else if mode == "source", let textFile {
                        TextFileEditor(session: textFile, filename: current.assetName, formatting: AttachmentFormat(filename: current.assetName) == .markdown ? store.formatting : nil,
                                       documentZoom: $zoom, focus: { store.blockKeyboardFocus = false; store.formatting.clear() })
                    } else {
                        AttachmentSurface(store: store, noteID: noteID, block: current, page: page,
                                      inkEnabled: mode == "ink", textEnabled: mode == "text", fitPage: false, zoom: zoom,
                                      zoomChanged: { zoom = min(6, max(0.25, $0)) },
                                      onRequestTextAnnotation: { _ in if store.prepareAttachmentNavigation() { mode = "text" } })
                    }
                }
                .navigationTitle(current.assetName)
                .background(ReaderPagingKeyboard(enabled: current.kind == .pdf && !showingThumbnails, turn: turnPage).frame(width: 0, height: 0))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成", action: close) }
                    if current.kind == .pdf {
                        ToolbarItem {
                            Button(showingThumbnails ? "返回阅读" : "缩略图") { showingThumbnails.toggle() }
                        }
                    }
                    #if os(macOS)
                    ToolbarItem { Button("切换全屏") {
                        (PDFWindow.shared.existingWindow(store: store, noteID: noteID, blockID: current.id) ?? NSApp.keyWindow)?.toggleFullScreen(nil)
                    } }
                    #endif
                    if current.kind == .file && OfficeFileFormat(filename: current.assetName) != nil {
                        ToolbarItem { Button("用本机应用打开") { store.openExternalFile(current) } }
                    }
                    ToolbarItem { Button("撤销批注") { store.undo() }.disabled(!store.canUndo) }
                    ToolbarItem { Button("导出原件") {
                        if let url = current.assetID.map({ store.repository.asset($0) }) ?? store.attachmentURL(for: current), let data = try? Data(contentsOf: url) { original = AttachmentExport(data); exportOriginal = true }
                    } }
                }
                .onAppear {
                    if AttachmentFormat(filename: current.assetName) == .notebook {
                        do { notebook = try store.notebookSession(noteID: noteID, blockID: current.id); mode = "notebook" }
                        catch { store.message = error.localizedDescription }
                    } else if current.kind == .file && AttachmentFormat(filename: current.assetName)?.isTextEditable == true {
                        do { textFile = try store.textFileSession(noteID: noteID, blockID: current.id) }
                        catch { store.message = error.localizedDescription }
                    }
                    installCloseProtection()
                }
                .onReceive(navigation.$request) { request in
                    guard let request, current.kind == .pdf, pageCount > 0 else { return }
                    jumpPage(AttachmentPagination(page: request.page, pageCount: pageCount).page)
                    navigation.request = nil
                }
                .task(id: current.attachmentContentIdentity) {
                    if current.kind == .pdf {
                        let startingPage = loadedContent == nil ? (navigation.request?.page ?? initialPage ?? current.pdfPage) : (current.locked ? page : current.pdfPage)
                        // Save against the outgoing page before a replaced, shorter PDF
                        // clamps the reader. The locked canvas preview remains untouched.
                        guard store.prepareAttachmentNavigation() else { return }
                        pageCount = store.pdfPageCount(for: current)
                        page = AttachmentPagination(page: startingPage, pageCount: pageCount).page
                        navigation.request = nil
                    }
                    loadedContent = current.attachmentContentIdentity
                }
                .onChange(of: current.pdfPage) { _, nextPage in
                    guard current.kind == .pdf, !current.locked, pageCount > 0 else { return }
                    let synced = AttachmentPagination(page: nextPage, pageCount: pageCount).page
                    if synced != page { page = synced }
                }
                // Keep saving the window-owned sessions too: a source refresh can
                // replace the store's session cache while this reader is still open.
                .onChange(of: mode) { _, _ in notebook?.save(); textFile?.save() }
                .onDisappear { store.prepareAttachmentNavigation(); notebook?.save(); textFile?.save(); store.flush() }
                .fileExporter(isPresented: $exportOriginal, document: original, contentType: UTType(filenameExtension: (current.assetName as NSString).pathExtension) ?? .data, defaultFilename: current.assetName) { result in
                    if case .failure(let error) = result { store.message = error.localizedDescription }
                }
            } else {
                ContentUnavailableView {
                    Label("此附件已移除", systemImage: "doc.questionmark")
                } description: {
                    Text("原笔记或附件已删除，当前阅读窗口已停止编辑。")
                } actions: { Button("关闭", action: close) }
            }
        }
    }
    private func turnPage(_ delta: Int) {
        guard let next = paging.moved(by: delta) else { return }
        applyPage(next)
    }
    private func close() {
        guard navigation.canClose() else { return }
        if let onClose { onClose() } else { dismiss() }
    }
    private func installCloseProtection() {
        navigation.canClose = { [weak store, weak notebook, weak textFile] in
            guard let store else { return true }
            return store.prepareAttachmentNavigation() && (notebook?.save() ?? true) && (textFile?.save() ?? true)
        }
    }
    private func jumpPage(_ next: Int) {
        guard pageCount > 0, (0..<pageCount).contains(next), next != page else { return }
        applyPage(next)
    }
    private func applyPage(_ next: Int) {
        guard let current else { return }
        if !current.locked {
            if store.setPDFPage(noteID: noteID, blockID: current.id, to: next) { page = next }
        } else {
            guard store.prepareAttachmentNavigation() else { return }
            page = next
        }
    }
}

@MainActor private struct PDFThumbnailGridView: View {
    @ObservedObject var store: AppStore
    let block: Block
    let currentPage: Int
    let pageCount: Int
    let selectPage: (Int) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165, maximum: 220), spacing: 20)], spacing: 22) {
                ForEach(0..<max(0, pageCount), id: \.self) { index in
                    PDFThumbnailTile(store: store, block: block, index: index, selected: index == currentPage) {
                        selectPage(index)
                    }
                }
            }.padding(24)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.desk)
    }
}

@MainActor private struct PDFThumbnailTile: View {
    @ObservedObject var store: AppStore
    let block: Block
    let index: Int
    let selected: Bool
    let action: () -> Void
    @ViewState private var image: CGImage?
    private var annotations: AttachmentPageAnnotations { block.annotations(on: index) }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let image {
                            Image(decorative: image, scale: 1)
                                .resizable().scaledToFit()
                        } else {
                            Color.white.overlay { ProgressView().controlSize(.small) }
                        }
                    }
                    .frame(height: 210)
                    .frame(maxWidth: .infinity)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Palette.accent : Color.black.opacity(0.12), lineWidth: selected ? 2.5 : 1))
                    .shadow(color: .black.opacity(selected ? 0.14 : 0.06), radius: selected ? 8 : 4, y: 2)

                    if annotations.ink != nil || !annotations.texts.isEmpty {
                        Image(systemName: "pencil.and.outline")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(Palette.accent, in: Circle())
                            .padding(6)
                    }
                }
                Text("第 \(index + 1) 页")
                    .font(.caption.weight(selected ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(selected ? Palette.accent : .primary)
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel("跳转到第 \(index + 1) 页")
            .task(id: "\(block.attachmentContentIdentity)-\(index)") {
                await Task.yield()
                guard !Task.isCancelled,
                      let url = store.attachmentURL(for: block),
                      let document = PDFDocumentCache.document(at: url),
                      let page = document.page(at: index) else { return }
                let paper = PDFPageDrawing.size(of: page)
                guard paper.width > 0, paper.height > 0 else { return }
                let scale = min(320 / paper.width, 420 / paper.height)
                let width = max(1, Int(ceil(paper.width * scale)))
                let height = max(1, Int(ceil(paper.height * scale)))
                if let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    PDFPageDrawing.draw(page, in: context, bounds: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
                    image = context.makeImage()
                }
            }
    }
}
