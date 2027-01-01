import Foundation
import Testing
@testable import YellowPageCore
@testable import YellowPageApp

@Suite(.serialized) struct ReviewSupportTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func samplePlan() -> Plan {
        let person = Person(id: "p1", organization: "示例企业", phones: [Phone(id: "old", value: "4000000001")])
        let config = ScanConfiguration(database: "fixture", since: now.addingTimeInterval(-86400), container: "c1")
        let decisions = [
            Decision(sender: "10600009991", signatures: ["示例品牌"], messageCount: 1, lastDate: now, status: .add,
                     contactID: "p1", contactName: "示例企业", reason: "匹配", before: person, proposedLabel: "示例品牌"),
            Decision(sender: "10600009992", signatures: ["缺名片品牌"], messageCount: 2, lastDate: now, status: .unknownSignature,
                     reason: "当前账户中没有可确认的企业名片"),
            Decision(sender: "10600009993", signatures: ["旧品牌"], messageCount: 1, lastDate: now.addingTimeInterval(-999999), status: .outsidePeriod,
                     reason: "时间范围内没有收到此号码的短信"),
            Decision(sender: "10600009994", signatures: ["已存品牌"], messageCount: 3, lastDate: now, status: .alreadySaved,
                     reason: "已经保存，不重复添加")
        ]
        return Plan(createdAt: now, configuration: config, decisions: decisions, scannedMessages: 7)
    }

    @Test func maskSenderNeverExposesFullNumber() {
        let masked = ReviewSupport.maskSender("1061234567890")
        #expect(masked == "106…90")
        #expect(!masked.contains("1234567"))
        #expect(ReviewSupport.maskSender("95000") == "***")
    }

    @Test func summarizeFiltersDefaultNoiseButKeepsFullCountsAndMaskedRows() throws {
        let report = ReviewSupport.summarize(plan: samplePlan())
        #expect(report.items.count == 2)
        #expect(report.items.first?.status == "add")
        #expect(report.statusCounts["outsidePeriod"] == 1)
        #expect(report.statusCounts["alreadySaved"] == 1)
        #expect(report.items.allSatisfy { !$0.maskedSender.contains("999") })
        let encoded = try JSONFile.data(report)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(!text.contains("10600009991"))
        #expect(!text.contains("10600009992"))

        let onlyUnknown = ReviewSupport.summarize(plan: samplePlan(), statuses: [.unknownSignature])
        #expect(onlyUnknown.items.map(\.status) == ["unknownSignature"])
        #expect(try ReviewSupport.parseStatuses("add, unsigned") == Set([.add, .unsigned]))
        #expect(throws: Failure.self) { _ = try ReviewSupport.parseStatuses("notAStatus") }
        #expect(throws: Failure.self) { _ = try ReviewSupport.parseStatuses("  ") }
    }

    @Test func suggestShowsAmbiguousCandidatesWithoutLooseningPlanner() throws {
        let people = [
            Person(id: "bank", organization: "云栖银行", phones: [Phone(id: "1", value: "10611111111")]),
            Person(id: "ins", organization: "云栖保险", phones: [Phone(id: "2", value: "10622222222")]),
            Person(id: "subway", organization: "赛百味", phones: [])
        ]
        let hints = ReviewSupport.suggest(signature: "云栖", people: people, container: "default")
        #expect(Set(hints.map(\.organization)) == Set(["云栖银行", "云栖保险"]))
        #expect(hints.count == 2)
        #expect(hints.allSatisfy { $0.matchKind == "名称包含" })
        #expect(hints.first?.existingPhoneCount == 1)

        // Hint layer can point out a containing card, while Planner must still refuse substring auto-matching.
        let subHints = ReviewSupport.suggest(signature: "赛百味餐饮管理上海", people: people, container: "default")
        #expect(subHints.map(\.organization) == ["赛百味"])
        #expect(subHints.first?.matchKind == "名称包含")

        let p = try Planner.make(
            observations: [Observation(sender: "10600007777", date: now, signature: "赛百味餐饮管理上海")],
            people: people,
            config: ScanConfiguration(database: "fixture", since: .distantPast, container: "default",
                                      catalogNames: ["赛百味"], useLocalHistory: true), now: now)
        #expect(p.decisions.first?.status == .unknownSignature)
        #expect(p.additions.isEmpty)
    }

    @Test func suggestHandlesTraditionalScriptGuardsNoiseAndFiltersContainerAndType() {
        let people = [
            Person(id: "citic", container: "c1", organization: "海岳银行（国际）"),
            Person(id: "otherContainer", container: "c2", organization: "海岳银行国际"),
            Person(id: "personCard", container: "c1", organization: "海岳銀行", isCompany: false),
            Person(id: "oneChar", container: "c1", organization: "银")
        ]
        let hant = ReviewSupport.suggest(signature: "海岳銀行國際", people: people, container: "c1")
        #expect(hant.first?.organization == "海岳银行（国际）")
        #expect(hant.first?.matchKind == "同名/规范变体")
        #expect(!hant.contains { $0.contactID == "otherContainer" })
        #expect(!hant.contains { $0.contactID == "personCard" })

        // Generic two-character short word must not produce noisy contains hints.
        let generic = ReviewSupport.suggest(signature: "银行", people: people, container: "c1")
        #expect(generic.isEmpty)
        #expect(ReviewSupport.suggest(signature: "一", people: people, container: "c1").isEmpty)
        #expect(ReviewSupport.suggest(signature: "海岳銀行國際", people: people, container: "c1", limit: 1).count == 1)
    }

    @Test func checkAliasesMirrorsPlannerTargetResolutionAndOmitsNumbers() throws {
        let people = [
            Person(id: "ok", container: "c1", organization: "目标甲", phones: [Phone(id: "p", value: "10612345678")]),
            Person(id: "amb1", container: "c1", organization: "同名乙"),
            Person(id: "amb2", container: "c1", organization: "同名乙"),
            Person(id: "otherC", container: "c2", organization: "别账户丙"),
            Person(id: "person", container: "c1", organization: "个人丁", isCompany: false)
        ]
        let aliases = [
            "签名1": "目标甲", "签名2": "目标甲",
            "签名3": "不存在戊", "签名4": "不存在戊",
            "签名5": "同名乙", "签名6": "别账户丙", "签名7": "个人丁"
        ]
        let report = ReviewSupport.checkAliases(aliases: aliases, people: people, container: "c1")
        #expect(report.totalEntries == 7)
        #expect(report.resolvedEntries == 2)
        #expect(Set(report.missingTargets) == Set(["个人丁", "别账户丙", "不存在戊"]))
        #expect(report.ambiguousTargets == ["同名乙"])

        let encoded = String(decoding: try JSONFile.data(report), as: UTF8.self)
        #expect(!encoded.contains("10612345678"))
        let empty = ReviewSupport.checkAliases(aliases: nil, people: people, container: "c1")
        #expect(empty.totalEntries == 0 && empty.missingTargets.isEmpty)
    }
}

@Suite struct HeadlessReviewParserTests {
    @Test func reviewParsingValidation() throws {
        let inv = try HeadlessParser.parse(["--headless", "review", "--plan", "/tmp/p.json",
                                            "--status", "unknownSignature,unsigned", "--out", "/tmp/r.json"])
        if case .review(let plan, let statuses, let out) = inv.command {
            #expect(plan == "/tmp/p.json")
            #expect(statuses == Set([.unknownSignature, .unsigned]))
            #expect(out == "/tmp/r.json")
        } else { Issue.record("expected review command") }

        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "review"]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "review", "--plan", "/tmp/p.json", "--out", "/tmp/p.json"]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "review", "--plan", "/tmp/p.json", "--status", "bad"]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "review", "--plan", "/tmp/p.json", "--yes"]) }
    }

    @Test func suggestParsingRepeatedSignaturesAndLimits() throws {
        let inv = try HeadlessParser.parse(["--headless", "suggest", "--signature", "甲", "--signature", "乙", "--container", "c1", "--limit", "3"])
        if case .suggest(let plan, let extras, _, let container, let limit, _) = inv.command {
            #expect(plan == nil)
            #expect(extras == ["甲", "乙"])
            #expect(container == "c1")
            #expect(limit == 3)
        } else { Issue.record("expected suggest command") }

        let withPlan = try HeadlessParser.parse(["--headless", "suggest", "--plan", "/tmp/p.json", "--status", "unsigned"])
        if case .suggest(let plan, _, let statuses, let container, let limit, _) = withPlan.command {
            #expect(plan == "/tmp/p.json")
            #expect(statuses == Set([.unsigned]))
            #expect(container == nil)
            #expect(limit == 5)
        } else { Issue.record("expected suggest with plan") }

        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "suggest"]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "suggest", "--signature", "甲"]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "suggest", "--plan", "/tmp/p.json", "--limit", "0"]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "suggest", "--plan", "/tmp/p.json", "--limit", "51"]) }
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "suggest", "--plan", "/tmp/p.json", "--limit", "abc"]) }
    }

    @Test func checkAliasesParsing() throws {
        let inv = try HeadlessParser.parse(["--headless", "check-aliases", "--container", "c1", "--out", "/tmp/a.json"])
        #expect(inv.command == .checkAliases(container: "c1", out: "/tmp/a.json"))
        #expect(try HeadlessParser.parse(["--headless", "check-aliases"]).command == .checkAliases(container: nil, out: nil))
        #expect(throws: Failure.self) { _ = try HeadlessParser.parse(["--headless", "check-aliases", "--yes"]) }
    }
}
