import Foundation

struct Frame: Decodable, Sendable {
    let workspace: WorkspaceStatus?
    let changes, peerChanges: FileChanges?
    let token: String
    let title: String
    let root: String
    let remote: String?
    let path: String
    let revision: Int
    let dirty: Bool
    let autoSync: Bool
    let autoSyncReady: Bool
    let effect: String
    let right: Bool
    let peer: Node?
    let peerPath: String
    let peerRevision: Int
    let peerDirty: Bool
    let tree: Node
}

struct Event: Encodable {
    let event: String
    var pane: String? = nil
    var root: String? = nil
    var path: String? = nil
    var revision: Int? = nil
    var text: String? = nil
    var reason: String? = nil
    var argument: String? = nil
}

extension EmbeddedTransport {
    func run(qr: String) -> Int32 {
        run { context, read, publish in
            qr.withCString { qrepo_editor_run($0, context, read, publish) }
        }
    }
}

struct WorkspaceStatus: Decodable, Sendable {
    let head: String
    let conflicts: Bool
    let changes: [WorkspaceChange]
    let skipped: [String]
}

struct WorkspaceChange: Decodable, Sendable, Identifiable {
    let path, change: String
    let added, removed: Int
    let text: Bool
    var id: String { "saved:" + path }
}
