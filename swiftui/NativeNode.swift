import SwiftUI

struct NativeInteractions {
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
        items.first { $0.node.selected }?.id
    }

    func selectableItem(_ id: String?, enabled: (Node) -> Bool) -> Node? {
        guard let id, id != selectedItemID,
              let item = items.first(where: { $0.id == id }),
              enabled(item.node) else { return nil }
        return item.node
    }
}

struct NativeWindowContent: View {
    let node: Node
    let interactions: NativeInteractions

    var body: some View {
        NativeNode(node: node, interactions: interactions)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    ForEach(node.toolbarActions) { item in
                        NativeNode(node: item.node, interactions: interactions)
                    }
                }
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
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case ("preview", _):
            VStack(alignment: .leading, spacing: CGFloat(node.spacing)) { children }
                .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case ("heading", _):
            Text(node.text).font(.headline).accessibilityAddTraits(.isHeader)
        case ("panel", _):
            VStack(alignment: .leading, spacing: CGFloat(node.spacing)) { children }
                .frame(minWidth: CGFloat(node.width) - 35, idealWidth: CGFloat(node.width),
                       maxWidth: CGFloat(node.width) + 100, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 5)
        case ("scroll", _):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) { children }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case ("toolbar", _):
            EmptyView()
        case ("selection-list", _):
            List(selection: Binding(
                get: { node.selectedItemID },
                set: { id in
                    if let item = node.selectableItem(id, enabled: interactions.enabled) {
                        interactions.activate(item)
                    }
                }
            )) {
                ForEach(node.items) { item in
                    Text(item.node.text)
                        .lineLimit(2)
                        .help(item.node.text)
                        .disabled(!interactions.enabled(item.node))
                        .tag(item.id)
                }
            }
            .listStyle(.sidebar)
            .accessibilityLabel(node.placeholder ?? "Items")
        case ("item", _):
            Button { interactions.activate(node) } label: {
                Text(node.text)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(5)
                    .background(node.selected ? Color.accentColor.opacity(0.17) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(node.text)
            .accessibilityAddTraits(node.selected ? .isSelected : [])
            .disabled(!interactions.enabled(node))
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
            TextField(node.placeholder ?? "Filter", text: Binding(
                get: { interactions.text(node) },
                set: { interactions.write(node, $0) }
            ))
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
            TextEditor(text: Binding(
                get: { interactions.text(node) },
                set: { interactions.write(node, $0) }
            ))
            .font(.system(.body, design: .monospaced))
            .disabled(!interactions.enabled(node))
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
