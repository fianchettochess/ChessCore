import Foundation

/// An escape-safe, compact string codec for an ordered PGN tag set.
///
/// The format is semicolon-separated `key=value` pairs with backslash escapes.
/// It is useful when an integration needs the complete tag set in one string;
/// structured storage should generally preserve tags as ordered key/value pairs
/// instead. Keeping this codec in ChessCore gives every consumer one set of
/// escaping rules without coupling the core model to a persistence framework.
public enum GameTagCodec {

    /// Encode an ordered PGN tag set. Keys and values are escaped for `\`,
    /// `=`, and `;` so the escape
    /// character, the separator, and the key/value delimiter all
    /// survive a round-trip even when they appear inside a key or value.
    ///
    /// The backslash must be escaped FIRST: the decoder's escape
    /// walk treats every `\` as "take the next character literally",
    /// so an unescaped literal backslash either swallows the
    /// following character (`a\b` decoded to `ab`) or — for a value
    /// ending in `\` — escapes the pair separator and merges two
    /// tags into one. Real inputs include PGN `\"` escapes, Windows paths,
    /// and free-text tag values.
    public static func encode(_ tags: PGNGame.OrderedTags) -> String {
        if let fast = encodeASCII(tags) { return fast }
        return encodeUnicode(tags)
    }

    /// Reference Character-level encoder used when any key or value contains
    /// non-ASCII bytes or a carriage return.
    static func encodeUnicode(_ tags: PGNGame.OrderedTags) -> String {
        let pairs = tags.orderedKeys.compactMap { key -> String? in
            guard let value = tags[key] else { return nil }
            let escapedKey = key
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "=", with: "\\=")
                .replacingOccurrences(of: ";", with: "\\;")
            let escapedValue = value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "=", with: "\\=")
                .replacingOccurrences(of: ";", with: "\\;")
            return "\(escapedKey)=\(escapedValue)"
        }
        return pairs.joined(separator: ";")
    }

    /// Byte-level fast path for plain ASCII tags without `\r`.
    private static func encodeASCII(_ tags: PGNGame.OrderedTags) -> String? {
        let keys = tags.orderedKeys
        var bytes: [UInt8] = []
        for key in keys {
            guard let value = tags[key] else { continue }
            guard key.utf8.allSatisfy({ $0 < 0x80 && $0 != 0x0D }),
                  value.utf8.allSatisfy({ $0 < 0x80 && $0 != 0x0D }) else { return nil }
            if !bytes.isEmpty { bytes.append(0x3B) }
            for byte in key.utf8 {
                if byte == 0x5C || byte == 0x3D || byte == 0x3B { bytes.append(0x5C) }
                bytes.append(byte)
            }
            bytes.append(0x3D)
            for byte in value.utf8 {
                if byte == 0x5C || byte == 0x3D || byte == 0x3B { bytes.append(0x5C) }
                bytes.append(byte)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Decode preserving original key order. PGN tag order matters for the
    /// canonical seven-tag roster and for faithful re-export.
    public static func decodeOrdered(_ encoded: String) -> PGNGame.OrderedTags {
        var tags = PGNGame.OrderedTags()
        for (key, value) in walkPairs(encoded) {
            tags[key] = value
        }
        return tags
    }

    /// Decode into an unordered dictionary for consumers that only need lookup
    /// semantics and do not need to re-export the original tag order.
    public static func decode(_ encoded: String) -> [String: String] {
        let pairs = walkPairs(encoded)
        var tags: [String: String] = [:]
        tags.reserveCapacity(pairs.count)
        for (key, value) in pairs {
            tags[key] = value
        }
        return tags
    }

    /// Targeted single-key lookup through the same escape rules as the full
    /// decoders. Plain unescaped ASCII inputs scan in-place without allocating
    /// intermediate pairs; escaped or non-ASCII inputs fall back to `walkPairs`.
    public static func firstValue(forKey key: String, in encoded: String) -> String? {
        guard !key.isEmpty, !encoded.isEmpty else { return nil }
        var textCopy = encoded
        var keyCopy = key
        let fast: Result<String?, Never>? = textCopy.withUTF8 { bytes in
            keyCopy.withUTF8 { target in
                let n = bytes.count
                let kLen = target.count
                for i in 0..<n {
                    let b = bytes[i]
                    if b >= 0x80 || b == 0x0D || b == 0x5C { return nil }
                }
                for i in 0..<kLen {
                    let b = target[i]
                    if b >= 0x80 || b == 0x0D { return nil }
                }
                var i = 0
                while i < n {
                    let segStart = i
                    var eqPos = -1
                    while i < n && bytes[i] != 0x3B {
                        if bytes[i] == 0x3D && eqPos == -1 { eqPos = i }
                        i += 1
                    }
                    let segEnd = i
                    if i < n { i += 1 }
                    let keyEnd = eqPos == -1 ? segEnd : eqPos
                    if keyEnd - segStart == kLen {
                        var match = true
                        for j in 0..<kLen where bytes[segStart + j] != target[j] {
                            match = false
                            break
                        }
                        if match {
                            if eqPos == -1 { return .success("") }
                            let valStart = eqPos + 1
                            return .success(String(decoding: bytes[valStart..<segEnd], as: UTF8.self))
                        }
                    }
                }
                return .success(nil)
            }
        }
        if case .success(let value) = fast { return value }
        return walkPairs(encoded).first(where: { $0.0 == key })?.1
    }

    /// Common decoder pipeline. Yields `(key, value)` tuples in the order they
    /// appear in the encoded string. Plain ASCII without `\r` walks UTF-8 bytes
    /// in one pass; all other inputs use the Character-level reference walk.
    private static func walkPairs(_ encoded: String) -> [(String, String)] {
        guard !encoded.isEmpty else { return [] }
        if let fast = walkPairsASCII(encoded) { return fast }
        return walkPairsUnicode(encoded)
    }

    /// Byte-level single-pass decoder for ASCII text without `\r` (every
    /// `Character` is one byte, so escape and delimiter semantics are identical
    /// to `walkPairsUnicode`).
    private static func walkPairsASCII(_ encoded: String) -> [(String, String)]? {
        guard encoded.utf8.allSatisfy({ $0 < 0x80 && $0 != 0x0D }) else { return nil }
        let backslash: UInt8 = 0x5C, semicolon: UInt8 = 0x3B, equals: UInt8 = 0x3D
        var out: [(String, String)] = []
        var key: [UInt8] = [], value: [UInt8] = []
        var inValue = false
        var escaped = false
        var pairHasBytes = false
        func finishPair() {
            if !key.isEmpty {
                out.append((String(decoding: key, as: UTF8.self), String(decoding: value, as: UTF8.self)))
            }
            key.removeAll(keepingCapacity: true)
            value.removeAll(keepingCapacity: true)
            inValue = false
        }
        for byte in encoded.utf8 {
            if escaped {
                if inValue { value.append(byte) } else { key.append(byte) }
                escaped = false
                pairHasBytes = true
            } else if byte == backslash {
                escaped = true
            } else if byte == semicolon {
                finishPair()
                pairHasBytes = false
            } else if byte == equals && !inValue {
                inValue = true
                pairHasBytes = true
            } else {
                if inValue { value.append(byte) } else { key.append(byte) }
                pairHasBytes = true
            }
        }
        if pairHasBytes { finishPair() }
        return out
    }

    /// Reference Character-level decoder for Unicode / `\r` inputs.
    static func walkPairsUnicode(_ encoded: String) -> [(String, String)] {
        guard !encoded.isEmpty else { return [] }

        // Split on unescaped semicolons.
        var pairs: [String] = []
        var current = ""
        var escaped = false
        for ch in encoded {
            if escaped {
                // Preserve the escape pair intact — pass 2 (the
                // key/value split) performs the single authoritative
                // unescape. Consuming the backslash here unescaped
                // twice: "\\;" inside a value lost its backslash and
                // pass 2 swallowed the following character.
                current.append("\\")
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == ";" {
                pairs.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { pairs.append(current) }

        // Split each pair on the first unescaped `=`.
        var out: [(String, String)] = []
        out.reserveCapacity(pairs.count)
        for pair in pairs {
            var key = ""
            var value = ""
            var inValue = false
            var pairEscaped = false
            for ch in pair {
                if pairEscaped {
                    if inValue { value.append(ch) } else { key.append(ch) }
                    pairEscaped = false
                } else if ch == "\\" {
                    pairEscaped = true
                } else if ch == "=" && !inValue {
                    inValue = true
                } else {
                    if inValue { value.append(ch) } else { key.append(ch) }
                }
            }
            if !key.isEmpty { out.append((key, value)) }
        }
        return out
    }
}
