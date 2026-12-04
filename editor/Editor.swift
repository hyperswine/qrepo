import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EditorHost: ObservableObject {
    @Published private(set) var frame: Frame?
    @Published private(set) var error: String?
    @Published private(set) var pending: Event?
    @Published private(set) var searchText = ""
    @Published private(set) var syncing = false
    @Published private(set) var resolvingMerge = false
    var busy: Bool { syncing || resolvingMerge }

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
        scheduledEdit?.cancel()
        if let pending { send(pending) }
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
        if self.frame?.root != frame.root || self.frame?.remote != frame.remote { searchText = "" }
        if let pending, pending.path != frame.path || (pending.revision ?? 0) <= frame.revision {
            self.pending = nil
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
            if self.frame?.autoSyncReady == true && self.pending == nil && !self.showingPicker {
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
        guard !busy, error == nil, frame?.path == path, pending?.text != text else { return }
        guard text.utf8.count <= limit, !text.utf8.contains(0) else {
            send(Event(event: "invalid", reason: "Use UTF-8 text up to 256 KiB."))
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
        guard !busy else { return }
        searchText = text
        send(Event(event: action, argument: text))
    }

    var interactions: NativeInteractions {
        NativeInteractions(
            activate: { [self] node in
                action(node.action, argument: node.argument.isEmpty ? nil : node.argument)
            },
            enabled: { [self] node in
                guard !busy, error == nil else { return false }
                if pending == nil || node.tag != "button" { return node.enabled }
                // Typing is visible before the FP-RISC frame that acknowledges it.
                return node.action == "save" || (node.enabled &&
                    ["preview", "workingDraft", "refresh", "toggleDiff", "filterHistory", "moreHistory", "toggleAutoSync"].contains(node.action))
            },
            label: { [self] node in node.action == "confirmSync" && syncing ? "Syncing…" : node.text },
            text: { [self] node in
                if node.role == "search" { return searchText }
                return pending?.path == node.key ? pending?.text ?? node.value : node.value
            },
            write: { [self] node, text in
                if node.role == "search" { search(text, action: node.action) }
                else if node.role == "document-modes" { action(node.action, argument: text) }
                else { edit(text, path: node.key) }
            }
        )
    }

    func action(_ name: String, argument: String? = nil) {
        guard !busy, transport != nil, error == nil else { return }
        if name == "sync" || name == "confirmSync" || name == "autoSync" {
            guard pending == nil, frame?.dirty == false else { return }
            syncing = true
        } else if ["resolveOurs", "resolveTheirs", "resolveBoth", "commitMerge"].contains(name) {
            guard pending == nil, frame?.dirty == false else { return }
            resolvingMerge = true
        }
        scheduledEdit?.cancel()
        if let pending { send(pending) }
        send(Event(event: name, argument: argument))
    }
}

@MainActor
final class EditorLifecycle: NSObject, NSApplicationDelegate {
    weak var host: EditorHost?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let host, host.frame?.remote?.isEmpty == false,
           host.frame?.dirty == true || host.pending != nil {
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
                                        title: frame.title, syncing: host.syncing)
                } else if host.error == nil {
                    ProgressView("Starting QRepo Editor…").padding()
                }
                if let error = host.error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled).padding()
                }
            }
            .frame(minWidth: 720, minHeight: 420)
            .task {
                lifecycle.host = host
                host.start()
            }
        }
        .defaultSize(width: 1000, height: 680)
        .commands {
            SidebarCommands()
            CommandGroup(after: .newItem) {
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
                fileCommand("checkpoint", title: "Checkpoint Workspace")
                fileCommand("sync", title: "Sync")
                if let action = host.frame?.tree.toolbarActions.first(where: { $0.node.action == "toggleAutoSync" })?.node {
                    AutoSyncToggle(node: action, interactions: host.interactions)
                }
            }
        }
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
