import AppKit
import Foundation
import Observation

/// U2load — the browser's front end for yt-dlp (github.com/yt-dlp/yt-dlp).
/// Uses yt-dlp/ffmpeg from Homebrew when present, otherwise downloads yt-dlp's standalone build.
@Observable @MainActor
final class U2load {
    static let shared = U2load()

    struct VideoInfo {
        var title: String
        var uploader: String
        var duration: Int
        var thumbnail: URL?
        var heights: [Int]
        var isPlaylist: Bool
    }

    struct Job: Identifiable {
        let id = UUID()
        var title: String
        var detail: String
        var progress: Double = 0
        var speed = ""
        var eta = ""
        var state: State = .running
        var file: URL?
        var log: [String] = []
        enum State { case running, done, failed, cancelled }
    }

    enum Mode: String, CaseIterable, Identifiable { case video = "Video", audio = "Audio", subtitles = "Subtitles", thumbnail = "Thumbnail", custom = "Custom"
        var id: String { rawValue }
    }

    var jobs: [Job] = []
    var info: VideoInfo?
    var infoURL: URL?
    var loadingInfo = false
    var status: String?
    var version: String?

    // Options (remembered)
    var quality: Int { didSet { d.set(quality, forKey: "y2u.quality") } }          // 0 = best
    var container: String { didSet { d.set(container, forKey: "y2u.container") } }
    var audioFormat: String { didSet { d.set(audioFormat, forKey: "y2u.audio") } }
    var subLangs: String { didSet { d.set(subLangs, forKey: "y2u.subs") } }
    var embedSubs: Bool { didSet { d.set(embedSubs, forKey: "y2u.embedSubs") } }
    var sponsorBlock: Bool { didSet { d.set(sponsorBlock, forKey: "y2u.sponsor") } }
    var customArgs: String { didSet { d.set(customArgs, forKey: "y2u.custom") } }
    var folderPath: String { didSet { d.set(folderPath, forKey: "y2u.folder") } }

    private let d = UserDefaults.standard
    private var processes: [UUID: Process] = [:]

    private var binDir: URL { BrowserStore.supportDirectory.appending(path: "bin") }
    var folder: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }

    private init() {
        d.register(defaults: ["y2u.quality": 0, "y2u.container": "mp4", "y2u.audio": "mp3", "y2u.subs": "en",
                              "y2u.embedSubs": false, "y2u.sponsor": false, "y2u.custom": "",
                              "y2u.folder": FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path])
        quality = d.integer(forKey: "y2u.quality")
        container = d.string(forKey: "y2u.container") ?? "mp4"
        audioFormat = d.string(forKey: "y2u.audio") ?? "mp3"
        subLangs = d.string(forKey: "y2u.subs") ?? "en"
        embedSubs = d.bool(forKey: "y2u.embedSubs")
        sponsorBlock = d.bool(forKey: "y2u.sponsor")
        customArgs = d.string(forKey: "y2u.custom") ?? ""
        folderPath = d.string(forKey: "y2u.folder") ?? NSHomeDirectory() + "/Downloads"
    }

    static func isVideoPage(_ url: URL?) -> Bool {
        guard let h = url?.host()?.lowercased() else { return false }
        return h.hasSuffix("youtube.com") || h == "youtu.be"
    }

    // MARK: Tools

    var ytdlpPath: String? {
        let c = ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", NSHomeDirectory() + "/.local/bin/yt-dlp", binDir.appending(path: "yt-dlp").path]
        return c.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    var ffmpegPath: String? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", binDir.appending(path: "ffmpeg").path]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    var isHomebrew: Bool { ytdlpPath?.hasPrefix("/opt/homebrew") == true || ytdlpPath?.hasPrefix("/usr/local") == true }

    /// Downloads yt-dlp's standalone macOS build into the app's support folder.
    func installYTDLP() async {
        status = "Downloading yt-dlp…"
        defer { status = nil }
        do {
            try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
            let (tmp, resp) = try await URLSession.shared.download(from: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw NSError(domain: "U2load", code: 1) }
            let dest = binDir.appending(path: "yt-dlp")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
            await refreshVersion()
        } catch {
            status = "Couldn’t download yt-dlp: \(error.localizedDescription)"
        }
    }

    func refreshVersion() async {
        guard let exe = ytdlpPath else { version = nil; return }
        version = (try? await Self.run(exe, ["--version"]))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Updates yt-dlp (Homebrew installs are updated with brew, the standalone build with -U).
    func update() async {
        guard let exe = ytdlpPath else { await installYTDLP(); return }
        status = "Updating yt-dlp…"
        defer { status = nil }
        if isHomebrew, FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew") {
            _ = try? await Self.run("/opt/homebrew/bin/brew", ["upgrade", "yt-dlp"])
        } else {
            _ = try? await Self.run(exe, ["-U"])
        }
        await refreshVersion()
        AppState.shared.focusedStore?.flash("yt-dlp \(version ?? "") ready")
    }

    func installFFmpeg() async {
        guard FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew") else {
            status = "ffmpeg is needed for merging, audio conversion and SponsorBlock. Install Homebrew, then run: brew install ffmpeg"
            return
        }
        status = "Installing ffmpeg with Homebrew (a few minutes)…"
        _ = try? await Self.run("/opt/homebrew/bin/brew", ["install", "ffmpeg"])
        status = ffmpegPath == nil ? "ffmpeg install didn’t finish — run: brew install ffmpeg" : nil
    }

    // MARK: Info

    func loadInfo(for url: URL) async {
        guard infoURL != url || info == nil else { return }
        infoURL = url
        info = nil
        guard let exe = ytdlpPath else { return }
        loadingInfo = true
        defer { loadingInfo = false }
        let isPlaylist = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "list" } == true
        guard let json = try? await Self.run(exe, ["-J", "--no-playlist", "--no-warnings", url.absoluteString]),
              let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], infoURL == url else { return }
        let formats = obj["formats"] as? [[String: Any]] ?? []
        let heights = Set(formats.compactMap { $0["height"] as? Int }.filter { $0 >= 144 }).sorted(by: >)
        info = VideoInfo(title: obj["title"] as? String ?? "Video", uploader: obj["uploader"] as? String ?? "",
                         duration: obj["duration"] as? Int ?? Int(obj["duration"] as? Double ?? 0),
                         thumbnail: (obj["thumbnail"] as? String).flatMap(URL.init(string:)), heights: heights, isPlaylist: isPlaylist)
    }

    // MARK: Download

    func download(_ url: URL, mode: Mode, wholePlaylist: Bool) {
        guard let exe = ytdlpPath else { Task { await installYTDLP() }; return }
        // --print puts yt-dlp in quiet mode; --progress keeps the progress lines coming.
        var args = ["--newline", "--progress", "--no-warnings", "--progress-template",
                    "download:Y2U|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s",
                    "-P", folderPath, "-o", "%(title)s [%(id)s].%(ext)s",
                    "--print", "after_move:Y2UFILE|%(filepath)s"]
        if let ff = ffmpegPath { args += ["--ffmpeg-location", ff] }
        args.append(wholePlaylist ? "--yes-playlist" : "--no-playlist")
        let hasFF = ffmpegPath != nil
        var detail = ""
        switch mode {
        case .video:
            let h = quality > 0 ? "[height<=\(quality)]" : ""
            if hasFF {
                args += ["-f", "bv*\(h)+ba/b\(h)", "--merge-output-format", container]
            } else {
                args += ["-f", "b\(h)[ext=mp4]/b\(h)"] // single-file formats only without ffmpeg
            }
            if embedSubs && hasFF { args += ["--embed-subs", "--sub-langs", subLangs] }
            if sponsorBlock && hasFF { args += ["--sponsorblock-remove", "sponsor"] }
            detail = (quality > 0 ? "\(quality)p" : "Best quality") + " · " + (hasFF ? container : "mp4")
        case .audio:
            if hasFF { args += ["-x", "--audio-format", audioFormat, "--audio-quality", "0"] } else { args += ["-f", "ba[ext=m4a]/ba"] }
            detail = "Audio · " + (hasFF ? audioFormat : "m4a")
        case .subtitles:
            args += ["--skip-download", "--write-subs", "--write-auto-subs", "--sub-langs", subLangs, "--convert-subs", "srt"]
            detail = "Subtitles · \(subLangs)"
        case .thumbnail:
            args += ["--skip-download", "--write-thumbnail", "--convert-thumbnails", "jpg"]
            detail = "Thumbnail"
        case .custom:
            args += Self.splitArgs(customArgs)
            detail = "Custom: \(customArgs)"
        }
        args.append(url.absoluteString)

        var job = Job(title: info?.title ?? url.absoluteString, detail: detail)
        job.log.append("yt-dlp " + args.joined(separator: " "))
        jobs.insert(job, at: 0)
        let id = job.id

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let chunk = String(decoding: h.availableData, as: UTF8.self)
            guard !chunk.isEmpty else { return }
            Task { @MainActor in U2load.shared.consume(chunk, job: id) }
        }
        p.terminationHandler = { proc in
            Task { @MainActor in
                pipe.fileHandleForReading.readabilityHandler = nil
                U2load.shared.finish(id, status: proc.terminationStatus, reason: proc.terminationReason)
            }
        }
        do {
            try p.run()
            processes[id] = p
            AppState.shared.focusedStore?.flash("U2load: downloading…")
        } catch {
            update(id) { $0.state = .failed; $0.log.append(error.localizedDescription) }
        }
    }

    func cancel(_ id: UUID) {
        processes[id]?.terminate()
        update(id) { $0.state = .cancelled }
    }

    private func consume(_ chunk: String, job id: UUID) {
        for line in chunk.split(whereSeparator: \.isNewline).map(String.init) {
            if line.hasPrefix("Y2U|") {
                let f = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                let pct = Double(f[safe: 1]?.replacingOccurrences(of: "%", with: "") ?? "") ?? 0
                update(id) { $0.progress = pct / 100; $0.speed = f[safe: 2] ?? ""; $0.eta = f[safe: 3] ?? "" }
            } else if line.hasPrefix("Y2UFILE|") {
                let path = String(line.dropFirst(8))
                update(id) { $0.file = URL(fileURLWithPath: path) }
            } else {
                update(id) { $0.log.append(line); if $0.log.count > 200 { $0.log.removeFirst() } }
            }
        }
    }

    private func finish(_ id: UUID, status: Int32, reason: Process.TerminationReason) {
        processes[id] = nil
        update(id) {
            if $0.state == .cancelled { return }
            $0.state = status == 0 ? .done : .failed
            if status == 0 { $0.progress = 1 }
        }
        if let j = jobs.first(where: { $0.id == id }) {
            AppState.shared.focusedStore?.flash(j.state == .done ? "U2load: saved “\(j.title)”" : "U2load: download failed")
        }
    }

    private func update(_ id: UUID, _ f: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        f(&jobs[i])
    }

    // MARK: Helpers

    /// Splits a custom argument string, honouring "double" and 'single' quotes.
    static func splitArgs(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?
        for ch in s {
            if let q = quote { if ch == q { quote = nil } else { cur.append(ch) } }
            else if ch == "\"" || ch == "'" { quote = ch }
            else if ch == " " { if !cur.isEmpty { out.append(cur); cur = "" } }
            else { cur.append(ch) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func run(_ exe: String, _ args: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { c in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
                p.environment = env
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                do {
                    try p.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    c.resume(returning: String(decoding: data, as: UTF8.self))
                } catch { c.resume(throwing: error) }
            }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
