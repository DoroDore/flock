import AppKit

/// Writes an element's AX subtree as indented text, for exploring what an app
/// exposes (for example, whether Chrome's profile button names the profile).
enum AXTreeDump {
    struct Limits {
        var maxDepth = 25
        var maxNodes = 5000
    }

    /// Roles whose subtrees are web or document content. We note them but
    /// don't descend: a web page can have tens of thousands of nodes, and the
    /// browser's own UI (toolbar, tabs, profile button) lives outside them.
    static let skippedRoles: Set<String> = ["AXWebArea"]

    static func dump(_ root: AXElement, limits: Limits = Limits()) -> String {
        var lines: [String] = []
        var count = 0

        // Every attribute of the root, so we can see what the window itself offers.
        lines.append("Root attributes:")
        for name in root.attributeNames.sorted() {
            lines.append("  \(name) = \(describeValue(root.rawValue(name)))")
        }
        lines.append("")
        lines.append("Tree (role [subrole] title / description / identifier / help / value):")

        func walk(_ element: AXElement, depth: Int) {
            guard count < limits.maxNodes else { return }
            count += 1

            let role = element.role ?? "?"
            var parts = [role]
            if let subrole = element.subrole { parts.append("[\(subrole)]") }
            if let title = element.title, !title.isEmpty { parts.append("title=\(quote(title))") }
            if let desc = element.axDescription, !desc.isEmpty { parts.append("desc=\(quote(desc))") }
            if let ident = element.identifier, !ident.isEmpty { parts.append("id=\(quote(ident))") }
            if let help = element.help, !help.isEmpty { parts.append("help=\(quote(help))") }
            if let value = element.rawValue(kAXValueAttribute) as? String, !value.isEmpty {
                parts.append("value=\(quote(value))")
            }
            lines.append(String(repeating: "  ", count: depth) + parts.joined(separator: " "))

            if skippedRoles.contains(role) {
                lines.append(String(repeating: "  ", count: depth + 1) + "… (web content skipped)")
                return
            }
            guard depth < limits.maxDepth else { return }
            for child in element.children { walk(child, depth: depth + 1) }
        }
        walk(root, depth: 0)

        if count >= limits.maxNodes { lines.append("… stopped at \(limits.maxNodes) nodes") }
        return lines.joined(separator: "\n")
    }

    private static func quote(_ s: String) -> String {
        let oneLine = s.replacingOccurrences(of: "\n", with: "⏎")
        let short = oneLine.count > 160 ? String(oneLine.prefix(160)) + "…" : oneLine
        return "\"\(short)\""
    }

    private static func describeValue(_ value: CFTypeRef?) -> String {
        guard let value else { return "nil" }
        if CFGetTypeID(value) == AXUIElementGetTypeID() {
            let element = AXElement(value as! AXUIElement)
            return "<element \(element.role ?? "?")>"
        }
        if let array = value as? [Any] { return "[\(array.count) items]" }
        if let string = value as? String { return quote(string) }
        return String(describing: value)
    }
}

/// Reads Chrome's profile list (names and colors) from its Local State file.
/// This can't tell which window belongs to which profile, but it can fill a
/// tag picker and supply default colors.
enum ChromeLocalState {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Google/Chrome/Local State")

    static func describeProfiles() -> String {
        guard let data = try? Data(contentsOf: url) else {
            return "Couldn't read \(url.path)"
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = json["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: [String: Any]] else {
            return "Local State has no profile.info_cache"
        }

        var lines = ["Chrome profiles in \(url.path):", ""]
        for (directory, info) in cache.sorted(by: { $0.key < $1.key }) {
            lines.append("\(directory)")
            // Names and colors only; skip account emails and tokens.
            let interesting = info.keys.filter {
                ($0.contains("name") && $0 != "user_name") || $0.contains("color") || $0 == "avatar_icon"
            }
            for key in interesting.sorted() {
                lines.append("  \(key) = \(info[key].map { String(describing: $0) } ?? "nil")")
            }
            lines.append("")
        }
        if let lastUsed = profile["last_used"] as? String { lines.append("last_used = \(lastUsed)") }
        return lines.joined(separator: "\n")
    }
}
