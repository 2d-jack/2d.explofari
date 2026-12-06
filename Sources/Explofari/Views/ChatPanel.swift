import SwiftUI

/// Assistant panel — answers questions about the current tab using Apple's on-device model.
struct ChatPanel: View {
    @Bindable var store: BrowserStore
    @Bindable var chat: ChatModel
    @StateVar private var input = ""
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private let prompts = ["Summarize this page", "What are the key points?", "Explain it simply", "What should I watch out for?"]

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(.primary.opacity(0.07)).frame(height: 1)
            // Keep the message list below the window's title-bar strip. A scroll view that starts
            // inside it stretches up underneath (macOS 26 scroll-edge effect) and swallows clicks
            // meant for the header's buttons, which is why ✕ did nothing.
            Color.clear.frame(height: max(0, ChromeMetrics.titleBarHeight - ChromeMetrics.cardTop - ChromeMetrics.toolbarHeight))
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if chat.messages.isEmpty { emptyState }
                        ForEach(chat.messages) { m in
                            Bubble(message: m).id(m.id)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        if chat.isResponding, chat.messages.last?.text.isEmpty == true {
                            HStack(spacing: 8) {
                                LightingEffect(speed: 2).frame(width: 18, height: 18).clipShape(Circle())
                                Text("Thinking on device…").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(12)
                    .animation(Motion.snappy, value: chat.messages.count)
                }
                .onChange(of: chat.messages.last?.text) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            inputBar
        }
        .background(Theme.card(scheme))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.07)))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 1)
        .onAppear { focused = true }
        .onChange(of: store.selectedID) { /* new tab → new context on next question */ }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "apple.intelligence").font(.system(size: 15))
                .foregroundStyle(.linearGradient(colors: [.orange, .pink, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 20)
            Text("Chat").font(.system(size: 13, weight: .semibold))
            Text("on device").font(.system(size: 11)).foregroundStyle(.tertiary)
            Spacer()
            IconButton(symbol: "square.and.pencil", help: "New conversation") { withAnimation { chat.reset() } }
            IconButton(symbol: "xmark", help: "Close") { withAnimation(Motion.smooth) { store.showChat = false } }
        }
        .padding(.leading, 14).padding(.trailing, 8)
        .frame(height: ChromeMetrics.toolbarHeight)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(AIService.shared.isAvailable
                 ? "Runs entirely on your Mac with Apple’s on-device model. Nothing you ask leaves this device."
                 : AIService.shared.statusText)
                .font(.callout).foregroundStyle(.secondary)
            ForEach(prompts, id: \.self) { p in
                Button { if chat.attached == nil { chat.attach(store.selectedTab) }; chat.send(p) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Brand.red).frame(width: 14)
                        Text(p).font(.system(size: 13))
                        Spacer()
                    }
                    .padding(.horizontal, 11).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.07)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!AIService.shared.isAvailable)
            }
        }
    }

    private var inputBar: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            if let t = chat.attached {
                HStack(spacing: 6) {
                    Favicon(tab: t, size: 13)
                    Text(t.displayTitle).lineLimit(1).font(.system(size: 11.5, weight: .medium))
                    Button { withAnimation(Motion.snappy) { chat.attach(nil) } } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(.leading, 7).padding(.trailing, 4).frame(height: 24)
                .background(Capsule().fill(.primary.opacity(0.08)))
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
            }
            TextField(chat.attached == nil ? "Ask anything…" : "Ask about this page…", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit(send)
            HStack(spacing: 8) {
                if chat.attached == nil, store.selectedTab?.url != nil {
                    Button { withAnimation(Motion.snappy) { chat.attach(store.selectedTab) } } label: {
                        Label("Add this page", systemImage: "plus").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 9).frame(height: 26)
                            .overlay(Capsule().strokeBorder(.primary.opacity(0.14)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if chat.isResponding { chat.stop() } else { send() }
                } label: {
                    let empty = !chat.isResponding && input.trimmingCharacters(in: .whitespaces).isEmpty
                    Image(systemName: chat.isResponding ? "stop.fill" : "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(empty ? Color.primary.opacity(0.1) : Brand.red))
                        .foregroundStyle(empty ? Color.secondary : Color.white)
                }
                .buttonStyle(.plain)
                .disabled(!chat.isResponding && input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .background(shape.fill(.primary.opacity(0.05)))
        .overlay(shape.strokeBorder(.primary.opacity(focused ? 0.16 : 0.09)))
        .padding(12)
        .animation(Motion.snappy, value: chat.attached?.id)
    }

    private func send() {
        let q = input
        input = ""
        chat.send(q)
    }
}

struct Bubble: View {
    let message: ChatModel.Message

    var body: some View {
        switch message.role {
        case .context:
            Label(message.text, systemImage: "doc.text.magnifyingglass")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(message.text).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor.opacity(0.85)))
                    .foregroundStyle(.white)
            }
        case .assistant:
            if !message.text.isEmpty {
                Text(markdown(message.text)).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.primary.opacity(0.06)))
            }
        }
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
