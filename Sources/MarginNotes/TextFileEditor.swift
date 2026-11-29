import SwiftUI
import Combine
#if SWIFT_PACKAGE
import MarginCore
#endif

@MainActor final class TextFileSession: ObservableObject {
    @Published var document: EditableText
    @Published var status = "已保存"
    var hasUnsavedChanges: Bool { (try? document.serialized()) != saved }
    private var saved: Data
    private let write: (Data) throws -> Void
    private var saveTask: Task<Void, Never>?
    init(data: Data, save: @escaping (Data) throws -> Void) throws {
        document = try EditableText(data: data); saved = data; write = save
    }
    func edit(_ text: String) {
        document.text = text; status = "正在保存…"; saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { self?.save() }
        }
    }
    @discardableResult func save() -> Bool {
        saveTask?.cancel()
        do {
            let data = try document.serialized()
            if data != saved { try write(data); saved = data }
            status = "已保存"; return true
        } catch { status = "保存失败：" + error.localizedDescription; return false }
    }
}

@MainActor struct TextFileEditor: View {
    @ObservedObject var session: TextFileSession
    let filename: String
    var formatting: TextFormatting? = nil
    var documentZoom: Binding<Double>? = nil
    var focus: () -> Void = {}
    @ViewState private var exporting = false
    @ViewState private var export: AttachmentExport?
    var body: some View {
        VStack(spacing: 0) {
            ReaderDocumentViewport(zoom: documentZoom) {
                SourceEditor(text: Binding(get: { session.document.text }, set: { session.edit($0) }), externalFormatting: formatting, focus: focus).padding(6)
            }
            HStack {
                Text(session.status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("导出修改稿") { if let data = try? session.document.serialized() { export = AttachmentExport(data); exporting = true } }
            }.font(.caption).padding(8)
        }.onDisappear { session.save() }
            .fileExporter(isPresented: $exporting, document: export, contentType: .data, defaultFilename: filename) { result in
                if case .failure(let error) = result { session.status = error.localizedDescription }
            }
    }
}

/// Plain source input shares the tested IME/undo path and disables typographic substitutions.
@MainActor struct SourceEditor: View {
    @Binding var text: String
    var externalFormatting: TextFormatting? = nil
    var focus: () -> Void = {}
    var editable = true
    var wantsFocus = false
    var focusRequest: UUID? = nil
    var runAndAdvance: (() -> Void)? = nil
    var measuredHeight: ((Double) -> Void)? = nil
    @StateObject private var formatting = TextFormatting()
    @ViewState private var identifier = UUID()
    private func block(size: CGSize) -> Block {
        var block = Block(.text, frame: Rect(0,0,max(40, size.width),max(40, size.height)), text: text)
        block.id = identifier; block.fontSize = 14; return block
    }
    var body: some View {
        GeometryReader { geometry in
            SourceInputSurface(editable: editable, wantsFocus: wantsFocus, request: focusRequest, run: runAndAdvance) {
                RichTextEditor(block: block(size: geometry.size), formatting: externalFormatting ?? formatting, focus: focus,
                    checkpoint: {}, editable: editable, requestFocus: wantsFocus,
                    measuredHeight: measuredHeight.map { callback in { measured, height in
                        guard measured.id == identifier, measured.text == text,
                              abs(measured.frame.width - max(40, geometry.size.width)) < 1 else { return }
                        callback(height)
                    } }) { _, value in if editable { text = value } }
            }
        }
    }
}

@MainActor struct FileBlockContent: View {
    @ObservedObject var store: AppStore
    let noteID: UUID
    let block: Block
    private var editing: Bool { store.editingBlockID == block.id }
    private var isImage: Bool { AttachmentFormat(filename: block.assetName) == .image }
    private var canEdit: Bool { AttachmentFormat(filename: block.assetName).map { $0.isTextEditable || $0 == .notebook } ?? false }
    @ViewState private var text: TextFileSession?
    @ViewState private var notebook: NotebookSession?
    var body: some View {
        VStack(spacing: 0) {
            if canEdit {
                HStack {
                    Spacer()
                    CanvasInlineButton(title: editing ? "预览" : "编辑", label: editing ? "预览文件" : "编辑文件",
                                       identifier: "block-file-edit-" + block.id.uuidString, ownerBlockID: block.id) {
                        if editing { store.selectBlock(block.id) }
                        else { prepare(); store.beginBlockEditing(block.id) }
                    }.frame(width: 56, height: 24)
                        .background(Palette.desk.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                }
            }
            if editing && store.tool != .ink && canEdit {
                if let notebook { NotebookEditor(session: notebook, filename: block.assetName, compact: true, focus: focus) }
                else if let text { TextFileEditor(session: text, filename: block.assetName, formatting: AttachmentFormat(filename: block.assetName) == .markdown ? store.formatting : nil, focus: focus) }
            } else if let office = OfficeFileFormat(filename: block.assetName) {
                VStack(spacing: 0) {
                    AttachmentSurface(store: store, noteID: noteID, block: block, page: 0, inkEnabled: store.tool == .ink, resolutionScale: store.zoom)
                    HStack(spacing: 6) {
                        Text(office.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        Text("· 双击用本机应用打开").font(.caption2).foregroundStyle(.tertiary).lineLimit(1).minimumScaleFactor(0.75)
                        Spacer(minLength: 0)
                        CanvasInlineButton(title: "打开编辑", label: "用本机应用打开",
                                           identifier: "block-office-open-" + block.id.uuidString, ownerBlockID: block.id) {
                            store.openExternalFile(block)
                        }.frame(width: 64, height: CanvasItemGeometry.pdfFooterHeight)
                            .background(Palette.desk.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                    }.padding(.horizontal, 8).frame(height: CanvasItemGeometry.pdfFooterHeight).background(.white)
                }
            } else {
                AttachmentSurface(store: store, noteID: noteID, block: block, page: 0, inkEnabled: store.tool == .ink, resolutionScale: store.zoom)
            }
        }.onChange(of: editing) { _, active in
            if active { prepare() } else { text?.save(); notebook?.save() }
        }
        .onAppear { if editing { prepare() } }
    }
    private func prepare() {
        guard canEdit else { return }
        do {
            if AttachmentFormat(filename: block.assetName) == .notebook { notebook = try store.notebookSession(noteID: noteID, blockID: block.id) }
            else if AttachmentFormat(filename: block.assetName)?.isTextEditable == true { text = try store.textFileSession(noteID: noteID, blockID: block.id) }
        } catch { store.message = error.localizedDescription }
    }
    private func focus() { store.beginBlockEditing(block.id) }
}
