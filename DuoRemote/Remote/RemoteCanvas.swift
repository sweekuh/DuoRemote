import SwiftUI
import UIKit

/// The remote screen: framebuffer rendering, zoom/pan and touch → mouse.
/// `obscuredInsets` are the edges covered by chrome (key bar, keyboard, safe areas): the canvas
/// still draws under them, but fits and scrolls so content can be brought out from beneath.
struct RemoteCanvas: UIViewRepresentable {
    let session: VNCSession
    var obscuredInsets: EdgeInsets
    /// Forces an input mode regardless of the session's (laptop pose: the screen half is direct touch).
    var inputModeOverride: InputMode?
    /// Full screen: the Mac covers the canvas to its edges.
    var fillsScreen = false

    init(session: VNCSession, obscuredInsets: EdgeInsets = EdgeInsets(), inputModeOverride: InputMode? = nil,
         fillsScreen: Bool = false) {
        self.session = session
        self.obscuredInsets = obscuredInsets
        self.inputModeOverride = inputModeOverride
        self.fillsScreen = fillsScreen
    }

    func makeUIView(context: Context) -> RemoteCanvasView {
        RemoteCanvasView(session: session)
    }

    func updateUIView(_ view: RemoteCanvasView, context: Context) {
        view.attach(session)
        view.inputModeOverride = inputModeOverride
        view.fillsScreen = fillsScreen
        let rtl = context.environment.layoutDirection == .rightToLeft
        view.obscuredInsets = UIEdgeInsets(top: obscuredInsets.top,
                                           left: rtl ? obscuredInsets.trailing : obscuredInsets.leading,
                                           bottom: obscuredInsets.bottom,
                                           right: rtl ? obscuredInsets.leading : obscuredInsets.trailing)
    }
}
