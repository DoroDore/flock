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
        // screen width, and as many rows as fit in 90% of its height. More
        // windows than that scroll.
        let columns = SwitcherView.columnCount(items: model.items.count, maxWidth: visible.width * 0.9)
        let rows = max(1, Int(ceil(Double(model.items.count) / Double(columns))))
        let width = SwitcherView.length(cells: columns, cell: SwitcherView.cardWidth)
        let height = min(SwitcherView.length(cells: rows, cell: SwitcherView.cardHeight), visible.height * 0.9)
        hosting.rootView = SwitcherView(model: model, onClick: hosting.rootView.onClick, columns: columns)
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2,
                              width: width, height: height), display: true)
        panel.orderFrontRegardless()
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

    static let cardWidth: CGFloat = 148
    static let cardHeight: CGFloat = 140
    static let spacing: CGFloat = 8
    static let padding: CGFloat = 14

    /// How many cards fit side by side in `maxWidth`, capped at the count.
    static func columnCount(items: Int, maxWidth: CGFloat) -> Int {
        let fit = Int((maxWidth - padding * 2 + spacing) / (cardWidth + spacing))
        return max(1, min(items, fit))
    }

    /// Panel length for `cells` cards in a row or column, with padding.
    static func length(cells: Int, cell: CGFloat) -> CGFloat {
        padding * 2 + CGFloat(cells) * cell + CGFloat(max(0, cells - 1)) * spacing
    }

    var body: some View {
        let grid = Array(repeating: GridItem(.fixed(Self.cardWidth), spacing: Self.spacing), count: columns)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: grid, spacing: Self.spacing) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        SwitcherCard(item: item, isSelected: index == model.selectedIndex) { windowID in
                            onClick(index, windowID)
                        }
                        .id(item.id)
                    }
                }
                .padding(Self.padding)
            }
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
        .background(VisualEffectBackground())
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }
}

struct SwitcherCard: View {
    let item: SwitcherItem
    let isSelected: Bool
    /// Called with the clicked window for a pair (left or right half), nil for a single.
    let onClick: (CGWindowID?) -> Void

    var body: some View {
        VStack(spacing: 6) {
            if item.isPair {
                pairIcons
            } else {
                singleIcon(item.members[0])
            }
            titles
            subtitle
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(width: SwitcherView.cardWidth, height: SwitcherView.cardHeight)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.35) : Color.clear)
        )
        .overlay(alignment: .top) { tagBars }
        .contentShape(Rectangle())
        .overlay { clickTargets }
    }

    // MARK: Icons

    private func singleIcon(_ member: SwitcherItem.Member) -> some View {
        let dimmed = member.window.isMinimized || member.window.isAppHidden
        return ZStack(alignment: .bottomTrailing) {
            Image(nsImage: member.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
            if dimmed {
                Image(systemName: member.window.isMinimized ? "minus.circle.fill" : "eye.slash.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.white, .gray)
                    .offset(x: 4, y: 4)
            }
        }
        .opacity(dimmed ? 0.6 : 1)
    }

    /// Two icons in a split frame, mirroring how the windows are tiled.
    private var pairIcons: some View {
        HStack(spacing: 2) {
            ForEach(item.members, id: \.window.id) { member in
                Image(nsImage: member.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
                    .frame(width: 54, height: 64)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(member.window.id == item.entry.focusID ? 0.14 : 0.06))
                    )
            }
        }
    }

    // MARK: Text

    @ViewBuilder
    private var titles: some View {
        if item.isPair {
            // One line per window, left then right.
            VStack(spacing: 1) {
                ForEach(item.members, id: \.window.id) { member in
                    Text(member.title)
                        .font(.system(size: 11, weight: member.window.id == item.entry.focusID ? .semibold : .regular))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .top)
        } else {
            Text(item.members[0].title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .top)
        }
    }

    private var subtitle: some View {
        HStack(spacing: 4) {
            if item.isPair {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                Text("Tiled pair")
            } else {
                if let color = item.members[0].tagColor {
                    Circle().fill(Color(nsColor: color)).frame(width: 7, height: 7)
                }
                Text(item.members[0].subtitle)
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// Thin bars in each window's tag color: one centered bar for a single,
    /// one over each half for a pair.
    private var tagBars: some View {
        HStack(spacing: 18) {
            ForEach(item.members, id: \.window.id) { member in
                if let color = member.tagColor {
                    Capsule().fill(Color(nsColor: color)).frame(width: item.isPair ? 28 : 36, height: 3)
                } else if item.isPair {
                    Color.clear.frame(width: 28, height: 3)
                }
            }
        }
        .padding(.top, 3)
    }

    // MARK: Clicks

    /// A single card is one target. A pair card splits down the middle, so
    /// clicking a half focuses that window.
    private var clickTargets: some View {
        HStack(spacing: 0) {
            if item.isPair {
                ForEach(item.members, id: \.window.id) { member in
                    Color.clear.contentShape(Rectangle()).onTapGesture { onClick(member.window.id) }
                }
            } else {
                Color.clear.contentShape(Rectangle()).onTapGesture { onClick(nil) }
            }
        }
    }
}

/// The frosted HUD background used behind the cards.
struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
