# Harf

Harf is Siliconile’s native macOS terminal experiment for Arabic and mixed-direction work in Codex, Claude Code, and OpenCode. It runs local login shells in native AppKit windows, with tabs and up to three panes per tab.

> Harf is an early-stage prototype. Arabic shaping and terminal behavior are under active development; compatibility with every interactive CLI is not guaranteed yet.

## Download

[Download Harf 0.6.0 for Apple silicon](https://github.com/siliconile/Harf/releases/download/v0.6.0/Harf-0.6.0-macOS-arm64.zip). Requires macOS 14 or later. Harf is ad-hoc signed and has not been notarized by Apple.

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

Requires macOS 14 or later and a Swift 6.2+ toolchain. The first build fetches the pinned SwiftTerm and TOMLDecoder packages and their SwiftPM dependencies. Harf disables SwiftTerm's non-Apple graphics trait to keep that download out of the macOS build.

```sh
swift test
Scripts/build-app.sh
open "$(swift build --configuration release --show-bin-path)/Harf.app"
```

The script creates a locally signed, arm64 app on Apple Silicon. To launch it directly from the current shell, run `swift run Harf`.

In Harf, run `sh /path/to/Harf/Scripts/demo.sh`. Try copying the mixed-direction lines into a text editor, typing Arabic and English at the shell prompt, and resizing to wrap the text. The standard Cmd+C and Cmd+V shortcuts operate on the selection and the shell. Harf ignores terminal requests to read or write the macOS clipboard (OSC 52). Use ⌘C and ⌘V for manual transfers. Individual OSC messages are limited to 8 MiB, so large inline images may be skipped. The shell retains its usual logical arrow-key behavior. SwiftTerm also understands DEC mode 1243 for applications that explicitly request visual arrow swapping.

## Shell integration

New tabs and panes load bundled hooks for zsh, Bash and fish. They report the working directory (OSC 7) and mark prompts, command output and completion (OSC 133). Harf leaves your startup files untouched. To disable these hooks, launch Harf with `HARF_SHELL_INTEGRATION=0` in its environment. Native shell features such as fish’s own prompt markers remain active.

zsh restores your original `ZDOTDIR` before reading user startup files. Bash uses a one-time `PROMPT_COMMAND` entry. A profile that replaces it or a pre-existing DEBUG trap can prevent integration. Other shells still launch normally. Tab titles and close confirmations continue to use local process information.

Harf shows the current command status in the title bar for the active pane, even with multiple tabs, and in split pane headers. Hover over a background tab for its focused pane’s status. A check mark means exit code zero. Other codes appear as **Exit N**. **Finished** means no valid code was reported. Elapsed time measures the interval between shell markers, so very short commands can appear as **<1ms**. Programs can also emit these markers, so they are informational.

The 12-point gutter marks completed commands with selectable output. A green dot means success, a red square means failure, and a hollow circle means the exit code is unknown. Click to select the output or ⌘-click to copy it. Each pane keeps up to 128 prompt positions and exit codes in memory, without duplicating command text or output. Marks disappear in the alternate screen and are reset when the column count changes because wrapped rows can move. Rapid batches that scroll before Harf receives the prompt can leave gaps.

Once a shell reports a prompt, Harf caches the locally verified title and pauses periodic lookups for that pane. Running commands and sessions without markers keep the existing title refresh behavior.

Run `python3 Tests/shell_integration.py` with Python 3.11+ to check the hooks in isolated interactive shells. The test skips shells missing from PATH.

## TOML configuration

Choose **Harf → Open Configuration File…** to create a commented template if needed and open it in the default app. Harf uses `~/.config/harf/harf.toml`, or `$XDG_CONFIG_HOME/harf/harf.toml` when the environment variable is an absolute path. The commands are also available in the command palette.

**Harf → Live Config Reload** is on by default. Harf reads the file at launch and applies changes across windows after 300 ms without another save. It uses macOS file events and handles editors that replace the file. If Settings is open, Harf waits until you apply or cancel your edits, then reads the latest file. Turn off Live Config Reload for manual control with **Harf → Reload Configuration**. Turning it back on also loads edits made while it was off.

Each key overrides just that control in Settings. Removing a key restores its previous GUI value on reload. Deleting the file restores all GUI values. Harf never rewrites your edits or comments. If a save fails validation, hover over **⚠ harf.toml** in the title bar for details. A valid save clears the warning.

```toml
[font]
family = "Menlo"
arabic_family = "Geeza Pro"
size = 15
line_height = 1.2

[window]
opacity = 0.95
blur = true
padding = 12

[terminal]
scrollback = 10_000
cursor = "steadyBlock"
renderer = "auto"

[arabic]
bidi = true
direction = "auto"
```

- Use installed family names. The primary font must be monospaced and the fallback must have Arabic glyphs. Font size is an integer from 8 to 36. Line height ranges from 1.0 to 1.5 in steps of 0.1.
- Opacity ranges from 0.50 to 1.00 in steps of 0.05. Padding is an integer from 0 to 48 points around the terminal area.
- Scrollback accepts 0, 500, 1,000, 2,000, 5,000, 10,000 or 20,000 lines. **Reducing it can immediately discard older lines.**
- Cursor names are `steadyBlock`, `blinkBlock`, `steadyBar`, `blinkBar`, `steadyUnderline` and `blinkUnderline`. The renderer accepts `auto` (currently Core Graphics), `core_graphics` and `metal` (experimental).
- `bidi = false` displays cells in logical left-to-right order. Initial direction (`auto`, `ltr` or `rtl`) applies to newly created panes. Terminal programs can change it. SwiftTerm handles contextual Arabic shaping and has no separate off switch.

Use UTF-8 and keep the file within 64 KiB. A syntax error, unknown setting or invalid value rejects the entire file. Harf reports the problem and keeps the current settings on reload, or uses the GUI settings on startup. Reloading keeps the current shell processes alive.

## Quick Terminal

While Harf is running, press **⌃⌥Space** (Control–Option–Space) from any app or choose **View → Toggle Quick Terminal**. A floating terminal opens across the top of the display under the pointer. Press the shortcut again to hide it and return to the previous app. The slide respects Reduce Motion.

In **Settings → General → Quick Terminal shortcut**, choose Space, Return or the backtick key with Control and Option, or select **Off** to release the global shortcut. The menu and command palette still work. If another app owns the shortcut, choose an alternative.

The first toggle starts a shell. Hiding keeps tabs, splits, scrollback and running jobs alive, even after you close the last regular window. Closing Quick Terminal ends its sessions. Automatic restore excludes it. To save its layout as a regular window, use **Workspaces → Save Current Window…** while it is active. **Save All Windows…** includes Quick Terminal only when visible.

## Windows and session restore

Use **File → New Window** (⌘N) to start a fresh shell in the focused pane’s local directory. Each window has independent tabs, splits and focus. Menu actions follow the active window. Fonts, font zoom, colors, keyboard shortcuts and terminal preferences are shared. Closing a window ends only its sessions. Quit with ⌘Q to save all open windows together.

**Harf → Restore Session on Launch** is on by default and also available in the gear menu. On normal quit, Harf saves each open window’s size and position, tab order, custom names, local shell directories, split orientations and proportions, focus and pane zoom in macOS preferences. Closing the last window saves that window alone. Turning the option off deletes the saved layout immediately. A crash or force quit can leave the previous save in place.

Harf fits each window to the available screen area and centers it on the primary display if the saved position is off-screen. Quitting in full screen restores the previous windowed frame.

On launch, only the selected tab of each window starts fresh shells. Other tabs start theirs on first selection. Missing or inaccessible directories fall back to your home folder. Opening files or folders from Finder adds their tabs to the restored workspace. Harf does not restore running processes, replay commands or save scrollback or command history with the layout. Normal shell startup files still run.

### Named workspaces

Use **Workspaces → Save Current Window…** for a single project or **Save All Windows…** for a multi-window layout. Enter a name in Arabic or any other language. Saving under an existing name asks before replacing the saved layout.

Choose **Workspaces → [name] → Open in New Windows** to open a fresh copy alongside your running sessions. The same layout and directory rules as session restore apply. Background tabs start shells on first selection. Changes to open windows only update a named workspace when you save it again.

Use **Rename…** or **Delete…** in the workspace submenu to manage saved layouts. Named workspaces keep local paths and custom tab titles in macOS preferences even when **Restore Session on Launch** is off. Deleting a saved layout leaves open windows running.

## Updates

Harf checks GitHub Releases shortly after launch and once a day. Open **Harf → Check for Updates…** to check manually, or turn off **Automatically Check for Updates** in the same menu. Before installing, Harf verifies the release archive’s SHA-256 digest, bundle identifier, version and code signature. These checks rely on the GitHub release and its digest. The ad-hoc signature does not authenticate the publisher. If commands are still running after verification, Harf asks before quitting. The update then replaces the current `Harf.app` and reopens it. If the app folder is not writable or verification fails, the installed app stays untouched and Harf offers the release page.

## Controls

Open **Harf → Keyboard Shortcuts…** or use the gear menu. Click a binding, then press ⌘ with a letter, digit, arrow or Return. You can include Shift, Option or Control. Escape stops recording. Harf checks for duplicate bindings and reserves standard shortcuts including copy, paste, quit and numbered tabs. **Apply** updates open tabs and saves your changes. **Restore Defaults** resets the draft, and **Cancel** discards edits. The table below shows the defaults.

| Action | Shortcut |
| --- | --- |
| Command palette | ⌘⇧P |
| New window | ⌘N |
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
| Search command history | ⌘⇧R |
| Previous / next command | ⌘⌥↑ / ⌘⌥↓ |
| Copy latest command output | ⌘⇧C |

Open **View → Command Palette…** (⌘⇧P) to search available Harf actions, settings and named workspaces. Try `split right`, `تقسيم يمين`, `إعدادات` or a saved workspace name. Search terms can appear in any order. Use ↑/↓ to select, Return or double-click to run, and Escape to cancel. The palette runs app actions only. If a previous shortcut already uses ⌘⇧P, check **Keyboard Shortcuts…** for the assigned alternative.

Use **Terminal → Command History…** (⌘⇧R) to search the focused pane’s completed commands, newest first. Choose with ↑/↓. Return or double-click inserts the selected text at the shell cursor without submitting it. Review the line before running it. Copy sends it to the clipboard. Clear History clears only Harf’s list for this pane. The shell maintains its own history separately.

Harf keeps up to 200 reported single-line commands (2,048 UTF-8 bytes each) per pane in memory until the pane closes. Commands starting with whitespace and lines with control characters are skipped when reported that way. Shells can omit or normalize commands, and programs can forge reports. Arguments can contain secrets. Launch Harf with `HARF_COMMAND_HISTORY=0` to disable collection and search.

Use **Terminal → Previous Command** and **Next Command** or the pane context menu to move through retained shell prompts. Harf selects the output when available. Use ⌘C to copy that selection, or ⌘⇧C to copy the newest output directly, skipping commands without output. Navigation within the live screen skips prompts without output. These actions rely on OSC 133 markers in scrollback and are unavailable in alternate-screen applications.

The tab strip shares the title bar and is hidden when only one tab is open. Use ⌘T or **New Tab** in the context menu to show it. Click **+** or double-click empty space in the title bar to open a tab. Click **×** to close one. Tabs show the focused pane’s foreground command name while it runs and the current directory otherwise. Hover over a tab to see its full title and numbered shortcut. Right-click the tab to rename it. The blue dot marks unread output, including on tabs that are off-screen in the scrollable strip.

Drag a tab along the title bar to reorder it or onto another Harf title bar to move it. The blue line shows where it will land. Drag outside all Harf windows or right-click and choose **Move Tab to New Window** to detach it. Press Escape to cancel a drag. To merge a single-tab window into another window, hold ⌥ and drag empty title-bar space onto the other title bar. Moving a tab keeps its panes and running processes together.

Use ⌘D to split the focused pane to the right and ⌘⇧D to split it below. The terminal context menu offers both actions. For a tall pane on the left and two stacked on the right, press ⌘D then ⌘⇧D. Drag the dividers to resize the panes. Closing a pane expands its neighbor. Each pane header has its own **×**, and the focused pane title uses the blue accent. New tabs and splits start in the focused shell's working directory. Press ⌘⇧Return to zoom the focused pane and press it again to restore the split. Harf asks before closing a session with a running job.

Right-click a pane for Copy, Paste, Find, split, and close actions. In terminal apps that handle mouse events, Option–right-click opens Harf’s menu. Drag files from Finder into a running pane to paste escaped absolute paths. The drop outline shows which pane will receive them. Drop a folder on Harf’s Dock icon to start a shell in that folder, or drop a file to start in its parent folder. Hold ⌘ and click a web link, or select a visible HTTPS or HTTP URL and choose **Open Selected Link**.

⌘-click a detected local path such as `Sources/Harf/Harf.swift:42:8` to open line 42, column 8. Harf resolves relative paths against the pane’s current shell directory, even for older output. For text files and source locations it tries Visual Studio Code first, then Cursor. If neither is installed, macOS opens the file without the position. Folders and other files use their usual macOS handler. SwiftTerm’s file restrictions still apply, including blocks on executables and scripts. Explicit OSC 8 links keep their normal handling.

The search button opens Find in the focused pane. A “No matches” label appears when the search returns nothing. Escape closes the search field. Open the **gear** menu for **Background Notifications** and the experimental **Metal Renderer**. Notifications require macOS permission. They cover background terminal bells, OSC 9 or 777 messages and commands that run for at least 10 seconds and finish in a background tab, a pane hidden by zoom or an inactive window. Command alerts show the tab and pane numbers, result and elapsed time. They omit command text and output. Harf limits notifications to one every three seconds. Harf remembers the renderer selected in Settings or either menu. Core Graphics is the default and the fallback if Metal fails to initialize.

## Settings and fonts

Open **Harf → Settings…** with `⌘,` or use the gear menu. Switch sections without losing pending edits. **Apply** saves changes across all sections and **Cancel** discards them.

- **General** controls session restore, background notifications and automatic update checks.
- **Appearance** includes fonts, line height, a live preview, background opacity and blur.
- **Terminal** controls the cursor, scrollback limit and renderer.
- **Shortcuts** lets you record key combinations or restore the defaults. **Harf → Keyboard Shortcuts…** opens this section directly.

In **Appearance**, choose an installed fixed-pitch font, size (8–36 pt), line height (100–150%) and an optional Arabic fallback. SwiftTerm uses the primary font first and consults the fallback for missing glyphs. The preview runs without a shell. **Apply** saves the settings and updates open and future panes. **Reset Fonts** restores the 14 pt system monospaced font, automatic fallback and 100% line height in the preview.

**Background opacity** sets the default terminal background from 50% to 100% in 5% steps. At less than 100%, **Blur behind window** adds a macOS blur effect. Text, the cursor, selections, explicit cell backgrounds and tab headers stay opaque. The defaults are 100% and blur off. The macOS accessibility setting **Reduce transparency** temporarily forces an opaque background without changing your saved preferences.

**Cursor** offers block, underline and bar shapes, each steady or blinking. Terminal programs can override the selected style. **Scrollback** sets a per-pane limit of 500, 1,000, 2,000, 5,000, 10,000 or 20,000 lines, or **Off**. Applying a lower limit immediately discards older lines beyond that limit in open panes. Raising it later cannot recover them. Command History is separate.

Use **View → Zoom In** (`⌘+` or `⌘=`), **Zoom Out** (`⌘-`) and **Actual Size** (`⌘0`). Zoom applies to all tabs for this launch. Changing saved fonts resets zoom.

## Color schemes

Open **Harf → Color Schemes…** or choose **Color Schemes…** from the **gear** menu. Apprentice is the default terminal palette. Built-in choices include Deus, Dracula, Everforest Dark, Iceberg Dark, Jellybeans, and Harf Classic. Edit a swatch to create a **Custom** scheme. You can change text, background, cursor, selection and all 16 ANSI colors. **Apply** saves your choice and updates open terminals and future sessions. Select **Apprentice** again to restore the default.

[Apprentice Default palette source](https://terminalcolors.com/themes/apprentice/default/)

Additional built-in palettes are based on the [Deus Default](https://terminalcolors.com/themes/deus/default/), [Dracula Default](https://terminalcolors.com/themes/dracula/default/), [Everforest Dark](https://terminalcolors.com/themes/everforest/dark/), [Iceberg Dark](https://terminalcolors.com/themes/iceberg/dark/), and [Jellybeans Default](https://terminalcolors.com/themes/jellybeans/default/) TerminalColors Ghostty exports.

## Design and limits

Harf embeds the MIT-licensed SwiftTerm 1.99.6 `LocalProcessTerminalView`. SwiftTerm owns the PTY, VT grid, keyboard and mouse input, scrollback, and rendering. Core Text determines BiDi order, and SwiftTerm applies contextual Arabic forms and lam-alef shaping. Cursor placement and mouse hit testing use visual cell positions while copied text stays in logical order. The defaults are Core Graphics, a steady block cursor and a 2,000-row scrollback limit. Rendering pauses while hidden.

See [Feasibility and measurements](FEASIBILITY.md) for the upstream comparison, test results, limits, and next steps. Harf is available under the [MIT License](LICENSE).

## Contributing

Bug reports, reproduction steps, and focused pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for the local build and review process.
