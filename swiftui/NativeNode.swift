import SwiftUI

struct NativeInteractions {
    var changes: FileChanges? = nil
    var activate: (Node) -> Void
    var enabled: (Node) -> Bool
    var label: (Node) -> String = { $0.text }
    var text: (Node) -> String = { $0.value }
    var write: (Node, String) -> Void = { _, _ in }
}

extension Node {
    var toolbarActions: [Item] {
        nodes.filter { $0.role == "toolbar" }.flatMap(\.items)
    }

    var selectedItemID: String? {
        items.first { $0.node.role == "item" && $0.node.selected }?.id
    }

    func selectableItem(_ id: String?, enabled: (Node) -> Bool) -> Node? {
        guard let id, id != selectedItemID,
              let item = items.first(where: { $0.id == id && $0.node.role == "item" }),
              enabled(item.node) else { return nil }
        return item.node
    }
}

struct NativeWindowContent<Content: View, Recents: View, Changes: View>: View {
    let node: Node
    let interactions: NativeInteractions
    let title: String
    let syncing: Bool
    let split: Bool
    @ViewBuilder let content: (Node) -> Content
    @ViewBuilder let recents: () -> Recents
    @ViewBuilder let changes: () -> Changes

    var body: some View {
        NavigationSplitView {
            if let sidebar = node.nodes.first(where: { $0.role == "workspace-sidebar" }) {
                WorkspaceSidebar(changes: changes, node: sidebar, interactions: interactions)
                    .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
            }
        } detail: {
            VStack(spacing: 0) {
                if let detail = node.nodes.first(where: { $0.role == "document" || $0.role == "empty" }) {
                    content(detail)
                }
                if let status = node.nodes.first(where: { $0.role == "status" }), !status.text.isEmpty {
                    Divider()
                    Text(syncing ? "Syncing…" : status.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(.bar)
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItemGroup {
                    if let open = toolbarAction("chooseWorkspace") {
                        command(open, icon: "folder")
                    }
                    if let add = toolbarAction("newNote") { command(add, icon: "square.and.pencil") }
                    Menu {
                        recents()
                        ForEach(node.toolbarActions.filter { ["chooseFile", "chooseRemote", "refresh"].contains($0.node.action) }) { item in
                            command(item.node, icon: workspaceSymbol(item.node.action))
                        }
                        if let action = toolbarAction("toggleAutoSync") {
                            Divider()
                            AutoSyncToggle(node: action, interactions: interactions)
                        }
                    } label: {
                        Label("Workspace Actions", systemImage: "ellipsis.circle")
                    }
                    .help("Workspace Actions")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if let toggle = toolbarAction("split") {
                        command(toggle, icon: split ? "rectangle" : "rectangle.split.2x1")
                    }
                    if let save = toolbarAction("save") { command(save, icon: "square.and.arrow.down") }
                    if let checkpoint = toolbarAction("checkpoint") { command(checkpoint, icon: "clock.badge.checkmark") }
                    if let sync = toolbarAction("sync") { command(sync, icon: "arrow.triangle.2.circlepath") }
                }
            }
        }
    }

    private func toolbarAction(_ action: String) -> Node? {
        node.toolbarActions.first { $0.node.action == action }?.node
    }

    private func command(_ action: Node, icon: String) -> some View {
        Button { interactions.activate(action) } label: {
            Label(interactions.label(action), systemImage: icon)
        }
        .disabled(!interactions.enabled(action))
        .help(interactions.label(action))
    }

    private func workspaceSymbol(_ action: String) -> String {
        switch action {
        case "chooseFile": "doc"
        case "chooseRemote": "network"
        default: "arrow.clockwise"
        }
    }
}

struct AutoSyncToggle: View {
    let node: Node
    let interactions: NativeInteractions

    var body: some View {
        Toggle(interactions.label(node), isOn: Binding(
            get: { node.selected },
            set: { if $0 != node.selected { interactions.activate(node) } }
        ))
        .disabled(!interactions.enabled(node))
    }
}

private struct WorkspaceSidebar<Changes: View>: View {
    @ViewBuilder let changes: () -> Changes
    let node: Node
    let interactions: NativeInteractions

    private var selection: Binding<String?> {
        Binding {
            for section in node.items {
                if let id = section.node.selectedItemID { return rowID(id, in: section) }
            }
            return nil
        } set: { selection in
            guard let selection else { return }
            for section in node.items {
                let prefix = section.id + "/"
                guard selection.hasPrefix(prefix) else { continue }
                let id = String(selection.dropFirst(prefix.count))
                if let item = section.node.selectableItem(id, enabled: interactions.enabled) {
                    interactions.activate(item)
                }
                return
            }
        }
    }

    var body: some View {
        List(selection: selection) {
            changes()
            ForEach(node.items) { section in
                Section(section.node.placeholder ?? "Workspace") {
                    ForEach(section.node.items) { item in
                        if item.node.role == "item" {
                            Label(item.node.text, systemImage: symbol(item.node))
                                .lineLimit(1)
                                .help(item.node.text)
                                .disabled(!interactions.enabled(item.node))
                                .tag(rowID(item.id, in: section))
                        } else {
                            NativeNode(node: item.node, interactions: interactions)
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .disabled(!node.enabled)
        .accessibilityLabel("Workspace Sidebar")
    }

    private func rowID(_ id: String, in section: Node.Item) -> String {
        section.id + "/" + id
    }

    private func symbol(_ item: Node) -> String {
        switch item.action {
        case "preview": "clock"
        case "selectConflict": "exclamationmark.triangle"
        default: item.text.lowercased().hasSuffix(".txt") ? "doc.plaintext" : "doc.text"
        }
    }
}

private struct DocumentModes: View {
    let node: Node
    let interactions: NativeInteractions
    var body: some View {
        VStack(spacing: 10) {
            Picker("Document View", selection: Binding(
                get: { node.value },
                set: { interactions.write(node, $0) }
            )) {
                Text("Inline").tag("inline")
                Text("Source").tag("source")
                Text("Preview").tag("preview")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Document View")
            Group {
                if node.value == "preview", let content = node.nodes.last {
                    NativeNode(node: content, interactions: interactions)
                } else if let source = node.nodes.first {
                    InlineMarkdownEditor(source: interactions.text(source), inline: node.value == "inline",
                                         editable: interactions.enabled(source), changes: interactions.changes) { text in
                        interactions.write(source, text)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct NativeNode: View {
    let node: Node
    let interactions: NativeInteractions

    var body: some View {
        switch (node.role, node.tag) {
        case ("column", _):
            VStack(alignment: .leading, spacing: CGFloat(node.spacing)) { children }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(CGFloat(node.padding))
        case ("document", _):
            VStack(alignment: .leading, spacing: CGFloat(node.spacing)) { children }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(16)
        case ("document-modes", _):
            DocumentModes(node: node, interactions: interactions)
                .id(node.nodes.first?.key)
        case ("empty", _):
            ContentUnavailableView {
                Label(node.placeholder ?? "No Selection", systemImage: "doc.text")
            } description: {
                Text(node.text)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case ("preview", _):
            VStack(alignment: .leading, spacing: CGFloat(node.spacing)) { children }
                .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case ("heading", _):
            Text(node.text).font(.headline).accessibilityAddTraits(.isHeader)
        case ("scroll", _):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) { children }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case ("toolbar", _):
            EmptyView()
        case ("row", _):
            HStack(spacing: CGFloat(node.spacing)) { children }
                .padding(CGFloat(node.padding))
        case ("split", _):
            HSplitView {
                ForEach(node.items) { item in
                    NativeNode(node: item.node, interactions: interactions)
                        .frame(minHeight: 320, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(minHeight: 320, maxHeight: .infinity)
        case ("search", _):
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(node.placeholder ?? "Filter", text: Binding(
                    get: { interactions.text(node) },
                    set: { interactions.write(node, $0) }
                ))
                .textFieldStyle(.plain)
                if !interactions.text(node).isEmpty {
                    Button { interactions.write(node, "") } label: {
                        Label("Clear Search", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .disabled(!interactions.enabled(node))
        case ("diff", _):
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(node.text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                            .foregroundStyle(line.hasPrefix("+ ") ? Color.green :
                                             line.hasPrefix("- ") ? Color.red : Color.primary)
                    }
                }
                .font(.system(.callout, design: .monospaced))
                .padding(8)
                .textSelection(.enabled)
            }
            .accessibilityLabel("Checkpoint line diff")
        case ("source", _):
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: node.text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
            }
        case ("markdown", _):
            MarkdownPreview(source: node.text)
                .frame(minWidth: 220)
                .accessibilityLabel("Markdown preview")
        case (_, "button"):
            Button(interactions.label(node)) { interactions.activate(node) }
                .disabled(!interactions.enabled(node))
        case (_, "textarea"):
            InlineMarkdownEditor(source: interactions.text(node), inline: false,
                                 editable: interactions.enabled(node), changes: interactions.changes) { text in
                interactions.write(node, text)
            }
            .frame(minWidth: 240, minHeight: 220)
            .accessibilityLabel(node.placeholder ?? "Text source")
        default:
            Text(node.text).textSelection(.enabled)
        }
    }

    private var children: some View {
        ForEach(node.items.filter { $0.node.role != "toolbar" }) { item in
            NativeNode(node: item.node, interactions: interactions)
        }
    }
}

struct MarkdownPreview: View {
    let source: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    if line.code {
                        Text(line.text).font(.system(.body, design: .monospaced))
                    } else if line.text.isEmpty {
                        Spacer().frame(height: 5)
                    } else {
                        Text(inline(line.text))
                            .font(line.level == 1 ? .title : line.level == 2 ? .title2 : line.level > 2 ? .headline : .body)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .textSelection(.enabled)
        }
    }

    private func inline(_ value: String) -> AttributedString {
        (try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(value)
    }

    private var lines: [(text: String, level: Int, code: Bool)] {
        var fenced = false
        return source.components(separatedBy: .newlines).compactMap { line in
            if line.hasPrefix("```") { fenced.toggle(); return nil }
            if fenced { return (line, 0, true) }
            let level = line.prefix(while: { $0 == "#" }).count
            if (1...6).contains(level), line.dropFirst(level).first == " " {
                return (String(line.dropFirst(level + 1)), level, false)
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                return ("• " + line.dropFirst(2), 0, false)
            }
            return (line, 0, false)
        }
    }
}
