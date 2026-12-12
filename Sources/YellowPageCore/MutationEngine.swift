import Foundation
import Darwin

public struct PhoneLabelEdit: Codable, Equatable {
    public let original: Phone
    public let label: String

    var updated: Phone {
        Phone(id: original.id, label: label, value: original.value)
    }
}

public struct JournalEntry: Codable {
    public var before: Person
    public var requested: [String]
    public var added: [Phone]
    public var state: String
    public var labelEdits: [PhoneLabelEdit]? = nil
}
public struct Journal: Codable {
    public var version = 1
    public var createdAt: Date
    public var writer: String
    public var planDigest: String
    public var entries: [JournalEntry]
    public var failure: String?
    var hasSupportedVersion: Bool {
        version == 2 || (version == 1 && entries.allSatisfy { $0.labelEdits?.isEmpty != false })
    }
}

public enum MutationEngine {
    @discardableResult public static func apply(_ decisions: [Decision], plan: Plan, repository: ContactRepository,
                                               writer: String, journalPath: String) throws -> Journal {
        guard plan.version == 1, !decisions.isEmpty,
              Set(decisions.map(\.sender)).count == decisions.count,
              decisions.allSatisfy({ valid($0, container: plan.configuration.container) }) else {
            throw Failure("变更清单无效，请重新扫描。")
        }
        let version = decisions.contains { $0.status == .relabel } ? 2 : 1
        var journal = Journal(version: version, createdAt: Date(), writer: writer, planDigest: try JSONFile.digest(plan), entries: [])
        try JSONFile.write(journal, to: journalPath)
        let groups = Dictionary(grouping: decisions, by: { $0.contactID! })
        for id in groups.keys.sorted() {
            let rows = groups[id]!
            // Use one fresh snapshot per card for both the target and cross-account duplicates.
            let people = try repository.people()
            guard let before = rows.first?.before, rows.allSatisfy({ $0.before == before }),
                  let current = people.first(where: { $0.id == id }), current == before else {
                throw Failure("写入前名片已变化；已完成的操作记录在 \(journalPath)。")
            }
            // Check other cards again to catch changes between the scan and this write.
            let requested = Set(rows.map(\.sender))
            guard !people.contains(where: { person in
                person.id != id && person.phones.contains { phone in
                    guard let number = TextRules.dialableNumber(phone.value) else { return false }
                    return requested.contains(number)
                }
            }) else { throw Failure("号码已被保存到其他名片，停止写入。操作记录：\(journalPath)") }
            let additions = rows.filter { $0.status == .add }.map {
                Phone(id: "new:" + UUID().uuidString, label: $0.labelForAddition, value: $0.sender)
            }
            let edits = rows.compactMap { row -> PhoneLabelEdit? in
                guard row.status == .relabel, let phone = row.existingPhone, let label = row.proposedLabel else { return nil }
                return PhoneLabelEdit(original: phone, label: label)
            }
            let expected = applying(edits, to: before.phones)
            let labels = Dictionary(uniqueKeysWithValues: additions.map { ($0.value, $0.label ?? "短信") })
            journal.entries.append(JournalEntry(before: before, requested: additions.map(\.value), added: [], state: "prepared",
                                               labelEdits: edits.isEmpty ? nil : edits))
            try JSONFile.write(journal, to: journalPath, overwrite: true)
            let index = journal.entries.count - 1
            do {
                let after = try repository.replacePhones(of: before, with: expected + additions)
                let existingIDs = Set(before.phones.map(\.id))
                let added = after.phones.filter { !existingIDs.contains($0.id) }
                guard after.id == before.id, after.organization == before.organization, after.container == before.container,
                      after.isCompany == before.isCompany, Set(expected).isSubset(of: Set(after.phones)),
                      after.phones.count == expected.count + additions.count,
                      added.count == additions.count,
                      Set(added.compactMap { TextRules.senderNumber($0.value) }) == Set(labels.keys),
                      added.allSatisfy({ field in
                          guard let number = TextRules.senderNumber(field.value) else { return false }
                          return field.label == labels[number]
                      }) else {
                    throw Failure("保存后的号码或标签与计划不一致，请核对这张名片。")
                }
                journal.entries[index].added = added
                journal.entries[index].state = "applied"
                try JSONFile.write(journal, to: journalPath, overwrite: true)
            } catch {
                journal.failure = String(describing: error)
                // A write may have reached the system before throwing. Never automatically retry or delete an uncertain entry.
                try? JSONFile.write(journal, to: journalPath, overwrite: true)
                throw Failure("\(error)\n操作记录：\(journalPath)。prepared 条目表示保存结果未确认，需要人工核对；不要重复执行旧计划。")
            }
        }
        return journal
    }

    private static func valid(_ row: Decision, container: String) -> Bool {
        guard let before = row.before, before.id == row.contactID, before.container == container,
              before.organization == row.contactName, before.isCompany,
              row.sender == TextRules.dialableNumber(row.sender) else { return false }
        switch row.status {
        case .add:
            return TextRules.isSender(row.sender) && row.existingPhone == nil
                && NumberLabels.safeLabel(row.labelForAddition) == row.labelForAddition
                && !before.phones.contains { TextRules.dialableNumber($0.value) == row.sender }
        case .relabel:
            guard let phone = row.existingPhone, let label = row.proposedLabel,
                  before.phones.contains(phone), TextRules.dialableNumber(phone.value) == row.sender else { return false }
            return (TextRules.isSender(phone.value) || NumberLabels.serviceNumber(phone.value) != nil)
                && NumberLabels.safeLabel(label) == label && phone.label != label
        default:
            return false
        }
    }

    private static func applying(_ edits: [PhoneLabelEdit], to phones: [Phone]) -> [Phone] {
        phones.map { phone in edits.first(where: { $0.original.id == phone.id })?.updated ?? phone }
    }

    /// Resolve only observable facts. A number found later is never attributed to this
    /// uncertain write, so it cannot acquire automatic undo permission retroactively.
    @discardableResult public static func reconcile(journalPath: String, people: [Person]) throws -> Journal {
        var journal = try JSONFile.read(Journal.self, from: journalPath)
        guard journal.hasSupportedVersion else { throw Failure("不支持此操作记录版本。") }
        var changed = false
        for index in journal.entries.indices where ["prepared", "notApplied", "verifiedPresent"].contains(journal.entries[index].state) {
            let entry = journal.entries[index]
            let edits = entry.labelEdits ?? []
            guard (!entry.requested.isEmpty || !edits.isEmpty), entry.added.isEmpty else { continue }
            var state = "prepared"
            if let current = people.first(where: { $0.id == entry.before.id }),
               current.container == entry.before.container, current.organization == entry.before.organization,
               current.isCompany == entry.before.isCompany {
                let values = Set(current.phones.compactMap { TextRules.dialableNumber($0.value) })
                if current == entry.before && entry.requested.allSatisfy({ !values.contains($0) }) {
                    state = "notApplied"
                } else if Set(applying(edits, to: entry.before.phones)).isSubset(of: Set(current.phones))
                            && entry.requested.allSatisfy(values.contains) {
                    state = "verifiedPresent"
                }
            }
            if state != entry.state { journal.entries[index].state = state; changed = true }
        }
        if changed { try JSONFile.write(journal, to: journalPath, overwrite: true) }
        return journal
    }

    @discardableResult public static func undo(journalPath: String, repository: ContactRepository) throws -> Journal {
        var journal = try JSONFile.read(Journal.self, from: journalPath)
        guard journal.hasSupportedVersion else { throw Failure("不支持此操作记录版本。") }
        let current = try repository.people()
        // Preflight all entries before the first removal.
        for entry in journal.entries where entry.state == "applied" {
            _ = try undoTarget(entry, people: current)
        }
        for index in journal.entries.indices where journal.entries[index].state == "applied" {
            let entry = journal.entries[index]
            let (person, remaining) = try undoTarget(entry, people: repository.people())
            if person.phones != remaining {
                let after = try repository.replacePhones(of: person, with: remaining)
                guard after.id == person.id, after.container == person.container,
                      after.organization == person.organization, after.isCompany == person.isCompany,
                      after.phones.count == remaining.count, Set(after.phones) == Set(remaining) else {
                    throw Failure("撤销后读回的名片或号码与预期不符，已停止。")
                }
            }
            journal.entries[index].state = "undone"
            try JSONFile.write(journal, to: journalPath, overwrite: true)
        }
        return journal
    }
    private static func undoTarget(_ entry: JournalEntry, people: [Person]) throws -> (Person, [Phone]) {
        guard let person = people.first(where: { $0.id == entry.before.id }), person.container == entry.before.container,
              person.organization == entry.before.organization, person.isCompany == entry.before.isCompany else { throw Failure("名片已删除、移动或改名，撤销已停止：\(entry.before.organization)") }
        let edits = entry.labelEdits ?? []
        guard (!entry.added.isEmpty || !edits.isEmpty), entry.added.count == entry.requested.count,
              Set(entry.added.compactMap { TextRules.senderNumber($0.value) }) == Set(entry.requested),
              Set(entry.added.map(\.id)).count == entry.added.count,
              Set(entry.requested).count == entry.requested.count,
              entry.added.allSatisfy({ added in
                  !entry.before.phones.contains(where: { $0.id == added.id || $0.value == added.value })
              }),
              Set(edits.map(\.original.id)).count == edits.count,
              edits.allSatisfy({ entry.before.phones.contains($0.original) && $0.updated != $0.original
                  && NumberLabels.safeLabel($0.label) == $0.label }) else { throw Failure("操作记录不完整，无法自动撤销。") }
        for added in entry.added {
            // Older versions could add an ASCII duplicate of a full-width number. Its original
            // field belongs to the user and must still be identifiable before undoing this entry.
            guard let number = TextRules.senderNumber(added.value) else { throw Failure("操作记录包含无效号码，无法自动撤销。") }
            let originals = entry.before.phones.filter { TextRules.dialableNumber($0.value) == number }
            guard originals.allSatisfy(person.phones.contains) else {
                throw Failure("名片中原有的同号码字段已变化，撤销已停止：\(person.organization)")
            }
            if let field = person.phones.first(where: { $0.id == added.id }) {
                guard field == added else { throw Failure("新增号码后来被编辑，保留该号码并停止撤销：\(person.organization)") }
            } else if person.phones.contains(where: { TextRules.dialableNumber($0.value) == number && !originals.contains($0) }) {
                throw Failure("号码仍存在，但字段标识变化，无法确认归属：\(person.organization)。请人工处理。")
            }
        }
        for edit in edits {
            guard let field = person.phones.first(where: { $0.id == edit.original.id }),
                  field == edit.updated || field == edit.original else {
                throw Failure("号码或标签后来被编辑，撤销已停止：\(person.organization)")
            }
        }
        let ids = Set(entry.added.map { $0.id })
        let remaining = person.phones.filter { !ids.contains($0.id) }.map { phone in
            edits.first(where: { $0.original.id == phone.id })?.original ?? phone
        }
        return (person, remaining)
    }
}

/// Serializes this tool's writes. Other apps can still edit Contacts concurrently.
public final class RunLock {
    private let descriptor: Int32
    public init(path: String? = nil) throws {
        let path = path ?? (NSTemporaryDirectory() + "yellowpage-\(getuid()).lock")
        descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw Failure("无法创建运行锁。") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor); throw Failure("另一个 yellowpage 正在写入，请等它完成。")
        }
    }
    deinit { flock(descriptor, LOCK_UN); close(descriptor) }
}
