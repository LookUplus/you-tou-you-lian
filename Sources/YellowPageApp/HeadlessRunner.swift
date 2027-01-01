import AppKit
import Contacts
import Darwin
import Foundation
import YellowPageCore

enum HeadlessSelection: Equatable {
    case inline(String)
    case file(String)
}

enum HeadlessCommand: Equatable {
    case help
    case doctor
    case accounts
    case scan(container: String, out: String, since: Date?, template: String?)
    case apply(plan: String, selection: HeadlessSelection, writer: String)
    case review(plan: String, statuses: Set<DecisionStatus>?, out: String?)
    case suggest(plan: String?, extraSignatures: [String], statuses: Set<DecisionStatus>?, container: String?, limit: Int, out: String?)
    case checkAliases(container: String?, out: String?)
}

struct HeadlessInvocation: Equatable {
    let command: HeadlessCommand
    let logPath: String?
}

enum HeadlessParser {
    static let usage = """
    有头有脸 无头模式（与图形版共用同一签名身份、通讯录权限和完全磁盘访问）

    用法（在 有头有脸.app/Contents/MacOS/YellowPageApp 上执行，或经 open -W 启动）：
      YellowPageApp --headless doctor [--log <日志文件>]
      YellowPageApp --headless accounts [--log <日志文件>]
      YellowPageApp --headless scan --out <计划.json> --container <账户标识>
                    [--since YYYY-MM-DD] [--vcards <.vcf 或解压目录>] [--log <日志文件>]
      YellowPageApp --headless apply --plan <计划.json> --yes
                    (--selected <逗号分隔号码> | --selected-file <每行一个号码的文件>)
                    [--writer automatic|native|contacts-app] [--log <日志文件>]
      YellowPageApp --headless review --plan <计划.json> [--status <状态,逗号分隔>] [--out <摘要.json>] [--log <日志>]
      YellowPageApp --headless suggest (--plan <计划.json> [--status <状态,逗号分隔>] | --signature <签名> [--signature ...])
                    [--container <账户标识>] [--limit 1-50] [--out <建议.json>] [--log <日志>]
      YellowPageApp --headless check-aliases [--container <账户标识>] [--out <报告.json>] [--log <日志>]

    安全规则：
      - review 只读本地计划文件并输出品牌级摘要（号码自动掩码，不输出完整号码），不需要系统权限。
      - suggest 与 check-aliases 只读通讯录名片用于人工核对参考，不读取 chat.db、不写通讯录，不改变自动匹配规则。
      - scan 只读本机短信与通讯录，计划文件权限 0600 且绝不覆盖已有文件；个人模式会自动读取
        ~/Library/Application Support/YellowPage/aliases.json（若存在）。
      - apply 必须显式提供 --yes 和具体勾选号码，先重新核对权限、短信与名片快照；
        操作记录写入 ~/Library/Application Support/YellowPage/Runs/，可在图形版「操作记录」中查看和撤销。
    """

    static func day(_ value: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let result = formatter.date(from: value), formatter.string(from: result) == value, result <= Date() else {
            throw Failure("日期格式应为 YYYY-MM-DD，且不能晚于今天。")
        }
        return result
    }

    private static func fullPath(_ input: String) -> String {
        URL(fileURLWithPath: (input as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    static func parse(_ arguments: [String]) throws -> HeadlessInvocation {
        guard arguments.first == "--headless" else { throw Failure("无头模式入口参数应为 --headless。") }
        let rest = Array(arguments.dropFirst())
        guard !rest.isEmpty else { return HeadlessInvocation(command: .help, logPath: nil) }

        var options: [String: String] = [:]
        var signatureOptions: [String] = []
        var yes = false
        let allowedOptions: Set<String>
        let allowedFlags: Set<String>
        let sub = rest[0]

        switch sub {
        case "help", "--help", "-h":
            allowedOptions = ["log"]; allowedFlags = []
        case "doctor", "accounts":
            allowedOptions = ["log"]; allowedFlags = []
        case "scan":
            allowedOptions = ["out", "container", "since", "vcards", "log"]; allowedFlags = []
        case "apply":
            allowedOptions = ["plan", "selected", "selected-file", "writer", "log"]; allowedFlags = ["yes"]
        case "review":
            allowedOptions = ["plan", "status", "out", "log"]; allowedFlags = []
        case "suggest":
            allowedOptions = ["plan", "signature", "status", "container", "limit", "out", "log"]; allowedFlags = []
        case "check-aliases":
            allowedOptions = ["container", "out", "log"]; allowedFlags = []
        default:
            throw Failure("未知的无头子命令：\(sub)")
        }

        var index = 1
        while index < rest.count {
            let value = rest[index]
            if value == "--yes" {
                guard allowedFlags.contains("yes"), !yes else { throw Failure("不支持或重复的参数：--yes") }
                yes = true
                index += 1
                continue
            }
            if value.hasPrefix("--") {
                let name = String(value.dropFirst(2))
                if name == "signature", sub == "suggest" {
                    guard index + 1 < rest.count, !rest[index + 1].hasPrefix("--"), !rest[index + 1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw Failure("参数 --signature 缺少有效值。")
                    }
                    signatureOptions.append(rest[index + 1])
                    index += 2
                    continue
                }
                guard allowedOptions.contains(name), options[name] == nil, index + 1 < rest.count,
                      !rest[index + 1].hasPrefix("--") else {
                    throw Failure("未知、重复或缺少值的参数：\(value)")
                }
                options[name] = rest[index + 1]
                index += 2
                continue
            }
            throw Failure("无头子命令不接受额外位置参数：\(value)")
        }

        let logPath = options["log"].map(fullPath)
        switch sub {
        case "help", "--help", "-h":
            return HeadlessInvocation(command: .help, logPath: logPath)
        case "doctor":
            return HeadlessInvocation(command: .doctor, logPath: logPath)
        case "accounts":
            return HeadlessInvocation(command: .accounts, logPath: logPath)
        case "scan":
            guard let out = options["out"], !out.isEmpty else { throw Failure("scan 缺少 --out。") }
            guard let container = options["container"], !container.isEmpty else { throw Failure("scan 缺少 --container。") }
            let since = try options["since"].map(day)
            return HeadlessInvocation(command: .scan(container: container, out: fullPath(out),
                                                     since: since, template: options["vcards"].map(fullPath)), logPath: logPath)
        case "apply":
            guard let plan = options["plan"], !plan.isEmpty else { throw Failure("apply 缺少 --plan。") }
            guard yes else { throw Failure("尚未写入。核对计划后必须加 --yes 才会执行。") }
            guard (options["selected"] != nil) != (options["selected-file"] != nil) else {
                throw Failure("apply 必须通过 --selected 或 --selected-file 二选一明确指定要保存的号码。")
            }
            let selection: HeadlessSelection
            if let text = options["selected"] {
                selection = .inline(text)
            } else {
                selection = .file(fullPath(options["selected-file"]!))
            }
            let writer = options["writer"] ?? "automatic"
            guard ["automatic", "native", "contacts-app"].contains(writer) else { throw Failure("writer 只能是 automatic、native 或 contacts-app。") }
            return HeadlessInvocation(command: .apply(plan: fullPath(plan), selection: selection, writer: writer), logPath: logPath)
        case "review":
            guard let plan = options["plan"], !plan.isEmpty else { throw Failure("review 缺少 --plan。") }
            let statuses = try options["status"].map(ReviewSupport.parseStatuses)
            let planPath = fullPath(plan)
            let out = try checkedOutPath(options["out"], inputPaths: [planPath])
            return HeadlessInvocation(command: .review(plan: planPath, statuses: statuses, out: out), logPath: logPath)
        case "suggest":
            let planPath = options["plan"].map(fullPath)
            let statuses = try options["status"].map(ReviewSupport.parseStatuses)
            let container = options["container"].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            if planPath == nil {
                guard !signatureOptions.isEmpty, container != nil else {
                    throw Failure("不带 --plan 的 suggest 至少需要 --signature 和 --container。")
                }
            }
            var limit = 5
            if let rawLimit = options["limit"] {
                guard let parsed = Int(rawLimit), (1...50).contains(parsed) else { throw Failure("--limit 必须是 1 到 50 的整数。") }
                limit = parsed
            }
            let out = try checkedOutPath(options["out"], inputPaths: planPath.map { [$0] } ?? [])
            return HeadlessInvocation(command: .suggest(plan: planPath, extraSignatures: signatureOptions,
                                                         statuses: statuses, container: container, limit: limit, out: out), logPath: logPath)
        case "check-aliases":
            let container = options["container"].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            let out = try checkedOutPath(options["out"], inputPaths: [])
            return HeadlessInvocation(command: .checkAliases(container: container, out: out), logPath: logPath)
        default:
            throw Failure("未知的无头子命令。")
        }
    }

    private static func checkedOutPath(_ raw: String?, inputPaths: [String]) throws -> String? {
        guard let raw else { return nil }
        let path = fullPath(raw)
        guard !inputPaths.contains(path) else { throw Failure("--out 不能与输入计划路径相同。") }
        return path
    }

    static func loadSelected(_ selection: HeadlessSelection) throws -> Set<String> {
        let rawValues: [String]
        switch selection {
        case .inline(let text):
            rawValues = text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        case .file(let file):
            let attrs = try? FileManager.default.attributesOfItem(atPath: file)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0, size <= 8 * 1024 * 1024 else { throw Failure("无法读取 --selected-file，或文件为空/过大。") }
            let content: String
            do { content = try String(contentsOfFile: file, encoding: .utf8) }
            catch { throw Failure("无法以 UTF-8 读取 --selected-file。") }
            rawValues = content.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        }
        var selected = Set<String>()
        for raw in rawValues {
            let normalized = TextRules.phone(raw)
            guard !normalized.isEmpty else { throw Failure("包含无法识别的号码格式。") }
            selected.insert(normalized)
        }
        guard !selected.isEmpty else { throw Failure("勾选的号码列表为空。") }
        return selected
    }

    static func parseSelectedSubset(_ selected: Set<String>, plan: Plan) throws -> Set<String> {
        let available = Set(plan.changes.map(\.sender))
        guard !selected.isEmpty, selected.isSubset(of: available) else {
            let outside = selected.subtracting(available).count
            throw Failure("有 \(outside) 个勾选号码不在该计划的待变更项中，请重新扫描或核对清单。")
        }
        return selected
    }
}

enum HeadlessRunner {
    private final class ExitState: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var code: Int32 = 1

        func finish(_ code: Int32) {
            lock.lock(); defer { lock.unlock() }
            self.code = code; finished = true
        }
        var isFinished: Bool {
            lock.lock(); defer { lock.unlock() }
            return finished
        }
        var exitCode: Int32 {
            lock.lock(); defer { lock.unlock() }
            return code
        }
    }

    static func runIfRequested() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "--headless" else { return }

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        umask(0o077)

        let invocation: HeadlessInvocation
        do {
            invocation = try HeadlessParser.parse(args)
        } catch {
            let text = "参数错误：\(error)\n\n\(HeadlessParser.usage)\n"
            FileHandle.standardError.write(Data(text.utf8))
            exit(2)
        }

        if let logPath = invocation.logPath {
            let url = URL(fileURLWithPath: logPath)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(logPath, O_WRONLY | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
            if fd >= 0 {
                dup2(fd, STDOUT_FILENO)
                dup2(fd, STDERR_FILENO)
                close(fd)
                setvbuf(stdout, nil, _IONBF, 0)
                setvbuf(stderr, nil, _IONBF, 0)
            }
        }

        let state = ExitState()
        DispatchQueue.global(qos: .userInitiated).async {
            var summary: [String: Any] = [:]
            do {
                summary = try execute(invocation.command)
                summary["ok"] = true
                state.finish(0)
            } catch {
                let friendly = DesktopError.message(error)
                print("HEADLESS_ERROR \(friendly)")
                summary = ["ok": false, "error": friendly, "detail": String(describing: error)]
                state.finish(1)
            }
            if let logPath = invocation.logPath {
                let resultPath = logPath + ".result.json"
                if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted]) {
                    try? data.write(to: URL(fileURLWithPath: resultPath), options: .atomic)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: resultPath)
                }
            }
        }

        // Keep main run loop pumping so main-thread AppleScript (DispatchQueue.main.sync) can execute.
        while !state.isFinished {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        exit(state.exitCode)
    }

    private static func execute(_ command: HeadlessCommand) throws -> [String: Any] {
        switch command {
        case .help:
            print(HeadlessParser.usage)
            return ["ok": true]

        case .doctor:
            let auth = ContactsGateway.authorization
            print("通讯录权限：\(auth)")
            let count = try MessagesDatabase.matchingMessageCount(MessagesDatabase.defaultPath)
            print("短信读取：可以读取（\(count) 条符合条件的 106 短信）")
            guard auth == "完整访问" else { throw Failure("通讯录尚未获得完整访问权限，请在弹窗中允许「有头有脸」完整访问通讯录。") }
            print("DOCTOR_OK")
            return ["ok": true, "contacts": auth, "matchingMessages": count]

        case .accounts:
            let containers = try ContactsGateway().containers()
            for c in containers {
                print("\(c.isDefault ? "*" : " ") \(c.name)  \(c.id)")
            }
            print("ACCOUNTS_OK count=\(containers.count)")
            return ["ok": true, "count": containers.count]

        case .scan(let container, let out, let since, let template):
            guard !FileManager.default.fileExists(atPath: out) else { throw Failure("输出计划文件已存在，请换一个路径。") }
            let templatePath: String
            if let template {
                templatePath = template
            } else {
                let cache = OfficialCatalog().file.path
                guard FileManager.default.fileExists(atPath: cache) else {
                    throw Failure("尚未缓存官方黄页，请先用 --vcards 指定本地 .vcf 文件或解压目录。")
                }
                templatePath = cache
            }
            // Fail fast on permissions before parsing the full vCards file.
            _ = try MessagesDatabase.matchingMessageCount(MessagesDatabase.defaultPath)
            try ContactsGateway().authorize()

            let start = since ?? Calendar.current.startOfDay(for: Date().addingTimeInterval(-30 * 86400))
            let workspace = DesktopWorkspace(mode: .personal)
            let plan = try workspace.scan(template: templatePath, container: container, since: start)
            try JSONFile.write(plan, to: out, overwrite: false)

            let reviewCount = plan.additions.filter { $0.requiresReview == true }.count
            let skipped = Dictionary(grouping: plan.decisions.filter { !$0.isChange }, by: { $0.status.rawValue })
            let skippedSummary = skipped.keys.sorted().map { "\($0)=\(skipped[$0]?.count ?? 0)" }.joined(separator: ",")
            print("SCAN_OK out=\(out) scanned=\(plan.scannedMessages) additions=\(plan.additions.count) direct=\(plan.additions.count - reviewCount) review=\(reviewCount) labelSuggestions=\(plan.labelSuggestions.count)")
            print("SKIPPED \(skippedSummary)")
            return ["ok": true, "out": out, "scanned": plan.scannedMessages,
                    "additions": plan.additions.count, "reviewAdditions": reviewCount,
                    "labelSuggestions": plan.labelSuggestions.count]

        case .apply(let planPath, let selection, let writer):
            let selected = try HeadlessParser.loadSelected(selection)
            let plan = try JSONFile.read(Plan.self, from: planPath)
            let checked = try HeadlessParser.parseSelectedSubset(selected, plan: plan)
            let workspace = DesktopWorkspace(mode: .personal)
            let journal = try workspace.apply(plan: plan, selected: checked, writer: writer)
            let added = journal.entries.filter { $0.state == "applied" }.reduce(0) { $0 + $1.added.count }
            let relabeled = journal.entries.filter { $0.state == "applied" }.reduce(0) { $0 + ($1.labelEdits?.count ?? 0) }
            let pending = journal.entries.filter { $0.state == "prepared" }.count
            print("APPLY_OK journal=\(workspace.lastJournalPath ?? "") writer=\(journal.writer) added=\(added) relabeled=\(relabeled) pending=\(pending)")
            return ["ok": true, "journal": workspace.lastJournalPath ?? "", "writer": journal.writer,
                    "added": added, "relabeled": relabeled, "pending": pending]

        case .review(let planPath, let statuses, let out):
            let plan = try JSONFile.read(Plan.self, from: planPath)
            let report = ReviewSupport.summarize(plan: plan, statuses: statuses)
            if let out { try JSONFile.write(report, to: out, overwrite: false) }
            print("REVIEW_OK shown=\(report.items.count) totalDecisions=\(plan.decisions.count) filter=\(report.shownFilter)")
            let counts = report.statusCounts.keys.sorted().map { "\($0)=\(report.statusCounts[$0] ?? 0)" }.joined(separator: ",")
            print("STATUS_COUNTS \(counts)")
            for item in report.items {
                let sigs = item.signatures.joined(separator: " / ")
                print("\(item.status) | \(item.maskedSender) | 名片:\(item.contactName ?? "-") | 签名:\(sigs.isEmpty ? "-" : sigs) | 标签:\(item.label) | 待核对:\(item.requiresReview) | \(item.reason)")
            }
            return ["ok": true, "shown": report.items.count, "totalDecisions": plan.decisions.count, "statusCounts": report.statusCounts]

        case .suggest(let planPath, let extraSignatures, let statuses, let overrideContainer, let limit, let out):
            var querySet = Set(extraSignatures.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            var container = overrideContainer
            if let planPath {
                let plan = try JSONFile.read(Plan.self, from: planPath)
                if container == nil { container = plan.configuration.container }
                let effectiveStatuses = statuses ?? [.unknownSignature]
                for row in plan.decisions where effectiveStatuses.contains(row.status) {
                    querySet.formUnion(row.signatures)
                }
            }
            let queries = querySet.sorted()
            if let out, queries.isEmpty { try JSONFile.write([SignatureSuggestionResult](), to: out, overwrite: false) }
            if queries.isEmpty {
                print("SUGGEST_OK queries=0 withCandidates=0")
                return ["ok": true, "queries": 0, "withCandidates": 0]
            }
            let gw = ContactsGateway()
            try gw.authorize()
            let people = try gw.people()
            let results = queries.map { query in
                SignatureSuggestionResult(signature: query, candidates: ReviewSupport.suggest(signature: query, people: people, container: container, limit: limit))
            }
            if let out { try JSONFile.write(results, to: out, overwrite: false) }
            for result in results {
                let text = result.candidates.isEmpty
                    ? "无相近现有企业名片"
                    : result.candidates.map { "\($0.organization)（\($0.matchKind)）" }.joined(separator: "、")
                print("SUGGEST | \(result.signature) -> \(text)")
            }
            let withCandidates = results.filter { !$0.candidates.isEmpty }.count
            print("SUGGEST_OK queries=\(results.count) withCandidates=\(withCandidates)")
            return ["ok": true, "queries": results.count, "withCandidates": withCandidates]

        case .checkAliases(let containerOption, let out):
            let baseDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/YellowPage", isDirectory: true)
            let aliases = try CustomAliases.load(from: baseDir)
            let gw = ContactsGateway()
            try gw.authorize()
            let people = try gw.people()
            let containers = try gw.containers()
            let targetContainer: String
            if let containerOption {
                guard containers.contains(where: { $0.id == containerOption }) else {
                    throw Failure("指定账户不存在，请先运行 --headless accounts 查看可用账户。")
                }
                targetContainer = containerOption
            } else if let fallback = containers.first(where: \.isDefault)?.id ?? containers.first?.id {
                targetContainer = fallback
            } else {
                throw Failure("通讯录中没有可用账户。")
            }
            let report = ReviewSupport.checkAliases(aliases: aliases, people: people, container: targetContainer)
            if let out { try JSONFile.write(report, to: out, overwrite: false) }
            print("ALIASES_CHECK_OK total=\(report.totalEntries) distinctKeys=\(report.distinctAliasKeys) resolved=\(report.resolvedEntries) missingTargets=\(report.missingTargets.count) ambiguousTargets=\(report.ambiguousTargets.count)")
            for name in report.missingTargets { print("MISSING_TARGET | \(name)") }
            for name in report.ambiguousTargets { print("AMBIGUOUS_TARGET | \(name)") }
            return ["ok": true, "total": report.totalEntries, "resolved": report.resolvedEntries,
                    "missingTargets": report.missingTargets.count, "ambiguousTargets": report.ambiguousTargets.count]
        }
    }
}
