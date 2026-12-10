import Foundation
import Testing
@testable import YellowPageCore

struct LocalMatchingTests {
    private let saved = "10600000001"
    private let new = "10600000002"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var brand: Person {
        Person(id: "brand", organization: "云岸出行", phones: [Phone(id: "existing", value: saved)])
    }

    private func row(_ signature: String?, from sender: String, flagged: Bool = false, daysAgo: Double = 0) -> Observation {
        Observation(sender: sender, date: now.addingTimeInterval(-daysAgo * 86400), signature: signature, flagged: flagged)
    }

    private func plan(_ rows: [Observation], people: [Person], catalog: [String] = ["云岸出行"]) throws -> Plan {
        try Planner.make(observations: rows, people: people, config: ScanConfiguration(database: "fixture",
            since: now.addingTimeInterval(-86400), container: "default", catalogNames: catalog, useLocalHistory: true), now: now)
    }

    @Test func aPreviouslySavedNumberTeachesASubBrandEvenOutsideScanDates() throws {
        let result = try plan([row("云岸接送", from: saved, daysAgo: 50), row("云岸接送", from: new)],
                              people: [brand], catalog: ["另一企业"])
        let suggestion = try #require(result.additions.first)
        #expect(suggestion.contactID == brand.id)
        #expect(suggestion.requiresReview == true)
        #expect(suggestion.labelForAddition == "云岸接送")
    }

    @Test func knownVariantsMayCoexistButAnUnrelatedSignatureBlocksTheNumber() throws {
        let base = [row("云岸接送", from: saved), row("云岸接送", from: new), row("云岸 出行", from: new)]
        #expect(try plan(base, people: [brand]).additions.count == 1)
        let conflict = try plan(base + [row("另一企业", from: new)], people: [brand])
        #expect(conflict.decisions.first { $0.sender == new }?.status == .conflictingSignatures)
    }

    @Test func sharedOrFlaggedNumbersCannotTeachAnAlias() throws {
        let other = Person(id: "other", container: "other-account", organization: "另一个品牌",
                           phones: [Phone(id: "also-saved", value: saved)])
        let probe = row("云岸接送", from: new)
        #expect(try plan([row("云岸接送", from: saved), probe], people: [brand, other]).additions.isEmpty)
        #expect(try plan([row("云岸接送", from: saved, flagged: true), probe], people: [brand]).additions.isEmpty)
        #expect(try plan([row("云岸接送", from: saved), row(nil, from: saved), probe], people: [brand]).additions.isEmpty)
    }

    @Test func ambiguousAliasDoesNotOverrideNameEvidence() throws {
        let other = Person(id: "other", organization: "云岸接送")
        let result = try plan([row("云岸接送", from: saved), row("云岸接送", from: new)], people: [brand, other])
        #expect(result.decisions.first { $0.sender == new }?.status == .ambiguousContact)
    }

    @Test func typographyAndLegalSuffixCanDifferWithoutSubstringMatching() throws {
        let result = try plan([row("云岸－出行有限公司", from: new)], people: [brand])
        #expect(result.additions.first?.requiresReview == true)
        #expect(try plan([row("云岸出行优选", from: new)], people: [brand]).additions.isEmpty)
        #expect(TextRules.signature("\u{fffc}［云岸出行］内容") == "云岸出行")
    }

    @Test func groupingKeepsCountsDatesAndHistoricalConflictsAcrossNumberFormats() throws {
        let rows = [row("云岸出行", from: new, daysAgo: 2), row("云岸出行", from: "+86 " + new),
                    row("另一企业", from: "0086 " + new, daysAgo: 90)]
        let result = try plan(rows, people: [brand])
        let decision = try #require(result.decisions.first)
        #expect(result.decisions.count == 1)
        #expect(decision.sender == new)
        #expect(decision.messageCount == 3)
        #expect(decision.lastDate == now)
        #expect(decision.status == .conflictingSignatures)
    }

    @Test func ambiguousRefreshedRecordsCannotAuthorizeAWrite() throws {
        let original = try plan([row("云岸出行", from: new)], people: [brand])
        var refreshed = original
        refreshed.decisions += original.decisions
        #expect(throws: Failure.self) { try Planner.validateForApply(original, refreshed: refreshed, people: [brand]) }
        #expect(throws: Failure.self) { try Planner.validateForApply(original, refreshed: original, people: [brand, brand]) }
    }

    @Test func changedAliasEvidenceInvalidatesAReviewedPlan() throws {
        let first = try plan([row("云岸接送", from: saved), row("云岸接送", from: new)], people: [brand])
        let second = try plan([row("云岸接送", from: saved, flagged: true), row("云岸接送", from: new)], people: [brand])
        #expect(throws: Failure.self) { try Planner.validateForApply(first, refreshed: second, people: [brand]) }
    }
}

struct OfficialCatalogTests {
    @Test func anInvalidDownloadPreservesThePreviousCatalog() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = OfficialCatalog(directory: directory)
        let valid = Data("BEGIN:VCARD\r\nVERSION:3.0\r\nFN:云岸出行\r\nORG:云岸出行\r\nEND:VCARD\r\n".utf8)
        #expect(try source.replaceCache(with: valid) == 1)
        for data in [Data("<html>error</html>".utf8), Data(valid.dropLast(12))] {
            #expect(throws: Failure.self) { try source.replaceCache(with: data) }
            #expect(try Data(contentsOf: source.file) == valid)
        }
        #expect(try source.cached() == 1)
    }

    @Test func releaseRedirectsStayOnGitHubOverHTTPS() {
        #expect(OfficialCatalog.isAllowed(OfficialCatalog.upstream))
        #expect(OfficialCatalog.isAllowed(URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/1/2")!))
        #expect(!OfficialCatalog.isAllowed(URL(string: "http://github.com/metowolf/vCards/releases/latest/download/default.vcf")!))
        #expect(!OfficialCatalog.isAllowed(URL(string: "https://github.com/other/repo/releases/latest/download/default.vcf")!))
        #expect(!OfficialCatalog.isAllowed(URL(string: "https://release-assets.githubusercontent.com.example.com/default.vcf")!))
    }
}
