import AppKit
import Carbon.HIToolbox

/// A keyboard shortcut (Carbon key code + Carbon modifier mask). Modifiers may be 0 for editor keys like "R".
struct Shortcut: Codable, Equatable, Hashable {
    var keyCode: Int
    var modifiers: Int

    init(keyCode: Int, modifiers: Int) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(_ keyCode: Int, _ modifiers: Int = 0) { self.init(keyCode: keyCode, modifiers: modifiers) }

    // ⌘⇧3 is macOS's full-screen screenshot by default; Settings warns until that's moved.
    static let captureDefault = Shortcut(kVK_ANSI_3, cmdKey | shiftKey)
    static let historyDefault = Shortcut(kVK_ANSI_2, cmdKey | shiftKey)

    var key: String { Self.keyName(keyCode) }

    /// "⌘⇧3" style (⌘ before ⇧, as the rest of Blueshot writes it).
    var display: String {
        (modifiers & controlKey != 0 ? "⌃" : "") + (modifiers & optionKey != 0 ? "⌥" : "")
            + (modifiers & cmdKey != 0 ? "⌘" : "") + (modifiers & shiftKey != 0 ? "⇧" : "") + key
    }

    /// Has ⌘, ⌥ or ⌃ (so it can't be ordinary typing).
    var hasCommandModifier: Bool { modifiers & (cmdKey | optionKey | controlKey) != 0 }
    var isFunctionKey: Bool { Self.functionKeys.keys.contains(keyCode) }
    var isArrow: Bool { [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(keyCode) }

    var menuModifiers: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & cmdKey != 0 { f.insert(.command) }
        if modifiers & shiftKey != 0 { f.insert(.shift) }
        if modifiers & optionKey != 0 { f.insert(.option) }
        if modifiers & controlKey != 0 { f.insert(.control) }
        return f
    }

    /// The character a menu item's key equivalent needs ("" for keys menus can't show).
    var menuKey: String {
        func fn(_ c: Int) -> String { String(UnicodeScalar(UInt16(c)).map(Character.init) ?? " ") }
        switch keyCode {
        case kVK_Return: return "\r"
        case kVK_ANSI_KeypadEnter: return "\u{3}"
        case kVK_Tab: return "\t"
        case kVK_Space: return " "
        case kVK_Delete: return "\u{8}"
        case kVK_Escape: return "\u{1b}"
        case kVK_ForwardDelete: return fn(NSDeleteFunctionKey)
        case kVK_UpArrow: return fn(NSUpArrowFunctionKey)
        case kVK_DownArrow: return fn(NSDownArrowFunctionKey)
        case kVK_LeftArrow: return fn(NSLeftArrowFunctionKey)
        case kVK_RightArrow: return fn(NSRightArrowFunctionKey)
        case kVK_Home: return fn(NSHomeFunctionKey)
        case kVK_End: return fn(NSEndFunctionKey)
        case kVK_PageUp: return fn(NSPageUpFunctionKey)
        case kVK_PageDown: return fn(NSPageDownFunctionKey)
        default:
            if let name = Self.functionKeys[keyCode], let n = Int(name.dropFirst()) { return fn(NSF1FunctionKey + n - 1) }
            return key.count == 1 ? key.lowercased() : ""
        }
    }

    /// The shortcut a key press makes, or nil if it isn't usable globally (needs ⌘, ⌃ or ⌥; F-keys may stand alone).
    static func from(_ event: NSEvent) -> Shortcut? {
        guard let s = any(event), s.hasCommandModifier || s.isFunctionKey else { return nil }
        return s
    }

    /// Any key press as a shortcut, bare keys included (nil only for a lone modifier key).
    static func any(_ event: NSEvent) -> Shortcut? {
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var m = 0
        if f.contains(.command) { m |= cmdKey }
        if f.contains(.shift) { m |= shiftKey }
        if f.contains(.option) { m |= optionKey }
        if f.contains(.control) { m |= controlKey }
        let code = Int(event.keyCode)
        guard ![kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
                kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function].contains(code) else { return nil }
        return Shortcut(keyCode: code, modifiers: m)
    }

    static let functionKeys: [Int: String] = [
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

/// Every action Blueshot has a key for, with its default, plus the user's own choices (saved in UserDefaults).
@MainActor
enum Shortcuts {
    /// Where a shortcut works. Two actions may share keys only if they never work in the same place.
    enum Zone { case everywhere, editor, history }

    enum Group: String, CaseIterable {
        case global = "Anywhere on your Mac"
        case app = "Blueshot"
        case tools = "Tools"
        case colours = "Colours"
        case editor = "Editor"
        case text = "Text"
        case arrange = "Arrange"
        case view = "View"
        case history = "Clipboard history window"
    }

    enum Action: String, CaseIterable {
        case capture, history
        case openImage, settings, keyboardShortcuts, closeAllEditors, hide
        case toolSelect, toolRectangle, toolEllipse, toolArrow, toolLine, toolText, toolPen, toolHighlighter, toolStep, toolCrop
        case colour1, colour2, colour3, colour4, colour5, colour6, colour7
        case copyAndClose, copy, save, close, undo, redo, cut, paste, delete, selectAll, minimize
        case bold, italic, underline, bigger, smaller
        case bringToFront, bringForward, sendBackward, sendToBack
        case zoomIn, zoomOut, actualSize, zoomToFit
        case historyPaste, historyPastePlain, historyCopy, historyPin, historyDelete, historyFilter

        static let globals: [Action] = [.capture, .history]
        static let tools: [Action] = [.toolSelect, .toolRectangle, .toolEllipse, .toolArrow, .toolLine, .toolText,
                                      .toolPen, .toolHighlighter, .toolStep, .toolCrop]
        static let colours: [Action] = [.colour1, .colour2, .colour3, .colour4, .colour5, .colour6, .colour7]

        var defaultsKey: String { "shortcut.\(rawValue)" }

        var tool: Tool? { Self.tools.firstIndex(of: self).map { Tool.allCases[$0] } }
        var colourIndex: Int? { Self.colours.firstIndex(of: self) }

        var group: Group {
            if tool != nil { return .tools }
            if colourIndex != nil { return .colours }
            switch self {
            case .capture, .history: return .global
            case .openImage, .settings, .keyboardShortcuts, .closeAllEditors, .hide: return .app
            case .bold, .italic, .underline, .bigger, .smaller: return .text
            case .bringToFront, .bringForward, .sendBackward, .sendToBack: return .arrange
            case .zoomIn, .zoomOut, .actualSize, .zoomToFit: return .view
            case .historyPaste, .historyPastePlain, .historyCopy, .historyPin, .historyDelete, .historyFilter: return .history
            default: return .editor
            }
        }

        var zone: Zone {
            switch group {
            case .global: return .everywhere
            case .history: return .history
            default: return .editor
            }
        }

        var title: String {
            if let tool { return tool.title }
            if let i = colourIndex { return Palette.colors[i].name }
            switch self {
            case .capture: return "Capture region"
            case .history: return "Clipboard history"
            case .openImage: return "Open image…"
            case .settings: return "Settings…"
            case .keyboardShortcuts: return "Keyboard shortcuts…"
            case .closeAllEditors: return "Close all editors"
            case .hide: return "Hide Blueshot"
            case .copyAndClose: return "Copy & close"
            case .copy: return "Copy"
            case .save: return "Save…"
            case .close: return "Close window"
            case .undo: return "Undo"
            case .redo: return "Redo"
            case .cut: return "Cut"
            case .paste: return "Paste (text or a picture)"
            case .delete: return "Delete selection"
            case .selectAll: return "Select all"
            case .minimize: return "Minimize"
            case .bold: return "Bold"
            case .italic: return "Italic"
            case .underline: return "Underline"
            case .bigger: return "Bigger text"
            case .smaller: return "Smaller text"
            case .bringToFront: return "Bring to front"
            case .bringForward: return "Bring forward"
            case .sendBackward: return "Send backward"
            case .sendToBack: return "Send to back"
            case .zoomIn: return "Zoom in"
            case .zoomOut: return "Zoom out"
            case .actualSize: return "Actual size"
            case .zoomToFit: return "Zoom to fit"
            case .historyPaste: return "Paste into your app"
            case .historyPastePlain: return "Paste as plain text"
            case .historyCopy: return "Copy only"
            case .historyPin: return "Pin / unpin"
            case .historyDelete: return "Delete item"
            case .historyFilter: return "Next filter (All / Text / Images / Files)"
            default: return rawValue
            }
        }

        var defaultShortcut: Shortcut? {
            let cmd = cmdKey, sh = shiftKey, opt = optionKey
            if let tool { return Shortcut(Self.letterCodes[tool.shortcut] ?? kVK_ANSI_V) }
            if let i = colourIndex { return Shortcut([kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7][i]) }
            switch self {
            case .capture: return .captureDefault
            case .history: return .historyDefault
            case .openImage: return Shortcut(kVK_ANSI_O, cmd)
            case .settings: return Shortcut(kVK_ANSI_Comma, cmd)
            case .keyboardShortcuts: return Shortcut(kVK_ANSI_K, cmd | opt)
            case .closeAllEditors: return Shortcut(kVK_ANSI_Q, cmd)
            case .hide: return Shortcut(kVK_ANSI_H, cmd)
            case .copyAndClose: return Shortcut(kVK_Return)
            case .copy: return Shortcut(kVK_ANSI_C, cmd)
            case .save: return Shortcut(kVK_ANSI_S, cmd)
            case .close: return Shortcut(kVK_ANSI_W, cmd)
            case .undo: return Shortcut(kVK_ANSI_Z, cmd)
            case .redo: return Shortcut(kVK_ANSI_Z, cmd | sh)
            case .cut: return Shortcut(kVK_ANSI_X, cmd)
            case .paste: return Shortcut(kVK_ANSI_V, cmd)
            case .delete: return Shortcut(kVK_Delete)
            case .selectAll: return Shortcut(kVK_ANSI_A, cmd)
            case .minimize: return Shortcut(kVK_ANSI_M, cmd)
            case .bold: return Shortcut(kVK_ANSI_B, cmd)
            case .italic: return Shortcut(kVK_ANSI_I, cmd)
            case .underline: return Shortcut(kVK_ANSI_U, cmd)
            case .bigger: return Shortcut(kVK_UpArrow, cmd)
            case .smaller: return Shortcut(kVK_DownArrow, cmd)
            case .bringToFront: return Shortcut(kVK_ANSI_RightBracket, cmd | opt)
            case .bringForward: return Shortcut(kVK_ANSI_RightBracket, cmd)
            case .sendBackward: return Shortcut(kVK_ANSI_LeftBracket, cmd)
            case .sendToBack: return Shortcut(kVK_ANSI_LeftBracket, cmd | opt)
            case .zoomIn: return Shortcut(kVK_ANSI_Equal, cmd)
            case .zoomOut: return Shortcut(kVK_ANSI_Minus, cmd)
            case .actualSize: return Shortcut(kVK_ANSI_0, cmd)
            case .zoomToFit: return Shortcut(kVK_ANSI_9, cmd)
            case .historyPaste: return Shortcut(kVK_Return)
            case .historyPastePlain: return Shortcut(kVK_Return, sh)
            case .historyCopy: return Shortcut(kVK_Return, cmd)
            case .historyPin: return Shortcut(kVK_ANSI_P, cmd)
            case .historyDelete: return Shortcut(kVK_Delete, cmd)
            case .historyFilter: return Shortcut(kVK_ANSI_T, cmd)
            default: return nil
            }
        }

        static let letterCodes: [String: Int] = [
            "v": kVK_ANSI_V, "r": kVK_ANSI_R, "e": kVK_ANSI_E, "a": kVK_ANSI_A, "l": kVK_ANSI_L,
            "t": kVK_ANSI_T, "p": kVK_ANSI_P, "h": kVK_ANSI_H, "n": kVK_ANSI_N, "c": kVK_ANSI_C,
        ]

        /// The menu command this runs (nil for tools, colours and the editor's own keys).
        var selector: Selector? {
            switch self {
            case .openImage: return #selector(AppDelegate.openImage(_:))
            case .settings: return #selector(AppDelegate.openSettings(_:))
            case .keyboardShortcuts: return #selector(AppDelegate.openKeyboardShortcuts(_:))
            case .closeAllEditors: return #selector(AppDelegate.closeAllEditors(_:))
            case .hide: return #selector(NSApplication.hide(_:))
            case .copy: return #selector(NSText.copy(_:))
            case .save: return #selector(EditorWindowController.saveImage(_:))
            case .close: return #selector(NSWindow.performClose(_:))
            case .undo: return #selector(CanvasView.undo(_:))
            case .redo: return #selector(CanvasView.redo(_:))
            case .cut: return #selector(NSText.cut(_:))
            case .paste: return #selector(NSText.paste(_:))
            case .selectAll: return #selector(NSText.selectAll(_:))
            case .minimize: return #selector(NSWindow.performMiniaturize(_:))
            case .bold: return #selector(EditorWindowController.toggleTextBold(_:))
            case .italic: return #selector(EditorWindowController.toggleTextItalic(_:))
            case .underline: return #selector(EditorWindowController.toggleTextUnderline(_:))
            case .bigger: return #selector(EditorWindowController.increaseFontSize(_:))
            case .smaller: return #selector(EditorWindowController.decreaseFontSize(_:))
            case .bringToFront: return #selector(CanvasView.bringToFront(_:))
            case .bringForward: return #selector(CanvasView.bringForward(_:))
            case .sendBackward: return #selector(CanvasView.sendBackward(_:))
            case .sendToBack: return #selector(CanvasView.sendToBack(_:))
            case .zoomIn: return #selector(EditorWindowController.zoomIn(_:))
            case .zoomOut: return #selector(EditorWindowController.zoomOut(_:))
            case .actualSize: return #selector(EditorWindowController.zoomActualSize(_:))
            case .zoomToFit: return #selector(EditorWindowController.zoomToFit(_:))
            default: return nil
            }
        }
    }

    // MARK: Saved choices

    private static let noneCode = -1

    /// The current shortcut, or nil if the user removed it.
    static func shortcut(for a: Action) -> Shortcut? {
        guard let data = UserDefaults.standard.data(forKey: a.defaultsKey),
              let s = try? JSONDecoder().decode(Shortcut.self, from: data) else { return a.defaultShortcut }
        return s.keyCode == noneCode ? nil : s
    }

    /// Saves a shortcut; nil puts back the default.
    static func set(_ s: Shortcut?, for a: Action) {
        if let s, s != a.defaultShortcut, let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: a.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: a.defaultsKey)
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// Leaves the action without a shortcut.
    static func clear(_ a: Action) {
        if a.defaultShortcut == nil { return set(nil, for: a) }
        if let data = try? JSONEncoder().encode(Shortcut(noneCode, 0)) { UserDefaults.standard.set(data, forKey: a.defaultsKey) }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func isDefault(_ a: Action) -> Bool { UserDefaults.standard.object(forKey: a.defaultsKey) == nil }

    static func resetAll() {
        for a in Action.allCases { UserDefaults.standard.removeObject(forKey: a.defaultsKey) }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func display(for a: Action) -> String { shortcut(for: a)?.display ?? "" }

    /// The action a key press runs in `zone` (global shortcuts are handled by the system hotkeys, not here).
    static func action(for s: Shortcut, in zone: Zone) -> Action? {
        Action.allCases.first { $0.zone == zone && shortcut(for: $0) == s }
    }

    static func overlaps(_ a: Zone, _ b: Zone) -> Bool { a == .everywhere || b == .everywhere || a == b }

    /// Why `s` can't be used for `a`, or nil if it can.
    static func problem(with s: Shortcut, for a: Action) -> String? {
        if s.keyCode == kVK_Escape { return "Esc is reserved: it cancels and backs out." }
        switch a.zone {
        case .everywhere:
            if !s.hasCommandModifier && !s.isFunctionKey {
                return "Shortcuts that work anywhere need ⌘, ⌥ or ⌃ (or an F-key on its own)."
            }
        case .editor:
            if s.isArrow && s.modifiers & ~shiftKey == 0 { return "Arrow keys (and ⇧ arrows) move the selection in the editor." }
        case .history:
            if s.isArrow || [kVK_PageUp, kVK_PageDown].contains(s.keyCode) { return "Arrow and page keys move through the list." }
            if s.modifiers == cmdKey && ([kVK_ANSI_C, kVK_ANSI_W] + HistoryPanelController.digitKeys).contains(s.keyCode) {
                return "\(s.display) is reserved in the history window (⌘C copy, ⌘W close, ⌘1–9 paste a row)."
            }
        }
        if let other = Action.allCases.first(where: { $0 != a && overlaps($0.zone, a.zone) && shortcut(for: $0) == s }) {
            return "\(s.display) is already used for “\(other.title)” (\(other.group.rawValue)). Change that one first."
        }
        return nil
    }

    // MARK: Menus

    /// Key equivalent for a menu item running `a`. Bare keys (like R) stay out of menus so they never fire while you
    /// type in a text box; the editor handles them itself. Copy & close keeps ⌘ + its key in the menu for that reason.
    static func menuEquivalent(for a: Action) -> (key: String, modifiers: NSEvent.ModifierFlags) {
        guard let s = shortcut(for: a) else { return ("", []) }
        if s.hasCommandModifier || s.isFunctionKey { return (s.menuKey, s.menuModifiers) }
        if a == .copyAndClose { return (s.menuKey, s.menuModifiers.union(.command)) }
        return ("", [])
    }

    static func apply(_ a: Action, to item: NSMenuItem) {
        let e = menuEquivalent(for: a)
        item.keyEquivalent = e.key
        item.keyEquivalentModifierMask = e.modifiers
    }

    static let changed = Notification.Name("BlueshotShortcutsChanged")

    /// While a shortcut is being recorded, the global hotkeys are released so pressing them records instead of firing.
    static var suspended = false {
        didSet { if suspended != oldValue { NotificationCenter.default.post(name: changed, object: nil) } }
    }

    // MARK: macOS's own screenshot shortcuts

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

/// A button that shows a shortcut; click it, then press the new keys (Esc cancels).
/// For shortcuts that work anywhere, ⌫ puts back the default (a bare ⌫ can't be one of those anyway).
@MainActor
final class ShortcutRecorder: NSButton {
    let action_: Shortcuts.Action
    private(set) var isRecording = false
    private var monitor: Any?
    var onChange: (() -> Void)?
    /// Why the last key press was refused (nil once a shortcut is saved or recording stops).
    var onMessage: ((String?) -> Void)?

    init(action: Shortcuts.Action, width: CGFloat = 140) {
        action_ = action
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        self.action = #selector(clicked(_:))
        font = .systemFont(ofSize: 13, weight: .medium)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        title = isRecording ? "Type shortcut…" : (Shortcuts.shortcut(for: action_)?.display ?? "None")
        let reset = action_.zone == .everywhere ? " · ⌫ resets to \(action_.defaultShortcut?.display ?? "none")" : ""
        toolTip = isRecording ? "Press the new shortcut · Esc cancels\(reset)" : "Click to change"
    }

    @objc private func clicked(_ sender: Any?) { isRecording ? stop() : start() }

    func start() {
        for r in Self.active where r !== self { r.stop() }
        Self.active.insert(self)
        isRecording = true
        Shortcuts.suspended = true
        refresh()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isRecording else { return e }
            return self.handle(e) ? nil : e
        }
    }

    func stop() {
        Self.active.remove(self)
        isRecording = false
        if Self.active.isEmpty { Shortcuts.suspended = false }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        refresh()
    }

    private static var active = Set<ShortcutRecorder>()

    /// Returns true when the key press was used.
    @discardableResult
    func handle(_ e: NSEvent) -> Bool {
        let bare = e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if bare && e.keyCode == UInt16(kVK_Escape) { stop(); onMessage?(nil); return true }
        if action_.zone == .everywhere && bare && (e.keyCode == UInt16(kVK_Delete) || e.keyCode == UInt16(kVK_ForwardDelete)) {
            Shortcuts.set(nil, for: action_)
            stop(); onMessage?(nil); onChange?(); return true
        }
        guard let s = Shortcut.any(e) else { return true }
        if let problem = Shortcuts.problem(with: s, for: action_) {
            NSSound.beep()
            onMessage?(problem)
            return true
        }
        Shortcuts.set(s, for: action_)
        stop()
        onMessage?(nil)
        onChange?()
        return true
    }
}
