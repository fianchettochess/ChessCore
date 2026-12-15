import XCTest
@testable import ChessCore

/// Covers `Game.reconcile(toPlacementOf:)` — history-preserving correction of the
/// game to a target board state. Contract: a reachable target EXTENDS the existing
/// move tree (history preserved); an unreachable target leaves the game untouched.
final class GameReconcileTests: XCTestCase {

    private func gameAfter(_ ucis: [String]) -> Game {
        let game = Game()
        for uci in ucis {
            let move = UCIParser.uciToMove(uci, in: MoveGenerator.legalMoves(for: game.position))!
            game.apply(move)
        }
        return game
    }

    private func position(_ base: Position, plus uci: String) -> Position {
        var p = base
        let move = UCIParser.uciToMove(uci, in: MoveGenerator.legalMoves(for: p))!
        MoveGenerator.applyMoveUnchecked(&p, move)
        return p
    }

    private func placement(_ p: Position) -> Substring { p.fen.split(separator: " ").first ?? "" }

    /// One missed move (the common drift): history is preserved and EXTENDED by the
    /// inferred move, and the position now matches the board.
    func testOneMoveDriftPreservesAndExtendsHistory() {
        let game = gameAfter(["e2e4", "e7e5", "g1f3", "b8c6"])
        XCTAssertEqual(game.moveHistory.count, 4)

        let board = position(game.position, plus: "f1b5")   // white played Bb5; app missed it
        XCTAssertTrue(game.reconcile(toPlacementOf: board))

        XCTAssertEqual(game.moveHistory.count, 5, "the missed move should be appended, not reset")
        XCTAssertEqual(placement(game.position), placement(board))
        XCTAssertFalse(game.rootChildren.isEmpty)
    }

    /// A two-move gap still reconciles and keeps every prior move.
    func testTwoMoveDriftKeepsHistory() {
        let game = gameAfter(["e2e4", "e7e5", "g1f3", "b8c6"])
        var board = position(game.position, plus: "f1b5")
        board = position(board, plus: "a7a6")              // Bb5 a6 happened on the board
        XCTAssertTrue(game.reconcile(toPlacementOf: board, maxPly: 4))
        XCTAssertEqual(game.moveHistory.count, 6)
        XCTAssertEqual(placement(game.position), placement(board))
    }

    /// Already in sync: no-op success, no spurious moves.
    func testAlreadyInSyncIsNoOp() {
        let game = gameAfter(["e2e4", "e7e5"])
        XCTAssertTrue(game.reconcile(toPlacementOf: game.position))
        XCTAssertEqual(game.moveHistory.count, 2)
    }

    /// Unreachable target: returns false and does NOT mutate (caller may hard-reset).
    func testUnreachableReturnsFalseWithoutMutation() {
        let game = gameAfter(["e2e4", "e7e5", "g1f3"])
        let before = game.moveHistory.count
        let unrelated = Position(fen: "8/8/8/3k4/8/3K4/8/8 w - - 0 1")!
        XCTAssertFalse(game.reconcile(toPlacementOf: unrelated, maxPly: 3))
        XCTAssertEqual(game.moveHistory.count, before, "no moves should be applied when unreachable")
    }

    // MARK: - Pruned search ≡ exhaustive FEN-keyed BFS

    /// The original unpruned search, kept as the oracle. GATES: the pruning bound
    /// and compact keys in `PlacementSearch` must never change which path
    /// `reconcilePath` returns; a wrong bound would silently return nil or a
    /// longer path for a real correction, and the e-board resync would hard-reset.
    private func exhaustivePath(from start: Position, to target: Position, maxPly: Int) -> [Move]? {
        func key(_ p: Position) -> String {
            let parts = p.fen.split(separator: " ")
            return parts[0] + " " + parts[1]
        }
        let targetKey = key(target)
        if key(start) == targetKey { return [] }
        var frontier: [(Position, [Move])] = [(start, [])]
        var seen: Set<String> = [key(start)]
        for _ in 0..<max(0, maxPly) {
            var next: [(Position, [Move])] = []
            for (pos, path) in frontier {
                for move in MoveGenerator.legalMoves(for: pos) {
                    var advanced = pos
                    MoveGenerator.applyMoveUnchecked(&advanced, move)
                    let k = key(advanced)
                    if k == targetKey { return path + [move] }
                    if seen.insert(k).inserted { next.append((advanced, path + [move])) }
                }
            }
            frontier = next
            if frontier.isEmpty { break }
        }
        return nil
    }

    func testPrunedSearchMatchesExhaustiveBFS() {
        // Lines exercising castling, en passant and captures.
        let lines: [[String]] = [
            ["e2e4", "e7e5", "g1f3", "b8c6", "f1c4", "g8f6", "e1g1", "f6e4"],
            ["e2e4", "d7d5", "e4e5", "f7f5", "e5f6", "g8f6", "d2d4"],
            ["a2a4", "b7b5", "a4b5", "a7a6", "b5a6", "c8a6", "b1c3", "a6e2"],
        ]
        for line in lines {
            var positions = [Position.initial()]
            var p = Position.initial()
            for uci in line {
                p = position(p, plus: uci)
                positions.append(p)
            }
            for i in positions.indices {
                for j in positions.indices where abs(i - j) <= 3 {
                    // The oracle is the slow search (FEN-keyed, unpruned), so the
                    // sweep stops at depth 2; the 4-ply case is pinned below.
                    for maxPly in [0, 2] {
                        XCTAssertEqual(
                            Game.reconcilePath(from: positions[i], toPlacementOf: positions[j], maxPly: maxPly),
                            exhaustivePath(from: positions[i], to: positions[j], maxPly: maxPly),
                            "line \(line) i=\(i) j=\(j) maxPly=\(maxPly)")
                    }
                }
            }
        }
        let unrelated = Position(fen: "8/8/8/3k4/8/3K4/8/8 w - - 0 1")!
        XCTAssertNil(Game.reconcilePath(from: Position.initial(), toPlacementOf: unrelated, maxPly: 4))
        // The default depth, a real 4-ply gap, against a literal path (the
        // oracle is too slow here).
        let start = Position.initial()
        let four = ["e2e4", "e7e5", "g1f3", "b8c6"].reduce(start) { position($0, plus: $1) }
        let path = Game.reconcilePath(from: start, toPlacementOf: four, maxPly: 4)
        // Equal-length transpositions exist; the first in move-generation order wins.
        XCTAssertEqual(path?.map { $0.uci }, ["g1f3", "e7e5", "e2e4", "b8c6"])
    }

    /// GATES: the distance prune. Without it the 4-ply search expands about 1,400
    /// positions; with it, about 100. A deleted or loosened
    /// guard blows the bound and the e-board resync becomes slow on a phone.
    func testPruningBoundsExpandedPositions() {
        let start = Position.initial()
        let four = ["e2e4", "e7e5", "g1f3", "b8c6"].reduce(start) { position($0, plus: $1) }
        var search = PlacementSearch(start: start, toPlacementOf: four, maxPly: 4)
        XCTAssertNotNil(search.deepen(to: 4))
        XCTAssertLessThanOrEqual(search.expandedPositions, 200)
    }

    /// GATES: `deepen(to:)` honours its doc: one call with the final level
    /// reaches it, rather than advancing a single ply per call.
    func testSingleDeepenCallReachesRequestedLevel() {
        let start = Position.initial()
        let two = ["e2e4", "e7e5"].reduce(start) { position($0, plus: $1) }
        var search = PlacementSearch(start: start, toPlacementOf: two, maxPly: 4)
        XCTAssertEqual(search.deepen(to: 4)?.count, 2)
    }
}
