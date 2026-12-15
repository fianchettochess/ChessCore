import Foundation

public enum MoveGenerator {

    // MARK: - Public API

    /// All legal moves for the side to move.
    ///
    /// Generation runs entirely on magic bitboards (see `MagicBitboards.swift`):
    /// a `BitBoard` view is built from the position, pseudo-legal moves are
    /// produced via the precomputed king/knight/pawn and magic rook/bishop
    /// attack tables, and each is verified by a cheap inline (stack) make +
    /// king-attack test. This is fast enough (~5.5x the old mailbox walker, and
    /// >5x faster than building+hashing a `positionKey` string) that the former
    /// `positionKey`-keyed result cache is gone — regenerating is now cheaper
    /// than the cache's string key, so the cache was a net pessimization.
    public static func legalMoves(for position: Position) -> [Move] {
        var board = BitBoard(position)
        return board.legalMoves()
    }

    /// The legal moves of `piece` that land on `target` (``Move/to``).
    ///
    /// In Chess960 a king step and a castle can share a destination: with the
    /// king on f1 and its rook on h1, both `Kg1` and `O-O` put the king on g1,
    /// so `piece: .king, to: g1` returns both. Tell them apart by
    /// ``Move/isCastling`` (or ``Move/castlingRookSquare``); SAN writes the
    /// castle as `O-O` / `O-O-O`, never as a king move.
    public static func findLegalMoves(for position: Position, piece: PieceType, to target: Square) -> [Move] {
        // Filter the full legal-move list. Behaviorally identical to generating
        // per-piece pseudo-legal moves and filtering, but reuses the cached,
        // magic-bitboard legal generator.
        legalMoves(for: position).filter { $0.piece == piece && $0.to == target }
    }

    public static func hasAnyLegalMove(for position: Position) -> Bool {
        var board = BitBoard(position)
        return board.hasAnyLegalMove()
    }

    /// Fast castling-only legality check.
    ///
    /// Returns the UCI strings for every legal castling move available to the side
    /// to move in `position` — e.g. `"e1g1"` for white kingside, `"e8c8"` for
    /// black queenside — without generating any other moves.
    ///
    /// Correctness contract (verified by `CastlingLegalityTests.testRandomPlayoutEquivalence`):
    /// ```
    /// legalCastlingUCIs(for: pos) == Set(legalMoves(for: pos).filter(\.isCastling).map(\.uci))
    /// ```
    ///
    /// The implementation mirrors the `kingMoves` pseudo-legal generation branch and
    /// the `isLegal` legality filter from `BitBoard` — only for castling moves, so it
    /// avoids the full pawn/knight/slider/king pseudo-legal pass entirely. Expected
    /// speedup over `legalMoves`+filter: ~20-50× depending on position complexity.
    public static func legalCastlingUCIs(for position: Position) -> Set<String> {
        let board = BitBoard(position)
        return board.legalCastlingUCIs()
    }

    public static func isInCheck(_ position: Position) -> Bool {
        let board = BitBoard(position)
        let kingSq = position.activeColor == .white ? position.whiteKingSquare.index
                                                    : position.blackKingSquare.index
        return board.isAttacked(square: kingSq, by: position.activeColor.opposite)
    }

    public static func applyMoveUnchecked(_ position: inout Position, _ move: Move) {
        guard let piece = position[move.from] else { return }

        // Defensive: a castling move is only applied when OUR rook
        // actually sits on the corner it implies. Generation already
        // guarantees this, but a hand-constructed / corrupted Move can reach
        // here directly — previously the castle branch below moved WHATEVER
        // occupied the corner (an enemy piece, a knight, or nothing) onto
        // f/d. Reject the move whole, before any mutation, matching the
        // silent-no-op convention of the missing-mover guard above.
        if move.isCastling {
            guard let rook = move.castlingRookTravel,
                  let corner = position[rook.from],
                  corner.type == .rook, corner.color == piece.color else { return }
            // Lift both pieces before placing either: in Chess960 the king can
            // land where its rook stood, or the rook where the king stood.
            position[move.from] = nil
            position[rook.from] = nil
            position[move.to] = piece
            position[rook.to] = corner
        } else {
            position[move.to] = piece
            position[move.from] = nil
        }

        if let promoType = move.promotion {
            position[move.to] = Piece(type: promoType, color: piece.color)
        }

        if move.isEnPassant {
            let capturedRank = piece.color == .white ? move.to.rank - 1 : move.to.rank + 1
            position[Square(file: move.to.file, rank: capturedRank)] = nil
        }

        if piece.type == .pawn && abs(move.to.rank - move.from.rank) == 2 {
            position.enPassantTarget = Square(
                file: move.from.file,
                rank: (move.from.rank + move.to.rank) / 2
            )
        } else {
            position.enPassantTarget = nil
        }

        if piece.type == .king {
            if piece.color == .white {
                position.whiteKingSquare = move.to
                position.castlingRights.whiteKingside = false
                position.castlingRights.whiteQueenside = false
            } else {
                position.blackKingSquare = move.to
                position.castlingRights.blackKingside = false
                position.castlingRights.blackQueenside = false
            }
        }

        // A right ends when its rook leaves its start square, or is captured
        // there. The rights name each rook's file (a and h in standard chess).
        if piece.type == .rook {
            position.castlingRights.clearRight(withRookOn: move.from)
        }
        position.castlingRights.clearRight(withRookOn: move.to)

        if piece.type == .pawn || move.capturedPiece != nil {
            position.halfmoveClock = 0
        } else {
            position.halfmoveClock = incremented(position.halfmoveClock)
        }

        if piece.color == .black {
            position.fullmoveNumber = incremented(position.fullmoveNumber)
        }

        position.activeColor = position.activeColor.opposite
    }

    /// Counters hold whatever a FEN wrote, up to `Int.max`, and a move must not
    /// trap on one. They stay exact below that, because callers' own headroom
    /// checks depend on what was written.
    private static func incremented(_ counter: Int) -> Int {
        let (next, overflowed) = counter.addingReportingOverflow(1)
        return overflowed ? counter : next
    }

    public static func algebraicNotation(for move: Move, in position: Position, legalMoves allLegal: [Move]? = nil) -> String {
        if move.isCastling {
            return (move.to.file == 6 ? "O-O" : "O-O-O") + checkSuffix(for: move, in: position)
        }

        var notation = ""

        if move.piece != .pawn {
            notation += pieceSymbol(move.piece)

            let ambiguous: [Move]
            if let allLegal {
                ambiguous = allLegal.filter { m in
                    m.piece == move.piece && m.to == move.to && m.from != move.from
                }
            } else {
                ambiguous = findLegalMoves(for: position, piece: move.piece, to: move.to)
                    .filter { $0.from != move.from }
            }

            if !ambiguous.isEmpty {
                let sameFile = ambiguous.contains { $0.from.file == move.from.file }
                let sameRank = ambiguous.contains { $0.from.rank == move.from.rank }

                if !sameFile {
                    notation += String(move.from.fileChar)
                } else if !sameRank {
                    notation += "\(move.from.rank + 1)"
                } else {
                    notation += move.from.algebraic
                }
            }
        }

        if move.capturedPiece != nil {
            if move.piece == .pawn {
                notation += String(move.from.fileChar)
            }
            notation += "x"
        }

        notation += move.to.algebraic

        if let promo = move.promotion {
            notation += "=\(pieceSymbol(promo))"
        }

        return notation + checkSuffix(for: move, in: position)
    }

    private static func checkSuffix(for move: Move, in position: Position) -> String {
        var newPos = position
        applyMoveUnchecked(&newPos, move)
        guard isSquareAttacked(findKing(in: newPos, color: newPos.activeColor), by: position.activeColor, in: newPos) else {
            return ""
        }
        return hasAnyLegalMove(for: newPos) ? "+" : "#"
    }

    // MARK: - Helpers

    public static func findKing(in position: Position, color: PieceColor) -> Square {
        color == .white ? position.whiteKingSquare : position.blackKingSquare
    }

    /// Whether `square` is attacked by any `color` piece in `position`.
    /// Public API preserved; computed via magic bitboards.
    public static func isSquareAttacked(_ square: Square, by color: PieceColor, in position: Position) -> Bool {
        guard square.isValid else { return false }
        let board = BitBoard(position)
        return board.isAttacked(square: square.index, by: color)
    }

    private static func pieceSymbol(_ type: PieceType) -> String {
        switch type {
        case .king: "K"
        case .queen: "Q"
        case .rook: "R"
        case .bishop: "B"
        case .knight: "N"
        case .pawn: ""
        }
    }
}

// MARK: - Bitboard representation + generation

/// Inline (value-type, stack-allocated) store for the twelve piece bitboards —
/// `[color][type]` flattened to `color * 6 + type` — twelve stored `UInt64`
/// fields, so it carries NO heap allocation and NO ARC traffic. Building and
/// copying a `Boards12` is a handful of register/stack moves, which is what
/// makes the per-node `isLegal` make/unmake cheap. (A nested `[[UInt64]]` here
/// was the bottleneck in the first cut: a heap alloc per node + deep copy per
/// legality test.) Index access goes through a `switch` over the twelve fields;
/// see the note on the declaration for why this is not a tuple.
struct Boards12 {
    // TWELVE STORED PROPERTIES, NOT A TUPLE. The original spelling was one
    // homogeneous 12-tuple indexed through `withUnsafeBytes`, which is the
    // idiomatic Swift way to get array-like access with no heap. It is also
    // doubly untranslatable: Skip refuses tuples of arity > 5 AND the whole
    // `Unsafe*Pointer` family. Twelve named fields plus a `switch` keep the
    // value semantics, the stack allocation and the ARC-free copy the comment
    // above is about, and lower to twelve JVM `long` fields and a tableswitch
    // rather than a boxed array.
    var b0: UInt64 = UInt64(0)
    var b1: UInt64 = UInt64(0)
    var b2: UInt64 = UInt64(0)
    var b3: UInt64 = UInt64(0)
    var b4: UInt64 = UInt64(0)
    var b5: UInt64 = UInt64(0)
    var b6: UInt64 = UInt64(0)
    var b7: UInt64 = UInt64(0)
    var b8: UInt64 = UInt64(0)
    var b9: UInt64 = UInt64(0)
    var b10: UInt64 = UInt64(0)
    var b11: UInt64 = UInt64(0)

    @inline(__always) subscript(_ i: Int) -> UInt64 {
        get {
            switch i {
            case 0: return b0
            case 1: return b1
            case 2: return b2
            case 3: return b3
            case 4: return b4
            case 5: return b5
            case 6: return b6
            case 7: return b7
            case 8: return b8
            case 9: return b9
            case 10: return b10
            default: return b11
            }
        }
        set {
            switch i {
            case 0: b0 = newValue
            case 1: b1 = newValue
            case 2: b2 = newValue
            case 3: b3 = newValue
            case 4: b4 = newValue
            case 5: b5 = newValue
            case 6: b6 = newValue
            case 7: b7 = newValue
            case 8: b8 = newValue
            case 9: b9 = newValue
            case 10: b10 = newValue
            default: b11 = newValue
            }
        }
    }

    /// `pieces[color][type]` accessor: color 0/1, type 0…5.
    @inline(__always) subscript(_ color: Int, _ type: Int) -> UInt64 {
        get { self[color * 6 + type] }
        set { self[color * 6 + type] = newValue }
    }
}

/// A dense bitboard view of a `Position`, built once per `legalMoves(for:)`
/// call. All move generation and legality checks run on these bitboards via the
/// magic attack tables; the produced `[Move]` carries the exact same fields
/// (capturedPiece, promotion, isEnPassant, isCastling) the mailbox generator
/// produced, so every public consumer and the perft oracle see identical moves.
struct BitBoard {
    // Piece bitboards indexed [color][pieceType] via `Boards12`.
    //   color: 0 = white, 1 = black
    //   type:  0=king 1=queen 2=rook 3=bishop 4=knight 5=pawn
    var pieces = Boards12()
    var occWhite: Bitboard = Bitboard(0)
    var occBlack: Bitboard = Bitboard(0)
    var allOcc: Bitboard = Bitboard(0)

    let side: Int            // 0 = white to move, 1 = black
    let castling: CastlingRights
    let chess960: Bool
    let epSquare: Int        // en-passant target square index, or -1

    static let m = Magics.shared

    @inline(__always) func occ(_ c: Int) -> Bitboard { c == 0 ? occWhite : occBlack }

    @inline(__always) static func typeIndex(_ t: PieceType) -> Int {
        switch t {
        case .king: 0
        case .queen: 1
        case .rook: 2
        case .bishop: 3
        case .knight: 4
        case .pawn: 5
        }
    }

    @inline(__always) static func typeFor(_ i: Int) -> PieceType {
        switch i {
        case 0: .king
        case 1: .queen
        case 2: .rook
        case 3: .bishop
        case 4: .knight
        default: .pawn
        }
    }

    init(_ position: Position) {
        self.side = position.activeColor == .white ? 0 : 1
        self.castling = position.castlingRights
        self.chess960 = position.variant == .chess960
        self.epSquare = position.enPassantTarget?.index ?? -1

        let board = position.board
        var pieces = Boards12()
        var occW: Bitboard = Bitboard(0)
        var occB: Bitboard = Bitboard(0)
        for i in 0..<64 {
            guard let p = board[i] else { continue }
            let c = p.color == .white ? 0 : 1
            let t = BitBoard.typeIndex(p.type)
            pieces[c, t] = pieces[c, t] | (bit(i))
            if c == 0 { occW = occW | (bit(i)) } else { occB = occB | (bit(i)) }
        }
        self.pieces = pieces
        self.occWhite = occW
        self.occBlack = occB
        self.allOcc = occW | occB
    }

    // MARK: Attack queries

    /// Is `square` attacked by any piece of `color` (0=white, 1=black)?
    func isAttacked(square: Int, by color: PieceColor) -> Bool {
        let c = color == .white ? 0 : 1
        return squareAttacked(square, byColor: c, pieces: pieces, occAll: allOcc)
    }

    // MARK: Legal move generation

    mutating func legalMoves() -> [Move] {
        var moves: [Move] = []
        moves.reserveCapacity(48)
        generatePseudoLegal(into: &moves)
        // Filter pseudo-legal down to legal IN PLACE — one buffer, instead of
        // allocating a second `legal` array and copying the survivors across.
        // `isLegal` is a read-only make/unmake check (non-mutating), so
        // compacting `moves` while calling it is safe. `isLegal` runs exactly
        // once per pseudo move either way; this only drops the extra ~48-slot
        // allocation per call, which perft makes millions of.
        moves.removeAll { !isLegal($0) }
        return moves
    }

    /// Castling-only fast path: the same `castlingMoves` generation and
    /// `isLegal` filter `legalMoves()` applies, with no other pieces generated.
    func legalCastlingUCIs() -> Set<String> {
        var kings = pieces[side, 0]
        var pseudo: [Move] = []
        while kings != 0 {
            castlingMoves(kingSquare: popLSB(&kings), into: &pseudo)
        }
        var result = Set<String>()
        for move in pseudo where isLegal(move) {
            result.insert(move.uci)
        }
        return result
    }

    mutating func hasAnyLegalMove() -> Bool {
        var pseudo: [Move] = []
        pseudo.reserveCapacity(48)
        generatePseudoLegal(into: &pseudo)
        for move in pseudo where isLegal(move) {
            return true
        }
        return false
    }

    /// Make `move` on an inline (stack) copy of the bitboards and check whether
    /// the mover's king is left in check. Castling legality (path squares not
    /// attacked) is enforced at generation time, matching the mailbox code.
    func isLegal(_ move: Move) -> Bool {
        var pieces = self.pieces        // cheap value copy (no heap / ARC)
        var occAll = self.allOcc

        let us = side
        let them = us ^ 1
        let fromI = move.from.index
        let toI = move.to.index

        // Castling moves king and rook together. Lift both before placing
        // either: in Chess960 one can land where the other stood.
        if move.isCastling {
            // Defensive: fail legality outright when the move is malformed or
            // OUR rook is not where it says. A hand-constructed castle that
            // bypassed generation (which does verify the rook) must not have a
            // phantom rook OR'd into the check test.
            guard move.piece == .king, let travel = move.castlingRookTravel else { return false }
            let rookFrom = travel.from.index
            let rookTo = travel.to.index
            guard pieces[us, 0] & bit(fromI) != 0, pieces[us, 2] & bit(rookFrom) != 0 else { return false }
            pieces[us, 0] = (pieces[us, 0] & ~bit(fromI)) | bit(toI)
            pieces[us, 2] = (pieces[us, 2] & ~bit(rookFrom)) | bit(rookTo)
            occAll = (occAll & ~(bit(fromI) | bit(rookFrom))) | bit(toI) | bit(rookTo)
            return !squareAttacked(lsbIndex(pieces[us, 0]), byColor: them, pieces: pieces, occAll: occAll)
        }
        let pType = BitBoard.typeIndex(move.piece)

        // Remove mover from origin.
        pieces[us, pType] = pieces[us, pType] & (~bit(fromI))
        occAll = occAll & (~bit(fromI))

        // Remove captured piece (en passant captures off the destination file).
        if move.isEnPassant {
            let capRank = us == 0 ? (toI / 8) - 1 : (toI / 8) + 1
            let capSq = capRank * 8 + (toI % 8)
            pieces[them, 5] = pieces[them, 5] & (~bit(capSq))
            occAll = occAll & (~bit(capSq))
        } else if let captured = move.capturedPiece {
            let capT = BitBoard.typeIndex(captured)
            pieces[them, capT] = pieces[them, capT] & (~bit(toI))
            occAll = occAll & (~bit(toI))
        }

        // Place mover (promotion swaps the type) at destination.
        if let promo = move.promotion {
            pieces[us, BitBoard.typeIndex(promo)] = pieces[us, BitBoard.typeIndex(promo)] | (bit(toI))
        } else {
            pieces[us, pType] = pieces[us, pType] | (bit(toI))
        }
        occAll = occAll | (bit(toI))

        let kingBoard = pieces[us, 0]
        // A legal position always has a king; guard defensively so a degenerate
        // (kingless) board can never make `lsbIndex` return 64 and index the
        // 64-entry attack tables out of bounds. `Position(fen:)` is syntactic
        // and can produce a kingless board, so this guard is reachable.
        guard kingBoard != 0 else { return false }
        let kingSq = lsbIndex(kingBoard)
        return !squareAttacked(kingSq, byColor: them, pieces: pieces, occAll: occAll)
    }

    /// Attack test against an arbitrary (post-move) bitboard set.
    @inline(__always)
    private func squareAttacked(_ square: Int, byColor c: Int, pieces: Boards12, occAll: Bitboard) -> Bool {
        let m = BitBoard.m
        let opp = c ^ 1
        if m.pawnAttacks(square, color: opp) & pieces[c, 5] != 0 { return true }
        if m.knightAttacks(square) & pieces[c, 4] != 0 { return true }
        if m.kingAttacks(square) & pieces[c, 0] != 0 { return true }
        let queens = pieces[c, 1]
        if m.rookAttacks(square, occupancy: occAll) & (pieces[c, 2] | queens) != 0 { return true }
        if m.bishopAttacks(square, occupancy: occAll) & (pieces[c, 3] | queens) != 0 { return true }
        return false
    }

    // MARK: Pseudo-legal generation

    /// Generate pseudo-legal moves in the same square-major order the mailbox
    /// generator used (iterate squares 0..63; emit the moves of any friendly
    /// piece there), so any consumer relying on ordering is unaffected.
    private func generatePseudoLegal(into moves: inout [Move]) {
        let us = side
        var remaining = occ(us)
        // Iterate friendly pieces by ascending square index.
        while remaining != 0 {
            let sq = popLSB(&remaining)
            let t = pieceTypeAt(sq, color: us)
            switch t {
            case 5: pawnMoves(from: sq, into: &moves)
            case 4: knightMoves(from: sq, into: &moves)
            case 3: sliderMoves(from: sq, pieceType: .bishop, attacks: BitBoard.m.bishopAttacks(sq, occupancy: allOcc), into: &moves)
            case 2: sliderMoves(from: sq, pieceType: .rook, attacks: BitBoard.m.rookAttacks(sq, occupancy: allOcc), into: &moves)
            case 1: sliderMoves(from: sq, pieceType: .queen, attacks: BitBoard.m.queenAttacks(sq, occupancy: allOcc), into: &moves)
            case 0: kingMoves(from: sq, into: &moves)
            default: break
            }
        }
    }

    @inline(__always) private func pieceTypeAt(_ sq: Int, color c: Int) -> Int {
        let b = bit(sq)
        if pieces[c, 5] & b != 0 { return 5 }
        if pieces[c, 4] & b != 0 { return 4 }
        if pieces[c, 3] & b != 0 { return 3 }
        if pieces[c, 2] & b != 0 { return 2 }
        if pieces[c, 1] & b != 0 { return 1 }
        return 0
    }

    /// Identify the captured piece type sitting on `sq` for the enemy color.
    @inline(__always) private func capturedTypeAt(_ sq: Int) -> PieceType? {
        let them = side ^ 1
        guard occ(them) & bit(sq) != 0 else { return nil }
        return BitBoard.typeFor(pieceTypeAt(sq, color: them))
    }

    private func pawnMoves(from sq: Int, into moves: inout [Move]) {
        let us = side
        let from = Square.fromIndex(sq)
        let file = sq % 8
        let rank = sq / 8
        let dir = us == 0 ? 1 : -1
        let startRank = us == 0 ? 1 : 6
        let promoRank = us == 0 ? 7 : 0
        let promoTypes: [PieceType] = [.queen, .rook, .bishop, .knight]

        // Single push.
        let oneRank = rank + dir
        if (0..<8).contains(oneRank) {
            let oneSq = oneRank * 8 + file
            if allOcc & bit(oneSq) == 0 {
                let to = Square.fromIndex(oneSq)
                if oneRank == promoRank {
                    for promo in promoTypes {
                        moves.append(Move(from: from, to: to, piece: .pawn, promotion: promo))
                    }
                } else {
                    moves.append(Move(from: from, to: to, piece: .pawn))
                }
                // Double push.
                if rank == startRank {
                    let twoSq = (rank + 2 * dir) * 8 + file
                    if allOcc & bit(twoSq) == 0 {
                        moves.append(Move(from: from, to: Square.fromIndex(twoSq), piece: .pawn))
                    }
                }
            }
        }

        // Captures (incl. en passant), file order -1 then +1 to match mailbox.
        for df in [-1, 1] {
            let cf = file + df
            guard (0..<8).contains(cf) else { continue }
            let cr = rank + dir
            guard (0..<8).contains(cr) else { continue }
            let capSq = cr * 8 + cf
            let to = Square.fromIndex(capSq)

            if let capturedType = capturedTypeAt(capSq) {
                if cr == promoRank {
                    for promo in promoTypes {
                        moves.append(Move(from: from, to: to, piece: .pawn,
                                          capturedPiece: capturedType, promotion: promo))
                    }
                } else {
                    moves.append(Move(from: from, to: to, piece: .pawn, capturedPiece: capturedType))
                }
            }

            if capSq == epSquare {
                moves.append(Move(from: from, to: to, piece: .pawn,
                                  capturedPiece: .pawn, isEnPassant: true))
            }
        }
    }

    private func knightMoves(from sq: Int, into moves: inout [Move]) {
        let from = Square.fromIndex(sq)
        var targets = BitBoard.m.knightAttacks(sq) & ~occ(side)
        while targets != 0 {
            let toI = popLSB(&targets)
            let captured = capturedTypeAt(toI)
            moves.append(Move(from: from, to: Square.fromIndex(toI), piece: .knight, capturedPiece: captured))
        }
    }

    private func sliderMoves(from sq: Int, pieceType: PieceType, attacks: Bitboard, into moves: inout [Move]) {
        let from = Square.fromIndex(sq)
        var targets = attacks & ~occ(side)
        while targets != 0 {
            let toI = popLSB(&targets)
            let captured = capturedTypeAt(toI)
            moves.append(Move(from: from, to: Square.fromIndex(toI), piece: pieceType, capturedPiece: captured))
        }
    }

    private func kingMoves(from sq: Int, into moves: inout [Move]) {
        let us = side
        let from = Square.fromIndex(sq)
        var targets = BitBoard.m.kingAttacks(sq) & ~occ(us)
        while targets != 0 {
            let toI = popLSB(&targets)
            let captured = capturedTypeAt(toI)
            moves.append(Move(from: from, to: Square.fromIndex(toI), piece: .king, capturedPiece: captured))
        }

        castlingMoves(kingSquare: sq, into: &moves)
    }

    /// Pseudo-legal castles for the king on `sq`, kingside first.
    ///
    /// One rule covers both variants (FIDE Chess960 rules, Appendix to the
    /// Laws): the king ends on the g- or c-file and the rook beside it on the
    /// f- or d-file; every square either piece crosses or lands on is empty
    /// apart from those two pieces; and the king is not in check and crosses no
    /// attacked square. A king or rook already on its destination is allowed.
    /// Standard chess is the special case of a king on the e-file and rooks in
    /// the corners, and is held to it: a standard position never castles from
    /// anywhere else, whatever its rights say. Whether the king is attacked on
    /// arrival, once the rook has moved, is `isLegal`'s check.
    ///
    /// A friendly ROOK must actually stand on the right's file: rights can be
    /// stale (board-setup FENs, imported [FEN] PGNs).
    private func castlingMoves(kingSquare sq: Int, into moves: inout [Move]) {
        let us = side
        let them = us ^ 1
        let homeRank = us == 0 ? 0 : 7
        guard sq / 8 == homeRank else { return }
        let kingFile = sq % 8
        guard chess960 || kingFile == 4 else { return }
        let color: PieceColor = us == 0 ? .white : .black

        for kingside in [true, false] {
            guard let rookFile = castling.rookFile(for: color, kingside: kingside),
                  chess960 || rookFile == (kingside ? 7 : 0),
                  kingside ? rookFile > kingFile : rookFile < kingFile else { continue }
            let rookSq = homeRank * 8 + rookFile
            guard pieces[us, 2] & bit(rookSq) != 0 else { continue }
            let kingToFile = kingside ? 6 : 2
            let rookToFile = kingside ? 5 : 3

            let low = min(kingFile, kingToFile, rookFile, rookToFile)
            let high = max(kingFile, kingToFile, rookFile, rookToFile)
            var path: Bitboard = 0
            for file in low...high { path |= bit(homeRank * 8 + file) }
            path &= ~(bit(sq) | bit(rookSq))
            guard allOcc & path == 0 else { continue }

            var crossesAttack = false
            for file in min(kingFile, kingToFile)...max(kingFile, kingToFile)
            where isAttackedIdx(homeRank * 8 + file, by: them) {
                crossesAttack = true
                break
            }
            guard !crossesAttack else { continue }

            moves.append(Move(from: Square.fromIndex(sq), to: Square.fromIndex(homeRank * 8 + kingToFile),
                              piece: .king, isCastling: true,
                              castlingRookSquare: chess960 ? Square.fromIndex(rookSq) : nil))
        }
    }

    /// Attack test on the current (pre-move) bitboards, by color index.
    @inline(__always) private func isAttackedIdx(_ square: Int, by c: Int) -> Bool {
        squareAttacked(square, byColor: c, pieces: pieces, occAll: allOcc)
    }
}
