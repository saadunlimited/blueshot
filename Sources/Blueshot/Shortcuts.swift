import AppKit
import Carbon.HIToolbox

/// A global keyboard shortcut (Carbon key code + Carbon modifier mask).
struct Shortcut: Codable, Equatable {
    var keyCode: Int
    var modifiers: Int

    // ⌘⇧3 is macOS's full-screen screenshot by default; Settings warns until that's moved (the owner moved it to ⌘⇧6).
    static let captureDefault = Shortcut(keyCode: kVK_ANSI_3, modifiers: cmdKey | shiftKey)
    static let historyDefault = Shortcut(keyCode: kVK_ANSI_2, modifiers: cmdKey | shiftKey)

    var key: String { Self.keyName(keyCode) }

    /// "⌘⇧3" style (⌘ before ⇧, as the rest of Blueshot writes it).
    var display: String {
        (modifiers & controlKey != 0 ? "⌃" : "") + (modifiers & optionKey != 0 ? "⌥" : "")
            + (modifiers & cmdKey != 0 ? "⌘" : "") + (modifiers & shiftKey != 0 ? "⇧" : "") + key
    }

    var menuModifiers: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & cmdKey != 0 { f.insert(.command) }
        if modifiers & shiftKey != 0 { f.insert(.shift) }
        if modifiers & optionKey != 0 { f.insert(.option) }
        if modifiers & controlKey != 0 { f.insert(.control) }
        return f
    }

    /// Single character for a menu item's key equivalent ("" for keys menus can't show).
    var menuKey: String { key.count == 1 ? key.lowercased() : "" }

    /// The shortcut a key press makes, or nil if it isn't usable globally (needs ⌘, ⌃ or ⌥; F-keys may stand alone).
    static func from(_ event: NSEvent) -> Shortcut? {
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var m = 0
        if f.contains(.command) { m |= cmdKey }
        if f.contains(.shift) { m |= shiftKey }
        if f.contains(.option) { m |= optionKey }
        if f.contains(.control) { m |= controlKey }
        let code = Int(event.keyCode)
        let isFunctionKey = functionKeys.keys.contains(code)
        guard m & (cmdKey | optionKey | controlKey) != 0 || isFunctionKey else { return nil }
        guard ![kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
                kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function].contains(code) else { return nil }
        return Shortcut(keyCode: code, modifiers: m)
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]
    private static let namedKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ANSI_KeypadEnter: "⌤",
    ]

    /// What's printed on the key in the current keyboard layout (no modifiers: "3", not "#").
    static func keyName(_ code: Int) -> String {
        if let n = functionKeys[code] ?? namedKeys[code] { return n }
        if let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) {
            let layout = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
            var dead: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var len = 0
            let status = layout.withUnsafeBytes { buf -> OSStatus in
                guard let base = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
                return UCKeyTranslate(base, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                      OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &len, &chars)
            }
            if status == noErr, len > 0 {
                let s = String(utf16CodeUnits: chars, count: len).uppercased()
                if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
            }
        }
        return "Key \(code)"
    }
}

/// Saved shortcuts, plus a check for macOS's own screenshot shortcuts (which win over any app's).
@MainActor
enum Shortcuts {
    enum Action: String, CaseIterable {
        case capture, history
        var title: String { self == .capture ? "Capture region" : "Clipboard history" }
        var defaultShortcut: Shortcut { self == .capture ? .captureDefault : .historyDefault }
        var defaultsKey: String { "shortcut.\(rawValue)" }
    }

    static func shortcut(for a: Action) -> Shortcut {
        guard let data = UserDefaults.standard.data(forKey: a.defaultsKey),
              let s = try? JSONDecoder().decode(Shortcut.self, from: data) else { return a.defaultShortcut }
        return s
    }

    static func set(_ s: Shortcut?, for a: Action) {
        if let s, s != a.defaultShortcut, let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: a.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: a.defaultsKey)
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static let changed = Notification.Name("BlueshotShortcutsChanged")

    /// While a shortcut is being recorded, the global hotkeys are released so pressing them records instead of firing.
    static var suspended = false {
        didSet { if suspended != oldValue { NotificationCenter.default.post(name: changed, object: nil) } }
    }

    /// macOS screenshot shortcuts: symbolic hotkey id → (name, key code, Carbon modifiers). All on by default.
    static let systemScreenshotShortcuts: [(id: String, name: String, shortcut: Shortcut)] = [
        ("28", "Save picture of screen as a file", Shortcut(keyCode: kVK_ANSI_3, modifiers: cmdKey | shiftKey)),
        ("29", "Copy picture of screen to the clipboard", Shortcut(keyCode: kVK_ANSI_3, modifiers: cmdKey | shiftKey | controlKey)),
        ("30", "Save picture of selected area as a file", Shortcut(keyCode: kVK_ANSI_4, modifiers: cmdKey | shiftKey)),
        ("31", "Copy picture of selected area to the clipboard", Shortcut(keyCode: kVK_ANSI_4, modifiers: cmdKey | shiftKey | controlKey)),
        ("184", "Screenshot and recording options", Shortcut(keyCode: kVK_ANSI_5, modifiers: cmdKey | shiftKey)),
    ]

    static func readSymbolicHotKeys() -> [String: Any]? {
        CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any]
    }

    /// The name of the macOS shortcut that would swallow `s`, if it's switched on.
    static func systemConflict(for s: Shortcut) -> String? { systemConflict(for: s, symbolicHotKeys: readSymbolicHotKeys()) }

    static func systemConflict(for s: Shortcut, symbolicHotKeys: [String: Any]?) -> String? {
        for entry in systemScreenshotShortcuts {
            var current = entry.shortcut
            var enabled = true
            if let e = symbolicHotKeys?[entry.id] as? [String: Any] {
                enabled = int(e["enabled"]).map { $0 != 0 } ?? true
                if let value = e["value"] as? [String: Any], let raw = value["parameters"] as? [Any] {
                    let p = raw.compactMap(int)
                    guard p.count >= 3 else { continue }
                    let cocoa = NSEvent.ModifierFlags(rawValue: UInt(max(p[2], 0)))
                    var m = 0
                    if cocoa.contains(.command) { m |= cmdKey }
                    if cocoa.contains(.shift) { m |= shiftKey }
                    if cocoa.contains(.option) { m |= optionKey }
                    if cocoa.contains(.control) { m |= controlKey }
                    current = Shortcut(keyCode: p[1], modifiers: m)
                }
            }
            if enabled && current == s { return entry.name }
        }
        return nil
    }

    /// Numbers in the shortcut prefs may be stored as numbers, booleans or (if hand-edited) strings.
    private static func int(_ v: Any?) -> Int? {
        switch v {
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s) ?? (s == "YES" || s == "true" ? 1 : (s == "NO" || s == "false" ? 0 : nil))
        default: return nil
        }
    }

    static func openKeyboardShortcutSettings() {
        let urls = ["x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts",
                    "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"]
        for s in urls { if let u = URL(string: s), NSWorkspace.shared.open(u) { return } }
    }
}

/// A button that shows a shortcut; click it, then press the new keys (Esc cancels, ⌫ resets to default).
@MainActor
final class ShortcutRecorder: NSButton {
    let action_: Shortcuts.Action
    private(set) var isRecording = false
    private var monitor: Any?
    var onChange: (() -> Void)?

    init(action: Shortcuts.Action) {
        action_ = action
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        self.action = #selector(clicked(_:))
        font = .systemFont(ofSize: 13, weight: .medium)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 140).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        title = isRecording ? "Type shortcut…" : Shortcuts.shortcut(for: action_).display
        toolTip = isRecording ? "Press the new shortcut · Esc cancels · ⌫ resets to \(action_.defaultShortcut.display)"
            : "Click to change"
    }

    @objc private func clicked(_ sender: Any?) { isRecording ? stop() : start() }

    func start() {
        isRecording = true
        Shortcuts.suspended = true
        refresh()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isRecording else { return e }
            return self.handle(e) ? nil : e
        }
    }

    func stop() {
        isRecording = false
        Shortcuts.suspended = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        refresh()
    }

    /// Returns true when the key press was used.
    @discardableResult
    func handle(_ e: NSEvent) -> Bool {
        let bare = e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if bare && e.keyCode == UInt16(kVK_Escape) { stop(); return true }
        if bare && (e.keyCode == UInt16(kVK_Delete) || e.keyCode == UInt16(kVK_ForwardDelete)) {
            Shortcuts.set(nil, for: action_)
            stop(); onChange?(); return true
        }
        guard let s = Shortcut.from(e) else { NSSound.beep(); return true }
        let other = Shortcuts.Action.allCases.first { $0 != action_ && Shortcuts.shortcut(for: $0) == s }
        if other != nil { NSSound.beep(); return true }   // already used for the other action
        Shortcuts.set(s, for: action_)
        stop()
        onChange?()
        return true
    }
}
