import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EditorHost: ObservableObject {
    @Published private(set) var frame: Frame?
    @Published private(set) var error: String?
    @Published private var drafts: [String: Event] = [:]
    @Published private(set) var recent = UserDefaults.standard.stringArray(forKey: "recentWorkspaces") ?? []
    private var pending: Event?
    var editing: Bool { !drafts.isEmpty }

    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: "recentWorkspaces")
    }

    func openRecent(_ root: String) {
        guard !busy, !editing, frame?.peer == nil, frame?.dirty == false else { return }
        send(Event(event: "workspace", root: root))
    }

    private func newNote(pane: String?) {
        guard !showingPicker else { return }
        showingPicker = true
        defer { showingPicker = false }
        let alert = NSAlert()
        alert.messageText = "New Note"
        alert.informativeText = "Create a file in the workspace folder."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 215, height: 24))
        field.placeholderString = "Note name"
        let format = NSPopUpButton(frame: NSRect(x: 220, y: 0, width: 154, height: 26))
        format.addItems(withTitles: ["Markdown (.md)", "Plain text (.txt)"])
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 374, height: 28))
        row.addSubview(field)
        row.addSubview(format)
        alert.accessoryView = row
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            send(Event(event: "invalid", reason: "Enter a note name without folders or a leading dot."))
            return
        }
        if !["md", "txt"].contains((name as NSString).pathExtension.lowercased()) {
            name += format.indexOfSelectedItem == 0 ? ".md" : ".txt"
        }
        send(Event(event: "create", pane: pane, path: name))
    }
    @Published private(set) var searchText = ""
    @Published private(set) var syncing = false
    @Published private(set) var resolvingMerge = false
    @Published var reviewing = false
    @Published private(set) var loadingReview = false
    var busy: Bool { syncing || resolvingMerge || loadingReview || reviewing }

    func unsaved(_ path: String) -> Bool {
        guard let frame, !path.isEmpty else { return false }
        return drafts[path] != nil || (frame.path == path && frame.dirty)
            || (frame.peerPath == path && frame.peerDirty)
    }

    func confirmCheckpoint() {
        guard reviewing, let frame, frame.canCheckpoint, !editing else { return }
        reviewing = false
        send(Event(event: "checkpoint", argument: frame.token))
    }

    private var sequence = 0
    private var scheduledEdit: Task<Void, Never>?
    private var autoSyncTask: Task<Void, Never>?
    private var showingPicker = false
    private var transport: EmbeddedTransport?
    private var terminationReply: (() -> Void)?
    private let limit = 262144

    func start() {
        guard transport == nil, error == nil else { return }
        guard let qr = Bundle.main.url(forAuxiliaryExecutable: "qr") else {
            error = "The app bundle is missing QRepo."
            return
        }
        let engine = EmbeddedTransport(onFrame: { [weak self] (frame: Frame) in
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
                self.autoSyncTask?.cancel()
                self.autoSyncTask = nil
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
        autoSyncTask?.cancel()
        autoSyncTask = nil
        flushEdit()
        transport.finish()
        return true
    }

    private func report(_ message: String) { error = message }

    private func send(_ event: Event) {
        guard let transport, error == nil else { return }
        do {
            try transport.send(event)
        } catch {
            report(error.localizedDescription)
        }
    }

    private func receive(_ frame: Frame) {
        if self.frame?.root != frame.root || self.frame?.remote != frame.remote {
            searchText = ""
            if !frame.root.isEmpty && frame.remote?.isEmpty != false {
                recent = [frame.root] + recent.filter { $0 != frame.root }.prefix(7)
                UserDefaults.standard.set(recent, forKey: "recentWorkspaces")
            }
        }
        drafts = drafts.filter { path, event in
            let revision = path == frame.path ? frame.revision : frame.peerRevision
            return (path == frame.path || path == frame.peerPath) && (event.revision ?? 0) > revision
        }
        let wasAutoSyncing = self.frame?.autoSync == true
        self.frame = frame
        if !frame.autoSync {
            autoSyncTask?.cancel()
            autoSyncTask = nil
        } else if frame.effect == "workspaceSaved" || !wasAutoSyncing {
            scheduleAutoSync(after: .seconds(2))
        }
        switch frame.effect {
        case "reviewCheckpoint":
            loadingReview = false
            reviewing = true
        case "syncFinished": syncing = false
        case "mergeActionFinished": resolvingMerge = false
        case "pickWorkspace": choose(folder: true, root: frame.root)
        case "pickFile": choose(folder: false, root: frame.root)
        case "pickRemote": chooseRemote(frame.remote)
        case "confirmRemoteRefresh": confirmRemoteRefresh()
        default: break
        }
    }

    private func scheduleAutoSync(after delay: Duration = .seconds(60)) {
        autoSyncTask?.cancel()
        autoSyncTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.frame?.autoSync == true, self.terminationReply == nil else { return }
            if self.frame?.autoSyncReady == true && !self.editing && !self.showingPicker {
                self.action("autoSync")
            }
            self.scheduleAutoSync()
        }
    }

    private func chooseRemote(_ current: String?) {
        showingPicker = true
        defer { showingPicker = false }
        let alert = NSAlert()
        alert.messageText = "Connect to QRepo Server"
        alert.informativeText = "Enter the address of a local qr serve instance."
        let address = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        address.placeholderString = "http://127.0.0.1:2005"
        address.stringValue = current ?? ""
        alert.accessoryView = address
        alert.window.initialFirstResponder = address
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            send(Event(event: "remote", argument: address.stringValue))
        }
    }

    private func confirmRemoteRefresh() {
        showingPicker = true
        defer { showingPicker = false }
        let alert = NSAlert()
        alert.messageText = "Discard the Unsaved Draft?"
        alert.informativeText = "Refresh opens the latest server version. Cancel to keep or copy your draft."
        alert.addButton(withTitle: "Keep Draft")
        alert.addButton(withTitle: "Discard and Refresh")
        if alert.runModal() == .alertSecondButtonReturn {
            send(Event(event: "confirmRemoteRefresh"))
        }
    }

    private func choose(folder: Bool, root: String) {
        guard !showingPicker else { return }
        showingPicker = true
        let panel = NSOpenPanel()
        panel.title = folder ? "Open QRepo Workspace" : "Open Text File"
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = false
        if !root.isEmpty { panel.directoryURL = URL(fileURLWithPath: root, isDirectory: true) }
        if !folder {
            panel.allowedContentTypes = ["md", "markdown", "txt"].compactMap { UTType(filenameExtension: $0) }
        }
        let complete: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            self.showingPicker = false
            guard response == .OK, let url = panel.url else { return }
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
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: complete)
        } else {
            panel.begin(completionHandler: complete)
        }
    }

    func edit(_ text: String, path: String) {
        guard !busy, error == nil, let frame, frame.path == path || frame.peerPath == path, drafts[path]?.text != text else { return }
        guard text.utf8.count <= limit, !text.utf8.contains(0) else {
            send(Event(event: "invalid", reason: "Use UTF-8 text up to 256 KiB."))
            return
        }
        if pending?.path != path { flushEdit() }
        let right = path == frame.path ? frame.right : !frame.right
        sequence += 1
        let event = Event(event: "edit", pane: right ? "right" : "left", path: path, revision: sequence, text: text)
        drafts[path] = event
        pending = event
        scheduledEdit?.cancel()
        scheduledEdit = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                self?.flushEdit()
            } catch is CancellationError {
                // A newer edit or an explicit command has taken this one's place.
            } catch {
                self?.report(error.localizedDescription)
            }
        }
    }

    private func flushEdit() {
        scheduledEdit?.cancel()
        if let pending { send(pending) }
        pending = nil
    }

    func search(_ text: String, action: String) {
        guard !busy else { return }
        searchText = text
        send(Event(event: action, argument: text))
    }

    var interactions: NativeInteractions { controls(nil) }

    func controls(_ pane: String?) -> NativeInteractions {
        let right = pane == "right"
        return NativeInteractions(
            changes: right == frame?.right ? frame?.changes : frame?.peerChanges,
            activate: { [self] node in
                action(node.action, pane: pane, argument: node.argument.isEmpty ? nil : node.argument)
            },
            enabled: { [self] node in
                guard !busy, error == nil else { return false }
                if !editing || node.tag != "button" { return node.enabled }
                // Typing is visible before the FP-RISC frame that acknowledges it.
                return node.action == "save" || (node.action == "split" && node.enabled) || (node.enabled &&
                    ["preview", "workingDraft", "refresh", "toggleDiff", "filterHistory", "moreHistory", "toggleAutoSync"].contains(node.action))
            },
            label: { [self] node in node.action == "confirmSync" && syncing ? "Syncing…" : node.text },
            text: { [self] node in
                if node.role == "search" { return searchText }
                return drafts[node.key]?.text ?? node.value
            },
            write: { [self] node, text in
                if node.role == "search" { search(text, action: node.action) }
                else if node.role == "document-modes" { action(node.action, pane: pane, argument: text) }
                else { edit(text, path: node.key) }
            }
        )
    }

    func action(_ name: String, pane: String? = nil, argument: String? = nil) {
        guard !busy, transport != nil, error == nil else { return }
        if name == "checkpoint" || name == "reviewCheckpoint" {
            guard frame?.root.isEmpty == false else { return }
            flushEdit()
            loadingReview = true
            send(Event(event: "reviewCheckpoint", pane: pane))
            return
        }
        if name == "newNote" {
            newNote(pane: pane)
            return
        }
        if name == "sync" || name == "confirmSync" || name == "autoSync" {
            guard !editing, frame?.dirty == false else { return }
            syncing = true
        } else if ["resolveOurs", "resolveTheirs", "resolveBoth", "commitMerge"].contains(name) {
            guard !editing, frame?.dirty == false else { return }
            resolvingMerge = true
        }
        flushEdit()
        send(Event(event: name, pane: pane, argument: argument))
    }
}

@MainActor
final class EditorLifecycle: NSObject, NSApplicationDelegate {
    weak var host: EditorHost?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let host, host.frame?.remote?.isEmpty == false,
           host.frame?.dirty == true || host.editing {
            let alert = NSAlert()
            alert.messageText = "Quit With an Unsaved Server Draft?"
            alert.informativeText = "Keep editing to publish or copy your draft before quitting."
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: "Quit")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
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
                    NativeWindowContent(node: frame.tree, interactions: host.interactions,
                                        title: frame.root.isEmpty ? frame.title : (frame.root as NSString).lastPathComponent,
                                        syncing: host.syncing, split: frame.peer != nil) { detail in
                        HSplitView {
                            column(frame, detail, right: false)
                            if frame.peer != nil { column(frame, detail, right: true) }
                        }
                    } recents: { recentMenu } changes: {
                        if !frame.root.isEmpty { ChangesSidebar(host: host, frame: frame) }
                    }
                } else if host.error == nil {
                    ProgressView("Starting QRepo Editor…").padding()
                }
                if let error = host.error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled).padding()
                }
            }
            .sheet(isPresented: $host.reviewing) {
                if let frame = host.frame { CheckpointSheet(host: host, frame: frame) }
            }
            .frame(minWidth: host.frame?.peer == nil ? 720 : 900, minHeight: 420)
            .task {
                lifecycle.host = host
                host.start()
            }
        }
        .defaultSize(width: 1000, height: 680)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .newItem) {
                fileCommand("newNote", title: "New Note…").keyboardShortcut("n")
                recentMenu
                fileCommand("split", title: "Split Editor").keyboardShortcut("\\")
                fileCommand("chooseWorkspace", title: "Open Workspace…")
                    .keyboardShortcut("o")
                fileCommand("chooseFile", title: "Open File…")
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                fileCommand("chooseRemote", title: "Connect to Server…")
                fileCommand("refresh", title: "Refresh")
                    .keyboardShortcut("r")
            }
            CommandGroup(replacing: .saveItem) {
                fileCommand("save", title: "Save")
                    .keyboardShortcut("s")
                Button("Review Workspace Changes…") { host.action("reviewCheckpoint") }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(host.busy || host.frame?.root.isEmpty != false)
                fileCommand("sync", title: "Sync")
                if let action = host.frame?.tree.toolbarActions.first(where: { $0.node.action == "toggleAutoSync" })?.node {
                    AutoSyncToggle(node: action, interactions: host.interactions)
                }
            }
        }
    }

    private var recentMenu: some View {
        Menu("Open Recent") {
            ForEach(host.recent, id: \.self) { path in
                Button((path as NSString).abbreviatingWithTildeInPath) { host.openRecent(path) }
                    .disabled(host.busy || host.editing || host.frame?.dirty != false || host.frame?.peer != nil)
            }
            Divider()
            Button("Clear Menu") { host.clearRecent() }
        }
        .disabled(host.recent.isEmpty)
    }

    private func column(_ frame: Frame, _ detail: Node, right: Bool) -> some View {
        let active = right == frame.right
        let path = active ? frame.path : frame.peerPath
        let side = right ? "right" : "left"
        return EditorColumn(host: host, node: active ? detail : frame.peer ?? detail,
                            path: path, side: side, active: active,
                            dirty: active ? frame.dirty : frame.peerDirty, split: frame.peer != nil)
            .id([frame.root, frame.remote ?? "", path])
    }

    private func fileCommand(_ action: String, title: String) -> some View {
        let interactions = host.interactions
        let node = host.frame?.tree.toolbarActions.first { $0.node.action == action }?.node
        return Button(node.map(interactions.label) ?? title) {
            if let node { interactions.activate(node) }
        }
        .disabled(!(node.map(interactions.enabled) ?? false))
    }
}

private struct EditorColumn: View {
    @ObservedObject var host: EditorHost
    let node: Node
    let path: String
    let side: String
    let active: Bool
    let dirty: Bool
    let split: Bool
    // The standalone Command Line Tools SDK does not ship SwiftUI's State macro.
    @MainActor private final class Hover: ObservableObject {
        @Published var visible = false
        @Published var recent = true
        @Published var overHUD = false
        var timer: Task<Void, Never>?
        func reveal() {
            timer?.cancel()
            recent = true
            timer = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                self?.recent = false
            }
        }
    }
    @StateObject private var hover = Hover()
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func select() {
        if split && !active { host.action("focus", pane: side) }
    }

    private func tool(_ title: String, _ icon: String, action: String) -> some View {
        Button { host.action(action, pane: side) } label: {
            Label(title, systemImage: icon).labelStyle(.iconOnly).frame(width: 25, height: 24)
        }
        .buttonStyle(.borderless)
        .help(title)
        .disabled(host.busy || (action == "save" && !dirty && !host.editing))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !path.isEmpty && node.nodes.first?.text == path {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text").foregroundStyle(active ? Color.accentColor : Color.secondary)
                    Text(path).font(.headline).lineLimit(1).truncationMode(.middle).help(path)
                    if host.unsaved(path) {
                        Circle().fill(.secondary).frame(width: 7, height: 7).accessibilityLabel("Unsaved")
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        tool(host.frame?.remote?.isEmpty == false ? "Publish" : "Save", "square.and.arrow.down", action: "save")
                        if host.frame?.root.isEmpty == false {
                            tool(split ? "Keep This Column" : "Split Editor", split ? "rectangle" : "rectangle.split.2x1", action: "split")
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(.quaternary))
                    .opacity(hover.visible ? 1 : 0)
                    .allowsHitTesting(hover.visible)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover.visible)
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
                .background(active && split ? Color.accentColor.opacity(0.08) : Color.clear)
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(node.items.dropFirst()) { item in
                        NativeNode(node: item.node, interactions: host.controls(side))
                    }
                }
                .frame(maxWidth: 840, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, split ? 10 : 20)
                .padding(.top, 12)
                if let frame = host.frame, !frame.root.isEmpty {
                    ChangeHUD(host: host, frame: frame, path: path, side: side, active: active)
                        .opacity(hover.overHUD || hover.recent ? 1 : 0)
                        .allowsHitTesting(hover.overHUD || hover.recent)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onHover { hover.overHUD = $0 }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: hover.recent || hover.overHUD)
                        .onAppear { hover.reveal() }
                        .onChange(of: active ? frame.revision : frame.peerRevision) { _, _ in hover.reveal() }
                        .onChange(of: frame.workspace?.head) { _, _ in hover.reveal() }
                        .onChange(of: dirty) { _, _ in hover.reveal() }
                }
            } else if node.role == "empty" {
                VStack(spacing: 14) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 42, weight: .light)).foregroundStyle(.tint)
                    Text(node.placeholder ?? "QRepo Editor").font(.title2.weight(.semibold))
                    Text(node.text).foregroundStyle(.secondary)
                    if host.frame?.root.isEmpty == false {
                        Button("New Note…") { host.action("newNote", pane: side) }.buttonStyle(.borderedProminent)
                    } else if host.frame?.remote?.isEmpty != false {
                        Button("Open Workspace…") { host.action("chooseWorkspace") }.buttonStyle(.borderedProminent)
                        ForEach(host.recent.prefix(4), id: \.self) { path in
                            Button { host.openRecent(path) } label: {
                                Label((path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                                    .lineLimit(1).truncationMode(.middle)
                            }.buttonStyle(.link).help(path)
                        }
                    }
                }
                .padding(24)
                .disabled(host.busy)
            } else {
                NativeNode(node: node, interactions: host.controls(side))
            }
        }
        .frame(minWidth: 290, maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .contentShape(Rectangle())
        .onHover { hover.visible = $0; if $0 { hover.reveal() } }
        .focused($focused)
        .onChange(of: focused) { _, value in if value { select() } }
        .simultaneousGesture(TapGesture().onEnded { select() })
    }
}

private extension Frame {
    var canCheckpoint: Bool {
        !token.isEmpty && workspace?.changes.isEmpty == false && workspace?.conflicts == false
            && peer == nil && !dirty && tree.toolbarActions.contains {
                $0.node.action == "checkpoint" && $0.node.enabled
            }
    }

    var drafts: [String] {
        [dirty ? path : "", peerDirty ? peerPath : ""].filter { !$0.isEmpty }
    }
}

private struct Counts: View {
    let added, removed: Int
    var body: some View {
        HStack(spacing: 5) {
            Text("+\(added)").foregroundStyle(.green)
            Text("−\(removed)").foregroundStyle(.red)
        }.font(.caption.monospacedDigit().weight(.medium))
    }
}

private struct ChangeRow: View {
    let file: WorkspaceChange
    var body: some View {
        HStack(spacing: 7) {
            Text(file.change).font(.caption.monospaced().bold())
                .accessibilityLabel(file.change == "D" ? "Deleted" : file.change == "A" ? "Added" : "Modified")
                .foregroundStyle(file.change == "D" ? Color.red : file.change == "A" ? .green : .blue)
            Text(file.path).lineLimit(1).truncationMode(.middle).help(file.path)
            Spacer(minLength: 2)
            if file.text { Counts(added: file.added, removed: file.removed) }
            else { Image(systemName: "doc").help("No text comparison") }
        }
    }
}

private struct ChangesSidebar: View {
    @ObservedObject var host: EditorHost
    let frame: Frame
    var body: some View {
        Section("Changes") {
            ForEach([frame.path, frame.peerPath].filter { host.unsaved($0) }, id: \.self) { path in
                HStack {
                    Circle().fill(.orange).frame(width: 6, height: 6)
                    Text(path).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let edits = (frame.path == path ? frame.changes : frame.peerChanges)?.disk, !edits.isEmpty {
                        Counts(added: edits.reduce(0) { $0 + $1.added }, removed: edits.reduce(0) { $0 + $1.removed })
                    }
                    Text("Draft").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let status = frame.workspace {
                ForEach(status.changes) { file in
                    let canOpen = file.change != "D" && ["txt", "md", "markdown"].contains((file.path as NSString).pathExtension.lowercased()) && !frame.dirty && !host.editing
                    Button {
                        if canOpen { host.action("open", argument: file.path) }
                        else { host.action("reviewCheckpoint") }
                    } label: { ChangeRow(file: file).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                }
                Button("Review Saved Changes (\(status.changes.count))") { host.action("reviewCheckpoint") }
                    .buttonStyle(.borderless).disabled(host.busy)
            } else { Text("Changes unavailable").foregroundStyle(.secondary) }
        }
    }
}

private struct CheckpointSheet: View {
    @ObservedObject var host: EditorHost
    let frame: Frame
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review Workspace Changes").font(.title2.bold())
            if let status = frame.workspace {
                HStack {
                    Text("\(status.changes.count) saved files since \(status.head.isEmpty ? "the start" : String(status.head.prefix(8)))")
                    Spacer()
                    Counts(added: status.changes.reduce(0) { $0 + $1.added },
                           removed: status.changes.reduce(0) { $0 + $1.removed })
                }
                Text("The checkpoint includes every listed change, including deletions.").foregroundStyle(.secondary)
                List {
                    ForEach(status.changes) { file in ChangeRow(file: file) }
                    if !status.skipped.isEmpty {
                        Section("Skipped") {
                            ForEach(status.skipped, id: \.self) { Text($0).foregroundStyle(.secondary) }
                        }
                    }
                }.listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 8))
                if !frame.drafts.isEmpty {
                    Text("Unsaved drafts are excluded. Save first — " + frame.drafts.joined(separator: ", ")).foregroundStyle(.orange)
                }
                if frame.peer != nil { Text("Close the other column before checkpointing.") }
                if status.conflicts { Text("Resolve the open merge first.") }
                if status.changes.isEmpty { Text("No saved changes since the last checkpoint.") }
            } else { Text("Couldn’t read the workspace. Refresh and try again.") }
            HStack {
                Button("Close") { host.reviewing = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Checkpoint Workspace") { host.confirmCheckpoint() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!frame.canCheckpoint || host.editing)
            }
        }.padding(22).frame(width: 510, height: 400)
    }
}

private struct ChangeHUD: View {
    @ObservedObject var host: EditorHost
    let frame: Frame
    let path, side: String
    let active: Bool
    var body: some View {
        let changes = active ? frame.changes : frame.peerChanges
        let unsaved = host.unsaved(path)
        let saved = frame.workspace?.changes.contains { $0.path == path } == true
        let head = frame.workspace?.head ?? ""
        let label = unsaved ? "Unsaved" : saved ? "Saved" : frame.workspace == nil ? "Unavailable" :
            head.isEmpty ? "No checkpoint" : changes?.checkpoint?.isEmpty == true ? "Checkpointed" : "Check disk"
        HStack(spacing: 10) {
            Circle().fill(unsaved ? Color.orange : saved ? .blue : .secondary).frame(width: 7, height: 7)
            Text(label).fontWeight(.medium)
            if let edits = changes?.checkpoint {
                if !edits.isEmpty {
                    Counts(added: edits.reduce(0) { $0 + $1.added }, removed: edits.reduce(0) { $0 + $1.removed })
                        .help("\(edits.count) changes since the last checkpoint")
                } else if !head.isEmpty {
                    Text(String(head.prefix(8))).monospaced().foregroundStyle(.secondary)
                }
            } else {
                Image(systemName: "exclamationmark.triangle")
                    .help(changes?.problem.isEmpty == false ? (changes?.problem ?? "") : "Over the 1,600-line comparison limit")
            }
            Divider().frame(height: 14)
            Button(saved && !unsaved && frame.peer == nil ? "Checkpoint…" : "Review") {
                host.action("reviewCheckpoint", pane: side)
            }
            if unsaved {
                Button("Save") { host.action("save", pane: side) }.fontWeight(.semibold)
            }
        }.font(.caption).buttonStyle(.borderless).disabled(host.busy)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(.quaternary))
            .shadow(color: .black.opacity(0.09), radius: 5, y: 2)
            .padding(.vertical, 9)
    }
}
