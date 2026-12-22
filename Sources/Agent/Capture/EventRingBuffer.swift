import Synchronization

/// Pre-allocated single-producer / single-consumer ring buffer.
/// Producer: event tap thread (no allocation, no locks, no I/O).
/// Consumer: aggregator queue.
final class EventRingBuffer: @unchecked Sendable {
    let capacity: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<RawInputEvent>
    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)
    private let droppedCount = Atomic<Int>(0)

    /// 2^17 events * 32 bytes = 4 MB, enough for well over a minute of fast pointer movement.
    init(exponent: Int = 17) {
        capacity = 1 << exponent
        mask = capacity - 1
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: .zero, count: capacity)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    @inline(__always)
    func push(_ event: RawInputEvent) {
        let write = writeIndex.load(ordering: .relaxed)
        let read = readIndex.load(ordering: .acquiring)
        guard write &- read < capacity else {
            droppedCount.add(1, ordering: .relaxed)
            return
        }
        storage[write & mask] = event
        writeIndex.store(write &+ 1, ordering: .releasing)
    }

    @discardableResult
    func drain(_ body: (RawInputEvent) -> Void) -> Int {
        let read = readIndex.load(ordering: .relaxed)
        let write = writeIndex.load(ordering: .acquiring)
        var index = read
        while index != write {
            body(storage[index & mask])
            index &+= 1
        }
        readIndex.store(write, ordering: .releasing)
        return write &- read
    }

    func discardAll() {
        readIndex.store(writeIndex.load(ordering: .acquiring), ordering: .releasing)
    }

    func takeDropped() -> Int {
        droppedCount.exchange(0, ordering: .relaxed)
    }
}
