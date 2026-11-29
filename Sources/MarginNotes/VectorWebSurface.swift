import SwiftUI
import WebKit

private struct CanvasRenderScaleKey: EnvironmentKey { static let defaultValue = 1.0 }
extension EnvironmentValues {
    var canvasRenderScale: Double {
        get { self[CanvasRenderScaleKey.self] }
        set { self[CanvasRenderScaleKey.self] = newValue }
    }
}

/// Keep web layout in paper coordinates. The native canvas owns display scaling.
/// Changing both WebKit pageZoom and an inverse SwiftUI transform caused fractional
/// viewport rounding to rewrap text during a pinch, moving it relative to saved ink.
@MainActor struct VectorWebSurface<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        GeometryReader { geometry in
            content().frame(width: geometry.size.width, height: geometry.size.height)
        }.clipped()
    }
}

@MainActor enum WebVectorScale {
    static func apply(to view: WKWebView) {
        if view.pageZoom != 1 { view.pageZoom = 1 }
        #if os(macOS)
        view.allowsMagnification = false
        if view.magnification != 1 { view.magnification = 1 }
        #endif
        #if os(iOS)
        // The outer canvas owns the two-finger gesture; preserve one-finger web scrolling.
        view.scrollView.pinchGestureRecognizer?.isEnabled = false
        #endif
    }
}
