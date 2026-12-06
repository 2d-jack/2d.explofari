import AppKit
import SwiftUI

/// Toolbar button shown on YouTube pages (left of Chat). Opens the U2load panel.
struct U2loadButton: View {
    @Bindable var store: BrowserStore
    private let y2u = U2load.shared
    private var open: Bool { store.showU2load }

    private var running: Bool { y2u.jobs.contains { $0.state == .running } }

    var body: some View {
        Button { withAnimation(Motion.smooth) { store.showU2load.toggle() } } label: {
            HStack(spacing: 5) {
                Image(systemName: running ? "arrow.down.circle.dotted" : "arrow.down.to.line.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Brand.red)
                    .symbolEffect(.pulse, options: .repeating, isActive: running)
                Text("U2").font(.system(size: 12, weight: .heavy))
            }
            .padding(.horizontal, 10).frame(height: 28)
            .background(Capsule().fill(.primary.opacity(open ? 0.14 : 0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("U2load — download with yt-dlp")
    }
}

/// The U2load panel, drawn inside the browser window (a popover got clipped at the screen edge).
/// Anchored under the toolbar's right side; scrolls when the window is short.
struct U2loadOverlay: View {
    static let width: CGFloat = 480
    @Bindable var store: BrowserStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topTrailing) {
                // Click outside to close. It stops below the toolbar so the U2 button itself stays
                // clickable (it toggles the panel shut) and the rest of the toolbar keeps working.
                Color.black.opacity(0.001)
                    .padding(.top, ChromeMetrics.titleBarHeight)
                    .onTapGesture { close() }
                ScrollView {
                    // Lock the content to the panel's width so nothing can overflow and get clipped.
                    U2loadPanel(url: store.selectedTab?.url, close: close)
                        .frame(width: Self.width)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: Self.width)
                .frame(maxHeight: max(240, g.size.height - ChromeMetrics.titleBarHeight - 24))
                .fixedSize(horizontal: false, vertical: true)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
                // A scroll view whose top touches the title-bar strip gets stretched up under it,
                // and that stretched part swallowed clicks on the U2 button and on ✕. Keep a gap.
                .padding(.top, ChromeMetrics.titleBarHeight + 8)
                .padding(.trailing, 14)
            }
        }
        .onKeyPress(.escape) { close(); return .handled }
    }

    private func close() { withAnimation(Motion.smooth) { store.showU2load = false } }
}

struct U2loadPanel: View {
    let url: URL?
    var close: () -> Void = {}
    @Bindable private var y2u = U2load.shared
    @StateVar private var mode: U2load.Mode = .video
    @StateVar private var wholePlaylist = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if y2u.ytdlpPath == nil {
                setup
            } else {
                Picker("", selection: $mode) { ForEach(U2load.Mode.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden()
                    .frame(maxWidth: .infinity)
                options
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(y2u.folder.lastPathComponent).lineLimit(1)
                    Button("Change…") { chooseFolder() }.buttonStyle(.glass).controlSize(.small)
                    Spacer()
                    Button {
                        if let url { y2u.download(url, mode: mode, wholePlaylist: wholePlaylist) }
                    } label: {
                        Label("Download", systemImage: "arrow.down").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 4)
                    }
                    .buttonStyle(.glassProminent).tint(Brand.red).controlSize(.large)
                    .disabled(url == nil || (mode == .custom && y2u.customArgs.trimmingCharacters(in: .whitespaces).isEmpty))
                }
                .font(.system(size: 12))
            }
            if !y2u.jobs.isEmpty { jobsList }
            footer
        }
        .padding(16)
        .task {
            await y2u.refreshVersion()
            if let url { await y2u.loadInfo(for: url) }
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 10) {
            if let thumb = y2u.info?.thumbnail {
                AsyncImage(url: thumb) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.primary.opacity(0.08) }
                    .frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.06)).frame(width: 96, height: 54)
                    .overlay { if y2u.loadingInfo { ProgressView().controlSize(.small) } else { Image(systemName: "play.rectangle").foregroundStyle(.secondary) } }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("U2load").font(.system(size: 11, weight: .heavy)).foregroundStyle(Brand.red)
                    Text("· yt-dlp").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                Text(y2u.info?.title ?? (y2u.loadingInfo ? "Reading video…" : "This page")).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                if let i = y2u.info {
                    Text([i.uploader, i.duration > 0 ? Duration.seconds(i.duration).formatted(.time(pattern: i.duration >= 3600 ? .hourMinuteSecond : .minuteSecond)) : ""]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            VStack {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 24, height: 24)
                        .glassEffect(.regular, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Close")
                Spacer()
            }
        }
    }

    @ViewBuilder private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch mode {
            case .video:
                row("Quality") {
                    Picker("", selection: $y2u.quality) {
                        Text("Best").tag(0)
                        ForEach(y2u.info?.heights ?? [2160, 1440, 1080, 720, 480, 360], id: \.self) { Text("\($0)p").tag($0) }
                    }.labelsHidden().frame(width: 120).tint(.secondary)
                }
                row("Format") {
                    Picker("", selection: $y2u.container) { ForEach(["mp4", "mkv", "webm"], id: \.self) { Text($0).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                }
                Toggle("Embed subtitles (\(y2u.subLangs))", isOn: $y2u.embedSubs)
                Toggle("Remove sponsor segments (SponsorBlock)", isOn: $y2u.sponsorBlock)
            case .audio:
                row("Audio format") {
                    Picker("", selection: $y2u.audioFormat) { ForEach(["mp3", "m4a", "opus", "flac", "wav"], id: \.self) { Text($0).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 230)
                }
            case .subtitles:
                row("Languages") { TextField("en,bn", text: $y2u.subLangs).textFieldStyle(.roundedBorder).frame(width: 140) }
                Text("Saves .srt subtitle files (including auto-generated ones).").font(.caption).foregroundStyle(.secondary)
            case .thumbnail:
                Text("Saves the video’s thumbnail as a JPEG.").font(.caption).foregroundStyle(.secondary)
            case .custom:
                TextField("Any yt-dlp options, e.g. -f 22 --limit-rate 2M --embed-chapters", text: $y2u.customArgs, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...3).font(.system(size: 12, design: .monospaced))
                Text("Runs yt-dlp with these options on this page. The save folder and progress are added for you.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if y2u.info?.isPlaylist == true || url?.query()?.contains("list=") == true {
                Toggle("Download the whole playlist", isOn: $wholePlaylist)
            }
            if y2u.ffmpegPath == nil, mode == .video || mode == .audio {
                Label("Without ffmpeg, video is limited to single-file formats and audio stays m4a.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .font(.system(size: 12.5))
        .toggleStyle(.checkbox)
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack { Text(title).foregroundStyle(.secondary); Spacer(); c() }
    }

    private var jobsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(.primary.opacity(0.07)).frame(height: 1)
            ForEach(y2u.jobs.prefix(5)) { job in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(job.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Spacer()
                        switch job.state {
                        case .running:
                            Button { y2u.cancel(job.id) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                        case .done:
                            Button { if let f = job.file { NSWorkspace.shared.activateFileViewerSelecting([f]) } else { NSWorkspace.shared.open(y2u.folder) } } label: {
                                Image(systemName: "magnifyingglass.circle.fill")
                            }.buttonStyle(.plain).foregroundStyle(Brand.red).help("Show in Finder")
                        case .failed:
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(job.log.suffix(3).joined(separator: "\n"))
                        case .cancelled:
                            Text("Cancelled").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if job.state == .running {
                        ProgressView(value: job.progress).tint(Brand.red)
                        Text([job.detail, job.speed, job.eta.isEmpty ? "" : "ETA " + job.eta].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    } else {
                        Text(job.state == .failed ? (job.log.last ?? "Failed") : job.detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("U2load uses yt-dlp, the open-source downloader. It isn’t installed yet.").font(.system(size: 12.5))
            Button("Install yt-dlp") { Task { await y2u.installYTDLP() } }.buttonStyle(.glassProminent)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let s = y2u.status { ProgressView().controlSize(.mini); Text(s).lineLimit(2) }
            else {
                Text("yt-dlp \(y2u.version ?? "—")")
                Text("·")
                Text(y2u.ffmpegPath == nil ? "no ffmpeg" : "ffmpeg ✓")
            }
            Spacer()
            if y2u.ffmpegPath == nil { Button("Install ffmpeg") { Task { await y2u.installFFmpeg() } }.buttonStyle(.glass).controlSize(.small) }
            Button("Update yt-dlp") { Task { await y2u.update() } }.buttonStyle(.glass).controlSize(.small).disabled(y2u.status != nil)
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = y2u.folder
        if p.runModal() == .OK, let u = p.url { y2u.folderPath = u.path }
    }
}
