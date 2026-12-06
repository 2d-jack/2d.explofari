import AppKit
import Foundation
import Observation

/// Installs and runs a private SearXNG instance (open-source metasearch) on this Mac.
/// Install = download SearXNG source → create a Python venv with `uv` (downloaded if
/// missing) → install requirements → write settings.yml → run on 127.0.0.1.
@Observable @MainActor
final class SearXNG {
    static let shared = SearXNG()

    enum Status: Equatable {
        case notInstalled
        case installing(String)
        case stopped
        case starting
        case running
        case failed(String)
    }

    var status: Status = .notInstalled
    var progress: Double = 0
    var port: Int { didSet { UserDefaults.standard.set(port, forKey: "sx.port") } }
    var safeSearch: Int { didSet { UserDefaults.standard.set(safeSearch, forKey: "sx.safe") } }
    var autocomplete: String { didSet { UserDefaults.standard.set(autocomplete, forKey: "sx.autocomplete") } }
    var language: String { didSet { UserDefaults.standard.set(language, forKey: "sx.lang") } }

    static let autocompleteBackends = ["duckduckgo", "google", "brave", "startpage", "wikipedia", "qwant", "mwmbl", ""]

    private var process: Process?

    var dir: URL { BrowserStore.supportDirectory.appending(path: "SearXNG") }
    private var src: URL { dir.appending(path: "src") }
    private var venvPython: URL { dir.appending(path: "venv/bin/python") }
    var settingsFile: URL { dir.appending(path: "settings.yml") }
    var logFile: URL { dir.appending(path: "searxng.log") }
    var baseURL: String { "http://127.0.0.1:\(port)" }

    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: venvPython.path) && FileManager.default.fileExists(atPath: src.appending(path: "searx/webapp.py").path)
    }
    var isBusy: Bool { if case .installing = status { return true }; return status == .starting }

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: ["sx.port": 8888, "sx.safe": 0, "sx.autocomplete": "duckduckgo", "sx.lang": "auto"])
        port = d.integer(forKey: "sx.port")
        safeSearch = d.integer(forKey: "sx.safe")
        autocomplete = d.string(forKey: "sx.autocomplete") ?? "duckduckgo"
        language = d.string(forKey: "sx.lang") ?? "auto"
        status = isInstalled ? .stopped : .notInstalled
    }

    // MARK: Install

    func install() async {
        guard !isBusy else { return }
        let fm = FileManager.default
        do {
            try? fm.removeItem(at: dir)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)

            step("Downloading SearXNG…", 0.05)
            let (tgz, _) = try await URLSession.shared.download(from: URL(string: "https://github.com/searxng/searxng/archive/refs/heads/master.tar.gz")!)
            try fm.createDirectory(at: src, withIntermediateDirectories: true)
            try await run("/usr/bin/tar", ["xzf", tgz.path, "-C", src.path, "--strip-components", "1"])

            step("Preparing Python (uv)…", 0.25)
            let uv = try await findOrInstallUV()

            step("Creating Python environment…", 0.4)
            try await run(uv, ["venv", "--python", "3.13", dir.appending(path: "venv").path], env: uvEnv)

            step("Installing SearXNG packages (this takes a minute)…", 0.55)
            try await run(uv, ["pip", "install", "--python", venvPython.path,
                               "-r", src.appending(path: "requirements.txt").path,
                               "-r", src.appending(path: "requirements-server.txt").path], env: uvEnv)

            step("Configuring…", 0.9)
            writeSettings()
            progress = 1
            status = .stopped
            start()
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func step(_ text: String, _ p: Double) { status = .installing(text); progress = p }

    private var uvEnv: [String: String] {
        ["UV_PYTHON_INSTALL_DIR": dir.appending(path: "python").path, "UV_CACHE_DIR": dir.appending(path: "uv-cache").path]
    }

    private func findOrInstallUV() async throws -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["/opt/homebrew/bin/uv", "/usr/local/bin/uv", home + "/.local/bin/uv", home + "/.cargo/bin/uv", dir.appending(path: "uv/uv").path]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
        #if arch(arm64)
        let asset = "uv-aarch64-apple-darwin.tar.gz"
        #else
        let asset = "uv-x86_64-apple-darwin.tar.gz"
        #endif
        let (file, _) = try await URLSession.shared.download(from: URL(string: "https://github.com/astral-sh/uv/releases/latest/download/\(asset)")!)
        let out = dir.appending(path: "uv")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await run("/usr/bin/tar", ["xzf", file.path, "-C", out.path, "--strip-components", "1"])
        return out.appending(path: "uv").path
    }

    // MARK: Settings

    func writeSettings() {
        let secretKey = (try? String(contentsOf: dir.appending(path: ".secret"), encoding: .utf8)) ?? {
            let k = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            try? k.write(to: dir.appending(path: ".secret"), atomically: true, encoding: .utf8)
            return k
        }()
        let yml = """
        # Generated by 2d.explofari. Edit freely; the browser rewrites only when you change settings in the app.
        use_default_settings: true
        general:
          instance_name: "2d.explofari Search"
        server:
          secret_key: "\(secretKey)"
          bind_address: "127.0.0.1"
          port: \(port)
          limiter: false
          public_instance: false
          image_proxy: true
        search:
          safe_search: \(safeSearch)
          autocomplete: "\(autocomplete)"
          default_lang: "\(language)"
          formats: [html, json]
        valkey:
          url: false
        ui:
          default_theme: simple
          theme_args:
            simple_style: auto
        """
        try? yml.write(to: settingsFile, atomically: true, encoding: .utf8)
    }

    func applySettingsAndRestart() {
        writeSettings()
        if process != nil || status == .running { stop(); start() }
    }

    // MARK: Run

    /// Starts the server if SearXNG is the search engine and isn't running yet.
    func ensureRunning() {
        guard isInstalled, process == nil, status != .starting else { return }
        start()
    }

    func start() {
        guard isInstalled, process == nil else { return }
        status = .starting
        Task {
            // An instance left over from a previous session may still be serving.
            if await isReachable() { status = .running; return }
            if !FileManager.default.fileExists(atPath: settingsFile.path) { writeSettings() }
            let p = Process()
            p.executableURL = venvPython
            p.arguments = ["-m", "searx.webapp"]
            p.currentDirectoryURL = src
            var env = ProcessInfo.processInfo.environment
            env["SEARXNG_SETTINGS_PATH"] = settingsFile.path
            env["PYTHONPATH"] = src.path
            p.environment = env
            FileManager.default.createFile(atPath: logFile.path, contents: nil)
            if let h = try? FileHandle(forWritingTo: logFile) { p.standardOutput = h; p.standardError = h }
            p.terminationHandler = { _ in
                Task { @MainActor in
                    SearXNG.shared.process = nil
                    if SearXNG.shared.status == .running || SearXNG.shared.status == .starting { SearXNG.shared.status = .stopped }
                }
            }
            do {
                try p.run()
                process = p
            } catch {
                status = .failed(error.localizedDescription); return
            }
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(500))
                if await isReachable() { status = .running; return }
                if process == nil { break }
            }
            if status == .starting { status = .failed("SearXNG didn’t start — see the log") }
        }
    }

    func stop() {
        process?.terminate()
        process = nil
        if isInstalled { status = .stopped }
    }

    func remove() {
        stop()
        try? FileManager.default.removeItem(at: dir)
        status = .notInstalled
        if Settings.shared.searchEngineID == SearchEngine.searxngID { Settings.shared.searchEngineID = "duckduckgo" }
    }

    func isReachable() async -> Bool {
        var req = URLRequest(url: URL(string: baseURL + "/healthz")!)
        req.timeoutInterval = 1
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    // MARK: Helpers

    private func run(_ exe: String, _ args: [String], env extra: [String: String] = [:]) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        extra.forEach { env[$0.key] = $0.value }
        p.environment = env
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = pipe
        try p.run()
        let data: Data = await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let d = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: d)
            }
        }
        if p.terminationStatus != 0 {
            let tail = String(decoding: data.suffix(400), as: UTF8.self)
            throw NSError(domain: "SearXNG", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "\((exe as NSString).lastPathComponent) failed: \(tail)"])
        }
    }
}

/// Live search suggestions for the address bar.
@MainActor
enum Suggestions {
    static func fetch(_ query: String) async -> [String] {
        guard Settings.shared.searchSuggestions, query.count >= 2,
              let template = Settings.shared.searchEngine.suggest ?? SearchEngine.builtIn[0].suggest,
              let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))),
              let url = URL(string: template.replacingOccurrences(of: "%s", with: q)) else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any], json.count >= 2,
              let list = json[1] as? [String] else { return [] }
        return Array(list.filter { $0.lowercased() != query.lowercased() }.prefix(5))
    }
}
