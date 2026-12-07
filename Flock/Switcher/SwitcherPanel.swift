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

    init(model: SwitcherModel, onClick: @escaping (Int) -> Void) {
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
    let onClick: (Int) -> Void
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
                        SwitcherCard(item: item, isSelected: index == model.selectedIndex)
                            .contentShape(Rectangle())
                            .onTapGesture { onClick(index) }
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

    private var isDimmed: Bool { item.window.isMinimized || item.window.isAppHidden }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: item.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
                if isDimmed {
                    Image(systemName: item.window.isMinimized ? "minus.circle.fill" : "eye.slash.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.white, .gray)
                        .offset(x: 4, y: 4)
                }
            }
            .opacity(isDimmed ? 0.6 : 1)

            Text(item.title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .top)

            HStack(spacing: 4) {
                if let color = item.tagColor {
                    Circle().fill(Color(nsColor: color)).frame(width: 7, height: 7)
                }
                Text(item.subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(width: SwitcherView.cardWidth, height: SwitcherView.cardHeight)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.35) : Color.clear)
        )
        .overlay(alignment: .top) {
            // A thin bar in the tag color, so tagged windows stand out.
            if let color = item.tagColor {
                Capsule().fill(Color(nsColor: color)).frame(width: 36, height: 3).padding(.top, 3)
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
