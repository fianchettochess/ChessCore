import Foundation

/// One start position's breadth-first search for a target *placement* (piece
/// placement plus side to move), deepened on demand.
///
/// This is the engine behind ``Game/reconcilePath(from:toPlacementOf:maxPly:)``.
/// It is public so a caller comparing several start positions (for example the
/// ancestors of a line, to find the cheapest "retract then replay" correction)
/// can deepen each start one level per cost step and stop at the first hit,
/// instead of running every start to full depth.
///
/// Positions are keyed by a compact 65-byte placement key, not a FEN string,
/// and any position more than `4 * remainingPly` squares away from the target is
/// pruned: one legal move changes at most four squares (castling), so such a
/// position can never reach the target in time. Pruning never changes the
/// answer: the result is the shortest path, and among equal-length paths the
/// first one in move-generation order.
public struct PlacementSearch: Sendable {
    /// Placement and side to move: the identity the search compares.
    struct Key: Hashable, Sendable {
        var squares: [UInt8]

        init(_ position: Position) {
            var squares = [UInt8](repeating: 0, count: 65)
            for index in 0..<64 {
                if let piece = position[Square.fromIndex(index)] {
                    squares[index] = Self.code(piece)
                }
            }
            squares[64] = position.activeColor == .white ? 1 : 2
            self.squares = squares
        }

        private static func code(_ piece: Piece) -> UInt8 {
            let type: UInt8
            switch piece.type {
            case .pawn: type = 1
            case .knight: type = 2
            case .bishop: type = 3
            case .rook: type = 4
            case .queen: type = 5
            case .king: type = 6
            }
            return piece.color == .white ? type : type + 8
        }

        /// Squares holding something different from `other`'s.
        func squaresDiffering(from other: Key) -> Int {
            var count = 0
            for index in 0..<64 where squares[index] != other.squares[index] { count += 1 }
            return count
        }
    }

    /// The most squares one move changes: castling moves two pieces.
    private static let squaresPerMove = 4

    private let target: Key
    private let maxPly: Int
    private var frontier: [(position: Position, path: [Move])]
    private var seen: Set<Key>
    private var depth = 0
    private var found: [Move]?
    private var exhausted = false

    /// - Parameters:
    ///   - start: the position to search from.
    ///   - target: only its placement and side to move are compared.
    ///   - maxPly: the deepest path ever returned; negative is treated as 0.
    public init(start: Position, toPlacementOf target: Position, maxPly: Int) {
        self.target = Key(target)
        self.maxPly = max(0, maxPly)
        let key = Key(start)
        frontier = [(start, [])]
        seen = [key]
        if key == self.target { found = [] }
    }

    /// Positions expanded (had their legal moves generated) so far. Internal:
    /// tests use it to prove the pruning bound actually prunes.
    private(set) var expandedPositions = 0

    /// The shortest path of at most `level` moves, or `nil` if none exists
    /// within `min(level, maxPly)`. Deepens until the search depth reaches
    /// `min(level, maxPly)` (or a path is found), so one call with the final
    /// level is as good as asking for 0, 1, 2, ... in turn.
    public mutating func deepen(to level: Int) -> [Move]? {
        while found == nil, !exhausted, depth < level, depth < maxPly {
            step()
        }
        if let found { return found.count <= level ? found : nil }
        return nil
    }

    /// Expands the frontier by one ply.
    private mutating func step() {
        depth += 1
        var next: [(position: Position, path: [Move])] = []
        let remainingAfter = maxPly - depth
        for (position, path) in frontier {
            expandedPositions += 1
            for move in MoveGenerator.legalMoves(for: position) {
                var advanced = position
                MoveGenerator.applyMoveUnchecked(&advanced, move)
                let key = Key(advanced)
                if key == target {
                    found = path + [move]
                    return
                }
                guard remainingAfter > 0,
                      key.squaresDiffering(from: target) <= Self.squaresPerMove * remainingAfter,
                      seen.insert(key).inserted else { continue }
                next.append((advanced, path + [move]))
            }
        }
        frontier = next
        if frontier.isEmpty { exhausted = true }
    }
}
