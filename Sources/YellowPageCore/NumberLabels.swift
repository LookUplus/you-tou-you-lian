import Foundation
import Contacts

public struct CatalogPhone: Codable, Hashable {
    public let organization: String
    public let number: String
    public let label: String?

    public init(organization: String, number: String, label: String?) {
        self.organization = organization
        self.number = number
        self.label = label
    }
}

enum NumberLabels {
    private static let genericServiceLabels: Set<String> = Set([
        "", "工作", "手机", "移动电话", "电话", "公司", "其他", "其它", "主要", "语音",
        "work", "mobile", "cell", "voice", "tel", "main", "other",
        CNLabelWork, CNLabelOther, CNLabelPhoneNumberMobile, CNLabelPhoneNumberMain
    ].map(TextRules.name))

    static func serviceNumber(_ value: String) -> String? {
        guard let number = TextRules.dialableNumber(value) else { return nil }
        if number.hasPrefix("95"), (5...8).contains(number.count) { return number }
        if number.hasPrefix("400"), number.count == 10 { return number }
        return nil
    }

    static func safeLabel(_ value: String?) -> String? {
        guard let label = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              label.count <= 36, label.contains(where: \.isLetter),
              !label.hasPrefix("_$!<"), !label.contains("://"),
              label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return label
    }

    static func smsLabel(signatures: [String], organization: String) -> String? {
        let names = Set(signatures.map(SignatureMatcher.key))
        guard names.count == 1, let alias = names.first, alias.count >= 2,
              alias != SignatureMatcher.key(organization) else { return nil }
        return signatures.compactMap(safeLabel).first
    }

    static func isGenericSMS(_ label: String?) -> Bool {
        let name = TextRules.name(label ?? "")
        return name.isEmpty || name == "短信" || name == "sms"
    }

    static func isGenericService(_ label: String?) -> Bool {
        genericServiceLabels.contains(TextRules.name(label ?? ""))
    }

    static func catalogLabel(for organization: String, sources: [CatalogPhone]) -> String? {
        let names = Set(sources.map { SignatureMatcher.key($0.organization) })
        guard names == [SignatureMatcher.key(organization)] else { return nil }
        let purposes = Set(sources.compactMap { source in
            isGenericService(source.label) ? nil : safeLabel(source.label)
        })
        return purposes.count == 1 ? purposes.first : nil
    }
}
