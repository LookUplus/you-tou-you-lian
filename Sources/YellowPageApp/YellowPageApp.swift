import SwiftUI
import AppKit
import Contacts
import YellowPageCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    weak var model: AppModel?
    private var iconObservation: NSKeyValueObservation?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model?.mutating == true else { return .terminateNow }
        model?.notice = "正在处理本次操作，请等它结束后再退出。"
        return .terminateCancel
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model?.mutating == true else { return true }
        model?.notice = "正在处理本次操作，请等它结束后再关闭。"
        return false
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 26.0, *), Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") != nil {
            return // The Dock and Finder resolve the system-selected Icon Composer rendition.
        }
        iconObservation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { application, _ in
            let appearance = application.effectiveAppearance
            DispatchQueue.main.async { NSApp.applicationIconImage = AppIconAppearance.image(for: appearance) }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main struct YellowPageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    var body: some Scene {
        Window("有头有脸", id: "main") {
            MainView(model: model).frame(minWidth: 860, minHeight: 620)
                .onAppear { delegate.model = model; DispatchQueue.main.async { NSApp.windows.filter { $0.title == "有头有脸" }.forEach { $0.delegate = delegate } } }
                .environment(\.locale, Locale(identifier: "zh_CN"))
        }.defaultSize(width: 1120, height: 780)
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 176, ideal: 205, max: 245)
        } detail: {
            Group {
                switch model.page ?? .prepare {
                case .prepare: prepare
                case .review: review
                case .cleanup: SMSCleanupView(model: model)
                case .history: history
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
            .background(windowSurface.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Picker("数据来源", selection: Binding(get: { model.mode }, set: { model.changeMode($0) })) {
                        Text("演示数据").tag(WorkspaceMode.demo)
                        Text("自己的数据").tag(WorkspaceMode.personal)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 188)
                    .disabled(model.busy || model.choosingTemplate)
                    .help("切换演示数据与本机数据")
                }
                if model.isDemo {
                    ToolbarItem(placement: .automatic) {
                        Button { model.confirmReset = true } label: {
                            Label("重置演示", systemImage: "arrow.counterclockwise")
                        }
                        .disabled(model.busy || model.choosingTemplate)
                    }
                }
            }
        }
        .tint(Palette.coral)
        .task { model.start() }
        .alert("确认保存变更", isPresented: $model.confirmAdd) {
            Button("取消", role: .cancel) {}
            Button(model.isDemo ? "模拟保存" : "保存到通讯录") { model.apply() }
        } message: {
            let counts = model.selectedChanges
            let summary = AppModel.changeSummary(added: counts.added, relabeled: counts.relabeled)
            Text(model.isDemo
                 ? "将在虚构的演示名片中\(summary)。"
                 : "将在「\(model.targetName)」的企业名片中\(summary)。可在「操作记录」中撤销。")
        }
        .alert("撤销这次变更？", isPresented: Binding(get: { model.undoRecord != nil }, set: { if !$0 { model.undoRecord = nil } })) {
            Button("取消", role: .cancel) { model.undoRecord = nil }
            Button("撤销变更", role: .destructive) { if let record = model.undoRecord { model.undo(record) }; model.undoRecord = nil }
        } message: { Text("会移除本次新增的号码，并恢复原标签。若相关号码或标签后来改过，App 会停止撤销。") }
        .alert("重置演示数据？", isPresented: $model.confirmReset) {
            Button("取消", role: .cancel) {}
            Button("重置演示") { model.resetDemo() }
        } message: { Text("虚构名片将回到初始状态，方便重新录制。自己的数据不受影响。") }
        .alert(model.isDemo ? "模拟清理短信？" : "删除所选短信？", isPresented: $model.confirmCleanup) {
            Button("取消", role: .cancel) {}
            Button(model.isDemo ? "模拟清理" : "移到最近删除", role: .destructive) { model.deleteReviewedMessages() }
        } message: {
            let count = model.reviewedCleanup.count
            Text(model.isDemo
                 ? "将从演示列表移除 \(count) 条短信。"
                 : "「信息」将把已勾选的 \(count) 条候选移到「最近删除」。开启 iCloud 云端信息的设备会同步。切离「信息」可停下。")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshContactAuthorization()
            model.refreshAutomationAccess()
        }
        .alert("本次操作未完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("复制详情") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(model.errorDetails, forType: .string) }
            Button("知道了", role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var windowSurface: Color {
        colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : Palette.paper
    }

    private var titleColor: Color { Palette.title(in: colorScheme) }
    private var descriptionColor: Color { Palette.secondary(in: colorScheme) }
    private var emphasis: Color { colorScheme == .dark ? Palette.peach : Palette.ink }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 11) {
                if let image = AppIconAppearance.image(for: colorScheme == .dark ? NSAppearance(named: .darkAqua)! : NSAppearance(named: .aqua)!) {
                    Image(nsImage: image).resizable().frame(width: 38, height: 38).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("有头有脸").font(.headline.weight(.bold)).foregroundStyle(Palette.title(in: colorScheme))
                    Text("短信与通讯录").font(.caption).foregroundStyle(Palette.secondary(in: colorScheme))
                }
            }.padding(.horizontal, 6)
            VStack(spacing: 5) {
                ForEach(Page.allCases) { page in
                    let active = (model.page ?? .prepare) == page
                    Button {
                        model.page = page
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: page.symbol).font(.system(size: 15, weight: active ? .semibold : .regular))
                                .frame(width: 20)
                                .foregroundStyle(active && colorScheme == .dark ? Palette.coral : Palette.secondary(in: colorScheme))
                            Text(page.rawValue).font(.callout.weight(active ? .semibold : .medium))
                            Spacer(minLength: 3)
                        }.padding(.horizontal, 12).frame(height: 39)
                            .foregroundStyle(Palette.title(in: colorScheme))
                            .background(active ? Palette.highlight(in: colorScheme) : .clear,
                                        in: RoundedRectangle(cornerRadius: 10))
                            .overlay(alignment: .leading) {
                                if active {
                                    Capsule().fill(Palette.coral).frame(width: 3, height: 16)
                                        .padding(.leading, 3).allowsHitTesting(false).accessibilityHidden(true)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                }
            }.disabled(model.mutating)
            Spacer()
            Divider()
            HStack(spacing: 5) {
                Label("本机处理", systemImage: "lock").font(.caption)
                Spacer()
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")
                    .font(.system(.caption, design: .monospaced))
            }.foregroundStyle(descriptionColor).padding(.horizontal, 3)
        }.padding(.horizontal, 13).padding(.top, 20).padding(.bottom, 14)
    }

    private func title(_ heading: String, detail: String) -> some View {
        WorkspaceHeading(title: heading, subtitle: detail, symbol: (model.page ?? .prepare).symbol)
    }

    private var prepare: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                title("准备资料", detail: model.isDemo
                      ? "用虚构的短信和名片体验扫描、添加与撤销。"
                      : "确认读取权限、目标账户和黄页来源，然后扫描短信。")
                if !model.isDemo {
                    SetupCard(title: "读取本机短信", symbol: "bubble.left", ready: model.messageState.isAvailable) {
                        Text(model.messageAccess).font(.callout).foregroundStyle(descriptionColor)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("检查短信访问") { model.checkMessages() }
                            Button("打开完全磁盘访问设置") { model.settings("Privacy_AllFiles") }
                        }
                        DisclosureGroup("更换 App 后仍无法读取？") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("在系统设置中移除旧的「有头有脸」条目，添加当前版本并打开权限，再退出并重新打开 App。")
                                Button("在 Finder 中显示当前 App") { model.revealCurrentApp() }
                            }.font(.callout).foregroundStyle(descriptionColor).padding(.top, 8)
                        }.font(.callout)
                    }
                }
                SetupCard(title: "通讯录账户", symbol: "person.crop.rectangle", ready: model.accounts.contains { $0.id == model.accountID }) {
                    if !model.isDemo {
                        Text(model.contactAccess).font(.callout).foregroundStyle(descriptionColor)
                        HStack {
                            Button("授权并读取账户") { model.loadAccounts() }
                            Button("打开联系人权限设置") { model.settings("Privacy_Contacts") }
                        }
                    }
                    Picker("保存到", selection: $model.accountID) {
                        if model.accounts.isEmpty { Text("等待读取账户").tag(model.accountID) }
                        ForEach(model.accounts) { Text($0.name + ($0.isDefault ? "（默认）" : "")).tag($0.id) }
                    }.disabled(model.accounts.isEmpty)
                    .onChange(of: model.accountID) { _ in model.invalidate() }
                }
                SetupCard(title: "黄页资料", symbol: "folder", ready: model.isDemo || model.templateCount > 0) {
                    if model.isDemo {
                        Text("使用内置的示例公司资料。").font(.callout).foregroundStyle(descriptionColor)
                    } else {
                        HStack(spacing: 8) {
                            if model.downloadingCatalog && model.usingOfficialCatalog { ProgressView().controlSize(.small) }
                            Text(model.usingOfficialCatalog ? "GitHub · metowolf/vCards" : (model.template?.lastPathComponent ?? "本地黄页"))
                                .font(.callout.weight(.semibold))
                                .lineLimit(1)
                        }
                        Text(model.templateStatus).font(.callout).foregroundStyle(descriptionColor)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button {
                                model.useOfficialCatalog()
                            } label: {
                                Label(model.usingOfficialCatalog ? "检查更新" : "使用官方黄页", systemImage: "arrow.down.circle")
                            }.disabled(model.downloadingCatalog)
                            Button {
                                model.chooseTemplate()
                            } label: { Label("选择本地文件或文件夹…", systemImage: "folder") }
                            if model.usingOfficialCatalog && model.templateCount > 0 {
                                Button("显示 vCard") { model.revealTemplate() }
                            }
                        }
                        Text("黄页用于匹配企业。需要补号码的名片请先导入「联系人」App。")
                            .font(.caption).foregroundStyle(descriptionColor)
                    }
                }
                HStack {
                    Toggle("只整理指定日期以来的新号码", isOn: $model.limitDate)
                        .toggleStyle(.checkbox).onChange(of: model.limitDate) { _ in model.invalidate() }
                    if model.limitDate {
                        DatePicker("开始日期", selection: $model.since, in: ...Date(), displayedComponents: .date)
                            .labelsHidden().onChange(of: model.since) { _ in model.invalidate() }
                    }
                }.padding(.vertical, 3)
            }.padding(.vertical, 24).workspaceColumn()
        }.disabled(model.busy || model.choosingTemplate)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("核对号码与标签", detail: "看看号码归到哪张名片，再勾选要保存的变更。")
            if let plan = model.plan {
                HStack(spacing: 10) {
                    metric("可添加", count: plan.additions.count, symbol: "plus.circle")
                    metric("标签建议", count: plan.labelSuggestions.count, symbol: "tag")
                    metric("待核对", count: plan.additions.filter { $0.requiresReview == true }.count,
                           symbol: "person.crop.circle.badge.questionmark")
                }
                reviewFilters
                let search = model.search.trimmingCharacters(in: .whitespacesAndNewlines)
                let rows = model.rows.filter { row in
                    search.isEmpty || ([row.sender, row.contactName ?? "", row.existingPhone?.value ?? "",
                        row.status == .add ? row.labelForAddition : row.proposedLabel ?? "",
                        row.existingPhone.map { displayLabel($0.label) } ?? ""] + row.signatures)
                        .contains { $0.localizedCaseInsensitiveContains(search) }
                }
                if rows.isEmpty {
                    empty("没有符合条件的号码", detail: "试试其他分类或搜索词。", symbol: "magnifyingglass")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows, id: \.sender) { row in
                                reviewRow(row)
                                if row.sender != rows.last?.sender { Divider().padding(.horizontal, 18) }
                            }
                        }
                    }.panelSurface(radius: 18)
                }
                HStack(spacing: 10) {
                    if model.filter == "标签建议" {
                        Button("勾选显示的标签") { model.selected.formUnion(rows.map(\.sender)) }
                            .disabled(rows.isEmpty || rows.allSatisfy { model.selected.contains($0.sender) })
                    } else {
                        Button("勾选名称匹配") {
                            model.selected.formUnion(plan.additions.filter { $0.requiresReview != true }.map(\.sender))
                        }.disabled(plan.additions.allSatisfy { $0.requiresReview == true || model.selected.contains($0.sender) })
                    }
                    Button("清空勾选") { model.selected = [] }.disabled(model.selected.isEmpty)
                    Spacer()
                    if !model.isDemo {
                        Picker("保存方式", selection: $model.writer) {
                            Text("自动（推荐）").tag("automatic")
                            Text("标准").tag("native")
                            Text("通过联系人 App（兼容）").tag("contacts-app")
                        }.frame(maxWidth: 242)
                    }
                }.buttonStyle(WorkspaceButtonStyle(kind: .compact))
            } else {
                empty("还没有扫描结果", detail: "扫描后可在这里核对号码和标签。", symbol: "checklist")
            }
        }.padding(.vertical, 24).workspaceColumn()
            .disabled(model.busy || model.choosingTemplate)
    }

    private var reviewFilters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                reviewPicker.pickerStyle(.segmented).fixedSize()
                Spacer(minLength: 0)
                reviewSearch.frame(width: 222)
            }
            HStack(spacing: 10) {
                reviewPicker.pickerStyle(.menu).frame(width: 108)
                reviewSearch
            }
        }
    }

    private var reviewPicker: some View {
        Picker("显示", selection: $model.filter) {
            ForEach(["可添加", "标签建议", "待核对", "已保存", "已跳过", "全部"], id: \.self) { Text($0) }
        }.labelsHidden()
    }

    private var reviewSearch: some View {
        WorkspaceSearch(prompt: "搜索号码、签名或标签", text: $model.search)
    }

    private func reviewRow(_ row: Decision) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Toggle("选择 \(row.sender)", isOn: Binding(get: { model.selected.contains(row.sender) }, set: { checked in
                if checked { model.selected.insert(row.sender) } else { model.selected.remove(row.sender) }
            })).labelsHidden().toggleStyle(.checkbox).disabled(!row.isChange).padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                Text(row.contactName ?? (row.signatures.isEmpty ? "无有效签名" : row.signatures.joined(separator: "、")))
                    .font(.headline).foregroundStyle(titleColor)
                Text(row.existingPhone?.value ?? row.sender)
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                if let contactName = row.contactName, !row.signatures.isEmpty, row.signatures != [contactName] {
                    Text(row.signatures.map { "【\($0)】" }.joined(separator: " "))
                        .font(.caption).foregroundStyle(descriptionColor).textSelection(.enabled)
                }
                Text(row.reason).font(.caption).foregroundStyle(descriptionColor)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                switch row.status {
                case .relabel:
                    Text("原标签 · \(displayLabel(row.existingPhone?.label))")
                        .font(.caption).foregroundStyle(.secondary)
                    tagChip(row.proposedLabel ?? "", symbol: "arrow.right", accent: true)
                case .add:
                    tagChip(row.labelForAddition, symbol: "tag", accent: row.proposedLabel != nil)
                    if row.requiresReview == true {
                        Text("待核对").font(.caption).foregroundStyle(descriptionColor)
                    }
                default:
                    tagChip(row.status == .alreadySaved ? "已保存" : "已跳过",
                            symbol: row.status == .alreadySaved ? "checkmark" : "minus", accent: false)
                }
            }.multilineTextAlignment(.trailing).frame(maxWidth: 180, alignment: .trailing)
        }.padding(.horizontal, 16).padding(.vertical, 12)
            .background(model.selected.contains(row.sender) ? Palette.highlight(in: colorScheme).opacity(0.59) : .clear)
    }

    private func displayLabel(_ label: String?) -> String {
        guard let label, !label.isEmpty else { return "无标签" }
        return CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: label)
    }

    private func tagChip(_ label: String, symbol: String, accent: Bool) -> some View {
        Label(label, systemImage: symbol).font(.caption.weight(.medium)).lineLimit(2)
            .foregroundStyle(accent ? emphasis : descriptionColor)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(accent ? Palette.coral.opacity(colorScheme == .dark ? 0.19 : 0.21) : Color.secondary.opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 8))
    }

    private func metric(_ label: String, count: Int, symbol: String) -> some View {
        let active = model.filter == label
        return Button { model.filter = label } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(active ? emphasis : descriptionColor)
                    .frame(width: 32, height: 32)
                    .background(Palette.coral.opacity(active ? 0.20 : 0.10), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(count.formatted()).font(.system(size: 25, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundStyle(titleColor)
                    Text(label).font(.caption.weight(.medium)).foregroundStyle(descriptionColor)
                }
                Spacer(minLength: 0)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .panelSurface(radius: 15, accent: active)
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Palette.coral.opacity(active ? 0.44 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain).accessibilityLabel("\(label) \(count) 项")
    }

    private func empty(_ heading: String, detail: String, symbol: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 22, weight: .medium))
                .foregroundStyle(colorScheme == .dark ? Palette.coral : Palette.ink)
                .frame(width: 46, height: 46)
                .background(Palette.highlight(in: colorScheme), in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
            Text(heading).font(.headline)
            Text(detail).font(.callout).foregroundStyle(descriptionColor)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).panelSurface(radius: 18)
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 15) {
            title("操作记录", detail: "查看每次保存的号码和标签，需要时可以撤销。")
            HStack {
                Button { model.loadHistory() } label: { Label("刷新记录", systemImage: "arrow.clockwise") }
                Button { model.revealRecords() } label: { Label("打开记录文件夹", systemImage: "folder") }
                    .disabled(model.records.isEmpty && model.historyWarning.isEmpty)
            }.buttonStyle(WorkspaceButtonStyle())
            if !model.historyWarning.isEmpty {
                Label(model.historyWarning, systemImage: "exclamationmark.triangle").font(.callout)
            }
            if model.records.isEmpty {
                empty("还没有操作记录", detail: "保存后可以在这里查看变更。", symbol: "clock.arrow.circlepath")
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(model.records) { record in
                            VStack(alignment: .leading, spacing: 9) {
                                HStack {
                                    Text(record.date.formatted(date: .abbreviated, time: .standard)).font(.headline)
                                    Spacer()
                                    tagChip(recordStatus(record), symbol: record.pending > 0 ? "exclamationmark.triangle" : "clock",
                                            accent: record.pending > 0)
                                }
                                Text(record.names.isEmpty ? "没有完成名片保存" : record.names.joined(separator: "、"))
                                    .font(.callout).foregroundStyle(descriptionColor)
                                if record.notApplied > 0 { Text("部分变更尚未保存，可以重新扫描。").font(.caption) }
                                if record.present > 0 { Text("发现部分变更已存在，请在名片中核对。").font(.caption) }
                                if record.pending > 0 {
                                    Label("\(record.pending) 张名片的保存结果需核对", systemImage: "exclamationmark.triangle")
                                        .font(.callout).foregroundStyle(emphasis)
                                }
                                HStack {
                                    Button("查看记录文件") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)]) }
                                    Spacer()
                                    Button("撤销这次变更…") { model.undoRecord = record }
                                        .disabled(record.undone || (record.added == 0 && record.relabeled == 0))
                                }.buttonStyle(WorkspaceButtonStyle(kind: .compact))
                            }.padding(18).panelSurface(radius: 18)
                        }
                    }
                }
            }
        }.padding(.vertical, 24).workspaceColumn().disabled(model.busy || model.choosingTemplate)
    }

    private func recordStatus(_ record: WorkspaceRecord) -> String {
        if record.undone { return "已撤销" }
        let summary = AppModel.changeSummary(added: record.added, relabeled: record.relabeled)
        if !summary.isEmpty { return summary }
        if record.pending > 0 { return "保存待核对" }
        if record.present > 0 { return "发现已有变更" }
        return "未保存变更"
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            let page = model.page ?? .prepare
            if model.busy && model.cleanupProgress == nil { ProgressView().controlSize(.small) }
            let counts = model.selectedChanges
            let selection = AppModel.changeSummary(added: counts.added, relabeled: counts.relabeled)
            VStack(alignment: .leading, spacing: 5) {
                Text(barStatus(page: page, selection: selection)).font(.callout)
                    .foregroundStyle(descriptionColor).lineLimit(3)
                if page == .cleanup, let progress = model.cleanupProgress {
                    ProgressView(value: Double(progress.current - 1), total: Double(progress.total))
                        .progressViewStyle(.linear).frame(maxWidth: 240)
                        .accessibilityLabel("短信清理进度")
                }
            }
            Spacer(minLength: 6)
            switch page {
            case .prepare:
                primaryAction(model.isDemo ? "扫描演示数据" : "扫描短信", symbol: "magnifyingglass",
                              enabled: model.canScan) { model.scan() }
            case .review where model.plan != nil:
                primaryAction(model.isDemo ? "模拟保存…" : "保存所选变更…",
                              symbol: "checkmark", enabled: !selection.isEmpty && !model.busy) { model.confirmAdd = true }
            case .cleanup:
                if model.cleanupRunning {
                    Button(model.stopCleanupRequested ? "正在停止…" : "停止清理") { model.stopCleanup() }
                        .buttonStyle(WorkspaceButtonStyle()).disabled(model.stopCleanupRequested)
                } else if model.cleanupResults != nil {
                    primaryAction(model.isDemo ? "模拟清理…" : "清理所选…", symbol: "trash",
                                  enabled: model.canDeleteReviewed) { model.confirmCleanup = true }
                } else {
                    primaryAction("扫描短信", symbol: "magnifyingglass", enabled: !model.busy) { model.scanCleanup() }
                }
            case .review, .history:
                primaryAction("准备扫描", symbol: "arrow.right", enabled: !model.busy) { model.page = .prepare }
            }
        }.padding(.horizontal, 15).padding(.vertical, 10)
            .actionSurface()
            .workspaceColumn().padding(.bottom, 15)
    }

    private func barStatus(page: Page, selection: String) -> String {
        if model.busy { return model.activity }
        switch page {
        case .prepare: return model.preparationHint
        case .cleanup:
            return model.cleanupNotice.isEmpty ? "勾选要清理的短信。" : model.cleanupNotice
        case .review: return selection.isEmpty ? model.notice : "已选 · \(selection)"
        case .history: return model.notice
        }
    }

    private func primaryAction(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .buttonStyle(WorkspaceButtonStyle(kind: .prominent))
            .disabled(!enabled)
    }
}
