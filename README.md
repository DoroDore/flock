<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Flock's icon: a coral paper crane on cream paper">
</p>

<h1 align="center">Flock</h1>

<p align="center">
  A macOS menu bar window switcher where every window, and every tiled pair of
  windows, gets its own card. There's also a perch of paper cranes for windows
  you want out of the way for now.
</p>

![The Flock switcher over a Chrome and TextEdit tiled pair. The first card holds both windows of the pair; Finder, Preview, Maps and Calculator windows follow.](docs/images/switcher.png)

## What it does

- **Switch between windows, not apps.** Hold ⌥ and press Tab. Every window gets
  its own card, in most-recently-used order, so two Finder windows are two
  cards. A quick ⌥Tab flips between your last two windows.
- **Tiled pairs count as one.** Put two windows side by side (macOS tiling,
  Rectangle, or by hand) and Flock links them. The pair gets one card, and
  choosing it brings both windows forward together. Uneven splits like 60/40
  count too.
- **Tell Chrome profiles apart.** Windows from different Chrome profiles show
  the profile's name and color. You can also name and color-tag a single
  window, a Chrome profile or a whole app from the menu bar.
- **Park windows on the perch.** ⌃⌥P sends the window you're in (with its
  partner, if it's tiled) into the Dock, and a paper crane folds itself onto a
  branch under the menu bar. Click a crane to bring its window back, or
  press ⌃⌥⇧P to bring back the one you parked last. The perch hides itself over full-screen apps.
- **Light and quiet.** Flock only reacts to events, so nothing runs while
  it's idle. It needs only the Accessibility permission,
  never Screen Recording, so cards show app icons and titles rather than live
  thumbnails. It makes no sounds and doesn't use the network.

<p align="center">
  <img src="docs/images/perch.png" width="628" alt="The perch: a paper branch under the menu bar with four cranes, each with its app's icon hanging below it: Chrome, Finder, Messages and Spotify.">
</p>

## Download

Flock needs macOS 14 Sonoma or later on a Mac with Apple silicon.

1. Download **Flock-x.y.z.zip** from the
   [latest release](https://github.com/DoroDore/flock/releases/latest), unzip
   it, and move **Flock.app** to your Applications folder.
2. Open Flock. It isn't notarized by Apple yet, so macOS stops it and says it
   can't check it for malicious software. Close that message.
3. Within the next hour, go to **System Settings › Privacy & Security**, scroll
   down, and click **Open Anyway** next to the message about Flock. Click
   **Open** in the dialog that follows and enter your password (or use Touch
   ID).
4. Flock asks for the Accessibility permission and walks you through turning
   it on.

**Updating:** quit Flock, replace Flock.app with the new one, and open it.
macOS blocks each new download once, so do step 3 again. It also won't accept
the old Accessibility entry for a new build, even though its switch still
shows on: in **System Settings › Privacy & Security › Accessibility**, select
Flock, click **−** to remove it, then open Flock and turn it on again when it
asks.

## Build from source

You'll need Xcode 16 or later and
[XcodeGen](https://github.com/yonaskolb/XcodeGen), which generates the Xcode
project.

```bash
brew install xcodegen
git clone https://github.com/DoroDore/flock.git
cd flock
scripts/install.sh
```

`install.sh` builds a Release copy, installs it as `/Applications/Flock.app`
and opens it. Flock then walks you through turning it on in **System Settings ›
Privacy & Security › Accessibility**.

`install.sh` builds with `/Applications/Xcode.app`, whatever `xcode-select`
says. To use another Xcode (a beta, say), set `DEVELOPER_DIR` to its
`Contents/Developer` folder first.

### Signing and the Accessibility permission

Out of the box Flock is signed ad hoc, so you don't need an Apple developer
account. The catch is that macOS ties the Accessibility permission to an
ad-hoc build's exact binary: after you rebuild, remove Flock from System
Settings › Privacy & Security › Accessibility with **−** (switching it off and
on isn't enough), then turn it on again when Flock asks.

To keep the permission across rebuilds, sign with your own Apple Development
certificate (a free Apple ID works). Sign in with your Apple ID in **Xcode ›
Settings › Accounts** (that creates the certificate), then:

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
# then put your team ID in Config/Local.xcconfig
```

`Config/Local.xcconfig` is gitignored.

## Using Flock

| Shortcut | What it does |
| --- | --- |
| ⌥Tab | Open the switcher, or move to the next card |
| ⌥⇧Tab | Open the switcher at the oldest window, or move to the previous card |
| ⌃⌥P | Park the window you're in (and its tiled partner) on the perch |
| ⌃⌥⇧P | Bring back the window you parked most recently |

You can change all of these in Settings. Flock leaves ⌘Tab alone.

**In the switcher:**
- Release ⌥ to switch, press Return to switch right away, or press Esc to cancel.
- Tab, ⇧Tab, ← and → move the selection.
- Click a card to switch to it. On a pair's card, click either half to choose
  which window gets focus.
- Minimized windows and windows of hidden apps are dimmed, and parked windows
  are listed at the end under **Perched**.
- The switcher opens on the display under the pointer.

**On the perch:**
- Click a crane to bring its window back. Right-click it for more choices,
  such as which half of a pair to focus, or bringing everything back.
- Hover over a crane to see which window it is.
- When there are more cranes than fit, the oldest fold into a **+N** tag; click
  it for a menu.
- A parked window also comes back if you go to it some other way: from the
  Dock, with ⌘Tab, or from the app's Window menu.
- Quitting Flock puts every parked window back.

**From the menu bar crane:** park or bring back windows, tag a window (name and
color, for one window, a Chrome profile or a whole app), open Settings, or quit.

<p align="center">
  <img src="docs/images/settings.png" width="460" alt="Flock Settings: shortcut fields for the window switcher, Park window and Bring back last parked, and an Open Flock at login checkbox.">
</p>

Settings also has **Open Flock at login**, which works for the copy installed
in `/Applications`.

## How it works

- **Windows** are found and watched through the Accessibility API: one
  observer per app for windows opening, closing, moving, resizing, minimizing
  and changing title, plus `NSWorkspace` notifications for apps. A single
  keyboard event tap catches the shortcuts.
- **Pairs** are worked out from geometry alone. Two windows pair when they're
  on the same display, both full height, one against the left edge and one
  against the right, with at most a small gap between them.
- **Chrome profiles** are read from the suffix Chrome adds to window titles when
  you have more than one profile, matched against the profile names and colors
  in Chrome's `Local State` file. Flock only reads that file.
- **Parking** minimizes the window without the Dock's minimize animation: its app
  is hidden for a few hundredths of a second while it minimizes. If an app
  won't hide, the window is tucked into a screen corner instead.
- **Private APIs** (read-only, and none needs SIP turned off):
  `_AXUIElementGetWindow` turns an Accessibility window into a window ID, as
  AltTab, yabai and Rectangle do. SkyLight's Space type lookup tells the perch
  when a full-screen app is showing. These, and the Accessibility API itself
  (which doesn't work in the App Sandbox), are why Flock can't be in the Mac
  App Store.

### What Flock stores

Everything stays on your Mac, in `~/Library/Application Support/Flock/`:

- `perch.json`: the windows on the perch (their titles, apps and where they
  were), so they can be put back even after a crash.
- `tags.json`: your names and colors.

Shortcuts are kept in Flock's preferences. The Debug menu's dumps, written only
when you ask for one, go to `~/Library/Logs/Flock/`.

### Limitations

- Most apps only report windows on the current Space, so windows on Spaces you
  haven't visited since Flock started may be missing until you visit them.
- The perch lives on the main display (the one with the menu bar).
- Full-screen windows can't be parked.
- While a window parks, the rest of its app's windows blink out for a moment.
- Chrome profile detection works with Google Chrome (stable, Beta, Dev and
  Canary), not other Chromium browsers.

## Development

```bash
xcodegen generate
open Flock.xcodeproj
```

Run the tests with:

```bash
xcodebuild -project Flock.xcodeproj -scheme Flock test
```

The tests cover the logic that doesn't need a running app: pair detection,
shortcut handling, Chrome title parsing, tags and perch layout.

- Quit the installed Flock before running a build from Xcode. Two copies would
  both grab ⌥Tab.
- The menu bar crane's **Debug** menu lists every window Flock tracks and can
  dump the Accessibility tree of the frontmost window, which helps with apps
  that behave oddly.
- Debug builds started with `FLOCK_SCREENSHOT_MODE=1` ignore every window that
  was already open, so screenshots show only windows you open afterwards. Add
  `FLOCK_SCREENSHOT_KEEP_APPS=<bundle IDs, comma-separated>` to keep some
  apps' existing windows.
- `scripts/release.sh` builds the download (`build/dist/Flock-<version>.zip`,
  signed ad hoc and stripped). With `--publish` it also tags the version from
  `project.yml` and creates the GitHub release.
- `scripts/render-app-icon.swift` redraws the app icon from the same crane art
  the app uses.
- [docs/DESIGN.md](docs/DESIGN.md) has the design notes: the architecture, and
  why parking works the way it does.

## License

[MIT](LICENSE)
