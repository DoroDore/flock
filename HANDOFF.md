I want to build Flock, a native macOS menu bar app. The spec and the decisions
made so far are below. Read all of it, confirm the open questions at the end
with me, then build Phase 1 only and stop.

# Spec

Flock is a window switcher where the units of switching are single windows and
tiled window pairs. It also has a "perch": you park windows there and they show
as small paper cranes near the top-right of the screen.

## Constraints
- Swift, AppKit plus SwiftUI where it fits. No Electron, no web views.
- macOS 14+, Apple silicon only.
- Menu bar only (LSUIElement), no Dock icon.
- Very low idle CPU and memory. Event-driven (AXObserver, NSWorkspace
  notifications, a CGEventTap), no polling loops.
- Accessibility permission only. Never require Screen Recording: use app icons
  and window titles, not live thumbnails.
- No sound anywhere.
- I also run Vorssaint, which has its own app switcher. Make the switcher
  shortcut configurable and default it to Option-Tab, not Cmd-Tab.

## Features
1. Window-level switcher. Hold Option and press Tab to cycle, release Option
   to switch. Shift-Tab goes backward, Esc cancels. Each window gets its own
   card, in most-recently-used order. Windows of the same app are separate
   entries. I use two Chrome profiles, and each profile's windows must show up
   separately. From the menu bar I can name and color-tag a window or profile
   once, and that is saved.
2. Tiled pairs. Detect pairs from geometry: two windows on the same display,
   each roughly half of that screen's visibleFrame width, same height, sharing
   an edge, with a tolerance for macOS's tiling gap. Watch move/resize events
   with AXObserver. Link when the geometry matches, unlink when either window
   leaves it. A pair is ONE card in the switcher, showing both app icons.
   Selecting a pair raises the partner window first, then the target, so both
   come forward and focus lands on the selected one. AX coordinates have a
   top-left origin across all displays; NSScreen has a bottom-left origin.
   Convert carefully and handle multiple displays.
3. The perch. A configurable shortcut parks the frontmost window, or the whole
   pair if the window is in one. Parked items are small crane icons in a row
   near the top-right, just below the menu bar, in a transparent always-on-top
   panel that lets clicks through except on the cranes. Clicking a crane puts
   the window(s) back at their exact previous frame and re-forms the pair if
   there was one. Each crane gets a subtle tint: Chrome cranes use the
   profile's color tag, others use a color taken from the app icon. Parked
   windows also show in the switcher as a dimmer row.
4. Polish, done last. When a window parks, its crane appears with a short
   folding animation; restoring plays it in reverse. Core Animation, subtle,
   under ~400ms.

## Phases
Stop after each phase so I can build and test, and tell me exactly what to check.
1. Menu bar shell, Accessibility permission onboarding, and a debug menu that
   lists all windows and logs "pair detected: A + B" when I tile two windows.
2. The switcher with individual windows.
3. Pairs in the switcher.
4. The perch with plain icons.
5. Crane art and the folding animation.

Keep the code clean and commented. I'm comfortable with code but newer to
macOS internals.

# Decisions and findings so far

## Architecture
```
Flock/
  App/         FlockApp.swift, AppDelegate.swift, StatusMenu.swift
  AX/          AXElement.swift (wrapper over AXUIElement), AXObserverHub.swift
  Model/       WindowTracker.swift (window list, MRU order), TrackedWindow.swift
  Geometry/    ScreenGeometry.swift (AX top-left <-> NSScreen bottom-left, multi-display)
  Pairs/       PairDetector.swift (pure function: window frames + screens -> pairs; unit-tested)
  Identity/    ChromeProfileResolver.swift, TagStore.swift (names/colors, saved to disk)
  Switcher/    HotkeyTap.swift, SwitcherController.swift, SwitcherPanel.swift (SwiftUI cards)
  Activation/  WindowActivator.swift (raise or focus a window or pair)
  Perch/       Parker.swift, PerchStore.swift, PerchPanel.swift, CraneView.swift
  Onboarding/  PermissionView.swift
  Settings/    SettingsView.swift, ShortcutRecorder.swift
  Debug/       DebugMenu.swift
```
- Events: NSWorkspace notifications for apps launching, quitting, activating,
  hiding and unhiding. One AXObserver per app for window created, destroyed,
  moved, resized, minimized, title changed and focus changed. One CGEventTap
  for the keyboard (Accessibility covers it); re-enable it if macOS disables it
  for timing out.
- Permission grant: listen for the `com.apple.accessibility.api` distributed
  notification and re-check trust then. Don't poll.
- Move/resize events fire constantly during a drag. Wait ~150ms after the last
  one before re-checking pairs (a debounce, not a polling loop).
- Window IDs come from the private `_AXUIElementGetWindow`. AltTab, yabai and
  Rectangle all use it.
- Project: XcodeGen (`project.yml`, then `xcodegen generate`). No third-party
  packages; write a small shortcut recorder.
- Sign with my Apple Development identity. With ad-hoc signing the
  Accessibility grant resets on every rebuild.

## Chrome profiles (not settled; check empirically in Phase 1)
- Ruled out: the process ID (every profile runs in one Chrome process),
  CGWindowList window names (need Screen Recording), AppleScript (no profile
  property, and it needs Automation permission).
- Candidates, best first:
  1. The profile (avatar) button in each window's toolbar. Its AX description
     likely includes the profile name; find it with a depth-limited AX walk.
     Risk: it may need Chrome's accessibility mode (AXManualAccessibility or
     AXEnhancedUserInterface), which costs Chrome CPU and memory.
  2. A profile-name suffix on the window title. Sources disagree on whether
     Chrome on macOS adds one, and page titles can contain " - " anyway.
  3. `~/Library/Application Support/Google/Chrome/Local State` lists profile
     names and colors (profile.info_cache). It can't map windows to profiles,
     but it can fill the tag picker and give default colors.
- Phase 1 needs a debug item, "Dump AX tree of frontmost window". I'll run it on
  a window from each profile and we'll choose based on what my Chrome exposes.
  Save tags per profile, because Chrome window IDs change on every restart.

## Parking
- Minimize: Dock animation that can't be disabled, takes Dock space, most robust.
- Hide app: no animation, but it hides all of that app's windows.
- Move to a screen corner (what AeroSpace does): no animation and instant. A
  few pixels stay visible, because macOS won't put a window fully off-screen,
  and windows can only go below a display, not above. A crash would strand
  windows.
- Private SkyLight / Spaces APIs need SIP disabled. No.
- Decision: corner by default. Fall back to hide or minimize for windows that
  refuse to move or are full screen. Save parked frames to disk, add a
  "Restore all" menu item, and restore automatically on launch and on quit.
- Revised 2026-12-07: every parked window is minimized, without the Dock
  animation (its app is hidden for a few hundredths of a second while it
  minimizes), and comes back up out of the Dock. Corners are only the
  fallback for a window that won't minimize. Corner-tucking and hiding
  apps brought some windows back from the side and others from the Dock,
  which felt inconsistent, and corner windows showed in Mission Control.
  (A version where perching left windows in place, as shortcuts, was tried
  and rolled back.)

## Installing and running
- `scripts/install.sh` builds Release and installs `/Applications/Flock.app`,
  quitting whichever Flock is running first (that puts parked windows back).
  The installed copy is the everyday one, and the only one Settings lets
  open at login (`SMAppService`).
- Debug builds stay in `build/`. Quit the installed Flock before running one:
  two copies would both grab ⌥Tab. Both are signed with the same identity,
  so the Accessibility grant carries over between them.
- Shortcuts: ⌥Tab switches, ⌃⌥P parks, ⌃⌥⇧P brings back the last parked
  window. All three can be changed in Settings.

## Risks
- Focus rules since macOS 14 can stop a background app from bringing another
  app to the front. Start with public APIs (AXRaise, set kAXMain, then
  NSRunningApplication.activate()). Fall back to the private SkyLight calls
  AltTab uses only if focus proves flaky. Raising a pair may flash briefly.
- Native tiling arrived in macOS 15. Geometric detection still works on 14
  with tools like Rectangle.

# Open questions (ask me before coding)
1. On macOS 15+ the divider between tiled windows can be dragged, so a pair may
   be 60/40. Proposed: link any two full-height windows on the same display
   that share an edge and together span its visibleFrame width, not strictly
   halves.
2. OK with XcodeGen, no third-party packages, and signing with my Apple
   Development identity?
3. OK with corner-parking as the default?
