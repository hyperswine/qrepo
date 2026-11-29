import SwiftUI

private struct CounterFrame: Decodable, Sendable {
    let window: String
    let title: String
    let tree: Node
}

private struct CounterEvent: Encodable {
    let event: String
    let argument: String
    let window: String
}

@MainActor
private final class CounterHost: ObservableObject {
    @Published var frames: [String: CounterFrame] = [:]
    @Published var error: String?
    @Published private(set) var restarting = false
    private var transport: EmbeddedTransport?
    let canRestart = counter_restartable() != 0

    func start() {
        guard transport == nil, error == nil else { return }
        let worker = EmbeddedTransport(onFrame: { [weak self] (frame: CounterFrame) in
            DispatchQueue.main.async { self?.frames[frame.window] = frame }
        }, onError: { [weak self] message in
            DispatchQueue.main.async { self?.error = message }
        })
        transport = worker
        Thread.detachNewThread { [weak self] in
            let status = worker.run(counter_run)
            DispatchQueue.main.async { self?.stopped(status) }
        }
    }

    func restart() {
        guard canRestart, !restarting, let transport else { return }
        restarting = true
        transport.finish()
    }

    private func stopped(_ status: Int32) {
        transport = nil
        defer { restarting = false }
        if status == 0 && restarting && error == nil {
            frames = [:]
            start()
        } else if error == nil {
            error = "The FP-RISC runtime stopped (status \(status))."
        }
    }

    func interactions(for window: String) -> NativeInteractions {
        NativeInteractions(activate: { [self] node in
            do { try transport?.send(CounterEvent(event: node.action, argument: node.argument, window: window)) }
            catch { self.error = error.localizedDescription }
        }, enabled: { [self] node in !restarting && error == nil && node.enabled })
    }
}

#if SMOKE
private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [CounterFrame] = []
    var errors: [String] = []
    var status: Int32?

    func append(_ frame: CounterFrame) {
        lock.lock()
        defer { lock.unlock() }
        frames.append(frame)
    }

    func nextFrame() -> CounterFrame {
        lock.lock()
        defer { lock.unlock() }
        return frames.removeFirst()
    }
}

@main
struct CounterSmoke {
    @MainActor static func main() {
        runSession()
        print("Linked FP-RISC Counter rendered two independent window models: PASS")
        if counter_restartable() != 0 {
            runSession()
            print("Linked FP-RISC Counter restarted with fresh window models in one process: PASS")
        } else {
            print("Linked FP-RISC Counter restart: SKIP (compiler pin predates restart support)")
        }
    }

    @MainActor static func runSession() {
        let result = Results()
        let framesReady = DispatchSemaphore(value: 0)
        // Reach the actual FP-RISC entry point via the same transport as the app.
        let started = DispatchSemaphore(value: 0)
        let engine = EmbeddedTransport(onFrame: { (frame: CounterFrame) in
            result.append(frame)
            started.signal()
        }, onError: { result.errors.append($0) })
        func takeFrame() -> CounterFrame {
            precondition(started.wait(timeout: .now() + 10) == .success)
            return result.nextFrame()
        }
        func actions(for window: String) -> NativeInteractions {
            NativeInteractions(activate: { node in
                try! engine.send(CounterEvent(event: node.action, argument: node.argument, window: window))
            }, enabled: { $0.enabled })
        }
        func count(_ n: Int, in frame: CounterFrame, window: String) {
            precondition(frame.window == window && frame.tree.nodes[1].text == "Count: \(n)")
        }
        Thread.detachNewThread {
            result.status = engine.run(counter_run)
            framesReady.signal()
        }
        let first = takeFrame()
        let second = takeFrame()
        count(0, in: first, window: "first")
        count(0, in: second, window: "second")
        for frame in [first, second] {
            let image = ImageRenderer(content: NativeNode(node: frame.tree, interactions: actions(for: frame.window)))
            image.proposedSize = ProposedViewSize(width: 320, height: 180)
            precondition(image.cgImage != nil)
            let buttons = frame.tree.nodes.last!.nodes
            precondition(buttons.map(\.key) == ["increment", "reset"])
            precondition(frame.tree.key == "counter" && frame.tree.spacing == 12)
            precondition(buttons[0].action == "add" && buttons[0].argument == "1" && !buttons[1].enabled)
        }
        actions(for: "first").activate(first.tree.nodes.last!.nodes[0])
        let updatedFirst = takeFrame()
        count(1, in: updatedFirst, window: "first")
        actions(for: "second").activate(second.tree.nodes.last!.nodes[0])
        count(1, in: takeFrame(), window: "second")
        actions(for: "second").activate(second.tree.nodes.last!.nodes[0])
        let updatedSecond = takeFrame()
        count(2, in: updatedSecond, window: "second")
        let reset = updatedFirst.tree.nodes.last!.nodes[1]
        precondition(reset.key == "reset" && reset.enabled)
        actions(for: "first").activate(reset)
        count(0, in: takeFrame(), window: "first")
        actions(for: "second").activate(second.tree.nodes.last!.nodes[0])
        count(3, in: takeFrame(), window: "second")
        engine.finish()
        precondition(framesReady.wait(timeout: .now() + 10) == .success)
        precondition(result.errors.isEmpty && result.status == 0)
    }
}
#else
@main
struct CounterApp: App {
    @StateObject private var host = CounterHost()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("FP-RISC Counter", id: "first") {
            VStack {
                counter("first")
                HStack {
                    Button("Open Second Counter") { openWindow(id: "second") }
                    if host.canRestart {
                        Button("Restart Runtime") { host.restart() }
                            .disabled(host.restarting || host.error != nil)
                    }
                }
                .padding(.bottom, 12)
            }
        }
        Window("FP-RISC Counter 2", id: "second") {
            counter("second")
        }
    }

    private func counter(_ window: String) -> some View {
        VStack {
            if let frame = host.frames[window] {
                NativeNode(node: frame.tree, interactions: host.interactions(for: window))
                    .navigationTitle(frame.title)
            }
            if let error = host.error { Text(error) }
        }
        .frame(minWidth: 320, minHeight: 180)
        .task { host.start() }
    }
}
#endif
