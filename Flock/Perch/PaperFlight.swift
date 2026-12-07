import AppKit
import SwiftUI

/// The sheet of paper that flies from a window to its crane when the window
/// parks, and back out when it returns (`PaperFlightPath`). It can't show
/// the window's contents (that would need Screen Recording), so it's plain
/// paper in the crane's colour with the app's icon on it.
///
/// Drawn in its own panel over the main display, which ignores the mouse
/// and is only on screen while something is flying.
@MainActor
final class PaperFlightController {
    struct Flight: Identifiable {
        let id = UUID()
        /// The window's frame, in AX space.
        let window: CGRect
        /// The crane's box, in AX space.
        let crane: CGRect
        let tint: NSColor
        let icon: NSImage
        /// True for parking (window to crane), false for coming back.
        let toPerch: Bool
        let duration: Double
        /// How much of the flight the sheet spends fading in or out over the
        /// window (`PaperFlightPath`).
        var appear = 0.08
    }

    private let model = FlightModel()
    private var panel: NSPanel?

    func fly(_ flights: [Flight]) {
        // Not over a full-screen app, where the perch is hidden too.
        guard !flights.isEmpty, let screen = NSScreen.screens.first,
              !FullScreenSpace.isShowing(on: screen) else { return }
        let panel = self.panel ?? makePanel()
        if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false) }
        model.flights += flights
        panel.orderFrontRegardless()
        let ids = Set(flights.map(\.id))
        let longest = flights.map(\.duration).max() ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + longest + 0.05) { [weak self] in
            guard let self else { return }
            model.flights.removeAll { ids.contains($0.id) }
            if model.flights.isEmpty { self.panel?.orderOut(nil) }
        }
    }

    func cancelAll() {
        model.flights = []
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        // Just above the perch, so the paper lands on top of the branch.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: FlightLayer(model: model))
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        return panel
    }
}

@MainActor
private final class FlightModel: ObservableObject {
    @Published var flights: [PaperFlightController.Flight] = []
}

/// Every sheet in flight. The panel covers the main display, whose top-left
/// is AX space's origin, so AX rects can be used as they are.
private struct FlightLayer: View {
    @ObservedObject var model: FlightModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.flights) { FlyingSheet(flight: $0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct FlyingSheet: View {
    let flight: PaperFlightController.Flight
    @State private var progress: Double

    init(flight: PaperFlightController.Flight) {
        self.flight = flight
        _progress = State(initialValue: flight.toPerch ? 0 : 1)
    }

    var body: some View {
        PaperSheet(progress: progress, flight: flight)
            .onAppear {
                withAnimation(.linear(duration: flight.duration)) { progress = flight.toPerch ? 1 : 0 }
            }
    }
}

/// One sheet at `progress` along its flight: paper with a dog-eared corner
/// folding over, the app's icon on it.
private struct PaperSheet: View, Animatable {
    var progress: Double
    let flight: PaperFlightController.Flight

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let f = PaperFlightPath.frame(at: progress, from: flight.window, to: flight.crane, appear: flight.appear)
        let dark = colorScheme == .dark
        let base = CraneView.components(of: flight.tint, dark: dark)
        let tint = CraneArt.displayTint(r: base.r, g: base.g, b: base.b, darkBackground: dark)
        let paper = CraneView.color(CraneView.shaded(tint, 0.12 + 0.72 * f.paleness))
        let flap = CraneView.color(CraneView.shaded(tint, -0.08 + 0.5 * f.paleness))
        let crease = CraneView.color(CraneView.shaded(tint, -0.35)).opacity(0.35)
        let pixel = 1 / max(1, displayScale)
        let iconSide = min(72, min(f.size.width, f.size.height) * 0.3)
        Canvas { context, size in
            let w = size.width, h = size.height
            // The top-right corner folds down over the sheet.
            let d = CGFloat(f.fold) * min(w, h) * 0.45
            var sheet = Path()
            sheet.addLines([CGPoint(x: 0, y: 0), CGPoint(x: w - d, y: 0), CGPoint(x: w, y: d),
                            CGPoint(x: w, y: h), CGPoint(x: 0, y: h)])
            sheet.closeSubpath()
            context.fill(sheet, with: .color(paper))
            context.stroke(sheet, with: .color(crease), lineWidth: pixel)
            guard d > 0.5 else { return }
            var corner = Path()
            corner.addLines([CGPoint(x: w - d, y: 0), CGPoint(x: w, y: d), CGPoint(x: w - d, y: d)])
            corner.closeSubpath()
            context.fill(corner, with: .color(flap))
            context.stroke(corner, with: .color(crease), lineWidth: pixel)
        }
        .frame(width: f.size.width, height: f.size.height)
        .overlay {
            Image(nsImage: flight.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: iconSide, height: iconSide)
                .opacity(f.iconOpacity)
        }
        .rotationEffect(.degrees(f.rotation))
        .shadow(color: .black.opacity(dark ? 0.45 : 0.22), radius: 1.5 + 7 * f.paleness, y: 1 + 3 * f.paleness)
        .opacity(f.opacity)
        .position(f.center)
        .allowsHitTesting(false)
    }
}
