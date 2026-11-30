import Foundation

/// A completion write that has not yet reached the server.
public enum OutboxOperation: Codable, Equatable, Sendable {
    case complete(familyID: UUID, profileID: UUID, choreID: UUID,
                  dueOn: CalendarDay, completedBy: UUID)
    case uncomplete(profileID: UUID, choreID: UUID, dueOn: CalendarDay)

    /// The completion row targeted, as the database's unique key names it.
    struct Key: Hashable, Sendable {
        let profileID: UUID
        let choreID: UUID
        let dueOn: CalendarDay
    }

    var key: Key {
        switch self {
        case let .complete(_, profileID, choreID, dueOn, _):
            return Key(profileID: profileID, choreID: choreID, dueOn: dueOn)
        case let .uncomplete(profileID, choreID, dueOn):
            return Key(profileID: profileID, choreID: choreID, dueOn: dueOn)
        }
    }

    var isComplete: Bool {
        if case .complete = self { return true }
        return false
    }
}

/// A durable, ordered queue of completion writes. Replay is safe because the
/// server upserts, so the only cleverness is cancelling out opposing pairs.
public actor Outbox {

    private let fileURL: URL
    private let backend: ChoresBackend
    private var queue: [OutboxOperation]
    /// While true, the front of the queue is already on its way to the server.
    private var isFlushing = false

    public init(directory: URL, backend: ChoresBackend) {
        self.fileURL = directory.appendingPathComponent("outbox.json")
        self.backend = backend
        // A corrupt queue is treated as empty rather than crashing on launch.
        self.queue = (try? Data(contentsOf: fileURL))
            .flatMap { try? ChoresJSON.decoder.decode([OutboxOperation].self, from: $0) } ?? []
    }

    public var pendingCount: Int { queue.count }

    /// What has not reached the server yet, in sending order.
    public var pending: [OutboxOperation] { queue }

    public func enqueue(_ operation: OutboxOperation) {
        // An unsent opposite operation on the same row cancels out with this one.
        // The front of a running flush is already on the wire, so it does not count.
        let unsent = queue.indices.dropFirst(isFlushing ? 1 : 0)
        if let index = unsent.last(where: { queue[$0].key == operation.key }),
           queue[index].isComplete != operation.isComplete {
            queue.remove(at: index)
        } else {
            queue.append(operation)
        }
        persist()
    }

    /// Sends in order, stopping at the first failure. Returns how many were sent.
    ///
    /// Only one flush runs at a time: the send suspends, and a second flush
    /// draining the same queue would crash. A caller that finds one running can
    /// leave, since the running flush takes everything up to an empty queue.
    @discardableResult
    public func flush() async -> Int {
        guard !isFlushing else { return 0 }
        isFlushing = true
        defer { isFlushing = false }

        var sent = 0
        while let operation = queue.first {
            do {
                switch operation {
                case let .complete(familyID, profileID, choreID, dueOn, completedBy):
                    try await backend.complete(familyID: familyID, profileID: profileID,
                                               choreID: choreID, dueOn: dueOn,
                                               completedBy: completedBy)
                case let .uncomplete(profileID, choreID, dueOn):
                    try await backend.uncomplete(profileID: profileID, choreID: choreID,
                                                 dueOn: dueOn)
                }
                // Not `removeFirst`: the queue may have changed during the send.
                if let index = queue.firstIndex(of: operation) {
                    queue.remove(at: index)
                    persist()
                }
                sent += 1
            } catch {
                break
            }
        }
        return sent
    }

    /// When a session ends, so a write cannot land in the next family.
    public func clear() {
        queue = []
        persist()
    }

    /// After deleting a child, whose queued ticks the server would refuse forever.
    public func drop(profileID: UUID) {
        queue.removeAll { $0.key.profileID == profileID }
        persist()
    }

    private func persist() {
        guard let data = try? ChoresJSON.encoder.encode(queue) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
