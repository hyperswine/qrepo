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
    static let draft = "# Recovered by the linked editor\n\nUnsaved text.\n"

    static func main() throws {
        let args = CommandLine.arguments
        precondition(args.count == 4, "usage: editor-smoke QR WORKSPACE save|draft|recover")
        let qr = args[1]
        let root = args[2]
        let path = "notes.md"
        let workspace = Event(event: "workspace", root: root)
        let open = Event(event: "open", argument: path)
        let events: [Event]
        switch args[3] {
        case "save":
            events = [workspace, open, Event(event: "edit", path: path, revision: 1, text: saved),
                      Event(event: "save"), Event(event: "checkpoint")]
        case "draft":
            events = [workspace, open, Event(event: "edit", path: path, revision: 1, text: draft)]
        case "recover":
            events = [workspace, open, Event(event: "recoverDraft"), Event(event: "save")]
        default:
            fatalError("Unknown smoke phase: \(args[3])")
        }

        let result = RunResult()
        let transport = EmbeddedTransport(onFrame: { result.frames.append($0) },
                                          onError: { result.errors.append($0) })
        for event in events { try transport.send(event) }
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            result.status = transport.run(qr: qr)
            done.signal()
        }
        transport.finish()
        precondition(done.wait(timeout: .now() + 75) == .success, "FP-RISC worker did not shut down")
        let frames = result.frames
        precondition(result.errors.isEmpty && result.status == 0, "Editor worker failed: \(result.errors)")
        precondition(frames.count == events.count + 1, "Wrong number of rendered frames")
        precondition(frames[0].title == "QRepo Editor" && frames[2].path == path)
        let file = URL(fileURLWithPath: root).appendingPathComponent(path)
        let contents = try String(contentsOf: file, encoding: .utf8)

        switch args[3] {
        case "save":
            precondition(frames[3].dirty && frames[3].revision == 1)
            precondition(editor(frames[3].tree)?.value == saved)
            precondition(!frames[4].dirty && contents == saved)
        case "draft":
            precondition(frames[3].dirty && editor(frames[3].tree)?.value == draft)
            precondition(contents == saved, "An unsaved edit reached the working file")
        default:
            precondition(contains(action: "recoverDraft", in: frames[2].tree))
            precondition(frames[3].dirty && editor(frames[3].tree)?.value == draft)
            precondition(!frames[4].dirty && contents == draft)
        }
        print("Linked editor \(args[3]): PASS")
    }

    static func editor(_ node: Node) -> Node? {
        if node.tag == "textarea" { return node }
        return node.nodes.lazy.compactMap(editor).first
    }

    static func contains(action: String, in node: Node) -> Bool {
        node.action == action || node.nodes.contains { contains(action: action, in: $0) }
    }
}
