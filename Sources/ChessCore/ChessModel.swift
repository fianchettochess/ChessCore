import Foundation

// The foundational chess model: the value types the rest of the package is
// written in — `PieceColor`, `PieceType`, `Piece`, `Square`, `Move`,
// `CastlingRights`, `Position` — together with their chess, FEN and PGN logic.
//
// Everything here is a struct or an enum, `Sendable`, and free of presentation:
// no glyphs, no colours, no asset names, no localized text. A piece knows it is
// a white knight; deciding what a white knight looks like, or what to call it in
// German, belongs to whatever is drawing it. Attach those as extensions in your
// own module — every type here is public and non-final by construction.

public enum PieceColor: Equatable, Hashable, Codable, Sendable {
    case white, black

    // TWO ENCODED FORMS, ONE OF THEM LEGACY. This type has always had two
    // spellings and they disagreed: `persistenceKey` below is documented as the
    // form to "write to disk or send over a wire" and says `"white"`, while
    // synthesized `Codable` — which every `Codable` container gets for free —
    // emitted `{"white":{}}`, because Swift encodes a no-raw-value enum as a
    // keyed container. Anything that persisted a `PieceColor` through `Codable`
    // rather than through `persistenceKey` therefore wrote the OTHER form.
    //
    // PHASE 2 OF TWO, NOW LANDED (0.11.0). Phase 1 (0.10.3) taught the decoder
    // to accept BOTH forms while the encoder kept emitting the legacy one, so
    // that every package resolving ChessCore independently could ship the new
    // decoder before anything started writing the new form. The decoder below
    // still reads both, and always will: blobs written before this release are
    // on disk in real installs (`CombinationPuzzle.solver`, persisted through
    // `CombinationPuzzleStore: BlobBackedStore`) and do not rewrite themselves.
    // Only the encoder moved.
    private enum CodingKeys: String, CodingKey { case white, black }

    public init(from decoder: Decoder) throws {
        // The forward form first: a bare `"white"` / `"black"`.
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            switch raw {
            case PieceColor.white.persistenceKey: self = .white
            case PieceColor.black.persistenceKey: self = .black
            default:
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: single.codingPath,
                        debugDescription: "PieceColor expects \"white\" or \"black\", got \"\(raw)\""
                    )
                )
            }
            return
        }
        // The legacy synthesized form: `{"white":{}}`.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.white) {
            self = .white
        } else if container.contains(.black) {
            self = .black
        } else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "PieceColor requires a 'white' or 'black' key"
                )
            )
        }
    }

    /// Emits the forward form: a bare `"white"` / `"black"`, matching
    /// `persistenceKey`. See the note above: this is phase 2 of the migration.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(persistenceKey)
    }

    public var opposite: PieceColor {
        self == .white ? .black : .white
    }

    /// The lowercase English spelling, `"white"` or `"black"`.
    ///
    /// This is the form the common chess web APIs use for a player's colour, so
    /// it is the right one to write to disk or send over a wire that has to
    /// interoperate with them. Round-trips through ``init(persistenceKey:)``.
    public var persistenceKey: String { self == .white ? "white" : "black" }

    /// The single-letter spelling, `"w"` or `"b"` — FEN's active-colour field.
    public var shortKey: String { self == .white ? "w" : "b" }

    public init?(persistenceKey: String) {
        switch persistenceKey {
        case "white": self = .white
        case "black": self = .black
        default: return nil
        }
    }

    /// Which side `username` played, by normalized case-insensitive match
    /// against exactly one player name. Empty, absent, and ambiguous matches
    /// return nil; assigning White merely because both names happen to match
    /// would turn uncertain account metadata into durable derived results.
    public static func ofUser(
        white: String,
        black: String,
        username: String
    ) -> PieceColor? {
        let user = normalizedPlayerIdentity(username)
        guard !user.isEmpty else { return nil }
        let matchesWhite = normalizedPlayerIdentity(white) == user
        let matchesBlack = normalizedPlayerIdentity(black) == user
        switch (matchesWhite, matchesBlack) {
        case (true, false): return .white
        case (false, true): return .black
        case (false, false), (true, true): return nil
        }
    }

    private static func normalizedPlayerIdentity(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }
}

public enum PieceType: Equatable, Hashable, Codable, Sendable {
    case king, queen, rook, bishop, knight, pawn

    /// The lowercase English spelling — the same vocabulary `fenChar` and the
    /// PGN writers already use, and the form the encoder below now writes.
    public var persistenceKey: String {
        switch self {
        case .king: return "king"
        case .queen: return "queen"
        case .rook: return "rook"
        case .bishop: return "bishop"
        case .knight: return "knight"
        case .pawn: return "pawn"
        }
    }

    // Phase 2 of two, for the reason spelled out on `PieceColor`: the decoder
    // still accepts both the bare string and the legacy `{"knight":{}}` keyed
    // form (old blobs don't rewrite themselves), but the encoder below now
    // writes the string form.
    private enum CodingKeys: String, CodingKey {
        case king, queen, rook, bishop, knight, pawn
    }

    private static let byKey: [String: PieceType] = [
        "king": .king, "queen": .queen, "rook": .rook,
        "bishop": .bishop, "knight": .knight, "pawn": .pawn,
    ]

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            guard let value = PieceType.byKey[raw] else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: single.codingPath,
                        debugDescription: "PieceType does not know \"\(raw)\""
                    )
                )
            }
            self = value
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = container.allKeys.first,
              let value = PieceType.byKey[key.stringValue] else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "PieceType requires exactly one piece-name key"
                )
            )
        }
        self = value
    }

    /// Emits the forward form: a bare string matching `persistenceKey`.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(persistenceKey)
    }
}

public struct Piece: Equatable, Hashable, Codable, Sendable {
    public let type: PieceType
    public let color: PieceColor

    public init(type: PieceType, color: PieceColor) {
        self.type = type
        self.color = color
    }

    public var fenChar: String {
        let ch: String
        switch type {
        case .king: ch = "k"
        case .queen: ch = "q"
        case .rook: ch = "r"
        case .bishop: ch = "b"
        case .knight: ch = "n"
        case .pawn: ch = "p"
        }
        return color == .white ? ch.uppercased() : ch
    }
}

public struct Square: Hashable, Equatable, Codable, Sendable {
    public let file: Int
    public let rank: Int

    public var isValid: Bool {
        (0..<8).contains(file) && (0..<8).contains(rank)
    }

    public var fileChar: Character {
        // `Square.init(file:rank:)` is public and unchecked, so `file` may be out
        // of range. Clamp to a…h using the non-failable UInt8 scalar initializer
        // so a display accessor can never trap. Valid squares are unaffected.
        Character(UnicodeScalar(UInt8(97 + min(max(file, 0), 7))))
    }

    public var algebraic: String {
        "\(fileChar)\(rank + 1)"
    }

    public var index: Int { rank * 8 + file }

    public static func fromIndex(_ index: Int) -> Square {
        Square(file: index % 8, rank: index / 8)
    }

    public init(file: Int, rank: Int) {
        self.file = file
        self.rank = rank
    }

    public init?(algebraic: String) {
        guard algebraic.count == 2,
              let fileChar = algebraic.first,
              let rankChar = algebraic.last,
              let f = fileChar.asciiValue.map({ Int($0) - 97 }),
              let r = rankChar.wholeNumberValue.map({ $0 - 1 }),
              (0..<8).contains(f), (0..<8).contains(r)
        else { return nil }
        self.file = f
        self.rank = r
    }
}

/// The rules a position is played under.
///
/// Only castling differs. In ``chess960`` (Fischer Random, also published as
/// Freestyle) the back rank is shuffled, so each castling right names the file
/// of the rook it castles with, the king may castle from any file between its
/// rooks, and a castle is written in UCI as the king taking its own rook
/// (`e1h1`). Everything else, SAN `O-O` / `O-O-O` included, is shared.
public enum ChessVariant: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case standard
    case chess960

    /// How a PGN `[Variant]` tag (or a server's variant / rules field) reads:
    /// a variant this package plays, or one it does not.
    public enum TagClassification: Equatable, Hashable, Sendable {
        case supported(ChessVariant)
        /// A variant this package does not play (Crazyhouse, Atomic, …),
        /// which a caller should skip rather than read as standard chess.
        /// `name` is the tag with surrounding whitespace trimmed.
        case unsupported(name: String)

        /// The variant to play, or `nil` when it is unsupported.
        public var variant: ChessVariant? {
            if case .supported(let variant) = self { return variant }
            return nil
        }
    }

    /// Classify a PGN `[Variant]` tag, a Lichess `variant` field or a
    /// Chess.com `rules` field. This is the one list of variant names.
    ///
    /// Case, whitespace (spaces, tabs, line breaks), hyphens and underscores
    /// are ignored. A missing, empty or `?` tag, `Standard`, `Chess`, `Normal`
    /// and Lichess's `From Position` are standard. `Chess960`, `960`,
    /// `Fischerandom`, `Fischer Random`, `Fischer Random Chess`,
    /// `Chess960 Fischer Random`, `Freestyle` and `Freestyle Chess` are
    /// Chess960. Anything else is ``TagClassification/unsupported(name:)``.
    public static func classify(pgnVariantTag tag: String?) -> TagClassification {
        let trimmed = (tag ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .supported(.standard) }
        // Only spaces, hyphens and underscores are ignored, as the kit's import
        // policy did; a tag of nothing but punctuation is an unknown variant.
        let key = String(trimmed.lowercased().filter { $0 != " " && $0 != "-" && $0 != "_" })
        switch key {
        case "?", "standard", "chess", "normal", "fromposition":
            return .supported(.standard)
        case "chess960", "960", "fischerandom", "fischerrandom", "fischerandomchess",
             "fischerrandomchess", "fischerrandomchess960", "chess960fischerrandom", "freestyle", "freestylechess":
            return .supported(.chess960)
        default:
            return .unsupported(name: trimmed)
        }
    }

    /// The variant a PGN `[Variant]` tag names, or `nil` for a variant this
    /// package does not play. See ``classify(pgnVariantTag:)``.
    public init?(pgnVariantTag tag: String?) {
        guard let variant = Self.classify(pgnVariantTag: tag).variant else { return nil }
        self = variant
    }

    /// The value this package writes in a PGN `[Variant]` tag, or `nil` for
    /// standard chess, which writes no tag.
    public var pgnVariantTag: String? {
        switch self {
        case .standard: nil
        case .chess960: "Chess960"
        }
    }
}

/// Which castles each side may still make.
///
/// Each right is stored as the FILE of the rook it castles with (0 = a … 7 = h),
/// or `nil` once the right is gone. In standard chess those files are always 7
/// and 0, and the four `Bool` views below are all a caller needs; Chess960
/// reads the files. Two positions whose rights agree compare equal whatever
/// rook a lost right once named.
public struct CastlingRights: Equatable, Hashable, Sendable {
    public var whiteKingsideRookFile: Int?
    public var whiteQueensideRookFile: Int?
    public var blackKingsideRookFile: Int?
    public var blackQueensideRookFile: Int?

    public var whiteKingside: Bool {
        get { whiteKingsideRookFile != nil }
        set { whiteKingsideRookFile = newValue ? (whiteKingsideRookFile ?? 7) : nil }
    }
    public var whiteQueenside: Bool {
        get { whiteQueensideRookFile != nil }
        set { whiteQueensideRookFile = newValue ? (whiteQueensideRookFile ?? 0) : nil }
    }
    public var blackKingside: Bool {
        get { blackKingsideRookFile != nil }
        set { blackKingsideRookFile = newValue ? (blackKingsideRookFile ?? 7) : nil }
    }
    public var blackQueenside: Bool {
        get { blackQueensideRookFile != nil }
        set { blackQueensideRookFile = newValue ? (blackQueensideRookFile ?? 0) : nil }
    }

    /// Standard rights: the kingside rook on the h-file, the queenside rook on
    /// the a-file.
    public init(
        whiteKingside: Bool = true,
        whiteQueenside: Bool = true,
        blackKingside: Bool = true,
        blackQueenside: Bool = true
    ) {
        self.whiteKingsideRookFile = whiteKingside ? 7 : nil
        self.whiteQueensideRookFile = whiteQueenside ? 0 : nil
        self.blackKingsideRookFile = blackKingside ? 7 : nil
        self.blackQueensideRookFile = blackQueenside ? 0 : nil
    }

    /// Rights naming each castling rook's file, for Chess960. `nil` is no right.
    public init(
        whiteKingsideRookFile: Int?,
        whiteQueensideRookFile: Int?,
        blackKingsideRookFile: Int?,
        blackQueensideRookFile: Int?
    ) {
        self.whiteKingsideRookFile = whiteKingsideRookFile
        self.whiteQueensideRookFile = whiteQueensideRookFile
        self.blackKingsideRookFile = blackKingsideRookFile
        self.blackQueensideRookFile = blackQueensideRookFile
    }

    public static let none = CastlingRights(
        whiteKingside: false,
        whiteQueenside: false,
        blackKingside: false,
        blackQueenside: false
    )

    /// The rook file of one right, or `nil` when it is gone.
    public func rookFile(for color: PieceColor, kingside: Bool) -> Int? {
        switch (color, kingside) {
        case (.white, true): whiteKingsideRookFile
        case (.white, false): whiteQueensideRookFile
        case (.black, true): blackKingsideRookFile
        case (.black, false): blackQueensideRookFile
        }
    }

    mutating func setRookFile(_ file: Int?, for color: PieceColor, kingside: Bool) {
        switch (color, kingside) {
        case (.white, true): whiteKingsideRookFile = file
        case (.white, false): whiteQueensideRookFile = file
        case (.black, true): blackKingsideRookFile = file
        case (.black, false): blackQueensideRookFile = file
        }
    }

    /// Drops whichever right castles with a rook standing on `square`: that rook
    /// moved, or was captured there.
    mutating func clearRight(withRookOn square: Square) {
        let color: PieceColor
        switch square.rank {
        case 0: color = .white
        case 7: color = .black
        default: return
        }
        for kingside in [true, false] where rookFile(for: color, kingside: kingside) == square.file {
            setRookFile(nil, for: color, kingside: kingside)
        }
    }
}

// STORED FORMAT. Synthesized `Codable` wrote the four `Bool` keys, in this
// order, and nothing else; a right on its standard file (h kingside, a
// queenside) still encodes exactly that, so standard data is byte-identical.
// A Chess960 rook on any other file adds one `…RookFile` key. A decoder from
// before Chess960 ignores that key and reads the corner file instead.
extension CastlingRights: Codable {
    private enum CodingKeys: String, CodingKey {
        case whiteKingside, whiteQueenside, blackKingside, blackQueenside
        case whiteKingsideRookFile, whiteQueensideRookFile, blackKingsideRookFile, blackQueensideRookFile
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func file(_ flag: CodingKeys, _ fileKey: CodingKeys, standard: Int) throws -> Int? {
            guard try values.decode(Bool.self, forKey: flag) else { return nil }
            let file = try values.decodeIfPresent(Int.self, forKey: fileKey) ?? standard
            guard (0..<8).contains(file) else {
                throw DecodingError.dataCorruptedError(
                    forKey: fileKey, in: values, debugDescription: "rook file \(file) is not 0…7")
            }
            return file
        }
        whiteKingsideRookFile = try file(.whiteKingside, .whiteKingsideRookFile, standard: 7)
        whiteQueensideRookFile = try file(.whiteQueenside, .whiteQueensideRookFile, standard: 0)
        blackKingsideRookFile = try file(.blackKingside, .blackKingsideRookFile, standard: 7)
        blackQueensideRookFile = try file(.blackQueenside, .blackQueensideRookFile, standard: 0)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(whiteKingside, forKey: .whiteKingside)
        try values.encode(whiteQueenside, forKey: .whiteQueenside)
        try values.encode(blackKingside, forKey: .blackKingside)
        try values.encode(blackQueenside, forKey: .blackQueenside)
        func extra(_ file: Int?, standard: Int, _ key: CodingKeys) throws {
            if let file, file != standard { try values.encode(file, forKey: key) }
        }
        try extra(whiteKingsideRookFile, standard: 7, .whiteKingsideRookFile)
        try extra(whiteQueensideRookFile, standard: 0, .whiteQueensideRookFile)
        try extra(blackKingsideRookFile, standard: 7, .blackKingsideRookFile)
        try extra(blackQueensideRookFile, standard: 0, .blackQueensideRookFile)
    }
}

public struct Move: Equatable, Hashable, Sendable {
    public let from: Square
    public let to: Square
    public let piece: PieceType
    public let capturedPiece: PieceType?
    public let promotion: PieceType?
    public let isEnPassant: Bool
    public let isCastling: Bool
    /// The square of the rook a Chess960 castle moves, or `nil`.
    ///
    /// Set only on castles generated in a ``ChessVariant/chess960`` position.
    /// ``to`` stays the king's destination (the g- or c-file) in both variants;
    /// this names the rook, which ``uci`` writes as the destination
    /// (king takes own rook, `e1h1`), as engines expect under `UCI_Chess960`.
    /// Standard castles leave it `nil`: their rook is on the corner.
    public let castlingRookSquare: Square?

    public init(
        from: Square,
        to: Square,
        piece: PieceType,
        capturedPiece: PieceType? = nil,
        promotion: PieceType? = nil,
        isEnPassant: Bool = false,
        isCastling: Bool = false,
        castlingRookSquare: Square? = nil
    ) {
        self.from = from
        self.to = to
        self.piece = piece
        self.capturedPiece = capturedPiece
        self.promotion = promotion
        self.isEnPassant = isEnPassant
        self.isCastling = isCastling
        self.castlingRookSquare = isCastling ? castlingRookSquare : nil
    }

    /// The move in UCI coordinates. A Chess960 castle is written as the king
    /// taking its own rook (`e1h1`), the `UCI_Chess960` convention.
    public var uci: String {
        var s = from.algebraic + (castlingRookSquare ?? to).algebraic
        if let promo = promotion {
            switch promo {
            case .queen: s += "q"
            case .rook: s += "r"
            case .bishop: s += "b"
            case .knight: s += "n"
            default: break
            }
        }
        return s
    }
}

extension Move {
    /// Where the rook travels when this move castles, or `nil` when it does not.
    ///
    /// Castling moves two pieces, and only the king's travel is carried in
    /// ``Move/from`` and ``Move/to``. The rook's is implied by the king's
    /// destination file: to file 6 the rook goes 7 → 5, to file 2 it goes
    /// 0 → 3, both on the king's rank. That is a rule of the game rather than a
    /// choice, so it is stated once here instead of being rederived wherever a
    /// castle has to be applied, drawn, or undone.
    ///
    /// Returns `nil` for a move flagged as castling whose destination is
    /// neither file — a malformed move describes no rook travel, and inventing
    /// one would move a piece that should not move.
    ///
    /// A Chess960 castle names its rook in ``castlingRookSquare``; the rook
    /// still lands on the f- or d-file beside the king.
    public var castlingRookTravel: (from: Square, to: Square)? {
        guard isCastling else { return nil }
        let rank = to.rank
        switch to.file {
        case 6:  return (castlingRookSquare ?? Square(file: 7, rank: rank), Square(file: 5, rank: rank))
        case 2:  return (castlingRookSquare ?? Square(file: 0, rank: rank), Square(file: 3, rank: rank))
        default: return nil
        }
    }
}

public struct MoveRecord: Sendable {
    public let move: Move
    public let notation: String
    public let positionBefore: Position

    public init(move: Move, notation: String, positionBefore: Position) {
        self.move = move
        self.notation = notation
        self.positionBefore = positionBefore
    }
}

/// A label attached to a move.
///
/// Six of these are the PGN move suffixes — `!!`, `!`, `!?`, `?!`, `?`, `??` —
/// and round-trip through PGN via ``pgnSuffix`` and ``from(nag:)``. The other
/// four (`great`, `best`, `excellent`, `miss`) are game-review vocabulary with
/// no suffix in the standard: ``pgnSuffix`` is `nil` for them and they survive
/// export only inside a ``GameTreeSnapshot``.
///
/// Only the classification lives here. A glyph, a colour, a symbol name, or a
/// translated label are the caller's.
///
/// - Note: The two groups are not interchangeable, and a future major version
///   is likely to separate them. Match on ``pgnSuffix`` rather than on the case
///   set if you only want what PGN defines.
public enum MoveAnnotation: String, Equatable, Hashable, Sendable, CaseIterable {
    case brilliant = "!!"
    case great = "great"
    case best = "best"
    case excellent = "excellent"
    case good = "!"
    case interesting = "!?"
    case dubious = "?!"
    case miss = "miss"
    case mistake = "?"
    case blunder = "??"

    public var pgnSuffix: String? {
        switch self {
        case .brilliant, .good, .interesting, .dubious, .mistake, .blunder: rawValue
        case .great, .best, .excellent, .miss: nil
        }
    }

    public static func from(nag: Int) -> MoveAnnotation? {
        switch nag {
        case 1: .good
        case 2: .mistake
        case 3: .brilliant
        case 4: .blunder
        case 5: .interesting
        case 6: .dubious
        default: nil
        }
    }

    public static func extract(from san: String) -> (cleaned: String, annotation: MoveAnnotation?) {
        for a in [MoveAnnotation.brilliant, .blunder, .interesting, .dubious] {
            if san.hasSuffix(a.rawValue) {
                return (String(san.dropLast(a.rawValue.count)), a)
            }
        }
        for a in [MoveAnnotation.good, .mistake] {
            if san.hasSuffix(a.rawValue) {
                return (String(san.dropLast(a.rawValue.count)), a)
            }
        }
        return (san, nil)
    }
}

/// Engine move-quality classification. The enum (logic) lives here; its
/// display name, SF Symbol, and tint are app-side presentation.
public enum MoveQuality: String, CaseIterable, Sendable {
    case best, excellent, good, inaccuracy, mistake, blunder
}

public enum GameState: Equatable, Sendable {
    case playing, check, checkmate, stalemate, draw, insufficientMaterial, repetition

    public var isGameOver: Bool {
        switch self {
        case .checkmate, .stalemate, .draw, .insufficientMaterial, .repetition: true
        case .playing, .check: false
        }
    }
}

public struct Position: Equatable, Sendable {
    public var board: [Piece?]
    public var activeColor: PieceColor
    public var castlingRights: CastlingRights
    public var enPassantTarget: Square?
    public var halfmoveClock: Int
    public var fullmoveNumber: Int
    public var whiteKingSquare = Square(file: 4, rank: 0)
    public var blackKingSquare = Square(file: 4, rank: 7)
    /// The rules this position is played under. Standard unless set, read
    /// by ``init(fen:variant:)`` with ``ChessVariant/chess960``, or made by
    /// ``chess960(startPosition:)``. It decides
    /// how castling is generated and written; ``fen`` and ``positionKey`` do
    /// not carry it, so pass it back to ``init(fen:variant:)`` when restoring.
    public var variant: ChessVariant = .standard

    public init() {
        board = Array(repeating: nil, count: 64)
        activeColor = .white
        castlingRights = CastlingRights()
        enPassantTarget = nil
        halfmoveClock = 0
        fullmoveNumber = 1
    }

    public subscript(square: Square) -> Piece? {
        get {
            guard square.isValid else { return nil }
            return board[square.index]
        }
        set {
            guard square.isValid else { return }
            let previous = board[square.index]
            board[square.index] = newValue
            // Setup editors use the subscript too. Keep the king cache valid
            // regardless of whether a drag clears its source or fills its target
            // first; move generation also relies on these squares.
            if let piece = newValue, piece.type == .king {
                if piece.color == .white { whiteKingSquare = square }
                else { blackKingSquare = square }
            }
            if let previous, previous.type == .king,
               newValue != previous {
                let cached = previous.color == .white ? whiteKingSquare : blackKingSquare
                if cached == square {
                    let remaining = board.firstIndex(of: previous).map(Square.fromIndex)
                        ?? Square(file: 4, rank: previous.color == .white ? 0 : 7)
                    if previous.color == .white { whiteKingSquare = remaining }
                    else { blackKingSquare = remaining }
                }
            }
        }
    }

    /// The first four FEN fields — placement, side to move, castling, en-passant
    /// — i.e. everything that defines position identity. `fen` appends the two
    /// counters; `positionKey` stops here. Shared so `positionKey` builds the key
    /// directly instead of formatting the whole FEN and splitting it back apart.
    private func appendPositionFields(to result: inout String, shredder: Bool = false) {
        for rank in stride(from: 7, through: 0, by: -1) {
            if rank < 7 { result += "/" }
            var empty = 0
            for file in 0..<8 {
                if let piece = board[rank * 8 + file] {
                    if empty > 0 { result += "\(empty)"; empty = 0 }
                    result += piece.fenChar
                } else {
                    empty += 1
                }
            }
            if empty > 0 { result += "\(empty)" }
        }

        result += " "
        result += activeColor == .white ? "w" : "b"
        result += " "

        appendCastlingField(to: &result, shredder: shredder)

        result += " "
        result += enPassantTarget?.algebraic ?? "-"
    }

    /// The castling field. Standard positions write `KQkq` exactly as they
    /// always have. Chess960 positions write X-FEN: `K`/`Q` (`k`/`q`) when the
    /// castling rook is the outermost rook on that side of the king, which is
    /// what a reader of `K` assumes, and the rook's file letter otherwise
    /// (upper case for White). Shredder-FEN writes the file letter always.
    private func appendCastlingField(to result: inout String, shredder: Bool) {
        if variant == .standard && !shredder {
            var hasCastling = false
            if castlingRights.whiteKingside { result += "K"; hasCastling = true }
            if castlingRights.whiteQueenside { result += "Q"; hasCastling = true }
            if castlingRights.blackKingside { result += "k"; hasCastling = true }
            if castlingRights.blackQueenside { result += "q"; hasCastling = true }
            if !hasCastling { result += "-" }
            return
        }
        var hasCastling = false
        for (color, kingside, letter) in [(PieceColor.white, true, "K"), (.white, false, "Q"),
                                          (.black, true, "k"), (.black, false, "q")] {
            guard let file = castlingRights.rookFile(for: color, kingside: kingside) else { continue }
            hasCastling = true
            if !shredder && outermostRookFile(for: color, kingside: kingside) == file {
                result += letter
            } else {
                let fileLetter = String(Square(file: file, rank: 0).fileChar)
                result += color == .white ? fileLetter.uppercased() : fileLetter
            }
        }
        if !hasCastling { result += "-" }
    }

    /// The file of `color`'s king when it stands on its back rank.
    func homeKingFile(_ color: PieceColor) -> Int? {
        let square = color == .white ? whiteKingSquare : blackKingSquare
        guard square.rank == (color == .white ? 0 : 7),
              self[square] == Piece(type: .king, color: color) else { return nil }
        return square.file
    }

    /// The rook an X-FEN `K` or `Q` names: `color`'s rook on its back rank
    /// nearest the corner on that side of the king (the whole rank when the
    /// king is not on it).
    private func outermostRookFile(for color: PieceColor, kingside: Bool) -> Int? {
        let rank = color == .white ? 0 : 7
        let kingFile = homeKingFile(color)
        let files: [Int] = kingside
            ? Array(stride(from: 7, to: kingFile ?? -1, by: -1))
            : Array(stride(from: 0, to: kingFile ?? 8, by: 1))
        return files.first { self[Square(file: $0, rank: rank)] == Piece(type: .rook, color: color) }
    }

    /// The FEN with a Shredder-FEN castling field: each right as its rook's
    /// file letter (`HAha` for the standard start). Engines in `UCI_Chess960`
    /// mode read it, as they read ``fen``. Read it back with
    /// ``init(fen:variant:)`` and ``ChessVariant/chess960``; ``init(fen:)``
    /// rejects it.
    public var shredderFEN: String {
        var result = ""
        result.reserveCapacity(80)
        appendPositionFields(to: &result, shredder: true)
        result += " \(halfmoveClock) \(fullmoveNumber)"
        return result
    }

    public var fen: String {
        var result = ""
        result.reserveCapacity(80)
        appendPositionFields(to: &result)
        result += " \(halfmoveClock) \(fullmoveNumber)"
        return result
    }

    public var positionKey: String {
        var result = ""
        result.reserveCapacity(72)
        appendPositionFields(to: &result)
        return result
    }

    /// Position identity for the threefold-repetition rule.
    ///
    /// FEN records an en-passant target after every double pawn push, even when
    /// no legal en-passant capture exists. Such a target does *not* distinguish
    /// positions for repetition: the legal moves available to both players are
    /// unchanged. ``positionKey`` deliberately preserves raw FEN metadata for
    /// persistence/opening-book callers; this key removes only a non-actionable
    /// en-passant target and is the key game-history code should use.
    public var repetitionKey: String {
        guard enPassantTarget != nil else { return positionKey }

        var normalized = self
        if capturableEnPassantTarget == nil
            || !MoveGenerator.legalMoves(for: self).contains(where: \.isEnPassant) {
            normalized.enPassantTarget = nil
        }
        return normalized.positionKey
    }

    /// Reads a FEN as a standard position. The castling field must be `-` or
    /// letters from `KQkq`; a field naming rook files (Shredder-FEN `HAha`, or
    /// an X-FEN file letter) is rejected. A Chess960 FEN is read only through
    /// ``init(fen:variant:)`` with ``ChessVariant/chess960``.
    public init?(fen: String) {
        self.init(fen: fen, variant: .standard)
    }

    /// Reads a FEN under `variant`. With ``ChessVariant/chess960`` a `K`/`Q`
    /// castling letter names the outermost rook on that side of the king
    /// (X-FEN), and file letters (`A`–`H`, `a`–`h`) name the rook directly
    /// (Shredder-FEN). With ``ChessVariant/standard`` this is ``init(fen:)``:
    /// file letters are rejected, so 960 is never inferred from a FEN.
    public init?(fen: String, variant: ChessVariant) {
        let parts = fen.split(whereSeparator: \.isWhitespace)
        // Accept either a complete six-field FEN or the four-field prefix
        // `positionKey` produces (placement, side, castling, en passant). A
        // five-field or overlong value is neither representation, and
        // accepting it would mean silently defaulting the clock fields.
        guard parts.count == 4 || parts.count == 6 else { return nil }

        self.init()

        // Keep ignoring empty rank segments, including a trailing slash, so
        // previously accepted stored positions can still be restored.
        let ranks = parts[0].split(separator: "/")
        guard ranks.count == 8 else { return nil }

        for (rankIndex, rankStr) in ranks.enumerated() {
            let rank = 7 - rankIndex
            var file = 0
            for ch in rankStr {
                if let ascii = ch.asciiValue, (49...56).contains(ascii) {
                    file += Int(ascii - 48)
                    guard file <= 8 else { return nil }
                } else {
                    let color: PieceColor = ch.isUppercase ? .white : .black
                    let pieceType: PieceType?
                    switch ch.lowercased() {
                    case "k": pieceType = .king
                    case "q": pieceType = .queen
                    case "r": pieceType = .rook
                    case "b": pieceType = .bishop
                    case "n": pieceType = .knight
                    case "p": pieceType = .pawn
                    default: pieceType = nil
                    }
                    guard let type = pieceType, file < 8 else { return nil }
                    self[Square(file: file, rank: rank)] = Piece(type: type, color: color)
                    file += 1
                }
            }
            guard file == 8 else { return nil }
        }

        switch parts[1] {
        case "w": activeColor = .white
        case "b": activeColor = .black
        default: return nil
        }

        let castling = String(parts[2])
        self.variant = variant
        if self.variant == .standard {
            if castling != "-" {
                let rights = Set(castling)
                guard !castling.isEmpty,
                      rights.isSubset(of: Set("KQkq")),
                      rights.count == castling.count
                else { return nil }
            }
            castlingRights = CastlingRights(
                whiteKingside: castling.contains("K"),
                whiteQueenside: castling.contains("Q"),
                blackKingside: castling.contains("k"),
                blackQueenside: castling.contains("q")
            )
        } else {
            castlingRights = .none
            if castling != "-" {
                for ch in castling {
                    let color: PieceColor = ch.isUppercase ? .white : .black
                    let kingside: Bool
                    let file: Int
                    switch ch {
                    case "K", "Q", "k", "q":
                        kingside = ch == "K" || ch == "k"
                        // A right with no rook to name stays on its corner, as
                        // a standard FEN's would; generation checks the rook.
                        file = outermostRookFile(for: color, kingside: kingside) ?? (kingside ? 7 : 0)
                    case "A"..."H", "a"..."h":
                        guard let ascii = ch.lowercased().first?.asciiValue else { return nil }
                        file = Int(ascii) - 97
                        let kingFile = homeKingFile(color) ?? 4
                        guard file != kingFile else { return nil }
                        kingside = file > kingFile
                    default:
                        return nil
                    }
                    // One right per side and colour: "KH", "AQ" or "KK" is two.
                    guard castlingRights.rookFile(for: color, kingside: kingside) == nil else { return nil }
                    castlingRights.setRookFile(file, for: color, kingside: kingside)
                }
            }
        }

        if parts[3] != "-" {
            guard let target = Square(algebraic: String(parts[3])),
                  target.rank == (activeColor == .white ? 5 : 2)
            else { return nil }
            // Honor the EP target only when it is empty and the enemy pawn that
            // would be captured is present on its double-push destination.
            // Otherwise move generation could emit an illegal en-passant capture.
            // Drop the stale field while retaining the rest of the position.
            let capturedRank = activeColor == .white ? target.rank - 1 : target.rank + 1
            let mover: PieceColor = activeColor == .white ? .black : .white
            if self[target] == nil, self[Square(file: target.file, rank: capturedRank)] == Piece(type: .pawn, color: mover) {
                enPassantTarget = target
            }
        }

        if parts.count == 6 {
            guard let hmc = Int(parts[4]), hmc >= 0,
                  let fmn = Int(parts[5]), fmn >= 1
            else { return nil }
            halfmoveClock = hmc
            fullmoveNumber = fmn
        }

        for i in 0..<64 {
            if let piece = board[i], piece.type == .king {
                let sq = Square.fromIndex(i)
                if piece.color == .white { whiteKingSquare = sq }
                else { blackKingSquare = sq }
            }
        }
    }

    public static func initial() -> Position {
        var pos = Position()

        for file in 0..<8 {
            pos[Square(file: file, rank: 1)] = Piece(type: .pawn, color: .white)
            pos[Square(file: file, rank: 6)] = Piece(type: .pawn, color: .black)
        }

        let backRank: [PieceType] = [.rook, .knight, .bishop, .queen, .king, .bishop, .knight, .rook]
        for (file, type) in backRank.enumerated() {
            pos[Square(file: file, rank: 0)] = Piece(type: type, color: .white)
            pos[Square(file: file, rank: 7)] = Piece(type: type, color: .black)
        }

        return pos
    }

    /// Chess960 start position `number` (0…959) in the standard Scharnagl
    /// numbering, with every castling right; `nil` outside that range.
    /// Number 518 is the standard setup, played under Chess960 castling rules.
    public static func chess960(startPosition number: Int) -> Position? {
        guard (0..<960).contains(number) else { return nil }
        var rank: [PieceType?] = Array(repeating: nil, count: 8)
        var n = number
        rank[2 * (n % 4) + 1] = .bishop; n /= 4      // light-squared bishop: b, d, f, h
        rank[2 * (n % 4)] = .bishop; n /= 4          // dark-squared bishop: a, c, e, g
        func place(_ type: PieceType, onEmpty index: Int) {
            let file = rank.indices.filter { rank[$0] == nil }[index]
            rank[file] = type
        }
        place(.queen, onEmpty: n % 6); n /= 6
        let knights = [(0, 1), (0, 2), (0, 3), (0, 4), (1, 2), (1, 3), (1, 4), (2, 3), (2, 4), (3, 4)][n]
        place(.knight, onEmpty: knights.1)           // the later one first, so the earlier index holds
        place(.knight, onEmpty: knights.0)
        place(.rook, onEmpty: 0)
        place(.king, onEmpty: 0)
        place(.rook, onEmpty: 0)

        var pos = Position()
        pos.variant = .chess960
        for (file, type) in rank.enumerated() {
            guard let type else { return nil }
            pos[Square(file: file, rank: 0)] = Piece(type: type, color: .white)
            pos[Square(file: file, rank: 7)] = Piece(type: type, color: .black)
            pos[Square(file: file, rank: 1)] = Piece(type: .pawn, color: .white)
            pos[Square(file: file, rank: 6)] = Piece(type: .pawn, color: .black)
        }
        let rooks = rank.indices.filter { rank[$0] == .rook }
        pos.castlingRights = CastlingRights(
            whiteKingsideRookFile: rooks[1], whiteQueensideRookFile: rooks[0],
            blackKingsideRookFile: rooks[1], blackQueensideRookFile: rooks[0]
        )
        return pos
    }

    /// The FEN with its metadata fields made consistent with the piece
    /// placement.
    ///
    /// FEN lets the metadata fields contradict the board, and `Position` does
    /// not stop you: a position can claim kingside castling rights with no
    /// rook on h1, or an en-passant target square with no pawn that could have
    /// just double-stepped to create it. Both are representable and both are
    /// nonsense. This accessor zeroes out:
    ///
    ///   - Castling rights not backed by the placement — the king on its home
    ///     square **and** the matching rook on a1/h1/a8/h8.
    ///   - An en-passant target with no double-stepped pawn beside it.
    ///
    /// Use it wherever a FEN leaves this library for a parser you do not
    /// control. Engines are entitled to assume the two halves of a FEN agree,
    /// and several enforce it: Stockfish, for one, asserts (`assert(is_ok(s))`)
    /// and aborts the whole process rather than returning an error — it walks
    /// the board looking for the rook a side claims to be able to castle with,
    /// and runs the search index off the end of the board when it is not
    /// there.
    public var consistentFEN: String {
        var sanitized = self
        sanitized.castlingRights = sanitizedCastlingRights
        sanitized.enPassantTarget = sanitizedEnPassantTarget
        return sanitized.fen
    }

    /// The castling rights the placement can support: each right survives only
    /// while its king and rook stand on their start squares. In standard
    /// chess that is the king on e1/e8 and the rook in the corner; in Chess960
    /// the king anywhere on its back rank and the named rook on that side of it.
    var sanitizedCastlingRights: CastlingRights {
        var kept = CastlingRights.none
        for color in [PieceColor.white, .black] {
            for kingside in [true, false] {
                guard let file = castlingRights.rookFile(for: color, kingside: kingside) else { continue }
                let rank = color == .white ? 0 : 7
                if variant == .standard {
                    guard self[Square(file: 4, rank: rank)] == Piece(type: .king, color: color),
                          file == (kingside ? 7 : 0) else { continue }
                } else {
                    guard let kingFile = homeKingFile(color),
                          kingside ? file > kingFile : file < kingFile else { continue }
                }
                let rook = Square(file: file, rank: rank)
                guard self[rook] == Piece(type: .rook, color: color) else { continue }
                kept.setRookFile(file, for: color, kingside: kingside)
            }
        }
        return kept
    }

    private var sanitizedEnPassantTarget: Square? {
        guard let target = enPassantTarget else { return nil }
        // After white's double pawn push, target is on rank 3 (0-indexed
        // 2) and the pawn that moved is on rank 4 (0-indexed 3). The
        // reverse for black. Anything else is structurally invalid.
        let expectedPawnRank: Int
        let pawnColor: PieceColor
        switch target.rank {
        case 2: expectedPawnRank = 3; pawnColor = .white
        case 5: expectedPawnRank = 4; pawnColor = .black
        default: return nil
        }
        let pawnSquare = Square(file: target.file, rank: expectedPawnRank)
        guard self[pawnSquare] == Piece(type: .pawn, color: pawnColor) else { return nil }
        return target
    }

    /// The en-passant target only when a capture is genuinely available —
    /// a pawn of the side to move sits beside the pawn that just
    /// double-pushed. This is the X-FEN / Polyglot "real en passant" rule.
    /// Raw FEN records an EP square after *every* double push even when no
    /// pawn can take it; that phantom target makes an otherwise-identical
    /// position reached by a transposing double push (e.g. 1.d4 e6 2.c4 d5)
    /// miss the opening entry that the canonical order (1.d4 d5 2.c4 e6 —
    /// Queen's Gambit Declined, keyed with no EP) is stored under. Key by this
    /// rather than by the raw target wherever transpositions must collide.
    public var capturableEnPassantTarget: Square? {
        guard let target = enPassantTarget else { return nil }
        // target rank 2 (3rd rank): White double-pushed, Black to capture.
        // target rank 5 (6th rank): Black double-pushed, White to capture.
        let capturingRank: Int
        let capturingColor: PieceColor
        switch target.rank {
        case 2: capturingRank = 3; capturingColor = .black
        case 5: capturingRank = 4; capturingColor = .white
        default: return nil
        }
        guard activeColor == capturingColor else { return nil }
        for df in [-1, 1] {
            let file = target.file + df
            guard (0..<8).contains(file) else { continue }
            if self[Square(file: file, rank: capturingRank)] == Piece(type: .pawn, color: capturingColor) {
                return target
            }
        }
        return nil
    }

    /// Whether `color` retains material that could deliver checkmate.
    ///
    /// THIS IS THE UNILATERAL QUESTION, and it is not the same one
    /// ``hasInsufficientMaterial`` answers. That property asks whether NEITHER
    /// side can mate — a dead position — and so returns `false` the moment any
    /// pawn, rook or queen is on the board, whichever colour owns it. This asks
    /// whether ONE named side could mate, which is what a flag fall needs:
    /// FIDE 6.9 draws the game when the player who did not run out of time
    /// cannot checkmate.
    ///
    /// WHICH DEFINITION, because the rulebook and every chess server disagree.
    /// FIDE 6.9 says the opponent must be unable to mate "by any possible
    /// series of legal moves". ANY series includes the flagged player
    /// cooperating, so the literal test is whether a HELPMATE exists — and
    /// under it K+N against K+P is a win on time, because the defender's own
    /// pawn can be walked into blocking its king.
    ///
    /// This implements the COMMON CONVENTION instead — the one Lichess,
    /// chess.com and most engines use: judge the would-be winner's material
    /// alone. Chosen deliberately: it is what players arriving from those
    /// servers expect, the literal reading needs a helpmate search rather than
    /// a material count, and the two agree on every position anyone reaches by
    /// accident. A reader checking this against FIDE 6.9 will find it diverges;
    /// that divergence IS the decision and should not be "corrected" without
    /// re-making it.
    ///
    /// A lone minor cannot mate. Two minors can (K+B+N mates, and while K+N+N
    /// cannot FORCE mate, a mate position exists, which is what a material test
    /// asks). A pawn can promote, so it counts.
    public func hasMatingMaterial(for color: PieceColor) -> Bool {
        var minors = 0
        for square in board {
            guard let piece = square, piece.color == color else { continue }
            switch piece.type {
            case .pawn, .rook, .queen:
                return true
            case .knight, .bishop:
                minors += 1
                if minors >= 2 { return true }
            case .king:
                continue
            }
        }
        return false
    }

    public var hasInsufficientMaterial: Bool {
        var whiteKnights = 0, whiteBishops = 0
        var blackKnights = 0, blackBishops = 0
        var bishopsOnLight = false, bishopsOnDark = false

        for i in 0..<64 {
            guard let piece = board[i] else { continue }
            switch piece.type {
            case .pawn, .rook, .queen:
                return false
            case .knight:
                if piece.color == .white { whiteKnights += 1 } else { blackKnights += 1 }
            case .bishop:
                let sq = Square.fromIndex(i)
                let isLight = (sq.file + sq.rank) % 2 == 1
                if piece.color == .white { whiteBishops += 1 } else { blackBishops += 1 }
                if isLight { bishopsOnLight = true } else { bishopsOnDark = true }
            case .king:
                break
            }
        }

        let whiteMinors = whiteKnights + whiteBishops
        let blackMinors = blackKnights + blackBishops

        // K vs K
        if whiteMinors == 0 && blackMinors == 0 { return true }
        // K+minor vs K
        if whiteMinors == 0 && blackMinors == 1 { return true }
        if whiteMinors == 1 && blackMinors == 0 { return true }
        // Bishops confined to one square color cannot mate either king.
        if whiteKnights == 0 && blackKnights == 0 && !(bishopsOnLight && bishopsOnDark) {
            return true
        }
        return false
    }
}
