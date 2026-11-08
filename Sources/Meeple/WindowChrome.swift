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

    /// Points left clear at the top for the window buttons when they're drawn, and a smaller breathing
    /// space in fullscreen. Zero was wrong: with no inset the search field sat flush against the top edge,
    /// which read as clipped rather than roomy.
    private static let windowedInset: CGFloat = 52
    private static let fullscreenInset: CGFloat = 16

    private func apply(_ window: NSWindow) {
        let inset = window.styleMask.contains(.fullScreen) ? Self.fullscreenInset : Self.windowedInset
        if inset != topInset { topInset = inset }
    }
}
