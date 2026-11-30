import SwiftUI
import PDFKit
#if SWIFT_PACKAGE
import MarginCore
#endif

enum Palette {
    static let accent = Color(red: 0.15, green: 0.34, blue: 0.78)
    static let desk = Color(red: 0.93, green: 0.94, blue: 0.96)
    static let ink = Color(red: 0.10, green: 0.11, blue: 0.13)
    static func tint(_ name: String) -> Color {
        switch name { case "gray", "yellow": return Color(red: 0.96, green: 0.96, blue: 0.97)
        case "blue", "green": return Color(red: 0.92, green: 0.95, blue: 1)
        default: return .white }
    }
}
@MainActor struct NoteCanvas: View {
    @ObservedObject var store: AppStore
    let note: Note
    @ObservedObject private var multi: CanvasMultiSelection
    init(store: AppStore, note: Note) { self.store = store; self.note = note; self.multi = store.multiSelection }
    @StateObject private var contentState = CanvasContentState()
    var body: some View {
        GeometryReader { viewport in
            let requestedBlock = store.revealBlockID
            let retained = Set([store.blockSelection, store.editingBlockID, store.draggingBlockID].compactMap { $0 }).union(multi.selectedIDs)
            let blocks = contentState.blocks(in: note, viewport: viewport.size, zoom: store.zoom, preserving: retained)
            CanvasViewport(pageID: note.id, size: CGSize(width: note.width, height: note.height),
                           zoom: store.zoom, fitting: store.fitToWidth, didZoom: store.finishCanvasZoom,
                           content: AnyView(paper(blocks: blocks).environment(\.colorScheme, .light).environment(\.canvasRenderScale, store.zoom)),
                           routesMagnification: true, didClickDesk: store.clearBlockSelection,
                           pointerInteraction: store.canvasPointer,
                           didChangeVisibleRect: { id, rect in
                               guard id == note.id else { return }
                               contentState.schedule(pageID: id, visible: rect, blocks: note.blocks)
                           }, revealRect: note.blocks.first(where: { $0.id == requestedBlock }).map {
                               CGRect(x: $0.frame.x, y: $0.frame.y, width: $0.visibleFrame.width, height: $0.visibleFrame.height)
                           }, didReveal: {
                               if store.selection == note.id && store.revealBlockID == requestedBlock { store.revealBlockID = nil }
                           })
                .background(CanvasKeyboard(store: store).frame(width: 0, height: 0))
                .onAppear { store.fitCanvasToViewport(viewport.size) }
                .onChange(of: viewport.size) { _, size in store.fitCanvasToViewport(size) }
                .onChange(of: note.id) { _, _ in multi.clear(); store.fitCanvasToViewport(viewport.size) }
                .onChange(of: note.paper) { _, _ in store.fitCanvasToViewport(viewport.size) }
                .onChange(of: store.fitToWidth) { _, _ in store.fitCanvasToViewport(viewport.size) }
                .overlay(alignment: .top) { if multi.selectedIDs.count > 1 { CanvasBatchToolbar(selection: multi).padding(8) } }
                .overlay(alignment: .bottom) {
                    if store.tool == .anchor { Text("点击放置一个批注点，随后自动回到选择 · Esc 取消")
                        .font(.caption).padding(12).background(.regularMaterial, in: Capsule()).padding(16).allowsHitTesting(false) }
                }
        }
    }
    var paper: some View { paper(blocks: note.blocks) }
    private func paper(blocks: [Block]) -> some View {
        ZStack(alignment: .topLeading) {
                paperBackground
                if store.grid { DotGrid().allowsHitTesting(false) }
                if multi.showConnections { BranchConnections(note: note, frames: multi.previewFrames).allowsHitTesting(false) }
                let visibleCount = max(1, blocks.count)
                ForEach(blocks) { block in
                    let stackOrder = Double(blocks.firstIndex(where: { $0.id == block.id }) ?? 0) / Double(visibleCount)
                    BlockCard(store: store, block: block).allowsHitTesting(store.tool != .anchor && (store.tool != .ink || block.kind.hasAttachment))
                        .zIndex(store.blockSelection == block.id ? 1.0 : stackOrder)
                }
                if let marquee = multi.marquee {
                    Rectangle().fill(Palette.accent.opacity(0.10)).overlay(Rectangle().stroke(Palette.accent, style: StrokeStyle(lineWidth: 1 / store.zoom, dash: [5 / store.zoom])))
                        .frame(width: marquee.width, height: marquee.height).offset(x: marquee.minX, y: marquee.minY).allowsHitTesting(false).zIndex(5)
                }
                let destination = InkDestination(noteID: note.id)
                InkOverlay(data: note.ink, enabled: store.tool == .ink, options: store.inkOptions,
                           excludedRects: note.blocks.filter { $0.kind.hasAttachment && $0.collapsed != true }.map { CGRect(x: $0.frame.x, y: $0.frame.y, width: $0.frame.width, height: $0.frame.height) },
                           begin: { store.checkpoint(destination) }) { data, bounds in
                    store.saveInk(data, bounds: bounds, to: destination)
                }.id(note.id).frame(width: note.width, height: note.height).allowsHitTesting(store.tool == .ink).zIndex(2)
                if store.tool == .anchor { Color.clear.contentShape(Rectangle()).onTapGesture { point in store.addAnchor(point) }.zIndex(3) }
                if store.tool != .ink {
                    ForEach(note.anchors) { anchor in
                        if let p = CanvasLayout.point(anchor, blocks: note.blocks),
                           store.tool == .anchor || store.blockSelection == anchor.ownerID || store.block?.anchorID == anchor.id {
                            marker(anchor)
                                .frame(width: 44 / store.zoom, height: 44 / store.zoom)
                                .offset(x: p.x - 22 / store.zoom, y: p.y - 22 / store.zoom)
                                .allowsHitTesting(store.editingBlockID != anchor.ownerID)
                                .zIndex(4)
                        }
                    }
                }
            }
            .frame(width: note.width, height: note.height).clipped()
            .coordinateSpace(name: "note-paper")
            .onDrop(of: ["public.file-url"], isTargeted: nil) { providers, point in store.indexDroppedFiles(providers: providers, at: point) }
            .overlay(alignment: .bottomTrailing) { Text(note.paper.title).font(.system(size: 10)).foregroundStyle(.tertiary).padding(12).allowsHitTesting(false) }
    }
    @ViewBuilder private var paperBackground: some View {
        #if os(macOS)
        Rectangle().fill(.white).overlay { CanvasPointerSurface(area: .paper) }
        #else
        Rectangle().fill(.white).contentShape(Rectangle())
            .gesture(SpatialTapGesture(count: 2, coordinateSpace: .named("note-paper")).onEnded { store.tapCanvas(at: $0.location, count: 2) }
                .exclusively(before: SpatialTapGesture(coordinateSpace: .named("note-paper")).onEnded { store.tapCanvas(at: $0.location) }))
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.35).sequenced(before: DragGesture(coordinateSpace: .named("note-paper")))
                .onChanged { value in
                    guard store.tool == .select, case .second(true, let drag?) = value else { return }
                    if multi.marquee == nil { multi.beginMarquee(additive: false) }
                    multi.updateMarquee(from: drag.startLocation, to: drag.location)
                }.onEnded { _ in multi.finishMarquee() })
        #endif
    }
    private func marker(_ a: AnnotationAnchor) -> some View {
        let regions = CanvasHitTesting.anchorRegions(a, in: note, selected: store.blockSelection, zoom: store.zoom, handleSize: BlockMoveHandle.hitSize)
        let point = CanvasLayout.point(a, blocks: note.blocks) ?? (x: 0, y: 0)
        let shape = AnchorHitShape(regions: regions, origin: CGPoint(x: point.x - 22 / store.zoom, y: point.y - 22 / store.zoom))
        return Button { store.annotate(a) } label: { Image(systemName: "text.bubble.fill").font(.system(size: 11 / store.zoom, weight: .medium))
            .frame(width: 24 / store.zoom, height: 24 / store.zoom).foregroundStyle(.white).background(Palette.accent, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 2 / store.zoom))
            .frame(width: 44 / store.zoom, height: 44 / store.zoom).contentShape(shape) }
            .buttonStyle(.plain).help("打开\(a.label) · 右键调整关联")
            .accessibilityLabel("打开\(a.label)")
            .contextMenu {
                Button("打开文字批注") { store.annotate(a) }
                ForEach(AnchorEdge.allCases, id: \.self) { edge in Button(edge.title) { store.changeAnchor(a.id, edge: edge) } }
                Button("删除批注点", role: .destructive) { store.removeAnchor(a.id) }
            }
    }
}
struct AnchorHitShape: Shape {
    let regions: [Rect]
    let origin: CGPoint
    func path(in rect: CGRect) -> Path {
        var result = Path()
        for r in regions { result.addRect(CGRect(x: r.x - origin.x, y: r.y - origin.y, width: r.width, height: r.height)) }
        return result
    }
}
@MainActor struct DotGrid: View {
    // One reusable 24-point tile, rather than enumerating the entire long page on every zoom.
    private static let tile: Image = {
        let context = CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2); context.setFillColor(CGColor(gray: 0, alpha: 0.10))
        context.fillEllipse(in: CGRect(x: 11.35, y: 11.35, width: 1.3, height: 1.3))
        return Image(decorative: context.makeImage()!, scale: 2)
    }()
    var body: some View { Rectangle().fill(ImagePaint(image: Self.tile)) }
}
@MainActor struct BlockCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: AppStore
    @ObservedObject private var pointer: CanvasPointerInteraction
    let block: Block
    @ObservedObject private var multi: CanvasMultiSelection
    init(store: AppStore, block: Block) {
        self.store = store; self.block = block; self.pointer = store.canvasPointer; self.multi = store.multiSelection
    }
    @GestureState private var movement = CGSize.zero
    @GestureState private var growth = CGSize.zero
    @GestureState private var dragging = false
    @ViewState private var dragSession: DragSession?
    @ViewState private var pdfPageCount: Int?
    private struct DragSession {
        let id = UUID()
        let frame: Rect
        let resizing: Bool
        let noteID: UUID?
    }
    private var selected: Bool { multi.selectedIDs.contains(block.id) }
    private var editing: Bool { store.editingBlockID == block.id }
    private var frame: Rect {
        let proposed = multi.previewFrames[block.id] ?? pointer.preview.flatMap { $0.blockID == block.id ? $0.frame : nil }
            ?? Rect(block.frame.x + movement.width, block.frame.y + movement.height, block.frame.width + growth.width, block.frame.height + growth.height)
        return Rect(proposed.x, proposed.y, max(100, proposed.width),
                    block.isFilePlugin && block.collapsed == true ? Block.collapsedHeight : max(80, proposed.height))
    }
    private var moving: Bool { movement != .zero || (pointer.preview?.blockID == block.id && pointer.preview?.resizing == false) }
    private var resizeFrame: Rect { CanvasItemGeometry.resizeCorner(for: block, frame: frame, zoom: store.zoom) }
    private var handleOffset: CGSize {
        BlockMoveHandle.offset(for: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height),
                               in: store.note.map { CGSize(width: $0.width, height: $0.height) })
    }
    @ViewBuilder private var focusBoundary: some View {
        if editing { BlockFocusBoundary(store: store, blockID: block.id, moveHandleOffset: handleOffset) }
    }
    private var snapTarget: AnnotationAnchor? {
        guard multi.selectedIDs.count <= 1, block.kind == .text, moving, store.snap, let note = store.note else { return nil }
        return CanvasLayout.nearest(to: frame, note: note, excluding: block.id, tolerance: 20 / store.zoom, ignoring: block.anchorID)
    }
    var body: some View {
        let handle = store.blockSelection == block.id && store.tool == .select
            ? Rect(frame.x + handleOffset.width, frame.y + handleOffset.height, BlockMoveHandle.hitSize, BlockMoveHandle.hitSize) : nil
        CanvasItemPlacement(geometry: CanvasItemGeometry(body: frame, handle: handle)) { card } handle: { moveHandle }
            .onChange(of: dragging) { _, active in
                guard !active, let token = dragSession?.id else { return }
                // Cancellation has no onEnded callback. Defer cleanup until a normal
                // end has had a chance to commit, and never cancel a newer gesture.
                DispatchQueue.main.async {
                    if dragSession?.id == token { dragSession = nil; store.cancelBlockDrag(block.id) }
                }
            }
            .onDisappear { store.cancelBlockDrag(block.id) }
    }
    private var card: some View {
        VStack(spacing: 0) {
            if block.kind != .text { header }
            if block.collapsed != true {
                BlockScrollScope(id: block.id) {
                    if (block.kind.hasAttachment || block.relativeFilePath != nil), let url = store.attachmentURL(for: block) {
                        ICloudFileGate(files: store.iCloudFiles, url: url) {
                            selectableContents.environment(\.canvasRenderScale, store.zoom)
                        }
                    } else { selectableContents.environment(\.canvasRenderScale, store.zoom) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
            .frame(width: frame.width, height: frame.height)
            .contentShape(Rectangle())
            .background { focusBoundary }
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Palette.tint(block.tint))
                    .shadow(color: .black.opacity(selected ? 0.10 : 0.03), radius: selected ? 8 : 2, y: selected ? 3 : 1)
                    .animation(Motion.animation(Motion.gentle, reduceMotion: reduceMotion), value: selected)
            }
            .overlay(alignment: .leading) { if block.quote { Rectangle().fill(Palette.accent.opacity(0.6)).frame(width: 3) } }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected || snapTarget != nil ? Palette.accent : Color.black.opacity(0.08), lineWidth: selected ? 1.5 : 1)
                .animation(Motion.animation(Motion.gentle, reduceMotion: reduceMotion), value: selected))
            .animation(Motion.animation(Motion.snappy, reduceMotion: reduceMotion), value: block.collapsed == true)
            .overlay {
                if block.kind == .text && !editing {
                    #if os(macOS)
                    CanvasPointerSurface(area: .border(block.id))
                    #else
                    BlockBorder().fill(.clear, style: FillStyle(eoFill: true)).contentShape(BlockBorder(), eoFill: true)
                        .gesture(moveGesture).simultaneousGesture(selectionTap)
                    #endif
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if selected && multi.selectedIDs.count <= 1 && !block.locked && block.collapsed != true {
                    ResizeCorner(length: min(resizeFrame.width - 3, min(30, max(18, min(frame.width, frame.height) * 0.10))), hitSize: resizeFrame.width)
                        #if os(macOS)
                        .overlay { CanvasPointerSurface(area: .resize(block.id)) }
                        #else
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("note-paper"))
                            .updating($growth) { value, state, _ in if acceptsDrag(value.startLocation, resizing: true) { state = value.translation } }
                            .updating($dragging) { value, state, _ in state = acceptsDrag(value.startLocation, resizing: true) }
                            .onChanged { value in beginDrag(value.startLocation, resizing: true) }
                            .onEnded { endDrag($0.translation) })
                        #endif
                        .padding(.bottom, frame.maxY - resizeFrame.maxY)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .overlay(alignment: .topLeading) {
                if let anchor = snapTarget, let note = store.note, let p = CanvasLayout.point(anchor, blocks: note.blocks) {
                    Path { path in
                        path.move(to: CGPoint(x: -30, y: p.y - frame.y)); path.addLine(to: CGPoint(x: frame.width + 30, y: p.y - frame.y))
                        path.move(to: CGPoint(x: p.x - frame.x, y: -30)); path.addLine(to: CGPoint(x: p.x - frame.x, y: frame.height + 30))
                    }.stroke(Palette.accent, style: StrokeStyle(lineWidth: 1, dash: [4, 3])).allowsHitTesting(false)
                    Text("吸附 · \(anchor.label)").font(.caption2).padding(5).foregroundStyle(.white).background(Palette.accent, in: Capsule()).offset(y: -28).allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .contextMenu {
                if let source = block.sourceURL, let url = WebLink.url(source) { Link("打开资料来源", destination: url) }
                if block.reference != nil { Button("前往原位置") { store.revealReferenceSource(block) } }
                Button(block.locked ? "解锁位置和大小" : "锁定位置和大小") { store.checkpoint(); store.editBlock(block.id) { $0.locked.toggle() } }
                Button("添加文字批注") { store.addAnnotation(to: block.id) }
                Button("自定批注点位置") { store.selectBlock(block.id); store.tool = .anchor }
                if OfficeFileFormat(filename: block.assetName) != nil {
                    Button("用本机应用打开（编辑）") { store.openExternalFile(block) }
                }
                if block.kind.hasAttachment {
                    Button("独立窗口阅读") { openAttachment() }
                    #if os(macOS)
                    Button("全屏阅读") { store.openAttachment(block, fullScreen: true) }
                    #endif
                }
                if block.isFilePlugin {
                    Button("复制为引用") { store.selectBlock(block.id); store.copySelectedBlock() }
                }
                if block.kind.hasAttachment || block.kind == .link { Button(block.collapsed == true ? "展开内容" : "收起内容") { store.toggleCollapsed(block.id) } }
                if block.kind == .link, let noteID = store.selection {
                    Menu("显示方式") { ForEach(LinkDisplayMode.allCases, id: \.self) { mode in Button(mode.title) { store.setLinkMode(mode, noteID: noteID, blockID: block.id) } } }
                    Button("获取 HTML 文件") { Task { await store.fetchHTML(noteID: noteID, blockID: block.id) } }
                    Button("在系统浏览器打开") { store.openLink(block) }
                }
                if block.anchorID != nil { Button("解除批注关联") { store.checkpoint(); store.editBlock(block.id) { $0.anchorID = nil } } }
                Button("删除内容块", role: .destructive) { store.deleteBlock(block.id) }.disabled(block.locked)
            }
    }
    private var selectableContents: some View {
        contents.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        if store.tool == .select && !editing && block.kind != .link && block.kind != .pdf
                            && !(block.kind == .file && AttachmentFormat(filename: block.assetName) == nil && OfficeFileFormat(filename: block.assetName) == nil)
                            && store.interactingBlockID != block.id {
                            selectionSurface
                                .padding(.top, block.kind == .text ? 30 : block.kind == .file && AttachmentFormat(filename: block.assetName) != .image && OfficeFileFormat(filename: block.assetName) == nil ? 28 : 0)
                                .padding(.bottom, (block.kind == .pdf || OfficeFileFormat(filename: block.assetName) != nil) ? CanvasItemGeometry.pdfFooterHeight : 0)
                        }
                    }
                    .background {
                        if block.kind == .pdf { InlineInteractionSelection(store: store, blockID: block.id).frame(width: 0, height: 0) }
                    }
    }
    private var header: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                FileTypeBadge(block: block)
                Text(block.isFilePlugin ? store.attachmentTitle(block, on: store.selection) : "LaTeX").font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.head)
                    .help(store.attachmentTitle(block, on: store.selection))
                if block.reference != nil || block.relativeFilePath != nil { Image(systemName: "link").font(.system(size: 9)).help("文件引用") }
                if block.isFilePlugin, let url = store.attachmentURL(for: block) { CloudFileBadge(files: store.iCloudFiles, url: url) }
                if block.locked { Image(systemName: "lock.fill").font(.system(size: 9)) }
                if block.anchorID != nil { Image(systemName: "text.bubble").font(.system(size: 9)).help("文字批注关联") }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                #if os(macOS)
                .overlay { CanvasPointerSurface(area: .body(block.id)) }
                #else
                .gesture(moveGesture).simultaneousGesture(selectionTap)
                #endif
            if block.kind.hasAttachment || block.kind == .link {
                CanvasInlineButton(symbol: block.collapsed == true ? "chevron.down" : "chevron.up",
                    label: block.collapsed == true ? "展开预览" : "收起为标题", identifier: "block-collapse-" + block.id.uuidString,
                    ownerBlockID: block.id, enabled: !block.locked) { store.toggleCollapsed(block.id) }
                    .frame(width: 28, height: Block.collapsedHeight)
            }
            if selected && block.kind.hasAttachment {
                CanvasInlineButton(symbol: "arrow.up.left.and.arrow.down.right", label: "打开阅读器",
                    identifier: "block-reader-" + block.id.uuidString, ownerBlockID: block.id, action: openAttachment)
                    .frame(width: 28, height: Block.collapsedHeight)
            }
            if selected && block.kind == .formula { Button { store.formulaEditor = block } label: { Image(systemName: "pencil") }.buttonStyle(.plain) }
        }.foregroundStyle(selected ? Palette.accent : Color.secondary).padding(.horizontal, 8).frame(height: Block.collapsedHeight)
            .background(selected ? Palette.accent.opacity(0.08) : Color.black.opacity(0.018))
    }
    @ViewBuilder private var selectionSurface: some View {
        #if os(macOS)
        CanvasPointerSurface(area: .body(block.id))
            .accessibilityHint("单击选中或拖动，Shift 单击多选，双击编辑或打开")
        #else
        Color.clear.contentShape(Rectangle())
            .gesture(SpatialTapGesture(count: 2, coordinateSpace: .named("note-paper")).onEnded { store.tapCanvas(at: $0.location, count: 2) }
                .exclusively(before: selectionTap))
            .simultaneousGesture(moveGesture)
            .accessibilityLabel("\(block.kind == .text ? "文字" : "资料")内容块")
            .accessibilityHint("单击选中或拖动，Shift 单击多选，双击编辑或打开")
        #endif
    }
    private var moveHandle: some View {
        BlockMoveHandle(locked: block.locked, active: selected || moving)
            .accessibilityIdentifier("block-move-\(block.id)")
            #if os(macOS)
            .overlay { CanvasPointerSurface(area: .move(block.id)) }
            #else
            .simultaneousGesture(selectionTap)
            .gesture(moveGesture)
            #endif
    }
    private var selectionTap: some Gesture {
        SpatialTapGesture(coordinateSpace: .named("note-paper")).onEnded { store.tapCanvas(at: $0.location) }
    }
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("note-paper"))
            .updating($movement) { value, state, _ in if acceptsDrag(value.startLocation, resizing: false) { state = value.translation } }
            .updating($dragging) { value, state, _ in state = acceptsDrag(value.startLocation, resizing: false) }
            .onChanged { beginDrag($0.startLocation, resizing: false) }
            .onEnded { endDrag($0.translation) }
    }
    private func acceptsDrag(_ point: CGPoint, resizing: Bool) -> Bool {
        guard store.tool == .select, !block.locked else { return false }
        if let dragSession { return dragSession.resizing == resizing && dragSession.noteID == store.selection }
        return store.canBeginBlockDrag(block.id, at: point, resizing: resizing)
    }
    private func beginDrag(_ point: CGPoint, resizing: Bool) {
        guard dragSession == nil, acceptsDrag(point, resizing: resizing) else { return }
        dragSession = DragSession(frame: block.frame, resizing: resizing, noteID: store.selection)
        store.beginBlockDrag(block.id, at: point, resizing: resizing)
    }
    private func endDrag(_ translation: CGSize) {
        guard let session = dragSession else { return }; dragSession = nil
        guard session.noteID == store.selection, store.tool == .select,
              store.draggingBlockID == block.id else { store.cancelBlockDrag(block.id); return }
        let old = session.frame
        let proposed = session.resizing
            ? Rect(old.x, old.y, max(100, old.width + translation.width), max(80, old.height + translation.height))
            : Rect(old.x + translation.width, old.y + translation.height, old.width, old.height)
        store.setFrame(block.id, proposed, resizing: session.resizing)
        store.finishBlockDrag(block.id)
    }
    @ViewBuilder private var contents: some View {
        switch block.kind {
        case .text:
            MarkdownBox(store: store, block: block)
        case .formula:
            MathPreview(source: block.text, size: block.fontSize).allowsHitTesting(false)
        case .file:
            if let note = store.note { FileBlockContent(store: store, noteID: note.id, block: block) }
        case .link:
            if let note = store.note { LinkBlockContent(store: store, noteID: note.id, block: block) }
        case .pdf:
            if store.attachmentURL(for: block) != nil, let note = store.note {
                let paging = AttachmentPagination(page: block.pdfPage, pageCount: pdfPageCount ?? 0)
                let previewPage = block.locked ? block.pdfPage : paging.page
                VStack(spacing: 0) {
                    if let pdfPageCount {
                        if pdfPageCount > 0 {
                            AttachmentSurface(store: store, noteID: note.id, block: block, page: previewPage, inkEnabled: store.tool == .ink, resolutionScale: store.zoom)
                        } else {
                            ContentUnavailableView("无法读取 PDF", systemImage: "doc.questionmark", description: Text("请检查文件是否可用、已解密且包含页面。"))
                        }
                    } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                    let pagingWidth = min(52.0, max(28.0, frame.width * 0.25))
                    HStack(spacing: 4) {
                        CanvasInlineButton(symbol: "chevron.left", label: "上一页",
                            identifier: "block-pdf-previous-" + block.id.uuidString, ownerBlockID: block.id,
                            enabled: paging.hasPrevious && !block.locked) { turnPDF(-1) }
                            .frame(width: pagingWidth, height: CanvasItemGeometry.pdfFooterHeight)
                            .background(paging.hasPrevious && !block.locked ? Palette.desk.opacity(0.75) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        Spacer(minLength: 0)
                        if !block.locked && paging.pageCount > 0 && frame.width >= 156 {
                            HStack(spacing: 3) {
                                Text("第").font(.caption2).foregroundStyle(.secondary)
                                CanvasInlinePageField(page: paging.page, pageCount: paging.pageCount, ownerBlockID: block.id) { target in
                                    jumpPDF(to: target)
                                }.frame(width: min(44, max(30, Double(String(paging.pageCount).count * 8 + 16))), height: 20)
                                Text("/ \(paging.pageCount) 页").font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                            }
                        } else {
                            Text(block.locked && previewPage != paging.page ? "锁定页已不在文件中" : paging.label).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        Spacer(minLength: 0)
                        CanvasInlineButton(symbol: "chevron.right", label: "下一页",
                            identifier: "block-pdf-next-" + block.id.uuidString, ownerBlockID: block.id,
                            enabled: paging.hasNext && !block.locked) { turnPDF(1) }
                            .frame(width: pagingWidth, height: CanvasItemGeometry.pdfFooterHeight)
                            .background(paging.hasNext && !block.locked ? Palette.desk.opacity(0.75) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).padding(.horizontal, 4).frame(height: CanvasItemGeometry.pdfFooterHeight).background(.white)
                        .help(block.locked ? "预览页已锁定；可打开全屏阅读浏览其他页。" : "支持点击翻页或输入页码直接跳转；翻页只切换页内批注，页外批注保持不动。")
                }
                .task(id: block.attachmentContentIdentity) { pdfPageCount = store.pdfPageCount(for: block) }
            }
        }
    }
    private func openAttachment() {
        store.openAttachment(block)
    }
    private func turnPDF(_ delta: Int) {
        guard let noteID = store.selection else { return }
        store.turnPDFPage(noteID: noteID, blockID: block.id, by: delta)
    }
    private func jumpPDF(to target: Int) {
        guard let noteID = store.selection else { return }
        store.setPDFPage(noteID: noteID, blockID: block.id, to: target)
    }
}
@MainActor struct FormulaEditor: View {
    @ObservedObject var store: AppStore
    let block: Block
    @Environment(\.dismiss) private var dismiss
    @ViewState private var source = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("写下一个公式").font(.title2.bold()); Spacer(); Button("取消") { dismiss() } }
            MathPreview(source: source, size: 28).frame(height: 170).background(Palette.desk, in: RoundedRectangle(cornerRadius: 12))
            Text("LaTeX 源码").font(.subheadline.bold())
            TextEditor(text: $source).font(.system(.body, design: .monospaced)).frame(minHeight: 130).overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            Text("离线支持分式、根式、上下标、希腊字母、积分、求和与基础矩阵。").font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("保存公式") { store.checkpoint(); store.editBlock(block.id) { $0.text = source }; dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command) }
        }.padding(24).frame(minWidth: 420, idealWidth: 560, minHeight: 480).onAppear { source = block.text }
    }
}
