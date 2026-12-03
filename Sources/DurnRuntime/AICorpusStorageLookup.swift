import Foundation
import DurnCore
import DurnStorage

/// 把 `AICorpusRepository`（DurnStorage）适配成 Core 层的 `AICorpusLookup`，
/// 与 `DictionaryStorageLookup` / `PhraseStorageLookup` 同构。
/// Repository 自身已捕获错误并写 stderr，这里只做数据结构映射，不重复兜底。
struct AICorpusStorageLookup: AICorpusLookup {
    let repository: AICorpusRepository

    func entries(forReading reading: String) -> [AICorpusRecord] {
        repository.entries(forReading: reading).map {
            AICorpusRecord(
                id: $0.id,
                word: $0.word,
                reading: $0.reading,
                confidence: $0.confidence,
                hitCount: $0.hitCount
            )
        }
    }
}
