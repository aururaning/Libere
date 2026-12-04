import SwiftUI
import PDFKit
#if SWIFT_PACKAGE
import MarginCore
#endif

@MainActor enum PDFDocumentCache {
    private struct Stamp: Equatable {
        let modified: Date?
        let size: UInt64?
    }
    private struct Entry {
        let stamp: Stamp
        let document: PDFDocument
        var touchedAt: UInt64
    }
    private static var entries: [String: Entry] = [:]
    private static var tick: UInt64 = 0
    static func document(at url: URL) -> PDFDocument? {
        let key = url.standardizedFileURL.path
        let attrs = try? FileManager.default.attributesOfItem(atPath: key)
        guard let modified = attrs?[.modificationDate] as? Date,
              let size = (attrs?[.size] as? NSNumber)?.uint64Value else {
            return PDFDocument(url: url)
        }
        let stamp = Stamp(modified: modified, size: size)
        tick &+= 1
        if var existing = entries[key], existing.stamp == stamp {
            existing.touchedAt = tick; entries[key] = existing
            return existing.document
        }
        guard let loaded = PDFDocument(url: url) else {
            entries.removeValue(forKey: key); return nil
        }
        if entries.count >= 24, let oldest = entries.min(by: { $0.value.touchedAt < $1.value.touchedAt })?.key {
            entries.removeValue(forKey: oldest)
        }
        entries[key] = Entry(stamp: stamp, document: loaded, touchedAt: tick)
        return loaded
    }
}

/// The paper coordinate system is independent of its preview frame, scroll position and zoom.
@MainActor struct AttachmentSurface: View {
    @Environment(\.canvasRenderScale) private var outerRenderScale
    @ObservedObject var store: AppStore
    let noteID: UUID
    let block: Block
    let page: Int
    var inkEnabled = false
    var textEnabled = false
    var fitPage = true
    var zoom = 1.0
    var resolutionScale = 1.0
    var zoomChanged: ((Double) -> Void)? = nil
    var onRequestTextAnnotation: ((UUID?) -> Void)? = nil
    @ViewState private var pdfDocument: PDFDocument?
    @ViewState private var pdfPage: PDFPage?
    @ViewState private var image: AttachmentImage?
    @ViewState private var html: String?
    @ViewState private var officeURL: URL?
    @ViewState private var paperSize = CGSize(width: 740, height: 600)
    @ViewState private var error: String?
    @ViewState private var selectedTextID: UUID?
    private var destination: InkDestination { InkDestination(noteID: noteID, blockID: block.id, page: page) }
    private var annotations: AttachmentPageAnnotations { block.annotations(on: page) }
    private var isOfficeFile: Bool { block.kind == .file && OfficeFileFormat(filename: block.assetName) != nil }
    private var isGenericFile: Bool { block.kind == .file && AttachmentFormat(filename: block.assetName) == nil && !isOfficeFile }

    var body: some View {
        GeometryReader { viewport in
            if isGenericFile {
                if let url = store.attachmentURL(for: block) {
                    GenericFilePreview(url: url, filename: block.assetName)
                        .simultaneousGesture(TapGesture().onEnded { if store.selection == noteID { store.selectBlock(block.id) } })
                }
                else { ContentUnavailableView("找不到文件索引", systemImage: "doc.questionmark") }
            } else if let error { ContentUnavailableView("暂时无法预览", systemImage: "doc.questionmark", description: Text(error)) }
            else if pdfPage != nil || image != nil || html != nil || officeURL != nil {
                let fitsBounds = (fitPage && block.kind == .pdf) || (isOfficeFile && zoomChanged != nil)
                let scale = max(0.001, (fitsBounds
                    ? min(viewport.size.width / paperSize.width, viewport.size.height / paperSize.height)
                    : viewport.size.width / paperSize.width))
                let documentScale = scale * (zoomChanged == nil ? 1 : ReaderDocumentLayout.scale(zoom))
                let resetKey = "\(block.attachmentContentIdentity)-\(page)"
                if let zoomChanged {
                    CanvasViewport(pageID: block.id,
                                   size: paperSize,
                                   zoom: Double(documentScale), fitting: false, didZoom: { zoomChanged($0 / Double(scale)) },
                                   content: AnyView(document(scale: documentScale)),
                                   routesMagnification: true, didClickDesk: clearTextSelection,
                                   minimumZoom: Double(min(0.25, scale * 0.25)), maximumZoom: Double(max(6, scale * 6)),
                                   scrollResetKey: resetKey)
                } else {
                    CanvasViewport(pageID: block.id,
                                   size: paperSize,
                                   zoom: Double(scale), fitting: false, didZoom: { _ in },
                                   content: AnyView(document(scale: scale)), attachmentBlockID: block.id,
                                   minimumZoom: Double(min(0.25, scale)), maximumZoom: Double(max(6, scale)),
                                   scrollResetKey: resetKey)
                }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .background(.white)
        .background(PageAnnotationKeyboard(enabled: textEnabled && selectedTextID != nil,
            clear: clearTextSelection, delete: deleteSelectedText).frame(width: 0, height: 0))
        .onChange(of: selectedTextID) { old, next in if old != next { commitTextInput(id: old) } }
        .onChange(of: textEnabled) { _, enabled in if !enabled { selectedTextID = nil } }
        .onChange(of: destination) { _, _ in selectedTextID = nil }
        .task(id: "\(block.attachmentContentIdentity)-\(page)") { await load() }
    }
    private func document(scale: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if let pdfPage {
                SelectablePDFPage(page: pdfPage)
                    .frame(width: paperSize.width, height: paperSize.height)
                    .allowsHitTesting(!inkEnabled && !textEnabled)
            }
            if let image {
                Image(decorative: image.image, scale: 1)
                    .resizable().interpolation(.high)
                    .frame(width: paperSize.width, height: paperSize.height)
                    .allowsHitTesting(false)
                    .accessibilityLabel(block.assetName)
            }
            if let officeURL {
                OfficePreview(url: officeURL, interactive: zoomChanged != nil && !inkEnabled && !textEnabled)
                    .frame(width: paperSize.width, height: paperSize.height)
                    .allowsHitTesting(zoomChanged != nil && !inkEnabled && !textEnabled)
            }
            paper(scale: scale)
                .environment(\.canvasRenderScale, outerRenderScale * scale)
                .frame(width: paperSize.width, height: paperSize.height)
                .coordinateSpace(name: "attachment-\(destination)")
                .clipped()
                .allowsHitTesting(html != nil || inkEnabled || textEnabled)
        }.frame(width: paperSize.width, height: paperSize.height, alignment: .topLeading)
    }
    private func paper(scale: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if html != nil { Color.white }
            if let html {
                AttachmentWebView(html: html, heightChanged: { height in
                    if abs(paperSize.height - height) > 1 { paperSize.height = height }
                }).frame(width: paperSize.width, height: paperSize.height)
            }
            if textEnabled {
                Color.clear.contentShape(Rectangle())
                    .gesture(SpatialTapGesture(count: 2).onEnded { value in
                        commitTextInput(id: selectedTextID)
                        selectedTextID = store.insertPageText(at: value.location, paper: paperSize, destination: destination, clickCount: 2)
                    }.exclusively(before: SpatialTapGesture().onEnded { _ in clearTextSelection() }))
            } else if zoomChanged != nil && image != nil && !inkEnabled {
                Color.clear.contentShape(Rectangle())
                    .gesture(SpatialTapGesture(count: 2).onEnded { value in
                        if let created = store.insertPageText(at: value.location, paper: paperSize, destination: destination, clickCount: 2) {
                            selectedTextID = created
                            onRequestTextAnnotation?(created)
                        }
                    })
            }
            ForEach(annotations.texts) { text in
                PageTextCard(store: store, destination: destination, annotation: text, editing: textEnabled,
                             selection: $selectedTextID, paper: paperSize, scale: scale * resolutionScale,
                             requestEdit: zoomChanged != nil && !textEnabled && !inkEnabled ? {
                    selectedTextID = text.id
                    onRequestTextAnnotation?(text.id)
                } : nil)
            }
            InkOverlay(data: annotations.ink, enabled: inkEnabled, options: store.inkOptions,
                       begin: { store.checkpoint(destination) }, save: { data, bounds in store.saveInk(data, bounds: bounds, to: destination) })
                .id("\(noteID)-\(block.id)-\(page)")
                .frame(width: paperSize.width, height: paperSize.height).allowsHitTesting(inkEnabled)
        }
    }
    private func commitTextInput(id: UUID?) {
        guard let id, store.formatting.blockID == id, let view = store.formatting.view else { return }
        view.unmarkText(); store.formatting.didChange?()
        #if os(macOS)
        view.window?.makeFirstResponder(nil)
        #else
        view.resignFirstResponder()
        #endif
        store.formatting.clear()
    }
    private func clearTextSelection() {
        commitTextInput(id: selectedTextID); selectedTextID = nil
        #if os(macOS)
        SinglePagePDFView.clearAllTextSelections()
        #endif
    }
    private func deleteSelectedText() {
        guard let id = selectedTextID, store.prepareAttachmentNavigation() else { return }
        store.checkpoint(destination); store.editPage(destination) { $0.texts.removeAll { $0.id == id } }
        selectedTextID = nil; store.flush()
    }
    private func load() async {
        error = nil
        guard !isGenericFile else { pdfPage = nil; pdfDocument = nil; image = nil; html = nil; officeURL = nil; return }
        guard let url = store.attachmentURL(for: block) else {
            pdfPage = nil; pdfDocument = nil; image = nil; html = nil; officeURL = nil; error = "附件不存在。"; return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            pdfPage = nil; pdfDocument = nil; image = nil; html = nil; officeURL = nil; error = "附件尚未下载，请联网后同步。"; return
        }
        if block.kind == .pdf {
            image = nil; html = nil; officeURL = nil
            guard let document = PDFDocumentCache.document(at: url), let loadedPage = document.page(at: page) else {
                pdfPage = nil; pdfDocument = nil; error = "无法读取这一页 PDF。"; return
            }
            let size = PDFPageDrawing.size(of: loadedPage)
            guard size.width > 0, size.height > 0 else {
                pdfPage = nil; pdfDocument = nil; error = "PDF 页面尺寸无效。"; return
            }
            paperSize = size
            pdfDocument = document; pdfPage = loadedPage
        } else if AttachmentFormat(filename: block.assetName) == .image {
            pdfPage = nil; pdfDocument = nil; html = nil; officeURL = nil
            let result = await Task.detached(priority: .userInitiated) { Result { try AttachmentImage.load(from: url) } }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let value):
                // Stable document points keep photo annotations legible regardless
                // of camera resolution; the original image pixels remain untouched.
                paperSize = CGSize(width: 740, height: 740 * value.size.height / value.size.width)
                image = value
            case .failure(let failure): image = nil; error = failure.localizedDescription
            }
        } else if isOfficeFile {
            pdfPage = nil; pdfDocument = nil; image = nil; html = nil
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                officeURL = nil; error = "无法读取该文档，请检查文件权限。"; return
            }
            paperSize = CGSize(width: 740, height: 680)
            officeURL = url
        } else {
            pdfPage = nil; pdfDocument = nil; image = nil; officeURL = nil
            guard let format = AttachmentFormat(filename: block.assetName) else { html = nil; error = "暂不支持此文件。"; return }
            let result = await Task.detached { Result { try format.document(at: url) } }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let value): paperSize = CGSize(width: 740, height: 240); html = value
            case .failure(let failure): html = nil; error = failure.localizedDescription
            }
        }
    }
}

@MainActor struct PageTextCard: View {
    @ObservedObject var store: AppStore
    let destination: InkDestination
    let annotation: PageTextAnnotation
    let editing: Bool
    @Binding var selection: UUID?
    let paper: CGSize
    let scale: CGFloat
    var requestEdit: (() -> Void)? = nil
    @GestureState private var movement = CGSize.zero
    @GestureState private var growth = CGSize.zero
    @ViewState private var source = false
    @ViewState private var nativeMovement = CGSize.zero
    @ViewState private var nativeGrowth = CGSize.zero
    private var active: Bool { editing && selection == annotation.id }
    private var width: CGFloat { min(paper.width, max(growth == .zero && nativeGrowth == .zero ? 1 : 100, annotation.frame.width + growth.width + nativeGrowth.width)) }
    private var height: CGFloat { min(paper.height, max(growth == .zero && nativeGrowth == .zero ? 1 : 40, annotation.frame.height + growth.height + nativeGrowth.height)) }
    private var frame: Rect { Rect(annotation.frame.x + movement.width + nativeMovement.width, annotation.frame.y + movement.height + nativeMovement.height, width, height) }
    private var textBlock: Block {
        var block = Block(.text, frame: annotation.frame, text: annotation.text)
        block.id = annotation.id; block.fontSize = annotation.fontSize ?? 16; block.fontFamily = annotation.fontFamily
        return block
    }
    var body: some View {
        let handle = editing && selection == annotation.id
            ? CanvasItemGeometry.moveHandle(for: frame, paperWidth: paper.width, paperHeight: paper.height, size: BlockMoveHandle.hitSize) : nil
        CanvasItemPlacement(geometry: CanvasItemGeometry(body: frame, handle: handle)) { card } handle: {
            BlockMoveHandle(active: true)
                #if os(macOS)
                .overlay { PageAnnotationPointer(select: { selection = annotation.id }, preview: { nativeMovement = $0 }, commit: { commitFrame(translation: $0) }) }
                #else
                .gesture(moveGesture)
                #endif
        }
    }
    private var card: some View {
        Group {
            if active && source {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        CanvasInlineButton(title: "预览", label: "预览批注",
                                           identifier: "annotation-edit-" + annotation.id.uuidString, ownerBlockID: destination.blockID) { source.toggle() }
                            .frame(width: 52, height: 26)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    }.frame(height: 26)
                    RichTextEditor(block: textBlock, formatting: store.formatting, focus: {
                        selection = annotation.id; store.blockKeyboardFocus = false; store.blockSelection = destination.blockID
                    },
                                   checkpoint: { store.checkpoint(destination) }, changeStyle: { action in
                        store.editPage(destination) { page in
                            guard let i = page.texts.firstIndex(where: { $0.id == annotation.id }) else { return }
                            switch action {
                            case .grow(let step): page.texts[i].fontSize = min(96, max(10, (page.texts[i].fontSize ?? 16) + step))
                            case .font(let name): page.texts[i].fontFamily = name
                            default: break
                            }
                        }
                    }, requestFocus: true) { _, value in
                        store.editPage(destination) { if let i = $0.texts.firstIndex(where: { $0.id == annotation.id }) { $0.texts[i].text = value } }
                    }
                }
            } else {
                ZStack(alignment: .topTrailing) {
                    MarkdownWebView(html: Markdown.document(annotation.text, size: annotation.fontSize ?? 16, font: annotation.fontFamily, tint: "blue"))
                        .allowsHitTesting(false)
                    if active {
                        CanvasInlineButton(title: "编辑", label: "编辑批注",
                                           identifier: "annotation-edit-" + annotation.id.uuidString, ownerBlockID: destination.blockID) { source.toggle() }
                            .frame(width: 52, height: 26)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
        }.frame(width: width, height: height).contentShape(Rectangle())
            .background(Palette.tint("blue").opacity(0.96), in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                #if os(macOS)
                if editing {
                    PageAnnotationPointer(borderOnly: active && source, excludesButtons: active,
                        select: { selection = annotation.id }, edit: { selection = annotation.id; source = true },
                        preview: { nativeMovement = $0 }, commit: { commitFrame(translation: $0) })
                } else if let requestEdit {
                    PageAnnotationPointer(borderOnly: false, excludesButtons: false,
                        select: { requestEdit() }, edit: { requestEdit(); source = true },
                        preview: { _ in }, commit: { _ in })
                }
                #else
                if active { BlockBorder().fill(.clear, style: FillStyle(eoFill: true)).contentShape(BlockBorder(), eoFill: true).gesture(moveGesture) }
                #endif
            }
            .overlay(alignment: .bottomTrailing) {
                if active {
                    ResizeCorner(length: min(24, max(16, min(width, height) * 0.1)), hitSize: CanvasItemGeometry.resizeCorner(for: frame, zoom: scale).width)
                        #if os(macOS)
                        .overlay { PageAnnotationPointer(select: { selection = annotation.id }, preview: { nativeGrowth = $0 }, commit: { commitFrame(resize: $0) }) }
                        #else
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("attachment-\(destination)"))
                            .updating($growth) { value, state, _ in state = value.translation }
                            .onEnded { commitFrame(resize: $0.translation) })
                        #endif
                }
            }
            #if os(iOS)
            .simultaneousGesture(TapGesture().onEnded { if editing { selection = annotation.id } })
            .onTapGesture(count: 2) { if editing { selection = annotation.id; source = true } }
            #endif
            .onChange(of: selection) { _, id in if id != annotation.id { source = false; nativeMovement = .zero; nativeGrowth = .zero } }
            .onAppear { if active && annotation.text.isEmpty { source = true } }
            .contextMenu { Button("删除文字批注", role: .destructive) {
                guard store.prepareAttachmentNavigation() else { return }
                store.checkpoint(destination); store.editPage(destination) { $0.texts.removeAll { $0.id == annotation.id } }
                if selection == annotation.id { selection = nil }
            } }
    }
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("attachment-\(destination)"))
            .updating($movement) { value, state, _ in state = value.translation }
            .onChanged { _ in selection = annotation.id }
            .onEnded { commitFrame(translation: $0.translation) }
    }
    private func commitFrame(translation: CGSize = .zero, resize: CGSize = .zero) {
        let width = min(paper.width, max(resize == .zero ? 1 : 100, annotation.frame.width + resize.width))
        let height = min(paper.height, max(resize == .zero ? 1 : 40, annotation.frame.height + resize.height))
        let rect = Rect(min(max(0, annotation.frame.x + translation.width), paper.width - width), min(max(0, annotation.frame.y + translation.height), paper.height - height), width, height)
        store.checkpoint(destination)
        store.editPage(destination) { if let i = $0.texts.firstIndex(where: { $0.id == annotation.id }) { $0.texts[i].frame = rect } }
    }
}
