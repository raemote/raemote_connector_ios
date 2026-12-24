import Foundation
import Testing
@testable import Raemote_Connector

struct TmuxCommandQueueTests {
    @Test func pairsResponsesWithTheOldestPendingCommand() {
        var queue = TmuxCommandQueue(limit: 4)
        var seen: [String] = []
        let firstAccepted = queue.enqueue { lines, isError in
            seen.append("first:\(lines.joined(separator: ",")):\(isError)")
        }
        let secondAccepted = queue.enqueue { lines, isError in
            seen.append("second:\(lines.joined(separator: ",")):\(isError)")
        }
        #expect(firstAccepted)
        #expect(secondAccepted)

        let first = queue.complete(lines: ["one"], isError: false)
        #expect(first.matched)
        first.handler?(["one"], false)
        let second = queue.complete(lines: ["can't find pane"], isError: true)
        #expect(second.matched)
        second.handler?(["can't find pane"], true)
        #expect(seen == ["first:one:false", "second:can't find pane:true"])
        #expect(queue.isEmpty)
    }

    @Test func startupResponseDoesNotConsumeACommand() {
        var queue = TmuxCommandQueue()
        // The startup block arrives before bootstrap sends any command.
        let unmatched = queue.complete(lines: ["startup"], isError: false)
        #expect(!unmatched.matched)
        #expect(unmatched.handler == nil)
        let accepted = queue.enqueue { _, _ in }
        #expect(accepted)
        #expect(queue.count == 1)
    }

    @Test func overflowRejectsNewEntriesAndPreservesExistingOnes() {
        var queue = TmuxCommandQueue(limit: 2)
        let firstAccepted = queue.enqueue { _, _ in }
        let secondAccepted = queue.enqueue { _, _ in }
        let thirdAccepted = queue.enqueue { _, _ in }
        #expect(firstAccepted)
        #expect(secondAccepted)
        #expect(!thirdAccepted)
        #expect(queue.count == 2)
        #expect(queue.drain().count == 2)
        #expect(queue.isEmpty)
    }

    @Test func timeoutIsMeasuredFromTheOldestPendingCommand() {
        var queue = TmuxCommandQueue(timeout: 30)
        let start = Date(timeIntervalSince1970: 1000)
        #expect(!queue.isTimedOut(at: start))
        let firstAccepted = queue.enqueue(handler: nil, at: start)
        let secondAccepted = queue.enqueue(handler: nil, at: start.addingTimeInterval(20))
        #expect(firstAccepted)
        #expect(secondAccepted)
        #expect(!queue.isTimedOut(at: start.addingTimeInterval(29)))
        #expect(queue.isTimedOut(at: start.addingTimeInterval(30)))
        _ = queue.complete(lines: [], isError: false)
        #expect(!queue.isTimedOut(at: start.addingTimeInterval(30)))
        #expect(queue.isTimedOut(at: start.addingTimeInterval(50)))
    }

    @Test func drainReturnsHandlersInOrderSoCallersCanFailThem() {
        var queue = TmuxCommandQueue(limit: 4)
        var seen: [String] = []
        let firstAccepted = queue.enqueue { _, _ in seen.append("first") }
        let secondAccepted = queue.enqueue { _, _ in seen.append("second") }
        #expect(firstAccepted)
        #expect(secondAccepted)
        let handlers = queue.drain()
        handlers.forEach { $0?([], true) }
        #expect(seen == ["first", "second"])
        #expect(queue.isEmpty)
        #expect(queue.drain().isEmpty)
    }
}
