import AppKit
import SwiftUI

/// An entry of a context menu; nil titles are separators.
struct MenuEntry {
    var title: String?, action: () -> Void = {}
    static let separator = MenuEntry(title: nil)
}

/// A file list with sortable columns. AppKit's table, because it drags several rows at once
/// and stays fast with thousands of files.
struct FileTable: NSViewRepresentable {
    let rows: [FileRow]
    @Binding var selection: Set<Data>
    /// Changes when another folder is shown, which scrolls to the top.
    let place: String
    /// One column with the details below each name, for the side panel.
    var compact = false
    var open: (FileRow) -> Void
    var menu: ([FileRow]) -> [MenuEntry]
    var dragItem: (FileRow) -> NSPasteboardWriting?
    /// Whether what is dragged can go into this list.
    var accepts: (NSDraggingInfo) -> Bool
    /// Into the given folder, or the one that is shown.
    var drop: (NSDraggingInfo, FileRow?) -> Bool

    final class Table: NSTableView {
        weak var owner: Coordinator?
        override func menu(for event: NSEvent) -> NSMenu? { owner?.menu(at: row(at: convert(event.locationInWindow, from: nil))) }
        override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = Table(), c = context.coordinator
        table.owner = c
        c.table = table
        for (id, title, width, least) in [("name", L("Name", "名稱"), 200.0, 110.0), ("size", L("Size", "大小"), 72, 56), ("modified", L("Modified", "修改時間"), 126, 80)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title; column.width = width; column.minWidth = least
            column.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id == "name")
            if id == "size" { column.headerCell.alignment = .right }
            if !compact || id == "name" { table.addTableColumn(column) }
        }
        if compact { table.headerView = nil }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        table.allowsMultipleSelection = true
        table.style = .inset
        table.rowHeight = compact ? 40 : 24
        table.backgroundColor = .clear
        table.dataSource = c; table.delegate = c
        table.target = c; table.doubleAction = #selector(Coordinator.doubleClicked)
        table.registerForDraggedTypes([.fileURL, DualFiles.dragType])
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setAccessibilityLabel(L("Files", "檔案"))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        c.show()
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        let c = context.coordinator, old = c.view, accent = Theme.current.accent
        c.view = self
        if old.rows != rows || c.accent != accent { c.accent = accent; c.show() }
        else if c.selected != selection { c.applySelection() }
        if old.place != place { c.table.scrollRowToVisible(0) }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var view: FileTable
        weak var table: Table!
        var accent = Theme.current.accent
        private(set) var shown: [FileRow] = []
        private var updating = false

        init(_ view: FileTable) { self.view = view }

        var selected: Set<Data> { Set(table.selectedRowIndexes.filter(shown.indices.contains).map { shown[$0].id }) }

        func show() {
            let by = table.sortDescriptors.first
            shown = FileRow.sorted(view.rows, by: by?.key.flatMap(FileRow.Column.init) ?? .name, ascending: by?.ascending ?? true)
            updating = true
            table.reloadData()
            updating = false
            applySelection()
        }

        func applySelection() {
            updating = true
            table.selectRowIndexes(IndexSet(shown.indices.filter { view.selection.contains(shown[$0].id) }), byExtendingSelection: false)
            updating = false
        }

        func rows(at index: Int) -> [FileRow] {
            guard shown.indices.contains(index) else { return [] }
            return table.selectedRowIndexes.contains(index) ? table.selectedRowIndexes.filter(shown.indices.contains).map { shown[$0] } : [shown[index]]
        }

        // MARK: Rows

        func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

        func tableView(_ t: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) { show() }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating else { return }
            view.selection = selected
        }

        func tableView(_ t: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
            column?.identifier.rawValue == "name" && shown.indices.contains(row) ? shown[row].name : nil
        }

        func tableView(_ t: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, shown.indices.contains(row) else { return nil }
            let r = shown[row], isName = column.identifier.rawValue == "name"
            let cell = t.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? Self.cell(column.identifier, icon: isName, detail: view.compact)
            let text = cell.textField!
            switch column.identifier.rawValue {
            case "name":
                text.stringValue = r.name + (r.isLink ? " ↗" : "")
                cell.imageView?.image = NSImage(systemSymbolName: r.isFolder ? "folder.fill" : r.isRegular ? "doc" : "questionmark.square.dashed", accessibilityDescription: r.isFolder ? L("Folder", "資料夾") : L("File", "檔案"))
                cell.imageView?.contentTintColor = r.isFolder ? Theme.accent : .secondaryLabelColor
            case "size": text.stringValue = r.size.map { Int64(clamping: $0).formatted(.byteCount(style: .file)) } ?? ""
            default: text.stringValue = r.modified?.formatted(date: .numeric, time: .shortened) ?? ""
            }
            if view.compact, let detail = cell.viewWithTag(1) as? NSTextField {
                detail.stringValue = [r.size.map { Int64(clamping: $0).formatted(.byteCount(style: .file)) }, r.modified?.formatted(date: .numeric, time: .shortened), r.permissions.isEmpty ? nil : r.permissions].compactMap { $0 }.joined(separator: " · ")
            }
            cell.toolTip = isName ? [r.name, r.permissions].filter { !$0.isEmpty }.joined(separator: "\n") : nil
            return cell
        }

        private static func cell(_ id: NSUserInterfaceItemIdentifier, icon: Bool, detail: Bool) -> NSTableCellView {
            let cell = NSTableCellView(), text = NSTextField(labelWithString: "")
            cell.identifier = id
            text.font = icon ? .systemFont(ofSize: 13) : .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            text.textColor = icon ? .labelColor : .secondaryLabelColor
            text.lineBreakMode = icon ? .byTruncatingMiddle : .byTruncatingTail
            text.alignment = id.rawValue == "size" ? .right : .left
            text.translatesAutoresizingMaskIntoConstraints = false
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(text); cell.textField = text
            var lead = cell.leadingAnchor, gap = 2.0
            if icon {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image); cell.imageView = image
                NSLayoutConstraint.activate([image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), image.centerYAnchor.constraint(equalTo: cell.centerYAnchor), image.widthAnchor.constraint(equalToConstant: 18)])
                lead = image.trailingAnchor; gap = 6
            }
            NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: lead, constant: gap), text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), text.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: detail ? -8 : 0)])
            if detail {
                let below = NSTextField(labelWithString: "")
                below.tag = 1
                below.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular); below.textColor = .secondaryLabelColor
                below.lineBreakMode = .byTruncatingTail
                below.translatesAutoresizingMaskIntoConstraints = false
                below.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                cell.addSubview(below)
                NSLayoutConstraint.activate([below.leadingAnchor.constraint(equalTo: text.leadingAnchor), below.trailingAnchor.constraint(equalTo: text.trailingAnchor), below.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 1)])
            }
            return cell
        }

        // MARK: Opening and menus

        @objc func doubleClicked() { if shown.indices.contains(table.clickedRow) { view.open(shown[table.clickedRow]) } }

        private var actions: [() -> Void] = []

        func menu(at index: Int) -> NSMenu? {
            let targets = rows(at: index)
            // The menu acts on what it was opened on, so show that.
            view.selection = Set(targets.map(\.id))
            applySelection()
            let menu = NSMenu()
            menu.autoenablesItems = false
            actions = []
            for e in view.menu(targets) {
                guard let title = e.title else { menu.addItem(.separator()); continue }
                let item = NSMenuItem(title: title, action: #selector(chosen), keyEquivalent: "")
                item.target = self; item.tag = actions.count
                actions.append(e.action)
                menu.addItem(item)
            }
            return menu
        }

        @objc private func chosen(_ item: NSMenuItem) { if actions.indices.contains(item.tag) { actions[item.tag]() } }

        // MARK: Dragging

        func tableView(_ t: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? { shown.indices.contains(row) ? view.dragItem(shown[row]) : nil }

        func tableView(_ t: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
            // Nothing is moved inside one list.
            guard info.draggingSource as? NSTableView !== t, view.accepts(info) else { return [] }
            if op == .on, shown.indices.contains(row), shown[row].isFolder { return .copy }
            t.setDropRow(-1, dropOperation: .on) // the whole list
            return .copy
        }

        func tableView(_ t: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation op: NSTableView.DropOperation) -> Bool {
            view.drop(info, op == .on && shown.indices.contains(row) && shown[row].isFolder ? shown[row] : nil)
        }
    }
}
