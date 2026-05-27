import AppKit
import Foundation

/// Editor window for the personal autocorrect dictionary (Phase 2.5 / U5).
///
/// Single-instance NSWindow with standard chrome (titled, closable, resizable).
/// Contains an NSTableView of dictionary entries (From / To / Whole Word / Case Sensitive
/// columns), add/delete buttons, a live preview pane that runs entries through
/// `DictionaryProcessor.apply` against test input, and a banner that appears when
/// the global `Enable Dictionary` toggle is OFF.
///
/// Persistence:
/// - In-memory `entries` array is the working copy. Edits update it via cell-commit
///   delegates (Return + focus-loss).
/// - `scheduleSave()` debounces 1s after last keystroke. `flushSave()` writes the
///   current `entries` into a freshly-loaded Config (read-modify-write per save) and
///   persists via `Config.save()` (atomic per U1).
/// - Flush hooks fire on `windowWillClose` AND `applicationWillTerminate` so unsaved
///   edits aren't lost when the user closes the window or quits the app within the
///   debounce window.
///
/// **Editor does NOT call `onConfigChange`** — that would trigger `applyConfigChange`,
/// which rebuilds Transcriber AND HotkeyManager. Sustained editing would churn
/// Accessibility-tier APIs every 1s. The recording path (`handleRecordingStop` / U4)
/// instead does a fresh `Config.load()` for dictionary fields specifically.
public class DictionaryEditorWindow: NSObject, NSWindowDelegate,
                                     NSTableViewDataSource, NSTableViewDelegate,
                                     NSTextFieldDelegate {

    // MARK: - Public surface

    /// Fires when the user closes the window. Used by StatusBarController to nil its
    /// ivar so reopening creates a fresh instance.
    public var onClose: (() -> Void)?

    public override init() {
        super.init()
    }

    /// Open the window (or bring it to front if already shown).
    public func show() {
        if let window = window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        // Load latest entries from disk on every show — keeps the editor in sync with
        // any external edits to config.json that happened between sessions.
        let cfg = Config.load()
        self.entries = cfg.dictionary ?? []
        self.dictionaryEnabledLocal = cfg.dictionaryEnabled?.value ?? true

        let windowRect = NSRect(x: 0, y: 0, width: 640, height: 480)
        let window = NSWindow(
            contentRect: windowRect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Custom Dictionary"
        window.minSize = NSSize(width: 480, height: 360)
        window.delegate = self
        window.isReleasedWhenClosed = false  // we manage the lifetime via our retain

        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            window.setFrameOrigin(NSPoint(
                x: frame.midX - windowRect.width / 2,
                y: frame.midY - windowRect.height / 2
            ))
        }

        window.contentView = buildContentView(width: windowRect.width, height: windowRect.height)
        self.window = window

        // Notification observers — flush save on window close AND app quit.
        let nc = NotificationCenter.default
        willCloseObserver = nc.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.cleanup()
        }
        appWillTerminateObserver = nc.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Belt-and-suspenders: flush any pending debounce before AppKit tears down.
            self?.flushSave()
        }

        updateButtonStates()
        updateEmptyState()
        updateBanner()
        recomputePreview()

        // Mandatory for .accessory apps to receive key events.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    public func close() {
        window?.close()
    }

    public var isOpen: Bool { window?.isVisible ?? false }

    /// Called by StatusBarController when the menu's `Enable Dictionary` toggle flips.
    /// Updates banner visibility and re-runs preview (which always reflects "what would
    /// happen if dictionary were enabled" regardless of global toggle).
    public func setDictionaryEnabled(_ enabled: Bool) {
        dictionaryEnabledLocal = enabled
        updateBanner()
        recomputePreview()
    }

    // MARK: - State

    private var window: NSWindow?
    private var tableView: NSTableView?
    private var previewInput: NSTextField?
    private var previewOutput: NSTextField?
    private var bannerLabel: NSTextField?
    private var addButton: NSButton?
    private var deleteButton: NSButton?
    private var emptyStateLabel: NSTextField?

    private var entries: [DictionaryEntry] = []
    private var dictionaryEnabledLocal: Bool = true
    private var saveDebounceTimer: Timer?
    private var didCleanup: Bool = false

    private var willCloseObserver: NSObjectProtocol?
    private var appWillTerminateObserver: NSObjectProtocol?

    // MARK: - Content view

    private func buildContentView(width: CGFloat, height: CGFloat) -> NSView {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.autoresizingMask = [.width, .height]

        // Banner (top, 28pt). Hidden by default; shown when global toggle is OFF.
        let banner = NSTextField(labelWithString:
            "Dictionary is currently disabled in the menu. Edits are saved but won't be applied to dictations.")
        banner.font = NSFont.systemFont(ofSize: 12)
        banner.textColor = .secondaryLabelColor
        banner.alignment = .center
        banner.drawsBackground = true
        banner.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.18)
        banner.isBezeled = false
        banner.isEditable = false
        banner.isSelectable = false
        banner.frame = NSRect(x: 0, y: height - 28, width: width, height: 28)
        banner.autoresizingMask = [.width, .minYMargin]
        banner.isHidden = true
        root.addSubview(banner)
        self.bannerLabel = banner

        // Preview pane (bottom, ~96pt). Two rows: input + output.
        let previewHeight: CGFloat = 96
        let previewY: CGFloat = 12
        let previewBox = NSView(frame: NSRect(x: 12, y: previewY, width: width - 24, height: previewHeight))
        previewBox.autoresizingMask = [.width, .maxYMargin]
        root.addSubview(previewBox)

        let previewTitle = NSTextField(labelWithString: "Test Preview")
        previewTitle.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        previewTitle.textColor = .secondaryLabelColor
        previewTitle.frame = NSRect(x: 0, y: previewHeight - 18, width: 200, height: 16)
        previewTitle.autoresizingMask = [.maxXMargin, .minYMargin]
        previewBox.addSubview(previewTitle)

        let inputLabel = NSTextField(labelWithString: "Type a phrase:")
        inputLabel.font = NSFont.systemFont(ofSize: 12)
        inputLabel.alignment = .right
        inputLabel.frame = NSRect(x: 0, y: 44, width: 110, height: 22)
        inputLabel.autoresizingMask = [.maxXMargin]
        previewBox.addSubview(inputLabel)

        let input = NSTextField(frame: NSRect(x: 118, y: 44, width: previewBox.frame.width - 118, height: 22))
        input.placeholderString = "e.g. I use enzip daily"
        input.autoresizingMask = [.width]
        input.delegate = self
        input.identifier = NSUserInterfaceItemIdentifier("preview-input")
        previewBox.addSubview(input)
        self.previewInput = input

        let outputLabel = NSTextField(labelWithString: "Result:")
        outputLabel.font = NSFont.systemFont(ofSize: 12)
        outputLabel.alignment = .right
        outputLabel.frame = NSRect(x: 0, y: 12, width: 110, height: 22)
        outputLabel.autoresizingMask = [.maxXMargin]
        previewBox.addSubview(outputLabel)

        let output = NSTextField(frame: NSRect(x: 118, y: 12, width: previewBox.frame.width - 118, height: 22))
        output.isEditable = false
        output.isBezeled = true
        output.bezelStyle = .roundedBezel
        output.drawsBackground = true
        output.backgroundColor = NSColor.controlBackgroundColor
        output.textColor = .secondaryLabelColor
        output.autoresizingMask = [.width]
        output.stringValue = ""
        previewBox.addSubview(output)
        self.previewOutput = output

        // Button bar (just above preview).
        let buttonY: CGFloat = previewY + previewHeight + 8
        let addBtn = NSButton(title: "Add Entry", target: self, action: #selector(addEntryAction))
        addBtn.bezelStyle = .rounded
        addBtn.frame = NSRect(x: 12, y: buttonY, width: 110, height: 24)
        addBtn.autoresizingMask = [.maxXMargin, .maxYMargin]
        root.addSubview(addBtn)
        self.addButton = addBtn

        let delBtn = NSButton(title: "Delete Entry", target: self, action: #selector(deleteSelectedEntryAction))
        delBtn.bezelStyle = .rounded
        delBtn.frame = NSRect(x: 130, y: buttonY, width: 110, height: 24)
        delBtn.autoresizingMask = [.maxXMargin, .maxYMargin]
        delBtn.isEnabled = false  // enabled only when a row is selected
        root.addSubview(delBtn)
        self.deleteButton = delBtn

        // Table (top region between banner and button bar).
        let tableTop: CGFloat = banner.isHidden ? height : (height - 28)
        let tableBottom: CGFloat = buttonY + 32
        let tableY = tableBottom
        let tableHeight = tableTop - tableBottom - 4
        let scrollView = NSScrollView(frame: NSRect(x: 12, y: tableY, width: width - 24, height: tableHeight))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        let table = NSTableView(frame: scrollView.bounds)
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 22

        // Columns. Identifiers are used to dispatch in viewFor and editing handlers.
        let colFrom = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("from"))
        colFrom.title = "From"
        colFrom.width = 210
        colFrom.minWidth = 80
        colFrom.resizingMask = .userResizingMask
        table.addTableColumn(colFrom)

        let colTo = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("to"))
        colTo.title = "To"
        colTo.width = 210
        colTo.minWidth = 80
        colTo.resizingMask = .userResizingMask
        table.addTableColumn(colTo)

        let colWW = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ww"))
        colWW.title = "WW"
        colWW.width = 44
        colWW.minWidth = 36
        colWW.maxWidth = 60
        colWW.headerToolTip = "Whole Word — only match when surrounded by non-letter characters"
        table.addTableColumn(colWW)

        let colCS = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cs"))
        colCS.title = "CS"
        colCS.width = 44
        colCS.minWidth = 36
        colCS.maxWidth = 60
        colCS.headerToolTip = "Case Sensitive — match exact capitalization"
        table.addTableColumn(colCS)

        scrollView.documentView = table
        root.addSubview(scrollView)
        self.tableView = table

        // Empty-state overlay (centered over the table when entries.isEmpty).
        let empty = NSTextField(labelWithString: "No entries yet. Click Add Entry to get started.")
        empty.font = NSFont.systemFont(ofSize: 13)
        empty.textColor = .tertiaryLabelColor
        empty.alignment = .center
        empty.frame = NSRect(x: 0, y: tableY + tableHeight / 2 - 10,
                             width: width, height: 20)
        empty.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        empty.isHidden = !entries.isEmpty
        root.addSubview(empty)
        self.emptyStateLabel = empty

        return root
    }

    // MARK: - Banner / button states

    private func updateBanner() {
        bannerLabel?.isHidden = dictionaryEnabledLocal
    }

    private func updateButtonStates() {
        deleteButton?.isEnabled = (tableView?.selectedRow ?? -1) >= 0
    }

    private func updateEmptyState() {
        emptyStateLabel?.isHidden = !entries.isEmpty
    }

    // MARK: - Add / delete actions

    @objc private func addEntryAction() {
        entries.append(DictionaryEntry(from: "", to: "",
                                       wholeWord: FlexBool(DictionaryEntry.defaultWholeWord),
                                       caseSensitive: FlexBool(DictionaryEntry.defaultCaseSensitive)))
        tableView?.reloadData()
        updateEmptyState()
        let newRow = entries.count - 1
        tableView?.selectRowIndexes(IndexSet(integer: newRow), byExtendingSelection: false)
        tableView?.scrollRowToVisible(newRow)
        updateButtonStates()
        // Begin editing the From cell immediately so the user can start typing.
        tableView?.editColumn(0, row: newRow, with: nil, select: true)
        scheduleSave()
    }

    @objc private func deleteSelectedEntryAction() {
        guard let row = tableView?.selectedRow, row >= 0, row < entries.count else { return }
        entries.remove(at: row)
        tableView?.reloadData()
        updateEmptyState()
        // Keep selection at the same index (or last row if we just deleted the last one).
        if !entries.isEmpty {
            let nextRow = min(row, entries.count - 1)
            tableView?.selectRowIndexes(IndexSet(integer: nextRow), byExtendingSelection: false)
        }
        updateButtonStates()
        recomputePreview()
        scheduleSave()
    }

    @objc private func toggleCheckboxAction(_ sender: NSButton) {
        guard let cell = sender as? EditorCheckbox,
              cell.rowIndex < entries.count else { return }
        let on = sender.state == .on
        switch cell.columnKey {
        case "ww":
            entries[cell.rowIndex].wholeWord = FlexBool(on)
        case "cs":
            entries[cell.rowIndex].caseSensitive = FlexBool(on)
        default:
            return
        }
        recomputePreview()
        scheduleSave()
    }

    // MARK: - Preview

    private func recomputePreview() {
        let input = previewInput?.stringValue ?? ""
        // Preview always reflects "what WOULD happen if enabled" — even when
        // dictionaryEnabledLocal is false. Lets the user validate entries while
        // the global toggle is off.
        let result = DictionaryProcessor.apply(input, entries: entries)
        previewOutput?.stringValue = result
    }

    // MARK: - Debounced save

    private func scheduleSave() {
        saveDebounceTimer?.invalidate()
        saveDebounceTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
            self?.flushSave()
        }
    }

    private func flushSave() {
        saveDebounceTimer?.invalidate()
        saveDebounceTimer = nil
        // Read-modify-write pattern: load fresh from disk, replace only the dictionary
        // field, save back. Other fields (menu toggles for Focus Lock, hotkey, etc.)
        // remain whatever they are on disk. All Config saves happen on main thread —
        // Swift main run-loop serializes them, so there is no load-modify-write race.
        var cfg = Config.load()
        cfg.dictionary = entries
        // Persist the editor's own toggle changes if they ever come back through here
        // (currently the menu toggle path also writes; this is defensive).
        do {
            try cfg.save()
        } catch {
            fputs("dictionary: failed to save: \(error.localizedDescription)\n", stderr)
        }
    }

    // MARK: - Lifecycle

    private func cleanup() {
        guard !didCleanup else { return }
        didCleanup = true

        // Flush any pending debounce SYNCHRONOUSLY before tearing down — critical
        // for not losing the user's last keystrokes when they close the window.
        flushSave()

        let nc = NotificationCenter.default
        if let obs = willCloseObserver {
            nc.removeObserver(obs)
            willCloseObserver = nil
        }
        if let obs = appWillTerminateObserver {
            nc.removeObserver(obs)
            appWillTerminateObserver = nil
        }

        // Drop strong refs to UI so the window/table can deallocate.
        window?.delegate = nil
        tableView?.dataSource = nil
        tableView?.delegate = nil
        tableView = nil
        previewInput?.delegate = nil
        previewInput = nil
        previewOutput = nil
        bannerLabel = nil
        addButton = nil
        deleteButton = nil
        emptyStateLabel = nil
        window = nil

        onClose?()
    }

    // MARK: - NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        cleanup()
    }

    // MARK: - NSTableViewDataSource

    public func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    // MARK: - NSTableViewDelegate

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < entries.count, let key = tableColumn?.identifier.rawValue else { return nil }
        let entry = entries[row]
        switch key {
        case "from", "to":
            let field = EditorCellField()
            field.rowIndex = row
            field.columnKey = key
            field.stringValue = (key == "from") ? entry.from : entry.to
            field.isBezeled = false
            field.isBordered = false
            field.drawsBackground = false
            field.delegate = self
            field.target = self
            field.action = #selector(textFieldCommitAction(_:))
            field.setAccessibilityLabel("\(key == "from" ? "From" : "To"), row \(row + 1)")
            return field
        case "ww", "cs":
            let box = EditorCheckbox(checkboxWithTitle: "", target: self, action: #selector(toggleCheckboxAction(_:)))
            box.rowIndex = row
            box.columnKey = key
            let on: Bool
            if key == "ww" {
                on = entry.wholeWord?.value ?? DictionaryEntry.defaultWholeWord
            } else {
                on = entry.caseSensitive?.value ?? DictionaryEntry.defaultCaseSensitive
            }
            box.state = on ? .on : .off
            box.setAccessibilityLabel("\(key == "ww" ? "Whole Word" : "Case Sensitive"), row \(row + 1)")
            return box
        default:
            return nil
        }
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtonStates()
    }

    // MARK: - NSTextFieldDelegate

    public func controlTextDidChange(_ obj: Notification) {
        // Live preview only fires on the preview input field. Cell fields update the
        // model on commit (controlTextDidEndEditing), not on every keystroke.
        guard let field = obj.object as? NSTextField,
              field.identifier?.rawValue == "preview-input" else { return }
        recomputePreview()
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        // Cell commit on focus-loss (Tab to next field, click outside).
        // Editor cells are EditorCellField; preview input is plain NSTextField.
        guard let cell = obj.object as? EditorCellField,
              cell.rowIndex < entries.count else { return }
        applyCellEdit(cell)
    }

    @objc private func textFieldCommitAction(_ sender: Any) {
        // Cell commit on Return.
        guard let cell = sender as? EditorCellField,
              cell.rowIndex < entries.count else { return }
        applyCellEdit(cell)
    }

    private func applyCellEdit(_ cell: EditorCellField) {
        // NFC normalize on save (R8 — entry-side normalization). Apply-time normalization
        // in DictionaryProcessor is the safety net for hand-edited config.json.
        let value = cell.stringValue.precomposedStringWithCanonicalMapping
        switch cell.columnKey {
        case "from":
            entries[cell.rowIndex].from = value
        case "to":
            entries[cell.rowIndex].to = value
        default:
            return
        }
        recomputePreview()
        scheduleSave()
    }
}

// MARK: - Cell subclasses

/// NSTextField subclass that carries its row + column identity so the delegate
/// callbacks know which entry to update without depending on tag-packing tricks.
private class EditorCellField: NSTextField {
    var rowIndex: Int = -1
    var columnKey: String = ""
}

/// NSButton subclass that carries row + column identity for checkbox cells.
private class EditorCheckbox: NSButton {
    var rowIndex: Int = -1
    var columnKey: String = ""
}
