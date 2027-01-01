import Foundation

/// Generic bounded undo/redo stack for value snapshots.
public struct UndoHistory<Snapshot: Equatable>: Equatable {
    public let maxDepth: Int
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    public init(maxDepth: Int = 50) {
        self.maxDepth = max(1, maxDepth)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var redoCount: Int { redoStack.count }

    public mutating func push(_ snapshot: Snapshot) {
        if undoStack.count >= maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth + 1)
        }
        undoStack.append(snapshot)
        redoStack.removeAll()
    }

    public mutating func undo(current: Snapshot) -> Snapshot? {
        guard let previous = undoStack.popLast() else { return nil }
        if redoStack.count >= maxDepth {
            redoStack.removeFirst(redoStack.count - maxDepth + 1)
        }
        redoStack.append(current)
        return previous
    }

    public mutating func redo(current: Snapshot) -> Snapshot? {
        guard let next = redoStack.popLast() else { return nil }
        if undoStack.count >= maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth + 1)
        }
        undoStack.append(current)
        return next
    }

    public mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}

extension UndoHistory: Sendable where Snapshot: Sendable {}
