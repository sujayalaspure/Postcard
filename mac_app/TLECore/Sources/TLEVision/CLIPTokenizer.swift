// CLIP's byte-level BPE tokenizer (the one OpenAI CLIP and MobileCLIP were trained with).
//
// Reads the standard `vocab.json` + `merges.txt` pair and produces the 77-token, zero-padded
// sequence `[<start>, tokens…, <end>, 0, 0, …]` the text encoder expects.

import Foundation

public enum CLIPTokenizerError: Error, Sendable {
    case unreadable(URL)
}

public final class CLIPTokenizer: Sendable {
    public static let contextLength = 77
    public static let startToken: Int32 = 49406
    public static let endToken: Int32 = 49407

    private let encoder: [String: Int32]
    private let ranks: [Pair: Int]
    private let byteEncoder: [Character]   // index = byte value
    private let pattern: NSRegularExpression

    private struct Pair: Hashable, Sendable { let a: String; let b: String }

    public init(vocabURL: URL, mergesURL: URL) throws {
        guard let vocabData = try? Data(contentsOf: vocabURL),
              let vocab = try? JSONDecoder().decode([String: Int32].self, from: vocabData) else {
            throw CLIPTokenizerError.unreadable(vocabURL)
        }
        guard let merges = try? String(contentsOf: mergesURL, encoding: .utf8) else {
            throw CLIPTokenizerError.unreadable(mergesURL)
        }
        var ranks: [Pair: Int] = [:]
        var rank = 0
        for line in merges.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#version") { continue }
            let parts = line.split(separator: " ")
            guard parts.count == 2 else { continue }
            ranks[Pair(a: String(parts[0]), b: String(parts[1]))] = rank
            rank += 1
        }
        self.encoder = vocab
        self.ranks = ranks
        self.byteEncoder = Self.bytesToUnicode()
        // Same split pattern as CLIP's simple_tokenizer.py.
        self.pattern = try NSRegularExpression(
            pattern: #"<\|startoftext\|>|<\|endoftext\|>|'s|'t|'re|'ve|'m|'ll|'d|[\p{L}]+|[\p{N}]|[^\s\p{L}\p{N}]+"#,
            options: [.caseInsensitive])
    }

    /// Token ids for `text` without start/end tokens or padding.
    public func encode(_ text: String) -> [Int32] {
        let cleaned = text.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let ns = cleaned as NSString
        var ids: [Int32] = []
        for match in pattern.matches(in: cleaned, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range)
            let unicode = String(token.utf8.map { byteEncoder[Int($0)] })
            for piece in bpe(unicode) {
                if let id = encoder[piece] { ids.append(id) }
            }
        }
        return ids
    }

    /// The fixed-length model input: start, up to 75 tokens, end, then zero padding.
    public func tokenize(_ text: String) -> [Int32] {
        var ids = [Self.startToken] + encode(text).prefix(Self.contextLength - 2) + [Self.endToken]
        ids += Array(repeating: 0, count: Self.contextLength - ids.count)
        return ids
    }

    // MARK: - BPE

    private func bpe(_ token: String) -> [String] {
        var word = token.map(String.init)
        guard !word.isEmpty else { return [] }
        word[word.count - 1] += "</w>"
        if word.count == 1 { return word }

        while true {
            var best: (index: Int, rank: Int)?
            for i in 0..<(word.count - 1) {
                if let r = ranks[Pair(a: word[i], b: word[i + 1])], r < (best?.rank ?? .max) {
                    best = (i, r)
                }
            }
            guard let best else { break }
            let first = word[best.index], second = word[best.index + 1]
            // Merge every occurrence of the best pair, left to right.
            var merged: [String] = []
            merged.reserveCapacity(word.count)
            var i = 0
            while i < word.count {
                if i < word.count - 1 && word[i] == first && word[i + 1] == second {
                    merged.append(first + second); i += 2
                } else {
                    merged.append(word[i]); i += 1
                }
            }
            word = merged
            if word.count == 1 { break }
        }
        return word
    }

    /// GPT-2 / CLIP reversible byte → printable unicode mapping.
    private static func bytesToUnicode() -> [Character] {
        var bs = Array(Int(("!" as Unicode.Scalar).value)...Int(("~" as Unicode.Scalar).value))
        bs += Array(0xA1...0xAC) + Array(0xAE...0xFF)
        var cs = bs
        var n = 0
        for b in 0..<256 where !bs.contains(b) {
            bs.append(b); cs.append(256 + n); n += 1
        }
        var table = [Character](repeating: " ", count: 256)
        for (b, c) in zip(bs, cs) { table[b] = Character(Unicode.Scalar(c)!) }
        return table
    }
}
