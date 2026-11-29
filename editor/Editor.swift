import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Node: Decodable, Sendable {
    let tag: String
    let role: String
    let key: String
    let action: String
    let argument: String
    let selected: Bool
    let width: Int
    let enabled: Bool
    let spacing: Int
    let padding: Int
    let value: String
    let children: [Child]

    enum Child: Decodable, Sendable {
        case text(String)
        case node(Node)

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let text = try? value.decode(String.self) {
                self = .text(text)
            } else {
                self = .node(try value.decode(Node.self))
            }
        }
    }

    var text: String {
        children.compactMap { if case .text(let value) = $0 { value } else { nil } }.joined()
    }

    var nodes: [Node] {
        children.compactMap { if case .node(let node) = $0 { node } else { nil } }
    }

    struct Item: Identifiable {
        let id: String
        let node: Node
    }

    var items: [Item] {
        nodes.enumerated().map { index, node in
            Item(id: node.key.isEmpty ? "index:\(index)" : "key:\(node.key)", node: node)
        }
    }
}

struct Frame: Decodable, Sendable {
    let title: String
    let root: String
    let path: String
    let revision: Int
    let dirty: Bool
    let effect: String
    let tree: Node
}

struct Event: Encodable {
    let event: String
    var root: String? = nil
    var path: String? = nil
    var revision: Int? = nil
    var text: String? = nil
    var reason: String? = nil
    var argument: String? = nil
}

// Only the queue and EOF flag are shared. The callbacks and decoder run on
// the FP-RISC worker, and published frames cross to the main actor by value.
private final class EmbeddedTransport: @unchecked Sendable {
    private let input = NSCondition()
    private var events: [Data] = []
    private var closed = false
    private let onFrame: @Sendable (Frame) -> Void
    private let onError: @Sendable (String) -> Void

    init(onFrame: @escaping @Sendable (Frame) -> Void, onError: @escaping @Sendable (String) -> Void) {
        self.onFrame = onFrame
        self.onError = onError
    }

    func send(_ event: Data) {
        input.lock()
        defer { input.unlock() }
        guard !closed else { return }
        events.append(event)
        input.signal()
    }

    func finish() {
        input.lock()
        closed = true
        input.signal()
        input.unlock()
    }

    private func next() -> Data? {
        input.lock()
        defer { input.unlock() }
        while events.isEmpty && !closed { input.wait() }
        return events.isEmpty ? nil : events.removeFirst()
    }

    func run(qr: String) -> Int32 {
        let context = Unmanaged.passUnretained(self).toOpaque()
        return withExtendedLifetime(self) {
            qr.withCString { qrPath in
                qrepo_editor_run(qrPath, context, { context, bytes, size in
                    let worker = Unmanaged<EmbeddedTransport>.fromOpaque(context!).takeUnretainedValue()
                    guard let event = worker.next() else { return 0 }
                    guard let allocation = malloc(event.count) else {
                        worker.onError("Could not allocate the FP-RISC event buffer.")
                        worker.finish()
                        return 0
                    }
                    event.copyBytes(to: UnsafeMutableRawBufferPointer(start: allocation, count: event.count))
                    bytes?.pointee = allocation.assumingMemoryBound(to: CChar.self)
                    size?.pointee = event.count
                    return 1
                }, { context, bytes, size in
                    let worker = Unmanaged<EmbeddedTransport>.fromOpaque(context!).takeUnretainedValue()
                    do {
                        worker.onFrame(try JSONDecoder().decode(Frame.self, from: Data(bytes: bytes!, count: size)))
                    } catch {
                        worker.onError("Cannot read the FP-RISC view: \(error.localizedDescription)")
                        worker.finish()
                    }
                })
            }
        }
    }
}

@MainActor
final class EditorHost: ObservableObject {
    @Published private(set) var frame: Frame?
    @Published private(set) var error: String?
    @Published private(set) var pending: Event?
    @Published private(set) var searchText = ""

    private var sequence = 0
    private var scheduledEdit: Task<Void, Never>?
    private var transport: EmbeddedTransport?
    private var terminationReply: (() -> Void)?
    private let limit = 262144

    func start() {
        guard transport == nil, error == nil else { return }
        guard let qr = Bundle.main.url(forAuxiliaryExecutable: "qr") else {
            error = "The app bundle is missing QRepo."
            return
        }
        let engine = EmbeddedTransport(onFrame: { [weak self] frame in
            DispatchQueue.main.async { self?.receive(frame) }
        }, onError: { [weak self] message in
            DispatchQueue.main.async { self?.report(message) }
        })
        transport = engine
        Thread.detachNewThread { [weak self] in
            let status = engine.run(qr: qr.path)
            DispatchQueue.main.async {
                guard let self else { return }
                self.transport = nil
                if let reply = self.terminationReply {
                    self.terminationReply = nil
                    reply()
                } else if self.error == nil {
                    self.report("The FP-RISC editor stopped (status \(status)).")
                }
            }
        }
    }

    func stopForTermination(_ reply: @escaping () -> Void) -> Bool {
        guard let transport else { return false }
        guard terminationReply == nil else { return true }
        terminationReply = reply
        scheduledEdit?.cancel()
        if let pending { send(pending) }
        transport.finish()
        return true
    }

    private func report(_ message: String) { error = message }

    private func send(_ event: Event) {
        guard let transport, error == nil else { return }
        do {
            transport.send(try JSONEncoder().encode(event))
        } catch {
            report(error.localizedDescription)
        }
    }

    private func receive(_ frame: Frame) {
        if self.frame?.root != frame.root { searchText = "" }
        if let pending, pending.path != frame.path || (pending.revision ?? 0) <= frame.revision {
            self.pending = nil
        }
        self.frame = frame
        switch frame.effect {
        case "pickWorkspace": choose(folder: true, root: frame.root)
        case "pickFile": choose(folder: false, root: frame.root)
        default: break
        }
    }

    private func choose(folder: Bool, root: String) {
        let panel = NSOpenPanel()
        panel.title = folder ? "Open QRepo Workspace" : "Open Markdown File"
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = false
        if !root.isEmpty { panel.directoryURL = URL(fileURLWithPath: root, isDirectory: true) }
        if !folder {
            panel.allowedContentTypes = ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }
        }
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let selected = url.standardizedFileURL.resolvingSymlinksInPath()
            if folder {
                self.send(Event(event: "workspace", root: selected.path))
            } else {
                let prefix = root.hasSuffix("/") ? root : root + "/"
                guard selected.path.hasPrefix(prefix) else {
                    self.send(Event(event: "invalid", reason: "Choose a file inside the QRepo workspace."))
                    return
                }
                self.send(Event(event: "open", path: String(selected.path.dropFirst(prefix.count))))
            }
        }
    }

    func edit(_ text: String, path: String) {
        guard error == nil, frame?.path == path, pending?.text != text else { return }
        guard text.utf8.count <= limit, !text.utf8.contains(0) else {
            send(Event(event: "invalid", reason: "Use UTF-8 Markdown up to 256 KiB."))
            return
        }
        sequence += 1
        let event = Event(event: "edit", path: path, revision: sequence, text: text)
        pending = event
        scheduledEdit?.cancel()
        scheduledEdit = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                self?.send(event)
            } catch is CancellationError {
                // A newer edit or an explicit command has taken this one's place.
            } catch {
                self?.report(error.localizedDescription)
            }
        }
    }

    func search(_ text: String, action: String) {
        searchText = text
        send(Event(event: action, argument: text))
    }

    func action(_ name: String, argument: String? = nil) {
        scheduledEdit?.cancel()
        if let pending { send(pending) }
        send(Event(event: name, argument: argument))
    }
}

struct NativeNode: View {
    let node: Node
    @ObservedObject var host: EditorHost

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
        case ("item", _):
            Button { host.action(node.action, argument: node.argument) } label: {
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
            .disabled(host.error != nil || !buttonEnabled)
        case ("row", _):
            HStack(spacing: CGFloat(node.spacing)) { children }
        case ("split", _):
            HSplitView {
                ForEach(node.items) { item in
                    NativeNode(node: item.node, host: host)
                        .frame(minHeight: 320, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(minHeight: 320, maxHeight: .infinity)
        case ("search", _):
            TextField("Find files", text: Binding(
                get: { host.searchText },
                set: { host.search($0, action: node.action) }
            ))
            .disabled(!node.enabled || host.error != nil)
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
        case ("markdown", _):
            MarkdownPreview(source: node.text)
                .frame(minWidth: 220)
                .accessibilityLabel("Markdown preview")
        case (_, "button"):
            Button(node.text) { host.action(node.action) }
                .disabled(host.error != nil || !buttonEnabled)
        case (_, "textarea"):
            TextEditor(text: Binding(
                get: { host.pending?.path == node.key ? host.pending?.text ?? node.value : node.value },
                set: { host.edit($0, path: node.key) }
            ))
            .font(.system(.body, design: .monospaced))
            .disabled(host.error != nil || !node.enabled)
            .frame(minWidth: 240, minHeight: 220)
            .accessibilityLabel("Markdown source")
        default:
            Text(node.text).textSelection(.enabled)
        }
    }

    private var buttonEnabled: Bool {
        guard host.pending != nil else { return node.enabled }
        // A local edit is visible before the frame that acknowledges it.
        return node.action == "save" || (node.enabled && ["preview", "workingDraft", "refresh", "toggleDiff", "filterHistory", "moreHistory"].contains(node.action))
    }

    private var children: some View {
        ForEach(node.items) { item in
            NativeNode(node: item.node, host: host)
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

@MainActor
final class EditorLifecycle: NSObject, NSApplicationDelegate {
    weak var host: EditorHost?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if host?.stopForTermination({ sender.reply(toApplicationShouldTerminate: true) }) == true {
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct QRepoEditor: App {
    @StateObject private var host = EditorHost()
    @NSApplicationDelegateAdaptor(EditorLifecycle.self) private var lifecycle

    var body: some Scene {
        Window("QRepo Editor", id: "editor") {
            VStack(alignment: .leading, spacing: 0) {
                if let frame = host.frame {
                    NativeNode(node: frame.tree, host: host)
                        .navigationTitle(frame.title)
                } else if host.error == nil {
                    ProgressView("Starting QRepo Editor…").padding()
                }
                if let error = host.error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled).padding()
                }
            }
            .frame(minWidth: 900, minHeight: 460)
            .task {
                lifecycle.host = host
                host.start()
            }
        }
        .defaultSize(width: 1180, height: 690)
        .commands {
            CommandGroup(replacing: .saveItem) {
                Button("Save") { host.action("save") }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(host.error != nil || (host.frame?.dirty != true && host.pending == nil))
            }
        }
    }
}
