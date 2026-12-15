import XCTest
@testable import ChessCore

/// `PGNParser.load(_:options:)`, the single-pass loader (Fianchetto-c0bfw).
final class PGNLoadTests: XCTestCase {

    private func counted(_ body: () -> Void) -> PGNReplayCounter {
        let counter = PGNReplayCounter()
        PGNReplayCounter.$current.withValue(counter) { body() }
        return counter
    }

    private let everything = PGNLoadOptions(mainLinePliesLimit: Int.max)

    /// Gates the cost of every stored-game open: the tree, its loss report and
    /// the main-line snapshot come from one walk of the tokens, nested
    /// variations included (they used to cost two extra placement replays, and
    /// the report one more). A change that reads any product in a separate
    /// replay shows up here as a second walk, long before it shows up as a
    /// slower library.
    func testOneLoadWalksTheTokensOnce() throws {
        let inputs = [
            "1. e4 {[%clk 0:03:00]} e5 2. Nf3 Nc6 3. Bb5 a6 *",
            "1. e4 e5 2. Nf3 (2. Bc4 (2... Bc5 3. c3) (2... d6) 2... Nf6 3. d3) Nc6",
            "1. e4 e5 2. Nf3 (2. Bc4 (2... Nf6 3. d3) 2... Nc6 3. Nf3) Nc6",
            "1. e4 e5 2. Nf3 Nc6 3. Bb5 a6 4. Ba4 Nf6 5. O-O Zz9 6. Re1 *",
        ]
        for text in inputs {
            for flat in [false, true] {
                var game = try XCTUnwrap(PGNParser.parse(text).first)
                if flat { game.moveTokens = [] }
                var result: PGNLoadResult?
                let counter = counted { result = PGNParser.load(game, options: everything) }
                XCTAssertNotNil(result?.tree, text)
                XCTAssertNotNil(result?.report, text)
                XCTAssertNotNil(result?.mainLine, text)
                XCTAssertEqual(counter.count(.load), 1, "flat=\(flat): \(text)")
                XCTAssertEqual(counter.total, 1, "flat=\(flat): \(text)")
            }
        }
    }

    /// The remaining extra walks, each counted: the 0.17.1 diagnostics reading
    /// of a parenthesized promotion, and the pass over imputation's repair.
    func testExtraWalksAreLimitedToCompatibilityAndImputation() throws {
        let promotion = try XCTUnwrap(PGNParser.parse("[FEN \"7k/P7/8/8/8/8/1p6/4K3 w - - 0 23\"]\n23. a8(Q) {promoted} Kh7 (23... Kg7) *").first)
        let compatible = counted { _ = PGNParser.load(promotion, options: everything) }
        XCTAssertEqual([compatible.count(.load), compatible.count(.legacySnapshot), compatible.total], [1, 1, 2])

        let damaged = try XCTUnwrap(PGNParser.parse("1. d4 Zz8 2. Nf3 e4 *").first)
        var result: PGNLoadResult?
        let imputed = counted { result = PGNParser.load(damaged, options: PGNLoadOptions(imputesUnreadableMainLineMoves: true)) }
        XCTAssertEqual(result?.report?.imputedMoves.map(\.notation), ["e5"])
        XCTAssertEqual([imputed.count(.load), imputed.count(.imputation), imputed.total], [2, 1, 3])

        let clean = try XCTUnwrap(PGNParser.parse("1. e4 e5 2. Nf3 *").first)
        let nothingToImpute = counted { _ = PGNParser.load(clean, options: PGNLoadOptions(imputesUnreadableMainLineMoves: true)) }
        XCTAssertEqual(nothingToImpute.total, 1)
    }

    /// Gates that reading every product in one walk changes none of them: the
    /// golden corpus pins each product read alone (the deprecated entry points
    /// ask for one at a time), and a load asking for all of them must answer
    /// the same, including the imputed and strict trees. The readings share
    /// legal-move generation and stop at different points, so a leak between
    /// them would change which stored rows a migrated caller rewrites. The tree
    /// snapshot projection must equal capturing the live game.
    func testOneLoadForEveryProductMatchesEachProductReadAlone() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "PGNLoadGolden", withExtension: "json", subdirectory: "Fixtures"))
        let cases = try JSONDecoder().decode([PGNLoadGoldenTests.Case].self, from: Data(contentsOf: url))
        func dump(_ result: PGNLoadResult, _ tags: PGNGame.OrderedTags) -> String {
            guard let tree = result.tree else { return "error \(String(describing: result.treeError))" }
            guard let report = result.report else { return PGNLoadGoldenTests.gameDump(tree.makeGame(), tags: tags) }
            return PGNLoadGoldenTests.reportDump(PGNLenientLoadReport(tree: tree, report: report), tags: tags, lenient: nil)
        }
        var compared = 0
        for text in cases.map(\.input) {
            for (index, parsed) in PGNParser.parse(text).prefix(3).enumerated() {
                for flat in [false, true] {
                    var game = parsed
                    if flat {
                        if game.moveTokens.isEmpty { continue }
                        game.moveTokens = []
                    }
                    let context = "game \(index) flat=\(flat): \(text.debugDescription)"
                    for (alone, limit) in [(PGNLoadOptions(), Int.max), (PGNLoadOptions(imputesUnreadableMainLineMoves: true), 3),
                                           (PGNLoadOptions(maximumTreeNodes: 3, rejectsUnparseableMainLine: true), 1),
                                           (PGNLoadOptions(reportsLoss: false), 0)] {
                        var all = alone
                        all.mainLinePliesLimit = limit
                        let together = PGNParser.load(game, options: all)
                        XCTAssertEqual(dump(together, game.tags), dump(PGNParser.load(game, options: alone), game.tags), context)
                        let snapshot = PGNParser.load(game, options: PGNLoadOptions(buildsTree: false, mainLinePliesLimit: limit)).mainLine
                        XCTAssertEqual(together.mainLine.map { PGNLoadGoldenTests.snapshotDump($0) },
                                       snapshot.map { PGNLoadGoldenTests.snapshotDump($0) }, context)
                        if let tree = together.tree, let live = try? GameTreeSnapshot(capturing: tree.makeGame()) {
                            XCTAssertEqual(try tree.gameTreeSnapshot(), live, context)
                        }
                    }
                    compared += 1
                }
            }
        }
        XCTAssertGreaterThan(compared, 1_000)
    }

    /// Gates the load contract under imputation: a requested tree is either
    /// present or explained by `treeError`. Imputation used to answer neither
    /// for an invalid FEN, a node budget the first pass already exceeded, or
    /// a repaired pass that failed, so a caller opening a stored game saw no
    /// game and no reason. When repair fails, the first pass's outcome stands.
    func testImputationNeverLosesTheTreeAndItsError() throws {
        let damaged = "1. d4 Zz8 2. Nf3 e4 *"
        let cases: [(name: String, text: String, options: PGNLoadOptions, error: PGNDiagnostic?, nodes: Int?, dropped: [String]?)] = [
            ("invalid FEN", "[FEN \"not a fen\"]\n" + damaged, PGNLoadOptions(imputesUnreadableMainLineMoves: true),
             .invalidFEN("not a fen"), nil, nil),
            ("node limit in the first pass", "1. Nf3 Nf6 2. Ng1 Ng8 3. d4 Zz8 4. Nf3 e4 *",
             PGNLoadOptions(maximumTreeNodes: 3, imputesUnreadableMainLineMoves: true),
             .moveTreeNodeLimitExceeded(maximumNodes: 3), nil, nil),
            ("repaired pass exceeds the node limit", damaged,
             PGNLoadOptions(maximumTreeNodes: 2, imputesUnreadableMainLineMoves: true), nil, 1, ["Zz8", "Nf3", "e4"]),
            ("rejecting, repaired", damaged,
             PGNLoadOptions(rejectsUnparseableMainLine: true, imputesUnreadableMainLineMoves: true), nil, 4, []),
            ("rejecting, unrepairable", "1. d4 Zz8 2. Nf3 *",
             PGNLoadOptions(rejectsUnparseableMainLine: true, imputesUnreadableMainLineMoves: true),
             .unparseableMainlineMove(san: "Zz8", plyIndex: 1), nil, nil),
        ]
        for item in cases {
            let game = try XCTUnwrap(PGNParser.parse(item.text).first, item.name)
            let result = PGNParser.load(game, options: item.options)
            XCTAssertTrue((result.tree == nil) != (result.treeError == nil), item.name)
            XCTAssertEqual(result.treeError, item.error, item.name)
            XCTAssertEqual(result.tree?.nodes.count, item.nodes, item.name)
            XCTAssertEqual(result.report?.droppedMoveTokens, item.dropped, item.name)
        }
    }
}
