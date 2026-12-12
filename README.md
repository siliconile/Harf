# Harf

Harf is Siliconile’s native macOS terminal experiment for Arabic and mixed-direction work in Codex, Claude Code, and OpenCode. It runs local login shells in one AppKit window, with tabs and up to three panes per tab.

> Harf is an early-stage prototype. Arabic shaping and terminal behavior are under active development; compatibility with every interactive CLI is not guaranteed yet.

## Download

[Download Harf 0.5.2 for Apple silicon](https://github.com/siliconile/Harf/releases/download/v0.5.2/Harf-0.5.2-macOS-arm64.zip). Requires macOS 14 or later. Harf is ad-hoc signed and has not been notarized by Apple.

<p align="center">
  <img src="Assets/harf-preview.gif" width="720" alt="Harf terminal showing Arabic text and side-by-side panes">
</p>

### Homebrew

```sh
brew install --cask siliconile/tap/harf
```

If Homebrew reports an untrusted tap, trust just the Harf cask and retry the install:

```sh
brew tap siliconile/tap
brew trust --cask siliconile/tap/harf
brew install --cask siliconile/tap/harf
```

The cask verifies the archive checksum and clears the quarantine flag on the installed Harf app. Use `brew upgrade --cask harf` for Homebrew installations so Homebrew can track the installed version.

### Manual install

Download the ZIP above, extract it, and move `Harf.app` to Applications. If macOS blocks the first launch, open **System Settings → Privacy & Security → Open Anyway** after trying to launch Harf. You can also clear quarantine on the copy you downloaded from the official release:

```sh
xattr -dr com.apple.quarantine /Applications/Harf.app
```

Use the actual app path if you installed it elsewhere. This affects only that app.

## Run

Requires macOS 14 or later and a Swift 6.2+ toolchain. The first build fetches the pinned SwiftTerm dependency and the dependencies SwiftPM resolves for it. Harf disables SwiftTerm's non-Apple graphics trait to keep that download out of the macOS build.

```sh
swift test
Scripts/build-app.sh
open "$(swift build --configuration release --show-bin-path)/Harf.app"
```

The script creates a locally signed, arm64 app on Apple Silicon. To launch it directly from the current shell, run `swift run Harf`.

In Harf, run `sh /path/to/Harf/Scripts/demo.sh`. Try copying the mixed-direction lines into a text editor, typing Arabic and English at the shell prompt, and resizing to wrap the text. The standard Cmd+C and Cmd+V shortcuts operate on the selection and the shell. The shell retains its usual logical arrow-key behavior. SwiftTerm also understands DEC mode 1243 for applications that explicitly request visual arrow swapping.

## Updates

Harf checks GitHub Releases shortly after launch and once a day. Open **Harf → Check for Updates…** to check manually, or turn off **Automatically Check for Updates** in the same menu. Before installing, Harf verifies the release archive’s SHA-256 digest, bundle identifier, version and code signature. The update then replaces the current `Harf.app` and reopens it. If the app folder is not writable or verification fails, the installed app stays untouched and Harf offers the release page.

## Controls

| Action | Shortcut |
| --- | --- |
| New tab | ⌘T |
| Select tab by position | ⌘1–⌘9 |
| Next / previous tab | ⌃Tab / ⌃⇧Tab |
| Split right / down | ⌘D / ⌘⇧D |
| Focus the next pane | ⌘⌥→ |
| Zoom the focused pane / restore the split | ⌘⇧Return |
| Close focused pane, or its tab if it is the only pane | ⌘W |
| Close the whole tab | ⌘⇧W |
| Find in the focused pane | ⌘F |
| Next / previous match | ⌘G / ⌘⇧G |

The tab strip shares the title bar and is hidden when only one tab is open. Use ⌘T or **New Tab** in the context menu to show it. Click **+** or double-click empty space in the title bar to open a tab. Click **×** to close one. Tabs show the focused pane’s foreground command name while it runs and the current directory otherwise. Hover over a tab to see its full title and numbered shortcut. Right-click the tab to rename it. The blue dot marks unread output, including on tabs that are off-screen in the scrollable strip.

Use ⌘D to split the focused pane to the right and ⌘⇧D to split it below. The terminal context menu offers both actions. For a tall pane on the left and two stacked on the right, press ⌘D then ⌘⇧D. Drag the dividers to resize the panes. Closing a pane expands its neighbor. Each pane header has its own **×**, and the focused pane title uses the blue accent. New tabs and splits start in the focused shell's working directory. Press ⌘⇧Return to zoom the focused pane and press it again to restore the split. Harf asks before closing a session with a running job.

Right-click a pane for Copy, Paste, Find, split, and close actions. In terminal apps that handle mouse events, Option–right-click opens Harf’s menu. Drag files from Finder into a running pane to paste escaped absolute paths. The drop outline shows which pane will receive them. Drop a folder on Harf’s Dock icon to start a shell in that folder, or drop a file to start in its parent folder. Hold ⌘ and click a web link, or select a visible HTTPS or HTTP URL and choose **Open Selected Link**.

The search button opens Find in the focused pane. Escape closes the search field. Open the **gear** menu for **Background Notifications** and the experimental **Metal Renderer**. Notifications use macOS permission and cover background terminal bells and OSC 9 or 777 messages. Metal applies to the current app session. New launches use Core Graphics.

## Color schemes

Open **Harf → Color Schemes…** with `⌘,` or choose **Color Schemes…** from the **gear** menu. Apprentice is the default terminal palette. Built-in choices include Deus, Dracula, Everforest Dark, Iceberg Dark, Jellybeans, and Harf Classic. Edit a swatch to create a **Custom** scheme. You can change text, background, cursor, selection and all 16 ANSI colors. **Apply** saves your choice and updates open terminals and future sessions. Select **Apprentice** again to restore the default.

[Apprentice Default palette source](https://terminalcolors.com/themes/apprentice/default/)

Additional built-in palettes are based on the [Deus Default](https://terminalcolors.com/themes/deus/default/), [Dracula Default](https://terminalcolors.com/themes/dracula/default/), [Everforest Dark](https://terminalcolors.com/themes/everforest/dark/), [Iceberg Dark](https://terminalcolors.com/themes/iceberg/dark/), and [Jellybeans Default](https://terminalcolors.com/themes/jellybeans/default/) TerminalColors Ghostty exports.

## Design and limits

Harf embeds the MIT-licensed SwiftTerm 1.99.6 `LocalProcessTerminalView`. SwiftTerm owns the PTY, VT grid, keyboard and mouse input, scrollback, and rendering. Core Text determines BiDi order, and SwiftTerm applies contextual Arabic forms and lam-alef shaping. Cursor placement and mouse hit testing use visual cell positions while copied text stays in logical order. The prototype uses the default Core Graphics view, a steady block cursor, a 2,000-row scrollback limit, and rendering suspension while hidden.

See [Feasibility and measurements](FEASIBILITY.md) for the upstream comparison, test results, limits, and next steps. Harf is available under the [MIT License](LICENSE).

## Contributing

Bug reports, reproduction steps, and focused pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for the local build and review process.
