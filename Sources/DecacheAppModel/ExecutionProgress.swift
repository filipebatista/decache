import Foundation
import DecacheCore

/// Live progress of a cleanup run.
public struct ExecutionProgress: Equatable, Sendable {
    /// The item being processed right now.
    public var currentItem: CleanupItem?
    /// Zero-based index of `currentItem`.
    public var index: Int = 0
    public var total: Int
    public var completed: Int = 0
    /// Bytes of items processed successfully so far.
    public var bytesDone: Int64 = 0
    public var totalBytes: Int64
    /// Cancel was requested; the run stops before the next item.
    public var isCancelling = false

    public init(total: Int, totalBytes: Int64) {
        self.total = total
        self.totalBytes = totalBytes
    }

    public var fraction: Double { total == 0 ? 0 : min(1, Double(completed) / Double(total)) }

    /// "Item 3 of 12"
    public var positionText: String { "Item \(min(index + 1, max(total, 1))) of \(total)" }

    public mutating func apply(_ event: ExecutionEvent) {
        switch event {
        case .started(let item, let index, let total):
            currentItem = item
            self.index = index
            self.total = total
        case .finished(let result):
            completed += 1
            if result.outcome.isSuccess { bytesDone += result.item.bytes }
        }
    }
}
