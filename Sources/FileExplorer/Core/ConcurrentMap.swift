import Foundation

/// `body(0)` … `body(count - 1)`, run at the same time across the cores, results in order.
/// Blocks until all are done: call it off the main thread, with a `body` that is safe to run in parallel.
func concurrentMap<Result>(_ count: Int, _ body: (Int) -> Result) -> [Result] {
    guard count > 0 else { return [] }
    return [Result](unsafeUninitializedCapacity: count) { buffer, initializedCount in
        guard let slots = buffer.baseAddress else { return }
        // Each iteration writes only its own slot.
        DispatchQueue.concurrentPerform(iterations: count) { (slots + $0).initialize(to: body($0)) }
        initializedCount = count
    }
}
