import AppKit
import SwiftUI
import PDFKit

/// Resolve through the real window hierarchy before invoking the native action.
/// Physical mouse/touch delivery is additionally checked in the isolated UI fixture.
@MainActor func runPDFInputNativeChecks() async throws -> Int {
    _ = NSApplication.shared
    var count = 0
    func check(_ condition: Bool, _ label: String) {
        if !condition { FileHandle.standardError.write(Data(("FAILED PDF input: " + label + "\n").utf8)) }
        precondition(condition, label); count += 1
    }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LiberePDFInput-" + UUID().uuidString)
    let store = try AppStore(root: root)
    defer { try? FileManager.default.removeItem(at: root) }
    store.create(); store.cancelRename(); store.fitToWidth = false; store.snap = false
    let data = NSMutableData(); var media = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &media, nil)!
    for page in 1...3 {
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("PDF input regression page \(page)" as NSString).draw(at: CGPoint(x: 50, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 20)])
        NSGraphicsContext.restoreGraphicsState(); context.endPDFPage()
    }
    context.closePDF()
    let file = root.appendingPathComponent("three-pages.pdf"); try (data as Data).write(to: file)
    check(store.referenceFile(file), "The test uses an indexed three-page original")
    let blockID = store.block!.id, noteID = store.selection!
    store.edit {
        $0.paper = .wideContinuous; $0.canvasWidth = 1400; $0.canvasHeight = 2600
        $0.blocks[0].frame = Rect(48, 24, 660, 920)
    }
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1354, height: 896), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: LibraryView(store: store)); window.contentView = host
    defer { window.contentView = nil }
    func settle(_ predicate: () -> Bool) async throws {
        for _ in 0..<250 {
            host.layoutSubtreeIfNeeded()
            if predicate() {
                try await Task.sleep(nanoseconds: 25_000_000); host.layoutSubtreeIfNeeded(); return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        preconditionFailure("PDF input fixture did not finish layout")
    }
    func current() -> Block { store.note!.blocks.first { $0.id == blockID }! }
    func canvas() -> CanvasScrollView? { descendants(host).compactMap { $0 as? CanvasScrollView }.first { $0.pointerInteraction === store.canvasPointer } }
    func button(_ name: String) -> CanvasInlineButtonControl? {
        descendants(host).compactMap { $0 as? CanvasInlineButtonControl }.first { $0.accessibilityIdentifier() == "block-" + name + "-" + blockID.uuidString }
    }
    func preview() -> SinglePagePDFView? { descendants(host).compactMap { $0 as? SinglePagePDFView }.first }
    try await settle { canvas() != nil && button("pdf-next") != nil && preview()?.displayedPage != nil }
    let viewport = canvas()!
    func show(_ control: CanvasInlineButtonControl) {
        viewport.reveal(viewport.paper.convert(control.bounds, from: control)); host.layoutSubtreeIfNeeded()
    }
    func center(_ control: CanvasInlineButtonControl) -> CGPoint {
        control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
    }
    func windowTarget(_ point: CGPoint) -> NSView? { host.hitTest(host.superview?.convert(point, from: nil) ?? point) }
    func activateVisibleControl(_ control: CanvasInlineButtonControl) {
        let point = center(control)
        check(windowTarget(point) === control, "A real mouse press resolves to the visible button")
        (windowTarget(point) as? NSButton)?.performClick(nil)
    }
    for zoom in [0.35, 0.5, 0.61, 1.0, 1.37, 1.5, 2.0] {
        store.zoom = zoom
        try await settle { abs(viewport.magnification - zoom) < 0.001 }
        for name in ["collapse", "reader", "pdf-previous", "pdf-next"] {
            let control = button(name)!; show(control)
            check(control.containsVisiblePoint(center(control)), "The \(name) checks are on screen at \(zoom)")
            for point in [CGPoint(x: 2, y: 2), CGPoint(x: 26, y: 2), CGPoint(x: 2, y: control.bounds.height - 2), CGPoint(x: 26, y: control.bounds.height - 2), CGPoint(x: 14, y: control.bounds.midY)] {
                let location = control.convert(point, to: nil)
                check(windowTarget(location) === control, "The full window delivers \(name) to its native control at \(zoom)")
                check(viewport.pointerArea(at: location, in: window) == nil, "Canvas movement does not steal \(name) at \(zoom)")
                check(!viewport.selectTouch(at: location, in: window), "Finger block-selection yields \(name) to its control at \(zoom)")
            }
        }
    }
    store.zoom = 0.61; try await settle { abs(viewport.magnification - 0.61) < 0.001 }
    let initialFrame = current().frame
    for expected in [1, 2, 2] {
        let next = button("pdf-next")!; show(next)
        let before = viewport.contentView.bounds.origin
        activateVisibleControl(next)
        try await settle { current().pdfPage == expected && preview()?.displayedPage?.string?.contains("page \(expected + 1)") == true }
        check(current().frame == initialFrame, "Paging never resizes or moves the PDF frame")
        check(hypot(viewport.contentView.bounds.minX - before.x, viewport.contentView.bounds.minY - before.y) < 0.5,
              "A page-button click keeps the outer canvas viewport still")
    }
    for expected in [1, 0, 0] {
        let previous = button("pdf-previous")!; show(previous); activateVisibleControl(previous)
        try await settle { current().pdfPage == expected && preview()?.displayedPage?.string?.contains("page \(expected + 1)") == true }
        check(current().pdfPage == expected, "Previous-page clicks stop at the real first page")
    }
    let collapse = button("collapse")!; show(collapse); activateVisibleControl(collapse)
    try await settle { current().collapsed == true }
    check(current().collapsed == true, "The control resolved through the full window collapses the PDF")
    let expand = button("collapse")!; show(expand); activateVisibleControl(expand)
    try await settle { current().collapsed != true && preview()?.displayedPage != nil }
    check(current().frame == initialFrame, "Expand restores the exact original frame")
    store.clearBlockSelection(); try await settle { button("reader") == nil }
    let unselectedNext = button("pdf-next")!; show(unselectedNext); activateVisibleControl(unselectedNext)
    try await settle { current().pdfPage == 1 }
    check(current().pdfPage == 1, "An unselected PDF turns on the first click")
    store.editBlock(blockID) { $0.locked = true }; try await settle { button("pdf-next")?.isEnabled == false }
    let locked = current()
    for name in ["pdf-next", "collapse"] {
        let control = button(name)!; show(control); activateVisibleControl(control)
        check(current() == locked, "Locked PDF \(name) preserves its frame and preview page")
    }
    check(try Data(contentsOf: file) == data as Data, "The PDF original is unchanged")
    check(store.selection == noteID, "Input never navigates to a different note")
    print("PASS: \(count) real-window PDF button hit, action, touch ownership and paging stability assertions")
    return count
}
