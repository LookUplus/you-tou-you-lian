import Foundation

enum SignatureMatcher {
    private static let companySuffixes = ["股份有限公司", "有限责任公司", "有限公司"]

    /// Keep the identifying words, allowing typography and common company suffixes to differ.
    static func key(_ signature: String) -> String {
        let normalized = TextRules.name(signature).filter { $0.isLetter || $0.isNumber }
        for suffix in companySuffixes where normalized.hasSuffix(suffix) {
            let stem = String(normalized.dropLast(suffix.count))
            if stem.count >= 2 { return stem }
        }
        return normalized
    }

    /// Only existing, uniquely owned 106 numbers with consistent, readable history can teach an alias.
    static func learnedOwners(histories: [String: SenderHistory], owners: [String: Set<String>]) -> [String: Set<String>] {
        var evidence: [String: Set<String>] = [:]
        for (sender, history) in histories {
            guard let assigned = owners[sender], assigned.count == 1, history.hasPastMessage,
                  !history.flagged, !history.decodingFailed, !history.unsigned else { continue }
            let keys = Set(history.signatures.map(key))
            guard keys.count == 1, let alias = keys.first, alias.count >= 2 else { continue }
            evidence[alias, default: []].formUnion(assigned)
        }
        return evidence
    }

    struct Match {
        let person: Person?
        let status: DecisionStatus
        let reason: String
        let requiresReview: Bool

        init(_ status: DecisionStatus, _ reason: String, person: Person? = nil, requiresReview: Bool = false) {
            self.status = status
            self.reason = reason
            self.person = person
            self.requiresReview = requiresReview
        }
    }

    static func resolve(_ signature: String, exactTargets: [String: [Person]], variants: [String: [Person]],
                        targetsByID: [String: Person], evidence: [String: Set<String>], catalog: Set<String>?,
                        custom: Set<String> = []) -> Match {
        let normalized = TextRules.name(signature)
        let alias = key(signature)
        let named = exactTargets[normalized] ?? []
        let similar = alias.count >= 2 ? (variants[alias] ?? []) : []
        let learned = evidence[alias] ?? []
        let candidateIDs = Set((named + similar).map(\.id)).union(learned).union(custom)
        guard candidateIDs.count <= 1 else {
            return Match(.ambiguousContact, "签名指向多张名片，需人工核对")
        }
        guard let id = candidateIDs.first, let person = targetsByID[id] else {
            return Match(.unknownSignature, "当前账户中没有可确认的企业名片")
        }
        let inCatalog = catalog?.contains(alias) == true || catalog?.contains(key(person.organization)) == true
        if catalog != nil && !inCatalog && !learned.contains(id) && !custom.contains(id) {
            return Match(.outsideCatalog, "黄页未收录这家企业，本机历史也暂无已保存的对应号码")
        }
        let exact = named.contains { $0.id == id }
        if exact && (catalog == nil || inCatalog) {
            return Match(.add, "公司名称匹配", person: person)
        }
        if custom.contains(id) {
            return Match(.add, "根据自定义别名匹配", person: person, requiresReview: true)
        }
        if learned.contains(id) {
            return Match(.add, "根据本机已保存号码的签名匹配", person: person, requiresReview: true)
        }
        return Match(.add, "忽略标点或公司后缀后匹配", person: person, requiresReview: true)
    }
}
