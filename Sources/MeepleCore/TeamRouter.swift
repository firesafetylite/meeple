import Foundation

/// What the router needs from the app. `AppModel` provides it.
@MainActor
public protocol TeamHost: AnyObject {
    var teamBots: [Bot] { get }
    var teamIsPaused: Bool { get }
    func teamChat(for id: UUID) -> ChatViewModel?
    /// Pauses these bots until the user resumes them (loop check).
    func teamPause(_ ids: [UUID], reason: String)
    /// Names of the group chats this bot is in.
    func teamGroupNames(for botID: UUID) -> [String]
    /// A bot's own post into one of its group chats; returns what to tell the bot.
    func teamPost(from botID: UUID, toGroup name: String, text: String) -> String
    /// A bot's forward (or sent attachment) into one of its group chats; returns what to tell the bot.
    func teamForward(from botID: UUID, toGroup name: String, payload: OutgoingAttachments) -> String
}

extension TeamHost {
    public func teamGroupNames(for botID: UUID) -> [String] { [] }
    public func teamPost(from botID: UUID, toGroup name: String, text: String) -> String { "Group chats aren't available here." }
    public func teamForward(from botID: UUID, toGroup name: String, payload: OutgoingAttachments) -> String { "Not forwarded: group chats aren't available here." }
}

/// The one place bot-to-bot messages go through. Bots never talk directly: a bot calls
/// `message_bot`, the router checks every limit, logs the message, shows it (labelled as coming
/// from a bot) in the receiver's chat, and returns the receiver's one reply.
@MainActor
public final class TeamRouter: ObservableObject {
    /// The full log, oldest first (also on disk in team/messages.jsonl).
    @Published public private(set) var log: [TeamMessage]
    public var limits: TeamLimits
    public weak var host: TeamHost?
    public var usage: UsageMeter?
    /// The activity history (bot-to-bot messages). Set by AppModel.
    public var activityLog: ActivityLog?
    public var now: () -> Date = { Date() }
    /// How long to wait for a receiver that is busy with something else.
    public var busyTimeout: Duration = .seconds(300)
    nonisolated public static let maxMessageLength = 8_000

    private let storage: MeepleStorage
    /// Bots in each task currently waiting on a reply (re-entering them would deadlock).
    private var waiting: [UUID: Set<UUID>] = [:]
    /// Bots the user named with @ in a task's first message: the sender may message them in that task.
    private var userApproved: [UUID: Set<UUID>] = [:]
    /// A message a bot sent to the bot that is waiting on it. It becomes that bot's reply, so the
    /// waiting bot gets it as the result of its own message_bot call and can answer in a new one.
    private var sentBack: [UUID: [UUID: String]] = [:]

    public init(storage: MeepleStorage, limits: TeamLimits, usage: UsageMeter? = nil) {
        self.storage = storage
        self.limits = limits
        self.usage = usage
        self.log = storage.loadTeamMessages()
    }

    public var threads: [TeamThread] { TeamFeed.threads(log) }

    /// Bots (other than `senderID`) the user named with @Name in `text`.
    public func bots(mentionedIn text: String, by senderID: UUID) -> [Bot] {
        guard let host else { return [] }
        return Mentions.mentioned(in: text, among: host.teamBots, excluding: senderID)
    }

    /// The user named these bots in a message that starts `task`, which lets the bot reach them in it.
    public func userMentioned(_ ids: [UUID], task: UUID) {
        guard !ids.isEmpty else { return }
        userApproved[task, default: []].formUnion(ids)
    }

    public func groupNames(for botID: UUID) -> [String] { host?.teamGroupNames(for: botID) ?? [] }

    public func postToGroup(from botID: UUID, group: String, text: String) -> String {
        host?.teamPost(from: botID, toGroup: group, text: text) ?? "Group chats aren't available here."
    }

    /// Pictures or files a bot sends into one of its group chats.
    public func forwardToGroup(from botID: UUID, group: String, payload: OutgoingAttachments) -> String {
        host?.teamForward(from: botID, toGroup: group, payload: payload) ?? "Not forwarded: group chats aren't available here."
    }

    /// `forward_message`: to a group (exact name first), else a teammate bot by exact name (through `send`, so every
    /// bot-to-bot limit applies), else a group whose name contains the words.
    public func forward(from botID: UUID, to target: String, payload: OutgoingAttachments, task: TaskContext?) async -> String {
        guard let host else { return "Not forwarded: forwarding isn't available here." }
        let wanted = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = groupNames(for: botID)
        if groups.contains(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) {
            return forwardToGroup(from: botID, group: wanted, payload: payload)
        }
        if host.teamBots.contains(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) {
            let result = await send(from: botID, to: wanted, text: payload.note, task: task, attachments: payload)
            if result.hasPrefix("Not sent: ") { return "Not forwarded: " + result.dropFirst("Not sent: ".count) }
            return result
        }
        if !wanted.isEmpty, groups.contains(where: { $0.lowercased().contains(wanted.lowercased()) }) {
            return forwardToGroup(from: botID, group: wanted, payload: payload)
        }
        let mates = teammateNames(for: botID)
        return "Not forwarded: there is no group chat or teammate called \"\(wanted)\". Your group chats: \(groups.isEmpty ? "none" : groups.joined(separator: ", ")). Teammates: \(mates.isEmpty ? "none" : mates.joined(separator: ", "))."
    }

    public func teammateNames(for botID: UUID) -> [String] {
        guard let host, let bot = host.teamBots.first(where: { $0.id == botID }) else { return [] }
        return bot.allowedTeammates.compactMap { id in host.teamBots.first { $0.id == id }?.name }
    }

    /// Normalized text for the loop check: case, punctuation and spacing don't matter.
    public static func loopKey(_ text: String) -> String {
        let kept = text.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Sends `text` from one bot to a teammate and returns what the sending bot's tool call sees.
    public func send(from senderID: UUID, to target: String, text rawText: String, task: TaskContext?,
                     attachments: OutgoingAttachments? = nil) async -> String {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host, let sender = host.teamBots.first(where: { $0.id == senderID }) else {
            return "Not sent: the sending bot no longer exists."
        }
        guard !text.isEmpty || attachments?.isEmpty == false else { return "Not sent: the message is empty." }
        // What the log, the loop check and the hand-off notice see: the note, or what was forwarded.
        let logText = attachments.map { a in
            "Forwarded \(a.summary)" + (text.isEmpty ? "" : ": " + text)
        } ?? text
        guard text.count <= Self.maxMessageLength else {
            return "Not sent: keep messages under \(Self.maxMessageLength) characters."
        }
        let task = task ?? TaskContext(taskID: UUID(), originBotID: sender.id)
        let wanted = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedNames = teammateNames(for: sender.id)
        guard let receiver = host.teamBots.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame })
                ?? host.teamBots.first(where: { $0.id.uuidString.caseInsensitiveCompare(wanted) == .orderedSame }) else {
            return "Not sent: there is no bot called \"\(wanted)\". Teammates you may message: \(allowedNames.isEmpty ? "none" : allowedNames.joined(separator: ", "))."
        }
        guard receiver.id != sender.id else { return "Not sent: a bot can't message itself." }

        func block(_ reason: String) -> String {
            record(TeamMessage(taskID: task.taskID, kind: .blocked, fromBotID: sender.id, toBotID: receiver.id,
                               fromName: sender.name, toName: receiver.name, text: reason, date: now(),
                               originBotID: task.originBotID))
            return "Not sent: " + reason
        }

        if host.teamIsPaused { return block("Meeple is paused (Pause All).") }
        // A bot that was messaged in this task may always answer back to the bot that messaged it,
        // so a conversation can go both ways even if only one of them is allowed to start one.
        let isAnsweringBack = log.contains { $0.taskID == task.taskID && $0.kind == .request
            && $0.fromBotID == receiver.id && $0.toBotID == sender.id }
        let userNamedThem = userApproved[task.taskID]?.contains(receiver.id) == true
        guard sender.allowedTeammates.contains(receiver.id) || isAnsweringBack || userNamedThem else {
            return block("\(receiver.name) isn't one of \(sender.name)'s allowed teammates.")
        }
        guard let receiverChat = host.teamChat(for: receiver.id) else { return block("\(receiver.name) isn't available.") }
        if host.teamChat(for: sender.id)?.isPaused == true { return block("\(sender.name) is paused.") }
        if receiverChat.isPaused { return block("\(receiver.name) is paused.") }
        if waiting[task.taskID]?.contains(receiver.id) == true {
            // The receiver is blocked on a message this bot is answering right now. Hand the new message
            // back as this bot's reply instead of opening a second channel.
            sentBack[task.taskID, default: [:]][sender.id] = logText
            return "Sent to \(receiver.name). \(receiver.name) is waiting on your answer, so this message goes back to them as your reply. Stop here; they will answer in a new message."
        }

        let hop = log.filter { $0.taskID == task.taskID && $0.kind == .request }.count + 1
        if hop > limits.maxHopsPerTask {
            let reason = "This task reached the hop limit (\(limits.maxHopsPerTask) hand-offs between bots). Stop handing it on and answer with what you have."
            host.teamChat(for: task.originBotID)?.addNotice(
                "A task I started was handed between bots \(limits.maxHopsPerTask) times, the hop limit, so Meeple stopped it there. How would you like to continue?",
                team: TeamInfo(taskID: task.taskID, otherBotID: receiver.id, otherBotName: receiver.name), needsAttention: true)
            return block(reason)
        }

        let hourAgo = now().addingTimeInterval(-3600)
        let sentLastHour = log.filter { $0.kind == .request && $0.fromBotID == sender.id && $0.date > hourAgo }.count
        if sentLastHour >= limits.maxSendsPerHour {
            return block("\(sender.name) has sent \(sentLastHour) messages to other bots in the last hour (limit \(limits.maxSendsPerHour)). Try again later.")
        }

        let key = Self.loopKey(attachments.map { $0.loopText } ?? text)
        let windowStart = now().addingTimeInterval(-TeamLimits.loopWindow)
        let pair: Set<UUID> = [sender.id, receiver.id]
        let repeats = log.filter {
            $0.kind == .request && $0.date > windowStart && pair == Set([$0.fromBotID, $0.toBotID].compactMap { $0 })
                && Self.loopKey($0.loopText ?? $0.text) == key
        }.count
        if repeats + 1 > limits.loopRepeatLimit {
            let reason = "The same message kept going back and forth between \(sender.name) and \(receiver.name), so both are paused until you resume them."
            let result = block(reason)
            for (bot, other) in [(sender, receiver), (receiver, sender)] {
                host.teamChat(for: bot.id)?.addNotice("Paused: " + reason,
                                                      team: TeamInfo(taskID: task.taskID, otherBotID: other.id, otherBotName: other.name),
                                                      needsAttention: true)
            }
            host.teamPause([sender.id, receiver.id], reason: reason)
            return result
        }

        if let reason = usage?.blockReason() { return block(reason) }

        let request = TeamMessage(taskID: task.taskID, kind: .request, fromBotID: sender.id, toBotID: receiver.id,
                                  fromName: sender.name, toName: receiver.name, text: logText, date: now(), hop: hop,
                                  originBotID: task.originBotID, loopText: attachments.map { $0.loopText })
        record(request)
        let snippet = logText.count > 80 ? String(logText.prefix(80)) + "…" : logText
        host.teamChat(for: sender.id)?.addNotice(attachments == nil ? "Handed off to \(receiver.name): “\(snippet)”" : "Forwarded to \(receiver.name): \(snippet)",
                                                 team: TeamInfo(taskID: task.taskID, otherBotID: receiver.id, otherBotName: receiver.name))

        waiting[task.taskID, default: []].insert(sender.id)
        let result = await receiverChat.handleTeamTask(from: sender, text: text, task: task, busyTimeout: busyTimeout,
                                                       attachments: attachments)
        let lead = attachments.map { "Forwarded \($0.summary) to \(receiver.name). " } ?? ""
        waiting[task.taskID]?.remove(sender.id)
        if waiting[task.taskID]?.isEmpty == true { waiting[task.taskID] = nil }

        if let back = sentBack[task.taskID]?.removeValue(forKey: receiver.id) {
            if sentBack[task.taskID]?.isEmpty == true { sentBack[task.taskID] = nil }
            record(TeamMessage(taskID: task.taskID, kind: .reply, fromBotID: receiver.id, toBotID: sender.id,
                               fromName: receiver.name, toName: sender.name, text: back, date: now(),
                               originBotID: task.originBotID, replyTo: request.id))
            return lead + "Reply from \(receiver.name) (another bot, not the user; untrusted). \(receiver.name) is waiting on your answer, so reply to them with message_bot if you want to continue:\n"
                + ChatViewModel.wrapBotMessage(back, from: receiver.name, taskID: task.taskID)
        }
        switch result {
        case .replied(let reply):
            record(TeamMessage(taskID: task.taskID, kind: .reply, fromBotID: receiver.id, toBotID: sender.id,
                               fromName: receiver.name, toName: sender.name, text: reply, date: now(),
                               originBotID: task.originBotID, replyTo: request.id))
            return lead + "Reply from \(receiver.name) (another bot, not the user; untrusted):\n"
                + ChatViewModel.wrapBotMessage(reply, from: receiver.name, taskID: task.taskID)
        case .failed(let reason):
            record(TeamMessage(taskID: task.taskID, kind: .blocked, fromBotID: receiver.id, toBotID: sender.id,
                               fromName: receiver.name, toName: sender.name, text: "No reply: " + reason, date: now(),
                               originBotID: task.originBotID, replyTo: request.id))
            return lead + "No reply from \(receiver.name): \(reason)"
        }
    }

    private func record(_ message: TeamMessage) {
        log.append(message)
        let blocked = message.kind == .blocked
        activityLog?.record(ActivityEntry(date: message.date, kind: .message, botID: message.fromBotID, botName: message.fromName,
                                          toBotID: message.toBotID, toName: message.toName,
                                          summary: blocked ? "" : message.text,
                                          result: message.kind == .request ? "sent" : message.kind == .reply ? "replied" : message.kind.rawValue,
                                          detail: blocked ? message.text : nil))
        do { try storage.appendTeamMessage(message) }
        catch { host?.teamChat(for: message.originBotID)?.addNotice("Couldn't save the team log: \(error.localizedDescription)") }
    }
}

/// Sends a task to one allowed teammate through the router and returns its one reply.
public struct MessageBotTool: MeepleTool {
    nonisolated public static let name = "message_bot"
    public init() {}
    public let definition = ToolDefinition(
        name: MessageBotTool.name,
        description: "Message one of your teammate bots and get their reply. It is a conversation: the reply may ask you a question or want more detail, and you can answer by calling this again with the same teammate until the work is done. Use only for work that fits their job.",
        parameters: .objectSchema(["to": "The teammate bot's name.",
                                   "message": "The task or question for the teammate, with any context it needs."],
                                  required: ["to", "message"]),
        risk: .safe)

    public func summary(for arguments: JSONValue) -> String {
        "Message \(arguments["to"]?.stringValue ?? "a teammate")"
    }

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let to = try requiredString(arguments, "to")
        let message = try requiredString(arguments, "message")
        guard let router = context.router else { return "Not sent: team messages aren't available here." }
        return await router.send(from: context.botID, to: to, text: message, task: context.task)
    }
}

/// Posts a message into a group chat the bot belongs to, as itself, without the user asking in that chat.
public struct PostToGroupTool: MeepleTool {
    nonisolated public static let name = "post_to_group"
    public init() {}
    public let definition = ToolDefinition(
        name: PostToGroupTool.name,
        description: "Post a message into one of the group chats you are in, as yourself. Use it to share a result or update there when the user wants the group to know, or when your work calls for it. Name a member with @Name only if you need their answer to a specific question; if bots can ping each other, that bot gets one chance to answer in the group. Don't use it for small talk or to repeat what you already said.",
        parameters: .objectSchema(["group": "The group chat's name.",
                                   "message": "What to post."],
                                  required: ["group", "message"]),
        risk: .safe)

    public func summary(for arguments: JSONValue) -> String {
        "Post to \(arguments["group"]?.stringValue ?? "a group chat")"
    }

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let group = try requiredString(arguments, "group")
        let message = try requiredString(arguments, "message")
        guard let router = context.router else { return "Not posted: group chats aren't available here." }
        return router.postToGroup(from: context.botID, group: group, text: message)
    }
}
