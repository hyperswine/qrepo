import AppKit
import Foundation

// The worker is the sole writer. The semaphore publishes its results to main.
private final class RunResult: @unchecked Sendable {
    var frames: [Frame] = []
    var errors: [String] = []
    var status: Int32?
}

@main
struct EditorSmoke {
    static let saved = "# Saved by the linked editor\n\nCheckpoint text.\n"
    static let incomingConflict = "# Remote divergent edit\n"
    static let manualResolution = "# Hand-edited resolution\n"
    static let remote = "# Incoming from a peer\n"
    static let draft = "# Recovered by the linked editor\n\nUnsaved text.\n"

    @MainActor
    static func main() throws {
        let args = CommandLine.arguments
        if args.dropFirst().first == "markdown-formatting" {
            checkMarkdownFormatting()
            return
        }
        if args.count == 6 && args[3] == "remote" {
            try remoteWorkspace(qr: args[1], origin: args[2], firstRevision: args[4], mode: args[5])
            return
        }
        precondition(args.count == 4, "usage: editor-smoke QR WORKSPACE save|draft|recover|sync-*")
        let qr = args[1]
        let root = args[2]
        let path = args[3] == "plain-text" ? "notes.txt" : "notes.md"
        let workspace = Event(event: "workspace", root: root)
        let open = Event(event: "open", argument: path)
        if args[3] == "changes" {
            let frames = try run(qr: qr, events: [
                workspace, open,
                Event(event: "edit", path: path, revision: 1, text: "hello 📝\nNEW\nkeep\n"),
                Event(event: "reviewCheckpoint"), Event(event: "save"),
                Event(event: "reviewCheckpoint"), Event(event: "checkpoint", argument: "stale"),
                Event(event: "checkpoint"),
                Event(event: "edit", path: path, revision: 2, text: "first\nhello 📝\nNEW\nkeep\n"),
                Event(event: "split"), Event(event: "open", path: "other.txt")
            ])
            let edits = frames[3].changes?.checkpoint
            precondition(edits?.map(\.kind) == ["Modified", "Deleted"])
            precondition(edits?.map(\.line) == [1, 3])
            precondition(edits?.first?.before == "old\n" && edits?.first?.after == "NEW\n")
            precondition(frames[4].dirty && frames[4].effect == "reviewCheckpoint")
            precondition(frames[5].changes?.disk == [] && frames[5].changes?.checkpoint == edits)
            precondition(frames[6].workspace?.changes.map(\.change).sorted() == ["A", "D", "M"])
            precondition(!frames[6].token.isEmpty && frames[7].workspace?.head == frames[1].workspace?.head)
            precondition(frames[8].workspace?.changes.isEmpty == true && frames[8].changes?.checkpoint == [])
            precondition(frames[8].workspace?.head != frames[1].workspace?.head)
            precondition(frames[9].changes?.checkpoint?.first?.kind == "Added")
            precondition(frames[11].peerChanges == frames[9].changes && frames[11].changes?.checkpoint == [])
            print("Draft, disk, checkpoint, stale review and per-column changes: PASS")
            return
        }
        if args[3] == "columns" {
            let left = "First.md"
            let right = "Second.txt"
            let frames = try run(qr: qr, events: [
                workspace, Event(event: "create", path: left),
                Event(event: "edit", pane: "left", path: left, revision: 1, text: "# First"),
                Event(event: "split"), Event(event: "create", path: right),
                Event(event: "edit", pane: "right", path: right, revision: 2, text: "Second"),
                Event(event: "split"), Event(event: "workspace", root: root),
                Event(event: "save"), Event(event: "focus", pane: "left"),
                Event(event: "save"), Event(event: "open", path: right), Event(event: "split"),
                Event(event: "create", path: left), Event(event: "create", path: "../outside.md"),
                Event(event: "create", path: "bad.bin")
            ])
            precondition(frames[2].path == left && frames[4].right && frames[4].peerDirty)
            precondition(frames[6].dirty && frames[6].peerDirty && frames[6].peerPath == left)
            precondition(frames[8].path == right && frames[8].peerDirty)
            precondition(!frames[9].dirty && frames[9].peerDirty)
            precondition(!frames[10].right && frames[10].dirty && frames[10].peerRevision == 2)
            precondition(frames[12].right && frames[12].path == right)
            precondition(frames[13...].allSatisfy { $0.peer == nil && $0.path == right })
            let first = try String(contentsOfFile: root + "/" + left, encoding: .utf8)
            let second = try String(contentsOfFile: root + "/" + right, encoding: .utf8)
            precondition(first == "# First" && second == "Second")
            precondition(!FileManager.default.fileExists(atPath: root + "/../outside.md"))
            precondition(!FileManager.default.fileExists(atPath: root + "/bad.bin"))
            print("Exclusive notes, independent drafts and split safeguards: PASS")
            return
        }
        if args[3] == "restart" {
            guard qrepo_editor_restartable() != 0 else {
                print("Linked editor restart: SKIP (compiler pin predates restart support)")
                return
            }
            let first = try run(qr: qr, events: [
                workspace, open, Event(event: "edit", path: path, revision: 1, text: saved)
            ])
            precondition(first.last?.dirty == true)
            let second = try run(qr: qr, events: [
                workspace, open, Event(event: "recoverDraft"), Event(event: "save")
            ])
            precondition(second[0].root.isEmpty && second[0].path.isEmpty && second[0].revision == 0)
            precondition(contains(action: "recoverDraft", in: second[2].tree))
            precondition(second[3].dirty && editor(second[3].tree)?.value == saved)
            precondition(!second[4].dirty)
            let reopened = try String(contentsOf: URL(fileURLWithPath: root).appendingPathComponent(path),
                                      encoding: .utf8)
            precondition(reopened == saved)
            print("Linked editor restarted and recovered the draft in one process: PASS")
            return
        }
        let events: [Event]
        switch args[3] {
        case "plain-text":
            events = [workspace, open, Event(event: "edit", path: path, revision: 1, text: saved),
                      Event(event: "save"), Event(event: "checkpoint")]
        case "save":
            events = [workspace, open, Event(event: "edit", path: path, revision: 1, text: saved),
                      Event(event: "save"), Event(event: "checkpoint"),
                      Event(event: "documentMode", argument: "preview"), Event(event: "documentMode", argument: "source")]
        case "draft":
            events = [workspace, open, Event(event: "edit", path: path, revision: 1, text: draft)]
        case "recover":
            events = [workspace, open, Event(event: "recoverDraft"), Event(event: "save")]
        case "auto-off":
            events = [workspace, open, Event(event: "autoSync")]
        case "auto-dirty":
            events = [workspace, open, Event(event: "toggleAutoSync"),
                      Event(event: "edit", path: path, revision: 1, text: draft), Event(event: "autoSync")]
        case "auto-held", "auto-pull", "auto-no-remote", "auto-conflict":
            events = [workspace, open, Event(event: "toggleAutoSync"), Event(event: "autoSync")]
        case "auto-push":
            events = [workspace, open, Event(event: "toggleAutoSync"),
                      Event(event: "edit", path: path, revision: 1, text: saved), Event(event: "save"),
                      Event(event: "documentMode", argument: "preview"), Event(event: "autoSync"),
                      Event(event: "toggleAutoSync")]
        case "sync-push":
            events = [workspace, open, Event(event: "edit", path: path, revision: 1, text: saved),
                      Event(event: "save"), Event(event: "sync"), Event(event: "confirmSync")]
        case "sync-dirty":
            events = [workspace, open, Event(event: "edit", path: path, revision: 1, text: draft),
                      Event(event: "sync")]
        case "sync-resolve":
            events = [workspace, open,
                      Event(event: "selectConflict", argument: path), Event(event: "resolveTheirs"),
                      Event(event: "selectConflict", argument: "manual.md"), Event(event: "editConflict"),
                      Event(event: "edit", path: "manual.md", revision: 1, text: manualResolution),
                      Event(event: "save"), Event(event: "markResolved"),
                      Event(event: "selectConflict", argument: "both.md"), Event(event: "resolveBoth"),
                      Event(event: "selectConflict", argument: "local-choice.md"), Event(event: "resolveOurs"),
                      Event(event: "commitMerge"), Event(event: "sync"), Event(event: "confirmSync")]
        case "sync-unconfigured":
            events = [workspace, open, Event(event: "sync")]
        case "sync-pull", "sync-conflict", "sync-failed", "sync-converge":
            events = [workspace, open, Event(event: "sync"), Event(event: "confirmSync")]
        default:
            fatalError("Unknown smoke phase: \(args[3])")
        }

        let frames = try run(qr: qr, events: events)
        precondition(frames[0].title == "QRepo Editor" && frames[2].path == path)
        let file = URL(fileURLWithPath: root).appendingPathComponent(path)
        let contents = try String(contentsOf: file, encoding: .utf8)

        switch args[3] {
        case "plain-text":
            let files = role("selection-list", in: frames[2].tree)
            precondition(files?.selectedItemID == "key:notes.txt")
            precondition(role("document-modes", in: frames[2].tree) == nil)
            precondition(editor(frames[2].tree)?.placeholder == "Plain text source")
            precondition(!frames[4].dirty && contents == saved)
        case "save":
            let files = role("selection-list", in: frames[1].tree)
            let clicked = files?.selectableItem("key:notes.md", enabled: { $0.enabled })
            precondition(clicked?.action == "open" && clicked?.argument == path)
            let selectedFiles = role("selection-list", in: frames[2].tree)
            precondition(selectedFiles?.selectedItemID == "key:notes.md")
            precondition(selectedFiles?.selectableItem("key:notes.md", enabled: { $0.enabled }) == nil)
            precondition(files?.selectableItem("key:notes.md", enabled: { _ in false }) == nil)
            let toolbar = frames[2].tree.toolbarActions.map { $0.node.action }
            precondition(toolbar == ["newNote", "split", "chooseWorkspace", "chooseFile", "chooseRemote", "refresh", "save", "checkpoint", "sync", "toggleAutoSync"])
            precondition(role("workspace-sidebar", in: frames[2].tree)?.nodes.map(\.placeholder) == ["Files", "Checkpoints"])
            precondition(role("document-modes", in: frames[2].tree)?.nodes.count == 2)
            precondition(frames[2].tree.toolbarActions.map { $0.node.enabled } == [true, true, true, true, true, true, false, true, true, true])
            precondition(frames[3].tree.toolbarActions.map { $0.node.enabled } == [false, true, false, false, false, true, true, false, false, true])
            precondition(frames[4].tree.toolbarActions.map { $0.node.enabled } == [true, true, true, true, true, true, false, true, true, true])
            precondition(frames[3].dirty && frames[3].revision == 1)
            precondition(editor(frames[3].tree)?.value == saved)
            precondition(!frames[4].dirty && contents == saved)
            precondition(role("document-modes", in: frames[6].tree)?.value == "preview")
            precondition(role("document-modes", in: frames[7].tree)?.value == "source")
            precondition(editor(frames[7].tree)?.value == saved)
        case "draft":
            precondition(frames[3].dirty && editor(frames[3].tree)?.value == draft)
            precondition(contents == saved, "An unsaved edit reached the working file")
        case "recover":
            precondition(contains(action: "recoverDraft", in: frames[2].tree))
            precondition(frames[3].dirty && editor(frames[3].tree)?.value == draft)
            precondition(!frames[4].dirty && contents == draft)
        case "auto-off":
            precondition(!frames[3].autoSync && !frames[3].autoSyncReady)
        case "auto-dirty":
            precondition(frames[3].autoSyncReady && frames[5].dirty && !frames[5].autoSyncReady)
        case "auto-held":
            precondition(hasText("Auto Sync held", in: frames[4].tree))
        case "auto-no-remote":
            precondition(hasText("waiting for a configured remote", in: frames[4].tree))
        case "auto-conflict":
            precondition(frames[4].autoSync && !frames[4].autoSyncReady)
        case "auto-pull":
            precondition(contents == remote && editor(frames[4].tree)?.value == remote)
            precondition(hasText("Synced (fast-forward).", in: frames[4].tree))
        case "auto-push":
            precondition(frames[5].effect == "workspaceSaved")
            precondition(frames[7].effect == "syncFinished" && hasText("Synced (checkpointed, pushed).", in: frames[7].tree))
            precondition(role("document-modes", in: frames[7].tree)?.value == "preview")
            precondition(!frames[8].autoSync && contents == saved)
        case "sync-push":
            precondition(hasText("Review Sync", in: frames[5].tree))
            precondition(hasText("Modified · notes.md", in: frames[5].tree))
            precondition(hasText("Added · external.md", in: frames[5].tree))
            precondition(hasText("Outgoing local checkpoint", in: frames[5].tree))
            precondition(action("confirmSync", in: frames[5].tree)?.enabled == true)
            precondition(!frames[6].dirty && contents == saved)
            precondition(hasText("Synced (checkpointed, pushed).", in: frames[6].tree))
        case "sync-pull":
            precondition(contents == remote && editor(frames[4].tree)?.value == remote)
            precondition(hasText("Synced (fast-forward).", in: frames[4].tree))
        case "sync-conflict":
            precondition(hasText("Sync stopped on a merge conflict", in: frames[4].tree))
        case "sync-resolve":
            precondition(hasText("# Local divergent edit", in: frames[3].tree))
            precondition(hasText("# Remote divergent edit", in: frames[3].tree))
            precondition(action("commitMerge", in: frames[4].tree)?.enabled == false)
            precondition(frames[6].path == "manual.md" && frames[7].dirty && !frames[8].dirty)
            precondition(hasText("Resolved · manual.md", in: frames[9].tree))
            precondition(action("commitMerge", in: frames[13].tree)?.enabled == true)
            precondition(hasText("Merge committed.", in: frames[14].tree))
            precondition(hasText("client diverges", in: frames[15].tree))
            precondition(hasText("Resolve merge conflicts", in: frames[15].tree))
            precondition(!hasText("peer diverges", in: frames[15].tree))
            precondition(hasText("Synced (pushed).", in: frames[16].tree) && contents == incomingConflict)
        case "sync-converge":
            precondition(hasText("Synced (fast-forward).", in: frames[4].tree))
            precondition(contents == incomingConflict && editor(frames[4].tree)?.value == incomingConflict)
        case "sync-dirty":
            precondition(frames[4].dirty && editor(frames[4].tree)?.value == draft)
            precondition(hasText("Save or resolve the open draft before syncing", in: frames[4].tree))
        case "sync-unconfigured":
            precondition(hasText("No remote configured", in: frames[3].tree))
            precondition(action("confirmSync", in: frames[3].tree)?.enabled == false)
        case "sync-failed":
            precondition(hasText("Sync failed", in: frames[4].tree))
        default:
            fatalError("Unknown smoke phase")
        }
        if args[3].hasPrefix("sync-") {
            precondition(frames.last?.effect == "syncFinished", "Swift never received the sync acknowledgement")
        }
        print("Linked editor \(args[3]): PASS")
    }

    @MainActor
    static func checkMarkdownFormatting() {
        let tick = "\u{60}"
        let source = "# Heading\n\n🌿 **bold** and [link](https://example.com)\n" +
            tick + tick + tick + "\n**literal**\n" + tick + tick + tick + "\n"
        let storage = NSTextStorage(string: source)
        let hidden = MarkdownFormatting.apply(to: storage, inline: true)
        let offsets = source as NSString
        let bold = offsets.range(of: "**bold**")
        let link = offsets.range(of: "[link](https://example.com)")
        let code = offsets.range(of: "**literal**")
        precondition(storage.string.utf8.elementsEqual(source.utf8))
        precondition(hidden.contains(0) && hidden.contains(bold.location) && !hidden.contains(bold.location + 2))
        precondition(hidden.contains(link.location) && hidden.contains(NSMaxRange(link) - 1))
        precondition(!hidden.contains(code.location))
        precondition(MarkdownFormatting.apply(to: storage, inline: false).isEmpty)
        precondition(storage.string == source)
        print("Inline Markdown preserves source and styles syntax: PASS")
    }

    static func run(qr: String, events: [Event]) throws -> [Frame] {
        let result = RunResult()
        let transport = EmbeddedTransport(onFrame: { (frame: Frame) in result.frames.append(frame) },
                                          onError: { result.errors.append($0) })
        for event in events { try transport.send(event) }
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            result.status = transport.run(qr: qr)
            done.signal()
        }
        transport.finish()
        precondition(done.wait(timeout: .now() + 150) == .success, "FP-RISC worker did not shut down")
        let frames = result.frames
        precondition(result.errors.isEmpty && result.status == 0, "Editor worker failed: \(result.errors)")
        precondition(frames.count == events.count + 1, "Wrong number of rendered frames")
        return frames
    }

    static func remoteWorkspace(qr: String, origin: String, firstRevision: String, mode: String) throws {
        let path = "notes.md"
        let events = [
            Event(event: "chooseRemote"),
            Event(event: "remote", argument: origin),
            Event(event: "open", argument: path),
            Event(event: "preview", argument: firstRevision),
            Event(event: "workingDraft"),
            Event(event: "edit", path: path, revision: 1, text: saved),
            Event(event: "save")
        ]
        let result = RunResult()
        let transport = EmbeddedTransport(onFrame: { (frame: Frame) in
            result.frames.append(frame)
            if mode == "stale" && result.frames.count == 4 {
                FileHandle.standardOutput.write(Data("opened\n".utf8))
                precondition(readLine() == "proceed")
            }
        }, onError: { result.errors.append($0) })
        for event in events { try transport.send(event) }
        transport.finish()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            result.status = transport.run(qr: qr)
            done.signal()
        }
        precondition(done.wait(timeout: .now() + 35) == .success, "Remote editor did not shut down")
        let frames = result.frames
        precondition(result.errors.isEmpty && result.status == 0)
        precondition(frames.count == 8 && frames[1].effect == "pickRemote")
        precondition(frames[2].root.isEmpty && frames[2].remote == origin && frames[3].path == path)
        precondition(action("sync", in: frames[3].tree)?.enabled == false)
        precondition(action("toggleAutoSync", in: frames[3].tree)?.enabled == false)
        precondition(hasText("Page fixture 29", in: frames[4].tree))
        precondition(editor(frames[4].tree) == nil)
        let sidebar = role("workspace-sidebar", in: frames[4].tree)
        precondition(sidebar?.nodes.first(where: { $0.placeholder == "Checkpoints" })?.selectedItemID == "key:\(firstRevision)")
        precondition(contains(action: "workingDraft", in: frames[4].tree))
        let opened = mode == "stale" ? "Newer than the history view\n" : "Peer advanced after editor opened\n"
        precondition(editor(frames[5].tree)?.value == opened)
        precondition(frames[6].dirty && editor(frames[7].tree)?.value == saved)
        if mode == "stale" {
            precondition(frames[7].dirty && hasText("Server revision changed", in: frames[7].tree))
        } else {
            precondition(!frames[7].dirty && hasText("Published notes.md", in: frames[7].tree))
            precondition(hasText("Edit notes.md", in: frames[7].tree))
        }
        print("Linked editor remote \(mode): PASS")
    }

    static func editor(_ node: Node) -> Node? {
        if node.tag == "textarea" { return node }
        return node.nodes.lazy.compactMap(editor).first
    }

    static func hasText(_ expected: String, in node: Node) -> Bool {
        node.text.contains(expected) || node.nodes.contains { hasText(expected, in: $0) }
    }

    static func action(_ name: String, in node: Node) -> Node? {
        if node.action == name { return node }
        return node.nodes.lazy.compactMap { action(name, in: $0) }.first
    }

    static func role(_ name: String, in node: Node) -> Node? {
        if node.role == name { return node }
        return node.nodes.lazy.compactMap { role(name, in: $0) }.first
    }

    static func contains(action name: String, in node: Node) -> Bool {
        action(name, in: node) != nil
    }
}
