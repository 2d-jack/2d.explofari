# 2d.explofari

A native macOS browser built on Apple's WebKit, with a Liquid Glass interface, ad and tracker blocking, profiles, AI-named tab folders and an assistant that runs entirely on the Mac using Apple's on-device Foundation Model. No account, no cloud and no telemetry.

![2d.explofari](docs/screenshot.png)

## Download & install

> **Alpha:** 2d.explofari is in early alpha (**0.0.44k**). Expect rough edges, and please report bugs in [Issues](https://github.com/2d-jack/2d.explofari/issues).

**Requirements:** a Mac with Apple Silicon (M1 or later) running **macOS 26** or later. The AI features also need Apple Intelligence turned on.

1. Download **`2d.explofari-0.0.44k-macOS-arm64.zip`** from the [latest release](https://github.com/2d-jack/2d.explofari/releases/latest).
2. Double-click the zip to unpack it, and drag **2d.explofari.app** into your **Applications** folder.
3. Open it. The first time, macOS blocks it (see the next section for why), so continue with one of the two ways below.

### Why macOS blocks it, and how to open it anyway

macOS's Gatekeeper only opens apps downloaded from the internet straight away if they are **notarized**: signed with a paid Apple Developer ID and scanned by Apple. 2d.explofari is an independent open-source project. Its builds are ad-hoc signed but not notarized, because notarization requires a paid Apple Developer Program membership. So on first launch macOS shows a message like *"2d.explofari" Not Opened: Apple could not verify "2d.explofari" is free of malware*. It does not mean anything was found in the app; Apple simply hasn't checked it.

Since macOS 15, the old trick of right-clicking the app and choosing **Open** no longer works. Use one of these instead:

**Option A: System Settings (no Terminal)**
1. Try to open **2d.explofari** once, and click **Done** when the warning appears.
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to *"2d.explofari" was blocked to protect your Mac*, click **Open Anyway**, then confirm with your password or Touch ID.
4. Click **Open** in the dialog that follows. macOS remembers this, so from then on the app opens normally.

**Option B: Terminal (one command)**

Remove the "downloaded from the internet" quarantine flag from the app:

```bash
xattr -dr com.apple.quarantine /Applications/2d.explofari.app
```

Then open the app as usual.

**Only do this for apps you trust.** If you'd rather not, you can check the download against the SHA-256 checksum in the release notes (`shasum -a 256 2d.explofari-0.0.44k-macOS-arm64.zip`) or build the app yourself from this source code (below). An app you build on your own Mac isn't quarantined, so Gatekeeper doesn't block it.

## Reach and impact

2d.explofari is a young project, built in the open from its first version, and it has no download numbers or dependents to report yet. What it offers is a combination that no existing browser has.

**The gap it fills**

- **Arc/Dia-style workflow without Chromium or a cloud account.** The browsers that made vertical tabs, pinned tiles, AI-named folders and link nesting popular are Chromium-based and need a sign-in. 2d.explofari brings that workflow to **WebKit**, the engine macOS is tuned for, so it has Safari's battery life and memory behaviour. It needs no account.
- **AI that never leaves the Mac.** Chat about a page, tab-folder naming, tab renaming and note summaries all run on Apple's **on-device Foundation Model** (`FoundationModels`). No page text, history or prompts are sent to a server. It is one of the first open-source browsers built on that framework, and it doubles as a working reference for anyone integrating it into a real app.
- **Real blocking on WebKit.** Full uBlock Origin can't run on WebKit, because WebKit has no blocking `webRequest`. 2d.explofari ships **uBlock Origin Lite** and also converts EasyList, EasyPrivacy, uBlock filters and Peter Lowe's list into about 120k native WebKit content-blocker rules. On top of that it adds per-session anti-fingerprinting and Global Privacy Control.
- **Profiles with isolated "Shares".** Each Share is a separate WebKit data store with its own cookies, logins, history and suggestions. Several profiles can share one Share, and tabs can move between them live. Link rules can always open a given site in a chosen profile or in a private window.
- **Readable reference code.** It is a small SwiftUI + AppKit codebase, built with the Command Line Tools alone (no Xcode project). It shows how to do things that are poorly documented elsewhere:
  - converting filter lists to WebKit rules
  - hosting `WKWebExtension`
  - hiding page re-layout behind a snapshot during animations
  - per-profile `WKWebsiteDataStore(forIdentifier:)`
  - streaming `LanguageModelSession` replies

**Who it's for:** Mac users who like the Arc/Dia way of working but want a WebKit browser that is private by default and open source. It is also for developers looking for a complete, modern example of WebKit + SwiftUI + Apple Intelligence in one app.

## Build from source

Requires **macOS 26** or later on Apple Silicon. You only need the Xcode **Command Line Tools**, not the full Xcode app.

```bash
./build.sh install
```

This builds `build/2d.explofari.app` (ad-hoc signed), installs it to `/Applications` and opens it. `./build.sh run` opens the build without installing. To sign it with your own Developer ID, run `SIGN_ID="Developer ID Application: …" ./build.sh`.

## Features

**Browsing**
- **Vertical sidebar or top tab bar**: switch with ⌥⌘,. Resizable sidebar, pinned tabs as glass tiles, and "Never Sleep This Tab".
- **Link folders (Dia-style):** links opened in a new tab nest under the tab they came from. The pair forms a folder, which Apple Intelligence names and gives an icon. Folders stay where their tabs are. You can rename any tab or folder; the AI stops renaming anything you have named yourself.
- **Auto folders:** ⌃⌘O sorts loose tabs into topic folders using the on-device model.
- **Profiles & Shares:** switch with the profile dots, ⌥← / ⌥→, or a two-finger swipe over the sidebar. Move a tab or folder to another profile that uses the same Share.
- **Link rules:** always open a domain (or a URL prefix) in a chosen profile or in a private window.
- **Chrome colour matches the page**, with light/dark text for contrast. Light, Dark or System appearance.
- **Low memory:** only the visible tab's web view is attached. Background tabs sleep after a timeout or under memory pressure, and keep their history. There is a task manager (⌘.) showing memory and CPU per tab.
- **Pull to refresh**, trackpad haptics (each one can be switched off), and an animation speed setting.

**Privacy**
- uBlock Origin Lite plus native content-blocker lists (ads, trackers and cookie banners can each be turned on or off), with per-site allowlisting.
- Anti-fingerprinting noise for canvas, WebGL, audio and text metrics. It presents as ordinary Safari and sends Global Privacy Control.
- **Private windows:** in-memory storage and no history. **Anonymous windows** route through a SOCKS5 proxy (Tor by default).
- Passwords are saved to the macOS Keychain, separately for each Share.

**On-device AI** (needs Apple Intelligence)
- **Chat (⌘A)** about the current page; ⇧⌘A attaches it. Each tab keeps its own chat until the tab closes.
- AI folder names and icons, tab renaming, and AI notes.

**Built in**
- **Search:** DuckDuckGo, Google, Bing, Brave, Startpage, Kagi, Ecosia, Mojeek, Marginalia, a custom URL, or **SearXNG on this Mac**, with one-click install, settings and removal.
- **Notes (⌘N / ⇧⌘N / ⇧⌘O):** Markdown notes in a tab, with live styling, inline images and checkboxes. Save the current page to a note, or as a new AI-summarised note.
- **U2:** a yt-dlp panel for video pages (video or audio only, single videos or whole playlists).
- **Spatial YouTube:** an optional frosted-glass restyle of YouTube.

## Shortcuts

| Shortcut | Action | Shortcut | Action |
|---|---|---|---|
| ⌘T | New tab | ⌘S | Show / hide sidebar |
| ⌥⌘T | New tab in folder | ⌥⌘, | Sidebar ↔ top tab bar |
| ⇧⌘T | Reopen closed tab/window | ⌘A | Chat (selects all while typing) |
| ⌘W | Close tab | ⇧⌘A | Chat with this page attached |
| ⌘R / ⇧⌘R | Reload / force reload | ⇧⌘C | Copy URL |
| ⌘+ / ⌘− / ⌘0 | Zoom | ⌘F | Find in page |
| ⌘B | Put tab to sleep | ⌘H | History |
| ⌘L | Link bar | ⌘. | Task manager |
| ⇧⌘D | Pin / unpin | ⌘/ | All shortcuts |
| ⌃⌘O | Organize into folders | ⌘, | Settings |
| ⌘N / ⇧⌘N | Save page to a note / new AI note | ⇧⌘O | Open Notes |
| ⌥⌘N | New window | ⌥⇧⌘N | New private window |
| ⌥← / ⌥→ | Previous / next profile | ⌘1 … ⌘9 | Go to tab |

## Honest limits

- **Apple Passwords autofill:** Apple gives third-party browsers no API to read the Passwords app's saved logins. 2d.explofari stores logins as Keychain internet-password items instead. Passkeys in third-party browsers need an entitlement that Apple grants per developer.
- **Extensions:** only uBlock Origin Lite is bundled. General Chrome extension support was removed, because too many extensions rely on APIs WebKit doesn't provide.
- **Anonymous mode** is only as anonymous as the proxy behind it. Without Tor or another SOCKS proxy running, pages won't load in that window.
- **AI features** need Apple Intelligence turned on. Without it, folders fall back to being named and grouped by site.

## Layout

```
Sources/Explofari/
  App/         ExplofariApp (scenes, menus, key handling), Settings
  Models/      BrowserStore (tabs, folders, session), BrowserTab, TabGroup
  Profiles/    ProfileManager (profiles, Shares, link rules), gestures, haptics
  Engine/      WebEngine (configs, scripts), Scripts (anti-fingerprint, passwords, page probes), Services
  Blocking/    FilterConverter (ABP → WebKit rules), ContentBlocker
  Extensions/  ExtensionManager (uBlock Origin Lite on WKWebExtension)
  Search/      SearXNG installer/runner, search suggestions
  AI/          AIService + ChatModel (FoundationModels)
  Notes/       NotesStore, NotesView, MarkdownEditor
  Media/       U2load (yt-dlp)
  Views/       BrowserWindow, Sidebar, AddressBar, ChatPanel, Settings, components
```

## Wordmark font

The home-page wordmark and the app icon use **Dirtyline 36Daysoftype 2022** by [Dirtyline Studio](https://dirtylinestudio.com) when it is installed on the Mac (Font Book or `~/Library/Fonts`), and fall back to SF Rounded otherwise. The font is deliberately **not included** in this repository or in the app. Its licence covers desktop and web use, while embedding it in an app needs a custom licence from Dirtyline Studio.

## License

2d.explofari is licensed under the [Apache License 2.0](LICENSE). Copyright 2026 2d-jack.

The Dirtyline font and uBlock Origin Lite are separate works under their own licences; neither is covered by this licence.
