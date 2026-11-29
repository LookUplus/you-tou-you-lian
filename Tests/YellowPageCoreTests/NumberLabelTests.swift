import Foundation
import AppKit
import Contacts
import Testing
@testable import YellowPageCore

struct NumberLabelTests {
    private let person = Person(id: "bank", organization: "示例银行", phones: [
        Phone(id: "main", label: CNLabelWork, value: "+86 400-000-0001"),
        Phone(id: "direct", label: "我保留的标签", value: "95000")
    ])

    private func plan(_ cards: [CatalogPhone], people: [Person]? = nil) throws -> Plan {
        try Planner.make(observations: [], people: people ?? [person],
            config: ScanConfiguration(database: "fixture", since: .distantPast, container: "default",
                                      catalogNames: [person.organization], useLocalHistory: true, catalogPhones: cards))
    }

    @Test func declaredCatalogPurposesRequireTheSameCompanyAndNumber() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".vcf")
        defer { try? FileManager.default.removeItem(at: path) }
        let content = """
        BEGIN:VCARD
        VERSION:3.0
        FN:示例银行
        ORG:示例银行;
        item1.TEL:400-000-0001
        item1.X-ABLabel:信用卡客服
        item2.TEL:95000
        item2.X-ABLabel:理财服务
        END:VCARD

        """
        try Data(content.replacingOccurrences(of: "\n", with: "\r\n").utf8).write(to: path)
        let catalog = try VCardCatalog.read(at: path.path)
        let suggestion = try #require(plan(catalog.servicePhones).labelSuggestions.first)
        #expect(suggestion.proposedLabel == "信用卡客服")
        #expect(suggestion.existingPhone == person.phones.first)
        #expect(try plan(catalog.servicePhones).labelSuggestions.map(\.sender) == ["4000000001"])
        let conflicting = CatalogPhone(organization: "另一家银行", number: "4000000001", label: "客服")
        #expect(try plan(catalog.servicePhones + [conflicting]).labelSuggestions.isEmpty)
        let otherPurpose = CatalogPhone(organization: person.organization, number: "4000000001", label: "投诉")
        #expect(try plan(catalog.servicePhones + [otherPurpose]).labelSuggestions.isEmpty)
        let duplicate = Person(id: "other", container: "other-account", organization: "另一家", phones: [person.phones[0]])
        #expect(try plan(catalog.servicePhones, people: [person, duplicate]).labelSuggestions.isEmpty)
    }

    @Test func genericLabelAndAmbiguousSignatureDoNotInventAPurpose() throws {
        let generic = CatalogPhone(organization: person.organization, number: "4000000001", label: CNLabelWork)
        #expect(try plan([generic]).labelSuggestions.isEmpty)
        #expect(NumberLabels.smsLabel(signatures: ["示例银行", "示例银行会员"], organization: person.organization) == nil)
        #expect(NumberLabels.smsLabel(signatures: ["示例银行有限公司"], organization: person.organization) == nil)
    }

    @Test func staleOrUncertainLabelUpdatesNeverOverwriteALaterLabel() throws {
        let request = CatalogPhone(organization: person.organization, number: "4000000001", label: "信用卡客服")
        let original = try plan([request])
        var edited = person
        edited.phones[0].label = "后来填写的标签"
        let refreshed = try plan([request], people: [edited])
        #expect(throws: Failure.self) { try Planner.validateForApply(original, refreshed: refreshed, people: [edited]) }

        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: path) }
        let repo = MemoryContacts([person])
        repo.failAfter = true
        #expect(throws: Failure.self) {
            try MutationEngine.apply(original.changes, plan: original, repository: repo, writer: "native", journalPath: path.path)
        }
        #expect(try MutationEngine.reconcile(journalPath: path.path, people: repo.records).entries.first?.state == "verifiedPresent")
        repo.failAfter = false
        _ = try MutationEngine.undo(journalPath: path.path, repository: repo)
        #expect(repo.records.first?.phones[0].label == "信用卡客服")
    }

    @Test func labelWritersPreserveTheExistingFieldIdentity() throws {
        let value = CNLabeledValue(label: CNLabelWork, value: CNPhoneNumber(stringValue: person.phones[0].value))
        let renamed = value.settingLabel("信用卡客服")
        #expect(renamed.identifier == value.identifier)
        #expect(renamed.value == value.value)

        var phones = person.phones
        phones[0].label = "信用卡客服"
        let source = ContactsScript.replacementScript(person, phones: phones)
        #expect(source.contains("set label of item 1 of matchingPhones"))
        #expect(!source.contains("delete") && !source.contains("make new phone"))
        let script = try #require(NSAppleScript(source: source))
        var error: NSDictionary?
        let compiled = script.compileAndReturnError(&error)
        #expect(compiled, Comment(rawValue: String(describing: error)))
        var updated = person
        updated.phones = phones
        phones[0].label = nil
        let restore = ContactsScript.replacementScript(updated, phones: phones)
        #expect(restore.contains("to missing value"))
        let undo = try #require(NSAppleScript(source: restore))
        let undoCompiled = undo.compileAndReturnError(&error)
        #expect(undoCompiled, Comment(rawValue: String(describing: error)))
    }
}
