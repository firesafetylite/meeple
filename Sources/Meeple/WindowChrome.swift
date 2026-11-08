import AppKit
import SwiftUI

/// Tells views how much room the window buttons need at the top.
///
/// With `.hiddenTitleBar` the traffic lights float over the content, so the sidebar reserves space for them.
/// In fullscreen there are no traffic lights, so that space is wasted and the sidebar looks pushed down —
/// this publishes "none" when the window goes fullscreen so the gap collapses.
@MainActor
final class WindowChrome: ObservableObject {
    public static let shared = WindowChrome()

    /// Points to leave clear at the top for the window buttons. 0 when they aren't drawn.
    @Published public private(set) var topInset: CGFloat = 52

    private var observers: [NSObjectProtocol] = []

    private init() {}

    /// Call once the window exists. Safe to call more than once.
    func observe(_ window: NSWindow) {
        guard observers.isEmpty else { return }
        apply(window)
        let centre = NotificationCenter.default
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                     NSWindow.didResizeNotification] {
            observers.append(centre.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                guard let window else { return }
                Task { @MainActor in self?.apply(window) }
            })
        }
    }

    private func apply(_ window: NSWindow) {
        // Fullscreen draws no window buttons, so nothing needs clearing.
        let inset: CGFloat = window.styleMask.contains(.fullScreen) ? 0 : 52
        if inset != topInset { topInset = inset }
    }
}
