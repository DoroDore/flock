import os

/// Unified logging. View in Xcode's console, or in Console.app by filtering on
/// subsystem `net.theozhu.Flock`. From a terminal:
///     log stream --predicate 'subsystem == "net.theozhu.Flock"'
enum Log {
    private static let subsystem = "net.theozhu.Flock"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let ax = Logger(subsystem: subsystem, category: "ax")
    static let tracker = Logger(subsystem: subsystem, category: "tracker")
    static let pairs = Logger(subsystem: subsystem, category: "pairs")
    static let activation = Logger(subsystem: subsystem, category: "activation")
    static let perch = Logger(subsystem: subsystem, category: "perch")
}
