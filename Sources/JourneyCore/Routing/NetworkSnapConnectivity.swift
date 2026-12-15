import Foundation

/// Weak components are a candidate-selection hint, never permission to bridge a gap.
struct NetworkSnapConnectivity {
    private var parents: [Int64: Int64] = [:]
    private var ranks: [Int64: Int] = [:]

    mutating func join(_ a: Int64, _ b: Int64) {
        let first = root(a), second = root(b)
        guard first != second else { return }
        let firstRank = ranks[first, default: 0], secondRank = ranks[second, default: 0]
        if firstRank < secondRank { parents[first] = second }
        else {
            parents[second] = first
            if firstRank == secondRank { ranks[first] = firstRank + 1 }
        }
    }

    mutating func roots() throws -> [Int64: Int64] {
        for (index, node) in Array(parents.keys).enumerated() {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            parents[node] = root(node)
        }
        return parents
    }

    private mutating func root(_ node: Int64) -> Int64 {
        guard let parent = parents[node] else { parents[node] = node; return node }
        guard parent != node else { return node }
        let representative = root(parent)
        parents[node] = representative
        return representative
    }
}
