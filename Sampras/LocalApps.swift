import Foundation
import AppKit

/// One entry in `~/.config/sampras/apps.json`: an app that can be opened from
/// the Apps section of the menu. Sampras starts it first if nothing is
/// listening on the port in `url`.
struct LocalApp: Codable, Identifiable, Sendable {
    let name: String
    /// Address opened in the browser. Its port is the one Sampras watches.
    let url: String
    /// launchd job labels to kickstart when the app is down.
    var launchd: [String]?
    /// Working directory for `command`. `~` is expanded. Defaults to home.
    var dir: String?
    /// Shell command that starts the app, used when `launchd` is absent.
    var command: String?

    var id: String { name }
    var port: Int? { URL(string: url)?.port }
    var isLaunchdManaged: Bool { !(launchd ?? []).isEmpty }
    var hasCommand: Bool { !(command ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

    /// Why this entry cannot be used, or nil if it is valid.
    var configProblem: String? {
        if URL(string: url) == nil || port == nil { return "url needs an explicit port" }
        if !isLaunchdManaged && !hasCommand { return "needs \"launchd\" or \"command\"" }
        return nil
    }

    var logPath: String {
        let safe = name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        return "/tmp/sampras-\(String(safe)).log"
    }
}

private struct LocalAppsFile: Codable {
    let apps: [LocalApp]
}

@Observable
@MainActor
final class LocalAppStore {
    static let configURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".config/sampras/apps.json")

    /// How long to wait for a started app to begin listening.
    private static let startTimeout: TimeInterval = 45

    private(set) var apps: [LocalApp] = []
    /// Set when apps.json exists but cannot be read; shown in the menu.
    private(set) var configError: String?
    private(set) var running: Set<String> = []
    private(set) var starting: Set<String> = []

    /// Processes Sampras started from a `command`, keyed by app name.
    private var processes: [String: Process] = [:]
    private var timer: Timer?

    init() {
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            Task { @MainActor [weak self] in await self?.refresh() }
        }
    }

    // MARK: - Config and status

    func refresh() async {
        loadConfig()
        var up = Set<String>()
        for app in apps {
            if let port = app.port, await Self.isListening(port) { up.insert(app.name) }
        }
        running = up
    }

    private func loadConfig() {
        guard FileManager.default.fileExists(atPath: Self.configURL.path) else {
            apps = []
            configError = nil
            return
        }
        do {
            let data = try Data(contentsOf: Self.configURL)
            apps = try JSONDecoder().decode(LocalAppsFile.self, from: data).apps
            configError = nil
        } catch let error as DecodingError {
            apps = []
            configError = Self.describe(error)
        } catch {
            apps = []
            configError = error.localizedDescription
        }
    }

    private static func describe(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _):       return "missing \"\(key.stringValue)\""
        case .typeMismatch(_, let context),
             .valueNotFound(_, let context): return "wrong type at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
        case .dataCorrupted:                 return "not valid JSON"
        @unknown default:                    return "could not be read"
        }
    }

    /// Opens apps.json in the default editor, creating an empty one first.
    func editConfig() {
        let url = Self.configURL
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            do {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("{\n  \"apps\": []\n}\n".utf8).write(to: url)
            } catch {
                alert(title: "Could not create apps.json", text: error.localizedDescription, logPath: nil)
                return
            }
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Open

    /// Opens the app in the browser, starting it first if it is not running.
    func open(_ app: LocalApp) {
        guard let url = URL(string: app.url), let port = app.port else { return }
        guard !starting.contains(app.name) else { return }
        starting.insert(app.name)

        Task {
            defer { starting.remove(app.name) }

            if await Self.isListening(port) {
                NSWorkspace.shared.open(url)
                return
            }
            if let problem = await start(app) {
                failed(app, problem)
                return
            }

            let deadline = Date().addingTimeInterval(Self.startTimeout)
            while Date() < deadline {
                if await Self.isListening(port) {
                    running.insert(app.name)
                    NSWorkspace.shared.open(url)
                    return
                }
                if let proc = processes[app.name], !proc.isRunning {
                    processes.removeValue(forKey: app.name)
                    failed(app, "The start command exited with code \(proc.terminationStatus) before anything was listening on :\(port).")
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            failed(app, "Nothing was listening on :\(port) after \(Int(Self.startTimeout)) seconds.")
        }
    }

    /// Starts the app. Returns a description of the problem, or nil if the
    /// start was issued successfully.
    private func start(_ app: LocalApp) async -> String? {
        if let labels = app.launchd, !labels.isEmpty {
            for label in labels {
                let result = await Self.run("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(label)"])
                if result.status != 0 {
                    return "launchctl kickstart of \(label) failed (exit \(result.status)).\n\(result.output)"
                }
            }
            return nil
        }

        guard let command = app.command, app.hasCommand else {
            return "apps.json gives neither \"launchd\" nor \"command\" for this app."
        }
        let dir = ((app.dir ?? "~") as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else {
            return "Folder not found: \(dir)"
        }
        guard FileManager.default.createFile(atPath: app.logPath, contents: nil),
              let log = FileHandle(forWritingAtPath: app.logPath) else {
            return "Could not create log file \(app.logPath)"
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = URL(fileURLWithPath: dir)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        // A GUI app's PATH has no nvm or Homebrew entries; add the node bin dir
        // so `npm run dev` style commands work.
        var env = ProcessInfo.processInfo.environment
        if let nodeBin = ProcessManager.nodeBinDir {
            env["PATH"] = nodeBin + ":" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        }
        process.environment = env

        do {
            try process.run()
        } catch {
            return "Could not run the start command: \(error.localizedDescription)"
        }
        processes[app.name] = process
        return nil
    }

    // MARK: - Stop

    /// Stops an app Sampras can start from a `command`. launchd-managed apps
    /// are not stopped here: KeepAlive would bring them straight back.
    func stop(_ app: LocalApp) {
        guard let port = app.port, !app.isLaunchdManaged else { return }
        processes.removeValue(forKey: app.name)?.terminate()
        Task {
            _ = await Self.run("/bin/bash", ["-c", "/usr/sbin/lsof -ti tcp:\(port) -sTCP:LISTEN | xargs kill 2>/dev/null; true"])
            try? await Task.sleep(for: .milliseconds(500))
            await refresh()
        }
    }

    // MARK: - Helpers

    private func failed(_ app: LocalApp, _ problem: String) {
        let hasLog = !app.isLaunchdManaged && FileManager.default.fileExists(atPath: app.logPath)
        var text = problem
        if hasLog {
            text += "\n\nLast log lines:\n" + Self.logTail(app.logPath, lines: 15)
        }
        alert(title: "Could not open \(app.name)", text: text, logPath: hasLog ? app.logPath : nil)
    }

    private func alert(title: String, text: String, logPath: String?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        if logPath != nil { alert.addButton(withTitle: "Open Log") }
        alert.addButton(withTitle: "Dismiss")
        NSApplication.shared.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn, let logPath {
            NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
        }
    }

    private static func logTail(_ path: String, lines: Int) -> String {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { return "(no log)" }
        let tail = contents.split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(lines).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return tail.isEmpty ? "(empty log)" : tail
    }

    nonisolated static func isListening(_ port: Int) async -> Bool {
        await run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"]).status == 0
    }

    nonisolated static func run(_ executable: String, _ arguments: [String]) async -> (status: Int32, output: String) {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            guard (try? process.run()) != nil else { return (-1, "could not run \(executable)") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        }.value
    }
}
