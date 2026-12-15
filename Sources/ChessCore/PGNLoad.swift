import Foundation

/// A PGN game's move tree as a flat `Sendable` value. Nodes name their parent
/// by index and list their children in order, main line first, like
/// ``GameTreeSnapshot``. ``makeGame()`` and ``gameTreeSnapshot()`` project it.
public struct PGNTree: Sendable {
    public struct Node: Sendable {
        public let parentIndex: Int?
        /// Indexes of the following moves, main line first.
        public internal(set) var children: [Int] = []
        public let move: Move
        public let notation: String
        public let positionBefore: Position
        public let positionAfter: Position
        /// Zero-based ply relative to the tree's start position.
        public let plyIndex: Int
        public internal(set) var annotation: MoveAnnotation?
        public internal(set) var comment: String?
        public internal(set) var engineEval: String?
        public internal(set) var engineBestMoveUCI: String?
        public internal(set) var clockSeconds: TimeInterval?

        mutating func absorb(comment parsed: (eval: String?, bestMove: String?, comment: String?, clockSeconds: TimeInterval?)) {
            if let eval = parsed.eval { engineEval = eval }
            if let best = parsed.bestMove {
                engineBestMoveUCI = UCIParser.sanToUCI(best, in: positionBefore) ?? best
            }
            if let clock = parsed.clockSeconds { clockSeconds = clock }
            if let user = parsed.comment {
                comment = comment.map { $0 + " " + user } ?? user
            }
        }
    }

    public let startPosition: Position
    public internal(set) var nodes: [Node] = []
    /// Indexes of the first moves, main line first.
    public internal(set) var rootChildren: [Int] = []
    /// What a live game's `treeMutationCount` reads after this load.
    var loadMutationCount = 0

    init(startPosition: Position) {
        self.startPosition = startPosition
    }

    /// Node indexes along the first-child chain.
    public var mainLine: [Int] {
        var line: [Int] = []
        var next = rootChildren.first
        while let index = next {
            line.append(index)
            next = nodes[index].children.first
        }
        return line
    }

    mutating func append(move: Move, notation: String, positionBefore: Position, parent: Int?,
                         plyIndex: Int, annotation: MoveAnnotation?) -> Int {
        var after = positionBefore
        MoveGenerator.applyMoveUnchecked(&after, move)
        let index = nodes.count
        nodes.append(Node(parentIndex: parent, move: move, notation: notation, positionBefore: positionBefore,
                          positionAfter: after, plyIndex: plyIndex, annotation: annotation))
        if let parent { nodes[parent].children.append(index) } else { rootChildren.append(index) }
        return index
    }

    /// Whether the exporter would truncate a variation of this tree.
    var exceedsExportVariationDepth: Bool {
        var pending: [([Int], Int)] = [(rootChildren, 0)]
        while let (children, depth) = pending.popLast() {
            if children.count > 1 {
                if depth + 1 >= PGNExporter.maxVariationDepth { return true }
                for node in children.dropFirst() { pending.append(([node], depth + 1)) }
            }
            if let first = children.first { pending.append((nodes[first].children, depth)) }
        }
        return false
    }

    /// A live game holding this tree, positioned at the end of its main line.
    public func makeGame() -> Game {
        makeGameAndNodes().game
    }

    func makeGameAndNodes() -> (game: Game, nodes: [MoveNode]) {
        var built: [MoveNode] = []
        built.reserveCapacity(nodes.count)
        for record in nodes {
            let node = MoveNode(move: record.move, notation: record.notation, positionBefore: record.positionBefore,
                                parent: record.parentIndex.map { built[$0] }, plyIndex: record.plyIndex,
                                annotation: record.annotation, comment: record.comment)
            node.engineEval = record.engineEval
            node.engineBestMoveUCI = record.engineBestMoveUCI
            node.clockSeconds = record.clockSeconds
            built.append(node)
        }
        for (index, record) in nodes.enumerated() where !record.children.isEmpty {
            built[index].children = record.children.map { built[$0] }
        }
        let game = Game()
        game.adoptLoadedTree(start: startPosition, roots: rootChildren.map { built[$0] },
                             current: mainLine.last.map { built[$0] }, treeMutations: loadMutationCount)
        return (game, built)
    }

    /// The tree as ``GameTreeSnapshot(capturing:maximumNodes:)`` would capture
    /// ``makeGame()``, without building the live game.
    public func gameTreeSnapshot() throws -> GameTreeSnapshot {
        var records: [GameTreeSnapshot.Node] = []
        records.reserveCapacity(min(nodes.count, PGNParser.maximumMoveTreeNodes))
        var pending = rootChildren.reversed().map { (node: $0, parent: Optional<Int>.none) }
        let current = mainLine.last
        var currentIndex: Int?
        while let item = pending.popLast() {
            guard records.count < PGNParser.maximumMoveTreeNodes else {
                throw GameTreeSnapshotError.nodeLimitExceeded(maximumNodes: PGNParser.maximumMoveTreeNodes)
            }
            let node = nodes[item.node]
            let index = records.count
            if item.node == current { currentIndex = index }
            records.append(GameTreeSnapshot.Node(
                parentIndex: item.parent, moveUCI: node.move.uci, annotationRawValue: node.annotation?.rawValue,
                comment: node.comment, engineBestMoveUCI: node.engineBestMoveUCI, engineEval: node.engineEval,
                clockSecondsBitPattern: node.clockSeconds?.bitPattern))
            pending.append(contentsOf: node.children.reversed().map { (node: $0, parent: Optional(index)) })
        }
        return GameTreeSnapshot(startFEN: startPosition.fen, variant: startPosition.variant, loadedTags: nil, nodes: records, currentNodeIndex: currentIndex)
    }
}

/// What a storage caller needs to know before replacing the original movetext
/// with an export of the loaded tree. Node indexes refer to ``PGNTree/nodes``.
public struct PGNLoadReport: Sendable {
    /// Input diagnostics, preserved without adding non-fatal load notices.
    public let diagnostics: [PGNDiagnostic]
    /// Non-fatal observations from the input and replay of all branches.
    public let notices: [PGNLoadNotice]
    /// First recognized annotation written for each annotated node, in token order.
    /// The tree's annotation retains its existing last-wins behavior.
    public let firstAnnotationsByNodeIndex: [Int: MoveAnnotation]
    public let imputedMoves: [PGNImputedMove]
    public let droppedMoveTokens: [String]
    /// Text that the tree cannot safely carry through a rewrite.
    public let uncarriedText: [String]
    /// Subset of uncarriedText before the first non-comment token, in token order and raw token text.
    public let leadingComments: [String]
    /// Prose at variation heads attached to their branch point.
    public let headCommentsMovedToBranchPoint: Int
    public let hasUnterminatedBraceComment: Bool
    /// Whether the loaded main line differs from a replay of depth-zero tokens.
    public let mainLineDiffersFromSnapshot: Bool
    public let exceedsExportVariationDepth: Bool
    public let hasUnrecognizedSetupTag: Bool
    public let hasInconsistentMoveNumbers: Bool
    /// Order used by the tree builder. Depth-one variations always use standard placement.
    public let variationOrder: PGNVariationOrder
    /// Placement cannot safely be inferred, contradicts written numbers, or was not checked.
    public let hasUncertainVariationPlacement: Bool
    /// Records omitted from the input that produced this surviving game.
    public let oversizedRecordsSkipped: Int

    /// Whether rewriting loses no text that lacks a tree home.
    /// An annotation pass may still replace authored best moves, evals, or glyphs.
    /// Tags with names on one line and no double quote are preserved by the exporter.
    /// For a stored movetext row, use `tokenizeWithVariationDiagnostics`, not `parse(text).first`:
    /// parsing may split at a bracket-only line or skip an oversized record.
    public var canReplaceStoredText: Bool {
        uncarriedText.isEmpty && droppedMoveTokens.isEmpty && !hasUnterminatedBraceComment && !mainLineDiffersFromSnapshot
            && !exceedsExportVariationDepth && !hasUnrecognizedSetupTag && !hasInconsistentMoveNumbers && !hasUncertainVariationPlacement && imputedMoves.isEmpty && oversizedRecordsSkipped == 0
    }

    /// Whether rewriting is safe if the caller preserves the leading comments from the stored row.
    public var canReplaceStoredTextKeepingLeadingComments: Bool {
        uncarriedText.count == leadingComments.count && droppedMoveTokens.isEmpty && !hasUnterminatedBraceComment && !mainLineDiffersFromSnapshot
            && !exceedsExportVariationDepth && !hasUnrecognizedSetupTag && !hasInconsistentMoveNumbers && !hasUncertainVariationPlacement && imputedMoves.isEmpty && oversizedRecordsSkipped == 0
    }

    func withImputedMoves(_ imputed: [PGNImputedMove]) -> PGNLoadReport {
        PGNLoadReport(diagnostics: diagnostics, notices: notices, firstAnnotationsByNodeIndex: firstAnnotationsByNodeIndex,
                      imputedMoves: imputed, droppedMoveTokens: droppedMoveTokens, uncarriedText: uncarriedText,
                      leadingComments: leadingComments, headCommentsMovedToBranchPoint: headCommentsMovedToBranchPoint,
                      hasUnterminatedBraceComment: hasUnterminatedBraceComment,
                      mainLineDiffersFromSnapshot: mainLineDiffersFromSnapshot,
                      exceedsExportVariationDepth: exceedsExportVariationDepth,
                      hasUnrecognizedSetupTag: hasUnrecognizedSetupTag,
                      hasInconsistentMoveNumbers: hasInconsistentMoveNumbers, variationOrder: variationOrder,
                      hasUncertainVariationPlacement: hasUncertainVariationPlacement,
                      oversizedRecordsSkipped: oversizedRecordsSkipped)
    }
}

/// What ``PGNParser/load(_:options:)`` reads from one game.
public struct PGNLoadOptions: Sendable {
    /// Build the move tree. Off when only the main-line snapshot is wanted.
    public var buildsTree = true
    /// Whole-tree node budget, variations included. Exceeding it, or a value
    /// below one, fails the tree with ``PGNDiagnostic/moveTreeNodeLimitExceeded(maximumNodes:)``.
    public var maximumTreeNodes = PGNParser.maximumMoveTreeNodes
    /// Fail the tree with ``PGNDiagnostic/unparseableMainlineMove(san:plyIndex:)``
    /// at a main-line token it cannot play, instead of passing over it.
    ///
    /// With ``imputesUnreadableMainLineMoves`` the rejection applies after
    /// repair: a tree whose unreadable main-line tokens are all imputed loads,
    /// with each substitution in ``PGNLoadReport/imputedMoves``. When repair
    /// leaves any main-line token unplayable, the load fails with the
    /// diagnostic the written text gave, as without imputation.
    public var rejectsUnparseableMainLine = false
    /// Gather the ``PGNLoadReport``: what a rewrite of the stored text would lose.
    public var reportsLoss = true
    /// Opt in to conservative main-line repair (see ``PGNParser/load(_:options:)``).
    /// Applies to the tree and report; the snapshot reads the text as written.
    public var imputesUnreadableMainLineMoves = false
    /// Also replay the main line into a ``ParsedMainLine``, stopping after this
    /// many plies (`Int.max` for all). `nil` skips it.
    public var mainLinePliesLimit: Int?

    public init(buildsTree: Bool = true, maximumTreeNodes: Int = PGNParser.maximumMoveTreeNodes,
                rejectsUnparseableMainLine: Bool = false, reportsLoss: Bool = true,
                imputesUnreadableMainLineMoves: Bool = false, mainLinePliesLimit: Int? = nil) {
        self.buildsTree = buildsTree
        self.maximumTreeNodes = maximumTreeNodes
        self.rejectsUnparseableMainLine = rejectsUnparseableMainLine
        self.reportsLoss = reportsLoss
        self.imputesUnreadableMainLineMoves = imputesUnreadableMainLineMoves
        self.mainLinePliesLimit = mainLinePliesLimit
    }
}

/// Everything one load read from a game, from one pass over its tokens.
public struct PGNLoadResult: Sendable {
    /// The move tree; `nil` when not requested or when ``treeError`` is set.
    public let tree: PGNTree?
    /// Why the tree could not be built: an invalid FEN, the node budget, or
    /// (when rejecting) an unplayable main-line move.
    public let treeError: PGNDiagnostic?
    /// Loss and uncertainty facts for the tree; `nil` without a tree or when not requested.
    public let report: PGNLoadReport?
    /// The main-line snapshot, when requested.
    public let mainLine: ParsedMainLine?
}

extension PGNParser {

    /// Load one parsed game: the move tree, what rewriting its text would
    /// lose, and the main-line snapshot, read in a single pass over its tokens.
    ///
    /// The tree is lenient by default, so stored games stay openable: a
    /// main-line token that cannot be played is passed over and reported in
    /// ``PGNLoadReport/droppedMoveTokens``; set
    /// ``PGNLoadOptions/rejectsUnparseableMainLine`` to fail instead. Preserve
    /// the original text whenever the report indicates loss or uncertainty.
    ///
    /// With ``PGNLoadOptions/imputesUnreadableMainLineMoves``, an unreadable
    /// main-line token is replaced only if exactly one legal move permits every
    /// subsequent main-line move. Retain the original movetext: every
    /// substitution is reported, and legal continuation alone cannot establish
    /// the move that was actually played. An imputation is a reading for
    /// display, never to be stored. A stray well-formed move or a legally
    /// corrupted move can yield a wrong unique reading, for example
    /// `...19. Qd1 Qb3 20. Qb1 Nc3` with an extra Qd1.
    public static func load(_ pgnGame: PGNGame, options: PGNLoadOptions = PGNLoadOptions()) -> PGNLoadResult {
        let imputes = options.imputesUnreadableMainLineMoves && options.buildsTree
        var request = ReplayRequest(buildsTree: options.buildsTree, maximumTreeNodes: options.maximumTreeNodes,
                                    rejectsUnparseableMainLine: options.rejectsUnparseableMainLine,
                                    accounts: options.reportsLoss || imputes,
                                    snapshotPliesLimit: options.mainLinePliesLimit)
        var outcome = replay(pgnGame, request)
        let mainLine = outcome.snapshot.map {
            compatibleSnapshot($0, for: pgnGame, pliesLimit: options.mainLinePliesLimit ?? Int.max)
        }
        if imputes {
            request.snapshotPliesLimit = nil
            outcome = impute(pgnGame, first: outcome, request: request)
        }
        return PGNLoadResult(tree: outcome.tree, treeError: outcome.treeError,
                             report: options.reportsLoss ? outcome.report : nil, mainLine: mainLine)
    }

    /// The imputation search from where the written main line first fails,
    /// then one more pass over the repaired tokens. Whenever no repaired tree
    /// results, the first pass's outcome stands, so a requested tree is never
    /// missing without a ``PGNLoadResult/treeError``. A main line longer than
    /// ``PGNParser/maximumMoveTreeNodes`` is refused with that budget's error.
    private static func impute(_ pgnGame: PGNGame, first: ReplayOutcome, request: ReplayRequest) -> ReplayOutcome {
        // Only a rejected main-line move is an error repair can lift; an
        // invalid start or an exceeded node budget stands as the first pass found it.
        if first.tree == nil {
            guard case .unparseableMainlineMove? = first.treeError else { return first }
        }
        let input = replayInput(pgnGame)
        guard var position = startingPosition(for: input) else { return first }
        let flat = input.moveTokens.isEmpty
        var tokens = flat ? input.moves.map { PGNToken.move($0) } : input.moveTokens
        var indices: [Int] = []
        var depth = 0
        for (index, token) in tokens.enumerated() {
            switch token {
            case .variationStart: depth += 1
            case .variationEnd: depth = max(0, depth - 1)
            case .move(let san):
                if depth == 0 && !isReportNoise(san) {
                    indices.append(index)
                    if indices.count > maximumMoveTreeNodes {
                        // Too long to search: refused, as the tree it would build could not fit.
                        var refused = ReplayOutcome()
                        refused.treeError = .moveTreeNodeLimitExceeded(maximumNodes: maximumMoveTreeNodes)
                        return refused
                    }
                }
            default: break
            }
        }
        // From the same start, every move before the written main line's first
        // failure replays as it did in the load pass, and with no failure
        // nothing can be imputed.
        var resume = 0
        if let written = first.writtenMainLine, written.start == position {
            guard let failure = written.failure else { return first.withReport(first.report?.withImputedMoves([])) }
            resume = written.moves.count
            position = failure.position
        }
        PGNReplayCounter.record(.imputation)
        var imputed: [PGNImputedMove] = []
        var ply = resume
        for (offset, index) in indices.enumerated().dropFirst(resume) {
            guard case .move(let san) = tokens[index] else { continue }
            let legal = MoveGenerator.legalMoves(for: position)
            if let move = parseMove(readableMoveWord(san).san, in: position, legalMoves: legal) {
                MoveGenerator.applyMoveUnchecked(&position, move)
                ply += 1
                continue
            }
            let cleaned = MoveAnnotation.extract(from: san).cleaned
            guard (2...7).contains(cleaned.count), hasImputationShape(cleaned), let last = cleaned.last,
                  ("1"..."8").contains(String(last)), indices.count - offset - 1 >= 2 else { break }
            func tailReplays(_ start: Position) -> Bool {
                var trial = start
                for following in indices.dropFirst(offset + 1) {
                    guard case .move(let next) = tokens[following],
                          let move = parseMoveWord(next, in: trial) else { return false }
                    MoveGenerator.applyMoveUnchecked(&trial, move)
                }
                return true
            }
            guard !tailReplays(position) else { break }
            var survivors: [Move] = []
            for candidate in legal {
                var trial = position
                MoveGenerator.applyMoveUnchecked(&trial, candidate)
                if tailReplays(trial) { survivors.append(candidate) }
                if survivors.count > 1 { break }
            }
            if survivors.count == 1, let move = survivors.first {
                let notation = MoveGenerator.algebraicNotation(for: move, in: position, legalMoves: legal)
                tokens[index] = .move(notation)
                imputed.append(PGNImputedMove(originalToken: san, notation: notation, plyIndex: ply))
                MoveGenerator.applyMoveUnchecked(&position, move)
                ply += 1
            } else {
                // Without a unique replacement, later plies have no reliable board.
                break
            }
        }
        guard !imputed.isEmpty else { return first.withReport(first.report?.withImputedMoves([])) }
        var repaired = input
        if flat {
            repaired.moves = tokens.compactMap { if case .move(let san) = $0 { return san }; return nil }
        } else {
            repaired.moveTokens = tokens
        }
        let second = replay(repaired, request)
        guard second.tree != nil, let report = second.report,
              report.droppedMoveTokens.isEmpty && !report.mainLineDiffersFromSnapshot else { return first }
        return second.withReport(report.withImputedMoves(imputed))
    }
}

extension PGNParser.ReplayOutcome {
    func withReport(_ report: PGNLoadReport?) -> Self {
        var copy = self
        copy.report = report
        return copy
    }
}
