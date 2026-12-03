import AppKit
import ApplicationServices
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// Floating panel that can take typing without activating Blueshot, so the app you were in
/// stays frontmost and receives the paste.
final class HistoryPanel: NSPanel {
    weak var keyHandler: HistoryPanelController?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let h = keyHandler, MainActor.assumeIsolated({ h.handleKey(event) }) { return }
        super.sendEvent(event)
    }
}

/// The ⌘⇧2 clipboard history: search, preview, and paste back into the app you're in.
@MainActor
final class HistoryPanelController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    static let shared = HistoryPanelController(history: .shared)

    let history: ClipboardHistory
    let panel: HistoryPanel
    let searchField = NSTextField()
    let kindPopup = NSPopUpButton()
    let table = NSTableView()
    let emptyLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    let previewImage = NSImageView()
    let previewText = NSTextView()
    let previewTextScroll = NSScrollView()
    let metaLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var rows: [ClipItem] = []

    /// What happens after an item goes back on the clipboard. Tests replace it; the app pastes with ⌘V.
    var pasteHandler: (_ copyOnly: Bool) -> Void = { copyOnly in
        MainActor.assumeIsolated { Paster.afterRestore(copyOnly: copyOnly) }
    }

    static let size = CGSize(width: 1040, height: 650)
    private var appIcons: [String: NSImage] = [:]
    /// The app you were in when the panel opened: the paste goes back there.
    private var previousApp: NSRunningApplication?

    init(history: ClipboardHistory) {
        self.history = history
        panel = HistoryPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                             styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                             backing: .buffered, defer: false)
        super.init()
        panel.keyHandler = self
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        buildUI()
        history.onChange = { [weak self] in
            MainActor.assumeIsolated { if self?.panel.isVisible == true { self?.reload(keepSelection: true) } }
        }
    }

    var isVisible: Bool { panel.isVisible }

    // MARK: Layout

    private func buildUI() {
        let radius: CGFloat = 14
        let root = NSVisualEffectView()
        root.material = .popover
        root.blendingMode = .behindWindow
        root.state = .active
        root.maskImage = Self.roundedMask(radius: radius)
        panel.contentView = root

        let border = NSView()
        border.wantsLayer = true
        border.layer?.cornerRadius = radius
        border.layer?.borderWidth = 1
        border.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        // Search row
        let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        glass.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        glass.contentTintColor = .secondaryLabelColor
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 19)
        searchField.placeholderString = "Search clipboard history"
        searchField.delegate = self
        searchField.cell?.usesSingleLineMode = true
        searchField.cell?.isScrollable = true
        kindPopup.addItems(withTitles: ["All Types", "Text", "Images", "Files"])
        kindPopup.controlSize = .small
        kindPopup.font = .systemFont(ofSize: 12)
        kindPopup.target = self
        kindPopup.action = #selector(kindChanged(_:))
        kindPopup.toolTip = "Filter by type (⌘T cycles)"

        // List
        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .inset
        table.rowHeight = 46
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.refusesFirstResponder = true
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(rowDoubleClicked(_:))
        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center

        // Preview
        previewImage.imageScaling = .scaleProportionallyDown
        previewImage.imageAlignment = .alignCenter
        previewImage.wantsLayer = true
        previewText.isEditable = false
        previewText.isSelectable = false
        previewText.drawsBackground = false
        previewText.font = .systemFont(ofSize: 13)
        previewText.textColor = .labelColor
        previewText.textContainerInset = NSSize(width: 4, height: 6)
        previewText.isVerticallyResizable = true
        previewText.autoresizingMask = [.width]
        previewText.textContainer?.widthTracksTextView = true
        previewTextScroll.documentView = previewText
        previewTextScroll.drawsBackground = false
        previewTextScroll.hasVerticalScroller = true
        previewTextScroll.autohidesScrollers = true
        metaLabel.font = .systemFont(ofSize: 11)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail
        // The preview must fit the panel, never size it: an image view's natural size is the image's, so a big
        // screenshot used to stretch the whole panel.
        for v in [previewImage, previewTextScroll, metaLabel, emptyLabel] as [NSView] {
            for o in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
                v.setContentCompressionResistancePriority(.init(1), for: o)
                v.setContentHuggingPriority(.init(1), for: o)
            }
        }

        // Footer
        let hints = NSTextField(labelWithString: "↩ Paste    ⇧↩ Paste as plain text    ⌘↩ Copy    ⌘P Pin    ⌘⌫ Delete    esc Close")
        hints.font = .systemFont(ofSize: 11)
        hints.textColor = .secondaryLabelColor
        hints.lineBreakMode = .byTruncatingTail
        hints.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.alignment = .right

        let topRule = Self.rule(), bottomRule = Self.rule(), midRule = Self.rule(vertical: true)
        let views: [NSView] = [glass, searchField, kindPopup, topRule, listScroll, emptyLabel, midRule,
                               previewImage, previewTextScroll, metaLabel, bottomRule, hints, countLabel, border]
        for v in views { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.size.width),
            root.heightAnchor.constraint(equalToConstant: Self.size.height),
            border.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            border.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            border.topAnchor.constraint(equalTo: root.topAnchor),
            border.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            glass.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            glass.centerYAnchor.constraint(equalTo: root.topAnchor, constant: 30),
            searchField.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 10),
            searchField.centerYAnchor.constraint(equalTo: glass.centerYAnchor),
            searchField.trailingAnchor.constraint(equalTo: kindPopup.leadingAnchor, constant: -12),
            kindPopup.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            kindPopup.centerYAnchor.constraint(equalTo: glass.centerYAnchor),
            kindPopup.widthAnchor.constraint(equalToConstant: 104),

            topRule.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topRule.topAnchor.constraint(equalTo: root.topAnchor, constant: 60),

            listScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            listScroll.topAnchor.constraint(equalTo: topRule.bottomAnchor, constant: 4),
            listScroll.bottomAnchor.constraint(equalTo: bottomRule.topAnchor, constant: -4),
            listScroll.widthAnchor.constraint(equalToConstant: 330),
            emptyLabel.centerXAnchor.constraint(equalTo: listScroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: listScroll.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: listScroll.widthAnchor, constant: -40),

            midRule.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor),
            midRule.topAnchor.constraint(equalTo: topRule.bottomAnchor),
            midRule.bottomAnchor.constraint(equalTo: bottomRule.topAnchor),

            previewImage.leadingAnchor.constraint(equalTo: midRule.trailingAnchor, constant: 18),
            previewImage.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            previewImage.topAnchor.constraint(equalTo: topRule.bottomAnchor, constant: 16),
            previewImage.bottomAnchor.constraint(equalTo: metaLabel.topAnchor, constant: -12),
            previewTextScroll.leadingAnchor.constraint(equalTo: previewImage.leadingAnchor, constant: -4),
            previewTextScroll.trailingAnchor.constraint(equalTo: previewImage.trailingAnchor),
            previewTextScroll.topAnchor.constraint(equalTo: previewImage.topAnchor, constant: -4),
            previewTextScroll.bottomAnchor.constraint(equalTo: previewImage.bottomAnchor),
            metaLabel.leadingAnchor.constraint(equalTo: previewImage.leadingAnchor),
            metaLabel.trailingAnchor.constraint(equalTo: previewImage.trailingAnchor),
            metaLabel.bottomAnchor.constraint(equalTo: bottomRule.topAnchor, constant: -12),

            bottomRule.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomRule.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -34),
            hints.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            hints.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -17),
            hints.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -12),
            countLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            countLabel.centerYAnchor.constraint(equalTo: hints.centerYAnchor),
        ])
    }

    private static func rule(vertical: Bool = false) -> NSView {
        let v = NSBox()
        v.boxType = .separator
        if vertical { v.widthAnchor.constraint(equalToConstant: 1).isActive = true }
        else { v.heightAnchor.constraint(equalToConstant: 1).isActive = true }
        return v
    }

    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let img = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { r in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }

    // MARK: Showing

    func toggle() { isVisible ? close() : show() }

    func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        searchField.stringValue = ""
        kindPopup.selectItem(at: 0)
        reload(keepSelection: false)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            let s = Self.size
            panel.setFrame(CGRect(x: (vf.midX - s.width / 2).rounded(),
                                  y: (vf.maxY - vf.height * 0.16 - s.height).rounded(),
                                  width: s.width, height: s.height), display: false)
        }
        Headless.conceal(panel)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        panel.invalidateShadow()
    }

    func close() { panel.orderOut(nil) }

    func windowDidResignKey(_ notification: Notification) { close() }

    // MARK: Data

    var query: String { searchField.stringValue }

    var kindFilter: ClipItem.Kind? {
        switch kindPopup.indexOfSelectedItem {
        case 1: .text
        case 2: .image
        case 3: .files
        default: nil
        }
    }

    var selectedIndex: Int { table.selectedRow }
    var selectedItem: ClipItem? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    func reload(keepSelection: Bool) {
        let keepID = keepSelection ? selectedItem?.id : nil
        let oldRow = table.selectedRow
        rows = history.visibleItems(query: query, kind: kindFilter)
        table.reloadData()
        var row = 0
        if let keepID, let i = rows.firstIndex(where: { $0.id == keepID }) { row = i }
        else if keepSelection, oldRow >= 0 { row = min(oldRow, rows.count - 1) }
        if rows.isEmpty { table.deselectAll(nil) } else { select(row) }
        if !ClipboardHistory.isEnabled && history.items.isEmpty {
            emptyLabel.stringValue = "Clipboard history is off.\nTurn it on in Blueshot Settings."
        } else {
            emptyLabel.stringValue = history.items.isEmpty ? "Nothing copied yet.\nCopy something and it shows up here." : "No matches"
        }
        emptyLabel.isHidden = !rows.isEmpty
        let n = history.items.count
        countLabel.stringValue = rows.count == n ? "\(n) item\(n == 1 ? "" : "s")" : "\(rows.count) of \(n)"
        updatePreview()
    }

    func select(_ row: Int) {
        guard !rows.isEmpty else { return }
        let r = max(0, min(rows.count - 1, row))
        table.selectRowIndexes([r], byExtendingSelection: false)
        table.scrollRowToVisible(r)
        updatePreview()
    }

    func controlTextDidChange(_ obj: Notification) { reload(keepSelection: false) }

    @objc func kindChanged(_ sender: Any?) {
        reload(keepSelection: false)
        panel.makeFirstResponder(searchField)
    }

    // MARK: Keys

    /// Panel-level shortcuts. Anything not handled here goes on to the search field.
    func handleKey(_ e: NSEvent) -> Bool {
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let cmd = f.contains(.command)
        if let s = Shortcut.any(e), let a = Shortcuts.action(for: s, in: .history) {
            switch a {
            case .historyPaste, .historyPastePlain, .historyCopy:
                if let item = selectedItem { use(item, plainText: a == .historyPastePlain, copyOnly: a == .historyCopy) }
            case .historyPin:
                if let item = selectedItem { history.togglePin(item.id) }
            case .historyDelete:
                if let item = selectedItem { history.delete(item.id) }
            case .historyFilter:
                kindPopup.selectItem(at: (kindPopup.indexOfSelectedItem + 1) % kindPopup.numberOfItems)
                kindChanged(nil)
            default:
                break
            }
            return true
        }
        switch Int(e.keyCode) {
        case kVK_DownArrow: select(cmd ? rows.count - 1 : table.selectedRow + 1); return true
        case kVK_UpArrow: select(cmd ? 0 : table.selectedRow - 1); return true
        case kVK_PageDown: select(table.selectedRow + 8); return true
        case kVK_PageUp: select(table.selectedRow - 8); return true
        case kVK_ANSI_KeypadEnter:
            if let item = selectedItem { use(item, plainText: f.contains(.shift), copyOnly: cmd) }
            return true
        case kVK_Escape:
            if !query.isEmpty { searchField.stringValue = ""; reload(keepSelection: false) } else { close() }
            return true
        case kVK_ANSI_C where cmd && f == .command:
            // ⌘C copies the item unless you've selected text in the search box.
            let editor = panel.fieldEditor(false, for: searchField) as? NSTextView
            guard (editor?.selectedRange().length ?? 0) == 0, let item = selectedItem else { return false }
            use(item, plainText: false, copyOnly: true)
            return true
        case kVK_ANSI_W where cmd:
            close(); return true
        default:
            if cmd, f == .command, let n = Self.digitKeys.firstIndex(of: Int(e.keyCode)), rows.indices.contains(n) {
                use(rows[n], plainText: false, copyOnly: false)
                return true
            }
            return false
        }
    }

    static let digitKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                            kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    @objc func rowDoubleClicked(_ sender: Any?) {
        guard rows.indices.contains(table.clickedRow) else { return }
        use(rows[table.clickedRow], plainText: false, copyOnly: false)
    }

    /// Puts the item on the clipboard, closes, then pastes it into the app you were in (unless copy-only).
    func use(_ item: ClipItem, plainText: Bool, copyOnly: Bool) {
        guard history.restore(item, plainText: plainText) else { NSSound.beep(); return }
        close()
        if !copyOnly, let prev = previousApp, prev != NSRunningApplication.current,
           NSWorkspace.shared.frontmostApplication != prev {
            prev.activate()
        }
        pasteHandler(copyOnly)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HistoryRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = (tableView.makeView(withIdentifier: HistoryCell.id, owner: nil) as? HistoryCell) ?? HistoryCell()
        let item = rows[row]
        cell.configure(item: item, icon: icon(for: item), subtitle: subtitle(for: item),
                       shortcut: row < 9 ? "⌘\(row + 1)" : nil)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updatePreview() }

    private func icon(for item: ClipItem) -> NSImage? {
        switch item.kind {
        case .image: return history.thumbnail(for: item, side: 60)
        case .files:
            guard let p = item.filePaths?.first else { return nil }
            return NSWorkspace.shared.icon(forFile: p)
        case .text:
            if let id = item.appBundleID {
                if let hit = appIcons[id] { return hit }
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                    let img = NSWorkspace.shared.icon(forFile: url.path)
                    appIcons[id] = img
                    return img
                }
            }
            return NSImage(systemSymbolName: "doc.plaintext", accessibilityDescription: nil)
        }
    }

    private func subtitle(for item: ClipItem) -> String {
        [item.appName, Self.relative(item.date)].compactMap { $0 }.joined(separator: " · ")
    }

    static func relative(_ d: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(d)
        if s < 60 { return "Just now" }
        if s < 3600 { return "\(Int(s / 60))m ago" }
        if Calendar.current.isDateInToday(d) { return "\(Int(s / 3600))h ago" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDate(d, equalTo: now, toGranularity: .year) ? "MMM d" : "MMM d, yyyy"
        return f.string(from: d)
    }

    // MARK: Preview

    private func updatePreview() {
        guard let item = selectedItem else {
            previewImage.image = nil
            previewImage.isHidden = true
            previewTextScroll.isHidden = true
            metaLabel.stringValue = ""
            return
        }
        var image: NSImage?
        var text: String?
        var details: [String] = []
        switch item.kind {
        case .text:
            text = item.text ?? ""
            let t = item.text ?? ""
            let words = t.split { $0.isWhitespace || $0.isNewline }.count
            let lines = t.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
            details.append("\(t.count) characters · \(words) word\(words == 1 ? "" : "s") · \(lines) line\(lines == 1 ? "" : "s")")
        case .image:
            image = history.image(for: item)
            if let s = item.imageSize { details.append("\(Int(s.width)) × \(Int(s.height)) pixels") }
            details.append(ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file))
        case .files:
            let paths = item.filePaths ?? []
            if paths.count == 1, let p = paths.first,
               let type = UTType(filenameExtension: (p as NSString).pathExtension), type.conforms(to: .image),
               let img = NSImage(contentsOfFile: p) {
                image = img
            } else {
                text = paths.joined(separator: "\n")
            }
            details.append(paths.count == 1 ? "1 file" : "\(paths.count) files")
        }
        previewImage.image = image
        previewImage.isHidden = image == nil
        previewTextScroll.isHidden = text == nil
        if let text {
            previewText.string = text.count > 20_000 ? String(text.prefix(20_000)) + "\n…" : text
            previewText.scrollToBeginningOfDocument(nil)
        }
        let when = DateFormatter.localizedString(from: item.date, dateStyle: .medium, timeStyle: .short)
        let source = item.appName.map { "Copied from \($0) · \(when)" } ?? "Copied \(when)"
        metaLabel.stringValue = ([source] + details + (item.pinned ? ["Pinned"] : [])).joined(separator: "\n")
    }
}

// MARK: - Rows

/// Always draws the selection in the accent colour (the list never takes focus; the search box does).
final class HistoryRowView: NSTableRowView {
    override var isEmphasized: Bool { get { true } set {} }
}

final class HistoryCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("HistoryCell")
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let subtitle = NSTextField(labelWithString: "")
    let badge = NSTextField(labelWithString: "")
    let pin = NSImageView(image: NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")!)

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 4
        icon.layer?.masksToBounds = true
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        pin.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        for v in [icon, title, subtitle, badge, pin] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 30),
            icon.heightAnchor.constraint(equalToConstant: 30),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            title.trailingAnchor.constraint(lessThanOrEqualTo: pin.leadingAnchor, constant: -6),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -6),
            pin.trailingAnchor.constraint(equalTo: badge.leadingAnchor, constant: -6),
            pin.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(item: ClipItem, icon img: NSImage?, subtitle sub: String, shortcut: String?) {
        icon.image = img
        icon.contentTintColor = item.kind == .text && item.appBundleID == nil ? .secondaryLabelColor : nil
        let t = item.title
        title.stringValue = t.isEmpty ? " " : t
        subtitle.stringValue = sub
        badge.stringValue = shortcut ?? ""
        pin.isHidden = !item.pinned
        toolTip = item.kind == .text ? String((item.text ?? "").prefix(400)) : item.title
    }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { applyColors() } }

    private func applyColors() {
        let selected = backgroundStyle == .emphasized
        title.textColor = selected ? .white : .labelColor
        subtitle.textColor = selected ? NSColor.white.withAlphaComponent(0.8) : .secondaryLabelColor
        badge.textColor = selected ? NSColor.white.withAlphaComponent(0.8) : .tertiaryLabelColor
        pin.contentTintColor = selected ? .white : .systemOrange
    }
}

// MARK: - Pasting into the front app

@MainActor
enum Paster {
    static let askedKey = "askedAccessibilityForPaste"

    static var canPaste: Bool { AXIsProcessTrusted() }

    /// After an item is back on the clipboard: press ⌘V in the front app if allowed, otherwise say how.
    static func afterRestore(copyOnly: Bool) {
        if copyOnly { HUD.show("Copied"); return }
        if canPaste {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { postCommandV() }
            return
        }
        HUD.show("Copied · press ⌘V to paste")
        if !UserDefaults.standard.bool(forKey: askedKey) {
            UserDefaults.standard.set(true, forKey: askedKey)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { requestAccess() }
        }
    }

    /// Shows macOS's "allow Blueshot to control your computer" prompt.
    static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(u)
        }
    }

    static func postCommandV() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cgAnnotatedSessionEventTap)
        up.post(tap: .cgAnnotatedSessionEventTap)
    }
}

/// A small, click-through confirmation bubble near the bottom of the screen you're on.
@MainActor
enum HUD {
    private static var window: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String) {
        guard !Headless.active else { return }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.sizeToFit()
        let size = CGSize(width: label.frame.width + 36, height: 38)
        let w = window ?? {
            let p = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .statusBar
            p.backgroundColor = .clear
            p.isOpaque = false
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isReleasedWhenClosed = false
            return p
        }()
        window = w
        let bg = NSView(frame: CGRect(origin: .zero, size: size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.88).cgColor
        bg.layer?.cornerRadius = 10
        label.frame.origin = CGPoint(x: 18, y: (size.height - label.frame.height) / 2)
        bg.addSubview(label)
        w.contentView = bg
        let mouse = NSEvent.mouseLocation
        let vf = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        w.setFrame(CGRect(x: (vf.midX - size.width / 2).rounded(), y: vf.minY + 90, width: size.width, height: size.height),
                   display: true)
        w.alphaValue = 1
        w.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; w.animator().alphaValue = 0 },
                                                 completionHandler: { MainActor.assumeIsolated { w.orderOut(nil) } })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}
