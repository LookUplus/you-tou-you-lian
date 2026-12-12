import Foundation
import CSQLite
import LegacyBody
import Darwin
import CryptoKit

public struct MessagesAccessError: Error, CustomStringConvertible, Sendable {
    public enum Kind: Sendable { case permission, missingDatabase, cannotOpen }
    public let kind: Kind
    public let path: String
    public let detail: String
    public init(kind: Kind, path: String, detail: String = "") { self.kind = kind; self.path = path; self.detail = detail }
    public var description: String {
        let advice: String
        switch kind {
        case .permission: advice = "目前无法读取本机短信。请为当前运行的 App（命令行使用者为终端）开启完全磁盘访问，退出并重新打开后再检查。即使系统开关已打开，也请重新进入该页面确认；更换新版后可能需要重新授权。"
        case .missingDatabase: advice = "没有找到本机短信数据库。请先打开「信息」App 并确认短信已同步到这台 Mac，再检查访问。"
        case .cannotOpen: advice = "暂时无法打开本机短信数据库。请确认「信息」App 可正常使用。刚安装或更新时，请检查完全磁盘访问并重新打开。"
        }
        return advice + " 路径：" + path + (detail.isEmpty ? "" : "；" + detail)
    }
}

public enum MessagesDatabase {
    public static var defaultPath:String { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db").path }
    public static func read(_ path:String) throws -> [Observation] {
        try readInbound(path, cleanup: false) { row in
            Observation(sender: row.sender, date: row.date, signature: row.text.flatMap(TextRules.signature),
                        flagged: row.flagged, decodingFailed: row.decodingFailed)
        }
    }

    /// Check the same senders as a contact scan without selecting or decoding message bodies.
    public static func matchingMessageCount(_ path: String) throws -> Int {
        try withReadOnlyDatabase(path) { db in
            let sql = try inboundSQL(db, purpose: .count)
            var query: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else {
                throw Failure("无法检查短信访问：\(String(cString: sqlite3_errmsg(db)))")
            }
            defer { sqlite3_finalize(query) }

            var count = 0
            var step = sqlite3_step(query)
            while step == SQLITE_ROW {
                if let sender = string(query, 0), TextRules.isSender(sender) {
                    count += Int(sqlite3_column_int64(query, 1))
                }
                step = sqlite3_step(query)
            }
            guard step == SQLITE_DONE else { throw Failure("短信访问检查中断，请重试。") }
            return count
        }
    }

    public static func cleanupCandidates(_ path: String) throws -> [SMSCleanupCandidate] {
        let candidates: [SMSCleanupCandidate] = try readInbound(path, cleanup: true) { row in
            guard let text = row.text,
                  var candidate = SMSCleanup.candidate(id: row.id, sender: row.sender, date: row.date, body: text) else { return nil }
            if let guid = row.guid { candidate.identity = identity(guid: guid, text: text) }
            return candidate
        }
        return candidates.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// Rebuild the approved set from the live database inside one read-only transaction.
    public static func deletionTargets(_ path: String, reviewed: [SMSCleanupCandidate]) throws -> [SMSDeletionTarget] {
        let approved = Dictionary(grouping: reviewed.filter(\.supportsAutomation), by: \.id)
        guard !approved.isEmpty else { return [] }
        let review = try DeletionReview(path: path)
        return try review.prepare(approved)
    }

    public static func deletionState(_ path: String, target: SMSDeletionTarget) throws -> SMSDeletionState {
        guard let review = target.review, review.path == path else { return .changed }
        return try review.state(of: target)
    }

    /// Targets in one batch share a connection. The lock serializes short read transactions
    /// and their cache, and releasing the last target closes the connection.
    final class DeletionReview: @unchecked Sendable {
        let path: String
        private let db: OpaquePointer
        private let lock = NSLock()
        private var wanted = Set<String>()
        private var counts = [String: Int]()
        private var countsVersion: Int64?

        fileprivate init(path: String) throws {
            self.path = path
            db = try openReadOnlyDatabase(path)
        }

        deinit { sqlite3_close(db) }

        fileprivate func prepare(_ approved: [Int64: [SMSCleanupCandidate]]) throws -> [SMSDeletionTarget] {
            try withReadTransaction(db) {
                let targets: [SMSDeletionTarget] = try readInbound(db, cleanup: true, ids: Array(approved.keys)) { row in
                    guard let entries = approved[row.id], entries.count == 1, let candidate = entries.first,
                          let text = verifiedBody(row, candidate: candidate) else { return nil }
                    return SMSDeletionTarget(candidate: candidate, message: text,
                                             searches: SMSCleanup.searches(for: candidate, body: text), review: self)
                }
                guard !targets.isEmpty else { return [] }
                wanted = Set(targets.map { MessageText.normalized($0.message) })
                try refreshCounts()
                return targets.filter { counts[MessageText.normalized($0.message)] == 1 }.sorted {
                    if $0.candidate.sender != $1.candidate.sender { return $0.candidate.sender < $1.candidate.sender }
                    return ($0.candidate.date, $0.candidate.id) > ($1.candidate.date, $1.candidate.id)
                }
            }
        }

        fileprivate func state(of target: SMSDeletionTarget) throws -> SMSDeletionState {
            lock.lock()
            defer { lock.unlock() }
            var moved: Int32 = 0
            guard sqlite3_file_control(db, "main", SQLITE_FCNTL_HAS_MOVED, &moved) == SQLITE_OK, moved == 0 else {
                throw Failure("本机短信数据库已更换，请重新扫描。")
            }
            return try withReadTransaction(db) {
                let candidate = target.candidate
                let current: [String] = try readInbound(db, cleanup: true, ids: [candidate.id]) { row in
                    verifiedBody(row, candidate: candidate)
                }
                guard let body = current.first else { return try recoveryState(db, candidate: candidate) }
                try refreshCounts()
                return counts[MessageText.normalized(body)] == 1 ? .active : .changed
            }
        }

        private func refreshCounts() throws {
            // The eligibility read already pinned this transaction's snapshot. Compare
            // data_version only on this connection; unrelated handles have different counters.
            var query: OpaquePointer?
            guard sqlite3_prepare_v2(db, "PRAGMA main.data_version", -1, &query, nil) == SQLITE_OK else {
                throw Failure("无法核对短信数据库的更新状态。")
            }
            defer { sqlite3_finalize(query) }
            guard sqlite3_step(query) == SQLITE_ROW else { throw Failure("无法核对短信数据库的更新状态。") }
            let version = sqlite3_column_int64(query, 0)
            if countsVersion != version {
                counts = try activeBodyCounts(db, wanted: wanted)
                countsVersion = version
            }
        }
    }

    private static func verifiedBody(_ row: IncomingSMS, candidate: SMSCleanupCandidate) -> String? {
        guard let text = row.text, let guid = row.guid, let expected = candidate.identity,
              candidate.sender == row.sender, candidate.date == row.date,
              identity(guid: guid, text: text) == expected, !MessageText.normalized(text).isEmpty else { return nil }
        return text
    }

    private static func recoveryState(_ db: OpaquePointer, candidate: SMSCleanupCandidate) throws -> SMSDeletionState {
        let sql = """
        SELECT m.guid,h.id,m.date FROM message m JOIN handle h ON h.ROWID=m.handle_id
        WHERE m.ROWID=?1 AND m.service='SMS' AND m.is_from_me=0
        AND EXISTS(SELECT 1 FROM chat_recoverable_message_join r WHERE r.message_id=m.ROWID)
        """
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else {
            throw Failure("无法读取「最近删除」的短信状态。")
        }
        defer { sqlite3_finalize(query) }
        sqlite3_bind_int64(query, 1, candidate.id)
        let step = sqlite3_step(query)
        guard step != SQLITE_DONE else { return .changed }
        guard step == SQLITE_ROW else { throw Failure("短信状态读取中断，请重新核对。") }
        guard string(query, 0) == candidate.identity?.guid, string(query, 1) == candidate.sender,
              date(from: sqlite3_column_double(query, 2)) == candidate.date else { return .changed }
        return .recentlyDeleted
    }

    private struct IncomingSMS {
        let id: Int64
        let sender: String
        let date: Date
        let text: String?
        let flagged: Bool
        let decodingFailed: Bool
        let guid: String?
    }

    private static func readInbound<T>(_ path: String, cleanup: Bool, collect: (IncomingSMS) -> T?) throws -> [T] {
        try withReadOnlyDatabase(path) { try readInbound($0, cleanup: cleanup, collect: collect) }
    }

    private static func withReadOnlyDatabase<T>(_ path: String, _ read: (OpaquePointer?) throws -> T) throws -> T {
        let db = try openReadOnlyDatabase(path)
        defer { sqlite3_close(db) }
        return try withReadTransaction(db) { try read(db) }
    }

    private static func openReadOnlyDatabase(_ path: String) throws -> OpaquePointer {
        var db:OpaquePointer?
        guard sqlite3_open_v2(path,&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_FULLMUTEX,nil)==SQLITE_OK, let db else {
            let systemError = db.map { sqlite3_system_errno($0) } ?? errno
            let detail = db.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开文件"
            if db != nil {sqlite3_close(db)}
            // Some SQLite builds return a generic open error when macOS denies access.
            let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            let fileError = descriptor < 0 ? errno : 0
            if descriptor >= 0 { _ = Darwin.close(descriptor) }
            let errors = [systemError, fileError]
            let kind: MessagesAccessError.Kind = (errors.contains(EACCES) || errors.contains(EPERM)) ? .permission
                : errors.contains(ENOENT) ? .missingDatabase : .cannotOpen
            throw MessagesAccessError(kind: kind, path: path, detail: detail)
        }
        sqlite3_busy_timeout(db,5000)
        guard sqlite3_exec(db, "PRAGMA query_only=ON", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw Failure("无法以只读模式查询短信数据库。")
        }
        return db
    }

    private static func withReadTransaction<T>(_ db: OpaquePointer, _ read: () throws -> T) throws -> T {
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw Failure("信息数据库正忙，请稍后重试。") }
        defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
        return try read()
    }

    private enum InboundPurpose { case count, matching, cleanup }

    private static func inboundSQL(_ db: OpaquePointer?, purpose: InboundPurpose, ids: [Int64]? = nil) throws -> String {
        func columns(_ table:String)->Set<String> {
            var q:OpaquePointer?;var names=Set<String>()
            guard sqlite3_prepare_v2(db,"PRAGMA table_info(\(table))",-1,&q,nil)==SQLITE_OK else {return names};defer{sqlite3_finalize(q)}
            while sqlite3_step(q)==SQLITE_ROW {if let t=sqlite3_column_text(q,1){names.insert(String(cString:t))}}
            return names
        }
        let cols=columns("message")
        guard Set(["text","attributedBody","handle_id","date","is_from_me","service"]).isSubset(of:cols),
              columns("handle").contains("id"),columns("chat_message_join").contains("message_id") else {
            throw Failure("此版本的信息数据库结构不受支持；未作任何修改。")
        }
        let spam=cols.contains("is_spam") ? "coalesce(m.is_spam,0)" : "0"
        let filter=cols.contains("filter_action") ? "coalesce(m.filter_action,0)" : "0"
        let normal=cols.contains("associated_message_type") ? "AND coalesce(m.associated_message_type,0)=0" : ""
        let item=cols.contains("item_type") ? "AND coalesce(m.item_type,0)=0" : ""
        let hasRecentlyDeleted = columns("chat_recoverable_message_join").contains("message_id")
        let guid = purpose == .cleanup && cols.contains("guid") && hasRecentlyDeleted ? "m.guid" : "NULL"
        var exclusions: [String] = []
        if hasRecentlyDeleted {
            // Some synced rows can retain an active chat link while they are in Recently Deleted.
            exclusions.append("AND NOT EXISTS(SELECT 1 FROM chat_recoverable_message_join r WHERE r.message_id=m.ROWID)")
        }
        if purpose == .cleanup {
            exclusions += ["cache_has_attachments", "is_audio_message", "is_service_message"].filter(cols.contains)
                .map { "AND coalesce(m.\($0),0)=0" }
            exclusions += ["recoverable_message_part", "message_attachment_join"].filter { columns($0).contains("message_id") }
                .map { "AND NOT EXISTS(SELECT 1 FROM \($0) excluded WHERE excluded.message_id=m.ROWID)" }
        }
        if let ids {
            // Only Int64 identifiers reach this list, including selections larger than SQLite's bind limit.
            let values = ids.map(String.init).joined(separator: ",")
            exclusions.append("AND m.ROWID IN (\(values))")
        }
        let fields = purpose == .count ? "h.id, COUNT(*)" : "h.id,m.date,m.text,m.attributedBody,\(spam),\(filter),m.ROWID,\(guid)"
        return """
        SELECT \(fields)
        FROM message m JOIN handle h ON h.ROWID=m.handle_id
        WHERE m.is_from_me=0 AND m.service='SMS' \(normal) \(item) \(exclusions.joined(separator: " "))
        AND abs(CAST(coalesce(m.date,0) AS REAL)) <= \(Double.greatestFiniteMagnitude)
        AND EXISTS(SELECT 1 FROM chat_message_join j WHERE j.message_id=m.ROWID)
        \(purpose == .count ? "GROUP BY h.id" : "ORDER BY m.ROWID")
        """
    }

    private static func readInbound<T>(_ db: OpaquePointer?, cleanup: Bool, ids: [Int64]? = nil, collect: (IncomingSMS) -> T?) throws -> [T] {
        let sql = try inboundSQL(db, purpose: cleanup ? .cleanup : .matching, ids: ids)
        var query:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&query,nil)==SQLITE_OK else {throw Failure("读取短信失败：\(String(cString:sqlite3_errmsg(db)))")}
        defer {sqlite3_finalize(query)}
        var rows=[T]();var step=sqlite3_step(query)
        while step==SQLITE_ROW {
            defer {step=sqlite3_step(query)}
            guard let sender = string(query, 0) else { continue }
            guard cleanup ? !sender.isEmpty : TextRules.isSender(sender) else { continue }
            let raw=sqlite3_column_double(query,1)
            let value = body(query, text: 2, archive: 3)
            let row = IncomingSMS(id: sqlite3_column_int64(query,6), sender: sender, date: date(from: raw), text: value.text,
                                  flagged: sqlite3_column_int(query,4) != 0 || sqlite3_column_int(query,5) == 2,
                                  decodingFailed: value.failed, guid: string(query, 7))
            if let result = collect(row) { rows.append(result) }
        }
        guard step==SQLITE_DONE else {throw Failure("短信读取中断，请重新扫描。")}
        return rows
    }

    private static func activeBodyCounts(_ db: OpaquePointer?, wanted: Set<String>) throws -> [String: Int] {
        // Include every service and direction because Messages search spans them all.
        let sql = """
        SELECT m.text,m.attributedBody FROM message m
        WHERE EXISTS(SELECT 1 FROM chat_message_join c WHERE c.message_id=m.ROWID)
        """
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else {
            throw Failure("无法核对短信正文是否唯一。")
        }
        defer { sqlite3_finalize(query) }
        var counts = [String: Int]()
        var step = sqlite3_step(query)
        while step == SQLITE_ROW {
            defer { step = sqlite3_step(query) }
            guard let text = body(query, text: 0, archive: 1).text else { continue }
            let normalized = MessageText.normalized(text)
            if wanted.contains(normalized) { counts[normalized, default: 0] += 1 }
        }
        guard step == SQLITE_DONE else { throw Failure("短信重复检查中断。") }
        return counts
    }

    private static func identity(guid: String, text: String) -> SMSMessageIdentity? {
        guard !guid.isEmpty else { return nil }
        return SMSMessageIdentity(guid: guid, digest: SHA256.hash(data: Data(text.utf8)))
    }

    private static func string(_ query: OpaquePointer?, _ column: Int32) -> String? {
        sqlite3_column_text(query, column).map { String(cString: $0) }
    }

    private static func date(from raw: Double) -> Date {
        Date(timeIntervalSinceReferenceDate: abs(raw) > 1e12 ? raw / 1e9 : raw)
    }

    private static func body(_ query: OpaquePointer?, text: Int32, archive: Int32) -> (text: String?, failed: Bool) {
        let plain = string(query, text)
        let count = Int(sqlite3_column_bytes(query, archive))
        guard plain?.isEmpty != false, count > 0, let bytes = sqlite3_column_blob(query, archive) else {
            return (plain, false)
        }
        let decoded = count <= 2 * 1024 * 1024 ? YPDecodeBody(Data(bytes: bytes, count: count)) : nil
        return (decoded, decoded == nil)
    }
}
