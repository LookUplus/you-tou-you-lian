import AppKit
import ApplicationServices
import Carbon
import OSLog
import YellowPageCore

enum MessageTargeting {
    static func nearestMatches<Node>(
        in root: Node, depth: Int, children: (Node) -> [Node],
        skipping: (Node) -> Bool, matching: (Node) -> Bool
    ) -> [Node] {
        var level = [root]
        for _ in 0..<depth {
            level = level.flatMap(children).filter { !skipping($0) }
            if level.isEmpty { break }
            let matches = level.filter(matching)
            if !matches.isEmpty { return matches }
        }
        return []
    }

    static func matches(_ description: String, body: String, times: Set<String>) -> Bool {
        let text = MessageText.normalized(description)
        let expected = MessageText.normalized(body)
        guard !expected.isEmpty else { return false }
        for separator in [", ", "， ", "，"] {
            guard let boundary = text.range(of: separator), boundary.lowerBound != text.startIndex else { continue }
            let remainder = text[boundary.upperBound...]
            if times.contains(where: { remainder == expected + separator + $0 }) { return true }
        }
        return false
    }

    static func matchesBody(_ value: String?, body: String) -> Bool {
        guard let value else { return false }
        return MessageText.normalized(value) == body
    }

    static func timeLabels(for date: Date) -> Set<String> {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        var values = [formatter.string(from: date)]
        for format in ["H:mm", "HH:mm", "h:mm a", "a h:mm", "ah:mm"] {
            formatter.dateFormat = format
            values.append(formatter.string(from: date))
        }
        return Set(values.map(MessageText.normalized))
    }

    static func isSingleDeletionPrompt(_ text: String) -> Bool {
        let text = text.precomposedStringWithCompatibilityMapping.lowercased()
        let excluded = [
            "permanent", "永久", "所有人", "everyone", "these messages", "selected messages",
            "this conversation", "这些信息", "这些短信", "所选信息将", "此对话", "这段对话",
            "這些訊息", "所選訊息將", "此對話", "這段對話"
        ]
        guard !excluded.contains(where: MessageText.normalized(text).contains) else { return false }
        let sentences = text.split(whereSeparator: { "。！？!?.\n".contains($0) })
            .map { MessageText.normalized(String($0)) }
        // The system uses the same question for other scopes. Its explanatory sentence identifies the single message.
        let singleMessageDetails = [
            "此信息将从你的所有设备上删除", "这条信息将从你的所有设备上删除",
            "此訊息將從你的所有裝置上刪除", "這則訊息將從你的所有裝置上刪除",
            "this message will be deleted from all of your devices",
            "this message will be deleted from all your devices"
        ]
        if sentences.contains(where: singleMessageDetails.contains) { return true }

        let singleMessageQuestions = [
            "delete this message", "delete this text message", "delete the selected message", "delete 1 message",
            "删除此信息吗", "删除这条信息吗", "删除此条信息吗", "删除该条信息吗", "删除这条短信吗", "删除 1 条信息",
            "刪除此訊息嗎", "刪除這則訊息嗎", "刪除這條訊息嗎"
        ]
        let prefixes = ["are you sure you want to ", "你确定要", "您确定要", "确定要", "是否要", "要", "你確定要", "確定要"]
        return sentences.contains { sentence in
            if singleMessageQuestions.contains(sentence) { return true }
            return prefixes.contains { prefix in
                sentence.hasPrefix(prefix) && singleMessageQuestions.contains(String(sentence.dropFirst(prefix.count)))
            }
        }
    }
}

@MainActor final class MessagesAutomation {
    static let bundleID = "com.apple.MobileSMS"
    static var trusted: Bool { AXIsProcessTrusted() }

    private enum LocationProgress: Int {
        case searching, resultFound, resultOpened, bubbleFound
    }

    private let pid: pid_t
    private let application: AXUIElement
    private var searchToClear: String?
    private var confirmedDialog: AXUIElement?
    private var progress: LocationProgress = .searching
    private var lookupCounts = (windows: 0, transcripts: 0, children: 0, text: 0, matches: 0)
    private static let logger = Logger(subsystem: "cn.lookuplus.yellowpage.desktop", category: "MessageLocator")
    private static let deleteTitles = ["删除…", "删除...", "刪除…", "刪除...", "Delete…", "Delete..."]
    private static let copyTitles = ["拷贝", "复制", "拷貝", "複製", "Copy"]
    private static let transcriptID = "TranscriptCollectionView"
    private static let composerID = "MessageEntryView"
    private static let bodyID = "CKBalloonTextView"

    init(process: NSRunningApplication) throws {
        guard Self.trusted, process.bundleIdentifier == Self.bundleID else {
            throw Failure("请在系统设置的「辅助功能」中允许有头有脸控制「信息」。")
        }
        pid = process.processIdentifier
        application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.30)
    }

    func ready() async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            if isFrontmost && window != nil { return }
            try await Task.sleep(for: .milliseconds(90))
        } while ContinuousClock.now < deadline
        throw Failure("请保持「信息」窗口在前台，再重试。")
    }

    func checkLocation(_ target: SMSDeletionTarget) async throws -> Bool {
        guard let bubble = try await locate(target) else {
            let counts = lookupCounts
            Self.logger.info("定位未完成，场景 \(counts.windows, privacy: .public)，对话列表 \(counts.transcripts, privacy: .public)，气泡节点 \(counts.children, privacy: .public)，正文控件 \(counts.text, privacy: .public)，精确匹配 \(counts.matches, privacy: .public)")
            return false
        }
        if bubbleDeletionAction(bubble) != nil { return true }
        guard let point = hitPoint(in: bubble) else { return false }
        return try await menuDeletionAction(at: point, preview: true) != nil
    }

    var locationFailure: String {
        switch progress {
        case .searching: return "「信息」的搜索没有找到正文完全一致的短信。可以切换分类再试。"
        case .resultFound: return "已找到搜索结果，但「信息」没有提供可点选的位置。可以切换分类再试。"
        case .resultOpened: return "已打开对应对话，但未能在气泡中核对这条短信。"
        case .bubbleFound: return "已定位到短信，但暂时无法读取它的单条删除入口。"
        }
    }

    private func reached(_ step: LocationProgress) {
        if step.rawValue > progress.rawValue { progress = step }
    }

    func clearSearch() {
        if isFrontmost, dialogs.isEmpty, let query = searchToClear, let field = searchField,
           field.text(kAXValueAttribute) == query {
            _ = field.set(kAXValueAttribute, value: "" as CFString)
        }
    }

    func moveToRecentlyDeleted(
        _ target: SMSDeletionTarget, state: () async throws -> SMSDeletionState, shouldStop: () -> Bool
    ) async throws -> Bool {
        if let previous = confirmedDialog {
            let dismissed = try await wait(seconds: 2.5) {
                self.dialogs.contains { CFEqual($0, previous) } ? nil : true
            }
            guard dismissed == true else { throw Failure("「信息」仍在关闭上一条短信的确认框。") }
            confirmedDialog = nil
        }
        guard let located = try await locate(target), try await state() == .active,
              let bubble = matchingBubble(target), CFEqual(located, bubble), selectionMatches(bubble) else { return false }
        guard dialogs.isEmpty else { throw Failure("「信息」有未处理的系统提示，请先关闭提示。") }
        let deletion: (item: AXUIElement, action: String)
        if let direct = bubbleDeletionAction(bubble) {
            deletion = direct
        } else {
            guard let point = hitPoint(in: bubble), let menuItem = try await menuDeletionAction(at: point) else { return false }
            deletion = (menuItem, kAXPressAction)
        }
        guard try await state() == .active, let current = matchingBubble(target), CFEqual(current, bubble),
              selectionMatches(current),
              dialogs.isEmpty else {
            throw Failure("短信气泡或删除菜单已经变化，清理已停止。")
        }
        if shouldStop() { throw CancellationError() }
        try assertFrontmost()
        guard deletion.item.perform(deletion.action) else { throw Failure("无法确认系统已收到删除请求，清理已停止。") }

        if let dialog = try await wait(seconds: 2.5, condition: { self.dialogs.first }) {
            guard try await state() == .active else {
                throw Failure("系统确认前，这条短信的状态发生了变化。")
            }
            if shouldStop() { throw CancellationError() }
            try assertFrontmost()
            let currentDialogs = dialogs
            guard currentDialogs.count == 1, let fresh = currentDialogs.first, CFEqual(fresh, dialog),
                  let confirm = singleMessageConfirmation(in: fresh) else {
                throw Failure("系统提示无法确认是单条短信删除。请检查「信息」中的提示。")
            }
            guard confirm.perform(kAXPressAction) else {
                throw Failure("「信息」未接受删除确认。")
            }
            confirmedDialog = fresh
            return true
        }
        // Some system configurations omit the confirmation. The batch still requires database readback.
        return true
    }

    private func singleMessageConfirmation(in dialog: AXUIElement) -> AXUIElement? {
        let controls = dialog.descendants(limit: 50)
        let prompt = ([dialog] + controls).filter { $0.role != kAXButtonRole }
            .flatMap { element in
                [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap { element.text($0) }
            }.joined(separator: "\n")
        guard MessageTargeting.isSingleDeletionPrompt(prompt) else { return nil }
        let buttons = controls.filter { $0.role == kAXButtonRole && $0.flag(kAXEnabledAttribute) != false }
        let confirm = buttons.filter { ["删除", "刪除", "Delete"].contains($0.text(kAXTitleAttribute) ?? "") }
        let cancel = buttons.filter { ["取消", "Cancel"].contains($0.text(kAXTitleAttribute) ?? "") }
        return confirm.count == 1 && cancel.count == 1 ? confirm.first : nil
    }

    private func bubbleDeletionAction(_ bubble: AXUIElement) -> (item: AXUIElement, action: String)? {
        for item in [bubble] + bubble.descendants(limit: 12) {
            let actions = item.actions.map { (name: $0, label: item.actionDescription($0)) }
            guard actions.contains(where: { Self.copyTitles.contains($0.name) || Self.copyTitles.contains($0.label) }),
                  let action = actions.first(where: { Self.deleteTitles.contains($0.name) || Self.deleteTitles.contains($0.label) })
            else { continue }
            return (item, action.name)
        }
        return nil
    }

    private func menuDeletionAction(at point: CGPoint, preview: Bool = false) async throws -> AXUIElement? {
        guard deletionMenu(near: point) == nil else { throw Failure("请先关闭「信息」中的菜单。") }
        try click(at: point, right: true)
        let item = try await wait(seconds: 1.3) { self.deletionMenu(near: point) }
        if (item == nil || preview) && isFrontmost { try key(kVK_Escape) }
        return item
    }

    private func locate(_ target: SMSDeletionTarget) async throws -> AXUIElement? {
        try assertFrontmost()
        guard dialogs.isEmpty else { throw Failure("请先处理「信息」中的系统提示。") }
        if let bubble = matchingBubble(target), hitPoint(in: bubble) != nil || bubbleDeletionAction(bubble) != nil {
            reached(.bubbleFound)
            return bubble
        }

        var field = searchField
        if field == nil {
            try key(kVK_ANSI_F, flags: .maskCommand)
            field = try await wait(seconds: 2.5, condition: { self.searchField })
        }
        guard let field else { throw Failure("暂时找不到「信息」的搜索框。请切到「信息」的对话列表后再试。") }
        for query in target.searches {
            try assertFrontmost()
            guard (searchField ?? field).set(kAXValueAttribute, value: query as CFString) else {
                throw Failure("「信息」的搜索框暂时无法读取输入。")
            }
            searchToClear = query
            guard let result = try await wait(seconds: 3, condition: { () -> AXUIElement? in
                guard self.searchField?.text(kAXValueAttribute) == query else { return nil }
                return self.searchResult(target)
            }) else { continue }
            reached(.resultFound)
            guard let point = hitPoint(in: result) else { continue }
            try click(at: point, right: false)
            reached(.resultOpened)
            if let bubble = try await wait(seconds: 2, condition: { self.matchingBubble(target) }) {
                reached(.bubbleFound)
                return bubble
            }
        }
        return nil
    }

    private var isFrontmost: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }

    private var window: AXUIElement? { sceneWindows.first }

    private var sceneWindows: [AXUIElement] {
        let preferred = [kAXFocusedWindowAttribute, kAXMainWindowAttribute].compactMap { application.element($0) }
        return (preferred + application.elements(kAXWindowsAttribute)).distinct().filter {
            $0.text(kAXIdentifierAttribute) == "SceneWindow" && $0.flag(kAXMinimizedAttribute) != true
        }
    }

    private var dialogs: [AXUIElement] {
        let windows = application.elements(kAXWindowsAttribute)
        return windows.flatMap { window -> [AXUIElement] in
            if window.role == kAXSheetRole || window.text(kAXSubroleAttribute) == kAXDialogSubrole { return [window] }
            return window.children.filter { $0.role == kAXSheetRole }
        }
    }

    private var searchField: AXUIElement? {
        guard let window else { return nil }
        if let focused = application.element(kAXFocusedUIElementAttribute), isSearchField(focused),
           focused.ancestors.contains(where: { CFEqual($0, window) }) { return focused }

        // Messages nests the search field inside the conversation list on macOS 27.
        let fields = MessageTargeting.nearestMatches(in: window, depth: 5, children: \.children, skipping: {
            let id = $0.text(kAXIdentifierAttribute)
            return id == Self.transcriptID || id == Self.composerID
        }, matching: isSearchField)
        return fields.count == 1 ? fields.first : nil
    }

    private func isSearchField(_ element: AXUIElement) -> Bool {
        if element.text(kAXSubroleAttribute) == kAXSearchFieldSubrole { return true }
        guard element.role == kAXTextFieldRole else { return false }
        return ["search text field", "搜索文本栏", "搜尋文字欄"].contains(
            element.text(kAXRoleDescriptionAttribute)?.lowercased() ?? ""
        )
    }

    private func searchResult(_ target: SMSDeletionTarget) -> AXUIElement? {
        guard let window else { return nil }
        let panes = MessageTargeting.nearestMatches(in: window, depth: 3, children: \.children, skipping: {
            let id = $0.text(kAXIdentifierAttribute)
            return id == Self.transcriptID || id == Self.composerID
        }, matching: isSearchResultPane)
        // Search results are outside the transcript. Walking the whole window can fill the
        // traversal budget with conversation rows before visiting the actual search cells.
        let nodes = panes.isEmpty ? window.descendants(limit: 250, skipping: [Self.transcriptID, Self.composerID])
            : panes.flatMap { $0.descendants(limit: 160) }
        let text = MessageText.normalized(target.message)
        let matches = nodes.filter {
            $0.text(kAXIdentifierAttribute) == Self.bodyID
                && MessageTargeting.matchesBody($0.text(kAXValueAttribute), body: text)
                && !$0.ancestors.contains { $0.text(kAXIdentifierAttribute) == Self.transcriptID }
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func isSearchResultPane(_ element: AXUIElement) -> Bool {
        ["搜索结果", "搜尋結果", "search results"].contains(element.text(kAXDescriptionAttribute)?.lowercased() ?? "")
    }

    private func matchingBubble(_ target: SMSDeletionTarget) -> AXUIElement? {
        let windows = sceneWindows
        let transcripts = windows.flatMap { scene in
            let lists = MessageTargeting.nearestMatches(in: scene, depth: 7, children: \.children,
                skipping: { $0.text(kAXIdentifierAttribute) == Self.composerID || self.isSearchResultPane($0) },
                matching: { $0.text(kAXIdentifierAttribute) == Self.transcriptID })
            return lists.isEmpty ? hitTestTranscripts(in: scene) : lists
        }.distinct()
        lookupCounts = (windows.count, transcripts.count, 0, 0, 0)
        guard !transcripts.isEmpty else { return nil }
        let text = MessageText.normalized(target.message)
        // The database already requires this full body to be unique and tied to the reviewed
        // ID and date. The rendered text control is more reliable than the spoken description.
        let rows = transcripts.flatMap(\.transcriptRows).distinct()
        let bodyControls = rows.flatMap { row in
            [row] + row.descendants(limit: 30)
        }.distinct().filter { $0.text(kAXIdentifierAttribute) == Self.bodyID }
        let bodyMatches = bodyControls.filter {
            MessageTargeting.matchesBody($0.text(kAXValueAttribute), body: text)
        }
        lookupCounts = (windows.count, transcripts.count, rows.count, bodyControls.count, bodyMatches.count)
        if !bodyMatches.isEmpty { return bodyMatches.count == 1 ? bodyMatches.first : nil }

        let times = MessageTargeting.timeLabels(for: target.candidate.date)
        let matches = rows.filter {
            MessageTargeting.matches($0.text(kAXDescriptionAttribute) ?? "", body: target.message, times: times)
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func hitTestTranscripts(in scene: AXUIElement) -> [AXUIElement] {
        guard let frame = scene.frame else { return [] }
        let system = AXUIElementCreateSystemWide()
        return [(0.48, 0.36), (0.48, 0.62), (0.77, 0.36), (0.77, 0.62)].compactMap { x, y in
            let point = CGPoint(x: frame.minX + x * frame.width, y: frame.minY + y * frame.height)
            guard let hit = element(at: point, within: system), hit.processID == pid else { return nil }
            return ([hit] + hit.ancestors).first { $0.text(kAXIdentifierAttribute) == Self.transcriptID }
        }
    }

    private func selectionMatches(_ bubble: AXUIElement) -> Bool {
        guard let transcript = bubble.ancestors.first(where: { $0.text(kAXIdentifierAttribute) == Self.transcriptID })
        else { return false }
        let parent = bubble.element(kAXParentAttribute)
        let selected = (transcript.elements(kAXSelectedChildrenAttribute)
            + transcript.transcriptRows.filter { $0.flag(kAXSelectedAttribute) == true }).distinct()
        return selected.allSatisfy { item in
            if CFEqual(item, bubble) || item.ancestors.contains(where: { CFEqual($0, bubble) }) { return true }
            guard let parent, !CFEqual(parent, transcript), CFEqual(item, parent) else { return false }
            let textControls = parent.descendants(limit: 30).filter { $0.text(kAXIdentifierAttribute) == Self.bodyID }
            return textControls.count == 1 && CFEqual(textControls[0], bubble)
        }
    }

    private func deletionMenu(near origin: CGPoint) -> AXUIElement? {
        let window = window
        let focus = application.element(kAXFocusedUIElementAttribute)
        var menus = [application, window, focus].compactMap { $0?.element(kAXShownMenuUIElementAttribute) }
        menus += (application.children + (window?.children ?? [])).filter { $0.role == kAXMenuRole }
        if let focus { menus += ([focus] + focus.ancestors).filter { $0.role == kAXMenuRole } }
        let system = AXUIElementCreateSystemWide()
        for offset in [8.0, 22.0, -8.0, -22.0] {
            if let hit = element(at: CGPoint(x: origin.x + 5, y: origin.y + offset), within: system) {
                menus += ([hit] + hit.ancestors).filter { $0.role == kAXMenuRole }
            }
        }
        for menu in menus where menu.processID == pid && menu.role == kAXMenuRole {
            if let frame = menu.frame, !frame.insetBy(dx: -14, dy: -14).contains(origin) { continue }
            let children = menu.children.filter { $0.role == kAXMenuItemRole }
            guard children.contains(where: { Self.copyTitles.contains($0.text(kAXTitleAttribute) ?? "") })
            else { continue }
            let delete = children.filter {
                Self.deleteTitles.contains($0.text(kAXTitleAttribute) ?? "")
                    && $0.flag(kAXEnabledAttribute) != false
            }
            if delete.count == 1 { return delete.first }
        }
        return nil
    }

    private func hitPoint(in target: AXUIElement) -> CGPoint? {
        guard let frame = target.frame, let windowFrame = window?.frame,
              frame.width > 1, frame.height > 1 else { return nil }
        for fraction in [0.50, 0.20, 0.80] {
            let point = CGPoint(x: frame.minX + fraction * frame.width, y: frame.midY)
            guard windowFrame.contains(point), let hit = element(at: point, within: AXUIElementCreateSystemWide()),
                  hit.processID == pid else { continue }
            if CFEqual(hit, target) || hit.ancestors.contains(where: { CFEqual($0, target) }) { return point }
            // Catalyst may report the enclosing group while the pointer lies within its text view.
            if hit.role == kAXGroupRole, let parent = target.element(kAXParentAttribute), CFEqual(hit, parent) { return point }
        }
        return nil
    }

    private func element(at point: CGPoint, within root: AXUIElement) -> AXUIElement? {
        var hit: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit)
        return status == .success ? hit : nil
    }

    private func click(at point: CGPoint, right: Bool) throws {
        try assertFrontmost()
        guard element(at: point, within: AXUIElementCreateSystemWide())?.processID == pid else {
            throw Failure("「信息」中的目标位置已被遮挡，清理已停止。")
        }
        let button: CGMouseButton = right ? .right : .left
        guard let down = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseDown : .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: button),
              let up = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseUp : .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: button) else { throw Failure("无法生成系统点击。") }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func key(_ code: Int, flags: CGEventFlags = []) throws {
        try assertFrontmost()
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false) else {
            throw Failure("无法生成系统快捷键。")
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func assertFrontmost() throws {
        try Task.checkCancellation()
        guard isFrontmost, Self.trusted else {
            throw Failure("「信息」已离开前台或辅助功能权限已关闭，清理已停止。")
        }
    }

    private func wait<T>(seconds: Double, condition: () -> T?) async throws -> T? {
        let deadline = ContinuousClock.now + .seconds(seconds)
        repeat {
            try assertFrontmost()
            if let value = condition() { return value }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return nil
    }
}

private extension AXUIElement {
    var role: String? { text(kAXRoleAttribute) }
    var children: [AXUIElement] { elements(kAXChildrenAttribute) }
    var transcriptRows: [AXUIElement] {
        let visible = elements(kAXVisibleChildrenAttribute)
        let rows = elements(kAXRowsAttribute)
        let contents = elements(kAXContentsAttribute)
        return (visible + rows + contents + children).distinct()
    }
    var actions: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(self, &names) == .success else { return [] }
        return names as? [String] ?? []
    }
    func actionDescription(_ name: String) -> String {
        var description: CFString?
        guard AXUIElementCopyActionDescription(self, name as CFString, &description) == .success,
              let description else { return "" }
        return description as String
    }
    var processID: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(self, &pid) == .success ? pid : nil
    }
    var ancestors: [AXUIElement] {
        var current = element(kAXParentAttribute)
        var result = [AXUIElement]()
        while let parent = current, result.count < 20 {
            result.append(parent)
            current = parent.element(kAXParentAttribute)
        }
        return result
    }

    var frame: CGRect? {
        guard let origin = value(kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
              let extent = value(kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(origin, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(extent, to: AXValue.self), .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    func descendants(limit: Int, skipping identifiers: Set<String> = []) -> [AXUIElement] {
        var pending = Array(children.reversed())
        var found = [AXUIElement]()
        while let next = pending.popLast(), found.count < limit {
            if !identifiers.isEmpty, let id = next.text(kAXIdentifierAttribute), identifiers.contains(id) { continue }
            found.append(next)
            pending.append(contentsOf: next.children.reversed())
        }
        return found
    }

    func text(_ key: String) -> String? {
        let raw = value(key)
        return raw as? String ?? (raw as? NSAttributedString)?.string
    }

    func flag(_ key: String) -> Bool? { (value(key) as? NSNumber)?.boolValue }
    func elements(_ key: String) -> [AXUIElement] { value(key) as? [AXUIElement] ?? [] }

    func element(_ key: String) -> AXUIElement? {
        guard let raw = value(key), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    func set(_ key: String, value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, key as CFString, value) == .success
    }

    func perform(_ name: String) -> Bool { AXUIElementPerformAction(self, name as CFString) == .success }

    private func value(_ key: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, key as CFString, &raw) == .success ? raw : nil
    }
}

private extension Array where Element == AXUIElement {
    func distinct() -> [AXUIElement] {
        var result = [AXUIElement]()
        for item in self where !result.contains(where: { CFEqual($0, item) }) { result.append(item) }
        return result
    }
}
