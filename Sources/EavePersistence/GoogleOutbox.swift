import Foundation
import EaveDomain

public actor GoogleOutbox {
    public enum Failure: Error { case alreadyQueued, changed, unauthorized }
    private let url: URL?

    public init(url: URL? = nil) { self.url = url }

    public func entries() throws -> [GoogleMutation] {
        try store().updateGoogleOutbox { _ in }
    }

    public func append(_ mutation: GoogleMutation, authorizedBy selection: GoogleWriteSelection) throws -> [GoogleMutation] {
        guard selection.allows(mutation) else { throw Failure.unauthorized }
        return try store().updateGoogleOutbox { queue in
            if let baseline = mutation.baseline,
               queue.contains(where: {
                   $0.selection == selection && $0.source == mutation.source
                       && $0.collectionID == mutation.collectionID && $0.baseline?.id == baseline.id
               }) { throw Failure.alreadyQueued }
            queue.append(mutation)
        }
    }

    public func blockUnauthorized(under selection: GoogleWriteSelection) throws -> [GoogleMutation] {
        try blockUnauthorized(under: [selection])
    }

    public func blockUnauthorized(under selections: [GoogleWriteSelection]) throws -> [GoogleMutation] {
        try store().updateGoogleOutbox { queue in
            for index in queue.indices where !selections.contains(where: { $0.allows(queue[index]) }) {
                if queue[index].submitted && queue[index].isTaskCreate {
                    queue[index].state = .uncertain
                } else {
                    queue[index].state = .failed("Blocked by the current collection authorization.")
                }
            }
        }
    }

    public func replace(_ previous: GoogleMutation, with next: GoogleMutation?) throws -> [GoogleMutation] {
        try store().updateGoogleOutbox { queue in
            guard let index = queue.firstIndex(where: { $0.id == previous.id }), queue[index] == previous else {
                throw Failure.changed
            }
            if let next {
                guard next.id == previous.id, next.subject == previous.subject, next.source == previous.source,
                      next.collectionID == previous.collectionID, next.selection == previous.selection else {
                    throw Failure.unauthorized
                }
                queue[index] = next
            } else {
                queue.remove(at: index)
            }
        }
    }

    private func store() throws -> LocalProductivityStore {
        try LocalProductivityStore(url: url ?? LocalProductivityStore.defaultURL())
    }
}
