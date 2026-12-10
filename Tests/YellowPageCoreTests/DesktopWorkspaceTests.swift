import Testing
import Foundation
@testable import YellowPageCore

@Suite(.serialized) final class DesktopWorkspaceTests {
    let directory: URL
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("yellowpage-desktop-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
    func demoPlan(_ workspace: DesktopWorkspace) throws -> Plan {
        try workspace.scan(template: nil, container: "demo", since: Date(timeIntervalSince1970: 0))
    }
    @Test func demoSupportsSelectionAndUndoWithoutReadingPersonalData() throws {
        let workspace = DesktopWorkspace(mode: .demo, baseDirectory: directory)
        #expect(try workspace.accounts().map(\.id) == ["demo"])
        let plan = try demoPlan(workspace)
        #expect(plan.additions.count == 3)
        let journal = try workspace.apply(plan: plan, selected: ["10600000001"], writer: "native")
        #expect(journal.writer == "demo")
        #expect(journal.entries.count == 1)
        #expect(journal.entries[0].added.map(\.value) == ["10600000001"])
        let after = try demoPlan(workspace)
        #expect(after.additions.count == 2)
        #expect(after.decisions.first { $0.sender == "10600000001" }?.status == .alreadySaved)
        let path = try #require(workspace.lastJournalPath)
        _ = try workspace.undo(path: path)
        #expect(try demoPlan(workspace).additions.count == 3)
        #expect(try workspace.history().first?.undone == true)
    }
    @Test func canUndoListedRecordWhenRunDirectoryWasCreatedOnFirstSave() throws {
        let base = URL(fileURLWithPath: directory.resolvingSymlinksInPath().path, isDirectory: false)
            .appendingPathComponent("first-run", isDirectory: false)
        let workspace = DesktopWorkspace(mode: .demo, baseDirectory: base)
        let plan = try demoPlan(workspace)
        let sender = try #require(plan.additions.first?.sender)
        _ = try workspace.apply(plan: plan, selected: [sender], writer: "native")
        let record = try #require(workspace.history().first)

        _ = try workspace.undo(path: record.path)

        #expect(try workspace.history().first?.undone == true)
        #expect(try demoPlan(workspace).additions.contains { $0.sender == sender })
    }

    @Test func skippedNumbersCannotBeSelectedForApply() throws {
        let workspace = DesktopWorkspace(mode: .demo, baseDirectory: directory)
        let plan = try demoPlan(workspace)
        #expect(throws: (any Error).self) { try workspace.apply(plan: plan, selected: ["10600000005"], writer: "native") }
        #expect(try workspace.history().isEmpty)
        #expect(throws: (any Error).self) { try workspace.apply(plan: plan, selected: [], writer: "native") }
    }
    @Test func demoCanSaveAndUndoNumbersAndLabelsTogether() throws {
        let workspace = DesktopWorkspace(mode: .demo, baseDirectory: directory)
        let plan = try demoPlan(workspace)
        #expect(plan.labelSuggestions.map(\.sender) == ["10600000004", "4000000001", "95000"])
        let journal = try workspace.apply(plan: plan, selected: ["10600000003", "10600000004", "95000", "4000000001"], writer: "automatic")
        #expect(journal.version == 2)
        #expect(journal.entries.flatMap(\.added).map(\.label) == ["示例银行会员"])
        #expect(try workspace.history().first?.relabeled == 3)
        let after = try demoPlan(workspace)
        #expect(after.labelSuggestions.isEmpty)
        #expect(after.additions.count == 2)
        _ = try workspace.undo(path: #require(workspace.lastJournalPath))
        let restored = try demoPlan(workspace)
        #expect(restored.additions.map(\.sender) == plan.additions.map(\.sender))
        #expect(restored.labelSuggestions.map(\.existingPhone) == plan.labelSuggestions.map(\.existingPhone))
    }
    @Test func realWorkspaceRejectsDemoBeforeContactOrMessageAccess() throws {
        let demo = DesktopWorkspace(mode: .demo, baseDirectory: directory)
        let real = DesktopWorkspace(mode: .personal, baseDirectory: directory)
        let plan = try demoPlan(demo)
        #expect(throws: (any Error).self) { try real.apply(plan: plan, selected: ["10600000001"], writer: "native") }
        #expect(throws: (any Error).self) { try real.resetDemo() }
        #expect(try real.history().isEmpty)
    }
    @Test func resetRestoresFixturesAndRejectsOldSessionRecords() throws {
        let workspace = DesktopWorkspace(mode: .demo, baseDirectory: directory)
        let plan = try demoPlan(workspace)
        _ = try workspace.apply(plan: plan, selected: Set(plan.additions.map(\.sender)), writer: "contacts-app")
        let oldPath = try #require(workspace.lastJournalPath)
        #expect(try demoPlan(workspace).additions.isEmpty)
        try workspace.resetDemo()
        #expect(try workspace.history().isEmpty)
        #expect(try demoPlan(workspace).additions.count == 3)
        #expect(throws: (any Error).self) { try workspace.undo(path: oldPath) }
        let saved = try JSONFile.read(Journal.self, from: oldPath)
        #expect(saved.writer == "demo")
    }
    @Test func demoRejectsForeignJournalsAndRealPlans() throws {
        let workspace = DesktopWorkspace(mode: .demo, baseDirectory: directory)
        var plan = try demoPlan(workspace)
        plan.configuration.database = MessagesDatabase.defaultPath
        #expect(throws: (any Error).self) { try workspace.apply(plan: plan, selected: ["10600000001"], writer: "native") }
        #expect(throws: (any Error).self) { try workspace.undo(path: directory.appendingPathComponent("foreign.json").path) }
        #expect(try workspace.history().isEmpty)
    }
    @Test func repeatingApplyDoesNotDuplicateDemoNumbers() throws {
        let workspace = DesktopWorkspace(mode: .demo, baseDirectory: directory)
        let plan = try demoPlan(workspace)
        _ = try workspace.apply(plan: plan, selected: ["10600000001"], writer: "native")
        #expect(throws: (any Error).self) { try workspace.apply(plan: plan, selected: ["10600000001"], writer: "native") }
        #expect(try workspace.history().count == 1)
        #expect(try demoPlan(workspace).additions.count == 2)
    }

    @Test func historyOnlyReadsContactsForUnconfirmedWritesAndWaitsForWriter() throws {
        let workspace = DesktopWorkspace(mode: .personal, baseDirectory: directory)
        try FileManager.default.createDirectory(at: workspace.runsDirectory, withIntermediateDirectories: true)
        let path = workspace.runsDirectory.appendingPathComponent("sample.journal.json").path
        let lockPath = directory.appendingPathComponent("test.lock").path
        let person = Person(id: "sample", organization: "示例企业")
        var journal = Journal(createdAt: Date(), writer: "native", planDigest: "sample",
                              entries: [JournalEntry(before: person, requested: ["10600000001"], added: [], state: "undone")])
        var reads = 0
        func history() throws -> [WorkspaceRecord] {
            try workspace.history(lockPath: lockPath) { reads += 1; return [person] }
        }
        try JSONFile.write(journal, to: path)
        #expect(try history().first?.undone == true)
        #expect(reads == 0)

        journal.entries[0].state = "prepared"
        try JSONFile.write(journal, to: path, overwrite: true)
        let locked = try withExtendedLifetime(RunLock(path: lockPath)) { try history() }
        #expect(locked.first?.pending == 1)
        #expect(reads == 0)
        #expect(try JSONFile.read(Journal.self, from: path).entries[0].state == "prepared")

        try JSONFile.write(journal, to: workspace.runsDirectory.appendingPathComponent("another.journal.json").path)
        #expect(try history().map(\.notApplied) == [1, 1])
        #expect(reads == 1)
    }
}
