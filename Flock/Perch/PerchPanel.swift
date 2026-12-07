import AppKit
import Combine
import SwiftUI

/// The perch: a paper branch that grows in from the right edge of the main
/// display, just below the menu bar, with a crane standing on it for each
/// perched window or pair. Each crane's app icon hangs below it on a string.
/// Click a crane to bring its window forward; right-click for more.
///
/// The panel is as wide as the branch can get, so the branch can grow and
/// shrink inside it. Its background is clear, and macOS sends clicks on
/// clear pixels to the windows underneath, so only the cranes (each has a
/// nearly invisible hit area) and the branch take clicks.
///
/// Perching a window sends a sheet of paper from it to the branch, and its
/// crane folds itself up there as the branch grows to make room; the window
/// stays where it is. Clicking the crane sends paper back to the window as
/// it comes forward. A crane taken off the perch unfolds and fades where it
/// stood, then the branch closes the gap (`CraneFold`).
/// It floats above normal windows, never takes focus, and shows on every
/// Space. Hovering a crane shows its window's title in a separate label
/// panel that ignores the mouse entirely.
@MainActor
final class PerchPanelController {
    private let store: PerchStore
    private let percher: Percher
    private let tracker: WindowTracker
    private let makeMember: (TrackedWindow) -> SwitcherItem.Member
    private let model = PerchModel()
    private let panel: NSPanel
    private let hosting: FirstMouseHostingView<PerchRow>
    private let label = PerchLabel()
    private var cancellables: Set<AnyCancellable> = []
    private var screenToken: NSObjectProtocol?
    /// App icons by process. Each lookup gives a new image object, and
    /// SwiftUI crossfades an image that changes mid-animation, which would
    /// leave a fading copy behind a sliding crane.
    private var icons: [pid_t: NSImage] = [:]
    private let flights = PaperFlightController()
    /// Every item seen so far, to tell a window that was just perched from
    /// one already on the perch (or left from the last run).
    private var knownItems: Set<PerchItem.ID>?

    // Timings, in seconds. Perching: a sheet of paper lifts off the window
    // and flies to the branch as the branch grows to make room, and the
    // crane folds up as it lands. Taking a crane off: it unfolds and fades,
    // and the branch closes up.
    static var foldIn: Double { 0.26 * slowMotion }
    static var foldInDelay: Double { 0.08 * slowMotion }
    static var foldOut: Double { 0.2 * slowMotion }
    private static var flightIn: Double { 0.36 * slowMotion }
    /// Bringing a window forward: paper flies from its crane and lands on
    /// the window, then fades away over this last part of the flight as the
    /// window comes forward underneath.
    private static var flightBack: Double { 0.36 * slowMotion }
    private static let landingFade = 0.2
    /// When a crane folds up under paper flying in: as it's about to land.
    private static var foldUnderFlight: Double { 0.24 * slowMotion }
    private static var branchMove: Double { 0.22 * slowMotion }
    private static var closeUpDelay: Double { 0.14 * slowMotion }

    static let slowMotion: Double = {
        #if DEBUG
        // `-debugPerchSlowMotion 10` to watch the folds frame by frame.
        let factor = UserDefaults.standard.double(forKey: "debugPerchSlowMotion")
        if factor > 0 { return factor }
        #endif
        return 1
    }()

    init(store: PerchStore, percher: Percher, tracker: WindowTracker,
         makeMember: @escaping (TrackedWindow) -> SwitcherItem.Member) {
        self.store = store
        self.percher = percher
        self.tracker = tracker
        self.makeMember = makeMember

        hosting = FirstMouseHostingView(rootView: PerchRow(model: model))
        hosting.sizingOptions = []
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        // Above ordinary and floating windows, below menus and the switcher.
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = hosting

        model.onTap = { [weak self] id in self?.toggle(id) }
        model.onBringForward = { [weak self] id, windowID in self?.bringForward(id, focus: windowID) }
        model.onSendBack = { [weak self] id in self?.sendBack(id) }
        model.onRemove = { [weak self] id in self?.percher.remove(id) }
        model.onClear = { [weak self] in self?.percher.clear() }
        model.onHover = { [weak self] _ in self?.updateLabel() }
        model.onOverflow = { [weak self] in self?.showOverflowMenu() }
    }

    func start() {
        // Rebuild whenever the perched items change. (Titles change rarely,
        // and rebuilding a handful of cranes is cheap.)
        store.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &cancellables)
        screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload(animated: false) }
        }
        reload(animated: false)
    }

    /// A perched window the tracker only just found (its app was slow to
    /// answer Accessibility at launch, or it's back from another Space): its
    /// crane can show now.
    func windowAdded(_ window: TrackedWindow) {
        if store.isPerched(window.id) { reload(animated: false) }
    }

    func stop() {
        cancellables.removeAll()
        if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
        screenToken = nil
        label.hide()
        flights.cancelAll()
        panel.orderOut(nil)
    }

    // MARK: Contents

    private var screen: NSScreen? { NSScreen.screens.first }

    /// The longest the branch gets before extra cranes fold into "+N".
    private static func maxLength(on screen: NSScreen) -> CGFloat {
        #if DEBUG
        // `-debugPerchMaxLength 150` to try the "+N" tag with a few windows.
        let debug = UserDefaults.standard.double(forKey: "debugPerchMaxLength")
        if debug > 0 { return debug }
        #endif
        return min(560, (screen.visibleFrame.width * 0.4).rounded())
    }

    private func reload(animated: Bool = true) {
        // Newest on the left, so the cranes already there keep their places.
        var icons: [pid_t: NSImage] = [:]
        let tiles: [PerchModel.Tile] = store.items.reversed().compactMap { item in
            let members = item.windowIDs.compactMap { tracker.windows[$0] }.map(makeMember)
            guard !members.isEmpty else {
                Log.perch.debug("perched \(item.windows.map(\.appName).joined(separator: " + "), privacy: .public) window not tracked yet")
                return nil
            }
            for member in members where icons[member.window.pid] == nil {
                icons[member.window.pid] = self.icons[member.window.pid] ?? member.icon
            }
            return PerchModel.Tile(id: item.id, members: members, focusID: item.focusID,
                                   icons: members.map { icons[$0.window.pid] ?? $0.icon })
        }
        self.icons = icons
        guard let screen else {
            hideNow()
            return
        }
        let maxLength = Self.maxLength(on: screen)
        let layout = tiles.isEmpty
            ? PerchLayout.Result(length: 0, tiles: [], overflow: 0, overflowTag: nil)
            : PerchLayout.layout(birds: tiles.map(\.members.count), maxLength: maxLength)
        let animate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Just perched: new items (not ones from the last run, or coming back
        // out of "+N"). Their cranes wait for the paper to land.
        let itemIDs = Set(store.items.map(\.id))
        let arriving = animate
            ? Set(tiles.prefix(layout.tiles.count).map(\.id)).subtracting(knownItems ?? itemIDs)
            : []
        knownItems = itemIDs
        for id in arriving { model.foldDelays[id] = Self.foldUnderFlight }

        // Cranes that left the branch (taken off the perch, window closed,
        // or pushed into "+N") fold away where they stood. They're drawn
        // apart from the live tiles, so the rest can close up around them.
        // (With Reduce Motion the rest jump straight into place, so a
        // leaving crane just goes, rather than fading under its neighbour.)
        let ids = Set(tiles.prefix(layout.tiles.count).map(\.id))
        let leaving = zip(model.shownTiles, model.layout.tiles)
            .filter { !ids.contains($0.0.id) }
            .map { PerchModel.Departure(tile: $0.0, geometry: $0.1.shifted(by: model.originX),
                                        originX: model.originX, length: model.layout.length) }
        if animate, !leaving.isEmpty {
            model.departures += leaving
            let gone = Set(leaving.map(\.id))
            // Kept until the branch has closed up too, so the panel isn't
            // hidden while the last of it is still sliding away.
            let done = max(Self.foldOut, Self.closeUpDelay + Self.branchMove) + 0.05
            DispatchQueue.main.asyncAfter(deadline: .now() + done) { [weak self] in
                guard let self else { return }
                model.departures.removeAll { gone.contains($0.id) }
                if model.tiles.isEmpty && model.departures.isEmpty { hideNow() }
            }
        }

        if tiles.isEmpty && model.departures.isEmpty {
            hideNow()
            return
        }

        // A fixed width while there's anything to show, so the branch can
        // grow and shrink without the window moving.
        let width = max(maxLength, layout.length)
        let visible = screen.visibleFrame
        let frame = NSRect(x: visible.maxX - width, y: visible.maxY - PerchLayout.panelHeight,
                           width: width, height: PerchLayout.panelHeight)
        if model.width != width || panel.frame != frame || !panel.isVisible {
            model.width = width
            panel.setFrame(frame, display: true)
        }
        let apply = { [model] in
            model.content = PerchModel.Content(tiles: tiles, layout: layout)
        }
        // Same cranes in the same places (a title changed, or the store
        // published twice): nothing to animate, and an animation already
        // running is left alone.
        let unchanged = layout == model.layout && tiles.map(\.id) == model.tiles.map(\.id)
        if unchanged {
            apply()
        } else if animate {
            // (From nothing, the branch slides in from the screen edge.)
            withAnimation(.easeInOut(duration: Self.branchMove)
                .delay(leaving.isEmpty ? 0 : Self.closeUpDelay), apply)
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, apply)
        }
        if let hovered = model.hovered, !model.shownTiles.contains(where: { $0.id == hovered }) {
            model.hovered = nil
        }
        panel.orderFrontRegardless()
        if !arriving.isEmpty { flyIn(arriving) }
        // The tiles moved, or the hovered window's title changed.
        updateLabel()
    }

    // MARK: Paper flights

    /// Paper flies from each just-perched window to its crane.
    private func flyIn(_ ids: Set<PerchItem.ID>) {
        flights.fly(ids.flatMap { toPerchFlights($0) })
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flightIn) { [weak self] in
            for id in ids { self?.model.foldDelays[id] = nil }
        }
    }

    /// Paper lifting off each of an item's windows you can see and flying to
    /// its crane.
    private func toPerchFlights(_ id: PerchItem.ID) -> [PaperFlightController.Flight] {
        guard let index = model.shownTiles.firstIndex(where: { $0.id == id }),
              index < model.layout.tiles.count else { return [] }
        let tile = model.shownTiles[index]
        let birds = model.layout.tiles[index].shifted(by: model.originX).birds
        let onScreen = WindowTracker.onScreenWindowIDs()
        return zip(tile.members, birds).enumerated().compactMap { i, pair in
            let (member, bird) = pair
            guard let window = flightFrame(of: member.window.id, onScreen: onScreen) else { return nil }
            return .init(window: window, crane: axRect(bird.frame), tint: member.craneTint,
                         icon: tile.icons[i], toPerch: true, duration: Self.flightIn)
        }
    }

    /// Where paper can fly to or from for a window: its frame, if you can
    /// see it on the perch's display (not minimized, hidden, or on another
    /// Space).
    private func flightFrame(of id: CGWindowID, onScreen: Set<CGWindowID>) -> CGRect? {
        guard let window = tracker.windows[id], window.isVisible, onScreen.contains(id),
              onMainDisplay(window.frame) else { return nil }
        return window.frame
    }

    /// The paper only flies on the perch's display.
    private func onMainDisplay(_ frame: CGRect) -> Bool {
        guard let main = NSScreen.screens.first else { return false }
        return CGRect(origin: .zero, size: main.frame.size).contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// A rect in the perch panel's space, in AX space.
    private func axRect(_ rect: CGRect) -> CGRect {
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - panel.frame.maxY
        return CGRect(x: panel.frame.minX + rect.minX, y: top + rect.minY, width: rect.width, height: rect.height)
    }

    private func hideNow() {
        model.content = PerchModel.Content()
        model.departures = []
        model.hovered = nil
        label.hide()
        panel.orderOut(nil)
    }

    /// A rect in the panel's space (top-left origin) on screen.
    private func screenRect(_ rect: CGRect) -> NSRect {
        NSRect(x: panel.frame.minX + model.originX + rect.minX, y: panel.frame.maxY - rect.maxY,
               width: rect.width, height: rect.height)
    }

    // MARK: Actions

    /// A click on a crane: brings its windows forward, or, if you're in them
    /// already, sends them back (paper flies from them back to the crane as
    /// they drop behind).
    private func toggle(_ id: PerchItem.ID) {
        guard let item = store.items.first(where: { $0.id == id }) else { return }
        if percher.isInFront(item) { sendBack(id) } else { bringForward(id, focus: nil) }
    }

    /// Only if you're in the item's windows: otherwise there's nothing to
    /// send back. The paper flies only if it actually went behind something.
    private func sendBack(_ id: PerchItem.ID) {
        guard let item = store.items.first(where: { $0.id == id }), percher.isInFront(item) else { return }
        label.hide()
        let paper = toPerchFlights(id)
        guard percher.sendBack(item) else { return }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { flights.fly(paper) }
    }

    /// Brings an item's windows forward from its crane: a sheet of paper
    /// flies out of the crane, grows and unfolds over the window, and the
    /// window comes forward under it as it lands, then the sheet fades away.
    /// The crane stays on the branch.
    ///
    /// No paper for a window you can't see (minimized, its app hidden, on
    /// another Space or display): it just comes forward.
    private func bringForward(_ id: PerchItem.ID, focus: CGWindowID?) {
        label.hide()
        guard let item = store.items.first(where: { $0.id == id }) else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let index = model.shownTiles.firstIndex(where: { $0.id == id }),
              index < model.layout.tiles.count else {
            percher.bringForward(item, focus: focus)
            return
        }

        let tile = model.shownTiles[index]
        let birds = model.layout.tiles[index].shifted(by: model.originX).birds
        let onScreen = WindowTracker.onScreenWindowIDs()
        var list: [PaperFlightController.Flight] = []
        for (i, (member, bird)) in zip(tile.members, birds).enumerated() {
            guard let window = flightFrame(of: member.window.id, onScreen: onScreen) else { continue }
            var flight = PaperFlightController.Flight(
                window: window, crane: axRect(bird.frame), tint: member.craneTint, icon: tile.icons[i],
                toPerch: false, duration: Self.flightBack)
            flight.appear = Self.landingFade
            list.append(flight)
        }
        // Nothing to fly to (all of it minimized, say): no reason to wait.
        guard !list.isEmpty else {
            percher.bringForward(item, focus: focus)
            return
        }
        flights.fly(list)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flightBack * (1 - Self.landingFade)) { [weak self] in
            guard let self, let current = store.items.first(where: { $0.id == id }) else { return }
            percher.bringForward(current, focus: focus)
        }
    }

    private func updateLabel() {
        guard let id = model.hovered,
              let index = model.shownTiles.firstIndex(where: { $0.id == id }),
              index < model.layout.tiles.count else {
            label.hide()
            return
        }
        let tile = model.shownTiles[index]
        let title = tile.members.map(\.title).joined(separator: " + ")
        let subtitle = tile.members.count == 2
            ? "Tiled pair"
            : tile.members[0].showsSubtitle ? tile.members[0].subtitle : tile.members[0].window.appName
        label.show(title: title, subtitle: subtitle, below: screenRect(model.layout.tiles[index].hitRect),
                   on: panel.screen ?? NSScreen.screens[0])
    }

    /// The cranes that didn't fit, in a menu under the "+N" tag.
    private func showOverflowMenu() {
        guard let tag = model.layout.overflowTag else { return }
        label.hide()
        let menu = NSMenu()
        for tile in model.hiddenTiles {
            let title = tile.members.map(\.title).joined(separator: " + ")
            let item = NSMenuItem(title: "Bring Forward \u{201C}\(title)\u{201D}", action: #selector(MenuTarget.fire(_:)),
                                  keyEquivalent: "")
            item.image = tile.icons.first.map(Self.menuIcon)
            item.representedObject = MenuTarget.Action { [weak self] in self?.bringForward(tile.id, focus: nil) }
            item.target = MenuTarget.shared
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let all = NSMenuItem(title: "Clear Perch", action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
        all.representedObject = MenuTarget.Action { [weak self] in self?.model.onClear?() }
        all.target = MenuTarget.shared
        menu.addItem(all)

        let y = hosting.isFlipped ? tag.maxY + 4 : hosting.bounds.height - tag.maxY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: model.originX + tag.minX, y: y), in: hosting)
    }

    private static func menuIcon(_ icon: NSImage) -> NSImage {
        let copy = icon.copy() as? NSImage ?? icon
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}

/// Runs closures for NSMenu items.
@MainActor
private final class MenuTarget: NSObject {
    static let shared = MenuTarget()

    final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    @objc func fire(_ sender: NSMenuItem) {
        (sender.representedObject as? Action)?.run()
    }
}

/// What the perch draws.
@MainActor
final class PerchModel: ObservableObject {
    struct Tile: Identifiable {
        let id: PerchItem.ID
        /// One member, or two for a pair (left first).
        let members: [SwitcherItem.Member]
        let focusID: CGWindowID
        /// The members' app icons, the same objects from one reload to the next.
        let icons: [NSImage]
    }

    /// A crane folding away after its window came back, drawn where it
    /// stood until it's gone.
    struct Departure: Identifiable {
        let id = UUID()
        let tile: Tile
        /// Where it stood, in the panel's space.
        let geometry: PerchLayout.Tile
        /// Where the branch's tip end was, and how long it was, back then.
        let originX: CGFloat
        let length: CGFloat
    }

    /// Every perched item, newest first.
    var tiles: [Tile] { content.tiles }
    var layout: PerchLayout.Result { content.layout }
    /// The tiles and where they go, changed together: a view update between
    /// the two would pair the new tiles with the old places, and animate
    /// from there.
    @Published var content = Content()

    struct Content {
        var tiles: [Tile] = []
        var layout = PerchLayout.Result(length: 0, tiles: [], overflow: 0, overflowTag: nil)
    }
    @Published var departures: [Departure] = []
    /// How long a new crane waits before folding up, when not the default.
    var foldDelays: [PerchItem.ID: Double] = [:]
    @Published var hovered: PerchItem.ID?
    /// The panel's width. The branch's cut end is at the right edge.
    @Published var width: CGFloat = 0
    /// Where `layout`'s x = 0 is in the panel.
    var originX: CGFloat { width - layout.length }
    /// A click on a crane: forward, or back if you're in its windows already.
    var onTap: ((PerchItem.ID) -> Void)?
    /// Bring an item forward, focusing this window of a pair (nil: the default).
    var onBringForward: ((PerchItem.ID, CGWindowID?) -> Void)?
    var onSendBack: ((PerchItem.ID) -> Void)?
    var onRemove: ((PerchItem.ID) -> Void)?
    var onClear: (() -> Void)?
    var onHover: ((PerchItem.ID?) -> Void)?
    var onOverflow: (() -> Void)?

    /// The ones with a crane on the branch.
    var shownTiles: ArraySlice<Tile> { tiles.prefix(layout.tiles.count) }
    /// The ones folded into "+N".
    var hiddenTiles: ArraySlice<Tile> { tiles.dropFirst(layout.tiles.count) }

    func hover(_ id: PerchItem.ID, _ inside: Bool) {
        if inside {
            hovered = id
        } else if hovered == id {
            hovered = nil
        }
        onHover?(hovered)
    }
}

// MARK: - Views

struct PerchRow: View {
    @ObservedObject var model: PerchModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let layout = model.layout
        let dark = colorScheme == .dark
        let origin = model.originX
        let shown = Array(model.shownTiles)
        let tiles = Array(zip(shown, layout.tiles).enumerated())
        ZStack(alignment: .topLeading) {
            BranchView(length: layout.length)
                .frame(width: model.width, height: BranchArt.height)
                .offset(y: PerchLayout.artTop)
            // Everything is placed in the panel's space, so a crane that
            // stays put while the branch changes has nothing to animate.
            ForEach(model.departures) { departure in
                PerchBirds(tile: departure.tile, geometry: departure.geometry,
                           branch: (departure.originX, departure.length),
                           isHovered: false, leaving: true, dark: dark, foldDelay: 0)
                    .transition(.identity)
            }
            ForEach(tiles, id: \.element.0.id) { _, pair in
                PerchBirds(tile: pair.0, geometry: pair.1.shifted(by: origin), branch: (origin, layout.length),
                           isHovered: model.hovered == pair.0.id, leaving: false, dark: dark,
                           foldDelay: model.foldDelays[pair.0.id] ?? PerchPanelController.foldInDelay)
                    .transition(.identity)
            }
            if let tag = layout.overflowTag {
                OverflowTag(count: layout.overflow, rect: tag.offsetBy(dx: origin, dy: 0),
                            branch: (origin, layout.length), dark: dark, model: model)
                    .transition(.opacity)
            }
        }
        .frame(width: model.width, height: PerchLayout.panelHeight, alignment: .topLeading)
        // One soft shadow under the whole perch keeps it readable over any
        // wallpaper or window.
        .compositingGroup()
        .shadow(color: .black.opacity(dark ? 0.55 : 0.28), radius: 1.5, y: 1)
        // The hit areas, outside the shadow so they stay invisible.
        .overlay {
            ZStack {
                ForEach(tiles, id: \.element.0.id) { _, pair in
                    PerchHitArea(tile: pair.0, geometry: pair.1.shifted(by: origin), model: model)
                        .transition(.identity)
                }
            }
            .frame(width: model.width, height: PerchLayout.panelHeight)
        }
    }

    /// The colour of the strings the app tags hang from.
    static func stringColor(dark: Bool) -> Color {
        let wood = BranchArt.baseColor(.wood, dark: dark)
        return CraneView.color(CraneView.shaded(wood, -0.35)).opacity(0.9)
    }
}

/// The paper branch, drawn from `BranchArt`'s facets the same way the crane
/// is: fill, seal stroke, faint crease. Its cut end is at the view's right
/// edge. The length animates, so the branch grows and shrinks smoothly.
struct BranchView: View, Animatable {
    var length: CGFloat

    var animatableData: CGFloat {
        get { length }
        set { length = newValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let dark = colorScheme == .dark
        // A very short branch (sliding in or out) is the shortest good one,
        // partly past the screen edge.
        let drawn = max(length, BranchArt.minimumLength)
        let facets = length > 0.5 ? BranchArt.facets(length: drawn) : []
        let pixel = 1 / max(1, displayScale)
        Canvas { context, size in
            context.translateBy(x: size.width - length, y: 0)
            var darkest: [BranchFacet.Kind: Double] = [:]
            for facet in facets { darkest[facet.kind] = min(darkest[facet.kind] ?? 0, facet.shade) }
            let seal = StrokeStyle(lineWidth: 0.5 * pixel, lineJoin: .round)
            let creaseStyle = StrokeStyle(lineWidth: pixel, lineJoin: .round)
            for facet in facets {
                let base = BranchArt.baseColor(facet.kind, dark: dark)
                var path = Path()
                path.addLines(facet.points)
                path.closeSubpath()
                let fill = CraneView.color(CraneView.shaded(base, facet.shade))
                context.fill(path, with: .color(fill))
                context.stroke(path, with: .color(fill), style: seal)
                let crease = CraneView.shaded(base, (darkest[facet.kind] ?? 0) - 0.15)
                context.stroke(path, with: .color(CraneView.color(crease).opacity(BranchArt.strokeOpacity)),
                               style: creaseStyle)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A tile's cranes and app tags, as drawn. Clicks go to `PerchHitArea`. A new tile folds its cranes up as it appears; a
/// leaving one unfolds them and fades.
private struct PerchBirds: View {
    let tile: PerchModel.Tile
    /// In the panel's space.
    let geometry: PerchLayout.Tile
    /// Where the branch's tip is in the panel, and its length, for where
    /// the strings come out of it.
    let branch: Branch
    let isHovered: Bool
    let leaving: Bool
    let dark: Bool
    /// How long a new crane waits before folding up.
    let foldDelay: Double

    typealias Branch = (originX: CGFloat, length: CGFloat)

    @State private var fold: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(tile: PerchModel.Tile, geometry: PerchLayout.Tile, branch: Branch, isHovered: Bool,
         leaving: Bool, dark: Bool, foldDelay: Double) {
        self.foldDelay = foldDelay
        self.tile = tile
        self.geometry = geometry
        self.branch = branch
        self.isHovered = isHovered
        self.leaving = leaving
        self.dark = dark
        _fold = State(initialValue: leaving ? 1 : 0)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(tile.members, geometry.birds).enumerated()), id: \.offset) { index, pair in
                PerchBird(member: pair.0, icon: tile.icons[index], bird: pair.1, branch: branch, fold: fold,
                          hop: isHovered && !reduceMotion && !leaving,
                          reduceMotion: reduceMotion, dark: dark)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .allowsHitTesting(false)
        .onAppear {
            let animation: Animation = leaving
                ? .linear(duration: PerchPanelController.foldOut)
                : .linear(duration: PerchPanelController.foldIn).delay(foldDelay)
            withAnimation(animation) { fold = leaving ? 0 : 1 }
        }
    }
}

/// One crane, its string and its app tag, at fold progress `fold`.
private struct PerchBird: View, Animatable {
    let member: SwitcherItem.Member
    let icon: NSImage
    /// In the panel's space.
    let bird: PerchLayout.Bird
    let branch: PerchBirds.Branch
    var fold: Double
    let hop: Bool
    let reduceMotion: Bool
    let dark: Bool

    var animatableData: Double {
        get { fold }
        set { fold = newValue }
    }

    /// Room around the crane for parts that swing outside its box mid-fold.
    private static let overdraw: CGFloat = 0.25

    var body: some View {
        let tag = CraneFold.tag(fold, reduceMotion: reduceMotion)
        let badge = bird.badge.offsetBy(dx: 0, dy: -tag.lift)
        let stringX = bird.stringTop.x
        let stringTop = PerchLayout.artTop - 0.5
            + BranchArt.undersideY(at: stringX - branch.originX, length: branch.length)
        let size = bird.frame.width
        let pad = size * Self.overdraw
        ZStack(alignment: .topLeading) {
            HangingString(x: stringX, top: stringTop, bottom: badge.minY + 1, dark: dark)
                .opacity(tag.opacity)
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                // macOS icons carry a margin; this makes the visible icon
                // about the tag's size.
                .frame(width: badge.width * 1.2, height: badge.height * 1.2)
                .offset(x: badge.minX - badge.width * 0.1, y: badge.minY - badge.height * 0.1)
                .opacity(tag.opacity)
            CraneView(tint: member.craneTint, fold: fold, reduceMotion: reduceMotion, overdraw: Self.overdraw)
                .frame(width: size + 2 * pad, height: size + 2 * pad)
                // Hovered: the crane hops up a little.
                .offset(x: bird.frame.minX - pad, y: bird.frame.minY - pad - (hop ? 2 : 0))
        }
    }
}

/// Where a tile takes clicks: the whole crane and its tag, not just their
/// painted pixels. macOS sends clicks on fully clear pixels to the window
/// below, so this is filled at the lowest alpha there is (1/255).
private struct PerchHitArea: View {
    let tile: PerchModel.Tile
    /// In the panel's space.
    let geometry: PerchLayout.Tile
    let model: PerchModel

    var body: some View {
        Rectangle()
            .fill(Color.black.opacity(1.5 / 255))
            .frame(width: geometry.hitRect.width, height: geometry.hitRect.height)
            .contentShape(Rectangle())
            .onHover { model.hover(tile.id, $0) }
            .onTapGesture { model.onTap?(tile.id) }
            .contextMenu {
                Button(tile.members.count == 2 ? "Bring Pair Forward" : "Bring Forward") {
                    model.onBringForward?(tile.id, nil)
                }
                if tile.members.count == 2 {
                    ForEach(tile.members, id: \.window.id) { member in
                        Button("Bring Forward, Focus \u{201C}\(member.title)\u{201D}") {
                            model.onBringForward?(tile.id, member.window.id)
                        }
                    }
                }
                Button(tile.members.count == 2 ? "Send Pair Back" : "Send Back") { model.onSendBack?(tile.id) }
                Divider()
                Button("Remove from Perch") { model.onRemove?(tile.id) }
                Button("Clear Perch") { model.onClear?() }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Perched: \(tile.members.map(\.title).joined(separator: " and "))")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.onTap?(tile.id) }
            // Placed by layout, not offset, so hover tracking is in the
            // right place too.
            .position(x: geometry.hitRect.midX, y: geometry.hitRect.midY)
    }
}

/// A string an app tag hangs from. A thin rectangle placed by frame and
/// offset (which animate) rather than a path (which doesn't), so it moves
/// along with its crane.
private struct HangingString: View {
    let x: CGFloat
    let top: CGFloat
    let bottom: CGFloat
    let dark: Bool

    private static let width: CGFloat = 0.75

    var body: some View {
        Rectangle()
            .fill(PerchRow.stringColor(dark: dark))
            .frame(width: Self.width, height: max(0, bottom - top))
            .offset(x: x - Self.width / 2, y: top)
    }
}

/// "+N": the cranes that don't fit. Click for a menu of them.
private struct OverflowTag: View {
    let count: Int
    /// In the panel's space.
    let rect: CGRect
    /// Where the branch's tip is in the panel, and its length.
    let branch: PerchBirds.Branch
    let dark: Bool
    let model: PerchModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3.5, style: .continuous)
        let stringTop = PerchLayout.artTop - 0.5
            + BranchArt.undersideY(at: rect.midX - branch.originX, length: branch.length)
        ZStack(alignment: .topLeading) {
            HangingString(x: rect.midX, top: stringTop, bottom: rect.minY + 1, dark: dark)
                .allowsHitTesting(false)
            label(shape)
        }
    }

    private func label(_ shape: RoundedRectangle) -> some View {
        Text("+\(count)")
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .frame(width: rect.width, height: rect.height)
            .background(shape.fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
            .padding(4)
            .contentShape(Rectangle())
            .onTapGesture { model.onOverflow?() }
            .position(x: rect.midX, y: rect.midY)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(count) more perched")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.onOverflow?() }
    }
}

// MARK: - Hover label

/// The title shown under a hovered crane. Its own panel, which ignores the
/// mouse, so it never blocks clicks or flickers the hover.
@MainActor
private final class PerchLabel {
    static let maxWidth: CGFloat = 340

    private var panel: NSPanel?
    private var hosting: NSHostingView<LabelView>?

    func show(title: String, subtitle: String, below tile: NSRect, on screen: NSScreen) {
        let view = LabelView(title: title, subtitle: subtitle)
        if panel == nil {
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
            panel.level = .statusBar
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = hosting
            self.panel = panel
            self.hosting = hosting
        }
        guard let panel, let hosting else { return }
        hosting.rootView = view
        // Natural size, but no wider than maxWidth: a long title is cut in
        // the middle instead. (The hosting view doesn't size itself, so the
        // window can't grow past that.)
        let fitted = NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: Self.maxWidth, height: 200))
        let size = NSSize(width: ceil(min(fitted.width, Self.maxWidth)), height: ceil(fitted.height))
        let visible = screen.visibleFrame
        var x = tile.midX - size.width / 2
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)
        panel.setFrame(NSRect(x: round(x), y: round(tile.minY - 4 - size.height),
                              width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

private struct LabelView: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            ZStack {
                VisualEffectBackground(cornerRadius: 8)
                Color(nsColor: .windowBackgroundColor).opacity(0.3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}
