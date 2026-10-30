import Foundation

/// Tabs of a bot's own settings screen.
public enum BotSettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, memory, connectors
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .general: return "General"
        case .memory: return "Memory"
        case .connectors: return "Connectors"
        }
    }
    public var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .memory: return "brain"
        case .connectors: return "point.3.connected.trianglepath.dotted"
        }
    }
}

/// "Open this bot's settings on this tab."
public struct BotSettingsRequest: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let botID: UUID
    public var tab: BotSettingsTab
    public init(botID: UUID, tab: BotSettingsTab) {
        self.botID = botID
        self.tab = tab
    }
    public static func == (a: Self, b: Self) -> Bool { a.botID == b.botID && a.tab == b.tab }
}

/// Every place that opens bot settings, and where it lands.
public enum BotSettingsEntry: Sendable {
    case chatHeaderSettings(UUID)
    case chatHeaderMemory(UUID)
    case contextMenuSettings(UUID)
    case contextMenuMemory(UUID)
    /// Bots ▸ Bot Settings… (needs a selected bot).
    case botsMenuSettings(UUID?)
    /// Bots ▸ Memory… (⇧⌘M), kept from the old Memory sheet.
    case botsMenuMemory(UUID?)

    public var request: BotSettingsRequest? {
        switch self {
        case .chatHeaderSettings(let id), .contextMenuSettings(let id): return BotSettingsRequest(botID: id, tab: .general)
        case .chatHeaderMemory(let id), .contextMenuMemory(let id): return BotSettingsRequest(botID: id, tab: .memory)
        case .botsMenuSettings(let id): return id.map { BotSettingsRequest(botID: $0, tab: .general) }
        case .botsMenuMemory(let id): return id.map { BotSettingsRequest(botID: $0, tab: .memory) }
        }
    }
}
