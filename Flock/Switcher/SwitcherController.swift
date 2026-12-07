import AppKit

/// One card in the switcher.
struct SwitcherItem: Identifiable {
    let id: CGWindowID
    let window: TrackedWindow
    let icon: NSImage
    /// Window title, without Chrome's " - Google Chrome - Profile" suffix.
    let title: String
    /// The line under the title: a tag name, the Chrome profile, or the app.
    let subtitle: String
    let tagColor: NSColor?
}

/// What the panel shows. Published so SwiftUI redraws on change.
@MainActor
final class SwitcherModel: ObservableObject {
    @Published var items: [SwitcherItem] = []
    @Published var selectedIndex = 0
}

/// Runs the switcher: turns hotkey actions into a selection, shows the
/// panel, and activates the chosen window.
@MainActor
final class SwitcherController {
    /// A quick Option-Tab-release switches without the panel ever appearing.
    /// The panel shows only if Option is still held after this long.
    private static let showDelay: TimeInterval = 0.12

    let hotkey: HotkeyTap
    private let tracker: WindowTracker
    private let identity: WindowIdentity
    private let model = SwitcherModel()
    private lazy var panel = SwitcherPanel(model: model) { [weak self] index in
        self?.clicked(index)
    }

    private var selection: SwitcherSelection?
    private var pendingShow: DispatchWorkItem?
    private var clickMonitor: Any?

    init(tracker: WindowTracker, identity: WindowIdentity, shortcut: Shortcut) {
        self.tracker = tracker
        self.identity = identity
        hotkey = HotkeyTap(shortcut: shortcut)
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
        }
    }

    private func begin(backward: Bool) {
        // Make sure the window you're in right now is first, even if a focus
        // notification was missed.
        let currentIsFirst = tracker.refreshFrontmost()

        let items = tracker.orderedWindows.map(makeItem)
        guard !items.isEmpty else {
            hotkey.resetState()
            return
        }
        let selection = SwitcherSelection(count: items.count, backward: backward,
                                          currentIsFirst: currentIsFirst)
        self.selection = selection
        model.items = items
        model.selectedIndex = selection.index

        let show = DispatchWorkItem { [weak self] in self?.showPanel() }
        pendingShow = show
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay, execute: show)
    }

    private func cycle(backward: Bool) {
        guard var selection else { return }
        selection.move(backward: backward)
        self.selection = selection
        model.selectedIndex = selection.index
        // Pressing Tab again means you're browsing: show the panel now.
        showPanel()
    }

    private func commit() {
        guard let selection, selection.index < model.items.count else { return close() }
        let window = model.items[selection.index].window
        close()
        WindowActivator.activate(window)
        tracker.noteActivated(window.id)
    }

    private func clicked(_ index: Int) {
        guard selection != nil else { return }
        selection?.select(index)
        hotkey.resetState()
        commit()
    }

    private func close() {
        pendingShow?.cancel()
        pendingShow = nil
        selection = nil
        panel.hide()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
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
    }

    // MARK: Items

    private func makeItem(_ window: TrackedWindow) -> SwitcherItem {
        let identity = identity.describe(window)
        let icon = NSRunningApplication(processIdentifier: window.pid)?.icon
            ?? NSWorkspace.shared.icon(for: .application)
        return SwitcherItem(
            id: window.id,
            window: window,
            icon: icon,
            title: identity.title.isEmpty ? window.appName : identity.title,
            subtitle: identity.subtitle,
            tagColor: identity.color
        )
    }
}
