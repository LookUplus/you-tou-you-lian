import Foundation

public struct PlanReviewItem: Codable, Equatable {
    public let maskedSender: String
    public let status: String
    public let contactName: String?
    public let signatures: [String]
    public let label: String
    public let requiresReview: Bool
    public let messageCount: Int
    public let reason: String

    public init(maskedSender: String, status: String, contactName: String?, signatures: [String],
                label: String, requiresReview: Bool, messageCount: Int, reason: String) {
        self.maskedSender = maskedSender
        self.status = status
        self.contactName = contactName
        self.signatures = signatures
        self.label = label
        self.requiresReview = requiresReview
        self.messageCount = messageCount
        self.reason = reason
    }
}

public struct PlanReviewReport: Codable, Equatable {
    public let planCreatedAt: Date
    public let container: String
    public let scannedMessages: Int
    public let statusCounts: [String: Int]
    public let shownFilter: String
    public let items: [PlanReviewItem]

    public init(planCreatedAt: Date, container: String, scannedMessages: Int,
                statusCounts: [String: Int], shownFilter: String, items: [PlanReviewItem]) {
        self.planCreatedAt = planCreatedAt
        self.container = container
        self.scannedMessages = scannedMessages
        self.statusCounts = statusCounts
        self.shownFilter = shownFilter
        self.items = items
    }
}

public struct CardSuggestion: Codable, Equatable {
    public let contactID: String
    public let organization: String
    public let matchKind: String
    public let existingPhoneCount: Int

    public init(contactID: String, organization: String, matchKind: String, existingPhoneCount: Int) {
        self.contactID = contactID
        self.organization = organization
        self.matchKind = matchKind
        self.existingPhoneCount = existingPhoneCount
    }
}

public struct SignatureSuggestionResult: Codable, Equatable {
    public let signature: String
    public let candidates: [CardSuggestion]

    public init(signature: String, candidates: [CardSuggestion]) {
        self.signature = signature
        self.candidates = candidates
    }
}

public struct AliasHealthReport: Codable, Equatable {
    public let container: String
    public let totalEntries: Int
    public let distinctAliasKeys: Int
    public let resolvedEntries: Int
    public let missingTargets: [String]
    public let ambiguousTargets: [String]

    public init(container: String, totalEntries: Int, distinctAliasKeys: Int,
                resolvedEntries: Int, missingTargets: [String], ambiguousTargets: [String]) {
        self.container = container
        self.totalEntries = totalEntries
        self.distinctAliasKeys = distinctAliasKeys
        self.resolvedEntries = resolvedEntries
        self.missingTargets = missingTargets
        self.ambiguousTargets = ambiguousTargets
    }
}

/// Pure read-only review helpers. None of these loosen `Planner` auto-matching or expose full phone numbers in reports.
public enum ReviewSupport {
    public static let validStatusNames = [
        "add", "relabel", "alreadySaved", "outsidePeriod", "unsigned", "decodingFailed",
        "flagged", "unknownSignature", "ambiguousContact", "conflictingSignatures",
        "assignedElsewhere", "outsideCatalog"
    ]

    public static func parseStatuses(_ raw: String) throws -> Set<DecisionStatus> {
        let parts = raw.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        guard !parts.isEmpty else { throw Failure("--status 不能为空。") }
        var result = Set<DecisionStatus>()
        for part in parts {
            guard let status = DecisionStatus(rawValue: part) else {
                throw Failure("未知的状态「\(part)」。可用值：" + validStatusNames.joined(separator: ", "))
            }
            result.insert(status)
        }
        return result
    }

    public static func maskSender(_ sender: String) -> String {
        guard sender.count >= 7 else { return "***" }
        return String(sender.prefix(3)) + "…" + String(sender.suffix(2))
    }

    public static func summarize(plan: Plan, statuses: Set<DecisionStatus>? = nil) -> PlanReviewReport {
        let filtered = plan.decisions.filter { row in
            if let statuses { return statuses.contains(row.status) }
            return row.status != .outsidePeriod && row.status != .alreadySaved
        }
        let statusCounts = Dictionary(grouping: plan.decisions, by: { $0.status.rawValue }).mapValues(\.count)
        let items = filtered.sorted { lhs, rhs in
            let lRank = lhs.status == .add ? 0 : (lhs.status == .relabel ? 1 : 2)
            let rRank = rhs.status == .add ? 0 : (rhs.status == .relabel ? 1 : 2)
            if lRank != rRank { return lRank < rRank }
            if lhs.status.rawValue != rhs.status.rawValue { return lhs.status.rawValue < rhs.status.rawValue }
            return lhs.sender < rhs.sender
        }.map { row in
            let label: String
            if row.status == .relabel {
                label = row.proposedLabel ?? ""
            } else {
                label = row.labelForAddition
            }
            return PlanReviewItem(maskedSender: maskSender(row.sender), status: row.status.rawValue,
                                  contactName: row.contactName, signatures: row.signatures, label: label,
                                  requiresReview: row.requiresReview == true, messageCount: row.messageCount,
                                  reason: row.reason)
        }
        let filterName = statuses.map { $0.map(\.rawValue).sorted().joined(separator: ",") } ?? "非 outsidePeriod/非 alreadySaved"
        return PlanReviewReport(planCreatedAt: plan.createdAt, container: plan.configuration.container,
                                scannedMessages: plan.scannedMessages, statusCounts: statusCounts,
                                shownFilter: filterName, items: items)
    }

    private static let genericShortWords: Set<String> = [
        "银行", "公司", "集团", "科技", "服务", "网络", "旅游", "信息", "支付", "金融"
    ]

    private static func hantToHans(_ input: String) -> String {
        let mutable = NSMutableString(string: input)
        CFStringTransform(mutable, nil, "Hant-Hans" as CFString, false)
        return mutable as String
    }

    private static func hintFold(_ input: String) -> String {
        TextRules.name(hantToHans(input)).filter { $0.isLetter || $0.isNumber }
    }

    private static func hintKey(_ input: String) -> String {
        SignatureMatcher.key(hantToHans(input))
    }

    private static func commonPrefixLength(_ a: String, _ b: String) -> Int {
        var count = 0
        var ai = a.startIndex
        var bi = b.startIndex
        while ai < a.endIndex && bi < b.endIndex && a[ai] == b[bi] {
            count += 1
            ai = a.index(after: ai)
            bi = b.index(after: bi)
        }
        return count
    }

    /// Non-authoritative hints of existing company cards for human review. Never feeds Planner automatically.
    public static func suggest(signature: String, people: [Person], container: String? = nil, limit: Int = 5) -> [CardSuggestion] {
        let qFold = hintFold(signature)
        let qKey = hintKey(signature)
        guard qFold.count >= 2, limit > 0 else { return [] }

        struct Scored {
            let tier: Int
            let diff: Int
            let kind: String
            let person: Person
        }
        var scored: [Scored] = []
        for person in people {
            guard (container == nil || person.container == container), person.isCompany,
                  !person.organization.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let cFold = hintFold(person.organization)
            let cKey = hintKey(person.organization)
            guard !cFold.isEmpty else { continue }

            if cFold == qFold || (qKey.count >= 2 && cKey == qKey) {
                scored.append(Scored(tier: 0, diff: 0, kind: "同名/规范变体", person: person))
                continue
            }
            let shorter = cFold.count <= qFold.count ? cFold : qFold
            let containsMatch = shorter.count >= 2
                && (cFold.contains(qFold) || qFold.contains(cFold)
                    || (qKey.count >= 2 && cKey.count >= 2 && (qKey.contains(cKey) || cKey.contains(qKey))))
            if containsMatch {
                if shorter.count < 3 && genericShortWords.contains(shorter) { continue }
                let diff = abs(cFold.count - qFold.count)
                scored.append(Scored(tier: 1, diff: diff, kind: "名称包含", person: person))
                continue
            }
            if commonPrefixLength(qFold, cFold) >= 3 || commonPrefixLength(qKey, cKey) >= 3 {
                let diff = abs(cFold.count - qFold.count)
                scored.append(Scored(tier: 2, diff: diff, kind: "前缀相近", person: person))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.diff != rhs.diff { return lhs.diff < rhs.diff }
            let ln = hintFold(lhs.person.organization)
            let rn = hintFold(rhs.person.organization)
            if ln != rn { return ln < rn }
            return lhs.person.id < rhs.person.id
        }

        var seen = Set<String>()
        var result: [CardSuggestion] = []
        for entry in scored {
            guard seen.insert(entry.person.id).inserted else { continue }
            result.append(CardSuggestion(contactID: entry.person.id, organization: entry.person.organization,
                                         matchKind: entry.kind, existingPhoneCount: entry.person.phones.count))
            if result.count >= limit { break }
        }
        return result
    }

    /// Mirrors Planner.customAliasEvidence target resolution so users see why an alias file entry does or does not fire.
    public static func checkAliases(aliases: [String: String]?, people: [Person], container: String) -> AliasHealthReport {
        guard let aliases, !aliases.isEmpty else {
            return AliasHealthReport(container: container, totalEntries: 0, distinctAliasKeys: 0,
                                     resolvedEntries: 0, missingTargets: [], ambiguousTargets: [])
        }
        let targets = people.filter { $0.container == container && $0.isCompany && !$0.organization.isEmpty }
        let byName = Dictionary(grouping: targets, by: { TextRules.name($0.organization) })
        var resolved = 0
        var missing = Set<String>()
        var ambiguous = Set<String>()
        var normalizedKeys = Set<String>()

        for (rawKey, rawTarget) in aliases {
            normalizedKeys.insert(SignatureMatcher.key(rawKey))
            let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { continue }
            let exact = byName[TextRules.name(target)] ?? []
            let candidates: [Person]
            if !exact.isEmpty {
                candidates = exact
            } else {
                let targetKey = SignatureMatcher.key(target)
                candidates = targetKey.count >= 2 ? targets.filter { SignatureMatcher.key($0.organization) == targetKey } : []
            }
            let ids = Set(candidates.map(\.id))
            if ids.count == 1 {
                resolved += 1
            } else if ids.isEmpty {
                missing.insert(target)
            } else {
                ambiguous.insert(target)
            }
        }

        return AliasHealthReport(container: container, totalEntries: aliases.count,
                                 distinctAliasKeys: normalizedKeys.count, resolvedEntries: resolved,
                                 missingTargets: missing.sorted(), ambiguousTargets: ambiguous.sorted())
    }
}
