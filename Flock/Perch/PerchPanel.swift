import AppKit
import Combine
import SwiftUI

/// The perch: a paper branch that grows in from the right edge of the main
/// display, just below the menu bar, with a crane standing on it for each
/// parked window or pair. Each crane's app icon hangs below it on a string.
/// Click a crane to bring its window back; right-click for more.
///
/// The panel is exactly as big as the branch. Its background is clear, and
/// macOS sends clicks on clear pixels to the windows underneath, so only the
/// cranes (each has a nearly invisible hit area) and the branch take clicks.
/// It floats above normal windows, never takes focus, and shows on every
/// Space. Hovering a crane shows its window's title in a separate label
/// panel that ignores the mouse entirely.
@MainActor
final class PerchPanelController {
    private let store: PerchStore
    private let parker: Parker
    private let tracker: WindowTracker
    private let makeMember: (TrackedWindow) -> SwitcherItem.Member
    private let model = PerchModel()
    private let panel: NSPanel
    private let hosting: FirstMouseHostingView<PerchRow>
    private let label = PerchLabel()
    private var cancellables: Set<AnyCancellable> = []
    private var screenToken: NSObjectProtocol?

    init(store: PerchStore, parker: Parker, tracker: WindowTracker,
         makeMember: @escaping (TrackedWindow) -> SwitcherItem.Member) {
        self.store = store
        self.parker = parker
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

        model.onRestore = { [weak self] id, windowID in self?.restore(id, windowID: windowID) }
        model.onRestoreAll = { [weak self] in
            self?.label.hide()
            self?.parker.restoreAll(activate: true)
        }
        model.onHover = { [weak self] _ in self?.updateLabel() }
        model.onOverflow = { [weak self] in self?.showOverflowMenu() }
    }

    func start() {
        // Rebuild whenever the parked items change. (Titles change rarely,
        // and rebuilding a handful of cranes is cheap.)
        store.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &cancellables)
        screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        reload()
    }

    func stop() {
        cancellables.removeAll()
        if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
        screenToken = nil
        label.hide()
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

    private func reload() {
        // Newest on the left, so the cranes already there keep their places.
        let tiles: [PerchModel.Tile] = store.items.reversed().compactMap { item in
            let members = item.windowIDs.compactMap { tracker.windows[$0] }.map(makeMember)
            guard !members.isEmpty else { return nil }
            return PerchModel.Tile(id: item.id, members: members, focusID: item.focusID)
        }
        guard !tiles.isEmpty, let screen else {
            model.tiles = []
            model.hovered = nil
            label.hide()
            panel.orderOut(nil)
            return
        }
        let layout = PerchLayout.layout(birds: tiles.map(\.members.count), maxLength: Self.maxLength(on: screen))
        model.tiles = tiles
        model.layout = layout
        if let hovered = model.hovered, !model.shownTiles.contains(where: { $0.id == hovered }) {
            model.hovered = nil
        }

        let visible = screen.visibleFrame
        let frame = NSRect(x: visible.maxX - layout.length, y: visible.maxY - PerchLayout.panelHeight,
                           width: layout.length, height: PerchLayout.panelHeight)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        // The tiles moved, or the hovered window's title changed.
        updateLabel()
    }

    /// A rect in the panel's space (top-left origin) on screen.
    private func screenRect(_ rect: CGRect) -> NSRect {
        NSRect(x: panel.frame.minX + rect.minX, y: panel.frame.maxY - rect.maxY,
               width: rect.width, height: rect.height)
    }

    // MARK: Actions

    private func restore(_ id: PerchItem.ID, windowID: CGWindowID?) {
        label.hide()
        guard let item = store.items.first(where: { $0.id == id }) else { return }
        parker.restore(item, focus: windowID)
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
            let item = NSMenuItem(title: "Bring Back \u{201C}\(title)\u{201D}", action: #selector(MenuTarget.fire(_:)),
                                  keyEquivalent: "")
            item.image = tile.members.first.map { Self.menuIcon($0.icon) }
            item.representedObject = MenuTarget.Action { [weak self] in self?.restore(tile.id, windowID: nil) }
            item.target = MenuTarget.shared
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let all = NSMenuItem(title: "Bring Back All", action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
        all.representedObject = MenuTarget.Action { [weak self] in self?.model.onRestoreAll?() }
        all.target = MenuTarget.shared
        menu.addItem(all)

        let y = hosting.isFlipped ? tag.maxY + 4 : hosting.bounds.height - tag.maxY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: tag.minX, y: y), in: hosting)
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
    }

    /// Every parked item, newest first.
    @Published var tiles: [Tile] = []
    @Published var layout = PerchLayout.Result(length: 0, tiles: [], overflow: 0, overflowTag: nil)
    @Published var hovered: PerchItem.ID?
    var onRestore: ((PerchItem.ID, CGWindowID?) -> Void)?
    var onRestoreAll: (() -> Void)?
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
        let shown = Array(model.shownTiles)
        let tiles = Array(zip(shown, layout.tiles).enumerated())
        ZStack(alignment: .topLeading) {
            // Strings first, so they come out from behind the wood.
            Strings(layout: layout, dark: dark)
            BranchView(length: layout.length)
                .frame(width: layout.length, height: BranchArt.height)
                .offset(y: PerchLayout.artTop)
            ForEach(tiles, id: \.element.0.id) { _, pair in
                PerchBirds(tile: pair.0, geometry: pair.1, isHovered: model.hovered == pair.0.id)
            }
            if let tag = layout.overflowTag {
                OverflowTag(count: layout.overflow, rect: tag, model: model)
            }
        }
        .frame(width: layout.length, height: PerchLayout.panelHeight, alignment: .topLeading)
        // One soft shadow under the whole perch keeps it readable over any
        // wallpaper or window.
        .compositingGroup()
        .shadow(color: .black.opacity(dark ? 0.55 : 0.28), radius: 1.5, y: 1)
        // The hit areas, outside the shadow so they stay invisible.
        .overlay {
            ZStack {
                ForEach(tiles, id: \.element.0.id) { _, pair in
                    PerchHitArea(tile: pair.0, geometry: pair.1, model: model)
                }
            }
            .frame(width: layout.length, height: PerchLayout.panelHeight)
        }
    }
}

/// The strings the app tags hang from.
private struct Strings: View {
    let layout: PerchLayout.Result
    let dark: Bool

    var body: some View {
        let wood = BranchArt.baseColor(.wood, dark: dark)
        let color = CraneView.color(CraneView.shaded(wood, -0.35)).opacity(0.9)
        Canvas { context, _ in
            var path = Path()
            for tile in layout.tiles {
                for bird in tile.birds {
                    path.move(to: bird.stringTop)
                    path.addLine(to: CGPoint(x: bird.stringTop.x, y: bird.badge.minY + 1))
                }
            }
            if let tag = layout.overflowTag {
                let top = PerchLayout.artTop + BranchArt.perchY(at: tag.midX, length: layout.length) + 2
                path.move(to: CGPoint(x: tag.midX, y: top))
                path.addLine(to: CGPoint(x: tag.midX, y: tag.minY + 1))
            }
            context.stroke(path, with: .color(color), lineWidth: 0.75)
        }
        .frame(width: layout.length, height: PerchLayout.panelHeight)
        .allowsHitTesting(false)
    }
}

/// The paper branch, drawn from `BranchArt`'s facets the same way the crane
/// is: fill, seal stroke, faint crease.
struct BranchView: View {
    let length: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let dark = colorScheme == .dark
        let facets = BranchArt.facets(length: length)
        let pixel = 1 / max(1, displayScale)
        Canvas { context, _ in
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

/// A tile's cranes and app tags, as drawn. Clicks go to `PerchHitArea`.
private struct PerchBirds: View {
    let tile: PerchModel.Tile
    let geometry: PerchLayout.Tile
    let isHovered: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(tile.members, geometry.birds).enumerated()), id: \.offset) { _, pair in
                let (member, bird) = pair
                Image(nsImage: member.icon)
                    .resizable()
                    .interpolation(.high)
                    // macOS icons carry a margin; this makes the visible
                    // icon about the tag's size.
                    .frame(width: bird.badge.width * 1.2, height: bird.badge.height * 1.2)
                    .offset(x: bird.badge.minX - bird.badge.width * 0.1, y: bird.badge.minY - bird.badge.height * 0.1)
                CraneView(tint: member.craneTint)
                    .frame(width: bird.frame.width, height: bird.frame.height)
                    // Hovered: the crane hops up a little.
                    .offset(x: bird.frame.minX, y: bird.frame.minY - (isHovered && !reduceMotion ? 2 : 0))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .allowsHitTesting(false)
    }
}

/// Where a tile takes clicks: the whole crane and its tag, not just their
/// painted pixels. macOS sends clicks on fully clear pixels to the window
/// below, so this is filled at the lowest alpha there is (1/255).
private struct PerchHitArea: View {
    let tile: PerchModel.Tile
    let geometry: PerchLayout.Tile
    let model: PerchModel

    var body: some View {
        Rectangle()
            .fill(Color.black.opacity(1.5 / 255))
            .frame(width: geometry.hitRect.width, height: geometry.hitRect.height)
            .contentShape(Rectangle())
            .onHover { model.hover(tile.id, $0) }
            .onTapGesture { model.onRestore?(tile.id, nil) }
            .contextMenu {
                Button(tile.members.count == 2 ? "Bring Back Pair" : "Bring Back") {
                    model.onRestore?(tile.id, nil)
                }
                if tile.members.count == 2 {
                    ForEach(tile.members, id: \.window.id) { member in
                        Button("Bring Back, Focus \u{201C}\(member.title)\u{201D}") {
                            model.onRestore?(tile.id, member.window.id)
                        }
                    }
                }
                Divider()
                Button("Bring Back All") { model.onRestoreAll?() }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Parked: \(tile.members.map(\.title).joined(separator: " and "))")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.onRestore?(tile.id, nil) }
            // Placed by layout, not offset, so hover tracking is in the
            // right place too.
            .position(x: geometry.hitRect.midX, y: geometry.hitRect.midY)
    }
}

/// "+N": the cranes that don't fit. Click for a menu of them.
private struct OverflowTag: View {
    let count: Int
    let rect: CGRect
    let model: PerchModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3.5, style: .continuous)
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
            .accessibilityLabel("\(count) more parked")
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
