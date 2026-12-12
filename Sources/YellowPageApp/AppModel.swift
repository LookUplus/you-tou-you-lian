import SwiftUI
import AppKit
import ApplicationServices
import Contacts
import YellowPageCore

// Injectable read boundaries let permission recovery be tested without changing system settings.
struct PreparationReaders: Sendable {
    var messages: (@Sendable () throws -> Int)? = nil
    var accounts: (@Sendable () throws -> [WorkspaceAccount])? = nil
    var authorization: @Sendable () -> String = { ContactsGateway.authorization }
    var updateCatalog: @Sendable (OfficialCatalog) async throws -> Int = { try await $0.update() }
}

enum AccessCheckState: Equatable {
    case unchecked, checking, available(Int), unavailable(String)
    var isAvailable: Bool { if case .available = self { return true }; return false }
}

actor WorkspaceWorker {
    let workspace: DesktopWorkspace
    let readers: PreparationReaders
    let mode: WorkspaceMode
    init(mode: WorkspaceMode, baseDirectory: URL? = nil, readers: PreparationReaders = PreparationReaders()) {
        self.mode = mode; self.readers = readers
        workspace = DesktopWorkspace(mode: mode, baseDirectory: baseDirectory)
    }
    func cachedCatalog(_ catalog: OfficialCatalog) throws -> Int { try catalog.cached() }
    func validateTemplate(_ path: String) throws -> Int { try VCardCatalog.names(at: path).count }
    func historyWarnings() -> [String] { workspace.historyWarnings }
    func accounts() throws -> [WorkspaceAccount] { if mode == .personal, let read = readers.accounts { return try read() }; return try workspace.accounts() }
    func checkMessages() throws -> Int { if mode == .personal, let read = readers.messages { return try read() }; return try workspace.checkMessages() }
    func cleanupCandidates() throws -> [SMSCleanupCandidate] { try workspace.cleanupCandidates() }
    func deletionTargets(_ selected: [SMSCleanupCandidate]) throws -> [SMSDeletionTarget] {
        try MessagesDatabase.deletionTargets(MessagesDatabase.defaultPath, reviewed: selected)
    }
    func deletionState(_ target: SMSDeletionTarget) throws -> SMSDeletionState {
        try MessagesDatabase.deletionState(MessagesDatabase.defaultPath, target: target)
    }
    func scan(template: String?, container: String, since: Date) throws -> Plan { try workspace.scan(template: template, container: container, since: since) }
    func apply(plan: Plan, selected: Set<String>, writer: String) throws -> Journal { try workspace.apply(plan: plan, selected: selected, writer: writer) }
    func undo(_ path: String) throws -> Journal { try workspace.undo(path: path) }
    func history() throws -> [WorkspaceRecord] { try workspace.history() }
    func reset() throws { try workspace.resetDemo() }
    func recordDirectory() -> URL { workspace.runsDirectory }
}

enum Page: String, CaseIterable, Identifiable {
    case prepare = "准备资料", review = "核对号码", cleanup = "短信清理", history = "操作记录"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .prepare: return "folder"
        case .review: return "checklist"
        case .cleanup: return "text.bubble"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

struct CleanupReview: Identifiable {
    let id = UUID()
    let rows: [SMSCleanupCandidate]
    let outsideSearch: Set<Int64>
}

@MainActor final class AppModel: ObservableObject {
    @Published var confirmAdd = false
    @Published var undoRecord: WorkspaceRecord?
    @Published var confirmReset = false
    @Published var mode: WorkspaceMode = .demo
    @Published var page: Page? = .prepare
    @Published var accounts: [WorkspaceAccount] = []
    @Published var accountID = ""
    @Published var template: URL?
    @Published var templateCount = 0
    @Published var templateStatus = "正在准备 vCards 黄页…"
    @Published private(set) var usingOfficialCatalog = true
    @Published private(set) var downloadingCatalog = false
    @Published var historyWarning = ""
    @Published var choosingTemplate = false
    @Published var errorDetails = ""
    @Published var mutating = false
    @Published var limitDate = false
    @Published var since = Calendar.current.startOfDay(for: Date())
    @Published var writer = "automatic"
    @Published var plan: Plan?
    @Published var selected = Set<String>()
    @Published var records: [WorkspaceRecord] = []
    @Published var busy = false
    @Published var activity = ""
    @Published var notice = "先用演示数据熟悉操作，也可以切换到自己的数据。"
    @Published var error: String?
    @Published private(set) var messageState: AccessCheckState = .unchecked
    @Published private(set) var contactState: AccessCheckState = .unchecked
    @Published var filter = "全部"
    @Published var search = ""
    @Published private(set) var cleanupResults: [SMSCleanupCandidate]?
    @Published var cleanupCategory = SMSCleanupCategory.pickup
    @Published var cleanupQuery = ""
    @Published var cleanupSelection = Set<Int64>()
    @Published var cleanupReview: CleanupReview?
    @Published private(set) var cleanupRunning = false
    @Published private(set) var cleanupProgress: (current: Int, total: Int)?
    @Published private(set) var stopCleanupRequested = false
    @Published private(set) var automationAccess = MessagesAutomation.trusted
    @Published private(set) var cleanupNotice = ""
    private var demoRemoved = Set<Int64>()
    private var worker: WorkspaceWorker
    private let defaults: UserDefaults
    private let baseDirectory: URL?
    private let restoreAccountsOnStart: Bool
    private let readers: PreparationReaders
    private let officialCatalog: OfficialCatalog
    private var checkedOfficialThisSession = false
    private var preferences: DesktopPreferences
    private var started = false

    init(defaults: UserDefaults = .standard, baseDirectory: URL? = nil, restoreAccountsOnStart: Bool = true, readers: PreparationReaders = PreparationReaders()) {
        self.defaults = defaults; self.baseDirectory = baseDirectory; self.restoreAccountsOnStart = restoreAccountsOnStart; self.readers = readers
        officialCatalog = OfficialCatalog(directory: baseDirectory?.appendingPathComponent("Catalog"))
        preferences = DesktopPreferences.load(from: defaults)
        let mode = WorkspaceMode(rawValue: preferences.mode) ?? .demo
        self.mode = mode
        usingOfficialCatalog = preferences.templatePath == nil
        template = preferences.templatePath.map { URL(fileURLWithPath: $0) }
        accountID = mode == .personal ? preferences.accountID : ""
        if mode == .personal {
            limitDate = preferences.limitDate
            since = preferences.since
        }
        worker = WorkspaceWorker(mode: mode, baseDirectory: baseDirectory, readers: readers)
    }
    func savePreferences() {
        preferences.mode = mode.rawValue
        if !isDemo {
            preferences.templatePath = usingOfficialCatalog ? nil : template?.path; preferences.accountID = accountID
            preferences.limitDate = limitDate; preferences.since = since
        }
        preferences.save(to: defaults)
    }
    var messageAccess: String {
        switch messageState {
        case .unchecked: return "尚未检查：以实际读取结果为准"
        case .checking: return "正在检查能否读取短信…"
        case .available(let count): return "可以读取 · \(count) 条 106 短信"
        case .unavailable(let detail): return detail
        }
    }
    var contactAccess: String {
        switch contactState {
        case .unchecked: return "首次使用，请点击下方按钮发起系统授权。"
        case .checking: return "正在请求授权并读取账户…"
        case .available(let count): return count == 0 ? "已获授权，但没有找到账户。请先在「联系人」App 中添加账户。" : "已读取 \(count) 个账户，请选择导入黄页的账户。"
        case .unavailable(let detail): return detail
        }
    }
    var preparationHint: String {
        if isDemo { return accounts.isEmpty ? "正在准备演示资料…" : "演示已准备好，可以扫描。" }
        if !messageState.isAvailable { return "请在「读取本机短信」中检查短信访问。" }
        if contactState == .available(0) { return "请先在「联系人」App 中添加账户，再回来读取账户。" }
        if !contactState.isAvailable || !accounts.contains(where: { $0.id == accountID }) { return "请点击「授权并读取账户」，再选择导入黄页的账户。" }
        if usingOfficialCatalog && downloadingCatalog && templateCount == 0 { return "正在读取官方黄页，完成后即可扫描。" }
        if template == nil || templateCount == 0 { return templateStatus }
        return "准备好了，可以扫描短信。"
    }

    var isDemo: Bool { mode == .demo }
    var canScan: Bool {
        !busy && !choosingTemplate && accounts.contains { $0.id == accountID }
            && (isDemo || (templateCount > 0 && messageState.isAvailable && contactState.isAvailable))
    }
    var visibleReviewRows: [Decision] {
        guard let plan else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return plan.decisions.filter { row in
            let matchesFilter: Bool
            switch filter {
            case "可添加": matchesFilter = row.status == .add
            case "标签建议": matchesFilter = row.status == .relabel
            case "待核对": matchesFilter = row.status == .add && row.requiresReview == true
            case "已勾选": matchesFilter = selected.contains(row.sender)
            case "已保存": matchesFilter = row.status == .alreadySaved
            case "已跳过": matchesFilter = !row.isChange && row.status != .alreadySaved
            default: matchesFilter = true
            }
            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }
            let fields = [row.sender, row.contactName, row.existingPhone?.value,
                          row.status == .add ? row.labelForAddition : row.proposedLabel]
            if fields.contains(where: { $0?.localizedCaseInsensitiveContains(query) == true })
                || row.signatures.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
            return row.existingPhone.map { Self.reviewPhoneLabel($0.label).localizedCaseInsensitiveContains(query) } ?? false
        }
    }

    static func reviewPhoneLabel(_ label: String?) -> String {
        guard let label, !label.isEmpty else { return "无标签" }
        return CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: label)
    }

    func bulkReviewSenders(in visibleRows: [Decision]) -> Set<String> {
        let eligible = visibleRows.lazy.filter { row in
            if self.filter == "标签建议" { return row.status == .relabel }
            return row.status == .add && row.requiresReview != true
        }
        return Set(eligible.map(\.sender))
    }

    func showSelectedReviewRows() {
        search = ""
        filter = "已勾选"
    }
    var targetName: String { accounts.first { $0.id == accountID }?.name ?? "未选择账户" }
    var cleanupRows: [SMSCleanupCandidate] {
        let query = cleanupQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleanupResults ?? []).filter { row in
            row.category == cleanupCategory && matchesCleanupSearch(row, query: query)
        }
    }
    private func matchesCleanupSearch(_ row: SMSCleanupCandidate, query: String) -> Bool {
        query.isEmpty || row.sender.localizedCaseInsensitiveContains(query)
            || row.signature?.localizedCaseInsensitiveContains(query) == true
            || row.preview.localizedCaseInsensitiveContains(query)
    }
    func outsideCleanupSearch(in reviewed: [SMSCleanupCandidate]) -> Set<Int64> {
        let query = cleanupQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return Set(reviewed.lazy.filter { !self.matchesCleanupSearch($0, query: query) }.map(\.id))
    }
    var cleanupTerms: [String] {
        let counts = Dictionary(grouping: cleanupRows, by: \.searchTerm)
        return counts.keys.sorted { left, right in
            let leftCount = counts[left]?.count ?? 0
            let rightCount = counts[right]?.count ?? 0
            return leftCount == rightCount ? left < right : leftCount > rightCount
        }
    }
    var reviewedCleanup: [SMSCleanupCandidate] {
        (cleanupResults ?? []).filter { $0.category == cleanupCategory && cleanupSelection.contains($0.id)
            && (isDemo || $0.supportsAutomation) }
    }

    var canDeleteReviewed: Bool { !busy && !reviewedCleanup.isEmpty && (isDemo || automationAccess) }

    func selectCleanupCategory(_ category: SMSCleanupCategory) {
        guard cleanupCategory != category else { return }
        cleanupCategory = category
        cleanupReview = nil
        cleanupSelection = []
    }

    func selectVisibleCleanup() {
        cleanupSelection.formUnion(cleanupRows.filter { isDemo || $0.supportsAutomation }.map(\.id))
    }

    func beginCleanupReview() {
        guard !busy, !choosingTemplate else { return }
        let rows = reviewedCleanup
        guard !rows.isEmpty else { return }
        cleanupReview = CleanupReview(rows: rows, outsideSearch: outsideCleanupSearch(in: rows))
    }
    var selectedChanges: (added: Int, relabeled: Int) {
        guard let plan else { return (0, 0) }
        return plan.decisions.reduce(into: (added: 0, relabeled: 0)) { count, row in
            guard selected.contains(row.sender) else { return }
            if row.status == .add { count.added += 1 }
            if row.status == .relabel { count.relabeled += 1 }
        }
    }

    static func changeSummary(added: Int, relabeled: Int) -> String {
        var parts = [String]()
        if added > 0 { parts.append("新增 \(added) 个号码") }
        if relabeled > 0 { parts.append("更新 \(relabeled) 个标签") }
        return parts.joined(separator: "、")
    }

    func perform(_ description: String, _ body: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; activity = description; error = nil
        Task {
            defer { busy = false; activity = "" }
            do { try await body() }
            catch {
                if error is MessagesAccessError {
                    self.messageState = .unavailable(DesktopError.message(error)); self.invalidate(); self.page = .prepare
                }
                self.errorDetails = String(describing: error)
                self.error = DesktopError.message(error)
            }
        }
    }

    func start() {
        guard !started else { return }; started = true
        perform("准备资料…") {
            if self.isDemo { try await self.readAccounts() }
            else {
                if let template = self.template, !self.usingOfficialCatalog || !self.downloadingCatalog {
                    do { self.templateCount = try await self.worker.validateTemplate(template.path); if !self.usingOfficialCatalog { self.templateStatus = "已识别 \(self.templateCount) 家企业" } }
                    catch { self.templateCount = 0; self.templateStatus = DesktopError.message(error) }
                }
                // Previously granted access can be restored silently; first-run authorization is explicit.
                await self.refreshMessages()
                if self.restoreAccountsOnStart && self.readers.authorization() == "完整访问" {
                    // Account failure stays in its own step; it must not block the other preparation checks.
                    do { try await self.readAccounts() } catch { }
                }
            }
            try await self.readHistory()
        }
        if !isDemo && usingOfficialCatalog && !checkedOfficialThisSession {
            refreshOfficialCatalog()
        }
    }
    private func readAccounts() async throws {
        contactState = .checking
        do { accounts = try await worker.accounts(); contactState = .available(accounts.count) }
        catch {
            accounts = []; contactState = .unavailable(DesktopError.message(error)); invalidate()
            throw error
        }
        if !accounts.contains(where: { $0.id == accountID }) {
            accountID = accounts.first(where: \.isDefault)?.id ?? accounts.first?.id ?? ""
        }
        if accounts.isEmpty { notice = "没有找到通讯录账户。请先在「联系人」App 中添加账户并导入企业名片。" }
        if isDemo { messageState = .available(0) }
        savePreferences()
    }
    private func readHistory() async throws {
        records = try await worker.history()
        let warnings = await worker.historyWarnings()
        historyWarning = warnings.isEmpty ? "" : "有 \(warnings.count) 份记录无法读取，已保留原文件；其他记录仍可查看。"
    }
    func changeMode(_ newMode: WorkspaceMode) {
        guard !busy, !choosingTemplate, mode != newMode else { return }
        savePreferences()
        mode = newMode; worker = WorkspaceWorker(mode: newMode, baseDirectory: baseDirectory, readers: readers)
        plan = nil; selected = []; search = ""; accounts = []; accountID = ""; records = []; error = nil
        cleanupResults = nil; cleanupCategory = .pickup; cleanupQuery = ""; cleanupNotice = ""; cleanupSelection = []
        cleanupReview = nil
        demoRemoved = []
        historyWarning = ""; messageState = .unchecked; contactState = .unchecked; page = .prepare; writer = "automatic"
        limitDate = isDemo ? false : preferences.limitDate
        since = isDemo ? Calendar.current.startOfDay(for: Date()) : preferences.since
        if !isDemo { accountID = preferences.accountID }
        savePreferences()
        notice = isDemo ? "演示数据完全虚构，可以反复扫描、添加和撤销。" : "选择黄页和账户后扫描；添加前会再次请你确认。"
        started = false; start()
    }
    func loadAccounts() {
        perform("读取账户…") {
            try await self.readAccounts(); self.invalidate()
        }
    }
    private func refreshMessages() async {
        // An old successful check, or a remembered preference, is never evidence of current access.
        messageState = .checking; invalidate()
        do { messageState = .available(try await worker.checkMessages()) }
        catch { messageState = .unavailable(DesktopError.message(error)); errorDetails = String(describing: error) }
    }
    func checkMessages() {
        perform("检查短信访问…") { await self.refreshMessages() }
    }
    func invalidateMessageAccess() {
        cleanupReview = nil
        messageState = .unchecked; cleanupResults = nil; cleanupNotice = ""; cleanupSelection = []; invalidate()
    }
    func invalidateContactAccess() {
        accounts = []; contactState = .unchecked; invalidate()
    }
    func refreshContactAuthorization() {
        guard !isDemo, !busy, contactState.isAvailable, readers.authorization() != "完整访问" else { return }
        invalidateContactAccess()
        contactState = .unavailable("联系人权限已变化。请在系统设置中允许完整访问，再点「授权并读取账户」。")
    }
    func chooseTemplate() {
        guard !busy, !choosingTemplate, !isDemo else { return }
        choosingTemplate = true
        let panel = NSOpenPanel()
        panel.title = "选择 vCards 黄页"; panel.prompt = "选择"
        panel.message = "选择 archive 解压文件夹，或 default.vcf 等 vCard 文件。"
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.begin { result in
            Task { @MainActor in
                self.choosingTemplate = false
                if result == .OK, let url = panel.url { self.selectTemplate(url) }
            }
        }
    }
    func useOfficialCatalog() {
        guard !busy, !isDemo else { return }
        if !usingOfficialCatalog {
            usingOfficialCatalog = true
            template = nil
            templateCount = 0
            invalidate()
        }
        refreshOfficialCatalog()
    }

    private func refreshOfficialCatalog() {
        guard !downloadingCatalog else { return }
        checkedOfficialThisSession = true
        downloadingCatalog = true
        templateStatus = "正在检查 GitHub 最新黄页…"
        let catalog = officialCatalog
        Task {
            defer { self.downloadingCatalog = false }
            let cached = try? await self.worker.cachedCatalog(catalog)
            if !self.isDemo && self.usingOfficialCatalog {
                self.template = cached == nil ? nil : catalog.file
                self.templateCount = cached ?? 0
                if let cached { self.templateStatus = "已载入缓存 · \(cached) 家企业，正在检查更新…" }
            }
            var count = cached
            var status = ""
            do {
                count = try await self.readers.updateCatalog(catalog)
                status = "已获取最新官方黄页 · \(count ?? 0) 家企业"
            } catch {
                status = cached.map { "在线更新失败，使用上次缓存 · \($0) 家企业" }
                    ?? "暂时无法下载官方黄页。可以重试或选择本地资料。"
            }
            guard !self.isDemo else { self.checkedOfficialThisSession = false; return }
            guard self.usingOfficialCatalog else { return }
            self.template = count == nil ? nil : catalog.file
            self.templateCount = count ?? 0
            self.templateStatus = status
            // A reviewed plan retains the catalog evidence used by its own scan.
            // A background refresh applies to the next scan without clearing that selection.
        }
    }

    func selectTemplate(_ url: URL) {
        guard !busy, !isDemo else { return }
        usingOfficialCatalog = false
        template = url; templateCount = 0; invalidate()
        perform("检查黄页资料…") {
            do { self.templateCount = try await self.worker.validateTemplate(url.path); self.templateStatus = "已识别 \(self.templateCount) 家企业" }
            catch { self.templateStatus = DesktopError.message(error); throw error }
        }
    }
    func invalidate() { plan = nil; selected = []; search = ""; savePreferences() }

    func scanCleanup() {
        guard !choosingTemplate else { return }
        perform("正在按短信内容归类…") {
            self.cleanupReview = nil
            self.cleanupResults = nil
            self.cleanupNotice = ""
            self.cleanupSelection = []
            let results = try await self.worker.cleanupCandidates().filter { !self.isDemo || !self.demoRemoved.contains($0.id) }
            self.cleanupResults = results
            if !results.contains(where: { $0.category == self.cleanupCategory }), let first = results.first {
                self.cleanupCategory = first.category
            }
            self.cleanupNotice = results.isEmpty ? "没有找到符合规则的短信。" : "共找到 \(results.count) 条，按类别查看。"
        }
    }

    func refreshAutomationAccess() { automationAccess = MessagesAutomation.trusted }

    func requestAutomationAccess() {
        guard !busy, !isDemo else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        automationAccess = AXIsProcessTrustedWithOptions(options)
        if !automationAccess { settings("Privacy_Accessibility") }
    }

    func previewCleanupLocation() {
        guard automationAccess, !isDemo, !busy else { return }
        let candidates = Array(cleanupRows.filter(\.supportsAutomation).prefix(6))
        perform("正在验证短信定位…") {
            let targets = try await self.worker.deletionTargets(candidates)
            guard !targets.isEmpty else { self.cleanupNotice = "这组没有可唯一定位的短信。"; return }
            let automation = try await self.openMessagesAutomation()
            defer { automation.clearSearch(); self.returnFromMessages() }
            for target in targets {
                if try await automation.checkLocation(target) {
                    self.cleanupNotice = "定位成功，已核对这条短信的系统删除操作。"
                    return
                }
            }
            self.cleanupNotice = automation.locationFailure
        }
    }

    func stopCleanup() {
        guard cleanupRunning else { return }
        stopCleanupRequested = true
        activity = "正在停止清理…"
    }

    func deleteReviewedMessages(reviewID: UUID, excluding: Set<Int64> = []) {
        guard canDeleteReviewed, let review = cleanupReview, reviewID == review.id else { return }
        let reviewed = review.rows.filter { cleanupSelection.contains($0.id) && !excluding.contains($0.id) }
        guard !reviewed.isEmpty else { return }
        cleanupReview = nil
        cleanupSelection = Set(reviewed.map(\.id))
        cleanupRunning = true
        mutating = true
        stopCleanupRequested = false
        perform("正在核对所选短信…") {
            defer {
                self.cleanupRunning = false
                self.cleanupProgress = nil
                self.stopCleanupRequested = false
                self.mutating = false
            }
            if self.isDemo {
                let removed = Set(reviewed.map(\.id))
                self.demoRemoved.formUnion(removed)
                self.cleanupResults?.removeAll { removed.contains($0.id) }
                self.cleanupSelection.subtract(removed)
                self.cleanupNotice = "演示已移除 \(removed.count) 条短信。"
                return
            }
            let targets = try await self.worker.deletionTargets(reviewed)
            guard !targets.isEmpty else { self.cleanupNotice = "这批短信的内容有变化或重复。请重新扫描。"; return }
            let automation = try await self.openMessagesAutomation()
            defer { automation.clearSearch(); self.returnFromMessages() }
            let state: (SMSDeletionTarget) async throws -> SMSDeletionState = { try await self.worker.deletionState($0) }
            let shouldStop = { self.stopCleanupRequested }
            let result = await MessageBatch.run(
                targets: targets,
                state: state,
                move: { target in
                    try await automation.moveToRecentlyDeleted(target, state: { try await state(target) }, shouldStop: shouldStop)
                },
                shouldStop: shouldStop,
                progress: { current, total in
                    self.cleanupProgress = (current, total)
                    self.activity = "正在处理第 \(current) / \(total) 条短信…"
                }
            )
            self.cleanupResults?.removeAll { result.removed.contains($0.id) }
            self.cleanupSelection.subtract(result.removed)
            self.cleanupNotice = result.summary(reviewedCount: reviewed.count, targetCount: targets.count)
        }
    }

    private func openMessagesAutomation() async throws -> MessagesAutomation {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MessagesAutomation.bundleID) else {
            throw Failure("找不到 macOS「信息」App。")
        }
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        let automation = try MessagesAutomation(process: app)
        try await automation.ready()
        return automation
    }

    private func returnFromMessages() {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == MessagesAutomation.bundleID {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    func openCleanupSearch(_ term: String) {
        guard !busy, !term.isEmpty else { return }
        if isDemo {
            cleanupNotice = "查找词「\(term)」。实际清理时在「信息」里按 ⌘F 粘贴。"
            return
        }
        perform("正在打开「信息」…") {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.MobileSMS") else {
                throw Failure("找不到 macOS「信息」App。")
            }
            let clipboard = NSPasteboard.general
            clipboard.clearContents()
            clipboard.setString(term, forType: .string)
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            self.cleanupNotice = "已拷贝「\(term)」，在「信息」中按 ⌘F 粘贴。"
        }
    }

    func scan() {
        guard canScan else { notice = preparationHint; return }
        perform("正在读取和匹配短信…") {
            self.invalidate()
            // Recheck immediately before scanning too: permissions may have changed while the window stayed open.
            if !self.isDemo {
                await self.refreshMessages()
                guard self.messageState.isAvailable else { self.page = .prepare; self.notice = "短信暂时无法读取，请在「读取本机短信」中重新检查。"; return }
                let originalAccount = self.accountID
                do { try await self.readAccounts() }
                catch { self.page = .prepare; throw error }
                guard self.accountID == originalAccount, self.accounts.contains(where: { $0.id == originalAccount }) else {
                    self.page = .prepare; self.notice = "原来选择的账户已不可用，请重新选择账户后扫描。"; return
                }
            }
            let plan = try await self.worker.scan(template: self.template?.path, container: self.accountID,
                since: self.limitDate ? Calendar.current.startOfDay(for: self.since) : Date(timeIntervalSince1970: 0))
            self.plan = plan
            self.selected = Set(plan.additions.filter { $0.requiresReview != true }.map(\.sender))
            self.filter = !plan.additions.isEmpty ? "可添加" : (plan.labelSuggestions.isEmpty ? "全部" : "标签建议")
            self.page = .review
            self.notice = plan.changes.isEmpty ? "这次没有新的号码或标签建议。" : "核对后勾选要保存的变更。"
        }
    }
    func apply() {
        guard !busy, let plan, !selected.isEmpty else { return }
        mutating = true
        let selection = selected
        perform(self.isDemo ? "正在模拟保存…" : "正在保存变更…") {
            defer { self.invalidate(); self.mutating = false }
            do {
                let journal = try await self.worker.apply(plan: plan, selected: selection, writer: self.writer)
                let added = journal.entries.reduce(0) { $0 + $1.added.count }
                let relabeled = journal.entries.reduce(0) { $0 + ($1.labelEdits?.count ?? 0) }
                let summary = Self.changeSummary(added: added, relabeled: relabeled)
                self.notice = self.isDemo ? "演示已保存，\(summary)。" : "已保存，\(summary)。可在「联系人」App 核对。"
                self.page = .history
                do { try await self.readHistory() } catch { self.historyWarning = "变更已保存。请刷新操作记录后查看。" }
            } catch {
                try? await self.readHistory()
                self.page = .history
                self.notice = "操作未全部完成，请先查看记录；重新扫描后再继续。"
                throw error
            }
        }
    }
    func undo(_ record: WorkspaceRecord) {
        guard !busy else { return }; mutating = true
        perform("正在撤销…") {
            defer { self.mutating = false }
            self.invalidate()
            let journal = try await self.worker.undo(record.path)
            let pending = journal.entries.filter { $0.state == "prepared" }.count
            try await self.readHistory()
            self.notice = pending == 0 ? "已撤销本次保存的变更。" : "已撤销可核实的变更。还有 \(pending) 张名片需要人工核对。"
        }
    }
    func loadHistory() {
        perform("读取操作记录…") { try await self.readHistory() }
    }
    func resetDemo() {
        guard isDemo else { return }
        perform("重置演示…") {
            try await self.worker.reset(); self.invalidate(); self.records = []; self.page = .prepare
            self.demoRemoved = []; self.cleanupResults = nil; self.cleanupSelection = []; self.cleanupNotice = ""
            self.cleanupQuery = ""; self.cleanupCategory = .pickup; self.cleanupReview = nil
            self.limitDate = false; self.notice = "演示已重置，可以重新扫描。真实通讯录未被修改。"
        }
    }
    func revealRecords() {
        Task {
            let directory = await worker.recordDirectory()
            if FileManager.default.fileExists(atPath: directory.path) { NSWorkspace.shared.open(directory) }
        }
    }
    func revealTemplate() {
        if let template { NSWorkspace.shared.activateFileViewerSelecting([template]) }
    }
    func revealCurrentApp() { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
    func settings(_ pane: String) {
        guard !busy, !isDemo else { return }
        if pane == "Privacy_AllFiles" { invalidateMessageAccess() }
        if pane == "Privacy_Contacts" { invalidateContactAccess() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) { NSWorkspace.shared.open(url) }
    }
}
