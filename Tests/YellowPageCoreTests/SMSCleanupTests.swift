import Foundation
import Testing
import CSQLite
@testable import YellowPageCore
@testable import YellowPageApp

struct SMSCleanupTests {
    private func candidate(_ body: String) -> SMSCleanupCandidate? {
        SMSCleanup.candidate(id: 1, sender: "10600000011", date: Date(), body: body)
    }

    @Test func findsPickupAndVerificationCodesWithoutCopyingTheToken() throws {
        let pickup = try #require(candidate("【示例驿站】快递已到站，取件码为 2-4-1234，请领取。"))
        #expect(pickup.category == .pickup)
        #expect(pickup.searchTerm == "取件码")
        #expect(!pickup.preview.contains("2-4-1234"))
        #expect(candidate("您的包裹已放入自提柜，请凭 8-12890 到柜取件。")?.category == .pickup)

        let code = try #require(candidate("【示例出行】您的登录验证码是 １２３４５６，５ 分钟内有效。"))
        #expect(code.category == .verification)
        #expect(code.searchTerm == "验证码")
        #expect(!code.preview.contains("123456"))
        #expect(candidate("G-123456 is your Google verification code.")?.category == .verification)
        #expect(candidate("123456（登录验证码），请勿泄露。")?.category == .verification)
        #expect(candidate("新设备登录，请在 App 内查看验证码。") == nil)
    }

    @Test func previewMasksEveryVerificationAndPickupCodeIncludingUnlabelledAlternatives() throws {
        let verification = try #require(candidate("【示例】验证码 Ａ１２３４Ｂ，备用验证码 C5678D，或 E9876F、Q7ABC。备用码 XADK。"))
        #expect(verification.category == .verification)
        #expect(verification.preview.components(separatedBy: "••••").count == 6)
        #expect(!verification.preview.contains("C5678D"))
        let pickup = try #require(candidate("【示例驿站】快递取件码 123、456，备用取货码 B1--C2。登录验证码 D8765E。"))
        #expect(pickup.category == .pickup)
        #expect(pickup.preview.components(separatedBy: "••••").count == 5)
        #expect(pickup.preview.contains("备用取货码"))
    }

    @Test func promotionNeedsMarketingContextAndProtectsTransactionalNotices() {
        #expect(candidate("【示例商城】特惠满 100 元减 20 元，回T退订。")?.category == .promotion)
        #expect(candidate("【示例商城】限时抢购，领券立减 20 元。")?.category == .promotion)
        #expect(candidate("【示例服务】已成功退订服务提醒。") == nil)
        #expect(candidate("【示例银行】账单已出，还有优惠券。回T退订。") == nil)
        #expect(candidate("【示例运送】订单已发货。回复TD退订本类通知。") == nil)
        #expect(candidate("【示例服务】回复TD退订。") == nil)
    }

    @Test func promotionRequiresDistinctOfferSignalsAndKeepsDeliveryAndRefundNotices() {
        #expect(candidate("【示例商家】你的优惠券已到账，优惠券可在账户里查看。") == nil)
        #expect(candidate("【示例快递】您的包裹已签收。附赠优惠券，回复T退订。") == nil)
        #expect(candidate("【示例商家】退款已到账。限时优惠，回复T退订。") == nil)
        #expect(candidate("【示例商家】会员专享优惠，领券可用。")?.category == .promotion)
        #expect(candidate("【示例商家】优惠券，回复T退订。")?.category == .promotion)
    }

    @Test func cleanupReadsInboundTextSMSOnlyAndSkipsRecoverableMessages() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
        defer { try? FileManager.default.removeItem(at: file) }
        var db: OpaquePointer?
        try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE handle(id TEXT);
        CREATE TABLE message(text TEXT, attributedBody BLOB, handle_id INTEGER, date REAL, is_from_me INTEGER,
                             service TEXT, cache_has_attachments INTEGER);
        CREATE TABLE chat_message_join(message_id INTEGER);
        CREATE TABLE chat_recoverable_message_join(message_id INTEGER);
        CREATE TABLE message_attachment_join(message_id INTEGER);
        INSERT INTO handle VALUES('10600000011'),('95000');
        INSERT INTO message VALUES
            ('【示例银行】验证码为 123456。',NULL,1,10,0,'SMS',0),
            ('【示例银行】验证码为 123456。',NULL,1,20,1,'SMS',0),
            ('【示例银行】验证码为 123456。',NULL,1,30,0,'iMessage',0),
            ('【示例银行】验证码为 123456。',NULL,1,40,0,'SMS',1),
            ('【示例银行】验证码为 123456。',NULL,1,50,0,'SMS',0),
            ('【示例银行】验证码为 123456。',NULL,1,60,0,'SMS',0),
            ('【示例银行】验证码为 123456。',NULL,1,70,0,'SMS',0),
            ('【示例商店】限时优惠，回复T退订。',NULL,2,80,0,'SMS',0);
        INSERT INTO chat_message_join VALUES(1),(2),(3),(4),(5),(6),(8);
        INSERT INTO chat_recoverable_message_join VALUES(5);
        INSERT INTO message_attachment_join VALUES(6);
        """
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        let found = try MessagesDatabase.cleanupCandidates(file.path)
        #expect(found.map(\.id) == [8, 1])
        #expect(found.map(\.category) == [.promotion, .verification])
        #expect(found.allSatisfy { !$0.supportsAutomation })
        #expect(try MessagesDatabase.deletionTargets(file.path, reviewed: found).isEmpty)
        #expect(try MessagesDatabase.read(file.path).allSatisfy { $0.sender == "10600000011" })
    }

    @Test func deletionRequiresReviewedUnchangedUniqueMessageAndVerifiesRecovery() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
        defer { try? FileManager.default.removeItem(at: file) }
        var db: OpaquePointer?
        try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func execute(_ sql: String) throws { try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK) }

        try execute("""
        CREATE TABLE handle(id TEXT);
        CREATE TABLE message(guid TEXT, text TEXT, attributedBody BLOB, handle_id INTEGER, date REAL,
                             is_from_me INTEGER, service TEXT);
        CREATE TABLE chat_message_join(message_id INTEGER);
        CREATE TABLE chat_recoverable_message_join(message_id INTEGER);
        INSERT INTO handle VALUES('10600000011'),('95000');
        INSERT INTO message VALUES
            ('one','【示例银行】验证码为 511511。',NULL,1,10,0,'SMS'),
            ('duplicate','【示例银行】验证码为   511511。',NULL,2,20,1,'iMessage'),
            ('three','【示例银行】验证码为 522522。',NULL,1,30,0,'SMS'),
            ('changed','【示例银行】验证码为 533533。',NULL,1,40,0,'SMS');
        INSERT INTO chat_message_join VALUES(1),(2),(3),(4);
        """)
        let reviewed = try MessagesDatabase.cleanupCandidates(file.path)
        #expect(reviewed.count == 3)
        #expect(reviewed.map(\.supportsAutomation) == [true, true, true])
        try execute("UPDATE message SET text='【示例银行】验证码为 544544。' WHERE guid='changed'")
        let targets = try MessagesDatabase.deletionTargets(file.path, reviewed: reviewed)
        #expect(targets.map(\.candidate.id) == [3])
        let target = try #require(targets.first)
        #expect(try MessagesDatabase.deletionState(file.path, target: target) == .active)
        // An unrelated arrival must not interrupt the batch. A new duplicate in any
        // conversation can take the place of the target in the Messages search UI.
        try execute("INSERT INTO message VALUES ('late','另一条短信。',NULL,2,50,1,'iMessage'); INSERT INTO chat_message_join VALUES(5)")
        #expect(try MessagesDatabase.deletionState(file.path, target: target) == .active)
        try execute("INSERT INTO message VALUES ('late-copy','【示例银行】验证码为   522522。',NULL,2,60,1,'iMessage'); INSERT INTO chat_message_join VALUES(6)")
        #expect(try MessagesDatabase.deletionState(file.path, target: target) == .changed)
        try execute("DELETE FROM chat_message_join WHERE message_id=6")
        #expect(try MessagesDatabase.deletionState(file.path, target: target) == .active)
        try execute("DELETE FROM chat_message_join WHERE message_id=3")
        #expect(try MessagesDatabase.deletionState(file.path, target: target) == .changed)
        try execute("INSERT INTO chat_recoverable_message_join VALUES(3)")
        #expect(try MessagesDatabase.deletionState(file.path, target: target) == .recentlyDeleted)
        try execute("UPDATE message SET guid='replacement' WHERE ROWID=3")
        #expect(try MessagesDatabase.deletionState(file.path, target: target) == .changed)
    }

    @Test(arguments: [false, true])
    func executionRechecksRestoredOrEditedDuplicatesAndNewAttachments(usingWAL: Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.db")
        var db: OpaquePointer?
        try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func run(_ sql: String) throws { try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK) }
        if usingWAL { try run("PRAGMA journal_mode=WAL") }
        try run("""
        CREATE TABLE handle(id TEXT);
        CREATE TABLE message(guid TEXT, text TEXT, attributedBody BLOB, handle_id INTEGER, date REAL,
                             is_from_me INTEGER, service TEXT, cache_has_attachments INTEGER);
        CREATE TABLE chat_message_join(message_id INTEGER);
        CREATE TABLE chat_recoverable_message_join(message_id INTEGER);
        CREATE TABLE message_attachment_join(message_id INTEGER);
        INSERT INTO handle VALUES('10600000011'),('10600000022');
        INSERT INTO message VALUES
            ('target','【示例】验证码 123456。',NULL,1,10,0,'SMS',0),
            ('old','【示例】验证码 123456。',NULL,2,20,0,'SMS',0),
            ('other','其他信息。',NULL,2,30,1,'iMessage',0);
        INSERT INTO chat_message_join VALUES(1),(3);
        INSERT INTO chat_recoverable_message_join VALUES(2);
        """)
        let reviewed = try MessagesDatabase.cleanupCandidates(file.path)
        let target = try #require(MessagesDatabase.deletionTargets(file.path, reviewed: reviewed).first)
        func expectState(_ state: SMSDeletionState) throws {
            #expect(try MessagesDatabase.deletionState(file.path, target: target) == state)
            #expect(try MessagesDatabase.deletionTargets(file.path, reviewed: reviewed).isEmpty == (state == .changed))
        }
        try expectState(.active)
        try run("DELETE FROM chat_recoverable_message_join; INSERT INTO chat_message_join VALUES(2)")
        try expectState(.changed)
        try run("DELETE FROM chat_message_join WHERE message_id=2")
        try expectState(.active)
        try run("UPDATE message SET text='【示例】验证码   123456。' WHERE ROWID=3")
        try expectState(.changed)
        try run("UPDATE message SET text='其他信息。' WHERE ROWID=3; INSERT INTO message_attachment_join VALUES(1)")
        try expectState(.changed)
        try run("DELETE FROM message_attachment_join; UPDATE message SET cache_has_attachments=1 WHERE ROWID=1")
        try expectState(.changed)
        try run("UPDATE message SET cache_has_attachments=0 WHERE ROWID=1")
        try expectState(.active)
    }

    @Test func bubblesMatchFullBodyAndTime() {
        let times: Set<String> = ["8:52", "08:52"]
        #expect(MessageTargeting.matches("示例银行, 您的验证码是 123456，\n请勿转发, 08:52",
                                         body: "您的验证码是 123456， 请勿转发", times: times))
        #expect(!MessageTargeting.matches("示例银行, 其他通知， 您的验证码是 123456, 08:52",
                                          body: "您的验证码是 123456", times: times))
        #expect(!MessageTargeting.matches("示例银行, 您的验证码是 123456, 08:51",
                                          body: "您的验证码是 123456", times: times))
    }

    @Test func findsCatalystSearchFieldNestedInConversationList() {
        let tree = [
            "scene": ["sidebar", "transcript", "composer"],
            "sidebar": ["conversationList"],
            "conversationList": ["searchField"],
            "transcript": ["irrelevantSearchField"],
            "composer": ["messageBodyField"]
        ]
        let matches = MessageTargeting.nearestMatches(in: "scene", depth: 5,
            children: { tree[$0] ?? [] }, skipping: { $0 == "transcript" || $0 == "composer" },
            matching: { $0 == "searchField" || $0 == "irrelevantSearchField" })
        #expect(matches == ["searchField"])
    }

    @Test func renderedBodyMustMatchInFull() {
        let body = "【示例快递】取货码 5-6-1234，请领取。"
        #expect(MessageTargeting.matchesBody("【示例快递】取货码\n5-6-1234，请领取。", body: body))
        #expect(!MessageTargeting.matchesBody("已引用：\(body)", body: body))
        #expect(!MessageTargeting.matchesBody(nil, body: body))
    }

    @Test func onlyAllowsRecognizedSingleMessagePrompt() {
        #expect(MessageTargeting.isSingleDeletionPrompt("你确定要删除这条信息吗？"))
        #expect(MessageTargeting.isSingleDeletionPrompt("Are you sure you want to delete this message?"))
        #expect(MessageTargeting.isSingleDeletionPrompt("要从所有设备删除吗？ 此信息将从你的所有设备上删除。"))
        #expect(MessageTargeting.isSingleDeletionPrompt("要从所有设备删除吗？\n此信息将从你的所有设备上删除。"))
        #expect(MessageTargeting.isSingleDeletionPrompt("Delete from all devices? This message will be deleted from all of your devices."))
        #expect(!MessageTargeting.isSingleDeletionPrompt("要从所有设备删除吗？"))
        #expect(!MessageTargeting.isSingleDeletionPrompt("要从所有设备删除吗？ 这些信息将从你的所有设备上删除。"))
        #expect(!MessageTargeting.isSingleDeletionPrompt("要从所有设备删除吗？ 此对话将从你的所有设备上删除。"))
        #expect(!MessageTargeting.isSingleDeletionPrompt("Delete from all devices? These messages will be deleted from all of your devices."))
        #expect(!MessageTargeting.isSingleDeletionPrompt("你确定要删除这 3 条信息吗？"))
        #expect(!MessageTargeting.isSingleDeletionPrompt("Permanently delete this message?"))
        #expect(!MessageTargeting.isSingleDeletionPrompt("删除此对话？"))
    }

    private func batchTargets(_ count: Int) throws -> [SMSDeletionTarget] {
        try (1...count).map { index -> SMSDeletionTarget in
            let text = "【示例银行】验证码为 12345\(index)。"
            let candidate = try #require(SMSCleanup.candidate(id: Int64(index), sender: "10600000011",
                                                             date: Date(), body: text))
            return SMSDeletionTarget(candidate: candidate, message: text, searches: [], review: nil)
        }
    }

    @MainActor @Test func batchOnlyCountsVerifiedMovesAndStopsOnAnUnconfirmedResult() async throws {
        let targets = try batchTargets(4)
        var states: [Int64: SMSDeletionState] = [2: .changed]
        var visited = [Int64]()
        let report = await MessageBatch.run(targets: targets, state: { states[$0.candidate.id] ?? .active }, move: {
            let id = $0.candidate.id
            visited.append(id)
            states[id] = id == 1 ? .recentlyDeleted : .changed
            return true
        }, verificationTimeout: .milliseconds(150), progress: { _, _ in })
        #expect(visited == [1, 3])
        #expect(report.removed == [1])
        #expect(report.attempted == 3)
        #expect(report.skipped == 1)
        #expect(report.stopped != nil)
        let summary = report.summary(reviewedCount: 5, targetCount: 4)
        #expect(summary.contains("跳过 2 条"))
        #expect(summary.contains("1 条结果未确认"))
        #expect(summary.contains("1 条尚未处理"))
    }

    @MainActor @Test func batchContinuesThroughSeveralConfirmedMessagesAndWaitsForRecoveryRecord() async throws {
        let targets = try batchTargets(3)
        var pending: [Int64: [SMSDeletionState]] = [:]
        var submitted = [Int64]()
        let report = await MessageBatch.run(targets: targets, state: { target in
            let id = target.candidate.id
            if let queue = pending[id], let next = queue.first {
                pending[id] = Array(queue.dropFirst())
                return next
            }
            return .active
        }, move: { target in
            let id = target.candidate.id
            guard MessageTargeting.isSingleDeletionPrompt("要从所有设备删除吗？ 此信息将从你的所有设备上删除。")
            else { return false }
            submitted.append(id)
            pending[id] = id == 1 ? [.changed, .recentlyDeleted] : [.recentlyDeleted]
            return true
        }, progress: { _, _ in })
        #expect(submitted == [1, 2, 3])
        #expect(report.removed == [1, 2, 3])
        #expect(report.skipped == 0)
        #expect(report.stopped == nil)
    }

    @MainActor @Test func batchFinishesReadbackOfSubmittedMessageBeforeHonoringStop() async throws {
        let targets = try batchTargets(2)
        var submitted = false
        let report = await MessageBatch.run(targets: targets, state: { target in
            submitted && target.candidate.id == 1 ? .recentlyDeleted : .active
        }, move: { _ in submitted = true; return true }, shouldStop: { submitted }, progress: { _, _ in })
        #expect(report.removed == [1])
        #expect(report.attempted == 1)
        #expect(report.stopped != nil)
        let summary = report.summary(reviewedCount: 2, targetCount: 2)
        #expect(summary.contains("1 条尚未处理"))
        #expect(!summary.contains("结果未确认"))
    }
}
