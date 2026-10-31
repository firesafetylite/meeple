import XCTest
@testable import MeepleCore

@MainActor
final class WorkspaceToolTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Coder", job: "")
    var context: ToolContext!

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
        context = ToolContext(botID: bot.id, memory: BotMemory(botID: bot.id, storage: storage), filesFolder: storage.filesFolder(bot.id))
        context.dataRoot = storage.root
        try Data("sk-secret".utf8).write(to: root.appendingPathComponent("secrets.json"))
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func run(_ tool: any MeepleTool, _ args: JSONValue) async throws -> String { try await tool.run(args, context: context) }

    func testWriteListReadWithFoldersAndAnyExtension() async throws {
        _ = try await run(WriteFileTool(), ["path": "app/src/main.py", "text": "print('hi')\n"])
        let top = try await run(ListFilesTool(), [:])
        let sub = try await run(ListFilesTool(), ["path": "app/src"])
        let body = try await run(ReadFileTool(), ["path": "app/src/main.py"])
        XCTAssertEqual(top, "app/")
        XCTAssertEqual(sub, "main.py")
        XCTAssertEqual(body, "print('hi')\n")
    }

    func testPathsCannotEscapeTheWorkspace() async throws {
        for bad in ["../x.txt", "/etc/passwd", "~/x", "a/../../x", "a/.."] {
            do { _ = try await run(WriteFileTool(), ["path": .string(bad), "text": "x"]); XCTFail("allowed \(bad)") } catch {}
        }
        // A link inside the workspace that points outside is refused too.
        try FileManager.default.createDirectory(at: context.filesFolder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: context.filesFolder.appendingPathComponent("out"), withDestinationURL: root)
        do { _ = try await run(ReadFileTool(), ["path": "out/secrets.json"]); XCTFail("followed link") } catch {}
        do { _ = try await run(WriteFileTool(), ["path": "out/new.txt", "text": "x"]); XCTFail("followed link") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("new.txt").path))
    }

    func testLargeFilesAreRefused() async throws {
        do { _ = try await run(WriteFileTool(), ["path": "big.txt", "text": .string(String(repeating: "x", count: 200_001))]); XCTFail() } catch {}
    }

    func testCommandRunsInTheWorkspaceAndSeesItsFiles() async throws {
        _ = try await run(WriteFileTool(), ["path": "hello.sh", "text": "echo hello from $(basename $(pwd))"])
        let out = try await run(RunCommandTool(), ["command": "sh hello.sh && ls"])
        XCTAssertTrue(out.hasPrefix("Exit 0."), out)
        XCTAssertTrue(out.contains("hello from files"), out)
        XCTAssertTrue(out.contains("hello.sh"), out)
    }

    func testFailingCommandReportsItsExitCode() async throws {
        let out = try await run(RunCommandTool(), ["command": "echo oops >&2; exit 3"])
        XCTAssertTrue(out.hasPrefix("Exit 3."), out)
        XCTAssertTrue(out.contains("oops"), out)
    }

    func testCommandCanWriteInsideButNotOutsideTheWorkspace() async throws {
        let outside = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("meeple-sandbox-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outside) }
        let inside = try await run(RunCommandTool(), ["command": "echo ok > made.txt && cat made.txt"])
        XCTAssertTrue(inside.contains("ok"), inside)
        let blocked = try await run(RunCommandTool(), ["command": .string("echo no > '\(outside.path)'")])
        XCTAssertFalse(blocked.hasPrefix("Exit 0."), blocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
    }

    func testCommandCannotReadMeepleDataOrKeys() async throws {
        let out = try await run(RunCommandTool(), ["command": .string("cat '\(root.path)/secrets.json'")])
        XCTAssertFalse(out.contains("sk-secret"), out)
        XCTAssertFalse(out.hasPrefix("Exit 0."), out)
        let own = try await run(RunCommandTool(), ["command": "pwd && ls -a"])
        XCTAssertTrue(own.hasPrefix("Exit 0."), own)
    }

    func testRunawayCommandIsStopped() async throws {
        let start = Date()
        let out = try await run(RunCommandTool(), ["command": "sleep 30", "timeout_seconds": .number(1)])
        XCTAssertTrue(out.hasPrefix("Stopped after 1 seconds."), out)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testLongOutputIsTrimmed() async throws {
        let out = try await run(RunCommandTool(), ["command": "yes abcdefghij | head -c 100000"])
        XCTAssertLessThan(out.count, Workspace.maxOutputCharacters + 200)
        XCTAssertTrue(out.contains("characters cut"))
    }

    func testWriteAndRunNeedApproval() {
        XCTAssertEqual(WriteFileTool().definition.risk, .risky)
        XCTAssertEqual(RunCommandTool().definition.risk, .risky)
        XCTAssertEqual(ReadFileTool().definition.risk, .safe)
        XCTAssertEqual(ListFilesTool().definition.risk, .safe)
    }
}

@MainActor
final class CommandSandboxSettingTests: XCTestCase {
    func testSandboxSettingDefaultsOnSurvivesOldFilesAndTurnsOff() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model":"m"}"#.utf8))
        XCTAssertTrue(old.commandSandbox)
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root); Workspace.sandboxEnabled = true }
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore())
        XCTAssertTrue(Workspace.sandboxEnabled)
        try app.setCommandSandbox(false)
        XCTAssertFalse(Workspace.sandboxEnabled)
        XCTAssertFalse(try MeepleStorage(root: root).loadSettings().commandSandbox)
        XCTAssertTrue(RunCommandTool().summary(for: ["command": "ls"]).contains("sandbox is OFF"))
    }

    func testWithTheSandboxOffACommandCanWriteOutsideTheWorkspace() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ws = root.appendingPathComponent("ws")
        let outside = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("meeple-nosandbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outside) }
        let r = await Workspace.run(command: "echo hi > '\(outside.path)'", workspace: ws, dataRoot: root, timeout: 10, sandboxed: false)
        XCTAssertEqual(r.exitCode, 0, r.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }
}

@MainActor
final class AlwaysAllowTests: XCTestCase {
    func testOldSettingsDefaultToAsking() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model":"m"}"#.utf8))
        XCTAssertTrue(s.alwaysAllow.isEmpty)
        XCTAssertFalse(s.alwaysAllowAll)
    }

    private func makeVM(_ rounds: [[StreamEvent]]) throws -> (ChatViewModel, URL, Bot) {
        let root = try makeTempRoot()
        let storage = try MeepleStorage(root: root)
        let bot = Bot(name: "Coder", job: "")
        try storage.saveBot(bot)
        let vm = ChatViewModel(bot: bot, storage: storage, provider: ScriptedProvider(rounds: rounds), model: "m")
        return (vm, root, bot)
    }

    func testAlwaysAllowedToolRunsWithoutACardToClick() async throws {
        let c = call("write_file", #"{"path":"a.txt","text":"hi"}"#)
        let (vm, root, bot) = try makeVM([[c]])
        defer { try? FileManager.default.removeItem(at: root) }
        vm.isAlwaysAllowed = { $0 == "write_file" }
        vm.send(text: "go")
        await vm.waitForReply()
        XCTAssertTrue(vm.pendingApprovalIDs.isEmpty)
        let card = vm.messages.first { $0.kind == .approval }
        XCTAssertEqual(card?.approval?.status, .approved)
        let file = MeepleStorage.filesFolderForTests(root: root, bot: bot.id).appendingPathComponent("a.txt")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "hi")
    }

    func testCardButtonRemembersTheToolAndOtherToolsStillAsk() async throws {
        let c = call("write_file", #"{"path":"a.txt","text":"hi"}"#)
        let (vm, root, _) = try makeVM([[c]])
        defer { try? FileManager.default.removeItem(at: root) }
        var remembered: [String] = []
        vm.onAlwaysAllow = { remembered.append($0) }
        vm.send(text: "go")
        _ = await waitUntil { !vm.pendingApprovalIDs.isEmpty }
        let id = try XCTUnwrap(vm.pendingApprovalIDs.first)
        vm.approveAlways(id)
        await vm.waitForReply()
        XCTAssertEqual(remembered, ["write_file"])
        XCTAssertFalse(vm.isAlwaysAllowed("run_command"))
    }

    func testSettingsStoreAndUndoAlwaysAllow() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore())
        try app.setAlwaysAllow(tool: "run_command", true)
        XCTAssertEqual(try MeepleStorage(root: root).loadSettings().alwaysAllow, ["run_command"])
        try app.setAlwaysAllow(tool: "run_command", false)
        XCTAssertTrue(app.settings.alwaysAllow.isEmpty)
        try app.setAlwaysAllowAll(true)
        XCTAssertTrue(try MeepleStorage(root: root).loadSettings().alwaysAllowAll)
    }
}
extension MeepleStorage {
    static func filesFolderForTests(root: URL, bot: UUID) -> URL {
        root.appendingPathComponent("bots/\(bot.uuidString)/files", isDirectory: true)
    }
}

final class ToolStepTests: XCTestCase {
    private func callMsg(_ id: String, _ name: String, _ args: String) -> ChatMessage {
        ChatMessage(role: .assistant, content: "", toolCalls: [ToolCall(id: id, name: name, arguments: args)])
    }
    private func approval(_ id: String, _ name: String, _ args: String, _ status: ApprovalStatus) -> ChatMessage {
        ChatMessage(role: .assistant, content: "", kind: .approval,
                    approval: ApprovalInfo(toolName: name, summary: "s", arguments: args, toolCallID: id, status: status))
    }
    private func result(_ id: String, _ name: String, _ text: String) -> ChatMessage {
        var m = ChatMessage(role: .tool, content: text)
        m.toolCallID = id; m.toolName = name
        return m
    }

    func testCallApprovalAndResultBecomeOneStep() {
        let steps = ToolStep.build(from: [
            callMsg("1", "run_command", #"{"command":"python3 hello.py"}"#),
            approval("1", "run_command", #"{"command":"python3 hello.py"}"#, .approved),
            result("1", "run_command", "Exit 0.\nhello"),
        ])
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps[0].line, "python3 hello.py  →  Exit 0")
        XCTAssertFalse(steps[0].isRunning)
        XCTAssertFalse(steps[0].failed)
    }

    func testRunningDeniedAndFailedSteps() {
        let running = ToolStep.build(from: [callMsg("1", "list_files", "{}")])
        XCTAssertTrue(running[0].isRunning)
        XCTAssertEqual(running[0].line, "List files …")
        let denied = ToolStep.build(from: [callMsg("2", "write_file", #"{"path":"a.py","text":"x"}"#),
                                           approval("2", "write_file", #"{"path":"a.py","text":"x"}"#, .denied),
                                           result("2", "write_file", "Not run: you said no")])
        XCTAssertTrue(denied[0].failed)
        XCTAssertEqual(denied[0].line, "Write a.py  →  denied")
    }

    func testGroupPostAndThinkingKeepFriendlyLines() {
        let steps = ToolStep.build(from: [
            callMsg("1", "post_to_group", "{}"),
            result("1", "post_to_group", #"Posted in "dictatorship" and asked Citizen 3 to answer there. Their replies stay in the group."#),
        ])
        XCTAssertEqual(steps[0].line, "Posted in dictatorship and asked Citizen 3 to reply there")
    }

    func testWhichMessagesAreSteps() {
        XCTAssertTrue(ToolStep.isStepMessage(callMsg("1", "run_command", "{}")))
        XCTAssertFalse(ToolStep.isStepMessage(callMsg("1", "message_bot", "{}")))
        XCTAssertFalse(ToolStep.isStepMessage(ChatMessage(role: .assistant, content: "hello")))
        XCTAssertTrue(ToolStep.isStepMessage(result("1", "read_file", "x")))
        XCTAssertFalse(ToolStep.isStepMessage(result("1", "message_bot", "x")))
    }
}

@MainActor
final class LoudFailureTests: XCTestCase {
    func testBadPathsAndMissingNotesReportErrors() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try MeepleStorage(root: root)
        let bot = Bot(name: "B", job: "")
        try storage.saveBot(bot)
        let ctx = ToolContext(botID: bot.id, memory: BotMemory(botID: bot.id, storage: storage), filesFolder: storage.filesFolder(bot.id))
        // Empty top level is fine; a wrong folder is an error.
        let top = try await ListFilesTool().run([:], context: ctx)
        XCTAssertTrue(top.hasPrefix("(empty)"))
        do { _ = try await ListFilesTool().run(["path": "nope/deeper"], context: ctx); XCTFail("expected error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("no folder")) }
        _ = try await WriteFileTool().run(["path": "a.txt", "text": "x"], context: ctx)
        do { _ = try await ListFilesTool().run(["path": "a.txt"], context: ctx); XCTFail("expected error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("is a file")) }
        // forget with no match is an error that lists the notes.
        _ = try await RememberTool().run(["text": "Likes tea"], context: ctx)
        let again = try await RememberTool().run(["text": "likes tea"], context: ctx)
        XCTAssertTrue(again.hasPrefix("Already in memory"))
        do { _ = try await ForgetTool().run(["note": "zzzz"], context: ctx); XCTFail("expected error") }
        catch {
            XCTAssertTrue(error.localizedDescription.contains("nothing was removed"))
            XCTAssertTrue(error.localizedDescription.contains("Likes tea"))
        }
    }
}

@MainActor
final class OutsideWorkspaceTests: XCTestCase {
    func testPathTraversalIsOffByDefaultAndOptInKeepsSecretsProtected() async throws {
        let root = try makeTempRoot()
        let elsewhere = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: elsewhere); Workspace.allowOutside = false }
        let storage = try MeepleStorage(root: root)
        let bot = Bot(name: "B", job: "")
        try storage.saveBot(bot)
        try Data("sk-secret".utf8).write(to: root.appendingPathComponent("secrets.json"))
        try Data("hello".utf8).write(to: elsewhere.appendingPathComponent("note.txt"))
        var ctx = ToolContext(botID: bot.id, memory: BotMemory(botID: bot.id, storage: storage), filesFolder: storage.filesFolder(bot.id))
        ctx.dataRoot = storage.root
        let target = elsewhere.appendingPathComponent("note.txt").path

        Workspace.allowOutside = false
        do { _ = try await ReadFileTool().run(["path": .string(target)], context: ctx); XCTFail("allowed") } catch {}
        do { _ = try await ReadFileTool().run(["path": "../../../secrets.json"], context: ctx); XCTFail("allowed") } catch {}

        Workspace.allowOutside = true
        let text = try await ReadFileTool().run(["path": .string(target)], context: ctx)
        XCTAssertEqual(text, "hello")
        _ = try await WriteFileTool().run(["path": .string(elsewhere.appendingPathComponent("made.txt").path), "text": "x"], context: ctx)
        XCTAssertTrue(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("made.txt").path))
        // Even then: Meeple's data folder stays protected.
        for p in ["../../../secrets.json", root.appendingPathComponent("secrets.json").path] {
            do { _ = try await ReadFileTool().run(["path": .string(p)], context: ctx); XCTFail("read secrets via \(p)") } catch {}
        }
        // The bot's own workspace still works, with plain relative paths.
        _ = try await WriteFileTool().run(["path": "own.txt", "text": "y"], context: ctx)
        let own = try await ReadFileTool().run(["path": "own.txt"], context: ctx)
        XCTAssertEqual(own, "y")
    }

    func testSettingStoredAndOldFilesDefaultOff() throws {
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model":"m"}"#.utf8)).allowOutsideWorkspace)
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root); Workspace.allowOutside = false }
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore())
        try app.setAllowOutsideWorkspace(true)
        XCTAssertTrue(Workspace.allowOutside)
        XCTAssertTrue(try MeepleStorage(root: root).loadSettings().allowOutsideWorkspace)
    }
}
