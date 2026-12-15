import Foundation

// The one PGN replay (Fianchetto-c0bfw). A single walk of a game's tokens
// carries every reading a load asks for: the move tree (and, for nested
// variations, the tree under the older placement), the two placement frame
// stacks that choose between them, the depth-zero reading behind
// `mainLineDiffersFromSnapshot` and imputation, and the main-line snapshot.
// Each reading keeps its own 0.17.1 rules; they share legal-move generation and
// move parsing through `PGNMoveResolver`, so a position reached by several
// readings is generated once.

/// Legal moves and parsed words for the positions the readings stand on at
/// the current token. Reset before every token.
struct PGNMoveResolver {
    private var positions: [Position] = []
    private var legal: [[Move]] = []
    // Parsed words as parallel arrays, so a reset keeps their storage.
    private var parsedSlots: [Int] = []
    private var parsedWords: [String] = []
    private var parsedMoves: [Move?] = []

    mutating func reset() {
        positions.removeAll(keepingCapacity: true)
        legal.removeAll(keepingCapacity: true)
        parsedSlots.removeAll(keepingCapacity: true)
        parsedWords.removeAll(keepingCapacity: true)
        parsedMoves.removeAll(keepingCapacity: true)
    }

    private mutating func slot(_ position: Position) -> Int {
        if let index = positions.firstIndex(of: position) { return index }
        positions.append(position)
        legal.append(MoveGenerator.legalMoves(for: position))
        return positions.count - 1
    }

    mutating func legalMoves(at position: Position) -> [Move] {
        legal[slot(position)]
    }

    /// `PGNParser.parseMove(san, in: position)`, generated and parsed once.
    mutating func parse(_ san: String, at position: Position) -> Move? {
        let slot = slot(position)
        for index in parsedWords.indices where parsedSlots[index] == slot && parsedWords[index] == san {
            return parsedMoves[index]
        }
        let move = PGNParser.parseMove(san, in: position, legalMoves: legal[slot])
        parsedSlots.append(slot)
        parsedWords.append(san)
        parsedMoves.append(move)
        return move
    }
}

// MARK: - Tree readings

/// Builds the tree from complete movetext tokens (variations, comments, NAGs).
struct PGNTreeBuilder {
    let order: PGNVariationOrder
    let nestedMoves: Set<Int>
    let maximumNodes: Int
    let rejectsUnparseableMainLine: Bool
    let accounts: Bool
    var tree: PGNTree
    var error: PGNDiagnostic?
    var facts: PGNLoadFacts

    private var nodeStack: [Int?] = [nil]
    // Parallel to `nodeStack`: the frame's next move continues a line whose
    // alternatives were read first.
    private var continuationIsPending = [false]
    private var frameHasMove = [false]
    private var materializedNodeCount = 0
    // Open parentheses in the variation being abandoned, its own included.
    // Its own close still reaches the switch, to pop its frame.
    private var abandonedDepth = 0
    private var skippedDepth = 0
    private var sawNonComment = false

    init(order: PGNVariationOrder, nestedMoves: Set<Int>, start: Position, maximumNodes: Int,
         rejectsUnparseableMainLine: Bool, accounts: Bool, notices: [PGNLoadNotice]) {
        self.order = order
        self.nestedMoves = nestedMoves
        self.maximumNodes = maximumNodes
        self.rejectsUnparseableMainLine = rejectsUnparseableMainLine
        self.accounts = accounts
        tree = PGNTree(startPosition: start)
        facts = PGNLoadFacts(notices: notices)
    }

    var isActive: Bool { error == nil }

    private static let glyphWords: Set<String> = ["=", "+=", "=+", "+/=", "=/+", "+/-", "-/+", "+-", "-+", "∞", "±", "∓", "⩲", "⩱", "□", "N", "D"]

    mutating func step(_ token: PGNToken, at tokenIndex: Int, resolver: inout PGNMoveResolver) {
        guard error == nil else { return }
        if case .comment = token {} else { sawNonComment = true }
        if skippedDepth > 0 {
            if case .move(let san) = token, !PGNParser.isReportNoise(san) { facts.dropped.append(san) }
            if case .variationStart = token { skippedDepth += 1 }
            if case .variationEnd = token { skippedDepth -= 1 }
            return
        }
        if abandonedDepth > 0 {
            switch token {
            case .comment(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: facts.uncarried.append(text)
            case .nag(let n): facts.uncarried.append("$\(n)")
            case .move(let san) where PGNParser.isReportNoise(san): facts.uncarried.append(san)
            default: break
            }
            if case .move(let san) = token, !PGNParser.isReportNoise(san) { facts.dropped.append(san) }
            if case .variationStart = token { abandonedDepth += 1 }
            if case .variationEnd = token { abandonedDepth -= 1 }
            if abandonedDepth > 0 { return }
        }
        let top = nodeStack.count - 1
        switch token {
        case .move(let san):
            if PGNParser.isReportNoise(san) {
                let (cleanedSan, annotation) = MoveAnnotation.extract(from: san)
                if Self.glyphWords.contains(san) || (cleanedSan.isEmpty && annotation != nil)
                    || (nodeStack.count > 1 && !san.isEmpty && san.allSatisfy { $0.isASCII && $0.isNumber })
                    || PGNParser.isNumberedEllipsis(san) { facts.uncarried.append(san) }
                return
            }
            let word = PGNParser.readableMoveWord(san)
            let (cleanedSan, writtenAnnotation) = MoveAnnotation.extract(from: word.san)
            let annotation = writtenAnnotation ?? word.nag.flatMap(MoveAnnotation.from(nag:))
            let parent = nodeStack[top]
            let currentPos = parent.map { tree.nodes[$0].positionAfter } ?? tree.startPosition
            guard let move = resolver.parse(cleanedSan, at: currentPos) else {
                facts.dropped.append(san)
                // The rest of a variation depends on the move it could not
                // read, so replaying it would invent a line.
                if nodeStack.count > 1 {
                    abandonedDepth = 1
                } else if rejectsUnparseableMainLine {
                    error = .unparseableMainlineMove(san: cleanedSan, plyIndex: (parent.map { tree.nodes[$0].plyIndex } ?? -1) + 1)
                }
                return
            }
            if word.altered || PGNParser.isInferredPawnCapture(cleanedSan, move, includingPawnPrefix: false) { facts.uncarried.append(san) }
            let siblings = parent.map { tree.nodes[$0].children } ?? tree.rootChildren
            let ply = (parent.map { tree.nodes[$0].plyIndex } ?? -1) + 1
            if PGNParser.isInferredPawnCapture(cleanedSan, move) {
                facts.notices.append(.inferredPawnCapture(san: san, plyIndex: ply))
            }
            frameHasMove[top] = true
            if let existing = siblings.first(where: { tree.nodes[$0].move == move }) {
                facts.record(annotation, for: existing)
                if let annotation, let old = tree.nodes[existing].annotation, old != annotation { facts.uncarried.append(san) }
                if let annotation { tree.nodes[existing].annotation = annotation }
                nodeStack[top] = existing
            } else {
                guard materializedNodeCount < maximumNodes else {
                    error = .moveTreeNodeLimitExceeded(maximumNodes: maximumNodes)
                    return
                }
                let notation = MoveGenerator.algebraicNotation(for: move, in: currentPos, legalMoves: resolver.legalMoves(at: currentPos))
                let index = tree.append(move: move, notation: notation, positionBefore: currentPos, parent: parent, plyIndex: ply, annotation: annotation)
                facts.record(annotation, for: index)
                nodeStack[top] = index
                materializedNodeCount += 1
            }
            if continuationIsPending[top] {
                continuationIsPending[top] = false
                if let parent, let placed = nodeStack[top],
                   let index = tree.nodes[parent].children.firstIndex(of: placed) {
                    tree.nodes[parent].children.insert(tree.nodes[parent].children.remove(at: index), at: 0)
                }
            }

        case .nag(let number):
            let node = nodeStack[top]
            let mapped = MoveAnnotation.from(nag: number)
            let current = node.flatMap { tree.nodes[$0].annotation }
            if mapped == nil || node == nil || !frameHasMove[top] || (current != nil && current != mapped) {
                facts.uncarried.append("$\(number)")
            }
            if let annotation = mapped, let node {
                facts.record(annotation, for: node)
                tree.nodes[node].annotation = annotation
            }

        case .variationStart:
            if nodeStack.count > PGNParser.maximumVariationDepth {
                skippedDepth = 1
                return
            }
            let current = nodeStack[top]
            let branchPoint = current.flatMap { tree.nodes[$0].parentIndex }
            if nestedMoves.contains(tokenIndex) && order == .alternativesBeforeContinuation {
                continuationIsPending[top] = true
                nodeStack.append(current)
            } else {
                nodeStack.append(branchPoint)
            }
            continuationIsPending.append(false)
            frameHasMove.append(false)

        case .variationEnd:
            if nodeStack.count > 1 {
                nodeStack.removeLast()
                continuationIsPending.removeLast()
                frameHasMove.removeLast()
            }

        case .comment(let text):
            let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if accounts, !trimmedText.isEmpty {
                if let node = nodeStack[top] {
                    let parsed = PGNParser.parseEngineComment(trimmedText)
                    let atHead = nodeStack.count > 1 && !frameHasMove[top]
                    if atHead {
                        if parsed.eval != nil || parsed.bestMove != nil || parsed.clockSeconds != nil {
                            facts.uncarried.append(text)
                        } else { facts.headComments += 1 }
                    }
                    if PGNParser.commentLosesText(trimmedText, node: tree.nodes[node]) { facts.uncarried.append(text) }
                } else {
                    facts.uncarried.append(text)
                    let parsed = PGNParser.parseEngineComment(trimmedText)
                    if !sawNonComment && parsed.eval == nil && parsed.bestMove == nil {
                        facts.leading.append(text)
                    }
                }
            }
            if let node = nodeStack[top] {
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    tree.nodes[node].absorb(comment: PGNParser.parseEngineComment(trimmed))
                }
            }
        }
    }
}

/// Builds the tree from a flat move list: the line stops at the first move it
/// cannot play.
struct PGNFlatTreeBuilder {
    let maximumNodes: Int
    let rejectsUnparseableMainLine: Bool
    var tree: PGNTree
    var error: PGNDiagnostic?
    var facts: PGNLoadFacts
    private var stopped = false

    init(start: Position, maximumNodes: Int, rejectsUnparseableMainLine: Bool, notices: [PGNLoadNotice]) {
        self.maximumNodes = maximumNodes
        self.rejectsUnparseableMainLine = rejectsUnparseableMainLine
        tree = PGNTree(startPosition: start)
        facts = PGNLoadFacts(notices: notices)
    }

    var isActive: Bool { error == nil && !stopped }

    mutating func step(_ san: String, at index: Int, in moves: [String], resolver: inout PGNMoveResolver) {
        guard isActive else { return }
        if PGNParser.isMoveTextNoise(MoveAnnotation.extract(from: san).cleaned) { return }
        let word = PGNParser.readableMoveWord(san)
        let parent = tree.nodes.indices.last
        let position = parent.map { tree.nodes[$0].positionAfter } ?? tree.startPosition
        guard let move = resolver.parse(word.san, at: position) else {
            if rejectsUnparseableMainLine {
                error = .unparseableMainlineMove(san: MoveAnnotation.extract(from: san).cleaned, plyIndex: tree.nodes.count)
            } else {
                facts.dropped.append(contentsOf: moves[index...].filter { !PGNParser.isReportNoise($0) })
                stopped = true
            }
            return
        }
        guard tree.nodes.count < maximumNodes else {
            error = .moveTreeNodeLimitExceeded(maximumNodes: maximumNodes)
            return
        }
        if word.altered || PGNParser.isInferredPawnCapture(word.san, move, includingPawnPrefix: false) { facts.uncarried.append(san) }
        if PGNParser.isInferredPawnCapture(word.san, move) {
            facts.notices.append(.inferredPawnCapture(san: san, plyIndex: tree.nodes.count))
        }
        let notation = MoveGenerator.algebraicNotation(for: move, in: position, legalMoves: resolver.legalMoves(at: position))
        let annotation = MoveAnnotation.extract(from: word.san).annotation ?? word.nag.flatMap(MoveAnnotation.from(nag:))
        // A plain suffix stays out of the node, as `Game.applyMoveFromPGN` left it.
        let index = tree.append(move: move, notation: notation, positionBefore: position, parent: parent,
                                plyIndex: tree.nodes.count, annotation: word.altered ? annotation : nil)
        facts.record(annotation, for: index)
        // Each move was applied to a live game one at a time.
        tree.loadMutationCount += 1
    }
}

/// Loss and uncertainty facts gathered while building a tree.
struct PGNLoadFacts {
    var notices: [PGNLoadNotice]
    var firstAnnotations: [Int: MoveAnnotation] = [:]
    var dropped: [String] = []
    var uncarried: [String] = []
    var leading: [String] = []
    var headComments = 0

    mutating func record(_ annotation: MoveAnnotation?, for node: Int) {
        guard let annotation else { return }
        if firstAnnotations[node] == nil { firstAnnotations[node] = annotation }
    }
}

// MARK: - Variation placement

/// Which nested variations could be read in the older order, decided without
/// playing moves. When neither reading needs checking, `fixed` is the answer.
struct PGNPlacementPlan {
    var active: Set<Int> = []
    var fixed: (order: PGNVariationOrder, uncertain: Bool)?
    var written: [Int] = []

    init(tokens: [PGNToken], offsets: [Int: Int]) {
        // Only lines with moves at their own level can change placement.
        var stack: [(index: Int, hasMove: Bool)] = []
        var nested: [Int] = []
        var moveCount = 0
        for (index, token) in tokens.enumerated() {
            switch token {
            case .variationStart:
                if stack.count >= PGNParser.maximumVariationDepth {
                    fixed = (.standard, true)
                    return
                }
                stack.append((index, false))
            case .variationEnd:
                if let line = stack.popLast(), line.hasMove, stack.count >= 1 { nested.append(line.index) }
            case .move(let san):
                if !PGNParser.isReportNoise(san) {
                    moveCount += 1
                    if !stack.isEmpty { stack[stack.count - 1].hasMove = true }
                }
            default: break
            }
        }
        // Also account for unclosed lines without making malformed input expensive.
        for (depth, line) in stack.enumerated() where depth >= 1 && line.hasMove { nested.append(line.index) }
        guard !nested.isEmpty else {
            fixed = (.standard, false)
            return
        }
        active = Set(nested)
        guard moveCount <= PGNParser.maximumMoveTreeNodes else {
            fixed = (.standard, true)
            return
        }
        written = nested.compactMap { offsets[$0] }
        // Written numbers that all place variations as alternatives settle it.
        if !written.isEmpty && written.allSatisfy({ $0 == 0 }) { fixed = (.standard, false) }
    }

    /// The verdict from whether each reading replays every move.
    func decide(standard: Bool, old: Bool) -> (order: PGNVariationOrder, uncertain: Bool) {
        if let fixed { return fixed }
        let allOne = !written.isEmpty && written.allSatisfy { $0 == 1 }
        let order: PGNVariationOrder
        var uncertain = false
        if allOne { order = old ? .alternativesBeforeContinuation : .standard }
        else if old && !standard { order = .alternativesBeforeContinuation }
        else {
            order = .standard
            uncertain = old && standard
        }
        if written.contains(where: { (order == .standard && $0 == 1) ||
                                     (order == .alternativesBeforeContinuation && $0 == 0) }) {
            uncertain = true
        }
        return (order, uncertain)
    }
}

/// One placement's frame stack: whether every move replays when nested
/// variations are read as alternatives (standard) or before the continuation.
struct PGNPlacementReplay {
    private struct Frame {
        var position: Position
        var before: Position
        var pending = false
    }
    let old: Bool
    let active: Set<Int>
    private var frames: [Frame]
    private(set) var failed = false

    init(old: Bool, active: Set<Int>, start: Position) {
        self.old = old
        self.active = active
        frames = [Frame(position: start, before: start)]
    }

    var replaysEveryMove: Bool { !failed && !frames.contains(where: { $0.pending }) }

    mutating func step(_ token: PGNToken, at index: Int, resolver: inout PGNMoveResolver) {
        guard !failed else { return }
        switch token {
        case .move(let san):
            let cleaned = MoveAnnotation.extract(from: san).cleaned
            if PGNParser.isReportNoise(san) { return }
            let i = frames.count - 1
            guard let move = resolver.parse(PGNParser.readableMoveWord(cleaned).san, at: frames[i].position) else {
                failed = true
                return
            }
            frames[i].before = frames[i].position
            MoveGenerator.applyMoveUnchecked(&frames[i].position, move)
            frames[i].pending = false
        case .variationStart:
            let i = frames.count - 1
            let useOld = old && frames.count >= 2 && active.contains(index)
            let position = useOld ? frames[i].position : frames[i].before
            if useOld { frames[i].pending = true }
            frames.append(Frame(position: position, before: position))
        case .variationEnd:
            if frames.count > 1 {
                if frames[frames.count - 1].pending {
                    failed = true
                    return
                }
                frames.removeLast()
            }
        default: break
        }
    }
}

// MARK: - Main-line readings

/// The depth-zero tokens replayed as written, stopping at the first one that
/// cannot be played. Compared with the tree's main line, and where imputation
/// starts its search.
struct PGNWrittenMainLine {
    let start: Position
    private(set) var position: Position
    private(set) var moves: [Move] = []
    private var depth = 0
    /// Token index and position of the first unplayable depth-zero move.
    private(set) var failure: (tokenIndex: Int, position: Position)?

    init(start: Position) {
        self.start = start
        position = start
    }

    var isActive: Bool { failure == nil }

    mutating func step(_ token: PGNToken, at index: Int, resolver: inout PGNMoveResolver) {
        guard failure == nil else { return }
        switch token {
        case .variationStart: depth += 1
        case .variationEnd: depth = max(0, depth - 1)
        case .move(let san) where depth == 0 && !PGNParser.isReportNoise(san):
            guard let move = resolver.parse(PGNParser.readableMoveWord(san).san, at: position) else {
                failure = (index, position)
                return
            }
            moves.append(move)
            MoveGenerator.applyMoveUnchecked(&position, move)
        default: break
        }
    }
}

/// The `Sendable` main-line snapshot: fails closed at the first unplayable
/// move and skips bracketed notes.
struct PGNSnapshotReplay {
    let pliesLimit: Int
    let repairsParenthesizedPromotions: Bool
    let startPosition: Position
    let diagnostics: [PGNDiagnostic]
    private var position: Position
    private var moves: [MainLineMoveSnapshot] = []
    private var notices: [PGNLoadNotice]
    private var variationDepth = 0
    private var bracketNoteEnd: Int?
    private var failure: PGNDiagnostic?
    private var limitReached = false

    init(start: Position, pliesLimit: Int, repairsParenthesizedPromotions: Bool, input: PGNGame) {
        self.pliesLimit = pliesLimit
        self.repairsParenthesizedPromotions = repairsParenthesizedPromotions
        startPosition = start
        position = start
        diagnostics = input.diagnostics
        notices = input.notices
    }

    var isActive: Bool { failure == nil && !limitReached }

    var result: ParsedMainLine {
        if let failure {
            // Never skip a failed main-line token and continue from the
            // wrong board: no partial snapshot escapes.
            return ParsedMainLine(startPosition: startPosition, moves: [], diagnostics: diagnostics + [failure], notices: notices)
        }
        return ParsedMainLine(startPosition: startPosition, moves: moves, diagnostics: diagnostics, notices: notices)
    }

    mutating func step(_ token: PGNToken, at index: Int, in tokens: [PGNToken], resolver: inout PGNMoveResolver) {
        guard isActive else { return }
        // Stop once the prefix is satisfied; no remaining tokens matter.
        if moves.count >= pliesLimit {
            limitReached = true
            return
        }
        switch token {
        case .variationStart:
            variationDepth += 1
        case .variationEnd:
            if variationDepth > 0 { variationDepth -= 1 }
        case .move(let san):
            guard variationDepth == 0 else { return }
            if let end = bracketNoteEnd, index <= end { return }
            if san.hasPrefix("["), let end = tokens[index...].firstIndex(where: {
                if case .move(let word) = $0 { return word.hasSuffix("]") }
                return false
            }), tokens[index...end].allSatisfy({ if case .move = $0 { return true }; return false }) {
                bracketNoteEnd = end
                return
            }
            if PGNParser.isReportNoise(san) || (san.hasPrefix("[") && san.hasSuffix("]")) { return }
            let word = PGNParser.readableMoveWord(san, repairParenthesizedPromotions: repairsParenthesizedPromotions)
            let (cleanedSan, written) = MoveAnnotation.extract(from: word.san)
            let annotation = written ?? word.nag.flatMap(MoveAnnotation.from(nag:))
            guard let move = resolver.parse(cleanedSan, at: position) else {
                failure = .unparseableMainlineMove(san: cleanedSan, plyIndex: moves.count)
                return
            }
            if PGNParser.isInferredPawnCapture(cleanedSan, move) {
                notices.append(.inferredPawnCapture(san: san, plyIndex: moves.count))
            }
            let positionBefore = position
            let notation = MoveGenerator.algebraicNotation(for: move, in: positionBefore, legalMoves: resolver.legalMoves(at: positionBefore))
            MoveGenerator.applyMoveUnchecked(&position, move)
            moves.append(MainLineMoveSnapshot(
                move: move, notation: notation, positionBefore: positionBefore, positionAfter: position,
                annotation: annotation, comment: nil, engineEval: nil, engineBestMoveUCI: nil, clockSeconds: nil))
        case .nag(let number):
            guard variationDepth == 0, let annotation = MoveAnnotation.from(nag: number),
                  let last = moves.indices.last else { return }
            let prev = moves[last]
            moves[last] = MainLineMoveSnapshot(
                move: prev.move, notation: prev.notation, positionBefore: prev.positionBefore,
                positionAfter: prev.positionAfter, annotation: annotation, comment: prev.comment,
                engineEval: prev.engineEval, engineBestMoveUCI: prev.engineBestMoveUCI, clockSeconds: prev.clockSeconds)
        case .comment(let text):
            guard variationDepth == 0, let last = moves.indices.last else { return }
            let trimmed = text.trimmingCharacters(in: CharacterSet.whitespaces)
            guard !trimmed.isEmpty else { return }
            let parsed = PGNParser.parseEngineComment(trimmed)
            let prev = moves[last]
            let combinedComment: String?
            if let user = parsed.comment {
                combinedComment = prev.comment.map { $0 + " " + user } ?? user
            } else {
                combinedComment = prev.comment
            }
            let bestUCI: String?
            if let best = parsed.bestMove {
                bestUCI = UCIParser.sanToUCI(best, in: prev.positionBefore) ?? best
            } else {
                bestUCI = prev.engineBestMoveUCI
            }
            moves[last] = MainLineMoveSnapshot(
                move: prev.move, notation: prev.notation, positionBefore: prev.positionBefore,
                positionAfter: prev.positionAfter, annotation: prev.annotation, comment: combinedComment,
                engineEval: parsed.eval ?? prev.engineEval, engineBestMoveUCI: bestUCI,
                clockSeconds: parsed.clockSeconds ?? prev.clockSeconds)
        }
    }
}

// MARK: - The pass

extension PGNParser {
    struct ReplayRequest {
        var buildsTree = true
        var maximumTreeNodes = PGNParser.maximumMoveTreeNodes
        var rejectsUnparseableMainLine = false
        var accounts = false
        var snapshotPliesLimit: Int?
    }

    struct ReplayOutcome {
        var tree: PGNTree?
        var treeError: PGNDiagnostic?
        var report: PGNLoadReport?
        var snapshot: ParsedMainLine?
        /// Where the written main line first fails, for imputation.
        var writtenMainLine: PGNWrittenMainLine?
        var startPosition: Position?
    }

    /// Walks `pgnGame`'s tokens once for every reading `request` asks for.
    static func replay(_ pgnGame: PGNGame, _ request: ReplayRequest) -> ReplayOutcome {
        let input = replayInput(pgnGame)
        let flat = input.moveTokens.isEmpty
        let tokens: [PGNToken] = flat ? input.moves.map { .move($0) } : input.moveTokens
        let start = startingPosition(for: input)
        var outcome = ReplayOutcome(startPosition: start)

        var standardTree: PGNTreeBuilder?
        var oldTree: PGNTreeBuilder?
        var flatTree: PGNFlatTreeBuilder?
        var plan: PGNPlacementPlan?
        var standardPlacement: PGNPlacementReplay?
        var oldPlacement: PGNPlacementReplay?
        var written: PGNWrittenMainLine?
        var snapshot: PGNSnapshotReplay?

        if request.buildsTree {
            // Same order of checks as the live loader always made.
            var treeStart: Position?
            if request.maximumTreeNodes <= 0 {
                outcome.treeError = .moveTreeNodeLimitExceeded(maximumNodes: request.maximumTreeNodes)
            } else if let start {
                // A FEN start is the position a game reads back from that FEN.
                if input.tags["FEN"]?.isEmpty == false {
                    treeStart = Position(fen: start.fen, variant: start.variant)
                    if treeStart == nil { outcome.treeError = .invalidFEN(input.tags["FEN"] ?? "") }
                } else {
                    treeStart = start
                }
            } else {
                outcome.treeError = .invalidFEN(input.tags["FEN"] ?? "")
            }
            if let treeStart, let start {
                let hasSetup = input.tags["FEN"]?.isEmpty == false
                if flat {
                    flatTree = PGNFlatTreeBuilder(start: treeStart, maximumNodes: request.maximumTreeNodes,
                                                  rejectsUnparseableMainLine: request.rejectsUnparseableMainLine,
                                                  notices: input.notices)
                    flatTree?.tree.loadMutationCount = hasSetup ? 1 : 0
                } else {
                    let placement = PGNPlacementPlan(tokens: tokens, offsets: input.variationWrittenOffsets)
                    plan = placement
                    func builder(_ order: PGNVariationOrder) -> PGNTreeBuilder {
                        var builder = PGNTreeBuilder(order: order, nestedMoves: placement.active, start: treeStart,
                                                     maximumNodes: request.maximumTreeNodes,
                                                     rejectsUnparseableMainLine: request.rejectsUnparseableMainLine,
                                                     accounts: request.accounts, notices: input.notices)
                        builder.tree.loadMutationCount = hasSetup ? 1 : 0
                        return builder
                    }
                    standardTree = builder(.standard)
                    if placement.fixed == nil {
                        standardPlacement = PGNPlacementReplay(old: false, active: placement.active, start: start)
                        oldPlacement = PGNPlacementReplay(old: true, active: placement.active, start: start)
                        oldTree = builder(.alternativesBeforeContinuation)
                    }
                }
                if request.accounts { written = PGNWrittenMainLine(start: treeStart) }
            }
        }
        if let limit = request.snapshotPliesLimit {
            if let start {
                snapshot = PGNSnapshotReplay(start: start, pliesLimit: limit, repairsParenthesizedPromotions: true, input: input)
            } else {
                // Invalid setup input fails closed. Falling back to the initial board
                // would make unrelated SAN appear valid and manufacture a line.
                outcome.snapshot = ParsedMainLine(startPosition: .initial(), moves: [],
                                                  diagnostics: input.diagnostics + [.invalidFEN(input.tags["FEN"] ?? "")],
                                                  notices: input.notices)
            }
        }

        PGNReplayCounter.record(.load)
        var resolver = PGNMoveResolver()
        for (index, token) in tokens.enumerated() {
            // The placement readings run while the older tree is still a candidate,
            // so the verdict is complete even after a tree stops on an error.
            guard standardTree?.isActive == true || oldTree != nil || flatTree?.isActive == true
                    || written?.isActive == true || snapshot?.isActive == true else { break }
            resolver.reset()
            standardTree?.step(token, at: index, resolver: &resolver)
            if oldTree != nil {
                oldPlacement?.step(token, at: index, resolver: &resolver)
                standardPlacement?.step(token, at: index, resolver: &resolver)
                // A reading that cannot replay every move is never chosen.
                if oldPlacement?.failed == true { oldTree = nil } else { oldTree?.step(token, at: index, resolver: &resolver) }
            }
            if case .move(let san) = token { flatTree?.step(san, at: index, in: input.moves, resolver: &resolver) }
            written?.step(token, at: index, resolver: &resolver)
            snapshot?.step(token, at: index, in: tokens, resolver: &resolver)
        }

        if let snapshot { outcome.snapshot = snapshot.result }
        outcome.writtenMainLine = written

        var built: (tree: PGNTree, error: PGNDiagnostic?, facts: PGNLoadFacts)?
        var placement: (order: PGNVariationOrder, uncertain: Bool) = (.standard, false)
        if let flatTree {
            built = (flatTree.tree, flatTree.error, flatTree.facts)
        } else if let standardTree, let plan {
            placement = plan.decide(standard: standardPlacement?.replaysEveryMove ?? false,
                                    old: oldPlacement?.replaysEveryMove ?? false)
            let chosen = placement.order == .alternativesBeforeContinuation ? oldTree ?? standardTree : standardTree
            built = (chosen.tree, chosen.error, chosen.facts)
        }
        guard let built else { return outcome }
        if let error = built.error {
            outcome.treeError = error
            return outcome
        }
        outcome.tree = built.tree
        if request.accounts, let written {
            let facts = built.facts
            let mainLine = built.tree.mainLine.map { built.tree.nodes[$0].move }
            outcome.report = PGNLoadReport(
                diagnostics: input.diagnostics, notices: facts.notices,
                firstAnnotationsByNodeIndex: facts.firstAnnotations, imputedMoves: [],
                droppedMoveTokens: facts.dropped, uncarriedText: facts.uncarried, leadingComments: facts.leading,
                headCommentsMovedToBranchPoint: facts.headComments,
                hasUnterminatedBraceComment: input.diagnostics.contains(.unterminatedBraceComment),
                mainLineDiffersFromSnapshot: written.failure != nil || written.moves != mainLine,
                exceedsExportVariationDepth: built.tree.exceedsExportVariationDepth,
                hasUnrecognizedSetupTag: input.tags.orderedKeys.contains { $0 != "FEN" && $0.uppercased() == "FEN" },
                hasInconsistentMoveNumbers: input.hasInconsistentMoveNumbers,
                variationOrder: placement.order, hasUncertainVariationPlacement: placement.uncertain,
                oversizedRecordsSkipped: input.recordDiagnostics.reduce(0) { count, diagnostic in
                    switch diagnostic {
                    case .oversizedRecordsSkipped(let skipped, _): return max(count, skipped)
                    }
                })
        }
        return outcome
    }

    /// The main-line snapshot for `pgnGame`, with 0.17.1 diagnostics.
    ///
    /// Repaired parenthesized promotions keep their improved replay, but
    /// diagnostics are a compatibility contract: for input whose reading the
    /// repair changes, the original tokens are read again as 0.17.1 did.
    /// TEMPORARY(Fianchetto-c0bfw): remove this second reading with the 0.17.1
    /// dual paths once the kit has adopted `load(_:options:)`.
    static func compatibleSnapshot(_ snapshot: ParsedMainLine, for pgnGame: PGNGame, pliesLimit: Int) -> ParsedMainLine {
        let replay = replayInput(pgnGame)
        let changesWord: (String) -> Bool = {
            $0.contains("(") && readableMoveWord($0).san
                != readableMoveWord($0, repairParenthesizedPromotions: false).san
        }
        let changesReading = replay.moveTokens.count != pgnGame.moveTokens.count
            || (pgnGame.moveTokens.isEmpty ? pgnGame.moves.contains(where: changesWord)
                : pgnGame.moveTokens.contains { if case .move(let word) = $0 { return changesWord(word) }; return false })
        guard changesReading, let start = startingPosition(for: pgnGame) else { return snapshot }
        let tokens: [PGNToken] = pgnGame.moveTokens.isEmpty ? pgnGame.moves.map { .move($0) } : pgnGame.moveTokens
        var legacy = PGNSnapshotReplay(start: start, pliesLimit: pliesLimit, repairsParenthesizedPromotions: false, input: pgnGame)
        PGNReplayCounter.record(.legacySnapshot)
        var resolver = PGNMoveResolver()
        for (index, token) in tokens.enumerated() where legacy.isActive {
            resolver.reset()
            legacy.step(token, at: index, in: tokens, resolver: &resolver)
        }
        return ParsedMainLine(startPosition: snapshot.startPosition, moves: snapshot.moves,
                              diagnostics: legacy.result.diagnostics, notices: snapshot.notices)
    }
}
