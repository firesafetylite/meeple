import AppKit
import SwiftUI

/// Hands the SwiftUI window to `WindowChrome` so it can tell whether we're in fullscreen.
///
/// SwiftUI has no direct "am I fullscreen" query, and the answer decides whether the sidebar reserves room
/// for the window buttons. A zero-sized probe reads `NSView.window` once it's in the hierarchy.
struct WindowAccess: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window { WindowChrome.shared.observe(window) }
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if let window = view.window { WindowChrome.shared.observe(window) }
    }
}
