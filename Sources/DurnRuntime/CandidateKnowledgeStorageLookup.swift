import Foundation
import DurnCore
import DurnProtocol
import DurnStorage

struct CandidateKnowledgeStorageLookup: CandidateKnowledgeLookup {
    let repository: CandidateKnowledgeRepository

    func entries(forReadingPrefix prefix: String, limit: Int) -> [CandidateKnowledgeStoredEntry] {
        repository.entries(forReadingPrefix: prefix, limit: limit)
    }
}
