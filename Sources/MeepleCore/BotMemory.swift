import Foundation
import Combine

public enum MemoryError: LocalizedError, Equatable {
    case empty, tooLong, full, notFound

    public var errorDescription: String? {
        switch self {
        case .empty: return "A memory note can't be empty."
        case .tooLong: return "Keep a memory note under \(BotMemory.maxNoteLength) characters."
        case .full: return "This bot's memory is full (\(BotMemory.maxNotes) notes). Delete some first."
        case .notFound: return "No memory note matches that."
        }
    }
}

/// One bot's memory notes, saved in that bot's own folder.
@MainActor
public final class BotMemory: ObservableObject {
    nonisolated public static let maxNoteLength = 500
    nonisolated public static let maxNotes = 200

    @Published public private(set) var notes: [MemoryNote]
    public let botID: UUID
    private let storage: MeepleStorage

    public init(botID: UUID, storage: MeepleStorage) {
        self.botID = botID
        self.storage = storage
        self.notes = storage.loadMemory(botID: botID)
    }

    @discardableResult
    public func add(_ text: String, source: MemorySource = .user) throws -> MemoryNote {
        let clean = try validate(text)
        if let same = notes.first(where: { $0.text.caseInsensitiveCompare(clean) == .orderedSame }) { return same }
        guard notes.count < BotMemory.maxNotes else { throw MemoryError.full }
        let note = MemoryNote(text: clean, source: source)
        try commit(notes + [note])
        return note
    }

    public func update(id: UUID, text: String) throws {
        let clean = try validate(text)
        guard let i = notes.firstIndex(where: { $0.id == id }) else { throw MemoryError.notFound }
        var next = notes
        next[i].text = clean
        next[i].updatedAt = Date().roundedToMilliseconds
        try commit(next)
    }

    public func remove(id: UUID) throws {
        guard notes.contains(where: { $0.id == id }) else { throw MemoryError.notFound }
        try commit(notes.filter { $0.id != id })
    }

    /// Finds a note by its short id (as shown to the model, brackets optional) or by exact text.
    public func note(matching key: String) -> MemoryNote? {
        var k = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if k.hasPrefix("[") && k.hasSuffix("]") { k = String(k.dropFirst().dropLast()) }
        guard !k.isEmpty else { return nil }
        if k.count >= 4 {
            let byID = notes.filter { $0.id.uuidString.lowercased().hasPrefix(k) }
            if byID.count == 1 { return byID[0] }
        }
        return notes.first { $0.text.lowercased() == k }
    }

    private func validate(_ text: String) throws -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw MemoryError.empty }
        guard clean.count <= BotMemory.maxNoteLength else { throw MemoryError.tooLong }
        return clean
    }

    private func commit(_ next: [MemoryNote]) throws {
        try storage.saveMemory(next, botID: botID)
        notes = next
    }
}
