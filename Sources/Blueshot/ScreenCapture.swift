import AppKit
import ScreenCaptureKit

struct FrozenScreen {
    let screen: NSScreen
    let image: CGImage
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

@MainActor
enum ScreenCapture {
    private static let askedKey = "requestedScreenCapture"

    /// True if we may capture. Otherwise triggers the system prompt (first time) or explains how to enable it.
    static func ensurePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: askedKey) {
            defaults.set(true, forKey: askedKey)
            if CGRequestScreenCaptureAccess() { return true }
            return false   // the system prompt is showing; don't stack our own alert on it
        }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Blueshot needs Screen Recording access"
        alert.informativeText = "Turn on Blueshot in System Settings → Privacy & Security → Screen & System Audio Recording. If macOS asks, choose “Quit & Reopen”, then press \(Shortcuts.display(for: .capture)) again.\n\nAlready switched on? That entry is for an older copy: select Blueshot, remove it with –, then press \(Shortcuts.display(for: .capture)) and approve again."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { openSettings() }
        return false
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Captures every display at native resolution, before any overlay is shown ("freeze" like Greenshot).
    static func freezeAllScreens() async throws -> [FrozenScreen] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var result: [FrozenScreen] = []
        for screen in NSScreen.screens {
            guard let id = screen.displayID,
                  let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let scale = screen.backingScaleFactor
            let config = SCStreamConfiguration()
            config.width = Int((screen.frame.width * scale).rounded())
            config.height = Int((screen.frame.height * scale).rounded())
            config.showsCursor = false
            config.captureResolution = .best
            config.colorSpaceName = CGColorSpace.sRGB
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            result.append(FrozenScreen(screen: screen, image: image))
        }
        return result
    }
}

/// Runs one capture at a time: freeze → region overlay → clipboard → editor.
@MainActor
final class CaptureController {
    private var overlay: SelectionOverlayController?
    private var busy = false

    func captureRegion() {
        Diagnostics.log("capture requested busy=\(busy) preflight=\(CGPreflightScreenCaptureAccess())")
        guard !busy else { return }
        busy = true
        guard ScreenCapture.ensurePermission() else { busy = false; Diagnostics.log("capture stopped: no permission"); return }
        let front = NSWorkspace.shared.frontmostApplication
        let previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        Task { @MainActor in
            do {
                let frozen = try await ScreenCapture.freezeAllScreens()
                guard !frozen.isEmpty else { busy = false; return }
                let controller = SelectionOverlayController(frozen: frozen) { [weak self] image, scale in
                    self?.overlay = nil
                    self?.busy = false
                    guard let image else { return }   // cancelled: the non-activating overlay never took focus
                    if !EditorWindowController.hasOpenEditors { EditorWindowController.returnApp = previousApp }
                    let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
                    ImageExport.copyToClipboard(image, pointSize: size)
                    EditorWindowController.open(image: image, scale: scale)
                }
                overlay = controller
                controller.show()
            } catch {
                busy = false
                Diagnostics.log("capture failed: \(error)")
                NSApp.activate()
                let alert = NSAlert(error: error)
                alert.messageText = "Couldn't capture the screen"
                alert.informativeText = "\(error.localizedDescription)\n\nCheck that Blueshot is allowed under System Settings → Privacy & Security → Screen & System Audio Recording."
                alert.runModal()
            }
        }
    }
}
