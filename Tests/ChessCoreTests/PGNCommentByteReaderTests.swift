import XCTest
@testable import ChessCore

/// Gates: the byte reader of move comments (`plainEngineComment`,
/// `plainCommentLosesText`) answers exactly as the `String` reader it stands in
/// for, on the shapes `PGNLoadGolden.json` does not carry: carriage returns,
/// promotion best moves, clocks whose hours overflow `Int`, and malformed or
/// repeated commands. A drift changes a node's clock, evaluation or prose, or a
/// `canReplaceStoredText` verdict, and the user's stored PGN is rewritten with
/// text lost. Proved equal to the previous reader on 400,000 generated comments
/// (Fianchetto-c0bfw.2); this table keeps the two from drifting apart.
final class PGNCommentByteReaderTests: XCTestCase {
    func testByteReaderAgreesWithStringReader() throws {
        let pgn = "1. e4 {[%eval 0.17] [%clk 0:03:00]} e5 {+0.34; best Nf3} 2. Nf3 {[%eval #-3]} Nc6 {best e7e8q} *"
        let tree = try XCTUnwrap(PGNParser.load(PGNParser.parse(pgn)[0]).tree)
        let comments = [
            "[%clk 0:03:00]\r\n[%eval 0.17]",
            "+0.34;\r\nbest\r\nNf3; solid\r",
            "best\rexd8=Q+; best exd8Q",
            "best e8=; best a1b2b",
            "best exd8=Q+",
            "[%clk 9223372036854775808:00:00]",
            "[%clk 2777:46:40] [%eval #+3]",
            "[%clk 0:00:07.25] [%eval -M2]",
            "[%clk 0:01:00] [%clk 0:02:00]",
            "[%eval 0.1] [%eval 0.1]",
            "[%eval 1.5]; -0.30",
            "[%eval 0.20 ] [%clk 0:1:00] [%emt 0:00:03]",
            "[%clk 0:00:01.]] M; -M; +M",
            "[%Eval 0.3] [%CLK 0:01:00] 0-1",
        ]
        for text in comments {
            let bytes = try XCTUnwrap(PGNParser.plainCommentBytes(text), text.debugDescription)
            let plain = PGNParser.plainEngineComment(bytes)
            let string = PGNParser.textEngineComment(text)
            XCTAssertEqual(plain.eval, string.eval, text.debugDescription)
            XCTAssertEqual(plain.bestMove, string.bestMove, text.debugDescription)
            XCTAssertEqual(plain.comment, string.comment, text.debugDescription)
            XCTAssertEqual(plain.clockSeconds, string.clockSeconds, text.debugDescription)
            for node in tree.nodes {
                XCTAssertEqual(PGNParser.plainCommentLosesText(bytes, node: node),
                               PGNParser.textCommentLosesText(text, node: node), "\(text.debugDescription) at \(node.notation)")
            }
        }
    }
}
