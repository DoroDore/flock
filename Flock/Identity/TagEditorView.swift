import AppKit
import SwiftUI

/// Name and color-tag a window, its Chrome profile, or its whole app.
struct TagEditorView: View {
    struct Target {
        let windowLabel: String
        let appName: String
        let bundleID: String
        let windowID: CGWindowID
        let profile: ChromeProfileResolver.Profile?
    }

    enum Scope: Hashable { case window, profile, app }

    let target: Target
    let tags: TagStore
    let onDone: () -> Void

    @State private var scope: Scope
    @State private var name = ""
    @State private var colorRGB: UInt32?

    /// Eight distinct colors that read on both light and dark backgrounds.
    static let palette: [UInt32] = [
        0xE5484D, 0xF76B15, 0xFFC53D, 0x30A46C, 0x12A594, 0x0090FF, 0x6E56CF, 0xD6409F,
    ]

    init(target: Target, tags: TagStore, onDone: @escaping () -> Void) {
        self.target = target
        self.tags = tags
        self.onDone = onDone
        // Chrome windows default to tagging the whole profile.
        _scope = State(initialValue: target.profile != nil ? .profile : .window)
    }

    private func tagScope(_ scope: Scope) -> TagScope {
        switch scope {
        case .window: return .window(bundleID: target.bundleID, windowID: target.windowID)
        case .profile: return .profile(bundleID: target.bundleID, directory: target.profile?.directory ?? "")
        case .app: return .app(bundleID: target.bundleID)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(target.windowLabel)
                .font(.headline)
                .lineLimit(2)

            Picker("Apply to", selection: $scope) {
                Text("This window").tag(Scope.window)
                if let profile = target.profile {
                    Text("Chrome profile \u{201C}\(profile.name)\u{201D}").tag(Scope.profile)
                }
                Text("All \(target.appName) windows").tag(Scope.app)
            }

            TextField("Name (optional)", text: $name)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                swatch(nil)
                ForEach(Self.palette, id: \.self) { swatch($0) }
                if let profileColor = target.profile?.colorRGB, !Self.palette.contains(profileColor) {
                    Divider().frame(height: 18)
                    swatch(profileColor)
                        .help("Chrome's color for this profile")
                }
            }

            HStack {
                Button("Remove Tag", role: .destructive) {
                    tags.set(nil, for: tagScope(scope))
                    onDone()
                }
                Spacer()
                Button("Cancel") { onDone() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    tags.set(Tag(name: trimmed.isEmpty ? nil : trimmed, colorRGB: colorRGB), for: tagScope(scope))
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear(perform: load)
        .onChange(of: scope) { _, _ in load() }
    }

    private func load() {
        let tag = tags.tag(for: tagScope(scope))
        name = tag?.name ?? ""
        colorRGB = tag?.colorRGB
    }

    private func swatch(_ rgb: UInt32?) -> some View {
        let selected = colorRGB == rgb
        return Button {
            colorRGB = rgb
        } label: {
            ZStack {
                if let rgb {
                    Circle().fill(Color(nsColor: NSColor(rgb: rgb)))
                } else {
                    Circle().strokeBorder(Color.secondary, lineWidth: 1)
                    Image(systemName: "slash.circle").foregroundStyle(.secondary)
                }
            }
            .frame(width: 20, height: 20)
            .overlay(Circle().strokeBorder(Color.primary, lineWidth: selected ? 2 : 0).padding(-3))
        }
        .buttonStyle(.plain)
        .help(rgb == nil ? "No color" : "")
    }
}

@MainActor
final class TagEditorWindowController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?

    func show(target: TagEditorView.Target, tags: TagStore) {
        close()
        let view = TagEditorView(target: target, tags: tags) { [weak self] in
            self?.close()
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Tag Window"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        // Covers Save, Cancel, Remove and the red close button alike.
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { FocusReturn.afterClosing() }
        }
        self.window = window
        FocusReturn.rememberFrontmost()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
        window = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
    }
}
