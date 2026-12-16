import Foundation
import NaturalLanguage

/// Input identities are local to one immutable prompt snapshot, so entries with
/// the same uid in different books can never activate one another accidentally.
nonisolated struct WorldInfoVectorCandidate: Sendable {
    let index: Int
    let content: String
}

/// Keep vectors as contiguous Swift doubles. Boxing every element as NSNumber
/// would allocate repeatedly on cache reads and undercount the retained memory.
nonisolated private final class CachedWorldInfoVector {
    let values: [Double]
    init(_ values: [Double]) { self.values = values }
}

/// Apple sentence embeddings run off the main actor. There is no network,
/// polling, persistent vector database, or embedding work while typing.
actor NativeWorldInfoRetriever {
    static let shared = NativeWorldInfoRetriever()
    private let vectors = NSCache<NSString, CachedWorldInfoVector>()
    private var embeddings: [NLLanguage: NLEmbedding] = [:]
    private var unavailableLanguages: Set<NLLanguage> = []

    private init() {
        vectors.countLimit = 512
        vectors.totalCostLimit = 8 * 1_024 * 1_024
    }

    func clear() {
        vectors.removeAllObjects(); embeddings.removeAll(); unavailableLanguages.removeAll()
    }

    func availability(for text: String) -> String {
        guard let language = language(for: text), embedding(for: language) != nil else {
            return String(localized: "本机暂不支持此语言的句子向量，仍可通过关键词触发。")
        }
        return String(localized: "本机句子向量检索，也可通过关键词触发。")
    }

    func recall(candidates: [WorldInfoVectorCandidate], query: String, maximumCount: Int, threshold: Double) -> Set<Int> {
        guard !Task.isCancelled, !candidates.isEmpty, maximumCount > 0,
              let language = language(for: query), let embedding = embedding(for: language) else { return [] }
        let queryVectors = chunks(query).compactMap { vector(for: $0, language: language, embedding: embedding) }
        guard !queryVectors.isEmpty else { return [] }
        var scores: [(Int, Double)] = []
        for candidate in candidates {
            guard !Task.isCancelled else { return [] }
            // Sentence embedding spaces are language-specific. Do not compare
            // incompatible spaces or silently treat lexical overlap as vectors.
            guard self.language(for: candidate.content) == language else { continue }
            var best = -1.0
            for chunk in chunks(candidate.content) {
                guard !Task.isCancelled else { return [] }
                guard let vector = vector(for: chunk, language: language, embedding: embedding) else { continue }
                for queryVector in queryVectors {
                    best = max(best, cosine(vector, queryVector))
                }
            }
            if best >= threshold { scores.append((candidate.index, best)) }
        }
        scores.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        return Set(scores.prefix(maximumCount).map(\.0))
    }

    private func language(for text: String) -> NLLanguage? {
        NLLanguageRecognizer.dominantLanguage(for: String(text.prefix(2048)))
    }

    private func embedding(for language: NLLanguage) -> NLEmbedding? {
        if let cached = embeddings[language] { return cached }
        guard !unavailableLanguages.contains(language) else { return nil }
        guard let result = NLEmbedding.sentenceEmbedding(for: language) else {
            unavailableLanguages.insert(language)
            return nil
        }
        // At most a handful of language models are retained between requests.
        if embeddings.count >= 4 { embeddings.removeAll(keepingCapacity: true) }
        embeddings[language] = result
        return result
    }

    private func vector(for text: String, language: NLLanguage, embedding: NLEmbedding) -> [Double]? {
        let key = "\(language.rawValue):\(text)" as NSString
        if let cached = vectors.object(forKey: key) { return cached.values }
        guard let result = embedding.vector(for: text), !result.isEmpty else { return nil }
        vectors.setObject(CachedWorldInfoVector(result), forKey: key, cost: result.count * MemoryLayout<Double>.size + text.utf8.count)
        return result
    }

    private func chunks(_ text: String) -> [String] {
        // Bound per-entry work, including hostile/accidental megabyte entries.
        // Source text is untouched; the complete entry is injected when recalled.
        let bounded = String(text.prefix(8192))
        var result: [String] = []
        var start = bounded.startIndex
        while start < bounded.endIndex {
            let end = bounded.index(start, offsetBy: 512, limitedBy: bounded.endIndex) ?? bounded.endIndex
            let chunk = bounded[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty { result.append(chunk) }
            start = end
        }
        return result
    }

    private func cosine(_ lhs: [Double], _ rhs: [Double]) -> Double {
        guard lhs.count == rhs.count else { return -1 }
        var dot = 0.0, lhsSquared = 0.0, rhsSquared = 0.0
        for (left, right) in zip(lhs, rhs) {
            dot += left * right
            lhsSquared += left * left
            rhsSquared += right * right
        }
        guard lhsSquared > 0, rhsSquared > 0 else { return -1 }
        return dot / sqrt(lhsSquared * rhsSquared)
    }
}
