import Foundation

// The seam between Meeple's core and whatever hosts it.
//
// The core (AppModel, ChatViewModel, TeamRouter, ConnectorManager, MeepleStorage) never imports
// SwiftUI or AppKit and never looks at windows. A host feeds it a few plain inputs
// (`setPresence`, `systemWillSleep`, `systemDidWake`, user clicks) and gives it a few adapters
// (`ChatProvider`, `SecretStore`, `Notifier`, `LoginItemService`). Today the host is the Meeple
// app itself; later the same core could run in a separate helper process or on a server, with
// the window talking to it over IPC.

/// A bot paused by the router's loop check. Saved in team/paused.json until the user resumes it.
public struct LoopPause: Codable, Equatable, Sendable {
    public var botID: UUID
    public var reason: String
    public var date: Date
    public init(botID: UUID, reason: String, date: Date = Date()) {
        self.botID = botID
        self.reason = reason
        self.date = date
    }
}

/// Why a bot wants the user's attention.
public enum AttentionKind: String, Equatable, Sendable {
    case replyFinished
    case needsApproval
    case needsYou
}

/// A notification the core asks the host to show. It carries no message text (bot output is
/// untrusted and may be private). A "needs approval" one names the pending card (`approvalID`)
/// and the tool, so the host can offer Approve and Deny buttons; those buttons resolve only that
/// exact card, through `AppModel.answerFromNotification`, and do nothing once it is gone.
public struct BotNotification: Equatable, Sendable {
    public var botID: UUID
    public var kind: AttentionKind
    public var title: String
    public var body: String
    /// The approval card this notification asks about (only for `.needsApproval`).
    public var approvalID: UUID?

    nonisolated public static let approvalCategory = "MEEPLE_APPROVAL"
    nonisolated public static let approveAction = "MEEPLE_APPROVE"
    nonisolated public static let denyAction = "MEEPLE_DENY"

    public init(botID: UUID, kind: AttentionKind, botName: String, approvalID: UUID? = nil, toolLabel: String? = nil) {
        self.botID = botID
        self.kind = kind
        self.title = botName
        self.approvalID = kind == .needsApproval ? approvalID : nil
        switch kind {
        case .replyFinished: body = "Finished a reply."
        case .needsApproval:
            if let toolLabel, !toolLabel.isEmpty {
                body = "Wants to use \(toolLabel). Approve or deny here, or open Meeple."
            } else {
                body = "Wants to use a tool and is waiting for your approval in Meeple."
            }
        case .needsYou: body = "Needs your attention in Meeple."
        }
    }

    /// Short, single-line tool label for a notification: the tool name and the start of its summary.
    public static func toolLabel(name: String, summary: String) -> String {
        let firstLine = summary.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        let clipped = firstLine.count > 90 ? String(firstLine.prefix(90)) + "…" : firstLine
        return clipped.isEmpty ? name : "\(name): \(ActivityRedactor.redact(clipped))"
    }
}

/// What a notification action did.
public enum NotificationAnswer: Equatable, Sendable {
    case approved
    case denied
    /// The card is gone (answered, timed out, paused, app restarted) or the bot is paused: nothing happened.
    case ignored
}

/// Shows system notifications. The live one wraps UserNotifications; tests use a fake.
@MainActor
public protocol Notifier: AnyObject {
    /// Asks macOS for permission. Called only when the user turns notifications on.
    func requestPermission() async -> Bool
    func post(_ notification: BotNotification)
}

/// What the menu bar shows.
public struct CoreActivity: Equatable, Sendable {
    public var working = 0
    public var waitingForApproval = 0
    public var unread = 0
    public var paused = false
    public var asleep = false
    public init() {}

    public var summary: String {
        if asleep { return "Waiting for the Mac to wake" }
        if paused { return "Paused" }
        var parts: [String] = []
        if waitingForApproval > 0 { parts.append("\(waitingForApproval) waiting for approval") }
        if working > 0 { parts.append("\(working) working") }
        if unread > 0 { parts.append("\(unread) unread") }
        return parts.isEmpty ? "Idle" : parts.joined(separator: " · ")
    }
}

// MARK: Launch at login

public enum LoginItemStatus: Equatable, Sendable {
    case notRegistered
    case enabled
    /// Registered, but the user must allow it in System Settings ▸ General ▸ Login Items.
    case requiresApproval
    /// macOS can't find a bundled app to register (e.g. running from `swift run`).
    case notFound
}

/// Registers the app itself as a login item. The live one wraps `SMAppService.mainApp`.
@MainActor
public protocol LoginItemService: AnyObject {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

/// The "Launch at login" setting. macOS is the source of truth, so nothing is saved by Meeple.
@MainActor
public final class LoginItemController: ObservableObject {
    @Published public private(set) var status: LoginItemStatus
    @Published public private(set) var message: String?
    private let service: LoginItemService?

    /// `service` is nil when the host can't offer login items at all.
    public init(service: LoginItemService?) {
        self.service = service
        self.status = service?.status ?? .notFound
    }

    /// The toggle is usable only from a real app bundle.
    public var isAvailable: Bool { service != nil && status != .notFound }
    /// What the toggle shows as on.
    public var isOn: Bool { status == .enabled || status == .requiresApproval }

    /// Why the toggle is off or needs more, for the Settings screen.
    public var explanation: String {
        switch status {
        case .notFound:
            return "Launch at login only works from the built Meeple.app (scripts/build-app.sh), ideally copied to /Applications."
        case .requiresApproval:
            return "macOS needs you to allow Meeple in System Settings ▸ General ▸ Login Items."
        case .enabled:
            return "Meeple opens when you log in. After moving or rebuilding the app, turn this off and on again."
        case .notRegistered:
            return "Meeple opens only when you start it."
        }
    }

    public func refresh() {
        if let service { status = service.status }
    }

    public func setEnabled(_ on: Bool) {
        guard let service, isAvailable || on == false else {
            message = explanation
            return
        }
        do {
            if on { try service.register() } else { try service.unregister() }
            message = nil
        } catch {
            message = "Couldn't change Launch at login: \(error.localizedDescription)"
        }
        status = service.status
        if on && status == .requiresApproval { message = explanation }
    }
}
