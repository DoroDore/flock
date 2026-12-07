import AppKit
import SwiftUI

/// The floating panel that shows the switcher cards.
///
/// A non-activating NSPanel: it floats above everything and takes clicks,
/// but never becomes the active app, so the window you're switching from
/// keeps focus until you pick another. Keys come from the event tap, not
/// from this panel.
@MainActor
final class SwitcherPanel {
    private let panel: NSPanel
    private let hosting: FirstMouseHostingView<SwitcherView>
    private let model: SwitcherModel

    var isVisible: Bool { panel.isVisible }
    var window: NSWindow { panel }

    /// `onClick(index, windowID)`: windowID is set when you click one half of
    /// a pair card, to choose which of its windows gets focus.
    init(model: SwitcherModel, onClick: @escaping (Int, CGWindowID?) -> Void) {
        self.model = model
        hosting = FirstMouseHostingView(rootView: SwitcherView(model: model, onClick: onClick))
        // We size the panel ourselves (see show()); don't let SwiftUI grow it.
        hosting.sizingOptions = []

        panel = NSPanel(contentRect: .zero,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // Show on whichever Space you're on, including over full-screen apps.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = hosting
    }

    /// Centers the panel on the display under the mouse pointer.
    func show() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame

        // Lay out the grid by hand: as many columns as fit in 90% of the
        // screen width (at most 8), and as many rows as fit in 90% of its
        // height. More windows than that scroll.
        let liveCount = model.items.filter { !$0.isPerched }.count
        let perchedCount = model.items.count - liveCount
        let columns = SwitcherView.columnCount(items: model.items.count, maxWidth: visible.width * 0.9)
        let width = SwitcherView.length(cells: columns, cell: SwitcherView.cardWidth)
        let contentHeight = SwitcherView.contentHeight(live: liveCount, perched: perchedCount, columns: columns)
        let maxHeight = floor(visible.height * 0.9)
        let height = min(contentHeight, maxHeight)

        withTransaction(Transaction(animation: nil)) {
            hosting.rootView = SwitcherView(model: model, onClick: hosting.rootView.onClick,
                                            columns: columns, overflows: contentHeight > maxHeight,
                                            panelHeight: height)
        }
        panel.setFrame(NSRect(x: round(visible.midX - width / 2), y: round(visible.midY - height / 2),
                              width: width, height: height), display: true)
        // The window shadow follows the drawn shape, so recompute it for the
        // new size, and once more after SwiftUI has drawn the new content.
        panel.invalidateShadow()
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [panel] in panel.invalidateShadow() }
    }

    func hide() {
        panel.orderOut(nil)
    }
}

/// Lets the first click on a card count even though the panel isn't key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - SwiftUI

struct SwitcherView: View {
    @ObservedObject var model: SwitcherModel
    let onClick: (Int, CGWindowID?) -> Void
    var columns = 1
    /// More rows than fit: fade the top and bottom edges as a scroll hint.
    var overflows = false
    var panelHeight: CGFloat = 0

    @Environment(\.colorScheme) private var colorScheme

    static let cardWidth: CGFloat = 152
    static let cardHeight: CGFloat = 132
    static let spacing: CGFloat = 4
    static let padding: CGFloat = 12
    static let cornerRadius: CGFloat = 22
    static let maxColumns = 8

    /// How many cards fit side by side in `maxWidth`, capped at the count.
    static func columnCount(items: Int, maxWidth: CGFloat) -> Int {
        let fit = Int((maxWidth - padding * 2 + spacing) / (cardWidth + spacing))
        return max(1, min(items, fit, maxColumns))
    }

    /// Panel length for `cells` cards in a row or column, with padding.
    static func length(cells: Int, cell: CGFloat) -> CGFloat {
        padding * 2 + CGFloat(cells) * cell + CGFloat(max(0, cells - 1)) * spacing
    }

    /// The perch section: its header, then rows of short tiles.
    static let perchedHeight: CGFloat = 44
    static let perchHeaderHeight: CGFloat = 22
    static let perchHeaderTop: CGFloat = 8
    static let perchHeaderBottom: CGFloat = 4

    /// Height of everything in the scroll view, padding included.
    static func contentHeight(live: Int, perched: Int, columns: Int) -> CGFloat {
        func rows(_ n: Int) -> Int { Int(ceil(Double(n) / Double(max(1, columns)))) }
        var height = padding * 2
        if live > 0 {
            height += CGFloat(rows(live)) * cardHeight + CGFloat(rows(live) - 1) * spacing
        }
        if perched > 0 {
            // With no live cards, the header sits at the top padding.
            height += (live > 0 ? perchHeaderTop : 0) + perchHeaderHeight + perchHeaderBottom
            height += CGFloat(rows(perched)) * perchedHeight + CGFloat(rows(perched) - 1) * spacing
        }
        return height
    }

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        let grid = Array(repeating: GridItem(.fixed(Self.cardWidth), spacing: Self.spacing), count: columns)
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                let indexed = Array(model.items.enumerated())
                let live = indexed.filter { !$0.element.isPerched }
                let perched = indexed.filter { $0.element.isPerched }
                VStack(spacing: 0) {
                    if !live.isEmpty {
                        LazyVGrid(columns: grid, spacing: Self.spacing) {
                            ForEach(live, id: \.element.id) { index, item in
                                SwitcherCard(item: item,
                                             isSelected: index == model.selectedIndex,
                                             hoveredWindow: model.hoveredWindow,
                                             onHover: hover,
                                             onClick: { windowID in onClick(index, windowID) })
                                    .id(item.id)
                            }
                        }
                    }
                    if !perched.isEmpty {
                        PerchHeader()
                            .padding(.top, live.isEmpty ? 0 : Self.perchHeaderTop)
                            .padding(.bottom, Self.perchHeaderBottom)
                        LazyVGrid(columns: grid, spacing: Self.spacing) {
                            ForEach(perched, id: \.element.id) { index, item in
                                PerchedCard(item: item,
                                            isSelected: index == model.selectedIndex,
                                            isHovered: item.entry.windowIDs.contains { $0 == model.hoveredWindow },
                                            onHover: hover,
                                            onClick: { onClick(index, nil) })
                                    .id(item.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, Self.padding)
            }
            // Never show a scroller: a legacy one would eat into the fixed
            // grid width and clip the last column.
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .contentMargins(.vertical, Self.padding, for: .scrollContent)
            .modifier(EdgeFade(active: overflows, height: panelHeight))
            // Keep the selected card in view when there are more than fit.
            .onChange(of: model.selectedIndex) { _, index in
                guard model.items.indices.contains(index) else { return }
                proxy.scrollTo(model.items[index].id)
            }
            .onAppear {
                guard model.items.indices.contains(model.selectedIndex) else { return }
                proxy.scrollTo(model.items[model.selectedIndex].id)
            }
        }
        .background {
            ZStack {
                VisualEffectBackground(cornerRadius: Self.cornerRadius)
                Color(nsColor: .windowBackgroundColor).opacity(isDark ? 0.60 : 0.30)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12),
                                    lineWidth: 0.5))
    }

    private func hover(_ windowID: CGWindowID, _ inside: Bool) {
        if inside {
            model.hoveredWindow = windowID
        } else if model.hoveredWindow == windowID {
            model.hoveredWindow = nil
        }
    }
}

/// Fades the top and bottom 12pt of the scroll view, only when it scrolls.
private struct EdgeFade: ViewModifier {
    let active: Bool
    let height: CGFloat

    func body(content: Content) -> some View {
        if active, height > 24 {
            let edge = 12 / height
            content.mask(LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: edge),
                .init(color: .black, location: 1 - edge),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom))
        } else {
            content
        }
    }
}

// MARK: - Card

struct SwitcherCard: View {
    let item: SwitcherItem
    let isSelected: Bool
    let hoveredWindow: CGWindowID?
    let onHover: (CGWindowID, Bool) -> Void
    /// Called with the clicked window for a pair (left or right half), nil for a single.
    let onClick: (CGWindowID?) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let radius: CGFloat = 10
    private var isDark: Bool { colorScheme == .dark }
    private var hoverAnimation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.10) }

    var body: some View {
        Group {
            if item.isPair {
                pairContent
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Tiled pair: \(item.members[0].title) and \(item.members[1].title)")
            } else {
                singleContent(item.members[0])
                    .accessibilityElement(children: .combine)
            }
        }
        .frame(width: SwitcherView.cardWidth, height: SwitcherView.cardHeight, alignment: .top)
        .background { plates }
        .contentShape(Rectangle())
        .overlay { clickTargets }
    }

    // MARK: Single

    private func singleContent(_ member: SwitcherItem.Member) -> some View {
        VStack(spacing: 0) {
            mark(member, crane: 56, badge: 22)
            Color.clear.frame(height: 6)
            singleTitle(member)
            if member.showsSubtitle {
                Color.clear.frame(height: 3)
                subtitleRow(member)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    private func singleTitle(_ member: SwitcherItem.Member) -> some View {
        lines(Text(member.title), spaceless: member.isSpaceless)
            .font(.system(size: 12, weight: .medium))
            .multilineTextAlignment(.center)
            .allowsTightening(true)
            .foregroundStyle(isSelected ? Self.pillText
                             : member.isDimmed ? Color.primary.opacity(0.6) : Color.primary)
            .modifier(Pill(isOn: isSelected))
            .frame(maxWidth: .infinity)
    }

    /// Two wrapped lines, or one line cut in the middle for spaceless titles.
    @ViewBuilder
    private func lines(_ text: Text, spaceless: Bool) -> some View {
        if spaceless {
            text.lineLimit(1).truncationMode(.middle)
        } else {
            text.lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func subtitleRow(_ member: SwitcherItem.Member) -> some View {
        Group {
            if let color = member.tagColor {
                chip(member, color: Color(nsColor: color))
            } else {
                Text(member.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: 136)
        .frame(height: 17)
    }

    /// The window's one color mark: its tag or Chrome profile, with a glyph
    /// saying which.
    private func chip(_ member: SwitcherItem.Member, color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: member.subtitleKind == .chromeProfile ? "person.crop.circle.fill" : "tag.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(color)
            Text(member.subtitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.leading, 6)
        .padding(.trailing, 7)
        .frame(height: 17)
        .background(Capsule().fill(color.opacity(isDark ? 0.32 : 0.22)))
        .overlay(Capsule().strokeBorder(color.opacity(0.50), lineWidth: 0.5))
    }

    // MARK: Pair

    private var pairContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                pairMember(item.members[0])
                Capsule()
                    .fill(Color.primary.opacity(0.18))
                    .frame(width: 1, height: 30)
                    // Center on the icons, not the icons plus focus dots.
                    .padding(.bottom, 8)
                pairMember(item.members[1])
            }
            .frame(height: 56)
            Color.clear.frame(height: 6)
            VStack(spacing: 0) {
                ForEach(item.members, id: \.window.id) { pairLine($0) }
            }
            Color.clear.frame(height: 3)
            HStack(spacing: 4) {
                Image(systemName: "rectangle.split.2x1").font(.system(size: 10))
                Text("Tiled pair")
            }
            .font(.system(size: 11))
            .foregroundStyle(Color.primary.opacity(0.6))
            .frame(height: 17)
            Spacer(minLength: 0)
        }
        // Two title lines need 2pt more than a single card's layout allows.
        .padding(.top, 8)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    private func isFocus(_ member: SwitcherItem.Member) -> Bool {
        member.window.id == item.entry.focusID
    }

    private func pairMember(_ member: SwitcherItem.Member) -> some View {
        VStack(spacing: 3) {
            mark(member, crane: 48, badge: 19)
            Circle()
                .fill(isFocus(member) ? Color.primary.opacity(0.55) : Color.clear)
                .frame(width: 4, height: 4)
        }
        .frame(width: 48, height: 56, alignment: .top)
    }

    private func pairLine(_ member: SwitcherItem.Member) -> some View {
        let focused = isFocus(member)
        let onPill = focused && isSelected
        let style: Color = onPill ? Self.pillText
            : (focused && !member.isDimmed) ? Color.primary : Color.primary.opacity(0.6)
        return HStack(spacing: 4) {
            if let color = member.tagColor {
                Circle()
                    .fill(Color(nsColor: color))
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(onPill ? Color.white.opacity(0.7) : Color.primary.opacity(0.15),
                                                   lineWidth: 0.5))
            }
            Text(member.title)
                .lineLimit(1)
                .truncationMode(member.isSpaceless ? .middle : .tail)
        }
        .font(.system(size: 12, weight: focused ? .medium : .regular))
        .foregroundStyle(style)
        .modifier(Pill(isOn: onPill))
        .frame(maxWidth: .infinity)
    }

    // MARK: Shared pieces

    /// The window's crane, tinted with its colour, with the app icon tucked
    /// into the bottom-right corner so apps stay easy to tell apart. A
    /// minimized or hidden window fades, and the badge gets a small status
    /// symbol of its own.
    private func mark(_ member: SwitcherItem.Member, crane: CGFloat, badge: CGFloat) -> some View {
        let dim = member.isDimmed ? 0.45 : 1
        let overhang = (badge * 0.18).rounded()
        return ZStack(alignment: .bottomTrailing) {
            // Opacity on each layer, never on the stack, so nothing is
            // composited offscreen.
            CraneView(tint: member.craneTint)
                .frame(width: crane, height: crane)
                .opacity(dim)
            Image(nsImage: member.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: badge, height: badge)
                .opacity(member.isDimmed ? 0.7 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if member.isDimmed {
                        status(member, ring: (badge * 0.64).rounded(), symbol: (badge * 0.5).rounded())
                            .offset(x: overhang, y: overhang)
                    }
                }
                .offset(x: overhang, y: overhang)
        }
        .frame(width: crane, height: crane)
    }

    /// Minimized, or the whole app is hidden (which wins).
    private func status(_ member: SwitcherItem.Member, ring: CGFloat, symbol: CGFloat) -> some View {
        ZStack {
            Circle().fill(Color(nsColor: .windowBackgroundColor)).frame(width: ring, height: ring)
            Image(systemName: member.window.isAppHidden ? "eye.slash.circle.fill" : "minus.circle.fill")
                .font(.system(size: symbol))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color(nsColor: .systemGray))
        }
    }

    static let pillText = Color(nsColor: .alternateSelectedControlTextColor)

    // MARK: Plates and clicks

    /// The selection plate, plus hover plates that fade in under the pointer.
    private var plates: some View {
        let cardShape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        let cardHovered = item.entry.windowIDs.contains { $0 == hoveredWindow }
        return ZStack {
            cardShape
                .fill(Color.primary.opacity(isDark ? 0.14 : 0.10))
                .opacity(isSelected ? 1 : 0)
            if item.isPair {
                // Each half lights up on its own, since clicking a half
                // focuses that window.
                HStack(spacing: 0) {
                    halfPlate(leading: true).opacity(hoveredWindow == item.members[0].window.id ? 1 : 0)
                    halfPlate(leading: false).opacity(hoveredWindow == item.members[1].window.id ? 1 : 0)
                }
                .animation(hoverAnimation, value: hoveredWindow)
            } else {
                cardShape
                    .fill(Color.primary.opacity(0.05))
                    .opacity(cardHovered && !isSelected ? 1 : 0)
                    .animation(hoverAnimation, value: cardHovered)
            }
        }
    }

    private func halfPlate(leading: Bool) -> some View {
        let r = Self.radius
        return UnevenRoundedRectangle(topLeadingRadius: leading ? r : 0,
                                      bottomLeadingRadius: leading ? r : 0,
                                      bottomTrailingRadius: leading ? 0 : r,
                                      topTrailingRadius: leading ? 0 : r,
                                      style: .continuous)
            .fill(Color.primary.opacity(0.05))
            .frame(width: SwitcherView.cardWidth / 2)
    }

    /// A single card is one target. A pair card splits down the middle, so
    /// clicking a half focuses that window.
    private var clickTargets: some View {
        HStack(spacing: 0) {
            if item.isPair {
                ForEach(item.members, id: \.window.id) { member in
                    target(member.window.id) { onClick(member.window.id) }
                }
            } else {
                target(item.members[0].window.id) { onClick(nil) }
            }
        }
    }

    private func target(_ windowID: CGWindowID, action: @escaping () -> Void) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onHover { onHover(windowID, $0) }
            .onTapGesture(perform: action)
    }
}

// MARK: - Perch section

/// "Perched" with a hairline, above the parked windows.
private struct PerchHeader: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "bird").font(.system(size: 10, weight: .semibold))
            Text("Perched").font(.system(size: 11, weight: .semibold))
            Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 0.5)
        }
        .foregroundStyle(Color.primary.opacity(0.6))
        .padding(.leading, 6)
        .frame(height: SwitcherView.perchHeaderHeight)
    }
}

/// A parked window (or pair) in the switcher: a short tile with a small
/// crane, a title and a subtitle. Choosing it brings it back.
private struct PerchedCard: View {
    let item: SwitcherItem
    let isSelected: Bool
    let isHovered: Bool
    let onHover: (CGWindowID, Bool) -> Void
    let onClick: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var focus: SwitcherItem.Member {
        item.members.first { $0.window.id == item.entry.focusID } ?? item.members[0]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 8) {
            cranes
            VStack(alignment: .leading, spacing: 0) {
                Text(item.isPair ? item.members.map(\.title).joined(separator: " + ") : focus.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(focus.isSpaceless ? .middle : .tail)
                    .foregroundStyle(isSelected ? SwitcherCard.pillText : Color.primary.opacity(0.75))
                    .modifier(Pill(isOn: isSelected))
                    // Line the text, not the pill, up with the subtitle.
                    .padding(.leading, -6)
                Text(item.isPair ? "Tiled pair" : focus.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: SwitcherView.cardWidth, height: SwitcherView.perchedHeight)
        .background {
            ZStack {
                shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)).opacity(isSelected ? 1 : 0)
                shape.fill(Color.primary.opacity(0.05)).opacity(isHovered && !isSelected ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isHovered)
            }
        }
        .contentShape(Rectangle())
        .onHover { onHover(item.entry.focusID, $0) }
        .onTapGesture(perform: onClick)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Perched: \(item.members.map(\.title).joined(separator: " and "))")
    }

    /// One crane, or two overlapping for a pair.
    @ViewBuilder
    private var cranes: some View {
        if item.isPair {
            HStack(spacing: -8) {
                ForEach(item.members, id: \.window.id) { PerchCrane(member: $0, size: 22) }
            }
            .frame(width: 36, height: 32)
        } else {
            PerchCrane(member: focus, size: 28).frame(width: 32, height: 32)
        }
    }
}

/// A small crane with its app badge, for perch tiles and the perch row.
struct PerchCrane: View {
    let member: SwitcherItem.Member
    let size: CGFloat

    var body: some View {
        let badge = (size * 0.44).rounded()
        let overhang = (badge * 0.2).rounded()
        ZStack(alignment: .bottomTrailing) {
            CraneView(tint: member.craneTint).frame(width: size, height: size)
            Image(nsImage: member.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: badge, height: badge)
                .offset(x: overhang, y: overhang)
        }
        .frame(width: size, height: size)
    }
}

/// The accent pill behind a selected title. Its padding is always there, so
/// selecting a card only swaps colors and never moves the text.
struct Pill: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background {
                if isOn {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(nsColor: .selectedContentBackgroundColor))
                }
            }
    }
}

/// The frosted HUD material behind the cards: the only blur in the panel.
struct VisualEffectBackground: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        // Behind-window blur ignores SwiftUI clipping, so round it here too
        // or its corners show square.
        let r = cornerRadius
        let mask = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        mask.resizingMode = .stretch
        view.maskImage = mask
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
