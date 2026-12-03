import AppKit

/// A small local log (~/Library/Logs/Blueshot/blueshot.log) of window/focus state at moments that have
/// misbehaved in the wild, e.g. opening the editor over another app's full-screen space. Never leaves the Mac.
@MainActor
enum Diagnostics {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Blueshot/blueshot.log")

    /// Focus/space state for a window, in one line.
    static func state(_ w: NSWindow?) -> String {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        guard let w else { return "active=\(NSApp.isActive) front=\(front)" }
        return "active=\(NSApp.isActive) policy=\(NSApp.activationPolicy().rawValue) front=\(front) "
            + "key=\(w.isKeyWindow) onActiveSpace=\(w.isOnActiveSpace) visible=\(w.occlusionState.contains(.visible)) "
            + "fullScreenAux=\(w.collectionBehavior.contains(.fullScreenAuxiliary))"
    }

    static func log(_ message: String) {
        guard !Headless.active else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 256_000 {
            try? fm.removeItem(at: url)
        }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
