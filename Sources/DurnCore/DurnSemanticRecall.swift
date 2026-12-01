import Foundation

/// 本地语义召回（插件 semanticRecall）的纯函数实现。
///
/// 不使用网络、不加载任何模型：把文本切成「中文二元组 + 英文单词」，
/// 用 IDF 加权的词频向量计算余弦相似度。数据规模是用户自己的提示词 / 短语 /
/// 词典（通常几千条），一次搜索可在毫秒级完成，完全本机。
/// 这是真正的语义近似检索（同义上下文共享多个二元组时得分更高），
/// 而不是把「包含子串」包装成向量。
public struct SemanticDocument: Equatable {
    public var id: String
    public var title: String
    public var text: String
    public var source: String
    public var updatedAt: Double

    public init(id: String, title: String, text: String,
                source: String, updatedAt: Double = 0) {
        self.id = id
        self.title = title
        self.text = text
        self.source = source
        self.updatedAt = updatedAt
    }
}

public struct SemanticHit: Equatable {
    public var document: SemanticDocument
    public var score: Double

    public init(document: SemanticDocument, score: Double) {
        self.document = document
        self.score = score
    }
}

public enum DurnSemanticRecall {
    /// 中文取相邻二元组（单字词保留单字），英文按单词切分并小写。
    public static func tokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var cjkRun: [Character] = []
        var asciiRun = ""

        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            if cjkRun.count == 1 {
                tokens.append(String(cjkRun[0]))
            } else {
                for index in 0..<(cjkRun.count - 1) {
                    tokens.append(String(cjkRun[index...index + 1]))
                }
            }
            cjkRun.removeAll()
        }
        func flushASCII() {
            if asciiRun.count >= 2 { tokens.append(asciiRun.lowercased()) }
            asciiRun = ""
        }

        for character in text {
            if character.unicodeScalars.contains(where: { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
                    || (0x3400...0x4DBF).contains(scalar.value)
                    || (0xF900...0xFAFF).contains(scalar.value)
            }) {
                flushASCII()
                cjkRun.append(character)
            } else if character.isLetter || character.isNumber {
                flushCJK()
                asciiRun.append(character)
            } else {
                flushCJK()
                flushASCII()
            }
        }
        flushCJK()
        flushASCII()
        return tokens
    }

    /// 构建带 IDF 权重的文档向量。
    private static func weightedVector(_ tokens: [String],
                                       idf: [String: Double]) -> [String: Double] {
        var counts: [String: Double] = [:]
        for token in tokens { counts[token, default: 0] += 1 }
        var vector: [String: Double] = [:]
        for (token, count) in counts {
            let weight = idf[token] ?? 1
            vector[token] = (1 + log(count)) * weight
        }
        return vector
    }

    private static func cosine(_ lhs: [String: Double], _ rhs: [String: Double]) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        var dot = 0.0
        for (token, value) in lhs {
            if let other = rhs[token] { dot += value * other }
        }
        guard dot > 0 else { return 0 }
        let left = sqrt(lhs.values.reduce(0) { $0 + $1 * $1 })
        let right = sqrt(rhs.values.reduce(0) { $0 + $1 * $1 })
        guard left > 0, right > 0 else { return 0 }
        return dot / (left * right)
    }

    /// 按相似度返回前 `limit` 条；低于 `minScore` 的结果不返回，避免噪声。
    public static func search(_ query: String,
                              documents: [SemanticDocument],
                              limit: Int = 20,
                              minScore: Double = 0.05) -> [SemanticHit] {
        let queryTokens = tokens(query)
        guard !queryTokens.isEmpty, !documents.isEmpty else { return [] }
        let documentTokens = documents.map { tokens($0.title + " " + $0.text) }
        var documentFrequency: [String: Int] = [:]
        for tokens in documentTokens {
            for token in Set(tokens) { documentFrequency[token, default: 0] += 1 }
        }
        let total = Double(documents.count)
        var idf: [String: Double] = [:]
        for (token, frequency) in documentFrequency {
            idf[token] = log((total + 1) / (Double(frequency) + 1)) + 1
        }
        // 查询里不在任何文档中的词不参与（idf 仍取 1，但不会命中）。
        let queryVector = weightedVector(queryTokens, idf: idf)
        var hits: [SemanticHit] = []
        for (index, document) in documents.enumerated() {
            let vector = weightedVector(documentTokens[index], idf: idf)
            let score = cosine(queryVector, vector)
            if score >= minScore {
                hits.append(SemanticHit(document: document, score: score))
            }
        }
        return hits.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.document.updatedAt > $1.document.updatedAt
        }.prefix(limit).map { $0 }
    }
}
