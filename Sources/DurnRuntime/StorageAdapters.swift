import Foundation
import DurnCore
import DurnProtocol
import DurnStorage

struct DictionaryStorageLookup: DictionaryLookup {
    let repository: DictionaryRepository
    let onError: (String) -> Void

    func lookupDictionary(input: String, limit: Int) -> [DictionaryRecord] {
        do {
            return try repository.lookup(input: input, limit: limit).map {
                DictionaryRecord(
                    id: $0.id,
                    word: $0.word,
                    reading: $0.reading,
                    abbreviation: $0.abbreviation,
                    frequency: $0.frequency,
                    weight: $0.weight
                )
            }
        } catch {
            onError("dictionary lookup failed: \(error)")
            return []
        }
    }
}

struct PhraseStorageLookup: PhraseLookup {
    let repository: PhraseRepository
    let onError: (String) -> Void

    func lookupPhrases(input: String, limit: Int) -> [PhraseRecord] {
        do {
            return try repository.lookup(input: input, limit: limit).map {
                PhraseRecord(
                    id: $0.id,
                    title: $0.title,
                    content: $0.content,
                    triggerCode: $0.triggerCode,
                    tags: $0.tags,
                    usageCount: $0.usageCount
                )
            }
        } catch {
            onError("phrase lookup failed: \(error)")
            return []
        }
    }
}

struct PromptStorageLookup: PromptLookup {
    let repository: PromptRepository
    let onError: (String) -> Void

    func lookupPrompts(input: String, limit: Int) -> [PromptRecord] {
        do {
            return try repository.enabled(limit: max(limit, 100)).map {
                PromptRecord(
                    id: $0.id,
                    name: $0.name,
                    promptDescription: $0.promptDescription,
                    triggerTerms: $0.triggerTerms,
                    template: $0.template,
                    enabled: $0.enabled
                )
            }
        } catch {
            onError("prompt lookup failed: \(error)")
            return []
        }
    }
}
