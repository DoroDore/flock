import AppKit
import SwiftUI

/// One card in the switcher: a single window, or a tiled pair.
struct SwitcherItem: Identifiable {
    /// One window shown on a card.
    struct Member {
        let window: TrackedWindow
        let icon: NSImage
        /// Window title, without Chrome's " - Google Chrome - Profile"
        /// suffix or a trailing " - App".
        let title: String
        /// A tag name, the Chrome profile, or the app.
        let subtitle: String
        let subtitleKind: WindowIdentity.SubtitleKind
        let tagColor: NSColor?
        /// The crane's colour: the tag or Chrome profile colour, else the
        /// app icon's own colour.
        let craneTint: NSColor

        var isDimmed: Bool { window.isMinimized || window.isAppHidden }
        /// Long titles with no spaces get one line, cut in the middle.
        var isSpaceless: Bool { WindowTitle.isSpaceless(title) }
        /// A colored chip always shows; plain text only if it adds something.
        var showsSubtitle: Bool { tagColor != nil || !WindowTitle.subtitleRepeatsTitle(subtitle, title: title) }
    }

    let entry: SwitcherEntry
    /// One member, or two for a pair (left first, as on screen).
    let members: [Member]
    /// Set for a parked item: choosing it brings it back from the perch.
    var perchID: PerchItem.ID? = nil

    var isPerched: Bool { perchID != nil }

    /// Each window has at most one card, so the focused window's ID is unique.
    var id: CGWindowID { entry.focusID }
    var isPair: Bool { members.count == 2 }
    var isDimmed: Bool { members.allSatisfy(\.isDimmed) }
}

/// What the panel shows. Published so SwiftUI redraws on change.
@MainActor
final class SwitcherModel: ObservableObject {
    @Published var items: [SwitcherItem] = []
    @Published var selectedIndex = 0
    /// The window under the pointer: a single card's window, or one half of
    /// a pair. Drives the hover plates only; it never changes the selection.
    @Published var hoveredWindow: CGWindowID?
}

/// Runs the switcher: turns hotkey actions into a selection, shows the
/// panel, and activates the chosen window.
@MainActor
final class SwitcherController {
    /// A quick Option-Tab-release switches without the panel ever appearing.
    /// The panel shows only if Option is still held after this long.
    private static let showDelay: TimeInterval = 0.12

    let hotkey: HotkeyTap
    /// The park shortcut was pressed.
    var onPark: (() -> Void)?
    /// The bring-back shortcut was pressed.
    var onRestoreLast: (() -> Void)?
    private let tracker: WindowTracker
    private let identity: WindowIdentity
    private let parker: Parker
    private let model = SwitcherModel()
    private lazy var panel = SwitcherPanel(model: model) { [weak self] index, windowID in
        self?.clicked(index, windowID: windowID)
    }

    private var selection: SwitcherSelection?
    private var pendingShow: DispatchWorkItem?
    private var clickMonitor: Any?
    private var localClickMonitor: Any?

    init(tracker: WindowTracker, identity: WindowIdentity, parker: Parker,
         shortcut: Shortcut, parkShortcut: Shortcut, restoreShortcut: Shortcut) {
        self.tracker = tracker
        self.identity = identity
        self.parker = parker
        hotkey = HotkeyTap(shortcut: shortcut, parkShortcut: parkShortcut, restoreShortcut: restoreShortcut)
        hotkey.onAction = { [weak self] action in self?.handle(action) }
    }

    func start() { hotkey.start() }

    func stop() {
        hotkey.stop()
        close()
    }

    // MARK: Actions

    private func handle(_ action: SwitcherKeyLogic.Action) {
        switch action {
        case let .begin(backward): begin(backward: backward)
        case let .cycle(backward): cycle(backward: backward)
        case .commit: commit()
        case .cancel: close()
        case .park: onPark?()
        case .restoreLast: onRestoreLast?()
        }
    }

    private func begin(backward: Bool) {
        // Make sure the window you're in right now is first, even if a focus
        // notification was missed.
        let frontmostKnown = tracker.refreshFrontmost()

        // Live windows first, then the perch (newest first). Parked windows
        // only show in the perch section.
        let parked = Set(parker.store.items.flatMap(\.windowIDs))
        let live = tracker.orderedWindows.map(\.id).filter { !parked.contains($0) }
        let entries = SwitcherEntry.build(mruOrder: live, pairs: tracker.pairs)
        let items = entries.compactMap(makeItem) + parker.store.items.reversed().compactMap(makePerchedItem)
        guard !items.isEmpty else {
            hotkey.resetState()
            return
        }
        // The first card is the window you're in, unless that window isn't
        // on a live card (it's parked, or wasn't tracked).
        let frontID = tracker.orderedWindows.first?.id
        let currentIsFirst = frontmostKnown && items.first.map {
            !$0.isPerched && frontID.map($0.entry.windowIDs.contains) == true
        } == true
        let selection = SwitcherSelection(count: items.count, backward: backward,
                                          currentIsFirst: currentIsFirst)
        self.selection = selection
        withTransaction(Transaction(animation: nil)) {
            model.items = items
            model.selectedIndex = selection.index
            model.hoveredWindow = nil
        }

        let show = DispatchWorkItem { [weak self] in self?.showPanel() }
        pendingShow = show
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay, execute: show)
    }

    private func cycle(backward: Bool) {
        guard var selection else { return }
        selection.move(backward: backward)
        self.selection = selection
        withTransaction(Transaction(animation: nil)) { model.selectedIndex = selection.index }
        // Pressing Tab again means you're browsing: show the panel now.
        showPanel()
    }

    /// - Parameter focusOverride: for a pair, which of its two windows
    ///   should end up focused (set when you click one half of the card).
    private func commit(focusOverride: CGWindowID? = nil) {
        guard let selection, selection.index < model.items.count else { return close() }
        let item = model.items[selection.index]
        close()
        WindowActivator.cancelPending()

        if let perchID = item.perchID {
            guard let parkedItem = parker.store.items.first(where: { $0.id == perchID }) else { return }
            let focus = focusOverride.flatMap { item.entry.windowIDs.contains($0) ? $0 : nil }
            parker.restore(parkedItem, focus: focus)
            return
        }

        switch item.entry {
        case let .single(id):
            guard let window = tracker.windows[id] else { return }
            WindowActivator.activate(window)
            tracker.noteActivated(id)

        case let .pair(target, partner, _, _):
            // Focus the window you clicked, else the one you used last.
            let focus = focusOverride.flatMap { item.entry.windowIDs.contains($0) ? $0 : nil } ?? target
            let other = focus == target ? partner : target
            guard let focusWindow = tracker.windows[focus] else { return }
            if let otherWindow = tracker.windows[other] {
                WindowActivator.activatePair(focus: focusWindow, partner: otherWindow)
                tracker.noteActivated(other)
            } else {
                WindowActivator.activate(focusWindow)
            }
            tracker.noteActivated(focus)
        }
    }

    private func clicked(_ index: Int, windowID: CGWindowID?) {
        guard selection != nil else { return }
        selection?.select(index)
        hotkey.resetState()
        commit(focusOverride: windowID)
    }

    private func close() {
        pendingShow?.cancel()
        pendingShow = nil
        selection = nil
        panel.hide()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        localClickMonitor = nil
    }

    private func showPanel() {
        pendingShow?.cancel()
        pendingShow = nil
        guard selection != nil, !panel.isVisible else { return }
        panel.show()
        // A click anywhere outside the panel cancels, like Cmd-Tab.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hotkey.resetState()
                self?.close()
            }
        }
        // The global monitor doesn't see clicks in Flock's own windows (the
        // perch): those cancel too.
        let switcherWindow = panel.window
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if event.window !== switcherWindow {
                MainActor.assumeIsolated {
                    self?.hotkey.resetState()
                    self?.close()
                }
            }
            return event
        }
    }

    // MARK: Items

    private func makeItem(_ entry: SwitcherEntry) -> SwitcherItem? {
        let members = entry.windowIDs.compactMap { tracker.windows[$0] }.map(makeMember)
        guard members.count == entry.windowIDs.count else { return nil }
        return SwitcherItem(entry: entry, members: members)
    }

    /// A perched item as a card. Its windows may not all be tracked yet
    /// (left over from the last run); only the ones that are show.
    private func makePerchedItem(_ item: PerchItem) -> SwitcherItem? {
        let windows = item.windowIDs.compactMap { tracker.windows[$0] }
        guard !windows.isEmpty else { return nil }
        let entry: SwitcherEntry
        if windows.count == 2 {
            let target = windows.contains { $0.id == item.focusID } ? item.focusID : windows[0].id
            let partner = windows.first { $0.id != target }!.id
            entry = .pair(target: target, partner: partner, left: windows[0].id, right: windows[1].id)
        } else {
            entry = .single(windows[0].id)
        }
        return SwitcherItem(entry: entry, members: windows.map(member), perchID: item.id)
    }

    private func makeMember(_ window: TrackedWindow) -> SwitcherItem.Member {
        member(for: window)
    }

    /// What a card (or a perch crane) shows for a window. Also used by the
    /// perch panel.
    func member(for window: TrackedWindow) -> SwitcherItem.Member {
        let identity = identity.describe(window)
        let title = WindowTitle.strippingAppSuffix(identity.title, appName: window.appName)
        let icon = NSRunningApplication(processIdentifier: window.pid)?.icon
            ?? NSWorkspace.shared.icon(for: .application)
        return SwitcherItem.Member(
            window: window,
            icon: icon,
            title: title.isEmpty ? window.appName : title,
            subtitle: identity.subtitle,
            subtitleKind: identity.subtitleKind,
            tagColor: identity.color,
            craneTint: identity.color ?? self.identity.iconTint(for: window, icon: icon)
        )
    }
}
