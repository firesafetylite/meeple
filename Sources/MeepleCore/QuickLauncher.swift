import Foundation

/// The pieces of the quick launcher that don't need AppKit: which bots it lists and how
/// the highlight moves. The panel itself lives in the app target.
public enum QuickLauncher {
    /// The default hotkey, as shown in Settings and the README.
    public static let hotKeyText = "⌃⌥Space"

    /// Bots matching `query` (case and accent insensitive, name only), paused ones left out.
    /// Names that start with the query come first; otherwise the sidebar order is kept.
    public static func candidates(bots: [Bot], query: String, paused: Set<UUID>) -> [Bot] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let awake = bots.filter { !$0.paused && !paused.contains($0.id) }
        guard !q.isEmpty else { return awake }
        let fold: (String) -> String = { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let needle = fold(q)
        let hits = awake.filter { fold($0.name).contains(needle) }
        let starts = hits.filter { fold($0.name).hasPrefix(needle) }
        return starts + hits.filter { !fold($0.name).hasPrefix(needle) }
    }

    /// Moves the highlight by `step`, wrapping around. Returns 0 for an empty list.
    public static func move(_ index: Int, by step: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index + step) % count + count) % count
    }
}

@MainActor
extension AppModel {
    /// Bots the quick launcher offers right now. Empty while Pause All is on.
    public func quickLauncherBots(matching query: String) -> [Bot] {
        if isPaused { return [] }
        return QuickLauncher.candidates(bots: bots, query: query, paused: loopPausedBotIDs)
    }
}
