import AppKit
import Foundation
import Observation

/// Runs `librespot` as a headless Spotify Connect device ("TinyTune")
/// so audio plays on this Mac without the Spotify desktop app.
///
/// Sign-in: librespot must use its own OAuth flow (`--enable-oauth`). Spotify
/// rejects Connect sessions created from a third-party app token
/// (`INVALID_CREDENTIALS`), so the app's Web API token is never passed here.
/// After the first sign-in librespot reuses the credentials it caches.
@MainActor
@Observable
final class LibrespotManager {
    enum Status: Equatable {
        case notInstalled
        case stopped
        case starting
        case running
        case waitingForLogin
        case failed(String)

        var label: String {
            switch self {
            case .notInstalled: "librespot não instalado"
            case .stopped: "Parado"
            case .starting: "Iniciando…"
            case .running: "Pronto"
            case .waitingForLogin: "Autorize o player no navegador"
            case .failed(let message): "Erro: \(message)"
            }
        }
    }

    static let deviceName = "TinyTune"

    /// A player event forwarded by Resources/tinytune-event (librespot --onevent).
    struct Event {
        let name: String
        let trackID: String?
        let positionMs: Int?
        /// 0...65535
        let volume: Int?
    }

    /// Called on the main actor for every player event.
    @ObservationIgnored var onEvent: ((Event) -> Void)?
    /// Bundled copy first (TinyTune.app/Contents/MacOS/librespot), then Homebrew.
    static var candidatePaths: [String] {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/librespot").path
        return [bundled, "/opt/homebrew/bin/librespot", "/usr/local/bin/librespot"]
    }

    private(set) var status: Status = .stopped
    private(set) var logLines: [String] = []
    /// Sign-in page printed by librespot while waiting for authorization.
    private(set) var loginURL: URL?

    @ObservationIgnored private var process: Process?
    /// librespot's stdin: line commands added by patches/librespot-0.8.0-remove-from-queue.patch.
    @ObservationIgnored private var commandInput: FileHandle?
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var restartAfterExit = false
    @ObservationIgnored private var credentialsRejected = false

    var binaryPath: String? {
        Self.candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var isRunning: Bool { process?.isRunning == true }

    var hasCachedCredentials: Bool {
        FileManager.default.fileExists(atPath: credentialsFile.path)
    }

    // MARK: - Paths

    private var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TinyTune", isDirectory: true)
    }

    private var systemCacheDir: URL { supportDir.appendingPathComponent("librespot", isDirectory: true) }
    private var credentialsFile: URL { systemCacheDir.appendingPathComponent("credentials.json") }
    private var pidFile: URL { supportDir.appendingPathComponent("librespot.pid") }

    /// ~/Library/Logs/TinyTune/librespot.log (recreated on every start).
    var logFile: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/TinyTune/librespot.log")
    }

    @ObservationIgnored private var logHandle: FileHandle?
    @ObservationIgnored private var eventSource: DispatchSourceFileSystemObject?
    @ObservationIgnored private var eventReadOffset: UInt64 = 0
    @ObservationIgnored private var eventBuffer = ""

    private var eventFile: URL { supportDir.appendingPathComponent("events.tsv") }

    /// Bundled helper (absent with `swift run`; the app then relies on polling only).
    private var eventScript: String? {
        guard let path = Bundle.main.path(forResource: "tinytune-event", ofType: nil),
              !path.contains(" ") // librespot splits --onevent on whitespace
        else { return nil }
        return path
    }

    /// True when player events reach the app, so polling can be relaxed.
    var deliversEvents: Bool { eventSource != nil && isRunning }

    private var audioCacheDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TinyTune/audio", isDirectory: true)
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        guard let binary = binaryPath else {
            status = .notInstalled
            return
        }

        killOrphan()
        prepareDirectories()
        openLogFile()

        let needsLogin = !hasCachedCredentials
        var args = [
            "--name", Self.deviceName,
            "--device-type", "computer",
            "--bitrate", "320",
            "--disable-discovery",
            "--system-cache", systemCacheDir.path,
            "--cache", audioCacheDir.path,
            "--cache-size-limit", "300M",
            // Always full volume inside librespot: loudness follows the Mac's
            // own output volume (see SystemVolume), like any other Mac app.
            "--volume-ctrl", "fixed",
            "--initial-volume", "100",
        ]
        if needsLogin {
            args.append("--enable-oauth")
        }
        let script = eventScript
        if let script {
            args += ["--onevent", script]
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = args
        // Extra detail for Spotify Connect commands (what the phone sends) in the log file.
        var env = ProcessInfo.processInfo.environment
        env["RUST_LOG"] = "info,librespot_connect=debug"
        if script != nil {
            env["TINYTUNE_EVENT_FILE"] = eventFile.path
            startWatchingEvents()
        }
        process.environment = env

        let input = Pipe()
        process.standardInput = input
        commandInput = input.fileHandleForWriting

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil // EOF
                return
            }
            guard let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.ingest(text) }
        }
        process.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor in self?.didTerminate(code: code) }
        }

        do {
            try process.run()
        } catch {
            status = .failed(error.localizedDescription)
            return
        }

        self.process = process
        stopping = false
        credentialsRejected = false
        loginURL = nil
        status = needsLogin ? .waitingForLogin : .starting
        try? String(process.processIdentifier).write(to: pidFile, atomically: true, encoding: .utf8)
    }

    /// Removes the `occurrence`-th upcoming entry with `uri` from the queue.
    /// Only works while this Mac is the active Spotify device.
    @discardableResult
    func removeFromQueue(uri: String, occurrence: Int) -> Bool {
        send("remove_queue\t\(uri)\t\(occurrence)")
    }

    /// Adds `uri` to the front of the queue ("tocar em seguida").
    /// Only works while this Mac is the active Spotify device.
    @discardableResult
    func queueNext(uri: String) -> Bool {
        send("queue_next\t\(uri)")
    }

    private func send(_ command: String) -> Bool {
        guard isRunning, let commandInput else { return false }
        do {
            try commandInput.write(contentsOf: Data((command + "\n").utf8))
            return true
        } catch {
            return false
        }
    }

    func stop() {
        restartAfterExit = false
        guard let process, process.isRunning else { return }
        stopping = true
        process.terminate()
    }

    func restart() {
        guard let process, process.isRunning else {
            start()
            return
        }
        stopping = true
        restartAfterExit = true
        process.terminate()
    }

    /// Removes librespot's cached Spotify credentials (forces a new sign-in).
    func forgetCredentials() {
        stop()
        try? FileManager.default.removeItem(at: credentialsFile)
    }

    func openLoginPage() {
        if let loginURL { NSWorkspace.shared.open(loginURL) }
    }

    /// Called when the Spotify Web API lists our device.
    func markRunning() {
        if isRunning, status != .running { status = .running }
    }

    // MARK: - Private

    private func prepareDirectories() {
        let fm = FileManager.default
        for dir in [supportDir, systemCacheDir, audioCacheDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // Credentials live here: keep them private to this user.
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: systemCacheDir.path)
    }

    private func startWatchingEvents() {
        eventSource?.cancel()
        FileManager.default.createFile(atPath: eventFile.path, contents: nil) // truncate
        eventReadOffset = 0
        eventBuffer = ""

        let fd = open(eventFile.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readEvents() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        eventSource = source
    }

    private func readEvents() {
        guard let handle = try? FileHandle(forReadingFrom: eventFile) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: eventReadOffset)
        let data = handle.readDataToEndOfFile()
        eventReadOffset += UInt64(data.count)
        eventBuffer += String(decoding: data, as: UTF8.self)

        while let newline = eventBuffer.firstIndex(of: "\n") {
            let line = String(eventBuffer[..<newline])
            eventBuffer.removeSubrange(...newline)
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard let name = fields.first, !name.isEmpty else { continue }
            func field(_ i: Int) -> String? { fields.count > i && !fields[i].isEmpty ? fields[i] : nil }
            onEvent?(Event(
                name: name,
                trackID: field(1),
                positionMs: field(2).flatMap { Int($0) },
                volume: field(3).flatMap { Int($0) }
            ))
        }
    }

    private func openLogFile() {
        try? logHandle?.close()
        let fm = FileManager.default
        try? fm.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: logFile.path, contents: nil)
        logHandle = try? FileHandle(forWritingTo: logFile)
    }

    private func ingest(_ text: String) {
        logHandle?.write(Data(text.utf8))
        for line in text.split(whereSeparator: \.isNewline) {
            let line = String(line)
            logLines.append(line)

            if line.contains("Authenticated as") {
                loginURL = nil
                status = .starting
            }
            if line.contains("INVALID_CREDENTIALS") {
                credentialsRejected = true
            }
            if loginURL == nil,
               let range = line.range(of: #"https://accounts\.spotify\.com/authorize\S+"#, options: .regularExpression),
               let url = URL(string: String(line[range])) {
                loginURL = url
                NSWorkspace.shared.open(url)
            }
        }
        if logLines.count > 80 {
            logLines.removeFirst(logLines.count - 80)
        }
    }

    private func didTerminate(code: Int32) {
        process = nil
        try? commandInput?.close()
        commandInput = nil
        eventSource?.cancel()
        eventSource = nil
        loginURL = nil
        try? FileManager.default.removeItem(at: pidFile)

        if restartAfterExit {
            restartAfterExit = false
            stopping = false
            start()
            return
        }
        if stopping {
            stopping = false
            status = .stopped
            return
        }
        if credentialsRejected {
            // Stale or unusable credentials: drop them so the next start signs in again.
            try? FileManager.default.removeItem(at: credentialsFile)
            status = .failed("credenciais recusadas pelo Spotify. Use “Entrar de novo”.")
            return
        }
        let lastError = logLines.last { $0.contains("ERROR") }
        status = .failed(lastError.map(Self.trimLogPrefix) ?? "librespot encerrou (código \(code))")
    }

    /// Kills a librespot left behind by a previous crash of this app.
    private func killOrphan() {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              kill(pid, 0) == 0
        else { return }

        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-p", String(pid), "-o", "comm="]
        let out = Pipe()
        ps.standardOutput = out
        try? ps.run()
        ps.waitUntilExit()
        let command = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if command.contains("librespot") {
            kill(pid, SIGTERM)
        }
        try? FileManager.default.removeItem(at: pidFile)
    }

    private static func trimLogPrefix(_ line: String) -> String {
        // "[2026-12-03T00:00:00Z ERROR librespot] message" -> "message"
        if let end = line.firstIndex(of: "]") {
            return line[line.index(after: end)...].trimmingCharacters(in: .whitespaces)
        }
        return line
    }
}
