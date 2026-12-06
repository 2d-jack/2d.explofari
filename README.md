# 2d.explofari

2d.explofari is a macOS browser built on Apple's WebKit. It has a Liquid Glass interface, ad and tracker blocking, profiles, and tab folders that name themselves. Its assistant runs on Apple's on-device Foundation Model, so it needs no account and sends nothing to a server.

![2d.explofari with AI folders in the sidebar and the on-device chat open](docs/chat.png)

## Download & install

> 2d.explofari is in early alpha (version 0.0.44k). Expect rough edges, and please report bugs in [Issues](https://github.com/2d-jack/2d.explofari/issues).

You need a Mac with Apple Silicon (M1 or later) running macOS 26 or later. The AI features also need Apple Intelligence turned on.

1. Download `2d.explofari-0.0.44k-macOS-arm64.dmg` from the [Releases page](https://github.com/2d-jack/2d.explofari/releases).
2. Open the `.dmg`. In the window that appears, drag 2d.explofari onto the Applications folder, then eject the disk image.
3. Open 2d.explofari from Applications. macOS will block it the first time; the next section explains why and how to get past it.

The release also has a `.zip` with the same app, if you'd rather unzip it and move the app yourself. GitHub can't host a bare `.app`, because a Mac app is really a folder, so it always comes packed in one of these two.

### Why macOS blocks it, and how to open it anyway

Gatekeeper opens a downloaded app straight away only if it is notarized, meaning Apple has scanned it and it is signed with a paid Apple Developer ID. 2d.explofari is a one-person open-source project without that membership, so its builds are ad-hoc signed but not notarized. On first launch you'll see something like *"2d.explofari" Not Opened: Apple could not verify "2d.explofari" is free of malware*. Apple hasn't found anything in the app; it just hasn't scanned it.

Since macOS 15, right-clicking the app and choosing Open no longer gets around this. Use one of these two ways instead.

**Option A: System Settings**
1. Try to open 2d.explofari once, and click Done when the warning appears.
2. Open System Settings → Privacy & Security and scroll down to Security.
3. Next to *"2d.explofari" was blocked to protect your Mac*, click Open Anyway and confirm with your password or Touch ID.
4. Click Open in the next dialog. macOS remembers your choice, so the app opens normally from then on.

**Option B: Terminal**

This removes the quarantine flag macOS puts on files downloaded from the internet:

```bash
xattr -dr com.apple.quarantine /Applications/2d.explofari.app
```

Then open the app as usual.

Only do this for apps you trust. You can check your download against the SHA-256 checksum in the release notes (`shasum -a 256 2d.explofari-0.0.44k-macOS-arm64.dmg`), or build the app yourself from source (see below). macOS doesn't quarantine an app you build on your own Mac, so Gatekeeper won't stop it.

## Screenshots

### New tab
![New-tab page with the 2d.explofari wordmark and search box](docs/home.png)

A new tab opens here with the cursor already in the search box. Type an address to go to it, or anything else to search. Matches from your history and open tabs show up inside the card, and a grey completion fills in sites you've been to before.

### Chat about the page you're on
![The chat panel summarising a Wikipedia article](docs/chat.png)

⌘A or the AI button in the toolbar opens the chat panel, and ⇧⌘A opens it with the current page attached. In this screenshot it summarised the Wikipedia article on SwiftUI. Apple's on-device model wrote the answer, so the page text stayed on the Mac.

### Folders the AI makes for you
<img src="docs/folders-zoom.png" alt="Sidebar with two AI-made folders, Space and Programming" width="300">

These were six loose tabs before Tabs → Organize Tabs into Folders (⌃⌘O). The on-device model put Mars, Jupiter and Saturn in a folder it called Space, and Swift, WebKit and SwiftUI in one it called Programming. Links you open in a new tab get the same treatment: they nest under the page they came from, and the pair becomes a named folder. If you rename a folder yourself, the AI leaves your name alone.

## Reach and impact

The project is new and has no download numbers or dependents yet. Here is what it adds that other browsers don't.

The browsers that made vertical tabs, AI-named folders and nested links popular, Arc and Dia, run on Chromium and want you signed in. 2d.explofari puts that way of working on WebKit, the engine macOS is tuned for, so it gets Safari's battery life and memory use, and there's no account.

Every AI feature runs on Apple's on-device Foundation Model (`FoundationModels`): chatting about a page, naming folders, renaming tabs and summarising notes. Page text, history and prompts never go to a server. The code also serves as a working example of that framework inside a full app.

Full uBlock Origin can't run on WebKit, which has no blocking `webRequest`. 2d.explofari ships uBlock Origin Lite instead, and also converts EasyList, EasyPrivacy, the uBlock filters and Peter Lowe's list into about 120,000 native WebKit content-blocker rules. It adds anti-fingerprinting noise per session and sends Global Privacy Control.

Profiles sit on top of "Shares". Each Share is its own WebKit data store, with separate cookies, logins, history and suggestions. Several profiles can use the same Share, and you can move a tab between them without reloading it. Link rules send a site to a chosen profile, or to a private window, every time.

The codebase is small SwiftUI and AppKit, and it builds with the Command Line Tools alone, with no Xcode project. It has working code for several things that are thinly documented elsewhere:

- converting filter lists to WebKit content-blocker rules
- hosting `WKWebExtension`
- hiding page re-layout behind a snapshot while the window animates
- one `WKWebsiteDataStore(forIdentifier:)` per profile
- streaming replies from `LanguageModelSession`

It's for Mac users who like the Arc or Dia way of working but want an open-source WebKit browser that keeps their data on the Mac. Developers looking for a real app that combines WebKit, SwiftUI and Apple Intelligence may find the source useful too.

## Build from source

You need macOS 26 or later on Apple Silicon, and the Xcode Command Line Tools (the full Xcode app isn't required).

```bash
./build.sh install
```

This builds `build/2d.explofari.app` with an ad-hoc signature, copies it to `/Applications` and opens it. `./build.sh run` opens the build without installing it. To sign with your own Developer ID, run `SIGN_ID="Developer ID Application: …" ./build.sh`.

## Features

### Browsing
- Tabs go in a vertical sidebar or a bar across the top; ⌥⌘, switches between them. You can drag the sidebar wider, pin tabs as glass tiles, and mark a tab "Never Sleep This Tab".
- Links you open in a new tab nest under the tab they came from, Dia-style. The two form a folder, which Apple Intelligence names and gives an icon, and the folder stays where its tabs are in the list. You can rename any tab or folder, and the AI won't rename it again.
- ⌃⌘O sorts loose tabs into topic folders with the on-device model.
- Switch profiles with the dots at the bottom of the sidebar, ⌥← and ⌥→, or a two-finger swipe over the sidebar. Tabs and folders can move to another profile that uses the same Share.
- Link rules open a domain, or any address starting with a given path, in a chosen profile or a private window.
- The browser chrome takes on the page's colour and switches between light and dark text to stay readable. The app follows Light, Dark or System appearance.
- Only the visible tab keeps a live web view. Background tabs go to sleep after a while or when memory runs low, and keep their back/forward history. The task manager (⌘.) shows memory and CPU per tab.
- Pull down at the top of a page to refresh it. Trackpad haptics (each can be turned off) and an animation speed setting are in Settings.

### Privacy
- uBlock Origin Lite, plus native blocking lists for ads, trackers and cookie banners that you can turn on or off separately. You can allow any site.
- Anti-fingerprinting adds noise to canvas, WebGL, audio and text measurements. The browser identifies itself as ordinary Safari and sends Global Privacy Control.
- Private windows keep everything in memory and save no history. Anonymous windows also send all traffic through a SOCKS5 proxy, Tor by default.
- Saved passwords go to the macOS Keychain, kept apart for each Share.

### On-device AI (needs Apple Intelligence)
- Chat about the current page with ⌘A, or ⇧⌘A to attach it. Each tab keeps its own conversation until you close the tab.
- The AI also names folders and picks their icons, renames tabs on request, and writes AI notes.

### Built in
- Search with DuckDuckGo, Google, Bing, Brave, Startpage, Kagi, Ecosia, Mojeek, Marginalia, a custom URL, or SearXNG running on your own Mac. Settings can install SearXNG for you, change its options and remove it again.
- Notes (⌘N, ⇧⌘N, ⇧⌘O) are Markdown files that open in a tab, with live styling, inline images and checkboxes. You can save the current page into a note, or as a new note that the AI summarises.
- U2 is a yt-dlp panel on video pages. It downloads video, or audio only, for a single video or a whole playlist.
- Spatial YouTube is an optional frosted-glass restyle of YouTube.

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

## Limitations

- Apple gives third-party browsers no way to read the logins saved in the Passwords app, so 2d.explofari keeps its own logins as Keychain internet-password items. Passkeys in third-party browsers need an entitlement that Apple grants developer by developer.
- uBlock Origin Lite is the only bundled extension. Support for general Chrome extensions was removed because too many of them depend on APIs WebKit doesn't have.
- An anonymous window is only as anonymous as the proxy behind it. If Tor or another SOCKS proxy isn't running, pages won't load in that window.
- Without Apple Intelligence, the AI features are off and folders are grouped and named by site instead.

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

The home-page wordmark and the app icon use Dirtyline 36Daysoftype 2022 by [Dirtyline Studio](https://dirtylinestudio.com) if it's installed on the Mac (in Font Book or `~/Library/Fonts`), and SF Rounded if it isn't. The font isn't included in this repository or in the app, because its licence covers desktop and web use, and putting it inside an app needs a separate licence from Dirtyline Studio.

## License

2d.explofari is licensed under the [Apache License 2.0](LICENSE). Copyright 2026 2d-jack.

The Dirtyline font and uBlock Origin Lite are separate works with their own licences, and this licence doesn't cover them.
