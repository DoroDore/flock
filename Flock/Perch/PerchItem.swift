import Combine
import CoreGraphics
import Foundation

/// One perched window: enough to find it again and to label its crane.
/// Perching never moves the window, so there's nothing to put back.
struct PerchedWindow: Codable, Equatable {
    let windowID: CGWindowID
    let pid: Int32
    let bundleID: String?
    let appName: String
    var title: String
}

/// One crane on the perch: a single window, or a tiled pair perched together.
struct PerchItem: Codable, Equatable, Identifiable {
    let id: UUID
    /// One window, or two for a pair (left first, as they were tiled).
    var windows: [PerchedWindow]
    /// The window that gets focus when the crane brings the item forward.
    var focusID: CGWindowID

    init(id: UUID = UUID(), windows: [PerchedWindow], focusID: CGWindowID) {
        self.id = id
        self.windows = windows
        self.focusID = focusID
    }

    var isPair: Bool { windows.count == 2 }
    var windowIDs: [CGWindowID] { windows.map(\.windowID) }
    var focusWindow: PerchedWindow? { windows.first { $0.windowID == focusID } ?? windows.first }

    func contains(_ windowID: CGWindowID) -> Bool { windowIDs.contains(windowID) }
}

/// The perched items, newest last. Saved to disk so the cranes survive
/// Flock restarting; window IDs restart after a reboot, so a perch saved in
/// an earlier boot is dropped.
@MainActor
final class PerchStore: ObservableObject {
    nonisolated static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Flock/perch-v2.json")

    @Published private(set) var items: [PerchItem] = []
    private let fileURL: URL?
    private let bootTime: Int

    private struct File: Codable {
        var bootTime: Int
        var items: [PerchItem]
    }

    init(fileURL: URL? = PerchStore.defaultURL, bootTime: Int = TagStore.currentBootTime()) {
        self.fileURL = fileURL
        self.bootTime = bootTime
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return }
        if file.bootTime == bootTime {
            items = file.items
        } else {
            save()
        }
    }

    var isEmpty: Bool { items.isEmpty }

    func item(containing windowID: CGWindowID) -> PerchItem? {
        items.first { $0.contains(windowID) }
    }

    func isPerched(_ windowID: CGWindowID) -> Bool { item(containing: windowID) != nil }

    func add(_ item: PerchItem) {
        items.append(item)
        save()
    }

    func remove(_ id: PerchItem.ID) {
        items.removeAll { $0.id == id }
        save()
    }

    /// Forgets one window (it closed, or its app quit). A pair that loses a
    /// window becomes a single; an empty item goes away.
    func forget(windowID: CGWindowID) {
        guard let index = items.firstIndex(where: { $0.contains(windowID) }) else { return }
        items[index].windows.removeAll { $0.windowID == windowID }
        if items[index].windows.isEmpty {
            items.remove(at: index)
        } else if items[index].focusID == windowID, let other = items[index].windows.first {
            items[index].focusID = other.windowID
        }
        save()
    }

    /// Keeps a perched window's title current, for the crane's label.
    func updateTitle(_ title: String, windowID: CGWindowID) {
        for i in items.indices {
            for j in items[i].windows.indices where items[i].windows[j].windowID == windowID
                && items[i].windows[j].title != title {
                items[i].windows[j].title = title
            }
        }
    }

    func removeAll() {
        items.removeAll()
        save()
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(File(bootTime: bootTime, items: items))
                .write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Flock: couldn't save the perch: \(error.localizedDescription)")
        }
    }
}
