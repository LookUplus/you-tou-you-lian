import Foundation
import Testing
@testable import YellowPageCore
@testable import YellowPageApp

@Suite(.serialized) struct CustomAliasesFileTests {
    private func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("yellowpage-alias-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func missingOrBlankOnlyAliasFileReturnsNil() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try CustomAliases.load(from: dir) == nil)
        try Data("{\"  \": \"目标\", \"签名\": \"   \"}".utf8).write(to: dir.appendingPathComponent("aliases.json"))
        #expect(try CustomAliases.load(from: dir) == nil)
    }

    @Test func validAliasFileIsTrimmedAndConflictVariantsRejected() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("aliases.json")
        try Data("{\" 示例收银 \": \" 示例外卖 \"}".utf8).write(to: file)
        #expect(try CustomAliases.load(from: dir) == ["示例收银": "示例外卖"])

        try Data("{\"示例 收银\": \"甲企业\", \"示例收银\": \"乙企业\"}".utf8).write(to: file)
        #expect(throws: Failure.self) { _ = try CustomAliases.load(from: dir) }
    }

    @Test func malformedOversizedOrNonObjectAliasFilesFailClosed() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("aliases.json")
        for bad in ["{broken", "[\"甲\",\"乙\"]", "{\"长\": \"\(String(repeating: "甲", count: 129))\"}"] {
            try Data(bad.utf8).write(to: file)
            #expect(throws: Failure.self) { _ = try CustomAliases.load(from: dir) }
        }
    }

    @Test func scanConfigurationRoundTripsAndDecodesLegacyPlansWithoutCustomAliases() throws {
        var config = ScanConfiguration(database: "fixture", since: Date(timeIntervalSince1970: 100), container: "c")
        #expect(config.customAliases == nil)
        let legacyJSON = """
        {"database":"fixture","since":"1970-01-01T00:01:40Z","container":"c"}
        """.data(using: .utf8)!
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decodedLegacy = try decoder.decode(ScanConfiguration.self, from: legacyJSON)
        #expect(decodedLegacy.customAliases == nil)

        config.customAliases = ["子品牌": "目标企业"]
        let data = try JSONFile.data(config)
        let roundTrip = try decoder.decode(ScanConfiguration.self, from: data)
        #expect(roundTrip.customAliases == ["子品牌": "目标企业"])
    }
}

@Suite(.serialized) struct CustomAliasPlannerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func plan(observations: [Observation], people: [Person], aliases: [String: String],
                      catalog: [String] = ["示例外卖"]) throws -> Plan {
        try Planner.make(observations: observations, people: people,
            config: ScanConfiguration(database: "fixture", since: now.addingTimeInterval(-86400), container: "default",
                catalogNames: catalog, useLocalHistory: true, customAliases: aliases), now: now)
    }

    @Test func customAliasMapsSubBrandWithSignatureLabelAndReview() throws {
        let person = Person(id: "mt", organization: "示例外卖")
        let p = try plan(observations: [Observation(sender: "10600009901", date: now, signature: "示例收银")],
                         people: [person], aliases: ["示例收银": "示例外卖"])
        let d = try #require(p.decisions.first)
        #expect(d.status == .add)
        #expect(d.contactID == "mt")
        #expect(d.requiresReview == true)
        #expect(d.reason == "根据自定义别名匹配")
        #expect(d.proposedLabel == "示例收银")
        #expect(d.labelForAddition == "示例收银")
    }

    @Test func customAliasCanTargetCompanyOutsideOfficialCatalog() throws {
        let person = Person(id: "local", organization: "本地专属企业")
        let p = try plan(observations: [Observation(sender: "10600009902", date: now, signature: "专属子服务")],
                         people: [person], aliases: ["专属子服务": "本地专属企业"], catalog: ["黄页其他企业"])
        #expect(p.additions.map(\.contactID) == ["local"])
        #expect(p.additions.first?.requiresReview == true)
    }

    @Test func customAliasConflictWithExactNameBecomesAmbiguousNotOverridden() throws {
        let people = [Person(id: "a", organization: "示例外卖"), Person(id: "b", organization: "示例收银")]
        let p = try plan(observations: [Observation(sender: "10600009903", date: now, signature: "示例收银")],
                         people: people, aliases: ["示例收银": "示例外卖"])
        #expect(p.additions.isEmpty)
        #expect(p.decisions.first?.status == .ambiguousContact)
    }

    @Test func ambiguousTargetNameInAliasNeverSelectsArbitraryCard() throws {
        let people = [Person(id: "a", organization: "同名企业"), Person(id: "b", organization: "同名企业")]
        let p = try plan(observations: [Observation(sender: "10600009904", date: now, signature: "某子品牌")],
                         people: people, aliases: ["某子品牌": "同名企业"])
        #expect(p.additions.isEmpty)
        #expect(p.decisions.first?.status == .unknownSignature)
    }

    @Test func customAliasNeverBypassesHistoryFlagsOrPeriodGuards() throws {
        let person = Person(id: "mt", organization: "示例外卖")
        let alias = ["示例收银": "示例外卖"]
        let flagged = try plan(observations: [
            Observation(sender: "10600009905", date: now, signature: "示例收银"),
            Observation(sender: "10600009905", date: now.addingTimeInterval(-3600), signature: "示例收银", flagged: true)],
            people: [person], aliases: alias)
        #expect(flagged.decisions.first?.status == .flagged)

        let unsigned = try plan(observations: [
            Observation(sender: "10600009905", date: now, signature: "示例收银"),
            Observation(sender: "10600009905", date: now.addingTimeInterval(-60), signature: nil)],
            people: [person], aliases: alias)
        #expect(unsigned.decisions.first?.status == .unsigned)

        let outside = try plan(observations: [Observation(sender: "10600009905", date: now.addingTimeInterval(-86400 * 5), signature: "示例收银")],
                              people: [person], aliases: alias)
        #expect(outside.decisions.first?.status == .outsidePeriod)
    }

    @Test func customAliasDecisionsValidateApplyAndUndoSafely() throws {
        let person = Person(id: "mt", organization: "示例外卖", phones: [Phone(id: "old", label: "工作", value: "4000000001")])
        let p = try plan(observations: [Observation(sender: "10600009906", date: now, signature: "示例收银")],
                         people: [person], aliases: ["示例收银": "示例外卖"])
        let repo = MemoryContacts([person])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yellowpage-alias-journal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("record.json").path

        let validated = try Planner.validateForApply(p, refreshed: p, people: [person])
        #expect(validated.count == 1)
        let applied = try MutationEngine.apply(validated, plan: p, repository: repo, writer: "native", journalPath: path)
        #expect(applied.entries[0].added.first?.label == "示例收银")
        _ = try MutationEngine.undo(journalPath: path, repository: repo)
        #expect(repo.records == [person])
    }
}

@Suite struct HeadlessParserTests {
    @Test func onlyHeadlessPrefixIsAccepted() throws {
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse([]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["scan"]) }
        #expect(try HeadlessParser.parse(["--headless"]).command == .help)
    }

    @Test func doctorAccountsAndHelpParseLogsAndRejectExtras() throws {
        let inv = try HeadlessParser.parse(["--headless", "doctor", "--log", "/tmp/doctor.log"])
        #expect(inv.command == .doctor)
        #expect(inv.logPath == "/tmp/doctor.log")
        #expect(try HeadlessParser.parse(["--headless", "accounts"]).command == .accounts)
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "doctor", "extra"]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "doctor", "--yes"]) }
    }

    @Test func scanRequiresOutAndContainerAndValidatesDates() throws {
        let inv = try HeadlessParser.parse(["--headless", "scan", "--out", "/tmp/p.json", "--container", "c1", "--since", "2026-12-01"])
        if case .scan(let container, let out, let since, _) = inv.command {
            #expect(container == "c1")
            #expect(out == "/tmp/p.json")
            #expect(since != nil)
        } else {
            Issue.record("expected scan command")
        }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "scan", "--container", "c1"]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "scan", "--out", "/tmp/p.json"]) }
        #expect(throws: Failure.self) {
            _ = try HeadlessParser.parse(["--headless", "scan", "--out", "/tmp/p.json", "--container", "c1", "--since", "2999-01-01"])
        }
        #expect(throws: Failure.self) {
            _ = try HeadlessParser.parse(["--headless", "scan", "--out", "/tmp/p.json", "--container", "c1", "--since", "2026-02-30"])
        }
        #expect(throws: Failure.self) {
            _ = try HeadlessParser.parse(["--headless", "scan", "--out", "/tmp/a", "--out", "/tmp/b", "--container", "c1"])
        }
    }

    @Test func applyRequiresYesAndExactlyOneExplicitSelectionSource() throws {
        #expect(throws: Failure.self) {
            _ = try HeadlessParser.parse(["--headless", "apply", "--plan", "/tmp/p.json", "--selected", "10600000001"])
        }
        #expect(throws: Failure.self) {
            _ = try HeadlessParser.parse(["--headless", "apply", "--plan", "/tmp/p.json", "--yes"])
        }
        #expect(throws: Failure.self) {
            _ = try HeadlessParser.parse(["--headless", "apply", "--plan", "/tmp/p.json", "--yes",
                                          "--selected", "10600000001", "--selected-file", "/tmp/list.txt"])
        }
        let fw = String("10600000002".map { ch in Character(UnicodeScalar(0xFF10 + ch.wholeNumberValue!)!) })
        let inv = try HeadlessParser.parse(["--headless", "apply", "--plan", "/tmp/p.json", "--yes",
                                            "--selected", "10600000001, \(fw)", "--writer", "contacts-app"])
        #expect(inv.command == HeadlessCommand.apply(plan: "/tmp/p.json", selection: .inline("10600000001, \(fw)"), writer: "contacts-app"))
        #expect(try HeadlessParser.loadSelected(.inline("10600000001, \(fw)")) == Set(["10600000001", "10600000002"]))
        #expect(try HeadlessParser.loadSelected(.inline("10600000001")) == Set(["10600000001"]))

        let auto = try HeadlessParser.parse(["--headless", "apply", "--plan", "/tmp/p.json", "--yes", "--selected-file", "/tmp/list.txt"])
        if case .apply(_, _, let writer) = auto.command { #expect(writer == "automatic") }
        else { Issue.record("expected apply command") }

        #expect(throws: Failure.self) { _ = try HeadlessParser.loadSelected(.inline("abc")) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.loadSelected(.inline("   ")) }
    }

    @Test func loadSelectedReadsNonEmptyUTF8FileAndRejectsMissingFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yellowpage-sel-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("selected.txt")
        try Data("10600000001\n10600000002\n".utf8).write(to: file)
        #expect(try HeadlessParser.loadSelected(.file(file.path)) == Set(["10600000001", "10600000002"]))
        #expect(throws: Failure.self) { _ = try HeadlessParser.loadSelected(.file(dir.appendingPathComponent("missing.txt").path)) }
        let empty = dir.appendingPathComponent("empty.txt")
        try Data().write(to: empty)
        #expect(throws: Failure.self) { _ = try HeadlessParser.loadSelected(.file(empty.path)) }
    }

    @Test func selectedSubsetNeverAllowsSendersOutsidePlanChanges() throws {
        let person = Person(id: "p", organization: "甲企业")
        let decision = Decision(sender: "10600000001", signatures: ["甲企业"], messageCount: 1, lastDate: Date(), status: .add,
                                contactID: "p", contactName: "甲企业", reason: "测试", before: person)
        let config = ScanConfiguration(database: "fixture", since: .distantPast, container: "default")
        let plan = Plan(createdAt: Date(), configuration: config, decisions: [decision], scannedMessages: 1)
        #expect(try HeadlessParser.parseSelectedSubset(["10600000001"], plan: plan) == ["10600000001"])
        #expect(throws: Failure.self) { _ = try HeadlessParser.parseSelectedSubset(["10600000001", "10600000009"], plan: plan) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parseSelectedSubset([], plan: plan) }
    }
}
