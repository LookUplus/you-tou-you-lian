import Foundation
import Testing
@testable import YellowPageCore

struct PhoneIdentityTests {
    private let number = "10600001234"
    private let next = "10600009999"
    private let formatted = "＋８６\u{00a0}１０６－００００\u{202f}１２３４"

    private func plan(_ numbers: [String], signature: String, people: [Person], catalogPhones: [CatalogPhone] = []) throws -> Plan {
        try Planner.make(observations: numbers.map { Observation(sender: $0, date: Date(), signature: signature) },
                         people: people, config: ScanConfiguration(database: "fixture", since: .distantPast,
                         container: "default", catalogNames: ["甲服务"], useLocalHistory: true, catalogPhones: catalogPhones))
    }

    @Test func countryCodesWidthAndTypographyDoNotDuplicateSavedSenders() throws {
        let company = Person(id: "company", organization: "甲服务", phones: [Phone(id: "saved", value: formatted)])
        let result = try plan([number, formatted, "００８６ (１０６) ００００-１２３４"], signature: "甲服务", people: [company])
        #expect(result.decisions.count == 1)
        #expect(result.decisions.first?.status == .alreadySaved)
        #expect(result.decisions.first?.messageCount == 3)
        #expect(result.decisions.first?.sender == number)
    }

    @Test func aNumberInAnotherAccountBlocksAdditionIncludingImmediatelyBeforeSave() throws {
        let company = Person(id: "company", organization: "甲服务")
        let other = Person(id: "private", container: "work", organization: "", isCompany: false,
                           phones: [Phone(id: "already-there", value: formatted)])
        let result = try plan([number], signature: "甲服务", people: [company, other])
        #expect(result.additions.isEmpty)
        let original = try plan([number], signature: "甲服务", people: [company])
        let repo = MemoryContacts([company, other])
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        #expect(throws: Failure.self) { try MutationEngine.apply(original.additions, plan: original,
                                                                repository: repo, writer: "test", journalPath: path.path) }
        #expect(repo.records == [company, other])
    }

    @Test func extensionsAndListsNeverSupplySenderOrOwnershipEvidence() throws {
        for value in ["1060000;1234", "1060000转1234", "1060000,1234", "1060000/1234", "1060000\n1234",
                      "+1 0600001234", "1060000+1234", "+86+10600001234", "10600001234 10600009999",
                      "10600001234－１０６００００９９９９", "10600001234 008610600009999", "10600001234 10086"] {
            #expect(TextRules.dialableNumber(value) == nil)
            #expect(!TextRules.isSender(value))
        }
        let company = Person(id: "company", organization: "甲服务", phones: [Phone(id: "extension", value: "1060000转1234")])
        let result = try plan([number, next], signature: "乙品牌", people: [company])
        #expect(result.decisions.map(\.status) == [.unknownSignature, .unknownSignature])
    }

    @Test func serviceLabelUsesEquivalentFormattedNumberAndRetainsItsOriginalValue() throws {
        let phone = Phone(id: "c", label: "工作", value: "＋８６　４００－１２３－４５６７")
        let company = Person(id: "c", organization: "甲服务", phones: [phone])
        let catalog = [CatalogPhone(organization: "甲服务", number: "4001234567", label: "售后")]
        let decision = try #require(plan([], signature: "", people: [company], catalogPhones: catalog).labelSuggestions.first)
        #expect(decision.proposedLabel == "售后")
        #expect(decision.existingPhone == phone)
        #expect(NumberLabels.serviceNumber("９５５５５") == "95555")
        #expect(NumberLabels.serviceNumber("95555转1") == nil)
    }

    @Test func formattedSaveReadbackRetainsRawFieldForUndo() throws {
        let company = Person(id: "c", organization: "甲服务")
        let repo = FormattingContacts(company: company, formatted: formatted)
        let result = try plan([number], signature: "甲服务", people: [company])
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let record = try MutationEngine.apply(result.additions, plan: result, repository: repo, writer: "test", journalPath: path.path)
        #expect(record.entries.first?.state == "applied")
        #expect(record.entries.first?.added.first?.value == formatted)
        #expect(try MutationEngine.undo(journalPath: path.path, repository: repo).entries.first?.state == "undone")
        #expect(repo.company == company)
    }

    @Test func oldJournalCanUndoOnlyItsAddedDuplicateLeavingTheOriginalFullWidthField() throws {
        let original = Phone(id: "user", label: "原始标签", value: formatted)
        let duplicate = Phone(id: "tool", label: "短信", value: number)
        let before = Person(id: "brand", organization: "甲服务", phones: [original])
        var after = before
        after.phones.append(duplicate)
        let repo = MemoryContacts([after])
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let journal = Journal(createdAt: Date(), writer: "test", planDigest: "fixture",
                              entries: [JournalEntry(before: before, requested: [number], added: [duplicate], state: "applied")])
        try JSONFile.write(journal, to: path.path)
        #expect(try MutationEngine.undo(journalPath: path.path, repository: repo).entries.first?.state == "undone")
        #expect(repo.records == [before])
    }
}

private final class FormattingContacts: ContactRepository {
    var company: Person
    let formatted: String

    init(company: Person, formatted: String) {
        self.company = company
        self.formatted = formatted
    }

    func people() throws -> [Person] { [company] }

    func replacePhones(of expected: Person, with phones: [Phone]) throws -> Person {
        try #require(expected == company)
        company.phones = phones.map { phone in
            phone.id.hasPrefix("new:") ? Phone(id: "normalized", label: phone.label, value: formatted) : phone
        }
        return company
    }
}
