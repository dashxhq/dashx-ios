import Foundation
import XCTest
@testable import DashX

/// Polls `condition` while servicing the main run loop, so main-queue callbacks keep flowing.
/// The default timeout is generous because a met condition returns at once: it only bounds how
/// long a stalled CI runner may take. Pass a tight `timeout` when the deadline is the assertion.
func awaitUntil(
    timeout: TimeInterval = 20,
    what: String = "condition",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: () -> Bool
) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    // A runner paused across the deadline must not fail a condition that was met meanwhile.
    if condition() { return }
    XCTFail("Timed out waiting for: \(what)", file: file, line: line)
}

/// Sleeps while still servicing the main run loop.
func settle(_ seconds: TimeInterval) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
}

/// `UserDefaults` posts `didChangeNotification` synchronously on the writing thread, so an observer
/// that reads `client` must not find one of its locks held. `calls` runs off the main thread, so a
/// deadlock fails the wait rather than hanging the main thread. With `observerTracks` the observer also
/// tracks an event, whose own write must not notify it without end. Pass it only where
/// `_liveEventSender` captures events: a sent event that fails is queued, and the queue's write
/// notifies the observer again.
func assertUserDefaultsObserverCanReadClient(
    _ client: DashXClient,
    observerTracks: Bool = false,
    file: StaticString = #filePath,
    line: UInt = #line,
    during calls: @escaping (DashXClient) -> Void
) {
    let observed = Atomic(0)
    let observer = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification,
        object: nil,
        queue: nil
    ) { _ in
        _ = client.connectionState
        _ = client.hasIdentityToken
        _ = client.isAdTrackingRequested
        if observerTracks {
            client.track("Defaults Changed")
        }
        _ = observed.increment()
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    let finished = Atomic(false)
    DispatchQueue.global().async {
        calls(client)
        finished.value = true
    }
    awaitUntil(what: "the calls return while an observer reads the client", file: file, line: line) { finished.value }
    XCTAssertGreaterThan(observed.value, 0, "the calls wrote UserDefaults", file: file, line: line)
}

/// Thread-safe box for values written from SDK queues and read by the test.
final class Atomic<Value> {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        storage = value
    }

    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); defer { lock.unlock() }; storage = newValue }
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(&storage)
    }
}

extension Atomic where Value: RangeReplaceableCollection {
    func append(_ element: Value.Element) {
        mutate { $0.append(element) }
    }
}

extension Atomic where Value == Int {
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        storage += 1
        return storage
    }
}

/// An `async` latch: `wait()` suspends until `open()`.
final class Gate {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    func open() {
        lock.lock()
        opened = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        pending.forEach { $0.resume() }
    }
}

func chatMessage(_ id: String, seq: Int, externalUid: String? = nil, conversationId: String = "c1") -> DashXChatMessage {
    DashXChatMessage(
        id: id,
        conversationId: conversationId,
        externalUid: externalUid,
        senderId: nil,
        aiRole: "assistant",
        turnSeq: seq,
        renderedContent: [:],
        createdAt: "2026-08-25 10:00:00",
        sentAt: nil
    )
}

func chatFrame(_ id: String, seq: Int) -> DashXRealtimeMessage {
    .inAppChatMessage(DashXRealtimeChatMessage(id: id, externalUid: "e-\(id)", conversationId: "c1", turnSeq: seq))
}

func graphQLFailure(_ message: String, code: String?) -> DashXClientError {
    .graphQLErrors(DashXGraphQLErrors(messages: [message], code: code))
}
