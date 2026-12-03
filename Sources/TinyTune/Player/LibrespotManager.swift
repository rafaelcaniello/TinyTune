import AppKit
import Foundation
import Observation

/// Runs `librespot` as a headless Spotify Connect device ("TinyTune")
/// so audio plays on this Mac without the Spotify desktop app.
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
            case .waitingForLogin: "Aguardando login do player…"
            case .failed(let message): "Erro: \(message)"
            }
        }
    }

    static let deviceName = "TinyTune"
    static let candidatePaths = ["/opt/homebrew/bin/librespot", "/usr/local/bin/librespot"]

    private(set) var status: Status = .stopped
    private(set) var logLines: [String] = []

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var interactiveURLOpened = false

    var binaryPath: String? {
        Self.candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var isRunning: Bool { process?.isRunning == true }

    var hasCachedCredentials: Bool {
        FileManager.default.fileExists(atPath: systemCacheDir.appendingPathComponent("credentials.json").path)
    }

    // MARK: - Paths

    private var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TinyTune", isDirectory: true)
    }

    private var systemCacheDir: URL { supportDir.appendingPathComponent("librespot", isDirectory: true) }
    private var pidFile: URL { supportDir.appendingPathComponent("librespot.pid") }

    private var audioCacheDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TinyTune/audio", isDirectory: true)
    }

    // MARK: - Lifecycle

    /// Starts the player. On first run it signs in with the app's access token
    /// (needs the `streaming` scope); afterwards librespot reuses its cached credentials.
    /// `interactive` uses librespot's own browser sign-in as a fallback.
    func start(accessToken: String?, interactive: Bool = false) {
        guard !isRunning else { return }
        guard let binary = binaryPath else {
            status = .notInstalled
            return
        }

        killOrphan()
        prepareDirectories()

        var args = [
            "--name", Self.deviceName,
            "--device-type", "computer",
            "--bitrate", "320",
            "--disable-discovery",
            "--system-cache", systemCacheDir.path,
            "--cache", audioCacheDir.path,
            "--cache-size-limit", "300M",
            "--initial-volume", "60",
        ]
        if interactive {
            args.append("--enable-oauth")
        } else if !hasCachedCredentials {
            guard let accessToken else {
                status = .waitingForLogin
                return
            }
            args += ["--access-token", accessToken]
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = args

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
            pipe.fileHandleForReading.readabilityHandler = nil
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
        interactiveURLOpened = !interactive
        status = interactive ? .waitingForLogin : .starting
        try? String(process.processIdentifier).write(to: pidFile, atomically: true, encoding: .utf8)
    }

    func stop() {
        guard let process, process.isRunning else { return }
        stopping = true
        process.terminate()
    }

    func restart(accessToken: String?, interactive: Bool = false) {
        guard let process, process.isRunning else {
            start(accessToken: accessToken, interactive: interactive)
            return
        }
        stopping = true
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                self?.process = nil
                self?.start(accessToken: accessToken, interactive: interactive)
            }
        }
        process.terminate()
    }

    /// Removes librespot's cached Spotify credentials (forces a new sign-in).
    func forgetCredentials() {
        stop()
        try? FileManager.default.removeItem(at: systemCacheDir.appendingPathComponent("credentials.json"))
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

    private func ingest(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let line = String(line)
            logLines.append(line)

            if line.contains("Authenticated as") {
                status = .running
            }
            if !interactiveURLOpened,
               let range = line.range(of: #"https://accounts\.spotify\.com/\S+"#, options: .regularExpression),
               let url = URL(string: String(line[range])) {
                interactiveURLOpened = true
                NSWorkspace.shared.open(url)
            }
        }
        if logLines.count > 80 {
            logLines.removeFirst(logLines.count - 80)
        }
    }

    private func didTerminate(code: Int32) {
        process = nil
        try? FileManager.default.removeItem(at: pidFile)
        if stopping {
            stopping = false
            status = .stopped
            return
        }
        let lastError = logLines.last { $0.contains("ERROR") || $0.lowercased().contains("error") }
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
