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

    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 6 && args[3] == "remote" {
            try remoteWorkspace(qr: args[1], origin: args[2], firstRevision: args[4], mode: args[5])
            return
        }
        precondition(args.count == 4, "usage: editor-smoke QR WORKSPACE save|draft|recover|sync-*")
        let qr = args[1]
        let root = args[2]
        let path = "notes.md"
        let workspace = Event(event: "workspace", root: root)
        let open = Event(event: "open", argument: path)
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
        case "save":
            events = [workspace, open, Event(event: "edit", path: path, revision: 1, text: saved),
                      Event(event: "save"), Event(event: "checkpoint")]
        case "draft":
            events = [workspace, open, Event(event: "edit", path: path, revision: 1, text: draft)]
        case "recover":
            events = [workspace, open, Event(event: "recoverDraft"), Event(event: "save")]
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
        case "save":
            let files = role("selection-list", in: frames[1].tree)
            let clicked = files?.selectableItem("key:notes.md", enabled: { $0.enabled })
            precondition(clicked?.action == "open" && clicked?.argument == path)
            let selectedFiles = role("selection-list", in: frames[2].tree)
            precondition(selectedFiles?.selectedItemID == "key:notes.md")
            precondition(selectedFiles?.selectableItem("key:notes.md", enabled: { $0.enabled }) == nil)
            precondition(files?.selectableItem("key:notes.md", enabled: { _ in false }) == nil)
            precondition(frames[2].tree.toolbarActions.map { $0.node.action } == ["save", "sync", "checkpoint"])
            precondition(frames[2].tree.toolbarActions.map { $0.node.enabled } == [false, true, true])
            precondition(frames[3].tree.toolbarActions.map { $0.node.enabled } == [true, false, false])
            precondition(frames[4].tree.toolbarActions.map { $0.node.enabled } == [false, true, true])
            precondition(frames[3].dirty && frames[3].revision == 1)
            precondition(editor(frames[3].tree)?.value == saved)
            precondition(!frames[4].dirty && contents == saved)
        case "draft":
            precondition(frames[3].dirty && editor(frames[3].tree)?.value == draft)
            precondition(contents == saved, "An unsaved edit reached the working file")
        case "recover":
            precondition(contains(action: "recoverDraft", in: frames[2].tree))
            precondition(frames[3].dirty && editor(frames[3].tree)?.value == draft)
            precondition(!frames[4].dirty && contents == draft)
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
        precondition(hasText("Page fixture 29", in: frames[4].tree))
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
