import Combine
import CoreGraphics
import Foundation

/// How a window was parked, which decides how it comes back.
enum ParkMethod: String, Codable {
    /// Moved into a screen corner (the default): restored by moving it back.
    case corner
    /// Minimized, for windows that wouldn't move: restored by unminimizing.
    case minimize
    /// Moved into a corner, then minimized there, so it's out of Mission
    /// Control while its app still has other windows open (hiding the app
    /// would hide those too). Minimizing from the corner keeps the Dock's
    /// animation mostly off screen. Restored by unminimizing, which brings
    /// it back in the corner, out of sight, then moving it back.
    case tucked
}

/// One parked window and everything needed to put it back.
struct ParkedWindow: Codable, Equatable {
    let windowID: CGWindowID
    let pid: Int32
    let bundleID: String?
    let appName: String
    var title: String
    /// Where it was before parking, in AX space.
    let frame: CGRect
    /// Can change after parking: a window that won't stay in its corner
    /// (displays rearranged) gets minimized instead.
    var method: ParkMethod
}

/// A corner-parked window that went away while parked: its app quit, the
/// Mac restarted, or Flock lost track of it. Apps that remember window
/// frames would reopen it in the corner, 1pt showing, so when a window of
/// the same app turns up there, it's moved back to `savedFrame`.
struct ParkRescue: Codable, Equatable {
    let bundleID: String
    var title: String
    /// Where it was before parking.
    let savedFrame: CGRect
    /// Its size while parked, to tell which of an app's windows it is.
    let size: CGSize
    let date: Date
}

/// One crane on the perch: a single window, or a tiled pair parked together.
struct PerchItem: Codable, Equatable, Identifiable {
    let id: UUID
    /// One window, or two for a pair (left first, as they were tiled).
    var windows: [ParkedWindow]
    /// The window that gets focus when the item comes back.
    var focusID: CGWindowID

    init(id: UUID = UUID(), windows: [ParkedWindow], focusID: CGWindowID) {
        self.id = id
        self.windows = windows
        self.focusID = focusID
    }

    var isPair: Bool { windows.count == 2 }
    var windowIDs: [CGWindowID] { windows.map(\.windowID) }
    var focusWindow: ParkedWindow? { windows.first { $0.windowID == focusID } ?? windows.first }

    func contains(_ windowID: CGWindowID) -> Bool { windowIDs.contains(windowID) }
}

/// The parked items, newest last, saved to disk so a crash or quit never
/// strands windows in a corner: on the next launch Flock puts them back.
@MainActor
final class PerchStore: ObservableObject {
    nonisolated static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Flock/perch.json")

    @Published private(set) var items: [PerchItem] = []
    /// Not shown anywhere; see `ParkRescue`.
    private(set) var rescues: [ParkRescue] = []
    private let fileURL: URL?
    private let bootTime: Int
    /// Rescues older than this are dropped: the window isn't coming back.
    static let rescueLifetime: TimeInterval = 7 * 24 * 3600

    private struct File: Codable {
        var bootTime: Int
        var items: [PerchItem]
        var rescues: [ParkRescue]?
    }

    /// - Parameter bootTime: window IDs restart after a reboot, so items
    ///   saved in an earlier boot can't be matched to windows. Their
    ///   corner-parked windows become rescues, in case their apps reopen them.
    init(fileURL: URL? = PerchStore.defaultURL, bootTime: Int = TagStore.currentBootTime(),
         now: Date = Date()) {
        self.fileURL = fileURL
        self.bootTime = bootTime
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return }
        rescues = (file.rescues ?? []).filter { now.timeIntervalSince($0.date) < Self.rescueLifetime }
        if file.bootTime == bootTime {
            items = file.items
        } else {
            for item in file.items {
                for parked in item.windows { addRescue(for: parked, parkedSize: parked.frame.size, now: now) }
            }
            save()
        }
    }

    var isEmpty: Bool { items.isEmpty }

    func item(containing windowID: CGWindowID) -> PerchItem? {
        items.first { $0.contains(windowID) }
    }

    func isParked(_ windowID: CGWindowID) -> Bool { item(containing: windowID) != nil }

    func add(_ item: PerchItem) {
        items.append(item)
        save()
    }

    /// Replaces an item with the same ID (or adds it).
    func replace(_ item: PerchItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
        save()
    }

    func updateMethod(_ method: ParkMethod, windowID: CGWindowID) {
        for i in items.indices {
            for j in items[i].windows.indices where items[i].windows[j].windowID == windowID {
                items[i].windows[j].method = method
            }
        }
        save()
    }

    // MARK: Rescues

    /// Remembers a corner-parked window that's going away. Minimized ones
    /// need nothing: they reopen minimized, which is visible in the Dock.
    func addRescue(for parked: ParkedWindow, parkedSize: CGSize, now: Date = Date()) {
        guard parked.method == .corner, let bundleID = parked.bundleID else { return }
        rescues.append(ParkRescue(bundleID: bundleID, title: parked.title, savedFrame: parked.frame,
                                  size: parkedSize, date: now))
        save()
    }

    /// The rescue for a window of `bundleID` that just appeared in a corner:
    /// the one with the same size, preferring the same title. Removes it.
    func takeRescue(bundleID: String, size: CGSize, title: String) -> ParkRescue? {
        let candidates = rescues.indices.filter {
            rescues[$0].bundleID == bundleID
                && abs(rescues[$0].size.width - size.width) <= 2
                && abs(rescues[$0].size.height - size.height) <= 2
        }
        guard let index = candidates.first(where: { rescues[$0].title == title }) ?? candidates.first
        else { return nil }
        let rescue = rescues.remove(at: index)
        save()
        return rescue
    }

    func hasRescues(for bundleID: String) -> Bool {
        rescues.contains { $0.bundleID == bundleID }
    }

    func remove(_ id: PerchItem.ID) {
        items.removeAll { $0.id == id }
        save()
    }

    /// Forgets one window (it closed, or you brought it back yourself). A
    /// pair that loses a window becomes a single; an empty item goes away.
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

    /// Keeps a parked window's title current, for the perch label.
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
            try encoder.encode(File(bootTime: bootTime, items: items, rescues: rescues))
                .write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Flock: couldn't save the perch: \(error.localizedDescription)")
        }
    }
}
