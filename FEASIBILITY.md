# Harf feasibility

Checked on 9 December 2026. Harf can reuse the native SwiftTerm view for the first prototype. Its tagged code covers the PTY and the Arabic rendering, selection and cursor path in the same package.

| Candidate | API, license and PTY | Rendering and cell mapping |
| --- | --- | --- |
| SwiftTerm 1.99.6 | MIT. A tagged Swift package with macOS `LocalProcessTerminalView`, `forkpty` on macOS, PTY resize, and background parsing. This is a pre-2.0 version line, so Harf pins the release. | Core Graphics and optional Metal. Logical VT cells with per-paragraph visual order determined via Core Text. SwiftTerm applies contextual Arabic forms, lam-alef, and mirroring. Cursor and mouse hit testing use the visual mapping, while selection and search read logical text. |
| Ghostty 1.4.0 and libghostty-vt 1.0.2 | MIT. The app and library release separately. The library promises stable C ABI across 1.x and ships an Apple XCFramework and Swift example. The library consumes PTY bytes and emits terminal replies via callbacks. An embedder owns child launch, PTY I/O, and lifecycle. | Ghostty’s macOS app uses Metal and Core Text. The library exposes dirty rows, cell styles, and cursor state for a renderer. The public render path leaves drawing and user hit testing to the embedder. Ghostty’s upstream BiDi issue remains open. |
| Ghostty community branches | MIT. The commandlinetips fork and malekpouri prototype inherit Ghostty’s app and PTY infrastructure. Their renderer changes are fork code. | The commandlinetips branch diverges from upstream. Its commits use FriBidi for UAX #9 and map logical coordinates to visual coordinates for the cursor and back to logical coordinates for selection highlighting. Malekpouri’s foundations branch and RFC describe UAX #9 work. Harf has no locally verified end-to-end mapping or maintenance baseline for either fork. |
| Zirq | KDE Kwi fork on Qt Quick and KDE Frameworks using libghostty-vt and a separate `PtyProcess`. Uses multiple licenses by file, including GPL and LGPL. Its `BidiLayout.h` declares LGPL alternatives. | Metal-accelerated app with explicit logical-to-visual and visual-to-logical maps in the Qt renderer. Its layout and PTY tests are useful references. Adopting the implementation would bring in Qt/KDE integration. |

- SwiftTerm sources for the [release](https://github.com/migueldeicaza/SwiftTerm/releases/tag/v1.99.6), [BiDi](https://github.com/migueldeicaza/SwiftTerm/blob/v1.99.6/Sources/SwiftTerm/Documentation.docc/BiDi.md), [local process](https://github.com/migueldeicaza/SwiftTerm/blob/v1.99.6/Sources/SwiftTerm/LocalProcess.swift), and [license](https://github.com/migueldeicaza/SwiftTerm/blob/v1.99.6/LICENSE).
- Ghostty sources for the [app release](https://ghostty.org/docs/install/release-notes/1-4-0), [library overview](https://lib.ghostty.org/vt/index.html), [ABI policy](https://lib.ghostty.org/vt/stability.html), [Swift integration](https://lib.ghostty.org/vt/installing.html), [render state](https://lib.ghostty.org/vt/first-terminal.html), and [upstream RTL issue](https://github.com/ghostty-org/ghostty/issues/1442).
- Community [commandlinetips fork](https://github.com/commandlinetips/ghostty), [malekpouri branch](https://github.com/malekpouri/ghostty/tree/bidi/p0-foundations), and [RFC](https://github.com/ghostty-org/ghostty/discussions/13598). Zirq [project](https://melashri.net/software/zirq/), [mapping](https://github.com/MohamedElashri/zirq/blob/main/libs/ghostty-qt-quick/src/BidiLayout.h), [PTY](https://github.com/MohamedElashri/zirq/blob/main/libs/kwi-terminal/src/process/PtyProcess.cpp), and [licenses](https://github.com/MohamedElashri/zirq/tree/main/LICENSES).

The main unknown is how the three AI TUIs update their own input and output regions. VT cursor coordinates remain logical. Applications that pre-reorder text, place glyphs at fixed cell coordinates, or supply their own selection overlay can disagree with the terminal’s visual order. Exercise each app with a wrapped mixed-language prompt, cursor movement and editing, split-style layouts, paste, copy, selection across wraps, and alternate-screen redraws. Check native Arabic input and marked text separately. Compare both renderers if a repeatable redraw workload shows Core Graphics is the bottleneck.

## Prototype 0.1 verification

MacBook Pro M5, 24 GB, macOS 27.2.1, Xcode 27.2 and Swift 6.4.2.

- Five Swift tests passed. They cover the shell environment, a Core Graphics render of mixed text with logical selection, the visual caret and mouse hit testing, a two-way UTF-8 exchange with a real `zsh` PTY including its size, and a VT alternate-screen redraw.
- The arm64 release app built, passed local signature verification, and ran a zsh login shell on `/dev/ttys000`. The window's PTY reported 30 rows × 98 columns. The shell ran the Arabic demo and the installed CLI version commands. Codex reported 0.175.0, Claude Code 2.1.326 and OpenCode 1.19.5. Their interactive interfaces and Arabic keyboard composition remain to be verified.
- The standard SwiftPM build uses SwiftTerm v1.99.6 at `2ac12e98beadedc67cd56e622285a38f369075b8`. Disabling its non-Apple graphics trait removes the unused PNG dependency and its transitive package from Harf's lockfile.

## Prototype 0.1 idle measurements

One release window per app with a zsh session and temporary shell configuration. Cursor blinking was disabled. Ghostty was configured for 97 columns × 29 rows. After four seconds of settling, `ps` sampled each app process once per second for 12 seconds. RSS is resident process memory. The table excludes the child shell, WindowServer and GPU memory. Disk usage comes from `du -sk`; Ghostty is a universal app with its full feature set and resources.

| Metric | Harf 0.1.0 arm64 | Ghostty 1.4.0 universal |
| --- | ---: | ---: |
| Bundle on disk | 5.68 MiB | 67.30 MiB |
| Idle RSS, median (range) | 90.6 (77.1–90.8) MiB | 114.7 (112.0–114.8) MiB |
| Idle CPU, median sample | 0.0% | 0.0% |
| App CPU time added during sampling | 0.00 s | 0.04 s |

The runtime baseline used the official mounted Ghostty image. Its executable SHA-256 matches `/Applications/Ghostty.app`, and both bundles have the same measured disk usage. This was one short idle run per app. Active redraw latency, sustained output throughput and memory under long scrollback remain unmeasured.

Harf adds no timer or polling loop. The PTY parser runs off the UI thread. During output and resizing, BiDi layout and redraw can add CPU work while scrollback and layout caches retain memory. The steady cursor avoids blink redraws, the view suspends rendering when hidden, and the 2,000-row cap trades long history for bounded storage. A larger history can be tested against an RSS budget. Switching to SwiftTerm’s existing Metal path would trade GPU setup and buffers for potentially cheaper high-volume redraws. Measure a representative TUI trace before changing the default.


## Harf 0.2 verification

On the same Mac, ten Swift tests passed. They include real PTY flow, tab activity and focus, split pane removal and child reaping, shell-safe file paths, logical Arabic search, plain and OSC 8 URL detection, and switching renderers while preserving the grid. The arm64 bundle built and passed code signature verification. System notification delivery depends on the user granting macOS permission and was not exercised in the automated test run.

| One idle window, Core Graphics | 0.1.0 | 0.2.0 |
| --- | ---: | ---: |
| App bundle on disk | 5.68 MiB | 6.07 MiB |
| Median app RSS | 82.77 MiB | 82.80 MiB |
| Median sampled CPU | 0.0% | 0.0% |

Each idle run used 12 one-second samples after four seconds of settling. The app process measurements exclude zsh, WindowServer and GPU allocations. The icon accounts for 127 KiB of the 408 KiB growth in the on-disk bundle.

Background tabs retain their PTY and scrollback. Their views detach from the window, and the first new output batch sets the unread indicator without repeated UI work. Closing a pane shuts down its renderer and drops the process owner so SwiftTerm can reap the child. Metal remains opt-in and is applied to the visible tab. Find uses SwiftTerm's existing find bar and closes when its tab is hidden.

For continuous output, instrumented builds held Core Graphics rendering enabled regardless of window occlusion. Both received 161,942 measured PTY bytes and completed 399 draws from the same mixed-script workload. The initial release-only trials lost foreground focus during the runs and were excluded from the draw-cost comparison.

| Continuous mixed-script output, one pane | 0.1.0 | 0.2.0 |
| --- | ---: | ---: |
| App CPU time for the workload | 2.35 s | 2.24 s |
| Median app RSS | 91.23 MiB | 93.73 MiB |

This is one controlled run per version. These numbers describe one active pane. Additional live panes and programs keep their own state and can increase CPU and RAM use.

## Harf 0.3 interface verification

Eleven Swift tests passed on the M5. The mouse-control integration test opens a tab by its plus button, splits and rotates two running panes without restarting their shells, closes a background tab by its own button, and checks the context menu and close target of the pane under the pointer. Notification banners still require a macOS permission test. The final arm64 app passed local code signature verification.

In a short run with one window and one idle zsh session per version, the 0.2 and 0.3 bundles measured 6.07 MiB and 6.15 MiB on disk. Median app RSS was 96.89 MiB and 96.56 MiB. The median sampled CPU was 1.35% and 1.55%. Samples fluctuated in both runs. The comparison used 12 one-second samples after a four-second settle and excludes shell, WindowServer and GPU memory.

The new chrome is native AppKit. No periodic UI work was added. Find debounces typing for 150 ms and skips continuous match counts. Split-pane headers use 28 points of terminal height to make focus and the close controls visible.

## Harf 0.4 tab behavior

Eleven Swift tests passed, including numbered shortcuts before and after closing a tab, hiding the strip when only one tab remains, and splitting from the context menu or shortcut. A separate macOS run used a live zsh session and observed the title sequence `/private/tmp` → `sleep` → `/private/tmp`. The release bundle built and passed code signature verification.

The bundle grew by 56 KiB on disk to 6.20 MiB. A local probe of 100 working-directory title reads took approximately 1.9 ms. In the app, one cancellable task samples the focused pane of each tab about once a second off the main thread while the tab strip is visible. It stops when the strip is hidden, the window is minimized, or Harf is hidden. The probe measures the lookup rather than the whole application.

## Harf 0.5.1 and Ghostty 1.4.0 runtime comparison

Measured on an Apple M5 MacBook Pro with 24 GiB RAM and macOS 27.2. Each app ran alone with one window and a verified 98 × 30 terminal grid. Harf used Core Graphics and Ghostty used its stock macOS renderer. Both ran the same PTY child: 16 seconds idle after an 18-second warm-up, then 6,000 lines of Arabic and English text with ANSI color over 20 seconds (462,000 input bytes in 200 paced batches). The window was visible and in front at both measurement checkpoints. Trials with different grid sizes or focus were excluded.

| App process metric | Harf 0.5.1 | Ghostty 1.4.0 |
| --- | ---: | ---: |
| Idle RSS, median | 88.5 MiB | 115.1 MiB |
| Idle CPU, average of one core | 0.00% | 0.25% |
| Output RSS, median | 95.8 MiB | 119.5 MiB |
| Output CPU, average of one core | 13.07% | 4.45% |
| CPU time during 20 seconds of output | 2.62 s | 0.89 s |

RSS was sampled twice a second. CPU is the change in cumulative app-process CPU time divided by elapsed wall time. The table averages the per-trial results for two valid Harf runs and one Ghostty run. Harf's two output runs measured 12.44–13.69% CPU and 95.6–96.1 MiB median RSS. Zero idle CPU is at the sampling tool's resolution. The figures exclude the workload process, WindowServer and GPU usage. This is a paced text output comparison with a short idle baseline, not a throughput or interactive TUI test.
