import Foundation

/// Each bot has a workspace folder (its `files` folder). These tools let it do real work there:
/// list, read and write files of any kind, and run shell commands. Reading and listing are safe;
/// writing and running need the user's approval every time.
///
/// Commands run inside a macOS sandbox profile: they can read most of the Mac, but they can only
/// write inside the workspace (and temp folders), and they cannot read Meeple's own data (other
/// bots' chats, memory and the API keys file) or common secret folders such as ~/.ssh.
public enum Workspace {
    /// Whether commands run inside the sandbox. Set from the app setting; on unless the user turns it off.
    @MainActor public static var sandboxEnabled = true
    /// Whether file tools may use paths outside the workspace ("..", absolute paths, ~). Off unless the user turns it on.
    @MainActor public static var allowOutside = false
    public static let maxFileBytes = 200_000
    public static let maxReadBytes = 100_000
    public static let maxOutputCharacters = 12_000
    public static let defaultTimeout = 60
    public static let maxTimeout = 600

    /// A relative path inside the workspace. Rejects absolute paths, `..`, `~`, and links that lead outside.
    public static func resolve(_ raw: String, in folder: URL, allowOutside: Bool = false, dataRoot: URL? = nil) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." { return folder.standardizedFileURL }
        if allowOutside {
            // Any path, but never Meeple's own data (other bots' chats, keys) or common secret folders.
            guard !trimmed.contains("\0") else { throw ToolError.invalid("Bad path.") }
            let expanded = (trimmed as NSString).expandingTildeInPath
            let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded)
                                              : URL(fileURLWithPath: expanded, relativeTo: folder).absoluteURL
            let real = realPath(url.standardizedFileURL)
            let own = realPath(folder)
            let inOwn = real == own || real.hasPrefix(own + "/")
            if !inOwn, let blocked = protectedFolders(dataRoot: dataRoot, home: URL(fileURLWithPath: NSHomeDirectory()))
                .first(where: { real == $0 || real.hasPrefix($0 + "/") }) {
                _ = blocked
                throw ToolError.invalid("That location is protected (Meeple's data or a secrets folder), so bots can't use it.")
            }
            return url.standardizedFileURL
        }
        guard !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~"), !trimmed.contains("\0") else {
            throw ToolError.invalid("Use a path inside the workspace, like \"src/main.py\".")
        }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.contains("..") else { throw ToolError.invalid("Paths can't contain \"..\".") }
        let base = folder.resolvingSymlinksInPath().standardizedFileURL
        var url = base
        for part in parts where part != "." { url.appendPathComponent(part) }
        // Resolve links in whatever part already exists, then make sure it is still inside.
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path) && probe.path != base.path {
            probe.deleteLastPathComponent()
        }
        let real = probe.resolvingSymlinksInPath().standardizedFileURL.path
        guard real == base.path || real.hasPrefix(base.path + "/") else {
            throw ToolError.invalid("That path leads outside the workspace.")
        }
        return url
    }

    public static func clip(_ text: String, limit: Int = maxOutputCharacters) -> String {
        guard text.count > limit else { return text }
        let half = limit / 2
        return String(text.prefix(half)) + "\n… (\(text.count - limit) characters cut) …\n" + String(text.suffix(half))
    }

    /// The true path with every link followed. (Foundation's own version drops the /private prefix, which the sandbox needs.)
    static func realPath(_ url: URL) -> String {
        var buffer = [Int8](repeating: 0, count: Int(PATH_MAX))
        if realpath(url.path, &buffer) != nil { return String(cString: buffer) }
        return url.standardizedFileURL.path
    }

    static func quoted(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Folders no bot should read, even when it may leave its workspace.
    static func protectedFolders(dataRoot: URL?, home: URL) -> [String] {
        var secret = ["\(home.path)/.ssh", "\(home.path)/.aws", "\(home.path)/.gnupg", "\(home.path)/.config/gh",
                      "\(home.path)/.netrc", "\(home.path)/Library/Keychains", "\(home.path)/Library/Cookies",
                      "\(home.path)/Library/Safari", "\(home.path)/Library/Mail", "\(home.path)/Library/Messages"]
        if let dataRoot { secret.append(realPath(dataRoot)) }
        return secret
    }

    /// The sandbox profile for one command.
    public static func sandboxProfile(workspace: URL, dataRoot: URL?, home: URL) -> String {
        let ws = realPath(workspace)
        var p = "(version 1)\n(allow default)\n(deny file-write*)\n"
        p += "(allow file-write* (subpath \(quoted(ws))) (subpath \"/private/tmp\") (subpath \"/private/var/folders\") (literal \"/dev/null\") (literal \"/dev/dtracehelper\") (regex #\"^/dev/tty\"))\n"
        let secret = protectedFolders(dataRoot: dataRoot, home: home)
        for s in secret { p += "(deny file-read* (subpath \(quoted(s))))\n" }
        p += "(allow file-read* (subpath \(quoted(ws))))\n"
        return p
    }

    public struct CommandResult: Equatable {
        public var output: String
        public var exitCode: Int32
        public var timedOut: Bool
    }

    /// The commands running right now, by token, so a cancelled task can stop its process.
    /// A command runs on a background queue and blocks in waitUntilExit(), which never hears about
    /// Swift task cancellation on its own - this is what lets Stop actually stop it.
    private static let runningLock = NSLock()
    private static var running: [UUID: Process] = [:]

    private static func register(_ token: UUID, _ proc: Process) {
        runningLock.lock(); running[token] = proc; runningLock.unlock()
    }
    private static func unregister(_ token: UUID) {
        runningLock.lock(); running[token] = nil; runningLock.unlock()
    }
    /// Ends the command for `token`, politely first.
    private static func stopCommand(_ token: UUID) {
        runningLock.lock(); let proc = running[token]; runningLock.unlock()
        guard let proc, proc.isRunning else { return }
        proc.terminate()
        let pid = proc.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if proc.isRunning { kill(pid, SIGKILL) }
        }
    }

    /// Runs `command` with zsh in the workspace, inside the sandbox, with a time limit.
    public static func run(command: String, workspace: URL, dataRoot: URL?, timeout: Int, sandboxed: Bool = true) async -> CommandResult {
        let fm = FileManager.default
        try? fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let home = workspace.resolvingSymlinksInPath().appendingPathComponent(".home", isDirectory: true)
        try? fm.createDirectory(at: home, withIntermediateDirectories: true)
        let realHome = URL(fileURLWithPath: NSHomeDirectory())
        let profile = sandboxProfile(workspace: workspace, dataRoot: dataRoot, home: realHome)
        let cwd = workspace.resolvingSymlinksInPath()
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let proc = Process()
                if sandboxed {
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
                    proc.arguments = ["-p", profile, "/bin/zsh", "-c", command]
                } else {
                    proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
                    proc.arguments = ["-c", command]
                }
                proc.currentDirectoryURL = cwd
                var env = ProcessInfo.processInfo.environment
                if sandboxed { env["HOME"] = home.path }
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                env["TMPDIR"] = NSTemporaryDirectory()
                for key in env.keys where key.hasSuffix("_API_KEY") || key.hasSuffix("_TOKEN") || key.hasSuffix("_SECRET") { env[key] = nil }
                proc.environment = env
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                proc.standardInput = FileHandle.nullDevice
                var data = Data()
                let lock = NSLock()
                pipe.fileHandleForReading.readabilityHandler = { h in
                    let chunk = h.availableData
                    lock.lock(); defer { lock.unlock() }
                    if data.count < 400_000 { data.append(chunk) }
                }
                var timedOut = false
                do { try proc.run() } catch {
                    cont.resume(returning: CommandResult(output: "Could not start: \(error.localizedDescription)", exitCode: -1, timedOut: false))
                    return
                }
                register(token, proc)
                let killer = DispatchWorkItem {
                    timedOut = true
                    proc.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if proc.isRunning { kill(proc.processIdentifier, SIGKILL) } }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout), execute: killer)
                proc.waitUntilExit()
                unregister(token)
                killer.cancel()
                pipe.fileHandleForReading.readabilityHandler = nil
                let rest = pipe.fileHandleForReading.readDataToEndOfFile()
                lock.lock(); data.append(rest); let all = data; lock.unlock()
                cont.resume(returning: CommandResult(output: String(decoding: all, as: UTF8.self),
                                                     exitCode: proc.terminationStatus, timedOut: timedOut))
            }
            }
        } onCancel: {
            stopCommand(token)   /* Stop: end the command now, do not wait for it */
        }
    }
}

public struct ListFilesTool: MeepleTool {
    public init() {}
    public let definition = ToolDefinition(
        name: "list_files",
        description: "List the files and folders in your workspace (your own Meeple folder, where you do real work). Optionally give a sub-folder.",
        parameters: .objectSchema(["path": "Sub-folder to list, relative to the workspace. Leave empty for the top."], required: []),
        risk: .safe)

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let raw = arguments["path"]?.stringValue ?? ""
        let dir = try Workspace.resolve(raw, in: context.filesFolder, allowOutside: Workspace.allowOutside, dataRoot: context.dataRoot)
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        let exists = fm.fileExists(atPath: dir.path, isDirectory: &isFolder)
        let atTop = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || raw == "."
        if exists && !isFolder.boolValue { throw ToolError.invalid("\"\(raw)\" is a file, not a folder. Use read_file to read it.") }
        if !exists && !atTop { throw ToolError.invalid("There is no folder \"\(raw)\" in your workspace. Use list_files with no path to see the top level.") }
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else {
            return "(empty) Your workspace has no files yet."
        }
        let shown = names.filter { !$0.hasPrefix(".home") }.sorted().prefix(200).map { name -> String in
            var isDir: ObjCBool = false
            fm.fileExists(atPath: dir.appendingPathComponent(name).path, isDirectory: &isDir)
            return isDir.boolValue ? name + "/" : name
        }
        return shown.isEmpty ? "(empty)" : shown.joined(separator: "\n")
    }
}

public struct ReadFileTool: MeepleTool {
    public init() {}
    public let definition = ToolDefinition(
        name: "read_file",
        description: "Read a text file from your workspace.",
        parameters: .objectSchema(["path": "File path relative to the workspace, like \"src/main.py\"."], required: ["path"]),
        risk: .safe)

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let file = try Workspace.resolve(try requiredString(arguments, "path"), in: context.filesFolder, allowOutside: Workspace.allowOutside, dataRoot: context.dataRoot)
        guard let data = FileManager.default.contents(atPath: file.path) else {
            throw ToolError.invalid("No such file. Use list_files to see what is there.")
        }
        guard let text = String(data: data.prefix(Workspace.maxReadBytes), encoding: .utf8) else {
            throw ToolError.invalid("That isn't a text file.")
        }
        return data.count > Workspace.maxReadBytes ? text + "\n… (file continues; \(data.count) bytes in all)" : text
    }
}

public struct WriteFileTool: MeepleTool {
    public init() {}
    public let definition = ToolDefinition(
        name: "write_file",
        description: "Create or overwrite a file in your workspace (or elsewhere, if the user allowed it). Any file type and sub-folders are fine (code, scripts, configs, notes). Needs the user's approval.",
        parameters: .objectSchema(["path": "File path relative to the workspace, like \"app/main.py\". Folders are created for you.",
                                   "text": "The full file contents."], required: ["path", "text"]),
        risk: .risky)

    public func summary(for arguments: JSONValue) -> String {
        let path = arguments["path"]?.stringValue ?? "?"
        let text = arguments["text"]?.stringValue ?? ""
        let preview = text.count > 300 ? String(text.prefix(300)) + "…" : text
        return "Write “\(path)” (\(text.count) characters) in this bot's workspace:\n\(preview)"
    }

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let text = arguments["text"]?.stringValue ?? ""
        guard text.utf8.count <= Workspace.maxFileBytes else {
            throw ToolError.invalid("File is too large (max \(Workspace.maxFileBytes / 1000) KB). Split it into smaller files.")
        }
        let raw = try requiredString(arguments, "path")
        let file = try Workspace.resolve(raw, in: context.filesFolder, allowOutside: Workspace.allowOutside, dataRoot: context.dataRoot)
        guard file.standardizedFileURL.path != context.filesFolder.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw ToolError.invalid("Give a file name, not a folder.")
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir), isDir.boolValue {
            throw ToolError.invalid("That path is a folder.")
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
        return "Saved \(raw) (\(text.count) characters)."
    }
}

public struct RunCommandTool: MeepleTool {
    public init() {}
    public let definition = ToolDefinition(
        name: "run_command",
        description: "Run a shell command (zsh) in your workspace and get its output, so you can run code, tests, git, python, node, swift and so on. The command starts in your workspace; unless the user turned the sandbox off, it can only write there (and in temp folders). Network works, but for web pages and searches use web_search and web_fetch instead of curl or scraping search engines. It stops after the time limit (default 60 seconds, max 600). Needs the user's approval each time.",
        parameters: .objectSchema(["command": "The shell command to run.",
                                   "timeout_seconds": "Optional time limit in seconds."], required: ["command"]),
        risk: .risky)

    public func summary(for arguments: JSONValue) -> String {
        (Workspace.sandboxEnabled
            ? "Run this command in the bot's workspace (it can only change files there):\n"
            : "Run this command starting in the bot's workspace. The sandbox is OFF, so it can change anything you can:\n") + (arguments["command"]?.stringValue ?? "?")
    }

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let command = try requiredString(arguments, "command")
        var timeout = Workspace.defaultTimeout
        switch arguments["timeout_seconds"] {
        case .number(let n)?: timeout = Int(n)
        case .string(let t)?: timeout = Int(t.trimmingCharacters(in: .whitespaces)) ?? timeout
        default: break
        }
        timeout = min(max(timeout, 1), Workspace.maxTimeout)
        let result = await Workspace.run(command: command, workspace: context.filesFolder, dataRoot: context.dataRoot, timeout: timeout, sandboxed: Workspace.sandboxEnabled)
        var out = Workspace.clip(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        if result.timedOut {
            if out.isEmpty { out = "(It printed nothing before it was stopped.)" }
            return "Stopped after \(timeout) seconds. The command hit its time limit and was killed. Try a larger timeout_seconds or a smaller job.\n" + out
        }
        if result.exitCode == 0 {
            return "Exit 0.\n" + (out.isEmpty ? "(The command finished successfully but printed no output.)" : out)
        }
        return "Exit \(result.exitCode). The command failed (non-zero exit code). "
            + (out.isEmpty ? "It printed no error message." : "Its output, including any error messages:\n" + out)
    }
}
