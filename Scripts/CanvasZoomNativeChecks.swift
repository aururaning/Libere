import AppKit
import SwiftUI
import WebKit
import PencilKit

@MainActor private struct CanvasZoomFixture: View {
    @ObservedObject var store: AppStore
    var body: some View { if let note = store.note { NoteCanvas(store: store, note: note) } }
}

@MainActor func runCanvasZoomNativeChecks() async throws -> Int {
    _ = NSApplication.shared
    var count = 0
    func check(_ condition: Bool, _ message: String) {
        if !condition { FileHandle.standardError.write(Data(("FAILED canvas zoom: " + message + "\n").utf8)) }
        precondition(condition, message); count += 1
    }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LibereZoom-" + UUID().uuidString)
    let store = try AppStore(root: root)
    defer { try? FileManager.default.removeItem(at: root) }
    store.create(); store.cancelRename(); store.fitToWidth = false
    // This line fits at 420 logical points but wraps at the fractional widths
    // produced by the old nested WebKit zoom. The old implementation moves the
    // last paragraph by about 164 paper points during the same pinch sequence.
    var block = Block(.text, frame: Rect(60, 60, 420, 450), text: "ALIGNMENT MARKER\n\n" + String(repeating: String(repeating: "M", count: 33) + "\n\n", count: 6))
    block.fontSize = 19.91; block.fontFamily = "Menlo"
    store.edit { $0.canvasWidth = 1600; $0.canvasHeight = 2400; $0.blocks = [block] }
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: CanvasZoomFixture(store: store)); window.contentView = host
    defer { window.contentView = nil }
    func settle(_ predicate: () -> Bool) async throws {
        for _ in 0..<250 {
            host.layoutSubtreeIfNeeded()
            if predicate() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        preconditionFailure("Zoom fixture did not finish layout")
    }
    try await settle { descendants(host).contains { $0 is WKWebView } }
    let web = descendants(host).compactMap { $0 as? WKWebView }.first!
    for _ in 0..<250 {
        if (try? await web.evaluateJavaScript("Boolean(document.querySelector('p:last-of-type'))")) as? Bool == true { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    let canvas = descendants(host).compactMap { $0 as? CanvasScrollView }.first { $0.pointerInteraction === store.canvasPointer }!
    struct Metrics {
        let width: CGFloat
        let contentHeight: CGFloat
        let paperPoint: CGPoint
        let windowPoint: CGPoint
    }
    func metrics() async throws -> Metrics {
        host.layoutSubtreeIfNeeded()
        let value = try await web.evaluateJavaScript("(() => { const p=document.querySelector('p:last-of-type'), r=p.getBoundingClientRect(); return {x:r.x,y:r.y,width:document.body.getBoundingClientRect().width,height:document.getElementById('libere-content').getBoundingClientRect().height}; })()") as! [String: NSNumber]
        let point = CGPoint(x: value["x"]!.doubleValue * web.pageZoom, y: value["y"]!.doubleValue * web.pageZoom)
        return Metrics(width: value["width"]!.doubleValue, contentHeight: value["height"]!.doubleValue,
                       paperPoint: canvas.paper.convert(point, from: web), windowPoint: web.convert(point, to: host))
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    let baseline = try await metrics()
    let path = PKStrokePath(controlPoints: [baseline.paperPoint, CGPoint(x: baseline.paperPoint.x + 120, y: baseline.paperPoint.y)].enumerated().map {
        PKStrokePoint(location: $0.element, timeOffset: Double($0.offset) * 0.1, size: CGSize(width: 2, height: 2), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
    }, creationDate: Date())
    let drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .red), path: path)])
    store.edit { $0.ink = drawing.dataRepresentation() }
    try await settle { descendants(host).compactMap { $0 as? MacInkView }.contains { $0.committedStrokeCount == 1 } }
    let ink = descendants(host).compactMap { $0 as? MacInkView }.first { $0.committedStrokeCount == 1 }!
    let original = store.note!
    func verifyAlignment(_ label: String) async throws {
        let value = try await metrics()
        check(abs(value.width - baseline.width) < 0.05 && abs(value.contentHeight - baseline.contentHeight) < 0.05,
              "\(label): zoom cannot reflow the Markdown document")
        check(hypot(value.paperPoint.x - baseline.paperPoint.x, value.paperPoint.y - baseline.paperPoint.y) < 0.05,
              "\(label): the same text remains at the same paper coordinates")
        let inkPoint = ink.convert(baseline.paperPoint, to: host)
        check(hypot(value.windowPoint.x - inkPoint.x, value.windowPoint.y - inkPoint.y) < 0.15,
              "\(label): actual rendered Markdown and PencilKit geometry stay aligned")
        check(store.note!.blocks == original.blocks && store.note!.ink == original.ink
              && store.note!.anchors == original.anchors && store.note!.revision == original.revision,
              "\(label): zoom leaves persisted frames, text, anchors and ink unchanged")
        check(web.pageZoom == 1 && web.magnification == 1 && !web.allowsMagnification,
              "\(label): the embedded web page cannot add an independent zoom")
    }
    for target in [1.61, 0.73, 1.13, 2.17, 0.61, 1.0] {
        let start = canvas.magnification, delta = pow(target / start, 1.0 / 6.0) - 1
        for step in 0..<6 {
            canvas.applyMagnification(delta, at: CGPoint(x: 260, y: 250), phase: step == 0 ? .began : .changed)
            try await verifyAlignment("live \(target)/\(step)")
        }
        check(abs(canvas.magnification - target) < 0.000001, "Fractional pinch values are preserved without coarse rounding")
        let unpublished = store.zoom
        try await Task.sleep(nanoseconds: 260_000_000)
        check(canvas.liveMagnifying && store.zoom == unpublished, "A phased pinch can pause without being committed or restarted")
        canvas.applyMagnification(0, at: CGPoint(x: 260, y: 250), phase: .ended)
        try await settle { abs(store.zoom - target) < 0.000001 && !canvas.liveMagnifying }
        for step in 0..<5 {
            try await Task.sleep(nanoseconds: 10_000_000)
            try await verifyAlignment("ended \(target)/\(step)")
        }
    }
    // Verify AppKit's focal-point conversion with a scrollable document away
    // from clamping boundaries, independently of web layout and ink rendering.
    let focal = CanvasScrollView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
    focal.update(pageID: UUID(), size: CGSize(width: 4000, height: 4000), zoom: 1, fitting: false, content: AnyView(Color.white))
    focal.layoutSubtreeIfNeeded(); focal.reveal(CGRect(x: 1800, y: 1800, width: 400, height: 400))
    let anchor = CGPoint(x: 2000, y: 2000), expected = focal.paper.convert(anchor, to: focal)
    for delta in [0.013, 0.027, -0.019, 0.008] {
        focal.applyMagnification(delta, at: focal.paper.convert(expected, from: focal), phase: .changed)
        let actual = focal.paper.convert(anchor, to: focal)
        check(hypot(actual.x - expected.x, actual.y - expected.y) < 0.5, "A stationary pinch focus stays at the same screen point")
    }
    focal.applyMagnification(0, at: anchor, phase: .ended)
    print("PASS: \(count) continuous proportional zoom, fixed Markdown layout and ink alignment assertions")
    return count
}
