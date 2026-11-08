import Foundation
import MeepleCore

/// What the picker draws: a command and whether it's highlighted by the current fragment.
public struct CommandOption: Equatable {
    public var command: ChatCommand
    public init(command: ChatCommand) { self.command = command }
}

/// The draft-parsing side, kept out of the view so it can be tested without SwiftUI.
public enum CommandQuery {
    /// Commands to offer for this draft. Empty unless the draft is a leading "/" and nothing after it has a
    /// space yet, so once the user has typed arguments the list gets out of the way.
    public static func matches(in text: String) -> [CommandOption] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("/"), !trimmed.contains(" "), !trimmed.contains("\n") else { return [] }
        return ChatCommand.matching(trimmed).map { CommandOption(command: $0) }
    }

    /// The draft with the half-typed command replaced by the full one. A trailing space is added because the
    /// useful next thing is the arguments, not more of the name.
    public static func complete(_ text: String, with command: ChatCommand) -> String {
        command.usage + " "
    }
}
