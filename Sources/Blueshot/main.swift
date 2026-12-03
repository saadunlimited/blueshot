import AppKit

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--write-iconset"), i + 1 < args.count {
    do {
        try AppIcon.writeIconset(to: URL(fileURLWithPath: args[i + 1]))
        exit(0)
    } catch {
        FileHandle.standardError.write("iconset failed: \(error)\n".data(using: .utf8)!)
        exit(1)
    }
}

// Used by build.sh: how many Blueshot windows (editor, settings, capture, history, menus) are on screen right now.
// 0 means it's safe to restart the running copy without interrupting anything.
if args.contains("--count-open-windows") {
    let me = Int(getpid())
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let open = list.filter {
        ($0[kCGWindowOwnerName as String] as? String) == "Blueshot"
            && ($0[kCGWindowOwnerPID as String] as? Int) != me
            && ($0[kCGWindowLayer as String] as? Int) != Int(CGWindowLevelForKey(.statusWindow))   // menu bar icon
            && (($0[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01
    }
    print(open.count)
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    // The self-test never shows a Dock icon or takes focus.
    if args.contains("--selftest") { app.setActivationPolicy(.accessory) }
    if !args.contains("--selftest") { RenameMigration.run() }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
