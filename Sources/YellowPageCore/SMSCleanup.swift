import Foundation
import CryptoKit

public enum SMSCleanupCategory: String, CaseIterable, Identifiable, Sendable {
    case pickup, verification, promotion

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .pickup: return "快递取件码"
        case .verification: return "短信验证码"
        case .promotion: return "广告与推广"
        }
    }
}

public struct SMSCleanupCandidate: Identifiable, Sendable {
    public let id: Int64
    public let sender: String
    public let date: Date
    public let signature: String?
    public let category: SMSCleanupCategory
    public let searchTerm: String
    public let preview: String
    var identity: SMSMessageIdentity? = nil
    public var supportsAutomation: Bool { identity != nil }
}

struct SMSMessageIdentity: Equatable, Sendable {
    let guid: String
    let digest: SHA256.Digest
}

public struct SMSDeletionTarget: Sendable {
    public let candidate: SMSCleanupCandidate
    public let message: String
    public let searches: [String]
    let review: MessagesDatabase.DeletionReview?
}

public enum SMSDeletionState: Equatable, Sendable {
    case active, recentlyDeleted, changed
}

public enum MessageText {
    /// Messages can collapse whitespace when exposing the rendered bubble.
    public static func normalized(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

enum SMSCleanup {
    private static let token = #"(?<code>[A-Z0-9][A-Z0-9-]{2,15})(?![A-Z0-9-])"#
    private static let separator = #"\s*(?:(?:为|是|如下)\s*)?[:=]?\s*[\[【(]?\s*"#
    private static let pickup = regex(#"(?<term>取件密码|取件码|取货码|提货码|开箱码)"# + separator + token)
    private static let pickupByCode = regex(#"凭(?:码)?\s*"# + token + #"[^。！\n]{0,28}(?<term>取件|取货)"#)
    private static let logistics = regex(#"快递|快件|包裹|驿站|菜鸟|丰巢|取件柜|自提柜|速递|物流|parcel|locker"#)
    private static let verification = #"(?<term>验证码|验证代码|动态码|校验码|驗證碼|verification code|security code|login code|one[- ]time (?:code|passcode|password)|\bOTP\b)"#
    private static let codeAfter = regex(verification + separator + token)
    private static let codeBefore = regex(token
        + #"\s*(?:(?:是|为|is)\s*(?:本次|您(?:的)?|你的|your(?:\s+[A-Z][A-Z0-9-]{1,24}){0,2})?\s*|[(（]\s*(?:登录)?)"#
        + verification)
    private static let promotion = regex(#"限时抢购|限时优惠|特惠|专享优惠|优惠券|领券|折扣|满\s*\d+\s*元?减|立减|促销|抢购|\bsale\b|discount|coupon|special offer"#)
    private static let unsubscribe = regex(#"(?:回复|回)[ ]*(?:TD|T|N|STOP)[ ]*(?:可|即可)?(?:退订|拒收)|(?:退订|拒收)(?:请)?(?:回复|回)[ ]*(?:TD|T|N|STOP)\b|reply\s+stop\b"#)
    private static let receipt = regex(#"退款成功|退款已到账|支付成功|扣款成功|还款成功|还款提醒|还款日|账单金额|账单已出|账户变动|消费人民币|签收成功|已签收|运单号|交易提醒|订单已(?:确认|完成|发货)|已成功退订|已退订|退订成功|unsubscribe(?:d| successful)|payment (?:confirmed|received)"#)
    private static let previewTokens = regex(#"[A-Z\d][A-Z\d-]*"#)
    private static let labeledBackup = regex(#"备用码"# + separator + token)

    static func candidate(id: Int64, sender: String, date: Date, body: String) -> SMSCleanupCandidate? {
        let original = body.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let text = original.precomposedStringWithCompatibilityMapping
        let signature = TextRules.signature(original)
        let category: SMSCleanupCategory
        let searchTerm: String
        if contains(logistics, in: text), let hit = codeMatch([pickup, pickupByCode], in: text, minimumDigits: 2) {
            category = .pickup
            searchTerm = hit.term
        } else if let hit = codeMatch([codeAfter, codeBefore], in: text, minimumDigits: 4) {
            category = .verification
            searchTerm = hit.term
        } else {
            let offers = promotion.matches(in: text, range: NSRange(text.startIndex..., in: text))
            let optOut = contains(unsubscribe, in: text)
            guard !contains(receipt, in: text), let offer = offers.first,
                  let range = Range(offer.range, in: text) else { return nil }
            let firstOffer = text[range]
            guard optOut || (signature != nil && offers.dropFirst().contains { match in
                guard let other = Range(match.range, in: text) else { return false }
                return firstOffer.caseInsensitiveCompare(String(text[other])) != .orderedSame
            }) else { return nil }
            category = .promotion
            searchTerm = String(firstOffer)
        }
        let preview = redactedPreview(text)
        return SMSCleanupCandidate(id: id, sender: sender, date: date, signature: signature,
                                   category: category, searchTerm: searchTerm, preview: preview)
    }

    /// Mask every code-shaped token, including a backup code without a second keyword.
    /// Work on the same compatibility-normalized text that the classifier inspected.
    private static func redactedPreview(_ text: String) -> String {
        let fullRange = NSRange(text.startIndex..., in: text)
        let redactions = NSMutableIndexSet()
        for match in previewTokens.matches(in: text, range: fullRange) {
            guard let range = Range(match.range, in: text) else { continue }
            let token = text[range]
            let digits = token.filter(\.isNumber).count
            if token.count >= 3 && (digits >= 2 || (digits == 1 && token.contains(where: \.isLetter))) {
                redactions.add(in: match.range)
            }
        }
        // A separately labelled backup can consist entirely of letters.
        for pattern in [pickup, pickupByCode, codeAfter, codeBefore, labeledBackup] {
            for match in pattern.matches(in: text, range: fullRange) {
                redactions.add(in: match.range(withName: "code"))
            }
        }
        let masked = NSMutableString(string: text)
        redactions.enumerateRanges(options: .reverse) { range, _ in
            masked.replaceCharacters(in: range, with: "••••")
        }
        let preview = masked as String
        return preview.count > 160 ? String(preview.prefix(160)) + "…" : preview
    }

    static func searches(for candidate: SMSCleanupCandidate, body: String) -> [String] {
        let text = body.precomposedStringWithCompatibilityMapping
        if candidate.category != .promotion,
           let code = codeMatch(candidate.category == .pickup ? [pickup, pickupByCode] : [codeAfter, codeBefore],
                                in: text, minimumDigits: candidate.category == .pickup ? 2 : 4)?.code {
            return code == candidate.searchTerm ? [code] : [code, candidate.searchTerm]
        }
        let parts = text.split(whereSeparator: { "。！？；!?,，；\n".contains($0) })
        if let phrase = parts.first(where: { $0.contains(candidate.searchTerm) }) {
            let query = String(phrase.prefix(42)).trimmingCharacters(in: .whitespacesAndNewlines)
            if query != candidate.searchTerm && !query.isEmpty { return [query, candidate.searchTerm] }
        }
        return [candidate.searchTerm]
    }

    private static func codeMatch(_ patterns: [NSRegularExpression], in text: String,
                                  minimumDigits: Int) -> (term: String, code: String)? {
        for pattern in patterns {
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let term = Range(match.range(withName: "term"), in: text),
                      let code = Range(match.range(withName: "code"), in: text),
                      text[code].filter(\.isNumber).count >= minimumDigits else { continue }
                return (String(text[term]), String(text[code]))
            }
        }
        return nil
    }

    private static func contains(_ pattern: NSRegularExpression, in text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // All patterns are fixed at build time.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}
