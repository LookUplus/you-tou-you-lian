import CSQLite
import Foundation
import Testing
@testable import YellowPageCore

struct ScanReadTests {
    @Test func matchingScanAndAccessCountExcludeRecentlyDeletedAndKeepOldSchemasWorking() throws {
        try withDatabase { db, path in
            try execute("""
                CREATE TABLE message(handle_id, date, is_from_me, service, text, attributedBody BLOB, associated_message_type);
                INSERT INTO message VALUES
                    (1,123,0,'SMS','【示例】正文',NULL,0),
                    (1,123,0,'SMS','【已删除】正文',NULL,0),
                    (2,123,0,'SMS','【私人号码】正文',NULL,0),
                    (1,123,1,'SMS','【已发送】正文',NULL,0),
                    (1,123,0,'iMessage','【示例】正文',NULL,0),
                    (1,123,0,'SMS','回应',NULL,2000),
                    (1,1e999,0,'SMS','【时间异常】正文',NULL,0);
                INSERT INTO chat_message_join VALUES (1),(1),(2),(3),(4),(5),(6),(7);
                """, db)
            #expect(try MessagesDatabase.matchingMessageCount(path) == 2)
            #expect(try MessagesDatabase.read(path).count == 2)
            try execute("""
                CREATE TABLE chat_recoverable_message_join(message_id INTEGER);
                INSERT INTO chat_recoverable_message_join VALUES(2);
                """, db)
            #expect(try MessagesDatabase.matchingMessageCount(path) == 1)
            #expect(try MessagesDatabase.read(path).map(\.signature) == ["示例"])
        }
    }

    @Test func accessCheckNeverEvaluatesMessageBodyColumns() throws {
        try withDatabase { db, path in
            // Evaluating the body would raise SQLITE_ERROR (integer overflow).
            try execute("""
                CREATE VIEW message AS SELECT 1 AS ROWID, 1 AS handle_id, 123 AS date,
                    0 AS is_from_me, 'SMS' AS service, abs(-9223372036854775808) AS text, NULL AS attributedBody;
                """, db)
            #expect(try MessagesDatabase.matchingMessageCount(path) == 0)
            try execute("INSERT INTO chat_message_join VALUES(1)", db)
            #expect(try MessagesDatabase.matchingMessageCount(path) == 1)
            #expect(throws: Failure.self) { try MessagesDatabase.read(path) }
        }
    }

    private func withDatabase(_ test: (OpaquePointer?, String) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
        defer { try? FileManager.default.removeItem(at: url) }
        var db: OpaquePointer?
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try execute("""
            CREATE TABLE handle(id TEXT);
            INSERT INTO handle VALUES('+86 10600000001'),('13800138000');
            CREATE TABLE chat_message_join(message_id INTEGER);
            """, db)
        try test(db, url.path)
    }

    private func execute(_ sql: String, _ db: OpaquePointer?) throws {
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
}
